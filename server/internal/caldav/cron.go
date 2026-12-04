package caldav

import (
	"slowlight/internal/diagnostics"
	"errors"
	"time"

	"slowlight/internal/model"

	"gorm.io/gorm"
)

// StartCron 启动 CalDAV 定时同步 goroutine
func StartCron(db *gorm.DB, interval time.Duration) {
	if interval == 0 {
		interval = 5 * time.Minute
	}

	diagnostics.Logger().Info("CalDAV 定时同步已启动", "event.name", "caldav.cron.started", "interval_ms", interval.Milliseconds())

	go func() {
		ticker := time.NewTicker(interval)
		defer ticker.Stop()

		for range ticker.C {
			runSyncAll(db)
		}
	}()
}

// SyncOnStartup 启动时对所有配置了 CalDAV 的用户执行一次同步
func SyncOnStartup(db *gorm.DB) {
	go func() {
		diagnostics.Logger().Info("CalDAV 启动同步开始", "event.name", "caldav.startup_sync.started")
		runSyncAll(db)
		diagnostics.Logger().Info("CalDAV 启动同步结束", "event.name", "caldav.startup_sync.finished")
	}()
}

// runSyncAll 遍历所有配置了 CalDAV 的用户，逐个同步
func runSyncAll(db *gorm.DB) {
	var configs []model.UserConfig
	result := db.Where("key = ?", "caldav").Find(&configs)
	if result.Error != nil {
		diagnostics.Logger().Error("CalDAV 查询配置失败", "event.name", "caldav.config.read.failed", "error.type", diagnostics.ErrorType(result.Error))
		return
	}

	if len(configs) == 0 {
		return
	}

	for _, config := range configs {
		userID := config.UserID

		result, err := SyncAll(db, userID)
		if err != nil {
			// 配置不完整（缺凭据/路径）：跳过该用户，不作为失败
			if errors.Is(err, ErrConfigIncomplete) {
				continue
			}
			diagnostics.Logger().Error("CalDAV 同步失败", "event.name", "caldav.sync.failed", "error.type", diagnostics.ErrorType(err))
			continue
		}

		if result.TasksCreated > 0 || result.TasksUpdated > 0 {
			diagnostics.Logger().Info("CalDAV 同步结果", "event.name", "caldav.sync.result", "project.count", result.ProjectsSynced, "created.count", result.TasksCreated, "updated.count", result.TasksUpdated)
		}
	}
}
