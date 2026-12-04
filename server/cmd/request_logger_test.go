package main

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/gin-gonic/gin"

	"slowlight/internal/diagnostics"
)

func TestStructuredRequestLogging(t *testing.T) {
	var buf bytes.Buffer
	version := "test-version"
	logger := diagnostics.NewLogger(&buf, &version, nil)
	r := gin.New()
	r.Use(requestLogging(logger), safeRecovery(logger))
	r.GET("/items/:id", func(c *gin.Context) {
		if diagnostics.RequestID(c.Request.Context()) == "" {
			t.Error("missing request ID in context")
		}
		c.Status(http.StatusInternalServerError)
	})
	req := httptest.NewRequest(http.MethodGet, "/items/private-value?token=secret-query", nil)
	req.Header.Set("Authorization", "Bearer secret-header")
	req.Header.Set("X-Request-ID", "untrusted-id")
	w := httptest.NewRecorder()
	r.ServeHTTP(w, req)
	var entry map[string]interface{}
	if err := json.Unmarshal(buf.Bytes(), &entry); err != nil {
		t.Fatal(err)
	}
	if entry["severity"] != "ERROR" || entry["http.route"] != "/items/:id" || entry["http.response.status_code"] != float64(500) || entry["service.version"] != version {
		t.Fatalf("unexpected log fields: %v", entry)
	}
	if id := w.Header().Get("X-Request-ID"); id == "" || entry["request_id"] != id || id == "untrusted-id" {
		t.Fatal("request ID not correlated")
	}
	for _, secret := range []string{"private-value", "secret-query", "secret-header", "untrusted-id"} {
		if strings.Contains(buf.String(), secret) {
			t.Fatalf("sensitive value logged: %s", secret)
		}
	}
}

func TestSafeRecovery(t *testing.T) {
	var buf bytes.Buffer
	logger := diagnostics.NewLogger(&buf, nil, nil)
	r := gin.New()
	r.Use(requestLogging(logger), safeRecovery(logger))
	r.GET("/panic", func(c *gin.Context) { panic("private-panic-value") })
	req := httptest.NewRequest(http.MethodGet, "/panic?secret=query", nil)
	req.Header.Set("Authorization", "Bearer private-token")
	w := httptest.NewRecorder()
	r.ServeHTTP(w, req)
	if w.Code != http.StatusInternalServerError {
		t.Fatalf("status = %d", w.Code)
	}
	if strings.Contains(buf.String(), "private-panic-value") || strings.Contains(buf.String(), "private-token") || strings.Contains(buf.String(), "secret=query") {
		t.Fatal("recovery leaked sensitive values")
	}
	lines := strings.Split(strings.TrimSpace(buf.String()), "\n")
	if len(lines) != 2 {
		t.Fatalf("want panic and request events, got %d", len(lines))
	}
	for _, line := range lines {
		var entry map[string]interface{}
		if err := json.Unmarshal([]byte(line), &entry); err != nil {
			t.Fatal(err)
		}
		if entry["request_id"] != w.Header().Get("X-Request-ID") || entry["severity"] != "ERROR" {
			t.Fatalf("uncorrelated error: %v", entry)
		}
	}
}
