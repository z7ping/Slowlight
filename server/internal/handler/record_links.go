package handler

import (
	"errors"
	"time"

	"gorm.io/gorm"
	"gorm.io/gorm/clause"

	"slowlight/internal/model"
)

const maxRecordLinks = 64

// A target is resolved through the existing canonical association catalog.
// Only these three existing domains are valid; no action on the target is taken.
func recordTargetSpec(kind string) (tagLinkSpec, error) {
	switch kind {
	case "task", "habit", "session":
		spec, ok := resolveTagLinkSpec(kind)
		if ok {
			return spec, nil
		}
	}
	return tagLinkSpec{}, errRecordInput
}

func recordTargetAvailable(tx *gorm.DB, userID uint, kind string, id uint, lock bool) (bool, error) {
	spec, err := recordTargetSpec(kind)
	if err != nil || id == 0 {
		return false, errRecordInput
	}
	q := tx.Table(spec.table).Select("id").Where("id = ? AND user_id = ?", id, userID)
	if spec.hasSoftDelete {
		q = q.Where("deleted_at IS NULL")
	}
	if lock {
		q = q.Clauses(clause.Locking{Strength: "UPDATE"})
	}
	var row struct{ ID uint }
	err = q.Take(&row).Error
	if errors.Is(err, gorm.ErrRecordNotFound) {
		return false, nil
	}
	return err == nil, err
}

type recordLinkView struct {
	Kind      string `json:"kind"`
	ID        uint `json:"id"`
	Available bool `json:"available"`
}

func listRecordLinks(db *gorm.DB, userID uint, kind string, id uint) ([]recordLinkView, error) {
	spec, err := recordSpecFor(kind)
	if err != nil || userID == 0 || id == 0 {
		return nil, errRecordInput
	}
	if _, err := readRecordRow(db, spec, userID, id, false); err != nil {
		return nil, err
	}
	var links []model.RecordLink
	if err := db.Where("user_id = ? AND record_kind = ? AND record_id = ?", userID, kind, id).
		Order("target_kind ASC, target_id ASC").Limit(maxRecordLinks + 1).Find(&links).Error; err != nil {
		return nil, err
	}
	if len(links) > maxRecordLinks {
		return nil, errRecordConflict
	}
	result := make([]recordLinkView, 0, len(links))
	for _, link := range links {
		available, err := recordTargetAvailable(db, userID, link.TargetKind, link.TargetID, false)
		if err != nil {
			return nil, err
		}
		result = append(result, recordLinkView{Kind: link.TargetKind, ID: link.TargetID, Available: available})
	}
	return result, nil
}

// Explicit single-link mutation. Detaching a missing target is permitted.
// No-op retries with the current revision do not advance that revision.
// Neither the source-owned fields nor the linked business record is mutated.
func setRecordLink(db *gorm.DB, userID uint, kind string, id uint, expected int, targetKind string, targetID uint, attached bool) (recordRow, error) {
	spec, err := recordSpecFor(kind)
	_, targetErr := recordTargetSpec(targetKind)
	if err != nil || targetErr != nil || id == 0 || targetID == 0 || expected < 1 {
		return recordRow{}, errRecordInput
	}
	var result recordRow
	err = recordTransaction(db, userID, func(tx *gorm.DB, _ *time.Location) error {
		row, err := readRecordRow(tx, spec, userID, id, false)
		if err != nil {
			return err
		}
		if row.LocalRevision != expected {
			return errRecordConflict
		}
		owner := func() *gorm.DB {
			return tx.Where("user_id = ? AND record_kind = ? AND record_id = ?", userID, kind, id)
		}
		match := func() *gorm.DB {
			return owner().Where("target_kind = ? AND target_id = ?", targetKind, targetID)
		}
		var existing model.RecordLink
		err = match().Take(&existing).Error
		if err != nil && !errors.Is(err, gorm.ErrRecordNotFound) {
			return err
		}
		exists := err == nil
		if exists == attached {
			result = row
			return nil
		}
		if attached {
			var count int64
			if err := owner().Model(&model.RecordLink{}).Count(&count).Error; err != nil {
				return err
			}
			if count >= maxRecordLinks {
				return errRecordInput
			}
			available, err := recordTargetAvailable(tx, userID, targetKind, targetID, true)
			if err != nil {
				return err
			}
			if !available {
				return gorm.ErrRecordNotFound
			}
			if err := tx.Create(&model.RecordLink{
				UserID: userID, RecordKind: kind, RecordID: id, TargetKind: targetKind, TargetID: targetID,
			}).Error; err != nil {
				return err
			}
		} else {
			change := match().Delete(&model.RecordLink{})
			if change.Error != nil {
				return change.Error
			}
			if change.RowsAffected != 1 {
				return errRecordConflict
			}
		}
		change := tx.Table(spec.table).Where("user_id = ? AND id = ? AND local_revision = ? AND deleted_at IS NULL", userID, id, expected).
			Updates(map[string]interface{}{"local_revision": expected + 1, "updated_at": time.Now().UTC()})
		if change.Error != nil {
			return change.Error
		}
		if change.RowsAffected != 1 {
			return errRecordConflict
		}
		result, err = readRecordRow(tx, spec, userID, id, false)
		return err
	})
	return result, err
}
