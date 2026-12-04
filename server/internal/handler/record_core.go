package handler

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strconv"
	"net/url"
	"sort"
	"strings"
	"time"
	"unicode/utf8"

	"golang.org/x/text/unicode/norm"
	"gorm.io/gorm"
	"gorm.io/gorm/clause"

	"slowlight/internal/model"
)

// Internal CRUD primitives. No HTTP routes are registered until the
// migration, backup and synchronization contracts are ready.
var (
	errRecordInput = errors.New("invalid record input")
	errRecordConflict = errors.New("record revision or request conflict")
	errRecordDeleted = errors.New("record deleted")
	errRecordOwnership = errors.New("source fields are read-only")
)

type recordDraft struct {
	TypeID uint
	Title string
	Description string
	OccurredAt *time.Time
	OccurredDate string
	ContentMarkdown string
	PeriodStart string
	PeriodEnd string
	SourceURL string
	LocalNote string
	TagIDs []uint
}

// The table names are selected only from fixed domain kinds, never user SQL.
type recordSpec struct {
	table string
	tags string
}

func recordSpecFor(kind string) (recordSpec, error) {
	switch kind {
	case model.RecordKindOutput:
		return recordSpec{"output_records", "output_record_tags"}, nil
	case model.RecordKindSummary:
		return recordSpec{"summary_records", "summary_record_tags"}, nil
	default:
		return recordSpec{}, errRecordInput
	}
}

func recordName(raw string) (string, error) {
	if !utf8.ValidString(raw) { return "", errRecordInput }
	trimmed := strings.TrimSpace(raw)
	if !recordNameInCommonUnicode(trimmed) { return "", errRecordInput }
	name := norm.NFC.String(trimmed)
	if name == "" || !utf8.ValidString(name) || utf8.RuneCountInString(name) > 50 || strings.ContainsRune(name, 0) {
		return "", errRecordInput
	}
	return name, nil
}

func recordText(value string, maxBytes int) bool {
	return utf8.ValidString(value) && len(value) <= maxBytes && !strings.ContainsRune(value, 0)
}

func recordDate(value string) bool {
	t, err := time.Parse("2006-01-02", value)
	return err == nil && t.Year() >= 1 && t.Format("2006-01-02") == value
}

func recordURL(value string) bool {
	if value == "" {
		return true
	}
	if !recordText(value,2048) || !(strings.HasPrefix(value,"http://") || strings.HasPrefix(value,"https://")) {
		return false
	}
	hexDigit := func(b byte) bool {
		return b >= '0' && b <= '9' || b >= 'a' && b <= 'f' || b >= 'A' && b <= 'F'
	}
	for i := 0; i < len(value); i++ {
		b := value[i]
		if b <= 0x20 || b == 0x7f || b == '\\' {
			return false
		}
		if b == '%' && (i+2 >= len(value) || !hexDigit(value[i+1]) || !hexDigit(value[i+2])) {
			return false
		}
	}
	u, err := url.Parse(value)
	return err == nil && (u.Scheme == "https" || u.Scheme == "http") && u.Hostname() != "" && u.User == nil
}

func recordTags(ids []uint) ([]uint, error) {
	if len(ids) > 64 {
		return nil, errRecordInput
	}
	seen := make(map[uint]bool, len(ids))
	out := make([]uint, 0, len(ids))
	for _, id := range ids {
		if id == 0 {
			return nil, errRecordInput
		}
		if !seen[id] {
			seen[id] = true
			out = append(out, id)
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i] < out[j] })
	return out, nil
}

func validateRecordDraft(kind string, d recordDraft, now time.Time, loc *time.Location) (recordDraft, error) {
	return validateRecordDraftFields(kind,d,now,loc,true)
}

