package handler

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"slowlight/internal/model"
)

func TestRecordTagSixKindDeletionAndUndo(t *testing.T) {
	db,h,userID:=setupTagTest(t)
	r:=newTagRouter(h,userID)
	tag:=model.Tag{UserID:userID,Name:uniqueName("six")}
	if err:=db.Create(&tag).Error;err!=nil{t.Fatal(err)}
	typ,err:=saveRecordType(db,userID,"summary",0,0,recordTypeDraft{Name:"custom"})
	if err!=nil{t.Fatal(err)}
	row,err:=createManualRecord(db,userID,"summary","tag-six",recordDraft{TypeID:typ.ID,Title:"summary",ContentMarkdown:"text",PeriodStart:"2026-01-01",PeriodEnd:"2026-01-01",TagIDs:[]uint{tag.ID}})
	if err!=nil{t.Fatal(err)}
	w:=httptest.NewRecorder()
	r.ServeHTTP(w,httptest.NewRequest(http.MethodDelete,fmt.Sprintf("/tags/%d",tag.ID),nil))
	if w.Code!=http.StatusConflict{t.Fatalf("legacy delete: %d %s",w.Code,w.Body)}
	// Tombstones remain part of the confirmed impact.
	if _,err:=setRecordDeleted(db,userID,"summary",row.ID,1,0,true);err!=nil{t.Fatal(err)}
	w=httptest.NewRecorder()
	r.ServeHTTP(w,httptest.NewRequest(http.MethodGet,fmt.Sprintf("/tags/%d/usage",tag.ID),nil))
	var impact systemTagUsage
	if w.Code!=200||json.Unmarshal(w.Body.Bytes(),&impact)!=nil||impact.Summaries!=1{t.Fatalf("impact: %d %s",w.Code,w.Body)}
	url:=fmt.Sprintf("/tags/%d?expected_tasks=0&expected_habits=0&expected_sessions=0&expected_reflections=0&expected_outputs=0&expected_summaries=1&undoable=true",tag.ID)
	w=httptest.NewRecorder()
	r.ServeHTTP(w,httptest.NewRequest(http.MethodDelete,url,nil))
	var receipt struct{Token string `json:"undo_token"`}
	if w.Code!=200||json.Unmarshal(w.Body.Bytes(),&receipt)!=nil||receipt.Token==""{t.Fatalf("delete: %d %s",w.Code,w.Body)}
	var saved model.SummaryRecord
	if err:=db.Unscoped().First(&saved,row.ID).Error;err!=nil||saved.LocalRevision!=3||!saved.DeletedAt.Valid{t.Fatalf("detached: %+v %v",saved,err)}
	body,_:=json.Marshal(map[string]string{"token":receipt.Token})
	req:=httptest.NewRequest(http.MethodPost,"/tags/undo",bytes.NewReader(body))
	req.Header.Set("Content-Type","application/json")
	w=httptest.NewRecorder()
	r.ServeHTTP(w,req)
	if w.Code!=200{t.Fatalf("undo: %d %s",w.Code,w.Body)}
	if err:=db.Unscoped().First(&saved,row.ID).Error;err!=nil||saved.LocalRevision!=4||!saved.DeletedAt.Valid{t.Fatalf("restored: %+v %v",saved,err)}
	var count int64
	if err:=db.Model(&model.SummaryRecordTag{}).Where("record_id = ? AND tag_id = ?",row.ID,tag.ID).Count(&count).Error;err!=nil||count!=1{t.Fatalf("link: %d %v",count,err)}
}

func TestManagedTagRecordDeletionRequiresSixCounts(t *testing.T){
	db,h,userID:=setupSystemTagTest(t)
	r:=newSystemTagRouter(h,userID)
	tag:=model.SystemTag{UserID:userID,Name:uniqueName("managed"),Icon:"🎯",Color:"#1890FF"}
	if err:=db.Create(&tag).Error;err!=nil{t.Fatal(err)}
	if err:=syncSystemTagToCanonical(db,tag);err!=nil{t.Fatal(err)}
	var alias model.LegacySystemTagAlias
	if err:=db.Where("user_id = ? AND system_tag_id = ?",userID,tag.ID).Take(&alias).Error;err!=nil{t.Fatal(err)}
	typ,err:=saveRecordType(db,userID,"output",0,0,recordTypeDraft{Name:"custom"})
	if err!=nil{t.Fatal(err)}
	row,err:=createManualRecord(db,userID,"output","managed-six",recordDraft{TypeID:typ.ID,Title:"output",OccurredDate:time.Now().AddDate(0,0,-2).Format("2006-01-02"),TagIDs:[]uint{alias.TagID}})
	if err!=nil{t.Fatal(err)}
	url:=fmt.Sprintf("/system-tags/%d?expected_tasks=0&expected_habits=0&expected_sessions=0&expected_reflections=0&undoable=true",tag.ID)
	w:=httptest.NewRecorder()
	r.ServeHTTP(w,httptest.NewRequest(http.MethodDelete,url,nil))
	if w.Code!=409{t.Fatalf("legacy impact: %d %s",w.Code,w.Body)}
	w=httptest.NewRecorder()
	r.ServeHTTP(w,httptest.NewRequest(http.MethodDelete,url+"&expected_outputs=1&expected_summaries=0",nil))
	var receipt struct{Token string `json:"undo_token"`}
	if w.Code!=200||json.Unmarshal(w.Body.Bytes(),&receipt)!=nil||receipt.Token==""{t.Fatalf("delete: %d %s",w.Code,w.Body)}
	if _,err:=editRecordSupplement(db,userID,"output",row.ID,2,"changed",nil);err!=nil{t.Fatal(err)}
	body,_:=json.Marshal(map[string]string{"token":receipt.Token})
	req:=httptest.NewRequest(http.MethodPost,"/system-tags/undo",bytes.NewReader(body))
	req.Header.Set("Content-Type","application/json")
	w=httptest.NewRecorder()
	r.ServeHTTP(w,req)
	if w.Code!=409{t.Fatalf("stale undo: %d %s",w.Code,w.Body)}
	var count int64
	if err:=db.Model(&model.Tag{}).Where("id = ?",alias.TagID).Count(&count).Error;err!=nil||count!=0{t.Fatalf("partial undo: %d %v",count,err)}
}
