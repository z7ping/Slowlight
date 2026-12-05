package handler

import (
	"bytes"
	"encoding/json"
	"net/url"
	"strconv"
	"time"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"

	"slowlight/internal/model"
)

type recordFields map[string]json.RawMessage

func recordInput(c *gin.Context)(recordFields,error){
	raw,err:=readRecordBody(c,maxRecordWriteBytes)
	if err!=nil{return nil,err}
	var fields recordFields
	if err:=decodeRecordObject(raw,&fields);err!=nil||fields==nil{return nil,errRecordInput}
	return fields,nil
}

// Consume only explicitly supplied fields. Null is meaningful only for an
// optional occurrence instant; empty text and [] are explicit clear operations.
func (f recordFields) take(key string,target any,nullable bool)error{
	raw,ok:=f[key]
	if !ok{return nil}
	delete(f,key)
	if !nullable&&bytes.Equal(bytes.TrimSpace(raw),[]byte("null")){return errRecordInput}
	if json.Unmarshal(raw,target)!=nil{return errRecordInput}
	return nil
}

func (f recordFields) required(key string,target any)error{
	if _,ok:=f[key];!ok{return errRecordInput}
	return f.take(key,target,false)
}

func (f recordFields) empty()error{
	if len(f)!=0{return errRecordInput}
	return nil
}

func recordPathID(c *gin.Context)(uint,error){
	id,err:=strconv.ParseUint(c.Param("id"),10,64)
	if err!=nil||id==0||uint64(uint(id))!=id{return 0,errRecordInput}
	return uint(id),nil
}

func recordQueryFields(q url.Values,allowed ...string)error{
	for key,values:=range q{
		if len(values)!=1{return errRecordInput}
		found:=false
		for _,a:=range allowed{if a==key{found=true;break}}
		if !found{return errRecordInput}
	}
	return nil
}

func recordQueryID(q url.Values,key string)(uint,error){
	if !q.Has(key){return 0,nil}
	id,err:=strconv.ParseUint(q.Get(key),10,64)
	if err!=nil||id==0||uint64(uint(id))!=id{return 0,errRecordInput}
	return uint(id),nil
}

func parseRecordQuery(q url.Values)(recordQuery,error){
	f:=recordQuery{Start:q.Get("start"),End:q.Get("end"),Search:q.Get("q"),Limit:40}
	if err:=recordQueryFields(q,"start","end","q","type_id","source_id","tag_id","before_id","limit");err!=nil{return f,err}
	for _,field:=range []struct{key string;target *uint}{
		{"type_id",&f.TypeID},{"source_id",&f.SourceID},{"tag_id",&f.TagID},{"before_id",&f.BeforeID},
	}{
		id,err:=recordQueryID(q,field.key);if err!=nil{return f,err};*field.target=id
	}
	if q.Has("limit"){
		n,err:=strconv.Atoi(q.Get("limit"));if err!=nil||n<1||n>100{return f,errRecordInput};f.Limit=n
	}
	return f,nil
}

func recordReceipt(kind string,row recordRow)gin.H{
	tags:=row.TagIDs
	if tags==nil{tags=[]uint{}}
	out:=gin.H{"id":row.ID,"kind":kind,"type_id":row.TypeID,"title":row.Title,
		"source_id":row.SourceID,"external_id":row.ExternalID,"source_url":row.SourceURL,
		"local_note":row.LocalNote,"tag_ids":tags,"local_revision":row.LocalRevision,
		"source_revision":row.SourceRevision,"created_at":row.CreatedAt,"updated_at":row.UpdatedAt,
		"deleted_at":row.DeletedAt,"client_request_id":row.ClientRequestID}
	if kind==model.RecordKindOutput{
		out["description"]=row.Description;out["occurred_at"]=row.OccurredAt;out["occurred_date"]=row.OccurredDate
	}else{
		out["content_markdown"]=row.ContentMarkdown;out["period_start"]=row.PeriodStart
		out["period_end"]=row.PeriodEnd;out["recorded_at"]=row.RecordedAt
	}
	return out
}

func draftFromRecord(row recordRow)recordDraft{
	return recordDraft{TypeID:row.TypeID,Title:row.Title,Description:row.Description,
		OccurredAt:row.OccurredAt,OccurredDate:row.OccurredDate,ContentMarkdown:row.ContentMarkdown,
		PeriodStart:row.PeriodStart,PeriodEnd:row.PeriodEnd,SourceURL:row.SourceURL,
		LocalNote:row.LocalNote,TagIDs:row.TagIDs}
}

