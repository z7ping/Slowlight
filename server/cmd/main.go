package main

import (
	"slowlight/internal/diagnostics"
	"os"
	"strings"
	"time"

	"github.com/gin-gonic/gin"

	"slowlight/internal/caldav"
	"slowlight/internal/config"
	"slowlight/internal/handler"
	"slowlight/internal/integration"
)

func main() {
	config.LoadEnv(".env")
	build := currentVersion()
	diagnostics.Configure(build.Version, build.CommitHash)
	db, err := config.InitDB()
	if err != nil {
		diagnostics.Logger().With(diagnostics.ErrorAttrs(err)...).Error("数据库初始化失败", "event.name", "database.init.failed")
		os.Exit(1)
	}

	// A single persisted database cutover governs every hierarchy reader and
	// writer. Never start an old binary against a converted database.
	hierarchy, err := config.ResolveTaskHierarchy(db, os.Getenv("SLOWLIGHT_TASK_HIERARCHY_CUTOVER") == "1")
	if err != nil {
		diagnostics.Logger().With(diagnostics.ErrorAttrs(err)...).Error("任务层级初始化失败", "event.name", "task.hierarchy.init.failed")
		os.Exit(1)
	}
	changes := handler.NewChangeHub()
	r := gin.New()
	r.Use(requestLogging(diagnostics.Logger()), safeRecovery(diagnostics.Logger()), changes.WorkspaceChanges())
	corsOrigins := getCorsOrigins()
	r.Use(func(c *gin.Context) {
		origin := c.Request.Header.Get("Origin")
		if origin != "" && isOriginAllowed(origin, corsOrigins) {
			c.Header("Access-Control-Allow-Origin", origin)
			c.Header("Access-Control-Allow-Credentials", "true")
		}
		c.Header("Access-Control-Expose-Headers", "X-Slowlight-Account-ID")
		c.Header("Access-Control-Allow-Methods", "GET, POST, PUT, PATCH, DELETE, OPTIONS")
		c.Header("Access-Control-Allow-Headers", "Content-Type, Authorization, X-Slowlight-Account-ID")
		if c.Request.Method == "OPTIONS" {
			c.AbortWithStatus(204)
			return
		}
		c.Next()
	})

	r.GET("/health", func(c *gin.Context) {
		c.JSON(200, gin.H{"status": "ok"})
	})

	// Public read-only metadata; no JWT changes or login dependency.
	r.GET("/api/version", serverVersionHandler)

	authHandler := handler.NewAuthHandler(db)
	githubAuth := handler.NewGitHubOAuthHandler(db)
	// OAuth 回调由 GitHub 浏览器访问；客户端通过一次性凭据领取登录结果。
	r.POST("/api/auth/github/start", githubAuth.Start)
	r.GET("/api/auth/github/callback", githubAuth.Callback)
	r.POST("/api/auth/github/poll", githubAuth.Poll)
    r.POST("/api/auth/github/device/status", githubAuth.DeviceStatus)
    r.POST("/api/auth/github/device/start", githubAuth.DeviceStart)
    r.POST("/api/auth/github/device/link/start", handler.AuthMiddleware(), githubAuth.DeviceLinkStart)
	r.POST("/api/auth/github/link/start", handler.AuthMiddleware(), githubAuth.LinkStart)
	r.POST("/api/auth/register", authHandler.Register)
	r.POST("/api/auth/login", authHandler.Login)
	// Refresh token 不通过过期的 Access JWT 鉴权；服务端校验哈希并轮换。
	r.POST("/api/auth/refresh", authHandler.Refresh)
	r.POST("/api/auth/logout", authHandler.Logout)
	r.POST("/api/auth/cli/start", authHandler.StartCLILogin)
	r.POST("/api/auth/cli/poll", authHandler.PollCLILogin)

	actionIngest := handler.SourceActionIngestConfig{
		Enabled: os.Getenv("SLOWLIGHT_ACTION_INGEST_ENABLED") == "1",
		HierarchyEnabled: hierarchy,
	}
	integrationTokens := handler.NewIntegrationTokenHandler(db, actionIngest.Enabled)
	taskHandler := handler.NewTaskHandler(db, hierarchy)
	reviewHandler := handler.NewReviewHandler(db)
	inboxHandler := handler.NewInboxHandler(db, hierarchy)
	r.GET("/api/tasks/today", integrationTokens.Authorize(handler.ScopeTasksRead), taskHandler.GetTodayTasks)
	r.GET("/api/review/today", integrationTokens.Authorize(handler.ScopeReviewRead), reviewHandler.GetTodayReview)
	r.POST("/api/inbox", integrationTokens.Authorize(handler.ScopeInboxWrite), inboxHandler.QuickAdd)
	knowledgeHandler := handler.NewDailyKnowledgeHandler(db)
	knowledgeHandler.Events = changes
	r.POST("/api/daily-knowledge", integrationTokens.Authorize("mcp:knowledge:write"), knowledgeHandler.Account, knowledgeHandler.Create)

	api := r.Group("/api")
	api.Use(handler.AuthMiddleware())
	{
		api.GET("/events", knowledgeHandler.Account, changes.Stream)
		api.GET("/daily-knowledge", knowledgeHandler.Account, knowledgeHandler.List)
		api.GET("/daily-knowledge/:id", knowledgeHandler.Account, knowledgeHandler.Get)
		api.PUT("/daily-knowledge/:id/state", knowledgeHandler.Account, knowledgeHandler.SetState)
		api.GET("/auth/profile", authHandler.GetProfile)
		api.PATCH("/auth/profile", authHandler.UpdateProfile)
		api.GET("/auth/password/status", authHandler.PasswordStatus)
		api.POST("/auth/password/setup", authHandler.SetupPassword)
		api.POST("/auth/password/change", authHandler.ChangePassword)
		api.GET("/auth/providers", authHandler.GetLinkedProviders)
		api.POST("/auth/cli/approve", authHandler.ApproveCLILogin)
		api.POST("/auth/integration-tokens", integrationTokens.Create)
		api.GET("/auth/integration-tokens", integrationTokens.List)
		api.DELETE("/auth/integration-tokens/:id", integrationTokens.Revoke)
		r.GET("/api/undo-receipt", integrationTokens.Authorize("mcp:undo-receipts:read"), handler.GetDeletionUndoReceipt(db))

		listHandler := handler.NewListHandler(db)
		subtaskHandler := handler.NewSubtaskHandler(db, hierarchy)
		sessionHandler := handler.NewSessionHandler(db)
		tagHandler := handler.NewTagHandler(db, hierarchy)
		tagLinksHandler := handler.NewTagLinksHandler(db)

		r.GET("/api/lists", integrationTokens.Authorize("mcp:lists:read"), listHandler.GetLists)
		r.GET("/api/lists/stats", integrationTokens.Authorize("mcp:lists:read"), listHandler.GetStats)
		r.GET("/api/lists/:id/tasks", integrationTokens.Authorize("mcp:lists:read"), taskHandler.GetTasksByList)
		r.POST("/api/lists", integrationTokens.Authorize("mcp:lists:write"), listHandler.CreateList)
		r.PUT("/api/lists/:id", integrationTokens.Authorize("mcp:lists:write"), listHandler.UpdateList)
		r.DELETE("/api/lists/:id", integrationTokens.Authorize("mcp:lists:delete"), listHandler.DeleteList)
		r.POST("/api/lists/undo", integrationTokens.Authorize("mcp:lists:write"), listHandler.UndoListDelete)

		r.GET("/api/tags", integrationTokens.Authorize("mcp:tags:read"), tagHandler.GetTags)
		r.GET("/api/tags/stats", integrationTokens.Authorize("mcp:tags:read"), tagHandler.GetStats)
		r.GET("/api/tags/:id/tasks", integrationTokens.Authorize("mcp:tags:read"), tagHandler.GetTasksByTag)
		r.POST("/api/tags", integrationTokens.Authorize("mcp:tags:write"), tagHandler.CreateTag)
		r.PUT("/api/tags/:id", integrationTokens.Authorize("mcp:tags:write"), tagHandler.UpdateTag)
		r.DELETE("/api/tags/:id", integrationTokens.Authorize("mcp:tags:delete"), tagHandler.DeleteTag)
		r.GET("/api/tags/:id/usage", integrationTokens.Authorize("mcp:tag-impact:read"), tagHandler.GetDeletionImpact)
		api.POST("/tags/undo", tagHandler.UndoTagDelete)
		r.GET("/api/tag-links/:entity/:id", integrationTokens.Authorize("mcp:tag-links:read"), tagLinksHandler.Get)
		r.PUT("/api/tag-links/:entity/:id", integrationTokens.Authorize("mcp:tag-links:write"), tagLinksHandler.Put)

		r.GET("/api/tasks", integrationTokens.Authorize("mcp:tasks:read"), taskHandler.GetTasks)
		r.GET("/api/tasks/search", integrationTokens.Authorize("mcp:tasks:read"), taskHandler.SearchTasks)
		r.GET("/api/tasks/:id", integrationTokens.Authorize("mcp:tasks:read"), taskHandler.GetTask)
		r.GET("/api/tasks/completed", integrationTokens.Authorize("mcp:tasks:read"), taskHandler.GetCompletedTasks)
		r.POST("/api/tasks", integrationTokens.Authorize("mcp:tasks:write"), taskHandler.CreateTask)
		r.PUT("/api/tasks/:id", integrationTokens.Authorize("mcp:tasks:write"), taskHandler.UpdateTask)
		r.DELETE("/api/tasks/:id", integrationTokens.Authorize("mcp:tasks:delete"), taskHandler.DeleteTask)
		r.PATCH("/api/tasks/:id/complete", integrationTokens.Authorize("mcp:tasks:write"), taskHandler.CompleteTask)
		r.PATCH("/api/tasks/:id/cancellation", integrationTokens.Authorize("mcp:tasks:write"), taskHandler.SetTaskCancellation)
		r.PATCH("/api/tasks/:id/postpone", integrationTokens.Authorize("mcp:tasks:write"), taskHandler.PostponeTask)
		r.GET("/api/tasks/stats", integrationTokens.Authorize("mcp:tasks:read"), taskHandler.GetStatsConsistent)

		r.GET("/api/tasks/:id/subtasks", integrationTokens.Authorize("mcp:tasks:read"), subtaskHandler.GetSubtasks)
		r.GET("/api/tasks/:id/subtasks/progress", integrationTokens.Authorize("mcp:tasks:read"), subtaskHandler.GetSubtaskProgress)
		r.POST("/api/tasks/:id/subtasks", integrationTokens.Authorize("mcp:tasks:write"), subtaskHandler.CreateSubtask)
		r.PUT("/api/tasks/:id/subtasks/:subtaskId", integrationTokens.Authorize("mcp:tasks:write"), subtaskHandler.UpdateSubtask)
		r.PATCH("/api/tasks/:id/subtasks/:subtaskId/toggle", integrationTokens.Authorize("mcp:tasks:write"), subtaskHandler.ToggleSubtask)
		r.DELETE("/api/tasks/:id/subtasks/:subtaskId", integrationTokens.Authorize("mcp:tasks:delete"), subtaskHandler.DeleteSubtask)

		r.POST("/api/sessions/start", integrationTokens.Authorize("mcp:sessions:write"), sessionHandler.StartSession)
		r.POST("/api/sessions/end", integrationTokens.Authorize("mcp:sessions:write"), sessionHandler.EndSession)
		r.POST("/api/sessions/pause", integrationTokens.Authorize("mcp:sessions:write"), sessionHandler.PauseSession)
		r.POST("/api/sessions/resume", integrationTokens.Authorize("mcp:sessions:write"), sessionHandler.ResumeSession)
		r.GET("/api/sessions/active", integrationTokens.Authorize("mcp:sessions:read"), sessionHandler.GetActiveSession)
		r.GET("/api/sessions/stats", integrationTokens.Authorize("mcp:sessions:read"), sessionHandler.GetStats)
		r.GET("/api/sessions/today", integrationTokens.Authorize("mcp:sessions:read"), sessionHandler.GetTodayStats)

		reminderHandler := handler.NewReminderHandler(db)
		r.GET("/api/reminder/config", integrationTokens.Authorize("mcp:reminder:read"), reminderHandler.GetConfig)
		r.PUT("/api/reminder/config", integrationTokens.Authorize("mcp:reminder:write"), reminderHandler.SaveConfig)
		r.POST("/api/reminder/start-work", integrationTokens.Authorize("mcp:reminder:write"), reminderHandler.StartWork)
		r.POST("/api/reminder/start-rest", integrationTokens.Authorize("mcp:reminder:write"), reminderHandler.StartRest)
		r.POST("/api/reminder/end-rest", integrationTokens.Authorize("mcp:reminder:write"), reminderHandler.EndRest)
		r.POST("/api/reminder/skip-rest", integrationTokens.Authorize("mcp:reminder:write"), reminderHandler.SkipRest)
		r.GET("/api/reminder/stats", integrationTokens.Authorize("mcp:reminder:read"), reminderHandler.GetStats)
		r.GET("/api/reminder/today", integrationTokens.Authorize("mcp:reminder:read"), reminderHandler.GetTodayStats)
		api.POST("/reminder/rest-facts", reminderHandler.UploadRestFact)
		r.GET("/api/reminder/rest-facts", integrationTokens.Authorize("mcp:rest-facts:read"), reminderHandler.ListRestFacts)

		habitHandler := handler.NewHabitHandler(db)
		r.GET("/api/habits", integrationTokens.Authorize("mcp:habits:read"), habitHandler.GetHabits)
		r.GET("/api/habits/search", integrationTokens.Authorize("mcp:habits:read"), habitHandler.GetHabits)
		r.POST("/api/habits", integrationTokens.Authorize("mcp:habits:write"), habitHandler.CreateHabit)
		r.PUT("/api/habits/:id", integrationTokens.Authorize("mcp:habits:write"), habitHandler.UpdateHabit)
		r.DELETE("/api/habits/:id", integrationTokens.Authorize("mcp:habits:delete"), habitHandler.DeleteHabit)
		r.POST("/api/habits/:id/checkin", integrationTokens.Authorize("mcp:habits:write"), habitHandler.CheckInHabit)
		r.DELETE("/api/habits/:id/checkin", integrationTokens.Authorize("mcp:habits:delete"), habitHandler.UncheckInHabit)
		r.GET("/api/habits/:id/logs", integrationTokens.Authorize("mcp:habits:read"), habitHandler.GetHabitLogs)
		r.GET("/api/habits/:id/occurrences", integrationTokens.Authorize("mcp:habits:read"), habitHandler.GetHabitOccurrences)
		r.PUT("/api/habits/:id/occurrences", integrationTokens.Authorize("mcp:habits:write"), habitHandler.SetHabitOccurrenceCancellation)
		api.POST("/habits/:id/occurrences/import", habitHandler.ImportHabitOccurrenceCancellations)
		r.PUT("/api/habits/:id/logs/:logId", integrationTokens.Authorize("mcp:habits:write"), habitHandler.UpdateHabitLog)
        r.DELETE("/api/habits/:id/logs/:logId", integrationTokens.Authorize("mcp:habits:delete"), habitHandler.DeleteHabitLog)
		r.GET("/api/habits/:id/streak", integrationTokens.Authorize("mcp:habits:read"), habitHandler.GetHabitStreak)

		systemTagHandler := handler.NewSystemTagHandler(db)
		r.GET("/api/system-tags", integrationTokens.Authorize("mcp:system-tags:read"), systemTagHandler.GetSystemTags)
		r.GET("/api/system-tags/usage", integrationTokens.Authorize("mcp:system-tags:read"), systemTagHandler.GetSystemTagUsage)
		r.POST("/api/system-tags", integrationTokens.Authorize("mcp:system-tags:write"), systemTagHandler.CreateSystemTag)
		r.PUT("/api/system-tags/:id", integrationTokens.Authorize("mcp:system-tags:write"), systemTagHandler.UpdateSystemTag)
		r.DELETE("/api/system-tags/:id", integrationTokens.Authorize("mcp:system-tags:delete"), systemTagHandler.DeleteSystemTag)
		r.POST("/api/system-tags/undo", integrationTokens.Authorize("mcp:system-tags:write"), systemTagHandler.UndoSystemTagDelete)

		syncChangesHandler := handler.NewSyncChangesHandler(db, hierarchy)
		api.GET("/sync/changes", syncChangesHandler.GetChanges)

		migrationHandler := handler.NewMigrationHandler(db, hierarchy)
		api.POST("/migration/preview", migrationHandler.PreviewMigration)
		api.POST("/migration/execute", migrationHandler.ExecuteMigration)
		api.POST("/migration/recover", migrationHandler.RecoverMigration)
		api.GET("/migration/reports/latest", migrationHandler.GetLatestReport)
		api.GET("/migration/reports", migrationHandler.GetReports)

		r.GET("/api/review/today/timeline", integrationTokens.Authorize("mcp:review:read"), reviewHandler.GetTodayTimeline)
		r.GET("/api/review/tasks", integrationTokens.Authorize("mcp:review:read"), reviewHandler.GetTasksReview)

		// 用户自己的 Observation / Reflection，是 Review 闭环的一部分。
		reflectionHandler := handler.NewReflectionHandler(db)
		r.GET("/api/reflections", integrationTokens.Authorize("mcp:reflections:read"), reflectionHandler.List)
		r.POST("/api/reflections", integrationTokens.Authorize("mcp:reflections:write"), reflectionHandler.Create)
		r.PATCH("/api/reflections/:id", integrationTokens.Authorize("mcp:reflections:write"), reflectionHandler.Update)

		analyticsHandler := handler.NewAnalyticsHandler(db)
		r.GET("/api/analytics/output", integrationTokens.Authorize("mcp:analytics:read"), analyticsHandler.GetOutputStats)
		r.GET("/api/analytics/time-distribution", integrationTokens.Authorize("mcp:analytics:read"), analyticsHandler.GetTimeDistribution)
		r.GET("/api/analytics/weekly-review", integrationTokens.Authorize("mcp:analytics:read"), analyticsHandler.GetWeeklyReview)
		r.GET("/api/analytics/daily-trend", integrationTokens.Authorize("mcp:analytics:read"), analyticsHandler.GetDailyTrendConsistent)
		r.GET("/api/analytics/dimension-summary", integrationTokens.Authorize("mcp:analytics:read"), analyticsHandler.GetDimensionSummaryConsistent)

		integrationHandler := integration.NewHandler(db)
		api.GET("/integration/platforms", integrationHandler.ListPlatforms)
		api.GET("/integration/:platform/config", integrationHandler.GetConfig)
		api.POST("/integration/:platform/config", integrationHandler.SaveConfig)
		api.POST("/integration/:platform/create-template", integrationHandler.CreateTemplate)
		api.POST("/integration/:platform/connect-existing", integrationHandler.ConnectExisting)
		api.POST("/integration/:platform/sync-all", integrationHandler.SyncAll)
		api.POST("/integration/:platform/sync-tasks", integrationHandler.SyncTasks)
		api.POST("/integration/:platform/sync-sessions", integrationHandler.SyncSessions)
		api.POST("/integration/:platform/sync-reminders", integrationHandler.SyncReminders)
		api.POST("/integration/:platform/sync-tags", integrationHandler.SyncTags)
		api.POST("/integration/:platform/import", integrationHandler.Import)
		api.GET("/integration/:platform/calendars", integrationHandler.ListCalendars)
		api.POST("/integration/:platform/sync-calendar", integrationHandler.SyncToCalendar)

		dailyTodoHandler := handler.NewDailyTodoHandler(db)
		api.GET("/feishu/daily-todo/workspace", dailyTodoHandler.CheckAccount, dailyTodoHandler.Workspace)
		api.POST("/feishu/daily-todo/inspect", dailyTodoHandler.CheckAccount, dailyTodoHandler.Inspect)
		api.POST("/feishu/daily-todo/config", dailyTodoHandler.CheckAccount, dailyTodoHandler.Save)
		api.POST("/feishu/daily-todo/preview", dailyTodoHandler.CheckAccount, dailyTodoHandler.Preview)
		api.POST("/feishu/daily-todo/execute", dailyTodoHandler.CheckAccount, dailyTodoHandler.Execute)
		api.POST("/feishu/daily-todo/auto", dailyTodoHandler.CheckAccount, dailyTodoHandler.Auto)
		api.GET("/feishu/daily-todo/records", dailyTodoHandler.CheckAccount, dailyTodoHandler.Records)
		api.POST("/feishu/daily-todo/reconcile", dailyTodoHandler.CheckAccount, dailyTodoHandler.Reconcile)
		api.POST("/feishu/daily-todo/recover", dailyTodoHandler.CheckAccount, dailyTodoHandler.Recover)
		api.POST("/feishu/daily-todo/templates", dailyTodoHandler.CheckAccount, dailyTodoHandler.SaveTemplate)

		webhookHandler := handler.NewWebhookHandler(db)
		api.GET("/webhooks", webhookHandler.List)
		api.POST("/webhooks", webhookHandler.Create)
		api.PUT("/webhooks/:id", webhookHandler.Update)
		api.DELETE("/webhooks/:id", webhookHandler.Delete)
		api.POST("/webhooks/:id/test", webhookHandler.Test)

		planHandler := handler.NewPlanHandler(db)
		api.GET("/season-focuses", planHandler.ListFocuses)
		api.POST("/season-focuses", planHandler.CreateFocus)
		api.PUT("/season-focuses/:id", planHandler.UpdateFocus)
		api.DELETE("/season-focuses/:id", planHandler.DeleteFocus)
		api.GET("/trials", planHandler.ListTrials)
		api.POST("/trials", planHandler.CreateTrial)
		api.PUT("/trials/:id", planHandler.UpdateTrial)
		api.DELETE("/trials/:id", planHandler.DeleteTrial)

		reviewArchiveHandler := handler.NewReviewArchiveHandler(db)
		api.GET("/saved-quotes", reviewArchiveHandler.ListSavedQuotes)
		api.POST("/saved-quotes", reviewArchiveHandler.CreateSavedQuote)
		api.DELETE("/saved-quotes/:id", reviewArchiveHandler.DeleteSavedQuote)
		api.GET("/milestones", reviewArchiveHandler.ListMilestones)
		api.POST("/milestones", reviewArchiveHandler.CreateMilestone)
		api.PUT("/milestones/:id", reviewArchiveHandler.UpdateMilestone)
		api.DELETE("/milestones/:id", reviewArchiveHandler.DeleteMilestone)

		r.GET("/api/inbox", integrationTokens.Authorize("mcp:inbox:read"), inboxHandler.GetInbox)
		r.POST("/api/inbox/:id/move", integrationTokens.Authorize("mcp:inbox:write"), inboxHandler.MoveTo)
		r.GET("/api/inbox/count", integrationTokens.Authorize("mcp:inbox:read"), inboxHandler.GetCount)

		caldavHandler := caldav.NewHandler(db)
		api.GET("/caldav/config", caldavHandler.GetConfig)
		api.POST("/caldav/config", caldavHandler.SaveConfig)
		api.POST("/caldav/sync", caldavHandler.Sync)
		api.GET("/caldav/status", caldavHandler.GetStatus)
		api.POST("/caldav/test", caldavHandler.Test)

		api.GET("/feishu/config", func(c *gin.Context) {
			c.Request.URL.Path = "/api/integration/feishu/config"
			r.HandleContext(c)
		})
	}

	// Record APIs use the same session/integration auth and sync transactions.
	recordHandler := handler.NewRecordSourceHandler(db, actionIngest)
	handler.RegisterRecordCRUDRoutes(r, integrationTokens, recordHandler)
	handler.RegisterRecordSourceRoutes(r, integrationTokens, recordHandler)

	caldav.StartCron(db, 5*time.Minute, changes.NotifyWorkspace)
	caldav.SyncOnStartup(db, changes.NotifyWorkspace)
	handler.StartInboxReceiptCleanup(db)
	handler.StartDailyTodoCron(db)

	port := os.Getenv("PORT")
	if port == "" {
		port = "8080"
	}
	diagnostics.Logger().Info("服务启动", "event.name", "service.starting", "server.port", port)
	if err := r.Run(":" + port); err != nil {
		diagnostics.Logger().With(diagnostics.ErrorAttrs(err)...).Error("服务监听失败", "event.name", "service.listen.failed")
		os.Exit(1)
	}
}

func getCorsOrigins() []string {
	env := os.Getenv("CORS_ALLOW_ORIGINS")
	if env == "" {
		return []string{
			"http://localhost:3000",
			"http://localhost:8080",
			"http://localhost:8088",
			"http://127.0.0.1:3000",
			"http://127.0.0.1:8080",
			"http://127.0.0.1:8088",
		}
	}
	origins := strings.Split(env, ",")
	for i := range origins {
		origins[i] = strings.TrimSpace(origins[i])
	}
	return origins
}

func isOriginAllowed(origin string, allowed []string) bool {
	for _, a := range allowed {
		if strings.EqualFold(a, origin) {
			return true
		}
	}
	return false
}
