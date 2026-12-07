package handler

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strconv"
	"time"
	"unicode/utf8"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"

	"slowlight/internal/model"
	"slowlight/internal/diagnostics"
)

const maxRecordImportItems = 100
const maxRecordImportBytes = 4 << 20
const maxRecordWriteBytes = 1 << 20

// Source APIs accept a separate input DTO. Never bind a GORM model or
// recordRow: server identities, timestamps and revisions are not writable.
type recordSourceRequest struct {
	Kind string `json:"kind"`
	ExternalID string `json:"external_id"`
	ExpectedSourceRevision *int `json:"expected_source_revision"`
	TypeID uint `json:"type_id"`
	Title string `json:"title"`
	Description string `json:"description"`
	OccurredAt *time.Time `json:"occurred_at"`
	OccurredDate string `json:"occurred_date"`
	ContentMarkdown string `json:"content_markdown"`
	PeriodStart string `json:"period_start"`
	PeriodEnd string `json:"period_end"`
	SourceURL string `json:"source_url"`
	LocalNote string `json:"local_note"`
	TagIDs []uint `json:"tag_ids"`
	Links []struct {
		Kind string `json:"kind"`
		ID uint `json:"id"`
	} `json:"initial_links"`
}

func decodeRecordObject(raw []byte, target any) error {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed)==0 || trimmed[0]!='{' || !utf8.Valid(raw) { return errRecordInput }
	decoder:=json.NewDecoder(bytes.NewReader(raw))
	decoder.DisallowUnknownFields()
	if err:=decoder.Decode(target);err!=nil{return errRecordInput}
	if err:=decoder.Decode(new(any));err!=io.EOF{return errRecordInput}
	return nil
}

func readRecordBody(c *gin.Context, limit int64) ([]byte,error) {
	raw,err:=io.ReadAll(http.MaxBytesReader(c.Writer,c.Request.Body,limit))
	if err!=nil{return nil,errRecordInput}
	return raw,nil
}

func parseRecordSourceRequest(raw []byte) (externalRecordDraft,error) {
	var req recordSourceRequest
	if err:=decodeRecordObject(raw,&req);err!=nil{return externalRecordDraft{},err}
	if _,err:=recordSpecFor(req.Kind);err!=nil{return externalRecordDraft{},err}
	if !validExternalRecordID(req.ExternalID){return externalRecordDraft{},errRecordInput}
	links:=make([]externalRecordLink,0,len(req.Links))
	for _,link:=range req.Links{links=append(links,externalRecordLink{Kind:link.Kind,ID:link.ID})}
	return externalRecordDraft{Kind:req.Kind,ExternalID:req.ExternalID,ExpectedSourceRevision:req.ExpectedSourceRevision,
		Draft:recordDraft{TypeID:req.TypeID,Title:req.Title,Description:req.Description,OccurredAt:req.OccurredAt,
			OccurredDate:req.OccurredDate,ContentMarkdown:req.ContentMarkdown,PeriodStart:req.PeriodStart,
			PeriodEnd:req.PeriodEnd,SourceURL:req.SourceURL,LocalNote:req.LocalNote,TagIDs:req.TagIDs},
		InitialLinks:links},nil
}

// Only source-owned content and the minimum reconciliation evidence leave
// this endpoint, even when a token has initial association permissions.
func sourceRecordReceipt(result externalRecordResult) gin.H {
	row:=result.Record
	receipt:=gin.H{"status":result.Status,"kind":result.Kind,"id":row.ID,
		"source_id":row.SourceID,"external_id":row.ExternalID,"source_revision":row.SourceRevision,
		"local_revision":row.LocalRevision,"deleted":row.DeletedAt!=nil,"updated_at":row.UpdatedAt}
	if row.DeletedAt!=nil{return receipt}
	receipt["type_id"]=row.TypeID
	receipt["title"]=row.Title
	receipt["source_url"]=row.SourceURL
	if result.Kind==model.RecordKindOutput{
		receipt["occurred_at"]=row.OccurredAt
		receipt["occurred_date"]=row.OccurredDate
		receipt["description"]=row.Description
	}else{
		receipt["period_start"]=row.PeriodStart
		receipt["period_end"]=row.PeriodEnd
		receipt["content_markdown"]=row.ContentMarkdown
	}
	return receipt
}

