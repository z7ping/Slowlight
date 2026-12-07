package handler

import (
	"time"
	"strconv"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"

	"slowlight/internal/model"
)

// Optional account assertion from the desktop/mobile config client. The
// authenticated account is always authoritative; the header cannot select it.
// Other existing session callers remain compatible.
func recordConfigAccount(c *gin.Context) {
	values:=c.Request.Header.Values("X-Slowlight-Account-ID")
	userID:=c.GetUint("userID")
	if len(values)>0 {
		if len(values)!=1 { respondRecordSourceError(c,errRecordSourceForbidden);c.Abort();return }
		account,err:=strconv.ParseUint(values[0],10,64)
		if err!=nil || account==0 || account!=uint64(userID) {
			respondRecordSourceError(c,errRecordSourceForbidden);c.Abort();return
		}
	}
	c.Header("X-Slowlight-Account-ID",strconv.FormatUint(uint64(userID),10))
	c.Next()
}

func (h *RecordSourceHandler) types(c *gin.Context){
	c.Header("Cache-Control","no-store")
	q:=c.Request.URL.Query()
	if err:=recordQueryFields(q,"kind");err!=nil{respondRecordSourceError(c,err);return}
	rows,err:=listRecordTypes(h.DB.WithContext(c.Request.Context()),c.GetUint("userID"),q.Get("kind"))
	if err!=nil{respondRecordSourceError(c,err);return}
	c.JSON(200,rows)
}

func (h *RecordSourceHandler) saveType(edit bool)gin.HandlerFunc{
	return func(c *gin.Context){
		c.Header("Cache-Control","no-store")
		var id uint
		var err error
		if edit{id,err=recordPathID(c)}
		if err!=nil{respondRecordSourceError(c,err);return}
		f,err:=recordInput(c)
		if err!=nil{respondRecordSourceError(c,err);return}
		var expected int
		if edit{err=f.required("expected_revision",&expected)}
		if err!=nil||(edit&&(expected<1||len(f)==0)){respondRecordSourceError(c,errRecordInput);return}
		userID:=c.GetUint("userID")
		var result model.RecordType
		err=recordTransaction(h.DB.WithContext(c.Request.Context()),userID,func(tx *gorm.DB,_ *time.Location)error{
			var kind string
			var draft recordTypeDraft
			if edit{
				var current model.RecordType
				if err:=tx.Where("id = ? AND user_id = ?",id,userID).Take(&current).Error;err!=nil{return err}
				if current.Revision!=expected{return errRecordConflict}
				kind=current.Kind
				draft=recordTypeDraft{Name:current.Name,Icon:current.Icon,Color:current.Color,SortOrder:current.SortOrder,Disabled:current.DisabledAt!=nil}
			}else{
				if err:=f.required("kind",&kind);err!=nil{return err}
				if _,ok:=f["name"];!ok{return errRecordInput}
			}
			for _,field:=range []struct{key string;target any}{
				{"name",&draft.Name},{"icon",&draft.Icon},{"color",&draft.Color},
				{"sort_order",&draft.SortOrder},{"disabled",&draft.Disabled},
			}{if err:=f.take(field.key,field.target,false);err!=nil{return err}}
			if err:=f.empty();err!=nil{return err}
			var e error
			result,e=saveRecordType(tx,userID,kind,id,expected,draft);return e
		})
		if err!=nil{respondRecordSourceError(c,err);return}
		status:=200;if !edit{status=201}
		c.JSON(status,result)
	}
}

func (h *RecordSourceHandler) sources(c *gin.Context){
	c.Header("Cache-Control","no-store")
	if err:=recordQueryFields(c.Request.URL.Query());err!=nil{respondRecordSourceError(c,err);return}
	rows,err:=listRecordSources(h.DB.WithContext(c.Request.Context()),c.GetUint("userID"))
	if err!=nil{respondRecordSourceError(c,err);return}
	c.JSON(200,rows)
}

