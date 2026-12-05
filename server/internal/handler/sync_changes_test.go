package handler

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"
	"time"

	"slowlight/internal/model"

	"github.com/gin-gonic/gin"
)

func newSyncChangesRouter(h *SyncChangesHandler, userID uint) *gin.Engine {
	r := newTestGin()
	r.Use(func(c *gin.Context) {
		withUser(c, userID)
		c.Next()
	})
	r.GET("/sync/changes", h.GetChanges)
	return r
}

func TestSyncChanges_UserIsolationAndTombstone(t *testing.T) {
	db := setupTestDB(t)
	tx := beginTx(t, db)
	user := createTestUser(t, tx)
	other := createTestUser(t, tx)
	h := NewSyncChangesHandler(tx)
	r := newSyncChangesRouter(h, user.ID)

	since := time.Now().Add(-time.Hour).UTC()
	active := model.List{UserID: user.ID, Name: "active", Icon: "📋", Color: "#1890ff"}
	deleted := model.List{UserID: user.ID, Name: "deleted", Icon: "📋", Color: "#1890ff"}
	foreign := model.List{UserID: other.ID, Name: "foreign", Icon: "📋", Color: "#1890ff"}
	if err := tx.Create(&active).Error; err != nil { t.Fatal(err) }
	if err := tx.Create(&deleted).Error; err != nil { t.Fatal(err) }
	if err := tx.Create(&foreign).Error; err != nil { t.Fatal(err) }
	if err := tx.Delete(&deleted).Error; err != nil { t.Fatal(err) }

	w := httptest.NewRecorder()
	req, _ := http.NewRequest(
		"GET",
		"/sync/changes?since="+url.QueryEscape(since.Format(time.RFC3339Nano)),
		nil,
	)
	r.ServeHTTP(w, req)
	if w.Code != http.StatusOK {
		t.Fatalf("GetChanges 返回 %d, 期望 200. Body: %s", w.Code, w.Body.String())
	}

	var response SyncChangesResponse
	if err := json.Unmarshal(w.Body.Bytes(), &response); err != nil { t.Fatal(err) }
	if response.ServerTime.IsZero() { t.Fatal("server_time 不应为空") }

	foundActive := false
	for _, item := range response.Lists {
		if item.ID == active.ID { foundActive = true }
		if item.UserID != user.ID {
			t.Fatalf("返回了其他用户数据: user_id=%d", item.UserID)
		}
	}
	if !foundActive { t.Fatal("未返回当前用户的活动清单") }

	deletedIDs := response.Deleted["lists"]
	if !containsUint(deletedIDs, deleted.ID) {
		t.Fatalf("删除 tombstone 缺少 list id=%d: %#v", deleted.ID, deletedIDs)
	}
	if containsUint(deletedIDs, foreign.ID) {
		t.Fatal("tombstone 不应包含其他用户记录")
	}
}

func TestSyncChanges_InvalidSince(t *testing.T) {
	db := setupTestDB(t)
	tx := beginTx(t, db)
	user := createTestUser(t, tx)
	r := newSyncChangesRouter(NewSyncChangesHandler(tx), user.ID)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/sync/changes?since=bad-time", nil)
	r.ServeHTTP(w, req)
	if w.Code != http.StatusBadRequest {
		t.Fatalf("invalid since 返回 %d, 期望 400", w.Code)
	}
}

func containsUint(values []uint, target uint) bool {
	for _, value := range values {
		if value == target { return true }
	}
	return false
}


