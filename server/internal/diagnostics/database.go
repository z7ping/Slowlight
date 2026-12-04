package diagnostics

import (
	"context"
	"errors"
	"time"

	"gorm.io/gorm"
	"gorm.io/gorm/logger"
)

type dbLogger struct {
	level logger.LogLevel
}

var _ logger.Interface = dbLogger{}

// NewDBLogger deliberately never evaluates the SQL formatting callback or logs
// arbitrary driver messages. The query's values may be private even in errors.
func NewDBLogger() logger.Interface {
	return dbLogger{level: logger.Warn}
}

func (l dbLogger) LogMode(level logger.LogLevel) logger.Interface {
	l.level = level
	return l
}

func (l dbLogger) Info(ctx context.Context, _ string, _ ...interface{}) {
	if l.level >= logger.Info {
		ForContext(ctx).Info("数据库操作", "event.name", "database.info")
	}
}

func (l dbLogger) Warn(ctx context.Context, _ string, _ ...interface{}) {
	if l.level >= logger.Warn {
		ForContext(ctx).Warn("数据库警告", "event.name", "database.warning")
	}
}

func (l dbLogger) Error(ctx context.Context, _ string, _ ...interface{}) {
	if l.level >= logger.Error {
		ForContext(ctx).Error("数据库异常", "event.name", "database.error", "error.type", "gorm_error", "error.code", "gorm_error", "error.message", "GORM 报告异常；原始格式及参数不记录", "code.function", SafeCallsite())
	}
}

func (l dbLogger) Trace(ctx context.Context, begin time.Time, _ func() (string, int64), err error) {
	if l.level == logger.Silent {
		return
	}
	elapsed := time.Since(begin)
	log := ForContext(ctx)
	if err != nil && !errors.Is(err, gorm.ErrRecordNotFound) {
		if l.level >= logger.Error {
			log.With(ErrorAttrs(err)...).Error("数据库查询失败", "event.name", "database.query.failed", "operation", "database.query", "stage", "execute", "outcome", "failed", "code.function", SafeCallsite(), "duration_ms", elapsed.Milliseconds())
		}
		return
	}
	if elapsed >= time.Second && l.level >= logger.Warn {
		log.Warn("数据库慢查询", "event.name", "database.query.slow", "code.function", SafeCallsite(), "duration_ms", elapsed.Milliseconds())
	} else if l.level >= logger.Info {
		log.Info("数据库查询结束", "event.name", "database.query.finished", "duration_ms", elapsed.Milliseconds())
	}
}
