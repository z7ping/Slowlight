package handler

import (
	"encoding/json"
	"fmt"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/stretchr/testify/require"

	"slowlight/internal/model"
)

func TestRecordCRUDAPI(t *testing.T) {
	db:=beginTx(t,setupTestDB(t))
	t.Setenv("JWT_SECRET","record-crud-test")
	owner,other:=createTestUser(t,db),createTestUser(t,db)
	session,err:=generateToken(owner.ID);require.NoError(t,err)
	otherSession,err:=generateToken(other.ID);require.NoError(t,err)
	tokens:=NewIntegrationTokenHandler(db)
	r:=newTestGin()
	r.POST("/tokens",AuthMiddleware(),tokens.Create)
	RegisterRecordCRUDRoutes(r,tokens,NewRecordSourceHandler(db))
	// Config partial updates preserve omitted fields and reject stale revisions.
	w:=integrationRequest(t,r,"POST","/api/record-types",session,`{"kind":"output","name":"文章","icon":"📚","color":"#1890ff"}`,201)
	var typ model.RecordType
	require.NoError(t,json.Unmarshal(w.Body.Bytes(),&typ))
	typePath:=fmt.Sprintf("/api/record-types/%d",typ.ID)
	w=integrationRequest(t,r,"PUT",typePath,session,`{"expected_revision":1,"sort_order":2}`,200)
	require.NoError(t,json.Unmarshal(w.Body.Bytes(),&typ))
	require.Equal(t,"文章",typ.Name);require.Equal(t,"📚",typ.Icon)
	require.Equal(t,"#1890FF",typ.Color);require.Equal(t,2,typ.Revision)
	integrationRequest(t,r,"PUT",typePath,session,`{"expected_revision":1,"name":"stale"}`,409)
	integrationRequest(t,r,"PUT",typePath,session,`{"expected_revision":2,"kind":"summary"}`,400)
	integrationRequest(t,r,"PUT",typePath,otherSession,`{"expected_revision":2,"name":"foreign"}`,404)
	tag:=model.Tag{UserID:owner.ID,Name:uniqueName("record-search")}
	require.NoError(t,db.Create(&tag).Error)
	body:=fmt.Sprintf(`{"client_request_id":"record-one","type_id":%d,"title":"literal 100%%","description":"body needle","occurred_date":"2026-01-01","local_note":"note","tag_ids":[%d]}`,typ.ID,tag.ID)
	w=integrationRequest(t,r,"POST","/api/outputs",session,body,200)
	var first struct{ID uint `json:"id"`;LocalRevision int `json:"local_revision"`}
	require.NoError(t,json.Unmarshal(w.Body.Bytes(),&first))
	require.NotZero(t,first.ID)
	integrationRequest(t,r,"POST","/api/outputs",session,body,200)
	path:=fmt.Sprintf("/api/outputs/%d",first.ID)
	integrationRequest(t,r,"GET",path,otherSession,"",404)
	w=integrationRequest(t,r,"PUT",path,session,`{"expected_revision":1,"title":"changed 100%"}`,200)
	require.Contains(t,w.Body.String(),"body needle")
	require.Contains(t,w.Body.String(),`"local_note":"note"`)
	require.NotContains(t,w.Body.String(),"request_fingerprint")
	integrationRequest(t,r,"PUT",path,session,`{"expected_revision":1,"title":"stale"}`,409)
	integrationRequest(t,r,"PUT",path,session,`{"expected_revision":2,"title":null}`,400)
	integrationRequest(t,r,"PUT",path,session,`{"expected_revision":2,"source_id":1}`,400)
	w=integrationRequest(t,r,"PUT",path,session,`{"expected_revision":2,"tag_ids":[],"local_note":""}`,200)
	require.Contains(t,w.Body.String(),`"tag_ids":[]`)
	list:=createTestList(t,db,owner.ID,"record test list")
	task:=createTestTask(t,db,owner.ID,list.ID,"record test task")
	integrationRequest(t,r,"PUT",path+"/links",session,fmt.Sprintf(`{"expected_revision":3,"target_kind":"task","target_id":%d,"attached":true}`,task.ID),200)
	w=integrationRequest(t,r,"GET",path,session,"",200)
	require.Contains(t,w.Body.String(),`"available":true`)
	require.Contains(t,w.Body.String(),`"kind":"task"`)
	second:=fmt.Sprintf(`{"client_request_id":"record-two","type_id":%d,"title":"another","occurred_date":"2026-01-02"}`,typ.ID)
	integrationRequest(t,r,"POST","/api/outputs",session,second,200)
	var page recordPage
	w=integrationRequest(t,r,"GET","/api/outputs?limit=1",session,"",200)
	require.NoError(t,json.Unmarshal(w.Body.Bytes(),&page))
	require.Len(t,page.Items,1);require.EqualValues(t,2,page.Total)
	require.NotNil(t,page.NextBeforeID)
	w=integrationRequest(t,r,"GET",fmt.Sprintf("/api/outputs?limit=1&before_id=%d",*page.NextBeforeID),session,"",200)
	require.NoError(t,json.Unmarshal(w.Body.Bytes(),&page))
	require.Len(t,page.Items,1);require.Equal(t,first.ID,page.Items[0].ID)
	require.Nil(t,page.NextBeforeID);require.EqualValues(t,2,page.Total)
	for _,query:=range []string{"q=needle","q=100%25","start=2026-01-01&end=2026-01-01","q=%E6%96%87%E7%AB%A0&end=2026-01-01"}{
		w=integrationRequest(t,r,"GET","/api/outputs?"+query,session,"",200)
		require.NoError(t,json.Unmarshal(w.Body.Bytes(),&page))
		require.EqualValues(t,1,page.Total);require.Equal(t,first.ID,page.Items[0].ID)
		require.NotContains(t,w.Body.String(),"description")
	}
	integrationRequest(t,r,"GET","/api/outputs?limit=101",session,"",400)
	integrationRequest(t,r,"GET","/api/outputs?start=2026-02-01&end=2026-01-01",session,"",400)
	w=integrationRequest(t,r,"POST","/tokens",session,`{"name":"read","scopes":["mcp:outputs:read"]}`,201)
	var credential struct{Token string `json:"token"`}
	require.NoError(t,json.Unmarshal(w.Body.Bytes(),&credential))
	integrationRequest(t,r,"GET",path,credential.Token,"",200)
	integrationRequest(t,r,"GET","/api/summaries",credential.Token,"",403)
	integrationRequest(t,r,"GET","/api/record-types",credential.Token,"",403)
	configResponse:=integrationRequest(t,r,"POST","/tokens",session,`{"name":"config","include_default_reads":false,"scopes":["mcp:record-config:read"]}`,201)
	var configCredential struct{Token string `json:"token"`}
	require.NoError(t,json.Unmarshal(configResponse.Body.Bytes(),&configCredential))
	configList:=integrationRequest(t,r,"GET","/api/record-types?kind=output",configCredential.Token,"",200)
	require.Contains(t,configList.Body.String(),"文章")
	integrationRequest(t,r,"GET","/api/record-sources",configCredential.Token,"",200)
	integrationRequest(t,r,"GET",path,configCredential.Token,"",403)
	integrationRequest(t,r,"POST","/api/record-types",configCredential.Token,`{"kind":"output","name":"denied"}`,401)
	integrationRequest(t,r,"PUT",path,credential.Token,`{"expected_revision":4,"title":"forbidden"}`,401)
	integrationRequest(t,r,"DELETE",path,session,`{"expected_revision":4}`,400)
	integrationRequest(t,r,"DELETE",path,session,`{"expected_revision":4,"expected_source_revision":0}`,200)
	integrationRequest(t,r,"GET",path,session,"",404)
	w=integrationRequest(t,r,"GET","/api/outputs/by-request?client_request_id=record-one",session,"",200)
	require.NotContains(t,w.Body.String(),`"deleted_at":null`)
	integrationRequest(t,r,"POST",path+"/restore",session,`{"expected_revision":5,"expected_source_revision":0}`,200)
	integrationRequest(t,r,"GET",path,session,"",200)
}

