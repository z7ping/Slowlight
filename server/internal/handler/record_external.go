package handler

import (
	"errors"
	"sort"
	"strings"
	"time"

	"gorm.io/gorm"

	"slowlight/internal/model"
)

type externalRecordLink struct {
	Kind string
	ID uint
}

type externalRecordDraft struct {
	Kind string
	ExternalID string
	ExpectedSourceRevision *int
	Draft recordDraft
	InitialLinks []externalRecordLink
}

type externalRecordResult struct {
	Status string
	Kind string
	Record recordRow
}

var errRecordSourceDisabled = errors.New("record source disabled")

func validExternalRecordID(id string) bool {
	return id != "" && strings.TrimSpace(id) == id && recordText(id, 200)
}

func readExternalRecordSource(tx *gorm.DB, userID, sourceID uint) (model.RecordSource, error) {
	var source model.RecordSource
	if sourceID == 0 { return source, errRecordInput }
	err := tx.Where("user_id = ? AND id = ?", userID, sourceID).Take(&source).Error
	return source, err
}

// The key is authoritative even for deleted rows. Never fall back to matching
// title, URL or date; a mismatched key/row is a conflict, not a new create.
func readExternalRecordKey(tx *gorm.DB, userID, sourceID uint, externalID string) (model.RecordExternalKey, error) {
	var key model.RecordExternalKey
	err := tx.Unscoped().Where("user_id = ? AND source_id = ? AND external_id = ?", userID, sourceID, externalID).Take(&key).Error
	return key, err
}

func readExternalRecordRow(tx *gorm.DB, key model.RecordExternalKey) (recordRow, error) {
	spec, err := recordSpecFor(key.Kind)
	if err != nil || key.RecordID == 0 { return recordRow{}, errRecordConflict }
	row, err := readRecordRow(tx, spec, key.UserID, key.RecordID, true)
	if errors.Is(err, gorm.ErrRecordNotFound) { return recordRow{}, errRecordConflict }
	if err != nil { return recordRow{}, err }
	if row.SourceID == nil || *row.SourceID != key.SourceID || row.ExternalID == nil ||
		*row.ExternalID != key.ExternalID || row.SourceRevision < 1 || row.LocalRevision < 1 ||
		(row.DeletedAt != nil) != key.DeletedAt.Valid {
		return recordRow{}, errRecordConflict
	}
	return row, nil
}

// Read-only receipt lookup, including tombstones. Serialize the key + record
// reads with the same account lock as writes so the result cannot mix revisions.
func readExternalRecord(db *gorm.DB, userID, sourceID uint, externalID string) (externalRecordResult, error) {
	return readExternalRecordGuarded(db, userID, sourceID, externalID, nil)
}

func readExternalRecordGuarded(db *gorm.DB, userID, sourceID uint, externalID string, guard recordSourceGuard) (externalRecordResult, error) {
	var result externalRecordResult
	if !validExternalRecordID(externalID) { return result, errRecordInput }
	err := recordTransaction(db, userID, func(tx *gorm.DB, _ *time.Location) error {
		if guard != nil { if err := guard(tx); err != nil { return err } }
		if _, err := readExternalRecordSource(tx, userID, sourceID); err != nil { return err }
		if err:=rejectActionIdentityForRecord(tx,userID,sourceID,externalID);err!=nil{return err}
		key, err := readExternalRecordKey(tx, userID, sourceID, externalID)
		if err != nil { return err }
		row, err := readExternalRecordRow(tx, key)
		if err != nil { return err }
		status := "found"
		if row.DeletedAt != nil { status = "deleted" }
		result = externalRecordResult{Status: status, Kind: key.Kind, Record: row}
		return nil
	})
	if err != nil { return externalRecordResult{}, err }
	return result, nil
}

func sameExternalRecordDraft(row recordRow, draft recordDraft) bool {
	// Local fields are not source authority. Compare only the source payload.
	draft.LocalNote, draft.TagIDs = row.LocalNote, row.TagIDs
	return sameRecordDraft(row, draft)
}