func recordSourceError(err error)(int,string,string){
	switch{
	case errors.Is(err,errRecordInput):return 400,"invalid_record","记录参数无效"
	case errors.Is(err,errRecordOwnership):return 409,"source_owned","来源字段只读，仅可修改本地补充"
	case errors.Is(err,errRecordSourceForbidden):return 403,"source_forbidden","来源权限不足"
	case errors.Is(err,errRecordTokenInactive):return 401,"source_token_inactive","来源令牌已失效"
	case errors.Is(err,errRecordSourceDisabled):return 409,"source_disabled","来源已停用"
	case errors.Is(err,errRecordDeleted):return 409,"record_deleted","记录已删除，请由用户显式恢复"
	case errors.Is(err,errRecordConflict):return 409,"record_conflict","记录版本或身份冲突，请先核对"
	case errors.Is(err,gorm.ErrRecordNotFound):return 404,"record_not_found","来源、记录或关联目标不可用"
	default:return 500,"outcome_unknown","操作结果未确认，请按外部 ID 核对后再决定是否重试"
	}
}

func respondRecordSourceError(c *gin.Context,err error){
	status,code,message:=recordSourceError(err)
	c.JSON(status,gin.H{"code":code,"error":message})
}

// SourceActionIngestConfig keeps action ingress disabled by default and uses
// the same persisted task hierarchy mode as ordinary task handlers.
type SourceActionIngestConfig struct {
	Enabled bool
	HierarchyEnabled bool
}

type RecordSourceHandler struct {
	DB *gorm.DB
	actionIngest SourceActionIngestConfig
}

func NewRecordSourceHandler(db *gorm.DB, action ...SourceActionIngestConfig)*RecordSourceHandler{
	h:=&RecordSourceHandler{DB:db.Session(&gorm.Session{Logger:diagnostics.NewDBLogger()})}
	if len(action)>0 { h.actionIngest=action[0] }
	return h
}

func (h *RecordSourceHandler) requestSource(c *gin.Context)(uint,uint,bool){
	c.Header("Cache-Control","no-store")
	id,err:=strconv.ParseUint(c.Param("id"),10,64)
	userID:=c.GetUint("userID")
	if err!=nil||id==0||uint64(uint(id))!=id||userID==0{
		respondRecordSourceError(c,errRecordInput)
		return 0,0,false
	}
	return userID,uint(id),true
}

func (h *RecordSourceHandler) Lookup(c *gin.Context){
	userID,id,ok:=h.requestSource(c);if !ok{return}
	keys:=c.Request.URL.Query()["external_id"]
	if len(keys)!=1||!validExternalRecordID(keys[0]){
		respondRecordSourceError(c,errRecordInput);return
	}
	kinds:=c.Request.URL.Query()["kind"]
	if len(kinds)>1 { respondRecordSourceError(c,errRecordInput);return }
	if len(kinds)==1 {
		if _,action:=actionIngestScope(kinds[0]);action {
			if !h.actionIngest.Enabled { respondRecordSourceError(c,errRecordSourceForbidden);return }
			receipt,err:=h.stagedSourceActionLookup(c,userID,id,kinds[0],keys[0])
			if err!=nil{respondRecordSourceError(c,err);return}
			c.JSON(http.StatusOK,receipt);return
		}
	}
	result,err:=readExternalRecordGuarded(h.DB.WithContext(c.Request.Context()),userID,id,keys[0],sourceGuard(c,id))
	if err!=nil{respondRecordSourceError(c,err);return}
	c.JSON(http.StatusOK,sourceRecordReceipt(result))
}

