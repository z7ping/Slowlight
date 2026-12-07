package handler

import (
	"encoding/json"
	"fmt"
	"net/http"
	"testing"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/stretchr/testify/require"
	"gorm.io/gorm"

	"slowlight/internal/model"
)

func TestRecordSourceBoundAPI(t *testing.T) {
	db:=beginTx(t,setupTestDB(t))
	t.Setenv("JWT_SECRET","record-source-test")
	owner,other:=createTestUser(t,db),createTestUser(t,db)
	session,err:=generateToken(owner.ID)
	require.NoError(t,err)
	a,err:=saveRecordSource(db,owner.ID,0,0,"source A",false)
	require.NoError(t,err)
	b,err:=saveRecordSource(db,owner.ID,0,0,"source B",false)
	require.NoError(t,err)
	foreign,err:=saveRecordSource(db,other.ID,0,0,"foreign",false)
	require.NoError(t,err)
	typ,err:=saveRecordType(db,owner.ID,model.RecordKindSummary,0,0,recordTypeDraft{Name:"summary"})
	require.NoError(t,err)
	h:=NewIntegrationTokenHandler(db)
	r:=newTestGin()
	r.POST("/tokens",AuthMiddleware(),h.Create)
	r.DELETE("/tokens/:id",AuthMiddleware(),h.Revoke)
	r.GET("/api/tasks/today",h.Authorize(ScopeTasksRead),func(c *gin.Context){c.Status(200)})
	r.GET("/api/tasks/:id",h.Authorize("mcp:tasks:read"),func(c *gin.Context){c.Status(200)})
	r.POST("/api/tasks",h.Authorize("mcp:tasks:write"),func(c *gin.Context){c.Status(200)})
	RegisterRecordSourceRoutes(r,h,NewRecordSourceHandler(db))
	issue:=func(source uint,scopes string,status int)string{
		body:=fmt.Sprintf(`{"name":"source","record_source_id":%d,"scopes":%s}`,source,scopes)
		w:=integrationRequest(t,r,"POST","/tokens",session,body,status)
		if status!=201{return ""}
		var result struct{model.IntegrationToken;Token string `json:"token"`}
		require.NoError(t,json.Unmarshal(w.Body.Bytes(),&result))
		require.NotNil(t,result.RecordSourceID)
		require.Equal(t,source,*result.RecordSourceID)
		require.NotContains(t,result.Scopes,ScopeTasksRead)
		require.NotContains(t,result.Scopes,ScopeReviewRead)
		return result.Token
	}
	issue(foreign.ID,`["mcp:records:ingest"]`,404)
	issue(a.ID,`["mcp:records:ingest","mcp:tasks:write"]`,400)
	issue(a.ID,`["mcp:outputs:read"]`,400)
	issue(a.ID,`["mcp:records:ingest","mcp:tasks:ingest"]`,400)
	issue(a.ID,`["mcp:records:ingest","mcp:habits:ingest"]`,400)
	integrationRequest(t,r,"POST","/tokens",session,`{"name":"unbound","scopes":["mcp:records:ingest"]}`,400)
	token:=issue(a.ID,`["mcp:records:ingest","mcp:tasks:read"]`,201)
	integrationRequest(t,r,"GET","/api/tasks/today",token,"",403)
	integrationRequest(t,r,"GET","/api/tasks/1",token,"",403)
	integrationRequest(t,r,"POST","/api/tasks",token,`{"title":"x"}`,403)
	integrationRequest(t,r,"POST","/tokens",token,`{"name":"x"}`,401)
	path:=fmt.Sprintf("/api/record-sources/%d/records",a.ID)
	otherPath:=fmt.Sprintf("/api/record-sources/%d/records",b.ID)
	integrationRequest(t,r,"PUT",path,token,`{"kind":"task","external_id":"staged","body":{"title":"x","list_id":1}}`,400)
	integrationRequest(t,r,"GET",otherPath+"?external_id=x",token,"",403)
	body:=func(key,title,extra string)string{return fmt.Sprintf(`{"kind":"summary","external_id":%q,"type_id":%d,"title":%q,"content_markdown":"text","period_start":"2026-01-01","period_end":"2026-01-02"%s}`,key,typ.ID,title,extra)}
	integrationRequest(t,r,"PUT",path,token,body("bad","x",`,"user_id":99`),400)
	integrationRequest(t,r,"PUT",path,token,body("bad","x",`,"local_note":"forbidden"`),403)
	integrationRequest(t,r,"PUT",path,token,body("bad","x",`,"initial_links":[{"kind":"task","id":1}]`),403)
	// Explicit supplemental permissions allow initial fields without granting
	// access to unrelated account routes or returning private supplements.
	tag:=model.Tag{UserID:owner.ID,Name:uniqueName("source tag")}
	require.NoError(t,db.Create(&tag).Error)
	extra:=issue(a.ID,`["mcp:records:ingest","mcp:tag-links:write","mcp:tags:read"]`,201)
	initial:=fmt.Sprintf(`,"local_note":"initial","tag_ids":[%d]`,tag.ID)
	w:=integrationRequest(t,r,"PUT",path,extra,body("initial","title",initial),201)
	require.NotContains(t,w.Body.String(),"local_note")
	storedRecord,err:=readExternalRecord(db,owner.ID,a.ID,"initial")
	require.NoError(t,err)
	require.Equal(t,"initial",storedRecord.Record.LocalNote)
	require.Equal(t,[]uint{tag.ID},storedRecord.Record.TagIDs)
	integrationRequest(t,r,"PUT",path,extra,body("initial","title",`,"local_note":"replacement","tag_ids":[]`),200)
	storedRecord,err=readExternalRecord(db,owner.ID,a.ID,"initial")
	require.NoError(t,err)
	require.Equal(t,"initial",storedRecord.Record.LocalNote)
	require.Equal(t,[]uint{tag.ID},storedRecord.Record.TagIDs)
	first:=integrationRequest(t,r,"PUT",path,token,body("x","title",""),201)
	var created struct{ID uint `json:"id"`;SourceRevision int `json:"source_revision"`;Status string `json:"status"`}
	require.NoError(t,json.Unmarshal(first.Body.Bytes(),&created))
	require.NotZero(t,created.ID)
	require.Equal(t,1,created.SourceRevision)
	require.Equal(t,"created",created.Status)
	integrationRequest(t,r,"PUT",path,token,body("x","title",""),200)
	integrationRequest(t,r,"PUT",path,token,body("x","changed",""),409)
	integrationRequest(t,r,"PUT",path,token,body("x","changed",`,"expected_source_revision":1`),200)
	integrationRequest(t,r,"GET",path+"?external_id=x&external_id=y",token,"",400)
	_,err=editRecordSupplement(db,owner.ID,"summary",created.ID,1,"private note",nil)
	require.NoError(t,err)
	read:=integrationRequest(t,r,"GET",path+"?external_id=x",token,"",200)
	require.NotContains(t,read.Body.String(),"local_note")
	require.NotContains(t,read.Body.String(),"private note")
	require.NotContains(t,read.Body.String(),"tag_ids")
	require.NotContains(t,read.Body.String(),"token_hash")
	batch:=integrationRequest(t,r,"POST",path+"/import",token,
		`{"items":[`+body("new","new","")+`,`+body("x","stale",`,"expected_source_revision":1`)+`,{"invalid":true},`+body("x","changed","")+`]}`,200)
	var results struct{Items []struct{Index int `json:"index"`;Status string `json:"status"`;Code string `json:"code"`} `json:"items"`;Succeeded int `json:"succeeded"`;Failed int `json:"failed"`}
	require.NoError(t,json.Unmarshal(batch.Body.Bytes(),&results))
	require.Len(t,results.Items,4)
	require.Equal(t,2,results.Succeeded)
	require.Equal(t,2,results.Failed)
	require.Equal(t,"created",results.Items[0].Status)
	require.Equal(t,"record_conflict",results.Items[1].Code)
	require.Equal(t,"invalid_record",results.Items[2].Code)
	require.Equal(t,"unchanged",results.Items[3].Status)
	_,err=setRecordDeleted(db,owner.ID,"summary",created.ID,2,2,true)
	require.NoError(t,err)
	tomb:=integrationRequest(t,r,"GET",path+"?external_id=x",token,"",200)
	require.Contains(t,tomb.Body.String(),`"deleted":true`)
	require.NotContains(t,tomb.Body.String(),"content_markdown")
	integrationRequest(t,r,"PUT",path,token,body("x","changed",""),409)
	_,err=saveRecordSource(db,owner.ID,a.ID,a.Revision,a.Name,true)
	require.NoError(t,err)
	integrationRequest(t,r,"GET",path+"?external_id=x",token,"",401)
	issue(a.ID,`["mcp:records:ingest"]`,404)
	var stored model.IntegrationToken
	require.NoError(t,db.Where("token_hash = ?",refreshHash(token)).Take(&stored).Error)
	_,err=saveRecordSource(db,owner.ID,a.ID,a.Revision+1,a.Name,false)
	require.NoError(t,err)
	integrationRequest(t,r,http.MethodDelete,fmt.Sprintf("/tokens/%d",stored.ID),session,"",204)
	integrationRequest(t,r,"GET",path+"?external_id=x",token,"",401)
}

