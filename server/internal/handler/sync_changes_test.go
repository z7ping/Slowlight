package handler

import (
	"encoding/json"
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
