package handler

import (
	"errors"
	"time"

	"gorm.io/gorm"
	"gorm.io/gorm/clause"

	"slowlight/internal/model"
)

var errRecordTagInUse = errors.New("tag is referenced by output or summary records")
var errRecordTagScope = errors.New("integration scope does not cover record tag mutations")

// recordTagUndoEntry stores the original local revision, not a copy of
// source-owned fields. Deleted records are included in the explicit impact.
type recordTagUndoEntry struct {
	Kind string `json:"kind"`
	RecordID uint `json:"record_id"`
	Revision int `json:"revision"`
}

func lockCanonicalRecordTag(tx *gorm.DB, userID, tagID uint) error {
	var tag model.Tag
	return tx.Clauses(clause.Locking{Strength: "UPDATE"}).
		Where("user_id = ? AND id = ?", userID, tagID).Take(&tag).Error
}

// Ordinary tag deletion remains fail-closed until its own confirmation
// and undo path covers the new domain.
func guardRecordTagDeletion(tx *gorm.DB, userID, tagID uint) error {
	if err := lockCanonicalRecordTag(tx, userID, tagID); err != nil {
		return err
	}
	for _, kind := range []string{model.RecordKindOutput, model.RecordKindSummary} {
		spec, err := recordSpecFor(kind)
		if err != nil { return err }
		var count int64
		if err := tx.Table(spec.tags).
			Joins("JOIN " + spec.table + " ON " + spec.table + ".id = " + spec.tags + ".record_id").
			Where(spec.tags+".tag_id = ? AND "+spec.table+".user_id = ?", tagID, userID).
			Count(&count).Error; err != nil {
			return err
		}
		if count > 0 { return errRecordTagInUse }
	}
	return nil
}

// Caller holds the account lock and canonical tag lock. Include tombstones:
// the user confirms removal of historical associations as well as live ones.
func captureRecordTagUndo(tx *gorm.DB, userID, tagID uint) ([]recordTagUndoEntry, error) {
	result := make([]recordTagUndoEntry, 0)
	for _, kind := range []string{model.RecordKindOutput, model.RecordKindSummary} {
		spec, err := recordSpecFor(kind)
		if err != nil { return nil, err }
		var rows []struct { RecordID uint; Revision int }
		if err := tx.Table(spec.table+" AS records").
			Select("records.id AS record_id, records.local_revision AS revision").
			Joins("JOIN "+spec.tags+" AS links ON links.record_id = records.id").
			Where("records.user_id = ? AND links.tag_id = ?", userID, tagID).
			Order("records.id ASC").Scan(&rows).Error; err != nil {
			return nil, err
		}
		for _, row := range rows {
			result = append(result, recordTagUndoEntry{Kind:kind, RecordID:row.RecordID, Revision:row.Revision})
		}
	}
	return result, nil
}

// Both delete and undo use the same per-record CAS. A stale receipt must
// roll back the entire label restoration rather than overwrite a newer edit.
// Source revisions, source fields and tombstones are never changed here.
func applyRecordTagUndo(tx *gorm.DB, userID, tagID uint, entries []recordTagUndoEntry, restore bool) error {
	if len(entries) == 0 { return nil }
	if err := lockCanonicalRecordTag(tx, userID, tagID); err != nil { return err }
	now := time.Now().UTC()
	for _, entry := range entries {
		spec, err := recordSpecFor(entry.Kind)
		if err != nil || entry.RecordID == 0 || entry.Revision < 1 { return errRecordConflict }
		expected := entry.Revision
		if restore { expected++ }
		change := tx.Table(spec.table).
			Where("user_id = ? AND id = ? AND local_revision = ?", userID, entry.RecordID, expected).
			Updates(map[string]interface{}{"local_revision":expected+1,"updated_at":now})
		if change.Error != nil { return change.Error }
		if change.RowsAffected != 1 { return errRecordConflict }
		if restore {
			if err := tx.Table(spec.tags).Create(map[string]interface{}{"record_id":entry.RecordID,"tag_id":tagID}).Error; err != nil { return err }
		} else {
			removed := tx.Exec("DELETE FROM "+spec.tags+" WHERE record_id = ? AND tag_id = ?", entry.RecordID, tagID)
			if removed.Error != nil { return removed.Error }
			if removed.RowsAffected != 1 { return errRecordConflict }
		}
	}
	return nil
}