// Existing request replay compares the original canonical payload, independent
// of a subsequently changed account timezone or clock. New writes still check time.
func validateRecordDraftFields(kind string, d recordDraft, now time.Time, loc *time.Location, checkTime bool) (recordDraft, error) {
	d.Title = strings.TrimSpace(d.Title)
	if d.TypeID == 0 || d.Title == "" || !recordText(d.Title, 800) ||
		utf8.RuneCountInString(d.Title) > 200 ||
		!recordURL(d.SourceURL) || !recordText(d.LocalNote, 256*1024) {
		return d, errRecordInput
	}
	var err error
	d.TagIDs, err = recordTags(d.TagIDs)
	if err != nil {
		return d, err
	}
	switch kind {
	case model.RecordKindOutput:
		if !recordDate(d.OccurredDate) || (checkTime && d.OccurredDate > now.In(loc).Format("2006-01-02")) ||
			!recordText(d.Description, 256*1024) ||
			d.ContentMarkdown != "" || d.PeriodStart != "" || d.PeriodEnd != "" {
			return d, errRecordInput
		}
		if d.OccurredAt != nil {
			// PostgreSQL timestamps have microsecond precision. Canonicalize
			// before comparison so equivalent replays do not create conflicts.
			at := d.OccurredAt.UTC().Truncate(time.Microsecond)
			if checkTime && (at.After(now) || at.In(loc).Format("2006-01-02") != d.OccurredDate) {
				return d, errRecordInput
			}
			d.OccurredAt = &at
		}
	case model.RecordKindSummary:
		if !recordDate(d.PeriodStart) || !recordDate(d.PeriodEnd) || d.PeriodEnd < d.PeriodStart ||
			strings.TrimSpace(d.ContentMarkdown) == "" || !recordText(d.ContentMarkdown, 256*1024) ||
			d.OccurredAt != nil || d.OccurredDate != "" || d.Description != "" {
			return d, errRecordInput
		}
	default:
		return d, errRecordInput
	}
	return d, nil
}

// All new-domain writers lock the account first, then record/type/tag rows.
// This serializes first creates and configuration changes for one account.
// Existing task/habit business handlers are deliberately untouched.
func recordTransaction(db *gorm.DB, userID uint, work func(*gorm.DB, *time.Location) error) error {
	if userID == 0 {
		return errRecordInput
	}
	return db.Transaction(func(tx *gorm.DB) error {
		var user model.User
		if err := tx.Clauses(clause.Locking{Strength:"UPDATE"}).
			Select("id", "timezone").Where("id = ?", userID).Take(&user).Error; err != nil {
			return err
		}
		return work(tx, model.UserLocation(user.Timezone))
	})
}

func checkRecordType(tx *gorm.DB, userID uint, kind string, id uint, allowDisabled bool) error {
	q := tx.Where("id = ? AND user_id = ? AND kind = ?", id, userID, kind)
	if !allowDisabled {
		q = q.Where("disabled_at IS NULL")
	}
	var typ model.RecordType
	return q.Clauses(clause.Locking{Strength:"UPDATE"}).Take(&typ).Error
}

func checkRecordTags(tx *gorm.DB, userID uint, ids []uint) error {
	if len(ids) == 0 {
		return nil
	}
	var tags []model.Tag
	if err := tx.Clauses(clause.Locking{Strength:"UPDATE"}).
		Where("user_id = ? AND id IN ?", userID, ids).Order("id ASC").Find(&tags).Error; err != nil {
		return err
	}
	if len(tags) != len(ids) {
		return errRecordInput
	}
	return nil
}

func replaceRecordTags(tx *gorm.DB, spec recordSpec, userID, id uint, ids []uint) error {
	if err := checkRecordTags(tx, userID, ids); err != nil {
		return err
	}
	if err := tx.Exec("DELETE FROM "+spec.tags+" WHERE record_id = ?", id).Error; err != nil {
		return err
	}
	for _, tagID := range ids {
		if err := tx.Table(spec.tags).Create(map[string]interface{}{"record_id":id,"tag_id":tagID}).Error; err != nil {
			return err
		}
	}
	return nil
}