func normalizeExternalRecordLinks(links []externalRecordLink) ([]externalRecordLink, error) {
	if len(links) > maxRecordLinks { return nil, errRecordInput }
	seen := make(map[externalRecordLink]bool, len(links))
	result := make([]externalRecordLink, 0, len(links))
	for _, link := range links {
		if _, err := recordTargetSpec(link.Kind); err != nil || link.ID == 0 { return nil, errRecordInput }
		if !seen[link] { result = append(result, link); seen[link] = true }
	}
	sort.Slice(result, func(i, j int) bool {
		if result[i].Kind != result[j].Kind { return result[i].Kind < result[j].Kind }
		return result[i].ID < result[j].ID
	})
	return result, nil
}

// All callers, including a future batch endpoint, must use this operation.
// Authentication/extra scopes for initial supplements belong to the API layer;
// it must never expose this internal operation directly to untrusted callers.
func upsertExternalRecord(db *gorm.DB, userID, sourceID uint, input externalRecordDraft) (externalRecordResult, error) {
	return upsertExternalRecordGuarded(db, userID, sourceID, input, nil)
}

// Guard runs inside the account-locked transaction, not merely at HTTP
// middleware entry. A revoked token cannot authorize a later batch item.
type recordSourceGuard func(*gorm.DB) error

