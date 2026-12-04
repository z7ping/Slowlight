package handler

import (
	"encoding/json"
	"errors"
	"net/http"
	"time"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"

	"slowlight/internal/model"
)

var errManagedCanonicalTag=errors.New("canonical tag managed by observation alias")

// These two endpoints use the existing authenticated account group, not
// integration-token scope. New-domain authorization is a P2 concern.
func (h *TagHandler) GetDeletionImpact(c *gin.Context) {
	userID:=c.GetUint("userID")
	var tag model.Tag
	if err:=h.DB.Where("user_id = ? AND id = ?",userID,c.Param("id")).Take(&tag).Error;err!=nil{
		if errors.Is(err,gorm.ErrRecordNotFound){c.JSON(http.StatusNotFound,gin.H{"error":"标签不存在"})}else{c.JSON(http.StatusInternalServerError,gin.H{"error":"标签关联读取失败"})}
		return
	}
	var aliases int64
	if err:=h.DB.Model(&model.LegacySystemTagAlias{}).Where("user_id = ? AND tag_id = ?",userID,tag.ID).Count(&aliases).Error;err!=nil{
		c.JSON(http.StatusInternalServerError,gin.H{"error":"标签关联读取失败"});return
	}
	if aliases!=0{c.JSON(http.StatusConflict,gin.H{"error":"请从观察标签管理删除此标签"});return}
	impact,err:=tagUsageDB(h.DB,userID,tag.ID,0)
	if err!=nil{c.JSON(http.StatusInternalServerError,gin.H{"error":"标签关联读取失败"});return}
	c.JSON(http.StatusOK,impact)
}

func (h *TagHandler) UndoTagDelete(c *gin.Context) {
	userID:=c.GetUint("userID")
	var req struct{Token string `json:"token" binding:"required"`}
	if err:=c.ShouldBindJSON(&req);err!=nil{c.JSON(http.StatusBadRequest,gin.H{"error":"撤销凭据不能为空"});return}
	err:=recordTransaction(h.DB,userID,func(tx *gorm.DB,_ *time.Location) error {
		raw,stored,err:=loadDeletionUndo(tx,userID,req.Token,"tag")
		if err!=nil{return err}
		var snap systemTagDeletionSnapshot
		if err:=json.Unmarshal(raw,&snap);err!=nil||snap.TagID!=0||!snap.CanonicalDeleted||snap.CanonicalID==0{return errDeletionUndoUnavailable}
		if err:=restoreCanonicalTag(tx,userID,snap);err!=nil{return err}
		return tx.Delete(stored).Error
	})
	if err!=nil{c.JSON(http.StatusConflict,gin.H{"error":"标签撤销未执行：关联或凭据已变化"});return}
	c.JSON(http.StatusOK,gin.H{"message":"原标签及关联已恢复"})
}
