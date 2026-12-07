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
