package handler

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/gin-gonic/gin"
)

func TestValidateWebhookURLRejectsPrivateTargets(t *testing.T) {
	for _, target := range []string{
		"http://127.0.0.1:8080/hook",
		"http://localhost:8080/hook",
		"http://10.0.0.8/hook",
		"http://169.254.169.254/latest/meta-data",
		"http://[::1]/hook",
		"file:///tmp/hook",
		"https://user:secret@example.com/hook",
	} {
		t.Run(target, func(t *testing.T) {
			if err := validateWebhookURL(target); err == nil {
				t.Fatalf("应拒绝 Webhook URL: %s", target)
			}
		})
	}
}

func TestValidateWebhookURLAllowsPublicHTTPTargets(t *testing.T) {
	for _, target := range []string{
		"https://example.com/hook",
		"http://8.8.8.8/hook",
	} {
		t.Run(target, func(t *testing.T) {
			if err := validateWebhookURL(target); err != nil {
				t.Fatalf("不应拒绝公开 Webhook URL %s: %v", target, err)
			}
		})
	}
}

func TestWebhookDatabaseFailureIsNotAcknowledged(t *testing.T) {
	db, _, userID := setupHabitTest(t)
	h := NewWebhookHandler(db)
	router := newTestGin()
	router.Use(func(c *gin.Context) { withUser(c, userID); c.Next() })
	router.GET("/webhooks", h.List)
	router.POST("/webhooks", h.Create)
	router.DELETE("/webhooks/:id", h.Delete)
	for _, tc := range []struct {
		method, path, body string
	}{
		{"GET", "/webhooks", ""},
		{"POST", "/webhooks", `{"url":"https://example.com/hook","event":"task.created","name":"test"}`},
		{"DELETE", "/webhooks/1", ""},
	} {
		t.Run(tc.method, func(t *testing.T) {
			ctx, cancel := context.WithCancel(context.Background())
			cancel()
			req := httptest.NewRequest(tc.method, tc.path, strings.NewReader(tc.body)).WithContext(ctx)
			req.Header.Set("Content-Type", "application/json")
			w := httptest.NewRecorder()
			router.ServeHTTP(w, req)
			if w.Code != http.StatusInternalServerError {
				t.Fatalf("database failure acknowledged: status=%d body=%s", w.Code, w.Body.String())
			}
		})
	}
}