func applyRecordFields(f recordFields,kind string,d *recordDraft,sourceOwned bool)error{
	if sourceOwned{
		for key:=range f{
			switch key{
			case "local_note","tag_ids":
			case "type_id","title","source_url":return errRecordOwnership
			case "description","occurred_at","occurred_date":
				if kind!=model.RecordKindOutput{return errRecordInput}
				return errRecordOwnership
			case "content_markdown","period_start","period_end":
				if kind!=model.RecordKindSummary{return errRecordInput}
				return errRecordOwnership
			default:return errRecordInput
			}
		}
	}
	if err:=f.take("local_note",&d.LocalNote,false);err!=nil{return err}
	if err:=f.take("tag_ids",&d.TagIDs,false);err!=nil{return err}
	if sourceOwned{return f.empty()}
	for _,field:=range []struct{key string;target any}{
		{"type_id",&d.TypeID},{"title",&d.Title},{"source_url",&d.SourceURL},
	}{
		if err:=f.take(field.key,field.target,false);err!=nil{return err}
	}
	if kind==model.RecordKindOutput{
		if err:=f.take("description",&d.Description,false);err!=nil{return err}
		if err:=f.take("occurred_at",&d.OccurredAt,true);err!=nil{return err}
		if err:=f.take("occurred_date",&d.OccurredDate,false);err!=nil{return err}
	}else{
		if err:=f.take("content_markdown",&d.ContentMarkdown,false);err!=nil{return err}
		if err:=f.take("period_start",&d.PeriodStart,false);err!=nil{return err}
		if err:=f.take("period_end",&d.PeriodEnd,false);err!=nil{return err}
	}
	return f.empty()
}

func (h *RecordSourceHandler) listRecords(kind string)gin.HandlerFunc{
	return func(c *gin.Context){
		c.Header("Cache-Control","no-store")
		filter,err:=parseRecordQuery(c.Request.URL.Query())
		if err!=nil{respondRecordSourceError(c,err);return}
		page,err:=queryRecordPage(h.DB.WithContext(c.Request.Context()),c.GetUint("userID"),kind,filter)
		if err!=nil{respondRecordSourceError(c,err);return}
		c.JSON(200,page)
	}
}

func (h *RecordSourceHandler) recordDetail(kind string)gin.HandlerFunc{
	return func(c *gin.Context){
		c.Header("Cache-Control","no-store")
		id,err:=recordPathID(c)
		if err!=nil{respondRecordSourceError(c,err);return}
		if err:=recordQueryFields(c.Request.URL.Query());err!=nil{respondRecordSourceError(c,err);return}
		userID:=c.GetUint("userID")
		var result gin.H
		err=recordTransaction(h.DB.WithContext(c.Request.Context()),userID,func(tx *gorm.DB,_ *time.Location)error{
			row,err:=getRecord(tx,userID,kind,id);if err!=nil{return err}
			links,err:=listRecordLinks(tx,userID,kind,id);if err!=nil{return err}
			result=recordReceipt(kind,row);result["links"]=links
			return nil
		})
		if err!=nil{respondRecordSourceError(c,err);return}
		c.JSON(200,result)
	}
}

func (h *RecordSourceHandler) recordByRequest(kind string)gin.HandlerFunc{
	return func(c *gin.Context){
		c.Header("Cache-Control","no-store")
		q:=c.Request.URL.Query()
		if err:=recordQueryFields(q,"client_request_id");err!=nil{respondRecordSourceError(c,err);return}
		userID:=c.GetUint("userID")
		var row recordRow
		err:=recordTransaction(h.DB.WithContext(c.Request.Context()),userID,func(tx *gorm.DB,_ *time.Location)error{
			var e error
			row,e=readRecordByRequest(tx,userID,kind,q.Get("client_request_id"));return e
		})
		if err!=nil{respondRecordSourceError(c,err);return}
		c.JSON(200,recordReceipt(kind,row))
	}
}