func TestRecordSourceGuardRechecksRevocation(t *testing.T) {
	db:=beginTx(t,setupTestDB(t))
	owner:=createTestUser(t,db)
	source,err:=saveRecordSource(db,owner.ID,0,0,"source",false)
	require.NoError(t,err)
	expiresAt:=time.Now().Add(time.Hour)
	token:=model.IntegrationToken{UserID:owner.ID,TokenHash:refreshHash("record-source-guard-test"),Name:"test",
		Scopes:[]string{ScopeRecordIngest},RecordSourceID:&source.ID,ExpiresAt:&expiresAt}
	require.NoError(t,db.Create(&token).Error)
	c,_:=gin.CreateTestContext(nil)
	c.Set("userID",owner.ID)
	c.Set(integrationContextKey,true)
	c.Set(recordIntegrationTokenKey,token)
	guard:=sourceGuard(c,source.ID)
	require.NoError(t,recordTransaction(db,owner.ID,func(tx *gorm.DB,_ *time.Location)error{return guard(tx)}))
	require.NoError(t,db.Model(&token).Update("expires_at",time.Now().Add(-time.Minute)).Error)
	require.ErrorIs(t,recordTransaction(db,owner.ID,func(tx *gorm.DB,_ *time.Location)error{return guard(tx)}),errRecordTokenInactive)
	require.NoError(t,db.Model(&token).Update("expires_at",nil).Error)
	require.NoError(t,recordTransaction(db,owner.ID,func(tx *gorm.DB,_ *time.Location)error{return guard(tx)}))
	require.NoError(t,db.Model(&token).Update("revoked_at",time.Now()).Error)
	require.ErrorIs(t,recordTransaction(db,owner.ID,func(tx *gorm.DB,_ *time.Location)error{return guard(tx)}),errRecordTokenInactive)
}