func TestRecordSyncChangesOptInFullDeltaAndTombstone(t *testing.T) {
	tx:=beginTx(t,setupTestDB(t))
	user,other:=createTestUser(t,tx),createTestUser(t,tx)
	typ,err:=saveRecordType(tx,user.ID,"summary",0,0,recordTypeDraft{Name:"summary"})
	if err!=nil{t.Fatal(err)}
	otherType,err:=saveRecordType(tx,other.ID,"summary",0,0,recordTypeDraft{Name:"foreign"})
	if err!=nil{t.Fatal(err)}
	source,err:=saveRecordSource(tx,user.ID,0,0,"source",false)
	if err!=nil{t.Fatal(err)}
	item:=externalRecordDraft{Kind:"summary",ExternalID:"one",Draft:recordDraft{TypeID:typ.ID,Title:"summary",ContentMarkdown:"body",PeriodStart:"2026-01-01",PeriodEnd:"2026-01-02"}}
	created,err:=upsertExternalRecord(tx,user.ID,source.ID,item)
	if err!=nil{t.Fatal(err)}
	if _,err:=createManualRecord(tx,other.ID,"summary","foreign",recordDraft{TypeID:otherType.ID,Title:"foreign",ContentMarkdown:"other body",PeriodStart:"2026-01-01",PeriodEnd:"2026-01-02"});err!=nil{t.Fatal(err)}
	// Simulate imported historical timestamps older than the overlap.
	old:=time.Now().Add(-24*time.Hour)
	if err:=tx.Model(&model.SummaryRecord{}).Where("id = ?",created.Record.ID).Update("updated_at",old).Error;err!=nil{t.Fatal(err)}
	r:=newSyncChangesRouter(NewSyncChangesHandler(tx),user.ID)
	send:=func(query string)*httptest.ResponseRecorder{
		w:=httptest.NewRecorder();r.ServeHTTP(w,httptest.NewRequest("GET","/sync/changes"+query,nil));return w
	}
	legacy:=send("")
	if legacy.Code!=200{t.Fatalf("legacy %d",legacy.Code)}
	var raw map[string]json.RawMessage
	if err:=json.Unmarshal(legacy.Body.Bytes(),&raw);err!=nil||raw["record_domain"]!=nil{t.Fatal("legacy response changed")}
	read:=func(query string)recordSyncDomain{
		w:=send(query)
		var result struct{Domain recordSyncDomain `json:"record_domain"`}
		if w.Code!=200||json.Unmarshal(w.Body.Bytes(),&result)!=nil{t.Fatalf("pull %d %s",w.Code,w.Body.String())}
		return result.Domain
	}
	full:=read("?record_domain=1&record_only=1")
	if !full.Full||full.AccountID!=user.ID||len(full.Types)!=1||len(full.Sources)!=1||len(full.Summaries)!=1||len(full.Keys)!=1||len(full.Outputs)!=0{t.Fatalf("full %+v",full)}
	query:="?record_domain=1&record_only=1&record_since="+url.QueryEscape(full.ServerTime.Format(time.RFC3339Nano))
	delta:=read(query)
	if delta.Full||len(delta.Summaries)!=0||len(delta.Keys)!=0{t.Fatalf("delta %+v",delta)}
	deleted,err:=setRecordDeleted(tx,user.ID,"summary",created.Record.ID,1,1,true)
	if err!=nil{t.Fatal(err)}
	delta=read(query)
	if len(delta.Summaries)!=1||len(delta.Keys)!=1||!delta.Keys[0].DeletedAt.Valid{t.Fatalf("tombstone %+v",delta)}
	var row struct{ID uint;DeletedAt *time.Time `json:"deleted_at"`;LocalRevision int `json:"local_revision"`}
	data,_:=json.Marshal(delta.Summaries[0])
	if err:=json.Unmarshal(data,&row);err!=nil||row.ID!=deleted.ID||row.DeletedAt==nil||row.LocalRevision!=2{t.Fatalf("record tombstone %+v %v",row,err)}
	if w:=send("?record_domain=1&record_since=bad");w.Code!=400{t.Fatalf("invalid cursor %d",w.Code)}
}