func (h *RecordSourceHandler) createRecord(kind string)gin.HandlerFunc{
	return func(c *gin.Context){
		c.Header("Cache-Control","no-store")
		f,err:=recordInput(c)
		var requestID string
		var d recordDraft
		if err==nil{err=f.required("client_request_id",&requestID)}
		if err==nil{err=applyRecordFields(f,kind,&d,false)}
		if err!=nil{respondRecordSourceError(c,err);return}
		row,err:=createManualRecord(h.DB.WithContext(c.Request.Context()),c.GetUint("userID"),kind,requestID,d)
		if err!=nil{respondRecordSourceError(c,err);return}
		// A replay has the same receipt; do not claim a new creation.
		c.JSON(200,recordReceipt(kind,row))
	}
}

// Shared local-field patch primitive. Caller must hold the account lock.
func patchRecordFields(tx *gorm.DB,userID uint,kind string,id uint,expected int,f recordFields)(recordRow,error){
	row,err:=getRecord(tx,userID,kind,id)
	if err!=nil{return recordRow{},err}
	if row.LocalRevision!=expected{return recordRow{},errRecordConflict}
	d:=draftFromRecord(row)
	if err:=applyRecordFields(f,kind,&d,row.SourceID!=nil);err!=nil{return recordRow{},err}
	if row.SourceID!=nil{
		ids,err:=recordTags(d.TagIDs)
		if err!=nil{return recordRow{},err}
		d.TagIDs=ids
		if sameRecordDraft(row,d){return row,nil}
		return editRecordSupplement(tx,userID,kind,id,expected,d.LocalNote,ids)
	}
	return editManualRecord(tx,userID,kind,id,expected,d)
}

func (h *RecordSourceHandler) patchRecord(kind string)gin.HandlerFunc{
	return func(c *gin.Context){
		c.Header("Cache-Control","no-store")
		id,err:=recordPathID(c)
		if err!=nil{respondRecordSourceError(c,err);return}
		f,err:=recordInput(c)
		var expected int
		if err==nil{err=f.required("expected_revision",&expected)}
		if err!=nil||expected<1||len(f)==0{respondRecordSourceError(c,errRecordInput);return}
		userID:=c.GetUint("userID")
		var result recordRow
		// Merge within the same account lock as the existing writer, not a
		// separate GET followed by a potentially stale full replacement.
		err=recordTransaction(h.DB.WithContext(c.Request.Context()),userID,func(tx *gorm.DB,_ *time.Location)error{
			var e error
			result,e=patchRecordFields(tx,userID,kind,id,expected,f)
			return e
		})
		if err!=nil{respondRecordSourceError(c,err);return}
		c.JSON(200,recordReceipt(kind,result))
	}
}

func (h *RecordSourceHandler) deleteOrRestoreRecord(kind string,deleted bool)gin.HandlerFunc{
	return func(c *gin.Context){
		c.Header("Cache-Control","no-store")
		id,err:=recordPathID(c)
		if err!=nil{respondRecordSourceError(c,err);return}
		f,err:=recordInput(c)
		var local,source int
		if err==nil{err=f.required("expected_revision",&local)}
		if err==nil{err=f.required("expected_source_revision",&source)}
		if err==nil{err=f.empty()}
		if err!=nil{respondRecordSourceError(c,err);return}
		row,err:=setRecordDeleted(h.DB.WithContext(c.Request.Context()),c.GetUint("userID"),kind,id,local,source,deleted)
		if err!=nil{respondRecordSourceError(c,err);return}
		c.JSON(200,recordReceipt(kind,row))
	}
}

func (h *RecordSourceHandler) patchRecordLink(kind string)gin.HandlerFunc{
	return func(c *gin.Context){
		c.Header("Cache-Control","no-store")
		id,err:=recordPathID(c)
		if err!=nil{respondRecordSourceError(c,err);return}
		f,err:=recordInput(c)
		var expected int
		var target string
		var targetID uint
		var attached bool
		if err==nil{err=f.required("expected_revision",&expected)}
		if err==nil{err=f.required("target_kind",&target)}
		if err==nil{err=f.required("target_id",&targetID)}
		if err==nil{err=f.required("attached",&attached)}
		if err==nil{err=f.empty()}
		if err!=nil{respondRecordSourceError(c,err);return}
		row,err:=setRecordLink(h.DB.WithContext(c.Request.Context()),c.GetUint("userID"),kind,id,expected,target,targetID,attached)
		if err!=nil{respondRecordSourceError(c,err);return}
		c.JSON(200,recordReceipt(kind,row))
	}
}