func (h *RecordSourceHandler) saveSource(edit bool)gin.HandlerFunc{
	return func(c *gin.Context){
		c.Header("Cache-Control","no-store")
		var id uint
		var err error
		if edit{id,err=recordPathID(c)}
		if err!=nil{respondRecordSourceError(c,err);return}
		f,err:=recordInput(c)
		if err!=nil{respondRecordSourceError(c,err);return}
		var expected int
		if edit{err=f.required("expected_revision",&expected)}
		if err!=nil||(edit&&(expected<1||len(f)==0)){respondRecordSourceError(c,errRecordInput);return}
		userID:=c.GetUint("userID")
		var result model.RecordSource
		err=recordTransaction(h.DB.WithContext(c.Request.Context()),userID,func(tx *gorm.DB,_ *time.Location)error{
			var name string
			var disabled bool
			if edit{
				current,err:=readExternalRecordSource(tx,userID,id)
				if err!=nil{return err}
				if current.Revision!=expected{return errRecordConflict}
				name,disabled=current.Name,current.DisabledAt!=nil
			}else if _,ok:=f["name"];!ok{return errRecordInput}
			if err:=f.take("name",&name,false);err!=nil{return err}
			if err:=f.take("disabled",&disabled,false);err!=nil{return err}
			if err:=f.empty();err!=nil{return err}
			var e error
			result,e=saveRecordSource(tx,userID,id,expected,name,disabled);return e
		})
		if err!=nil{respondRecordSourceError(c,err);return}
		status:=200;if !edit{status=201}
		c.JSON(status,result)
	}
}

// Opt-in integration scopes permit record and configuration reads only.
// Configuration and manual/local mutations remain user-session operations.
func RegisterRecordCRUDRoutes(r *gin.Engine,tokens *IntegrationTokenHandler,h *RecordSourceHandler){
	auth:=AuthMiddleware()
	RegisterRecordIntentRoutes(r,h)
	r.GET("/api/record-types",tokens.Authorize("mcp:record-config:read"),recordConfigAccount,h.types)
	r.POST("/api/record-types",auth,recordConfigAccount,h.saveType(false))
	r.PUT("/api/record-types/:id",auth,recordConfigAccount,h.saveType(true))
	r.GET("/api/record-sources",tokens.Authorize("mcp:record-config:read"),recordConfigAccount,h.sources)
	r.POST("/api/record-sources",auth,recordConfigAccount,h.saveSource(false))
	r.PUT("/api/record-sources/:id",auth,recordConfigAccount,h.saveSource(true))
	r.GET("/api/outputs",tokens.Authorize("mcp:outputs:read"),h.listRecords(model.RecordKindOutput))
	r.GET("/api/outputs/:id",tokens.Authorize("mcp:outputs:read"),h.recordDetail(model.RecordKindOutput))
	r.GET("/api/outputs/by-request",auth,h.recordByRequest(model.RecordKindOutput))
	r.POST("/api/outputs",auth,h.createRecord(model.RecordKindOutput))
	r.PUT("/api/outputs/:id",auth,h.patchRecord(model.RecordKindOutput))
	r.DELETE("/api/outputs/:id",auth,h.deleteOrRestoreRecord(model.RecordKindOutput,true))
	r.POST("/api/outputs/:id/restore",auth,h.deleteOrRestoreRecord(model.RecordKindOutput,false))
	r.PUT("/api/outputs/:id/links",auth,h.patchRecordLink(model.RecordKindOutput))
	r.GET("/api/summaries",tokens.Authorize("mcp:summaries:read"),h.listRecords(model.RecordKindSummary))
	r.GET("/api/summaries/:id",tokens.Authorize("mcp:summaries:read"),h.recordDetail(model.RecordKindSummary))
	r.GET("/api/summaries/by-request",auth,h.recordByRequest(model.RecordKindSummary))
	r.POST("/api/summaries",auth,h.createRecord(model.RecordKindSummary))
	r.PUT("/api/summaries/:id",auth,h.patchRecord(model.RecordKindSummary))
	r.DELETE("/api/summaries/:id",auth,h.deleteOrRestoreRecord(model.RecordKindSummary,true))
	r.POST("/api/summaries/:id/restore",auth,h.deleteOrRestoreRecord(model.RecordKindSummary,false))
	r.PUT("/api/summaries/:id/links",auth,h.patchRecordLink(model.RecordKindSummary))
}