func TestRecordSyncKeysetPagesPreserveOwnerGraph(t *testing.T){
	tx:=beginTx(t,setupTestDB(t))
	user,other:=createTestUser(t,tx),createTestUser(t,tx)
	typ,err:=saveRecordType(tx,user.ID,"summary",0,0,recordTypeDraft{Name:"summary"})
	if err!=nil{t.Fatal(err)}
	source,err:=saveRecordSource(tx,user.ID,0,0,"source",false)
	if err!=nil{t.Fatal(err)}
	for i:=0;i<recordSyncPageSize+3;i++{
		_,err:=upsertExternalRecord(tx,user.ID,source.ID,externalRecordDraft{
			Kind:"summary",ExternalID:fmt.Sprintf("item-%d",i),Draft:recordDraft{
				TypeID:typ.ID,Title:"summary",ContentMarkdown:"body",PeriodStart:"2026-01-01",PeriodEnd:"2026-01-02",
			},
		})
		if err!=nil{t.Fatal(err)}
	}
	otherType,err:=saveRecordType(tx,other.ID,"summary",0,0,recordTypeDraft{Name:"foreign"})
	if err!=nil{t.Fatal(err)}
	if _,err:=createManualRecord(tx,other.ID,"summary","foreign",recordDraft{
		TypeID:otherType.ID,Title:"foreign",ContentMarkdown:"body",PeriodStart:"2026-01-01",PeriodEnd:"2026-01-02",
	});err!=nil{t.Fatal(err)}
	r:=newSyncChangesRouter(NewSyncChangesHandler(tx),user.ID)
	send:=func(query string)*httptest.ResponseRecorder{
		w:=httptest.NewRecorder();r.ServeHTTP(w,httptest.NewRequest("GET","/sync/changes?record_domain=1&record_only=1&"+query,nil));return w
	}
	read:=func(query string)recordSyncDomain{
		w:=send(query)
		var result struct{Domain recordSyncDomain `json:"record_domain"`}
		if w.Code!=200||json.Unmarshal(w.Body.Bytes(),&result)!=nil{t.Fatalf("pull %d %s",w.Code,w.Body.String())}
		return result.Domain
	}
	first:=read("record_page=record_types&record_after=0")
	if first.Page==nil||first.Page.Table!="record_types"||len(first.Types)!=1||len(first.Summaries)!=0{t.Fatalf("first page %+v",first)}
	until:=url.QueryEscape(first.ServerTime.Format(time.RFC3339Nano))
	query:="record_page=summary_records&record_until="+until
	page:=read(query)
	if len(page.Summaries)!=recordSyncPageSize||len(page.Keys)!=recordSyncPageSize||page.Page==nil||page.Page.NextAfterID==nil||!page.ServerTime.Equal(first.ServerTime){t.Fatalf("first summary page %+v",page)}
	second:=read(query+"&record_after="+fmt.Sprint(*page.Page.NextAfterID))
	if len(second.Summaries)!=3||len(second.Keys)!=3||second.Page==nil||second.Page.NextAfterID!=nil||!second.ServerTime.Equal(first.ServerTime){t.Fatalf("second summary page %+v",second)}
	seen:=map[uint]bool{}
	for _,d:=range []recordSyncDomain{page,second}{
		for _,key:=range d.Keys{
			if key.SourceID!=source.ID||seen[key.RecordID]{t.Fatalf("invalid owner graph %+v",key)}
			seen[key.RecordID]=true
		}
	}
	if len(seen)!=recordSyncPageSize+3{t.Fatal("incomplete page coverage")}
	for _,q:=range []string{"record_page=bad","record_page=summary_records","record_page=record_types&record_after=-1","record_until="+until}{
		if w:=send(q);w.Code!=400{t.Fatalf("invalid query %q status %d",q,w.Code)}
	}
}

func TestRecordCapabilitiesAccountBindingAndLegacyResponse(t *testing.T) {
	// Metadata-only path needs no database, so the test also proves it
	// never loads an ordinary projection.
	r := newSyncChangesRouter(NewSyncChangesHandler(nil), 7)
	send := func(query string) *httptest.ResponseRecorder {
		w := httptest.NewRecorder()
		r.ServeHTTP(w, httptest.NewRequest("GET", "/sync/changes?"+query, nil))
		return w
	}
	ok := send("record_capabilities=1&record_account_id=7")
	if ok.Code != http.StatusOK || ok.Header().Get("Cache-Control") != "no-store" {
		t.Fatalf("capability response %d", ok.Code)
	}
	var response struct {
		Capabilities struct {
			Version int `json:"version"`
			AccountID uint `json:"account_id"`
			RecordDomainVersion int `json:"record_domain_version"`
			RecordIntentsVersion int `json:"record_intents_version"`
			RestFactsVersion int `json:"rest_facts_version"`
			RestHistoryVersion int `json:"rest_history_version"`
			ReleaseReady bool `json:"release_ready"`
		} `json:"record_capabilities"`
	}
	if err := json.Unmarshal(ok.Body.Bytes(), &response); err != nil { t.Fatal(err) }
	c := response.Capabilities
	if c.Version != 1 || c.AccountID != 7 || c.RecordDomainVersion != 1 ||
		c.RecordIntentsVersion != 1 || c.RestFactsVersion != 1 || c.RestHistoryVersion != 1 || c.ReleaseReady {
		t.Fatalf("wrong capabilities: %+v", c)
	}
	for _, tc := range []struct{ query string; code int }{
		{"record_capabilities=1&record_account_id=8", 403},
		{"record_capabilities=1", 400},
		{"record_capabilities=1&record_account_id=0", 400},
		{"record_capabilities=2&record_account_id=7", 400},
	} {
		if w := send(tc.query); w.Code != tc.code { t.Fatalf("query %s: %d", tc.query, w.Code) }
	}
}