type recordRow struct {
	ID uint
	TypeID uint
	Title string
	Description string
	OccurredAt *time.Time
	OccurredDate string
	ContentMarkdown string
	PeriodStart string
	PeriodEnd string
	RecordedAt *time.Time
	SourceID *uint
	ExternalID *string
	SourceURL string
	LocalNote string
	ClientRequestID *string
	RequestFingerprint *string `json:"-"`
	LocalRevision int
	SourceRevision int
	CreatedAt time.Time
	UpdatedAt time.Time
	DeletedAt *time.Time
	TagIDs []uint `gorm:"-"`
}

func readRecordRow(tx *gorm.DB, spec recordSpec, userID, id uint, includeDeleted bool) (recordRow,error) {
	var row recordRow
	q := tx.Table(spec.table).Where("user_id = ? AND id = ?", userID, id)
	if !includeDeleted {
		q = q.Where("deleted_at IS NULL")
	}
	if err := q.Take(&row).Error; err != nil {
		return row,err
	}
	err := tx.Table(spec.tags).Joins("JOIN tags ON tags.id = "+spec.tags+".tag_id").
		Where(spec.tags+".record_id = ? AND tags.user_id = ? AND tags.deleted_at IS NULL", id, userID).
		Order(spec.tags+".tag_id ASC").Pluck(spec.tags+".tag_id",&row.TagIDs).Error
	return row,err
}

func recordValues(kind string, d recordDraft) map[string]interface{} {
	values := map[string]interface{}{
		"type_id":d.TypeID,"title":d.Title,"source_url":d.SourceURL,"local_note":d.LocalNote,
	}
	if kind == model.RecordKindOutput {
		values["description"] = d.Description
		values["occurred_date"] = d.OccurredDate
		values["occurred_at"] = d.OccurredAt
	} else {
		values["content_markdown"] = d.ContentMarkdown
		values["period_start"] = d.PeriodStart
		values["period_end"] = d.PeriodEnd
	}
	return values
}

func sameRecordDraft(row recordRow, d recordDraft) bool {
	atEqual := row.OccurredAt == nil && d.OccurredAt == nil ||
		row.OccurredAt != nil && d.OccurredAt != nil && row.OccurredAt.Equal(*d.OccurredAt)
	if !atEqual || row.TypeID != d.TypeID || row.Title != d.Title ||
		row.Description != d.Description || row.OccurredDate != d.OccurredDate ||
		row.ContentMarkdown != d.ContentMarkdown || row.PeriodStart != d.PeriodStart ||
		row.PeriodEnd != d.PeriodEnd || row.SourceURL != d.SourceURL ||
		row.LocalNote != d.LocalNote || len(row.TagIDs) != len(d.TagIDs) {
		return false
	}
	for i, id := range row.TagIDs {
		if id != d.TagIDs[i] { return false }
	}
	return true
}

// Fingerprints are versioned, length-prefixed UTF-8 fields in fixed order.
// The caller supplies normalized fields and sorted, deduplicated tag IDs.
// IDs are in the writer's own database namespace, not portable sync IDs.
func recordRequestFingerprint(kind string, d recordDraft) string {
	at := ""
	if d.OccurredAt != nil {
		at = strconv.FormatInt(d.OccurredAt.UnixMicro(),10)
	}
	fields := []string{"v1",kind,strconv.FormatUint(uint64(d.TypeID),10),d.Title,d.Description,at,d.OccurredDate,d.ContentMarkdown,d.PeriodStart,d.PeriodEnd,d.SourceURL,d.LocalNote,strconv.Itoa(len(d.TagIDs))}
	for _, id := range d.TagIDs {
		fields = append(fields,strconv.FormatUint(uint64(id),10))
	}
	h := sha256.New()
	for _, field := range fields {
		h.Write([]byte(strconv.Itoa(len(field))+":"+field))
	}
	return "v1:"+hex.EncodeToString(h.Sum(nil))
}

