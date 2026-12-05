package handler

import (
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
	"time"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
	"slowlight/internal/model"
)

var errManagedTag = errors.New("managed canonical tag")

func guardOrdinaryTag(tx *gorm.DB,userID,id uint) error {
	if err:=lockCanonicalRecordTag(tx,userID,id);err!=nil{return err}
	var count int64
	if err:=tx.Model(&model.LegacySystemTagAlias{}).Where("tag_id = ?",id).Count(&count).Error;err!=nil{return err}
	if count!=0{return errManagedTag}
	return nil
}

func ordinaryTagImpact(snap *systemTagDeletionSnapshot) systemTagUsage {
	result:=systemTagUsage{Tasks:int64(len(snap.TaskLinks)),Habits:int64(len(snap.HabitLinks)),Sessions:int64(len(snap.SessionLinks)),Reflections:int64(len(snap.ReflectionLinks))}
	for _,link:=range snap.RecordLinks {
		if link.Kind==model.RecordKindOutput {result.Outputs++} else if link.Kind==model.RecordKindSummary {result.Summaries++}
	}
	return result
}

// Count all links including historical parents. Reject foreign/orphan links
// instead of silently removing or restoring a relation outside this account.
func validateCanonicalTagParents(tx *gorm.DB,userID,id uint) error {
	for _,kind:=range []string{"task","habit","session","reflection"} {
		spec,_:=resolveTagLinkSpec(kind)
		var total,owned int64
		if err:=tx.Table(spec.links).Where("tag_id = ?",id).Count(&total).Error;err!=nil{return err}
		if err:=tx.Table(spec.links+" AS links").Joins("JOIN "+spec.table+" AS records ON records.id = links."+spec.foreignKey).Where("links.tag_id = ? AND records.user_id = ?",id,userID).Count(&owned).Error;err!=nil{return err}
		if total!=owned{return errRecordConflict}
	}
	for _,kind:=range []string{model.RecordKindOutput,model.RecordKindSummary} {
		spec,_:=recordSpecFor(kind)
		var total,owned int64
		if err:=tx.Table(spec.tags).Where("tag_id = ?",id).Count(&total).Error;err!=nil{return err}
		if err:=tx.Table(spec.tags+" AS links").Joins("JOIN "+spec.table+" AS records ON records.id = links.record_id").Where("links.tag_id = ? AND records.user_id = ?",id,userID).Count(&owned).Error;err!=nil{return err}
		if total!=owned{return errRecordConflict}
	}
	return nil
}

func readOrdinaryTagSnapshot(tx *gorm.DB,userID,id uint)(systemTagDeletionSnapshot,error){
	snap:=systemTagDeletionSnapshot{CanonicalID:id,CanonicalDeleted:true}
	if err:=guardOrdinaryTag(tx,userID,id);err!=nil{return snap,err}
	if err:=validateCanonicalTagParents(tx,userID,id);err!=nil{return snap,err}
	err:=captureCanonicalTagLinks(tx,userID,&snap)
	return snap,err
}

func respondOrdinaryTagError(c *gin.Context,err error){
	switch {
	case errors.Is(err,gorm.ErrRecordNotFound): c.JSON(404,gin.H{"error":"标签不存在"})
	case errors.Is(err,errManagedTag): c.JSON(409,gin.H{"error":"该标签由观察标签管理，请从观察标签入口删除"})
	case errors.Is(err,errRecordTagScope): c.JSON(403,gin.H{"error":"集成令牌缺少标签关联操作权限"})
	case errors.Is(err,errRecordConflict),errors.Is(err,errRecordTagInUse),errors.Is(err,errDeletionUndoUnavailable): c.JSON(409,gin.H{"error":"标签关联或撤销凭据已变化，请重新核对"})
	default: c.JSON(500,gin.H{"error":"标签操作失败"})
	}
}

func (h *TagHandler) GetDeletionImpact(c *gin.Context){
	id,err:=strconv.ParseUint(c.Param("id"),10,64)
	if err!=nil||id==0{c.JSON(400,gin.H{"error":"无效标签 ID"});return}
	userID:=c.GetUint("userID")
	var snap systemTagDeletionSnapshot
	err=recordTransaction(h.DB,userID,func(tx *gorm.DB,_ *time.Location)error{
		var e error
		snap,e=readOrdinaryTagSnapshot(tx,userID,uint(id));return e
	})
	if err!=nil{respondOrdinaryTagError(c,err);return}
	c.JSON(200,ordinaryTagImpact(&snap))
}