func (h *RecordSourceHandler) upsert(c *gin.Context,userID,sourceID uint,input externalRecordDraft)(externalRecordResult,error){
	if err:=authorizeInitialRecordFields(c,input);err!=nil{return externalRecordResult{},err}
	return upsertExternalRecordGuarded(h.DB.WithContext(c.Request.Context()),userID,sourceID,input,sourceGuard(c,sourceID))
}

func (h *RecordSourceHandler) Upsert(c *gin.Context){
	userID,id,ok:=h.requestSource(c);if !ok{return}
	raw,err:=readRecordBody(c,maxRecordWriteBytes)
	if err!=nil{respondRecordSourceError(c,err);return}
	input,err:=parseRecordSourceRequest(raw)
	if err!=nil{respondRecordSourceError(c,err);return}
	result,err:=h.upsert(c,userID,id,input)
	if err!=nil{respondRecordSourceError(c,err);return}
	status:=http.StatusOK
	if result.Status=="created"{status=http.StatusCreated}
	c.JSON(status,sourceRecordReceipt(result))
}

func (h *RecordSourceHandler) Import(c *gin.Context){
	userID,id,ok:=h.requestSource(c);if !ok{return}
	raw,err:=readRecordBody(c,maxRecordImportBytes)
	if err!=nil{respondRecordSourceError(c,err);return}
	var request struct{Items []json.RawMessage `json:"items"`}
	if err:=decodeRecordObject(raw,&request);err!=nil||len(request.Items)==0||len(request.Items)>maxRecordImportItems{
		respondRecordSourceError(c,errRecordInput);return
	}
	// Each item is atomic, not the entire batch. Return an indexed outcome for
	// every item, including skipped ones after an unknown result or lost auth.
	results:=make([]gin.H,0,len(request.Items))
	success,failed,unknown,skipped:=0,0,0,0
	stop:=false
	for i,rawItem:=range request.Items{
		if stop||c.Request.Context().Err()!=nil{
			results=append(results,gin.H{"index":i,"status":"not_attempted"})
			skipped++;continue
		}
		var receipt gin.H
		var err error
		var externalID string
		if h.actionIngest.Enabled {
			receipt,err=h.stagedSourceImportItem(c,userID,id,rawItem,h.actionIngest.HierarchyEnabled)
			// Extract only the caller's own identifier for error reconciliation.
			var envelope map[string]json.RawMessage
			if json.Unmarshal(rawItem,&envelope)==nil { _=json.Unmarshal(envelope["external_id"],&externalID) }
		}else{
			input,parseErr:=parseRecordSourceRequest(rawItem)
			err=parseErr
			externalID=input.ExternalID
			if err==nil{
				var result externalRecordResult
				result,err=h.upsert(c,userID,id,input)
				if err==nil{
					receipt=sourceRecordReceipt(result)
					delete(receipt,"description");delete(receipt,"content_markdown")
				}
			}
		}
		if err==nil{
			receipt["index"]=i
			results=append(results,receipt)
			success++;continue
		}
		status,code,message:=recordSourceError(err)
		item:=gin.H{"index":i,"status":"failed","http_status":status,"code":code,"error":message}
		if validExternalRecordID(externalID){item["external_id"]=externalID}
		if status>=500{
			item["status"]="unknown";unknown++;stop=true
		}else{
			failed++
			if errors.Is(err,errRecordTokenInactive){stop=true}
		}
		results=append(results,item)
	}
	c.JSON(http.StatusOK,gin.H{"items":results,"succeeded":success,"failed":failed,"unknown":unknown,"not_attempted":skipped})
}

// Keep source routes together; the binding middleware enforces the same
// source path family and minimum permission.
func RegisterRecordSourceRoutes(r *gin.Engine,tokens *IntegrationTokenHandler,h *RecordSourceHandler){
	r.GET("/api/record-sources/:id/records",tokens.Authorize(ScopeRecordIngest),h.Lookup)
	r.PUT("/api/record-sources/:id/records",tokens.Authorize(ScopeRecordIngest),h.Upsert)
	r.POST("/api/record-sources/:id/records/import",tokens.Authorize(ScopeRecordIngest),h.Import)
}