// Date-only output has no fabricated event time. Read-side aggregation must
// include the authoritative output row independently of BehaviorEvent.
func syncOutputFact(tx *gorm.DB, userID, id uint, at *time.Time, deleted bool) error {
	q := tx.Model(&model.BehaviorEvent{}).Where(
		"user_id = ? AND entity_type = ? AND entity_id = ? AND event_type = ?",
		userID, "output", id, "output_created")
	if err := q.Update("is_deleted", true).Error; err != nil { return err }
	if deleted || at == nil { return nil }
	var existing model.BehaviorEvent
	err := tx.Where("user_id = ? AND entity_type = ? AND entity_id = ? AND event_type = ?",
		userID,"output",id,"output_created").Order("id ASC").Take(&existing).Error
	if errors.Is(err,gorm.ErrRecordNotFound) {
		return tx.Create(&model.BehaviorEvent{
			UserID:userID, EntityType:"output", EntityID:id,
			EventType:"output_created", OccurredAt:*at,
		}).Error
	}
	if err != nil { return err }
	return tx.Model(&existing).Updates(map[string]interface{}{"occurred_at":*at,"is_deleted":false}).Error
}

// createManualRecord is internal; the caller cannot supply source ownership,
// IDs, versions or server timestamps. A stable request key is mandatory.
func createManualRecord(db *gorm.DB, userID uint, kind, requestID string, draft recordDraft) (recordRow,error) {
	spec, err := recordSpecFor(kind)
	if err != nil || requestID == "" || strings.TrimSpace(requestID) != requestID || !recordText(requestID,100) {
		return recordRow{},errRecordInput
	}
	var result recordRow
	err = recordTransaction(db,userID,func(tx *gorm.DB,loc *time.Location) error {
		now := time.Now().UTC()
		d,err := validateRecordDraftFields(kind,draft,now,loc,false)
		if err != nil { return err }
		fingerprint := recordRequestFingerprint(kind,d)
		var prior recordRow
		err = tx.Table(spec.table).Where("user_id = ? AND client_request_id = ?",userID,requestID).Take(&prior).Error
		if err == nil {
			if prior.DeletedAt != nil { return errRecordDeleted }
			prior,err = readRecordRow(tx,spec,userID,prior.ID,false)
			if err != nil { return err }
			// Legacy rows without a fingerprint retain conservative replay rules.
			// Never derive the original fingerprint from an edited row.
			if prior.SourceID != nil { return errRecordConflict }
			if prior.RequestFingerprint != nil {
				if *prior.RequestFingerprint != fingerprint { return errRecordConflict }
			} else if prior.LocalRevision != 1 || !sameRecordDraft(prior,d) { return errRecordConflict }
			result = prior
			return nil
		}
		if !errors.Is(err,gorm.ErrRecordNotFound) { return err }
		if _,err := validateRecordDraft(kind,d,now,loc); err != nil { return err }
		if err := checkRecordType(tx,userID,kind,d.TypeID,false); err != nil { return err }
		if err := checkRecordTags(tx,userID,d.TagIDs); err != nil { return err }
		var id uint
		if kind == model.RecordKindOutput {
			row := model.OutputRecord{UserID:userID,TypeID:d.TypeID,Title:d.Title,Description:d.Description,
				OccurredAt:d.OccurredAt,OccurredDate:d.OccurredDate,SourceURL:d.SourceURL,LocalNote:d.LocalNote,ClientRequestID:&requestID,RequestFingerprint:&fingerprint}
			if err := tx.Create(&row).Error; err != nil { return err }
			id = row.ID
			if err := syncOutputFact(tx,userID,id,d.OccurredAt,false); err != nil { return err }
		} else {
			row := model.SummaryRecord{UserID:userID,TypeID:d.TypeID,Title:d.Title,ContentMarkdown:d.ContentMarkdown,
				PeriodStart:d.PeriodStart,PeriodEnd:d.PeriodEnd,RecordedAt:now,SourceURL:d.SourceURL,LocalNote:d.LocalNote,ClientRequestID:&requestID,RequestFingerprint:&fingerprint}
			if err := tx.Create(&row).Error; err != nil { return err }
			id = row.ID
		}
		if err := replaceRecordTags(tx,spec,userID,id,d.TagIDs); err != nil { return err }
		result,err = readRecordRow(tx,spec,userID,id,false)
		return err
	})
	return result,err
}