func upsertExternalRecordGuarded(db *gorm.DB, userID, sourceID uint, input externalRecordDraft, guard recordSourceGuard) (externalRecordResult, error) {
	var result externalRecordResult
	spec, err := recordSpecFor(input.Kind)
	if err != nil || !validExternalRecordID(input.ExternalID) || sourceID == 0 ||
		(input.ExpectedSourceRevision != nil && *input.ExpectedSourceRevision < 0) {
		return result, errRecordInput
	}
	links, err := normalizeExternalRecordLinks(input.InitialLinks)
	if err != nil { return result, err }
	err = recordTransaction(db, userID, func(tx *gorm.DB, loc *time.Location) error {
		if guard != nil { if err := guard(tx); err != nil { return err } }
		source, err := readExternalRecordSource(tx, userID, sourceID)
		if err != nil { return err }
		if err:=rejectActionIdentityForRecord(tx,userID,sourceID,input.ExternalID);err!=nil{return err}
		now := time.Now().UTC().Truncate(time.Microsecond)
		d, err := validateRecordDraftFields(input.Kind, input.Draft, now, loc, false)
		if err != nil { return err }
		key, err := readExternalRecordKey(tx, userID, sourceID, input.ExternalID)
		if err == nil {
			if key.Kind != input.Kind { return errRecordConflict }
			row, err := readExternalRecordRow(tx, key)
			if err != nil { return err }
			if row.DeletedAt != nil { return errRecordDeleted }
			if sameExternalRecordDraft(row, d) {
				result = externalRecordResult{Status: "unchanged", Kind: input.Kind, Record: row}
				return nil
			}
			if source.DisabledAt != nil { return errRecordSourceDisabled }
			if input.ExpectedSourceRevision == nil || *input.ExpectedSourceRevision != row.SourceRevision {
				return errRecordConflict
			}
			if _, err := validateRecordDraft(input.Kind, d, now, loc); err != nil { return err }
			if err := checkRecordType(tx, userID, input.Kind, d.TypeID, d.TypeID == row.TypeID); err != nil { return err }
			values := recordValues(input.Kind, d)
			delete(values, "local_note")
			values["source_revision"] = row.SourceRevision + 1
			values["updated_at"] = now
			change := tx.Table(spec.table).Where("user_id = ? AND id = ? AND source_id = ? AND external_id = ? AND source_revision = ? AND deleted_at IS NULL",
				userID, row.ID, sourceID, input.ExternalID, row.SourceRevision).Updates(values)
			if change.Error != nil { return change.Error }
			if change.RowsAffected != 1 { return errRecordConflict }
			change = tx.Model(&model.RecordExternalKey{}).Where("user_id = ? AND source_id = ? AND external_id = ? AND kind = ? AND record_id = ?",
				userID, sourceID, input.ExternalID, input.Kind, row.ID).Update("updated_at", now)
			if change.Error != nil { return change.Error }
			if change.RowsAffected != 1 { return errRecordConflict }
			if input.Kind == model.RecordKindOutput {
				if err := syncOutputFact(tx, userID, row.ID, d.OccurredAt, false); err != nil { return err }
			}
			row, err = readExternalRecordRow(tx, key)
			if err != nil { return err }
			result = externalRecordResult{Status: "updated", Kind: input.Kind, Record: row}
			return nil
		}
		if !errors.Is(err, gorm.ErrRecordNotFound) { return err }
		// An inconsistent legacy or partially restored graph must not silently
		// create another record merely because its external key is absent.
		for _, table := range []string{"output_records", "summary_records"} {
			var count int64
			if err := tx.Table(table).Where("user_id = ? AND source_id = ? AND external_id = ?", userID, sourceID, input.ExternalID).Count(&count).Error; err != nil { return err }
			if count != 0 { return errRecordConflict }
		}
		if source.DisabledAt != nil { return errRecordSourceDisabled }
		if input.ExpectedSourceRevision != nil && *input.ExpectedSourceRevision != 0 { return errRecordConflict }
		if _, err := validateRecordDraft(input.Kind, d, now, loc); err != nil { return err }
		if err := checkRecordType(tx, userID, input.Kind, d.TypeID, false); err != nil { return err }
		if err := checkRecordTags(tx, userID, d.TagIDs); err != nil { return err }
		for _, link := range links {
			ok, err := recordTargetAvailable(tx, userID, link.Kind, link.ID, true)
			if err != nil { return err }
			if !ok { return gorm.ErrRecordNotFound }
		}
		var id uint
		if input.Kind == model.RecordKindOutput {
			row := model.OutputRecord{UserID: userID, TypeID: d.TypeID, Title: d.Title,
				Description: d.Description, OccurredAt: d.OccurredAt, OccurredDate: d.OccurredDate,
				SourceID: &sourceID, ExternalID: &input.ExternalID, SourceURL: d.SourceURL,
				LocalNote: d.LocalNote, SourceRevision: 1, LocalRevision: 1, CreatedAt: now, UpdatedAt: now}
			if err := tx.Create(&row).Error; err != nil { return err }
			id = row.ID
			if err := syncOutputFact(tx, userID, id, d.OccurredAt, false); err != nil { return err }
		} else {
			row := model.SummaryRecord{UserID: userID, TypeID: d.TypeID, Title: d.Title,
				ContentMarkdown: d.ContentMarkdown, PeriodStart: d.PeriodStart, PeriodEnd: d.PeriodEnd,
				RecordedAt: now, SourceID: &sourceID, ExternalID: &input.ExternalID, SourceURL: d.SourceURL,
				LocalNote: d.LocalNote, SourceRevision: 1, LocalRevision: 1, CreatedAt: now, UpdatedAt: now}
			if err := tx.Create(&row).Error; err != nil { return err }
			id = row.ID
		}
		key = model.RecordExternalKey{UserID: userID, SourceID: sourceID, ExternalID: input.ExternalID,
			Kind: input.Kind, RecordID: id, CreatedAt: now, UpdatedAt: now}
		if err := tx.Create(&key).Error; err != nil { return err }
		if err := replaceRecordTags(tx, spec, userID, id, d.TagIDs); err != nil { return err }
		for _, link := range links {
			if err := tx.Create(&model.RecordLink{UserID: userID, RecordKind: input.Kind,
				RecordID: id, TargetKind: link.Kind, TargetID: link.ID, CreatedAt: now}).Error; err != nil { return err }
		}
		row, err := readExternalRecordRow(tx, key)
		if err != nil { return err }
		result = externalRecordResult{Status: "created", Kind: input.Kind, Record: row}
		return nil
	})
	if err != nil { return externalRecordResult{}, err }
	return result, nil
}