func (h *TagHandler) DeleteTag(c *gin.Context){
	id,err:=strconv.ParseUint(c.Param("id"),10,64)
	if err!=nil||id==0{c.JSON(400,gin.H{"error":"无效标签 ID"});return}
	var expected systemTagUsage
	fields:=[]struct{key string;value *int64}{
		{"expected_tasks",&expected.Tasks},{"expected_habits",&expected.Habits},
		{"expected_sessions",&expected.Sessions},{"expected_reflections",&expected.Reflections},
		{"expected_outputs",&expected.Outputs},{"expected_summaries",&expected.Summaries},
	}
	provided:=0
	for _,field:=range fields {
		raw,ok:=c.GetQuery(field.key);if !ok{continue}
		provided++
		n,e:=strconv.ParseInt(raw,10,64);if e!=nil||n<0{c.JSON(400,gin.H{"error":"无效关联数量"});return}
		*field.value=n
	}
	undoable:=c.Query("undoable")=="true"
	requested:=c.Query("undo_token")
	if (provided!=0&&provided!=6)||undoable!=(provided==6)||(requested!=""&&(!undoable||!validDeletionUndoToken(requested))){
		c.JSON(400,gin.H{"error":"可撤销删除需要完整六类关联核对"});return
	}
	if undoable&&c.GetBool(integrationContextKey){respondOrdinaryTagError(c,errRecordTagScope);return}
	userID:=c.GetUint("userID")
	var token string
	err=recordTransaction(h.DB,userID,func(tx *gorm.DB,_ *time.Location)error{
		snap,e:=readOrdinaryTagSnapshot(tx,userID,uint(id));if e!=nil{return e}
		current:=ordinaryTagImpact(&snap)
		if undoable {
			if current!=expected{return errRecordConflict}
		} else if current.Habits!=0||current.Sessions!=0||current.Reflections!=0||current.Outputs!=0||current.Summaries!=0{return errRecordTagInUse}
		if e:=applyRecordTagUndo(tx,userID,snap.CanonicalID,snap.RecordLinks,false);e!=nil{return e}
		// Old clients retain task-only deletion, but cannot detach other kinds.
		for _,entry:=range []struct{model interface{}; count int64}{
			{&model.TaskTag{},current.Tasks},{&model.HabitTag{},current.Habits},
			{&model.WorkSessionTag{},current.Sessions},{&model.ReflectionTag{},current.Reflections},
		} {
			change:=tx.Where("tag_id = ?",id).Delete(entry.model)
			if change.Error!=nil{return change.Error}
			if change.RowsAffected!=entry.count{return errRecordConflict}
		}
		if e:=guardOrdinaryTag(tx,userID,uint(id));e!=nil{return e}
		snap.DeletedAt=time.Now().UTC().Truncate(time.Microsecond)
		change:=tx.Model(&model.Tag{}).Where("id = ? AND user_id = ?",id,userID).Update("deleted_at",snap.DeletedAt)
		if change.Error!=nil{return change.Error};if change.RowsAffected!=1{return errRecordConflict}
		if undoable{token,e=saveDeletionUndo(tx,userID,"tag",snap,requested);return e}
		return nil
	})
	if err!=nil{respondOrdinaryTagError(c,err);return}
	c.JSON(200,gin.H{"message":"删除成功","undo_token":token})
}

func (h *TagHandler) UndoTagDelete(c *gin.Context){
	var req struct{Token string `json:"token" binding:"required"`}
	if err:=c.ShouldBindJSON(&req);err!=nil{c.JSON(400,gin.H{"error":"撤销凭据不能为空"});return}
	userID:=c.GetUint("userID")
	err:=recordTransaction(h.DB,userID,func(tx *gorm.DB,_ *time.Location)error{
		raw,stored,e:=loadDeletionUndo(tx,userID,req.Token,"tag");if e!=nil{return e}
		var snap systemTagDeletionSnapshot
		if e:=json.Unmarshal(raw,&snap);e!=nil||snap.CanonicalID==0||!snap.CanonicalDeleted||snap.DeletedAt.IsZero(){return errDeletionUndoUnavailable}
		change:=tx.Unscoped().Model(&model.Tag{}).Where("id = ? AND user_id = ? AND deleted_at = ?",snap.CanonicalID,userID,snap.DeletedAt).Update("deleted_at",nil)
		if change.Error!=nil{return change.Error};if change.RowsAffected!=1{return errDeletionUndoUnavailable}
		if e:=guardOrdinaryTag(tx,userID,snap.CanonicalID);e!=nil{return e}
		check:=func(kind string,id uint)error{
			spec,_:=resolveTagLinkSpec(kind);var count int64
			if e:=tx.Table(spec.table).Where("id = ? AND user_id = ?",id,userID).Count(&count).Error;e!=nil{return e}
			if count!=1{return errDeletionUndoUnavailable};return nil
		}
		for _,link:=range snap.TaskLinks{if e:=check("task",link.TaskID);e!=nil{return e}}
		for _,link:=range snap.HabitLinks{if e:=check("habit",link.HabitID);e!=nil{return e}}
		for _,link:=range snap.SessionLinks{if e:=check("session",link.WorkSessionID);e!=nil{return e}}
		for _,link:=range snap.ReflectionLinks{if e:=check("reflection",link.ReflectionID);e!=nil{return e}}
		if e:=restoreCanonicalTagLinks(tx,userID,&snap);e!=nil{return e}
		return tx.Delete(stored).Error
	})
	if err!=nil{respondOrdinaryTagError(c,err);return}
	c.JSON(http.StatusOK,gin.H{"message":"原标签及关联已恢复"})
}