func getRecord(db *gorm.DB,userID uint,kind string,id uint) (recordRow,error) {
	spec,err := recordSpecFor(kind)
	if err != nil || userID == 0 || id == 0 { return recordRow{},errRecordInput }
	return readRecordRow(db,spec,userID,id,false)
}

// editManualRecord takes a full validated draft; future HTTP PATCH/PUT must
// merge explicitly supplied fields first, without implicitly clearing data.
func editManualRecord(db *gorm.DB,userID uint,kind string,id uint,expected int,draft recordDraft) (recordRow,error) {
	spec,err := recordSpecFor(kind)
	if err != nil || id == 0 || expected < 1 { return recordRow{},errRecordInput }
	var result recordRow
	err = recordTransaction(db,userID,func(tx *gorm.DB,loc *time.Location) error {
		row,err := readRecordRow(tx,spec,userID,id,false)
		if err != nil { return err }
		if row.SourceID != nil { return errRecordOwnership }
		if row.LocalRevision != expected { return errRecordConflict }
		d,err := validateRecordDraft(kind,draft,time.Now(),loc)
		if err != nil { return err }
		if err := checkRecordType(tx,userID,kind,d.TypeID,d.TypeID == row.TypeID); err != nil { return err }
		if sameRecordDraft(row,d) { result=row; return nil }
		if err := replaceRecordTags(tx,spec,userID,id,d.TagIDs); err != nil { return err }
		values := recordValues(kind,d)
		values["local_revision"] = expected+1
		values["updated_at"] = time.Now().UTC()
		change := tx.Table(spec.table).Where("user_id = ? AND id = ? AND local_revision = ? AND source_id IS NULL AND deleted_at IS NULL",userID,id,expected).Updates(values)
		if change.Error != nil { return change.Error }
		if change.RowsAffected != 1 { return errRecordConflict }
		if kind == model.RecordKindOutput {
			if err := syncOutputFact(tx,userID,id,d.OccurredAt,false); err != nil { return err }
		}
		result,err = readRecordRow(tx,spec,userID,id,false)
		return err
	})
	return result,err
}

// Local supplements have a separate mutation shape and version. Even for
// external records this function cannot change source-owned fields.
func editRecordSupplement(db *gorm.DB,userID uint,kind string,id uint,expected int,note string,tagIDs []uint) (recordRow,error) {
	spec,err := recordSpecFor(kind)
	ids,tagsErr := recordTags(tagIDs)
	if err != nil || tagsErr != nil || id == 0 || expected < 1 || !recordText(note,256*1024) { return recordRow{},errRecordInput }
	var result recordRow
	err = recordTransaction(db,userID,func(tx *gorm.DB,_ *time.Location) error {
		row,err := readRecordRow(tx,spec,userID,id,false)
		if err != nil { return err }
		if row.LocalRevision != expected { return errRecordConflict }
		if err := replaceRecordTags(tx,spec,userID,id,ids); err != nil { return err }
		change := tx.Table(spec.table).Where("user_id = ? AND id = ? AND local_revision = ? AND deleted_at IS NULL",userID,id,expected).
			Updates(map[string]interface{}{"local_note":note,"local_revision":expected+1,"updated_at":time.Now().UTC()})
		if change.Error != nil { return change.Error }
		if change.RowsAffected != 1 { return errRecordConflict }
		result,err = readRecordRow(tx,spec,userID,id,false)
		return err
	})
	return result,err
}