func TestRecordCRUDSourceOwnershipAndPeriodOverlap(t *testing.T){
	db:=beginTx(t,setupTestDB(t))
	t.Setenv("JWT_SECRET","record-crud-source-test")
	owner:=createTestUser(t,db)
	session,err:=generateToken(owner.ID);require.NoError(t,err)
	typ,err:=saveRecordType(db,owner.ID,"summary",0,0,recordTypeDraft{Name:"summary"});require.NoError(t,err)
	source,err:=saveRecordSource(db,owner.ID,0,0,"source",false);require.NoError(t,err)
	row,err:=upsertExternalRecord(db,owner.ID,source.ID,externalRecordDraft{Kind:"summary",ExternalID:"external",Draft:recordDraft{
		TypeID:typ.ID,Title:"source title",ContentMarkdown:"body",PeriodStart:"2026-01-01",PeriodEnd:"2026-01-05",
	}});require.NoError(t,err)
	r:=newTestGin()
	RegisterRecordCRUDRoutes(r,NewIntegrationTokenHandler(db),NewRecordSourceHandler(db))
	path:=fmt.Sprintf("/api/summaries/%d",row.Record.ID)
	integrationRequest(t,r,"PUT",path,session,`{"expected_revision":1,"title":"not allowed"}`,409)
	w:=integrationRequest(t,r,"PUT",path,session,`{"expected_revision":1,"local_note":"local"}`,200)
	require.Contains(t,w.Body.String(),`"title":"source title"`)
	require.Contains(t,w.Body.String(),`"source_revision":1`)
	require.Contains(t,w.Body.String(),`"local_revision":2`)
	w=integrationRequest(t,r,"GET","/api/summaries?start=2026-01-04&end=2026-01-06",session,"",200)
	var page recordPage
	require.NoError(t,json.Unmarshal(w.Body.Bytes(),&page));require.EqualValues(t,1,page.Total)
	require.NotContains(t,w.Body.String(),"content_markdown")
	w=integrationRequest(t,r,"PUT",fmt.Sprintf("/api/record-sources/%d",source.ID),session,`{"expected_revision":1,"disabled":true}`,200)
	require.Contains(t,w.Body.String(),`"name":"source"`)
}