func TestOptInUnifiedSourceImport(t *testing.T) {
	db := beginTx(t, setupTestDB(t))
	t.Setenv("JWT_SECRET", "unified-source-test")
	owner := createTestUser(t, db)
	session, err := generateToken(owner.ID)
	require.NoError(t, err)
	source, err := saveRecordSource(db, owner.ID, 0, 0, "unified source", false)
	require.NoError(t, err)
	other, err := saveRecordSource(db, owner.ID, 0, 0, "different source", false)
	require.NoError(t, err)
	typ, err := saveRecordType(db, owner.ID, model.RecordKindSummary, 0, 0, recordTypeDraft{Name:"summary"})
	require.NoError(t, err)
	tokens := NewIntegrationTokenHandler(db, true)
	r := newTestGin()
	r.POST("/tokens", AuthMiddleware(), tokens.Create)
	RegisterRecordSourceRoutes(r, tokens, NewRecordSourceHandler(db, SourceActionIngestConfig{Enabled:true}))
	issue := func(scopes string) string {
		body := fmt.Sprintf(`{"name":"source","record_source_id":%d,"scopes":%s}`, source.ID, scopes)
		w := integrationRequest(t,r,"POST","/tokens",session,body,201)
		var result struct { Token string `json:"token"` }
		require.NoError(t,json.Unmarshal(w.Body.Bytes(),&result))
		require.NotEmpty(t,result.Token)
		return result.Token
	}
	integrationRequest(t,r,"POST","/tokens",session,`{"name":"unbound","scopes":["mcp:habits:ingest"]}`,400)
	legacy := issue(`["mcp:records:ingest"]`)
	habitToken := issue(`["mcp:records:ingest","mcp:habits:ingest"]`)
	path := fmt.Sprintf("/api/record-sources/%d/records",source.ID)
	habit := `{"kind":"habit","external_id":"habit-1","body":{"name":"reading","record_type":"duration","record_unit":"分钟","schedule_rule":{"version":1,"kind":"interval","unit":"day","every":1,"anchor_date":"2026-12-06","anchor_time":"20:00","reminder_mode":"off","reminder_time":"20:00"}}}`
	summary := fmt.Sprintf(`{"kind":"summary","external_id":"summary-1","type_id":%d,"title":"summary","content_markdown":"text","period_start":"2026-01-01","period_end":"2026-01-02"}`,typ.ID)
	task := `{"kind":"task","external_id":"task-1","body":{"title":"x","list_id":1}}`
	batch := func(token, items string) []struct { Status string `json:"status"`; Code string `json:"code"`; ID uint `json:"id"` } {
		w := integrationRequest(t,r,"POST",path+"/import",token,`{"items":[`+items+`]}`,200)
		var result struct { Items []struct { Status string `json:"status"`; Code string `json:"code"`; ID uint `json:"id"` } `json:"items"` }
		require.NoError(t,json.Unmarshal(w.Body.Bytes(),&result))
		return result.Items
	}
	old := batch(legacy,habit)
	require.Len(t,old,1)
	require.Equal(t,"source_forbidden",old[0].Code)
	account := batch(session,habit)
	require.Equal(t,"source_forbidden",account[0].Code)
	mixed := batch(habitToken,summary+","+habit+","+task+","+habit)
	require.Len(t,mixed,4)
	require.Equal(t,"created",mixed[0].Status)
	require.Equal(t,"created",mixed[1].Status)
	require.NotZero(t,mixed[1].ID)
	require.Equal(t,"source_forbidden",mixed[2].Code)
	require.Equal(t,"unchanged",mixed[3].Status)
	require.Equal(t,mixed[1].ID,mixed[3].ID)
	ambiguous := `{"kind":"habit","Kind":"task","external_id":"ambiguous","body":{"title":"x","list_id":1}}`
	require.Equal(t,"invalid_record",batch(habitToken,ambiguous)[0].Code)
	lookup := path+"?kind=habit&external_id=habit-1"
	w := integrationRequest(t,r,"GET",lookup,habitToken,"",200)
	require.NotContains(t,w.Body.String(),"reading")
	integrationRequest(t,r,"GET",lookup,legacy,"",403)
	integrationRequest(t,r,"GET",path+"?kind=task&external_id=habit-1",habitToken,"",403)
	integrationRequest(t,r,"GET",fmt.Sprintf("/api/record-sources/%d/records?kind=habit&external_id=habit-1",other.ID),habitToken,"",403)
	// Turning the rollout off blocks even previously issued action tokens.
	disabled := newTestGin()
	RegisterRecordSourceRoutes(disabled,NewIntegrationTokenHandler(db),NewRecordSourceHandler(db))
	integrationRequest(t,disabled,"GET",lookup,habitToken,"",403)
	w = integrationRequest(t,disabled,"POST",path+"/import",habitToken,`{"items":[`+habit+`]}`,200)
	require.Contains(t,w.Body.String(),`"code":"invalid_record"`)
	var count int64
	require.NoError(t,db.Model(&model.ActionExternalKey{}).Where("user_id = ? AND source_id = ?",owner.ID,source.ID).Count(&count).Error)
	require.EqualValues(t,1,count)
}
