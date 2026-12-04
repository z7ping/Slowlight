package diagnostics

import (
	"bytes"
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"gorm.io/gorm"
)

func TestDBLoggerDoesNotLogSQLOrErrorValues(t *testing.T) {
	var buf bytes.Buffer
	old := active.Load()
	active.Store(NewLogger(&buf, nil, nil))
	defer active.Store(old)
	ctx := WithRequestID(context.Background(), "request-example")
	l := NewDBLogger()
	l.Trace(ctx, time.Now(), func() (string, int64) {
		t.Error("SQL formatting callback must not be evaluated")
		return "private-sql-value", 1
	}, errors.New("private-driver-error"))
	l.Error(ctx, "private-format %s", "private-argument")
	if strings.Contains(buf.String(), "private-") {
		t.Fatal("database logger exposed private values")
	}
	if !strings.Contains(buf.String(), "database.query.failed") || !strings.Contains(buf.String(), "request-example") {
		t.Fatal("database failure not correlated")
	}
	buf.Reset()
	l.Trace(ctx, time.Now(), nil, gorm.ErrRecordNotFound)
	if buf.Len() != 0 {
		t.Fatal("expected record-not-found must not produce error log")
	}
}
