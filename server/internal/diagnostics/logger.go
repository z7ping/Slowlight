// Package diagnostics provides the server's structured operational log boundary.
// Only allowlisted, non-sensitive fields should be passed to the logger.
package diagnostics

import (
	"context"
	"fmt"
	"io"
	"log/slog"
	"os"
	"sync/atomic"
	"time"
)

type requestIDKey struct{}

var active atomic.Pointer[slog.Logger]

func NewLogger(w io.Writer, version, commit *string) *slog.Logger {
	handler := slog.NewJSONHandler(w, &slog.HandlerOptions{
		ReplaceAttr: func(groups []string, a slog.Attr) slog.Attr {
			if len(groups) != 0 {
				return a
			}
			switch a.Key {
			case slog.TimeKey:
				return slog.String("timestamp", a.Value.Time().UTC().Format(time.RFC3339Nano))
			case slog.LevelKey:
				a.Key = "severity"
			case slog.MessageKey:
				a.Key = "body"
			}
			return a
		},
	})
	logger := slog.New(handler).With("service.name", "slowlight-server")
	if version != nil {
		logger = logger.With("service.version", *version)
	}
	if commit != nil {
		logger = logger.With("build.commit.sha", *commit)
	}
	// Deployment environment is supplied by the collector from trusted deployment metadata.
	return logger
}

func Configure(version, commit *string) {
	active.Store(NewLogger(os.Stdout, version, commit))
}

func Logger() *slog.Logger {
	if logger := active.Load(); logger != nil {
		return logger
	}
	return NewLogger(os.Stdout, nil, nil)
}

func WithRequestID(ctx context.Context, id string) context.Context {
	return context.WithValue(ctx, requestIDKey{}, id)
}

func RequestID(ctx context.Context) string {
	if ctx==nil{return ""}
	id, _ := ctx.Value(requestIDKey{}).(string)
	return id
}

func ForContext(ctx context.Context) *slog.Logger {
	logger := Logger()
	if id := RequestID(ctx); id != "" {
		logger = logger.With("request_id", id)
	}
	if ctx!=nil { if id := RunID(ctx); id != "" { logger = logger.With("run_id", id) } }
	return logger
}

// ErrorType never formats the error message, which can contain personal data,
// SQL parameters, credentials or provider response bodies.
func ErrorType(err error) string {
	if err == nil {
		return "unknown"
	}
	return fmt.Sprintf("%T", err)
}
