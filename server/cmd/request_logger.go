package main

import (
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"runtime"
	"strings"
	"sync/atomic"
	"time"

	"github.com/gin-gonic/gin"

	"slowlight/internal/diagnostics"
)

var requestSequence atomic.Uint64

func newRequestID() string {
	var b [16]byte
	if _, err := rand.Read(b[:]); err == nil {
		return hex.EncodeToString(b[:])
	}
	return fmt.Sprintf("fallback-%d-%d", time.Now().UnixNano(), requestSequence.Add(1))
}

func safeHTTPMethod(method string) string {
	switch method {
	case http.MethodGet, http.MethodHead, http.MethodPost, http.MethodPut,
		http.MethodPatch, http.MethodDelete, http.MethodOptions, http.MethodConnect, http.MethodTrace:
		return method
	default:
		return "OTHER"
	}
}

// requestLogging records the matched route template, not the raw URL, query,
// IP address, headers, request body, response body or Gin error messages.
func requestLogging(logger *slog.Logger) gin.HandlerFunc {
	return func(c *gin.Context) {
		start := time.Now()
		id := newRequestID()
		c.Request = c.Request.WithContext(diagnostics.WithRequestID(c.Request.Context(), id))
		c.Header("X-Request-ID", id)
		c.Next()

		route := c.FullPath()
		if route == "" {
			route = "<unmatched>"
		}
		status := c.Writer.Status()
		log := logger.With(
			"event.name", "http.request.completed",
			"request_id", id,
			"http.request.method", safeHTTPMethod(c.Request.Method),
			"http.route", route,
			"http.response.status_code", status,
			"duration_ms", time.Since(start).Milliseconds(),
		)
		if status >= http.StatusInternalServerError {
			log.Error("HTTP 请求失败", "error.type", "http_server_error", "error.code", "http_server_error", "error.message", "请求返回服务端错误；结合 request_id 查询业务日志")
		} else {
			log.Info("HTTP 请求结束")
		}
	}
}

// Gin's default recovery can log request headers and panic values. Keep its
// broken-pipe handling, suppress the raw dump, and record safe stack frames.
func safeRecovery(logger *slog.Logger) gin.HandlerFunc {
	return gin.CustomRecoveryWithWriter(io.Discard, func(c *gin.Context, _ interface{}) {
		pcs := make([]uintptr, 32)
		n := runtime.Callers(2, pcs)
		frames := runtime.CallersFrames(pcs[:n])
		var stack strings.Builder
		for {
			frame, more := frames.Next()
			fmt.Fprintf(&stack, "%s:%d\n", frame.Function, frame.Line)
			if !more {
				break
			}
		}
		logger.Error("HTTP 请求发生 panic",
			"event.name", "http.request.panic",
			"request_id", diagnostics.RequestID(c.Request.Context()),
			"error.type", "panic",
			"error.code", "panic",
			"error.message", "请求处理中发生未捕获异常",
			"http.route", c.FullPath(),
			"exception.stacktrace", stack.String(),
		)
		c.AbortWithStatus(http.StatusInternalServerError)
	})
}
