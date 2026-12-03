package handler

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"

	"slowlight/internal/model"
)

func TestCLILoginApprovalAndSingleClaim(t *testing.T) {
	t.Setenv("JWT_SECRET", "slowlight-cli-test-signing-key")
	h := setupAuthTest(t)
	if err := h.DB.AutoMigrate(&model.CLILoginSession{}); err != nil {
		t.Fatal(err)
	}
	user := createTestUser(t, h.DB)
	other := createTestUser(t, h.DB)
	identity, err := generateTokenWithMethod(user.ID, "github")
	if err != nil {
		t.Fatal(err)
	}
	otherIdentity, err := generateTokenWithMethod(other.ID, "password")
	if err != nil {
		t.Fatal(err)
	}
	router := newTestGin()
	router.POST("/start", h.StartCLILogin)
	router.POST("/poll", h.PollCLILogin)
	router.POST("/approve", AuthMiddleware(), h.ApproveCLILogin)
	call := func(path, token string, body any, expected int) map[string]string {
		t.Helper()
		data, err := json.Marshal(body)
		if err != nil {
			t.Fatal(err)
		}
		req := httptest.NewRequest(http.MethodPost, path, bytes.NewReader(data))
		req.Header.Set("Content-Type", "application/json")
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		response := httptest.NewRecorder()
		router.ServeHTTP(response, req)
		if response.Code != expected {
			t.Fatalf("%s returned %d, want %d", path, response.Code, expected)
		}
		var payload struct {
			Code      string `json:"code"`
			PollToken string `json:"poll_token"`
			Status    string `json:"status"`
			Token     string `json:"token"`
			Refresh   string `json:"refresh_token"`
		}
		if response.Body.Len() != 0 && json.Unmarshal(response.Body.Bytes(), &payload) != nil {
			t.Fatal("invalid JSON response")
		}
		return map[string]string{"code": payload.Code, "poll": payload.PollToken, "status": payload.Status,
			"token": payload.Token, "refresh": payload.Refresh}
	}

	grant := call("/start", "", nil, http.StatusCreated)
	approve := cliLoginRequest{Code: grant["code"]}
	poll := cliLoginRequest{Code: grant["code"], PollToken: grant["poll"]}
	if pending := call("/poll", "", poll, http.StatusOK); pending["status"] != "pending" || pending["token"] != "" {
		t.Fatal("unapproved session returned credentials")
	}
	wrong, err := oauthRandom()
	if err != nil {
		t.Fatal(err)
	}
	call("/poll", "", cliLoginRequest{Code: grant["code"], PollToken: wrong}, http.StatusGone)
	call("/approve", "", approve, http.StatusUnauthorized)
	call("/approve", identity, approve, http.StatusNoContent)
	call("/approve", identity, approve, http.StatusNoContent)
	call("/approve", otherIdentity, approve, http.StatusConflict)
	result := call("/poll", "", poll, http.StatusOK)
	if result["status"] != "complete" || result["refresh"] == "" {
		t.Fatal("approved session did not return credentials")
	}
	claims := jwt.MapClaims{}
	if _, _, err := jwt.NewParser().ParseUnverified(result["token"], claims); err != nil ||
		claims["auth_method"] != "cli" || claims["user_id"] != float64(user.ID) {
		t.Fatal("CLI session did not use the approving account and its own auth method")
	}
	call("/poll", "", poll, http.StatusGone)
	call("/approve", identity, approve, http.StatusConflict)

	expired := call("/start", "", nil, http.StatusCreated)
	if err := h.DB.Model(&model.CLILoginSession{}).Where("code_hash = ?", refreshHash(expired["code"])).
		Update("expires_at", time.Now().Add(-time.Minute)).Error; err != nil {
		t.Fatal(err)
	}
	call("/approve", identity, cliLoginRequest{Code: expired["code"]}, http.StatusConflict)
	call("/poll", "", cliLoginRequest{Code: expired["code"], PollToken: expired["poll"]}, http.StatusGone)
}
