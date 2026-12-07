package handler

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/stretchr/testify/require"

	"slowlight/internal/model"
)

func TestIntegrationTokenLifecycle(t *testing.T) {
	db := beginTx(t, setupTestDB(t))
	t.Setenv("JWT_SECRET", "integration-test-secret")
	owner := createTestUser(t, db)
	other := createTestUser(t, db)
	ownerSession, err := generateToken(owner.ID)
	require.NoError(t, err)
	otherSession, err := generateToken(other.ID)
	require.NoError(t, err)
	handler := NewIntegrationTokenHandler(db)
	r := newTestGin()
	r.POST("/tokens", AuthMiddleware(), handler.Create)
	r.GET("/tokens", AuthMiddleware(), handler.List)
	r.DELETE("/tokens/:id", AuthMiddleware(), handler.Revoke)

	readOwner := func(c *gin.Context) {
		c.JSON(200, gin.H{"user_id": c.GetUint("userID")})
	}
	r.GET("/today", handler.Authorize(ScopeTasksRead), readOwner)
	r.GET("/review", handler.Authorize(ScopeReviewRead), readOwner)
	r.POST("/inbox", handler.Authorize(ScopeInboxWrite), readOwner)
	r.GET("/private", AuthMiddleware(), readOwner)

	var created struct {
		model.IntegrationToken
		Token string `json:"token"`
	}
	issued := integrationRequest(t, r, "POST", "/tokens", ownerSession, `{"name":"Codex"}`, 201)
	require.Equal(t, "no-store", issued.Header().Get("Cache-Control"))
	require.NoError(t, json.Unmarshal(issued.Body.Bytes(), &created))
	require.Equal(t, []string{ScopeTasksRead, ScopeReviewRead}, created.Scopes)
	require.NotNil(t, created.ExpiresAt)
	require.Equal(t, integrationTokenTTL, created.ExpiresAt.Sub(created.CreatedAt))
	require.Len(t, created.Token, integrationTokenLength)
	require.NotContains(t, issued.Body.String(), "token_hash")
	var stored model.IntegrationToken
	require.NoError(t, db.First(&stored, created.ID).Error)
	require.Equal(t, refreshHash(created.Token), stored.TokenHash)
	require.NotEqual(t, created.Token, stored.TokenHash)
	require.Nil(t, stored.LastUsedAt)

	for _, endpoint := range []string{"/today", "/review"} {
		ok := integrationRequest(t, r, "GET", endpoint, created.Token, "", 200)
		require.JSONEq(t, `{"user_id":`+strconv.FormatUint(uint64(owner.ID), 10)+`}`, ok.Body.String())
	}
	require.NoError(t, db.First(&stored, created.ID).Error)
	require.NotNil(t, stored.LastUsedAt)
	firstUse := *stored.LastUsedAt
	integrationRequest(t, r, "GET", "/today", created.Token, "", 200)
	require.NoError(t, db.First(&stored, created.ID).Error)
	require.Equal(t, firstUse, *stored.LastUsedAt)
	integrationRequest(t, r, "POST", "/inbox", created.Token, "", 403)
	integrationRequest(t, r, "GET", "/private", created.Token, "", 401)
	integrationRequest(t, r, "GET", "/tokens", created.Token, "", 401)
	integrationRequest(t, r, "GET", "/today", ownerSession, "", 200)

	for _, days := range []int{0, 30, 90, 365} {
		var grant struct { model.IntegrationToken; Token string `json:"token"` }
		issued := integrationRequest(t, r, "POST", "/tokens", ownerSession, `{"name":"duration","expires_in_days":`+strconv.Itoa(days)+`}`, 201)
		require.NoError(t, json.Unmarshal(issued.Body.Bytes(), &grant))
		if days == 0 {
			require.Nil(t, grant.ExpiresAt)
		} else {
			require.NotNil(t, grant.ExpiresAt)
			require.Equal(t, time.Duration(days)*24*time.Hour, grant.ExpiresAt.Sub(grant.CreatedAt))
		}
		integrationRequest(t, r, "GET", "/today", grant.Token, "", 200)
		integrationRequest(t, r, "POST", "/inbox", grant.Token, "", 403)
		integrationRequest(t, r, "GET", "/tokens", grant.Token, "", 401)
		integrationRequest(t, r, "DELETE", "/tokens/"+strconv.FormatUint(uint64(grant.ID),10), ownerSession, "", 204)
		integrationRequest(t, r, "GET", "/today", grant.Token, "", 401)
	}
	for _, days := range []int{-1, 1, 366, 99999} {
		integrationRequest(t, r, "POST", "/tokens", ownerSession, `{"name":"invalid","expires_in_days":`+strconv.Itoa(days)+`}`, 400)
	}

	// Explicit permissions and a stable request ID cannot silently grant or mint twice.
	issueID := "12345678-1234-4234-8234-123456789abc"
	body := `{"name":"least","include_default_reads":false,"scopes":["tasks:read"],"issue_request_id":"`+issueID+`"}`
	var least struct { model.IntegrationToken; Token string `json:"token"` }
	require.NoError(t,json.Unmarshal(integrationRequest(t,r,"POST","/tokens",ownerSession,body,201).Body.Bytes(),&least))
	require.Equal(t,[]string{ScopeTasksRead},least.Scopes)
	require.NotNil(t,least.IssueRequestID)
	require.Equal(t,issueID,*least.IssueRequestID)
	integrationRequest(t,r,"GET","/today",least.Token,"",200)
	integrationRequest(t,r,"GET","/review",least.Token,"",403)
	duplicate := integrationRequest(t,r,"POST","/tokens",ownerSession,body,409)
	require.NotContains(t,duplicate.Body.String(),least.Token)
	var count int64
	require.NoError(t,db.Model(&model.IntegrationToken{}).Where("user_id = ? AND issue_request_id = ?",owner.ID,issueID).Count(&count).Error)
	require.EqualValues(t,1,count)
	integrationRequest(t,r,"POST","/tokens",ownerSession,`{"name":"empty","include_default_reads":false}`,400)
	integrationRequest(t,r,"POST","/tokens",ownerSession,`{"name":"invalid","issue_request_id":"bad"}`,400)

	path := "/tokens/" + strconv.FormatUint(uint64(created.ID), 10)
	list := integrationRequest(t, r, "GET", "/tokens", ownerSession, "", 200)
	require.NotContains(t, list.Body.String(), created.Token)
	require.NotContains(t, list.Body.String(), stored.TokenHash)
	require.JSONEq(t, "[]", integrationRequest(t, r, "GET", "/tokens", otherSession, "", 200).Body.String())
	integrationRequest(t, r, "DELETE", path, otherSession, "", 404)

	require.NoError(t, db.Model(&stored).Update("expires_at", time.Now().Add(-time.Minute)).Error)
	integrationRequest(t, r, "GET", "/today", created.Token, "", 401)
	require.NoError(t, db.Model(&stored).Update("expires_at", time.Now().Add(time.Hour)).Error)

	require.NoError(t, db.Delete(&owner).Error)
	integrationRequest(t, r, "GET", "/today", created.Token, "", 401)
	integrationRequest(t, r, "GET", "/tokens", ownerSession, "", 401)
	require.NoError(t, db.Unscoped().Model(&owner).Update("deleted_at", nil).Error)

	integrationRequest(t, r, "DELETE", path, ownerSession, "", 204)
	integrationRequest(t, r, "DELETE", path, ownerSession, "", 204)
	integrationRequest(t, r, "GET", "/today", created.Token, "", 401)

	writable := integrationRequest(t, r, "POST", "/tokens", ownerSession, `{"name":"写入","inbox_write":true}`, 201)
	require.NoError(t, json.Unmarshal(writable.Body.Bytes(), &created))
	require.Contains(t, created.Scopes, ScopeInboxWrite)
	integrationRequest(t, r, "POST", "/inbox", created.Token, "", 200)
	require.NoError(t, db.Unscoped().Delete(&owner).Error)
	integrationRequest(t, r, "POST", "/inbox", created.Token, "", 401)
}

