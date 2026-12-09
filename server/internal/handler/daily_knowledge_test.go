package handler

import (
 "encoding/json"
 "fmt"
 "testing"
 "github.com/stretchr/testify/require"
)
func TestDailyKnowledgeMultipleItemsSameDay(t *testing.T){
 db:=beginTx(t,setupTestDB(t))
 t.Setenv("JWT_SECRET","daily-knowledge-multiple-test")
 owner:=createTestUser(t,db)
 session,err:=generateToken(owner.ID);require.NoError(t,err)
 h,tokens:=NewDailyKnowledgeHandler(db),NewIntegrationTokenHandler(db)
 h.Events=NewChangeHub()
 r:=newTestGin()
 r.POST("/tokens",AuthMiddleware(),tokens.Create)
 r.POST("/api/daily-knowledge",tokens.Authorize("mcp:knowledge:write"),h.Account,h.Create)
 r.GET("/api/daily-knowledge",AuthMiddleware(),h.Account,h.List)
 var token struct{Token string `json:"token"`}
 require.NoError(t,json.Unmarshal(integrationRequest(t,r,"POST","/tokens",session,`{"name":"knowledge","include_default_reads":false,"scopes":["mcp:knowledge:write"]}`,201).Body.Bytes(),&token))
 first:=`{"source":"agent","external_id":"2026-10-23:worktree","publish_day":"2026-10-23","title":"Worktree","category":"Git","summary":"摘要","body":"正文","minutes":2}`
 second:=`{"source":"agent","external_id":"2026-10-23:mcp","publish_day":"2026-10-23","title":"MCP","category":"AI","summary":"摘要","body":"正文","minutes":2}`
 var a,b,replay struct{ID uint `json:"id"`; Status string `json:"status"`}
 require.NoError(t,json.Unmarshal(integrationRequest(t,r,"POST","/api/daily-knowledge",token.Token,first,201).Body.Bytes(),&a))
 require.NoError(t,json.Unmarshal(integrationRequest(t,r,"POST","/api/daily-knowledge",token.Token,second,201).Body.Bytes(),&b))
 require.NotEqual(t,a.ID,b.ID);require.Equal(t,"created",a.Status);require.Equal(t,"created",b.Status)
 require.NoError(t,json.Unmarshal(integrationRequest(t,r,"POST","/api/daily-knowledge",token.Token,first,200).Body.Bytes(),&replay))
 require.Equal(t,a.ID,replay.ID);require.Equal(t,"unchanged",replay.Status)
 changed:=`{"source":"agent","external_id":"2026-10-23:worktree","publish_day":"2026-10-23","title":"Changed","category":"Git","summary":"摘要","body":"正文","minutes":2}`
 var conflict struct{Code string `json:"code"`}
 require.NoError(t,json.Unmarshal(integrationRequest(t,r,"POST","/api/daily-knowledge",token.Token,changed,409).Body.Bytes(),&conflict))
 require.Equal(t,"knowledge_identity_conflict",conflict.Code)
 var queue []knowledgeRow
 require.NoError(t,json.Unmarshal(integrationRequest(t,r,"GET","/api/daily-knowledge?day=2026-10-23",session,"",200).Body.Bytes(),&queue))
 require.Len(t,queue,2)
 titles:=map[uint]string{}
 for _,item:=range queue{titles[item.ID]=item.Title}
 require.Equal(t,"Worktree",titles[a.ID]);require.Equal(t,"MCP",titles[b.ID])
}

func TestDailyKnowledgeAccountAndState(t *testing.T){
 db:=beginTx(t,setupTestDB(t))
 t.Setenv("JWT_SECRET","daily-knowledge-test")
 owner,other:=createTestUser(t,db),createTestUser(t,db)
 session,err:=generateToken(owner.ID);require.NoError(t,err)
 foreign,err:=generateToken(other.ID);require.NoError(t,err)
 h,tokens:=NewDailyKnowledgeHandler(db),NewIntegrationTokenHandler(db)
 h.Events=NewChangeHub()
 events,cancel,ok:=h.Events.subscribe(owner.ID);require.True(t,ok);defer cancel()
 foreignEvents,cancelForeign,ok:=h.Events.subscribe(other.ID);require.True(t,ok);defer cancelForeign()
 expectEvent:=func(){t.Helper();select{case event:=<-events:require.Equal(t,knowledgeChanged,event);default:t.Fatal("missing committed event")};select{case <-foreignEvents:t.Fatal("foreign event");default:}}
 expectQuiet:=func(){t.Helper();select{case <-events:t.Fatal("unexpected event");default:}}
 r:=newTestGin()
 r.POST("/tokens",AuthMiddleware(),tokens.Create)
 r.POST("/api/daily-knowledge",tokens.Authorize("mcp:knowledge:write"),h.Account,h.Create)
 r.GET("/api/daily-knowledge",AuthMiddleware(),h.Account,h.List)
 r.GET("/api/daily-knowledge/:id",AuthMiddleware(),h.Account,h.Get)
 r.PUT("/api/daily-knowledge/:id/state",AuthMiddleware(),h.Account,h.SetState)
 var token struct{Token string `json:"token"`}
 require.NoError(t,json.Unmarshal(integrationRequest(t,r,"POST","/tokens",session,`{"name":"knowledge","include_default_reads":false,"scopes":["mcp:knowledge:write"]}`,201).Body.Bytes(),&token))
 body:=`{"source":"Hermes","external_id":"worktree","publish_day":"2026-10-23","title":"Worktree","category":"Git","summary":"摘要","body":"正文","minutes":2}`
 var receipt struct{ID uint `json:"id"`}
 require.NoError(t,json.Unmarshal(integrationRequest(t,r,"POST","/api/daily-knowledge",token.Token,body,201).Body.Bytes(),&receipt))
 require.Positive(t,receipt.ID)
 expectEvent()
 integrationRequest(t,r,"POST","/api/daily-knowledge",token.Token,body,200)
 expectQuiet()
 path:=fmt.Sprintf("/api/daily-knowledge/%d",receipt.ID)
 integrationRequest(t,r,"GET",path+"?day=2026-10-23",foreign,"",404)
 integrationRequest(t,r,"GET",path+"?day=2026-10-23",token.Token,"",401)
 var queue []knowledgeRow
 require.NoError(t,json.Unmarshal(integrationRequest(t,r,"GET","/api/daily-knowledge?day=2026-10-23",session,"",200).Body.Bytes(),&queue))
 require.Len(t,queue,1)
 state:=`{"day":"2026-10-23","expected_revision":1,"saved":true,"read":false,"decision":"save"}`
 integrationRequest(t,r,"PUT",path+"/state",foreign,state,404);expectQuiet()
 integrationRequest(t,r,"PUT",path+"/state",session,state,200);expectEvent()
 integrationRequest(t,r,"PUT",path+"/state",session,state,409);expectQuiet()
 require.NoError(t,json.Unmarshal(integrationRequest(t,r,"GET","/api/daily-knowledge?day=2026-10-23",session,"",200).Body.Bytes(),&queue));require.Empty(t,queue)
 undo:=`{"day":"2026-10-23","expected_revision":2,"saved":false,"read":false,"decision":""}`
 integrationRequest(t,r,"PUT",path+"/state",session,undo,200)
 require.NoError(t,json.Unmarshal(integrationRequest(t,r,"GET","/api/daily-knowledge?day=2026-10-23",session,"",200).Body.Bytes(),&queue));require.Len(t,queue,1);require.False(t,queue[0].Saved)
}
