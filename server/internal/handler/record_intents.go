package handler

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"strconv"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"

	"slowlight/internal/model"
)

type recordIntentRequest struct {
	AccountID uint `json:"account_id"`
	RequestID string `json:"request_id"`
	Kind string `json:"kind"`
	Operation string `json:"operation"`
	RecordID uint `json:"record_id"`
	Body json.RawMessage `json:"body"`
}

func validRecordIntentID(value string) bool {
	return value!="" && strings.TrimSpace(value)==value && recordText(value,100)
}

func recordIntentDigest(raw []byte) string {
	digest:=sha256.Sum256(raw)
	return hex.EncodeToString(digest[:])
}

func parseRecordIntent(raw []byte)(recordIntentRequest,error){
	var req recordIntentRequest
	if err:=decodeRecordObject(raw,&req);err!=nil{return req,err}
	if req.AccountID==0||!validRecordIntentID(req.RequestID){return req,errRecordInput}
	if _,err:=recordSpecFor(req.Kind);err!=nil{return req,err}
	switch req.Operation {
	case "create":if req.RecordID!=0{return req,errRecordInput}
	case "patch","delete","restore","link":if req.RecordID==0{return req,errRecordInput}
	default:return req,errRecordInput
	}
	return req,nil
}

// This is the same account lock and writer used by the ordinary REST API.
// Successful mutation and receipt commit together; a failure rolls back both.
// Exact-byte hashes deliberately require the client to freeze the wire payload
// before sending. A replay never reapplies a mutation or claims newer versions.
func writeRecordIntent(db *gorm.DB,userID uint,raw []byte)(model.RecordIntentReceipt,error){
	var result model.RecordIntentReceipt
	req,err:=parseRecordIntent(raw)
	if err!=nil{return result,err}
	if req.AccountID!=userID{return result,errRecordSourceForbidden}
	hash:=recordIntentDigest(raw)
	err=recordTransaction(db,userID,func(tx *gorm.DB,_ *time.Location)error{
		err:=tx.Where("user_id = ? AND request_id = ?",userID,req.RequestID).Take(&result).Error
		if err==nil{
			if result.RequestHash!=hash{return errRecordConflict}
			return nil
		}
		if !errors.Is(err,gorm.ErrRecordNotFound){return err}
		var fields recordFields
		if err:=decodeRecordObject(req.Body,&fields);err!=nil{return err}
		var row recordRow
		if req.Operation=="create"{
			var draft recordDraft
			if err:=applyRecordFields(fields,req.Kind,&draft,false);err!=nil{return err}
			row,err=createManualRecord(tx,userID,req.Kind,req.RequestID,draft)
		}else{
			var expected int
			if err:=fields.required("expected_revision",&expected);err!=nil||expected<1{return errRecordInput}
			switch req.Operation{
			case "patch":
				if len(fields)==0{return errRecordInput}
				current,e:=getRecord(tx,userID,req.Kind,req.RecordID)
				if e!=nil{return e}
				if current.LocalRevision!=expected{return errRecordConflict}
				draft:=draftFromRecord(current)
				if e:=applyRecordFields(fields,req.Kind,&draft,current.SourceID!=nil);e!=nil{return e}
				if current.SourceID!=nil{
					row,err=editRecordSupplement(tx,userID,req.Kind,req.RecordID,expected,draft.LocalNote,draft.TagIDs)
				}else{
					row,err=editManualRecord(tx,userID,req.Kind,req.RecordID,expected,draft)
				}
			case "delete","restore":
				var source int
				if e:=fields.required("expected_source_revision",&source);e!=nil||source<0{return errRecordInput}
				if e:=fields.empty();e!=nil{return e}
				row,err=setRecordDeleted(tx,userID,req.Kind,req.RecordID,expected,source,req.Operation=="delete")
			case "link":
				var targetKind string
				var targetID uint
				var attached bool
				if e:=fields.required("target_kind",&targetKind);e!=nil{return e}
				if e:=fields.required("target_id",&targetID);e!=nil{return e}
				if e:=fields.required("attached",&attached);e!=nil{return e}
				if e:=fields.empty();e!=nil{return e}
				row,err=setRecordLink(tx,userID,req.Kind,req.RecordID,expected,targetKind,targetID,attached)
			}
		}
		if err!=nil{return err}
		if row.ID==0||row.LocalRevision<1{return errRecordConflict}
		result=model.RecordIntentReceipt{
			UserID:userID,RequestID:req.RequestID,RequestHash:hash,Kind:req.Kind,
			Operation:req.Operation,RecordID:row.ID,LocalRevision:row.LocalRevision,
			SourceRevision:row.SourceRevision,Deleted:row.DeletedAt!=nil,
		}
		return tx.Create(&result).Error
	})
	if err!=nil{return model.RecordIntentReceipt{},err}
	return result,nil
}

func lookupRecordIntent(db *gorm.DB,userID uint,id,hash string)(model.RecordIntentReceipt,error){
	var result model.RecordIntentReceipt
	if !validRecordIntentID(id)||len(hash)!=64{return result,errRecordInput}
	if _,err:=hex.DecodeString(hash);err!=nil{return result,errRecordInput}
	err:=recordTransaction(db,userID,func(tx *gorm.DB,_ *time.Location)error{
		if err:=tx.Where("user_id = ? AND request_id = ?",userID,id).Take(&result).Error;err!=nil{return err}
		if result.RequestHash!=hash{return errRecordConflict}
		return nil
	})
	if err!=nil{return model.RecordIntentReceipt{},err}
	return result,nil
}

func (h *RecordSourceHandler) writeIntent(c *gin.Context){
	c.Header("Cache-Control","no-store")
	raw,err:=readRecordBody(c,maxRecordWriteBytes)
	if err!=nil{respondRecordSourceError(c,err);return}
	result,err:=writeRecordIntent(h.DB.WithContext(c.Request.Context()),c.GetUint("userID"),raw)
	if err!=nil{respondRecordSourceError(c,err);return}
	c.JSON(200,result)
}

func (h *RecordSourceHandler) lookupIntent(c *gin.Context){
	c.Header("Cache-Control","no-store")
	q:=c.Request.URL.Query()
	if err:=recordQueryFields(q,"account_id","request_id","request_hash");err!=nil{respondRecordSourceError(c,err);return}
	account,err:=strconv.ParseUint(q.Get("account_id"),10,64)
	userID:=c.GetUint("userID")
	if err!=nil||account==0||account!=uint64(userID){respondRecordSourceError(c,errRecordSourceForbidden);return}
	result,err:=lookupRecordIntent(h.DB.WithContext(c.Request.Context()),userID,q.Get("request_id"),q.Get("request_hash"))
	if err!=nil{respondRecordSourceError(c,err);return}
	c.JSON(200,result)
}

// Session-only transport, staged with the rest of the record write routes.
func RegisterRecordIntentRoutes(r *gin.Engine,h *RecordSourceHandler){
	r.POST("/api/sync/record-intents",AuthMiddleware(),h.writeIntent)
	r.GET("/api/sync/record-intents",AuthMiddleware(),h.lookupIntent)
}