func TestRecordConfigAccountAssertion(t *testing.T){
	db:=beginTx(t,setupTestDB(t))
	t.Setenv("JWT_SECRET","record-config-account-test")
	owner,other:=createTestUser(t,db),createTestUser(t,db)
	session,err:=generateToken(owner.ID);require.NoError(t,err)
	r:=newTestGin()
	RegisterRecordCRUDRoutes(r,NewIntegrationTokenHandler(db),NewRecordSourceHandler(db))
	send:=func(account uint)*httptest.ResponseRecorder{
		req:=httptest.NewRequest("POST","/api/record-sources",strings.NewReader(`{"name":"source"}`))
		req.Header.Set("Authorization","Bearer "+session)
		req.Header.Set("Content-Type","application/json")
		req.Header.Set("X-Slowlight-Account-ID",fmt.Sprint(account))
		w:=httptest.NewRecorder()
		r.ServeHTTP(w,req)
		return w
	}
	require.Equal(t,403,send(other.ID).Code)
	var count int64
	require.NoError(t,db.Model(&model.RecordSource{}).Where("user_id = ?",owner.ID).Count(&count).Error)
	require.Zero(t,count)
	w:=send(owner.ID)
	require.Equal(t,201,w.Code)
	require.Equal(t,fmt.Sprint(owner.ID),w.Header().Get("X-Slowlight-Account-ID"))
}