func integrationRequest(t *testing.T, r http.Handler, method, path, token, body string, status int) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequest(method, path, strings.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")
	res := httptest.NewRecorder()
	r.ServeHTTP(res, req)
	require.Equal(t, status, res.Code, "%s %s", method, path)
	return res
}

func TestAdditionalIntegrationScopes(t *testing.T) {
	db := beginTx(t, setupTestDB(t))
	t.Setenv("JWT_SECRET", "integration-scope-test")
	owner := createTestUser(t, db)
	session, err := generateToken(owner.ID)
	require.NoError(t, err)
	h := NewIntegrationTokenHandler(db)
	r := newTestGin()
	r.POST("/tokens", AuthMiddleware(), h.Create)
	ok := func(c *gin.Context) { c.JSON(200, gin.H{"user_id": c.GetUint("userID")}) }
	r.GET("/api/tasks/:id", h.Authorize("mcp:tasks:read"), ok)
	r.POST("/api/tasks", h.Authorize("mcp:tasks:write"), ok)
	r.DELETE("/api/tasks/:id", h.Authorize("mcp:tasks:delete"), ok)
	r.PUT("/api/tags/:id", h.Authorize("mcp:tags:write"), ok)
	r.DELETE("/api/lists/:id", h.Authorize("mcp:lists:delete"), ok)
	r.POST("/api/lists/undo", h.Authorize("mcp:lists:write"), ok)
	r.GET("/api/auth/profile", AuthMiddleware(), ok)

	issue := func(body string) string {
		response := integrationRequest(t, r, "POST", "/tokens", session, body, 201)
		var result struct { Token string `json:"token"` }
		require.NoError(t, json.Unmarshal(response.Body.Bytes(), &result))
		return result.Token
	}
	legacy := issue(`{"name":"legacy"}`)
	integrationRequest(t, r, "GET", "/api/tasks/42", legacy, "", 403)
	read := issue(`{"name":"read","scopes":["mcp:tasks:read"]}`)
	integrationRequest(t, r, "GET", "/api/tasks/42", read, "", 200)
	integrationRequest(t, r, "GET", "/api/tasks/invalid", read, "", 400)
	integrationRequest(t, r, "POST", "/api/tasks", read, `{"title":"x"}`, 403)
	integrationRequest(t, r, "DELETE", "/api/tasks/42", read, "", 403)
	integrationRequest(t, r, "GET", "/api/auth/profile", read, "", 401)
	write := issue(`{"name":"write","scopes":["mcp:tasks:write","mcp:tags:write"]}`)
	integrationRequest(t, r, "POST", "/api/tasks", write, `{"title":"x","list_id":1}`, 200)
	integrationRequest(t, r, "POST", "/api/tasks", write, `{"title":"x","tags":[{"user_id":2}]}`, 400)
	integrationRequest(t, r, "PUT", "/api/tags/42", write, `{"user_id":2}`, 400)
	integrationRequest(t, r, "DELETE", "/api/tasks/42", write, "", 403)
	listDelete := issue(`{"name":"list","scopes":["mcp:lists:delete","mcp:lists:write"]}`)
	integrationRequest(t, r, "DELETE", "/api/lists/42?delete_tasks=true&expected_tasks=1", listDelete, "", 403)
	integrationRequest(t, r, "POST", "/api/lists/undo", listDelete, `{"token":"undo"}`, 403)
	cascade := issue(`{"name":"cascade","scopes":["mcp:lists:delete","mcp:tasks:delete"]}`)
	integrationRequest(t, r, "DELETE", "/api/lists/42?delete_tasks=true", cascade, "", 400)
	integrationRequest(t, r, "DELETE", "/api/lists/42?delete_tasks=true&expected_tasks=1", cascade, "", 200)
	integrationRequest(t, r, "POST", "/tokens", session, `{"name":"invalid","scopes":["auth:write"]}`, 400)
}

