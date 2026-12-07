package caldav

import (
	"slowlight/internal/diagnostics"
	"errors"
	"context"
	"time"

	"slowlight/internal/model"

	"gorm.io/gorm"
)

// StartCron 启动 CalDAV 定时同步 goroutine
func StartCron(db *gorm.DB, interval time.Duration, notify ...func(uint)) {
	if interval == 0 {
		interval = 5 * time.Minute
	}

	diagnostics.Logger().Info("CalDAV 定时同步已启动", "event.name", "caldav.cron.started", "interval_ms", interval.Milliseconds())

	go func() {
		ticker := time.NewTicker(interval)
		defer ticker.Stop()

		for range ticker.C {
			runSyncAll(db, notify...)
		}
	}()
}

// SyncOnStartup 启动时对所有配置了 CalDAV 的用户执行一次同步
func SyncOnStartup(db *gorm.DB, notify ...func(uint)) {
	go func() {
		diagnostics.Logger().Info("CalDAV 启动同步开始", "event.name", "caldav.startup_sync.started")
		runSyncAll(db, notify...)
		diagnostics.Logger().Info("CalDAV 启动同步结束", "event.name", "caldav.startup_sync.finished")
	}()
}

// runSyncAll 遍历所有配置了 CalDAV 的用户，逐个同步
func runSyncAll(db *gorm.DB, notify ...func(uint)) {
	ctx:=diagnostics.NewRun(context.Background())
	started:=time.Now()
	log:=diagnostics.ForContext(ctx)
	log.Info("CalDAV 定时同步开始","event.name","caldav.cron.run.started","operation","sync","stage","start")
	failed,partial,skipped,confirmed:=0,0,0,0
	defer func(){outcome:="success";if failed>0||partial>0{outcome="partial";if confirmed==0&&partial==0{outcome="failed"}}else if confirmed==0{outcome="skipped"};log.Info("CalDAV 定时同步结束","event.name","caldav.cron.run.finished","operation","sync","stage","finish","outcome",outcome,"failed.count",failed,"partial.count",partial,"skipped.count",skipped,"confirmed.count",confirmed,"duration_ms",time.Since(started).Milliseconds())}()
	var configs []model.UserConfig
	result := db.WithContext(ctx).Where("key = ?", "caldav").Find(&configs)
	if result.Error != nil {
		failed++
		log.With(diagnostics.ErrorAttrs(result.Error)...).Error("CalDAV 查询配置失败", "event.name", "caldav.config.read.failed")
		return
	}

	if len(configs) == 0 {
		return
	}

	for _, config := range configs {
		userID := config.UserID

		result, err := SyncAll(db.WithContext(ctx), userID)
		if err != nil {
			// 配置不完整（缺凭据/路径）：跳过该用户，不作为失败
			if errors.Is(err, ErrConfigIncomplete) {
				skipped++
				continue
			}
			failed++
			log.With(diagnostics.ErrorAttrs(err)...).Error("CalDAV 同步失败", "event.name", "caldav.sync.failed")
			continue
		}

		if len(result.Errors)>0 { if result.ProjectsSynced==0 {failed++}else{partial++} }else{confirmed++}
		// A partial run may still have committed rows. Unchanged runs stay quiet.
		if result.ListsCreated > 0 || result.TasksCreated > 0 || result.TasksUpdated > 0 {
			for _, send := range notify { if send != nil { send(userID) } }
			log.Info("CalDAV 同步结果", "event.name", "caldav.sync.result", "project.count", result.ProjectsSynced, "created.count", result.TasksCreated, "updated.count", result.TasksUpdated)
		}
	}
}