// Both revisions are required for deletion/restoration; external identity
// is kept with its tombstone, and a restore never changes the record ID.
func setRecordDeleted(db *gorm.DB,userID uint,kind string,id uint,localRevision,sourceRevision int,deleted bool) (recordRow,error) {
	spec,err := recordSpecFor(kind)
	if err != nil || id == 0 || localRevision < 1 || sourceRevision < 0 { return recordRow{},errRecordInput }
	var result recordRow
	err = recordTransaction(db,userID,func(tx *gorm.DB,_ *time.Location) error {
		row,err := readRecordRow(tx,spec,userID,id,true)
		if err != nil { return err }
		if row.LocalRevision != localRevision || row.SourceRevision != sourceRevision { return errRecordConflict }
		if (row.DeletedAt != nil) == deleted { result=row; return nil }
		now := time.Now().UTC()
		var stamp *time.Time
		if deleted { stamp=&now } else {
			if err := checkRecordType(tx,userID,kind,row.TypeID,true); err != nil { return err }
			if err := checkRecordTags(tx,userID,row.TagIDs); err != nil { return err }
		}
		if row.SourceID != nil {
			var source model.RecordSource
			if err := tx.Where("id = ? AND user_id = ?",*row.SourceID,userID).Take(&source).Error; err != nil { return err }
			if row.ExternalID == nil { return errRecordConflict }
			keyQuery := tx.Unscoped().Model(&model.RecordExternalKey{}).
				Where("user_id = ? AND source_id = ? AND external_id = ? AND kind = ? AND record_id = ?",userID,*row.SourceID,*row.ExternalID,kind,id)
			if deleted { keyQuery=keyQuery.Where("deleted_at IS NULL") } else { keyQuery=keyQuery.Where("deleted_at IS NOT NULL") }
			change := keyQuery.Updates(map[string]interface{}{"deleted_at":stamp,"updated_at":now})
			if change.Error != nil { return change.Error }
			if change.RowsAffected != 1 { return errRecordConflict }
		}
		values := map[string]interface{}{"deleted_at":stamp,"updated_at":now,"local_revision":localRevision+1}
		// Invalidate a pre-delete source write after explicit restore.
		if !deleted && row.SourceID != nil { values["source_revision"]=sourceRevision+1 }
		change := tx.Table(spec.table).Where("user_id = ? AND id = ? AND local_revision = ? AND source_revision = ?",userID,id,localRevision,sourceRevision).Updates(values)
		if change.Error != nil { return change.Error }
		if change.RowsAffected != 1 { return errRecordConflict }
		if kind == model.RecordKindOutput {
			if err := syncOutputFact(tx,userID,id,row.OccurredAt,deleted); err != nil { return err }
		}
		result,err = readRecordRow(tx,spec,userID,id,true)
		return err
	})
	return result,err
}


// readRecordByRequest reconciles an uncertain create without issuing a new
// mutation. It also returns tombstone status and the current versions.
func readRecordByRequest(db *gorm.DB,userID uint,kind,requestID string) (recordRow,error) {
	spec,err:=recordSpecFor(kind)
	if err!=nil || userID==0 || requestID=="" || strings.TrimSpace(requestID)!=requestID || !recordText(requestID,100) { return recordRow{},errRecordInput }
	var row recordRow
	if err:=db.Table(spec.table).Where("user_id = ? AND client_request_id = ? AND source_id IS NULL",userID,requestID).Select("id").Take(&row).Error; err!=nil { return recordRow{},err }
	return readRecordRow(db,spec,userID,row.ID,true)
}

// The basic list is bounded and omits large bodies; detail reads remain
// explicit. Date/period filters and the integrated review query follow.
type recordListItem struct {
	ID uint
	TypeID uint
	Title string
	SourceID *uint
	LocalRevision int
	SourceRevision int
	CreatedAt time.Time
	UpdatedAt time.Time
}

func listRecords(db *gorm.DB,userID uint,kind string,beforeID uint,limit int) ([]recordListItem,error) {
	spec,err:=recordSpecFor(kind)
	if err!=nil || userID==0 || limit<1 || limit>100 { return nil,errRecordInput }
	rows:=make([]recordListItem,0)
	q:=db.Table(spec.table).Select("id,type_id,title,source_id,local_revision,source_revision,created_at,updated_at").
		Where("user_id = ? AND deleted_at IS NULL",userID)
	if beforeID!=0 { q=q.Where("id < ?",beforeID) }
	err=q.Order("id DESC").Limit(limit).Find(&rows).Error
	return rows,err
}
