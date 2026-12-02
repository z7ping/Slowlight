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
	require.Equal(t, integrationTokenTTL, created.ExpiresAt.Sub(created.CreatedAt))
	require.Len(t, created.Token, integrationTokenLength)
	require.NotContains(t, issued.Body.String(), "token_hash")
	var stored model.IntegrationToken
	require.NoError(t, db.First(&stored, created.ID).Error)
	require.Equal(t, refreshHash(created.Token), stored.TokenHash)
	require.NotEqual(t, created.Token, stored.TokenHash)

	for _, endpoint := range []string{"/today", "/review"} {
		ok := integrationRequest(t, r, "GET", endpoint, created.Token, "", 200)
		require.JSONEq(t, `{"user_id":`+strconv.FormatUint(uint64(owner.ID), 10)+`}`, ok.Body.String())
	}
	integrationRequest(t, r, "POST", "/inbox", created.Token, "", 403)
	integrationRequest(t, r, "GET", "/private", created.Token, "", 401)
	integrationRequest(t, r, "GET", "/tokens", created.Token, "", 401)
	integrationRequest(t, r, "GET", "/today", ownerSession, "", 200)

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
