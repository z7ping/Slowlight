package handler

import (
	"errors"
	"time"

	"gorm.io/gorm"

	"slowlight/internal/model"
)

// Configuration remains private until new-domain routes are enabled.
// Names are NFC-normalized, trimmed and case-sensitive.
type recordTypeDraft struct {
	Name string
	Icon string
	Color string
	SortOrder int
	Disabled bool
}

func saveRecordType(db *gorm.DB,userID uint,kind string,id uint,expected int,draft recordTypeDraft) (model.RecordType,error) {
	var result model.RecordType
	name,err := recordName(draft.Name)
	color,validVisual := normalizeRecordTypeVisual(draft.Icon,draft.Color)
	if _,kindErr := recordSpecFor(kind); kindErr != nil || err != nil || !validVisual ||
		draft.SortOrder < 0 || (id == 0 && expected != 0) || (id != 0 && expected < 1) {
		return result,errRecordInput
	}
	draft.Color=color
	err = recordTransaction(db,userID,func(tx *gorm.DB,_ *time.Location) error {
		var current model.RecordType
		if id != 0 {
			if err := tx.Where("user_id = ? AND kind = ? AND id = ?",userID,kind,id).Take(&current).Error; err != nil { return err }
			if current.Revision != expected { return errRecordConflict }
		}
		var duplicate model.RecordType
		err := tx.Where("user_id = ? AND kind = ? AND name = ? AND id <> ?",userID,kind,name,id).Take(&duplicate).Error
		if err == nil { return errRecordConflict }
		if !errors.Is(err,gorm.ErrRecordNotFound) { return err }
		now := time.Now().UTC()
		var disabledAt *time.Time
		if draft.Disabled {
			disabledAt=current.DisabledAt
			if disabledAt == nil { disabledAt=&now }
		}
		if id == 0 {
			result=model.RecordType{UserID:userID,Kind:kind,Name:name,Icon:draft.Icon,Color:draft.Color,SortOrder:draft.SortOrder,DisabledAt:disabledAt}
			return tx.Create(&result).Error
		}
		if current.Name==name && current.Icon==draft.Icon && current.Color==draft.Color &&
			current.SortOrder==draft.SortOrder && (current.DisabledAt!=nil)==draft.Disabled {
			result=current
			return nil
		}
		update := tx.Model(&model.RecordType{}).Where("user_id = ? AND id = ? AND kind = ? AND revision = ?",userID,id,kind,expected).
			Updates(map[string]interface{}{"name":name,"icon":draft.Icon,"color":draft.Color,"sort_order":draft.SortOrder,"disabled_at":disabledAt,"revision":expected+1,"updated_at":now})
		if update.Error != nil { return update.Error }
		if update.RowsAffected != 1 { return errRecordConflict }
		return tx.Where("user_id = ? AND id = ?",userID,id).Take(&result).Error
	})
	return result,err
}

func listRecordTypes(db *gorm.DB,userID uint,kind string) ([]model.RecordType,error) {
	rows:=make([]model.RecordType,0)
	if _,err:=recordSpecFor(kind); err!=nil || userID==0 { return nil,errRecordInput }
	err:=db.Where("user_id = ? AND kind = ?",userID,kind).Order("sort_order ASC, id ASC").Find(&rows).Error
	return rows,err
}

func saveRecordSource(db *gorm.DB,userID,id uint,expected int,rawName string,disabled bool) (model.RecordSource,error) {
	var result model.RecordSource
	name,err:=recordName(rawName)
	if err!=nil || (id==0 && expected!=0) || (id!=0 && expected<1) { return result,errRecordInput }
	err=recordTransaction(db,userID,func(tx *gorm.DB,_ *time.Location) error {
		var current model.RecordSource
		if id!=0 {
			if err:=tx.Where("user_id = ? AND id = ?",userID,id).Take(&current).Error; err!=nil { return err }
			if current.Revision!=expected { return errRecordConflict }
		}
		var duplicate model.RecordSource
		err:=tx.Where("user_id = ? AND name = ? AND id <> ?",userID,name,id).Take(&duplicate).Error
		if err==nil { return errRecordConflict }
		if !errors.Is(err,gorm.ErrRecordNotFound) { return err }
		now:=time.Now().UTC()
		var disabledAt *time.Time
		if disabled {
			disabledAt=current.DisabledAt
			if disabledAt==nil { disabledAt=&now }
		}
		if id==0 {
			result=model.RecordSource{UserID:userID,Name:name,DisabledAt:disabledAt}
			return tx.Create(&result).Error
		}
		if current.Name==name && (current.DisabledAt!=nil)==disabled { result=current; return nil }
		update:=tx.Model(&model.RecordSource{}).Where("user_id = ? AND id = ? AND revision = ?",userID,id,expected).
			Updates(map[string]interface{}{"name":name,"disabled_at":disabledAt,"revision":expected+1,"updated_at":now})
		if update.Error!=nil { return update.Error }
		if update.RowsAffected!=1 { return errRecordConflict }
		return tx.Where("user_id = ? AND id = ?",userID,id).Take(&result).Error
	})
	return result,err
}

func listRecordSources(db *gorm.DB,userID uint) ([]model.RecordSource,error) {
	if userID==0 { return nil,errRecordInput }
	rows:=make([]model.RecordSource,0)
	err:=db.Where("user_id = ?",userID).Order("id ASC").Find(&rows).Error
	return rows,err
}
