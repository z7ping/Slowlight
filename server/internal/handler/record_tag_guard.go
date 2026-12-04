package handler

import (
	"errors"
	"time"

	"gorm.io/gorm"
	"gorm.io/gorm/clause"

	"slowlight/internal/model"
)

var errRecordTagInUse = errors.New("tag is referenced by output or summary records")

// Capture tombstone references too: a deleted record can be explicitly restored.
// All mutation callers hold the account lock (recordTransaction).
type recordTagUndoRef struct {
	Kind string `json:"kind"`
	RecordID uint `json:"record_id"`
	Revision int `json:"revision"`
}

func lockCanonicalTag(tx *gorm.DB, userID, tagID uint) error {
	var tag model.Tag
	return tx.Clauses(clause.Locking{Strength:"UPDATE"}).
		Where("user_id = ? AND id = ?",userID,tagID).Take(&tag).Error
}

func captureRecordTagRefs(tx *gorm.DB,userID,tagID uint) ([]recordTagUndoRef,error) {
	refs:=make([]recordTagUndoRef,0)
	for _,kind:=range []string{model.RecordKindOutput,model.RecordKindSummary} {
		spec,_:=recordSpecFor(kind)
		var rows []recordTagUndoRef
		if err:=tx.Table(spec.tags).
			Select("records.id AS record_id, records.local_revision AS revision").
			Joins("JOIN "+spec.table+" records ON records.id = "+spec.tags+".record_id").
			Where(spec.tags+".tag_id = ? AND records.user_id = ?",tagID,userID).
			Order("records.id ASC").Scan(&rows).Error;err!=nil{return nil,err}
		var all int64
		if err:=tx.Table(spec.tags).Where("tag_id = ?",tagID).Count(&all).Error;err!=nil{return nil,err}
		// Corrupt/orphaned/foreign associations cannot be silently discarded.
		if all!=int64(len(rows)){return nil,errRecordTagInUse}
		for _,row:=range rows{row.Kind=kind;refs=append(refs,row)}
	}
	return refs,nil
}

func guardRecordTagDeletion(tx *gorm.DB,userID,tagID uint) error {
	if err:=lockCanonicalTag(tx,userID,tagID);err!=nil{return err}
	refs,err:=captureRecordTagRefs(tx,userID,tagID)
	if err!=nil{return err}
	if len(refs)>0{return errRecordTagInUse}
	return nil
}

func mutateRecordTagRefs(tx *gorm.DB,userID,tagID uint,refs []recordTagUndoRef,restore bool) error {
	now:=time.Now().UTC()
	for _,ref:=range refs {
		spec,err:=recordSpecFor(ref.Kind)
		if err!=nil||ref.RecordID==0||ref.Revision<1{return errDeletionUndoUnavailable}
		expected:=ref.Revision
		if restore{expected++}
		// No overwriting of a record changed after the original detach.
		r:=tx.Table(spec.table).Where("user_id = ? AND id = ? AND local_revision = ?",userID,ref.RecordID,expected).
			Updates(map[string]interface{}{"local_revision":expected+1,"updated_at":now})
		if r.Error!=nil{return r.Error}
		if r.RowsAffected!=1{return errDeletionUndoUnavailable}
		if restore {
			if err:=tx.Table(spec.tags).Create(map[string]interface{}{"record_id":ref.RecordID,"tag_id":tagID}).Error;err!=nil{return err}
		}else{
			r:=tx.Exec("DELETE FROM "+spec.tags+" WHERE record_id = ? AND tag_id = ?",ref.RecordID,tagID)
			if r.Error!=nil{return r.Error}
			if r.RowsAffected!=1{return errDeletionUndoUnavailable}
		}
	}
	return nil
}