func TestIntegrationBusinessGuards(t *testing.T) {
	db := beginTx(t, setupTestDB(t))
	t.Setenv("JWT_SECRET", "integration-contract-test")
	owner := createTestUser(t, db)
	list := createTestList(t, db, owner.ID, "contract")
	task := createTestTask(t, db, owner.ID, list.ID, "task")
	session, err := generateToken(owner.ID)
	require.NoError(t, err)
	h := NewIntegrationTokenHandler(db)
	tasks := NewTaskHandler(db)
	reminder := &ReminderHandler{DB: db}
	r := newTestGin()
	r.POST("/tokens", AuthMiddleware(), h.Create)
	r.PUT("/api/tasks/:id", h.Authorize("mcp:tasks:write"), tasks.UpdateTask)
	r.PATCH("/api/tasks/:id/complete", h.Authorize("mcp:tasks:write"), tasks.CompleteTask)
	r.POST("/api/reminder/start-work", h.Authorize("mcp:reminder:write"), reminder.StartWork)
	r.POST("/api/reminder/start-rest", h.Authorize("mcp:reminder:write"), reminder.StartRest)
	r.POST("/api/reminder/end-rest", h.Authorize("mcp:reminder:write"), reminder.EndRest)
	ok := func(c *gin.Context) { c.JSON(200, gin.H{"ok": true}) }
	r.POST("/api/habits/:id/checkin", h.Authorize("mcp:habits:write"), ok)
	r.POST("/api/sessions/start", h.Authorize("mcp:sessions:write"), ok)
	r.POST("/api/sessions/end", h.Authorize("mcp:sessions:write"), ok)
	r.DELETE("/api/system-tags/:id", h.Authorize("mcp:system-tags:delete"), ok)
	r.POST("/api/system-tags/undo", h.Authorize("mcp:system-tags:write"), ok)
	issue := func(body string) string {
		response := integrationRequest(t, r, "POST", "/tokens", session, body, 201)
		var result struct { Token string `json:"token"` }
		require.NoError(t, json.Unmarshal(response.Body.Bytes(), &result))
		return result.Token
	}
	token := issue(`{"name":"business","scopes":["mcp:tasks:write","mcp:reminder:write","mcp:habits:write","mcp:sessions:write","mcp:system-tags:delete","mcp:system-tags:write"]}`)
	path := "/api/tasks/" + strconv.FormatUint(uint64(task.ID), 10)
	integrationRequest(t, r, "PUT", path, token, `{"is_completed":true}`, 400)
	integrationRequest(t, r, "PATCH", path+"/complete", token, "", 400)
	integrationRequest(t, r, "PATCH", path+"/complete", token, `{"is_completed":true,"expected_completed":false}`, 200)
	var stored model.Task
	require.NoError(t, db.First(&stored, task.ID).Error)
	require.True(t, stored.IsCompleted)
	var events int64
	require.NoError(t, db.Model(&model.BehaviorEvent{}).Where("user_id = ? AND entity_id = ? AND event_type = ?", owner.ID, task.ID, "task_completed").Count(&events).Error)
	require.EqualValues(t, 1, events)
	integrationRequest(t, r, "POST", "/api/reminder/start-work", token, "{}", 200)
	integrationRequest(t, r, "POST", "/api/reminder/start-work", token, "{}", 409)
	integrationRequest(t, r, "POST", "/api/reminder/start-rest", token, "", 200)
	integrationRequest(t, r, "POST", "/api/reminder/end-rest", token, "", 200)
	integrationRequest(t, r, "POST", "/api/reminder/end-rest", token, "", 409)
	var reminders int64
	require.NoError(t, db.Model(&model.ReminderSession{}).Where("user_id = ?", owner.ID).Count(&reminders).Error)
	require.EqualValues(t, 1, reminders)
	integrationRequest(t, r, "POST", "/api/habits/42/checkin", token, "{}", 400)
	integrationRequest(t, r, "POST", "/api/habits/42/checkin", token, `{"client_key":"1234567890123456"}`, 200)
	integrationRequest(t, r, "POST", "/api/sessions/start", token, `{"session_type":"work"}`, 400)
	integrationRequest(t, r, "POST", "/api/sessions/start", token, `{"session_type":"work","require_inactive":true}`, 200)
	integrationRequest(t, r, "POST", "/api/sessions/end", token, `{"session_id":1}`, 400)
	integrationRequest(t, r, "POST", "/api/sessions/end", token, `{"session_id":1,"expected_revision":0}`, 200)
	integrationRequest(t, r, "DELETE", "/api/system-tags/42", token, "", 403)
	integrationRequest(t, r, "POST", "/api/system-tags/undo", token, `{"token":"x"}`, 403)
	full := issue(`{"name":"tag","scopes":["mcp:system-tags:delete","mcp:tasks:write","mcp:habits:write","mcp:sessions:write","mcp:reflections:write","mcp:tag-links:write","mcp:tags:delete"]}`)
	integrationRequest(t, r, "DELETE", "/api/system-tags/42", full, "", 400)
	integrationRequest(t, r, "DELETE", "/api/system-tags/42?expected_tasks=0&expected_habits=0&expected_sessions=0&expected_reflections=0", full, "", 200)
}
