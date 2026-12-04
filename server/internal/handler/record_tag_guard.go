package handler

import (
	"errors"

	"gorm.io/gorm"
	"gorm.io/gorm/clause"

	"slowlight/internal/model"
)

var errRecordTagInUse = errors.New("tag is referenced by output or summary records")

// Transitional fail-closed guard for old deletion contracts that do not
// confirm or snapshot the two new reference kinds. Include tombstones so
// restoring a record cannot silently lose its original tags.
// Lock the canonical tag before reading references, as record writers do.
func guardRecordTagDeletion(tx *gorm.DB, userID, tagID uint) error {
	var tag model.Tag
	if err := tx.Clauses(clause.Locking{Strength: "UPDATE"}).
		Where("user_id = ? AND id = ?", userID, tagID).Take(&tag).Error; err != nil {
		return err
	}
	for _, spec := range []recordSpec{
		{"output_records", "output_record_tags"},
		{"summary_records", "summary_record_tags"},
	} {
		var count int64
		err := tx.Table(spec.tags).
			Joins("JOIN " + spec.table + " ON " + spec.table + ".id = " + spec.tags + ".record_id").
			Where(spec.tags+".tag_id = ? AND "+spec.table+".user_id = ?", tagID, userID).
			Count(&count).Error
		if err != nil {
			return err
		}
		if count > 0 {
			return errRecordTagInUse
		}
	}
	return nil
}
