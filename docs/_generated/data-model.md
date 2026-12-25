# Go 数据模型（自动生成）

<!-- AUTO-GENERATED: scripts/docs/generate.py；禁止手工修改 -->

权威源：`server/internal/model/*.go`。只收录包含 GORM 标签的结构体；`gorm:"-"` 字段不列出。

> 第一版稳定生成字段名与 Go 类型，用于阻止最常见的模型文档漂移；索引、长度、默认值等精确 GORM 约束仍以源代码为准。

| Model | 来源 | 字段 |
|---|---|---|
| ActionExternalKey | `server/internal/model/action_external_key.go` | `UserID:uint`<br>`SourceID:uint`<br>`ExternalID:string`<br>`Kind:string`<br>`TargetID:uint`<br>`RequestHash:string`<br>`SourceRevision:int`<br>`TargetUpdatedAt:*time.Time`<br>`CreatedAt:time.Time`<br>`UpdatedAt:time.Time` |
| AuthRefreshSession | `server/internal/model/auth_refresh_session.go` | `TokenHash:string`<br>`UserID:uint`<br>`Method:string`<br>`ExpiresAt:time.Time`<br>`ProofAt:time.Time` |
| SystemTag | `server/internal/model/behavior_event.go` | `ID:uint`<br>`UserID:uint`<br>`Name:string`<br>`Icon:string`<br>`Color:string`<br>`DimensionKey:DimensionKey`<br>`SortOrder:int`<br>`IsDefault:bool`<br>`CreatedAt:time.Time`<br>`UpdatedAt:time.Time`<br>`DeletedAt:gorm.DeletedAt` |
| BehaviorEvent | `server/internal/model/behavior_event.go` | `ID:uint`<br>`UserID:uint`<br>`EventType:string`<br>`EntityType:string`<br>`EntityID:uint`<br>`SystemTagID:*uint`<br>`DurationMin:int`<br>`OccurredAt:time.Time`<br>`Metadata:string`<br>`IsDeleted:bool`<br>`CreatedAt:time.Time` |
| DailyKnowledgeItem | `server/internal/model/daily_knowledge.go` | `ID:uint`<br>`UserID:uint`<br>`Source:string`<br>`ExternalID:string`<br>`PublishDay:string`<br>`Title:string`<br>`Category:string`<br>`Summary:string`<br>`Body:string`<br>`SourceURL:string`<br>`Minutes:int`<br>`Saved:bool`<br>`Read:bool`<br>`Revision:int`<br>`CreatedAt:time.Time`<br>`UpdatedAt:time.Time` |
| DailyKnowledgeDecision | `server/internal/model/daily_knowledge.go` | `UserID:uint`<br>`ItemID:uint`<br>`Day:string`<br>`Decision:string` |
| DailyTodoTarget | `server/internal/model/daily_todo.go` | `ID:uint`<br>`UserID:uint`<br>`AppToken:string`<br>`TableID:string`<br>`ConfigJSON:string`<br>`DisplayJSON:string`<br>`PreviewJSON:string`<br>`Revision:uint64`<br>`ManualVerified:bool`<br>`AutoEnabled:bool`<br>`NextRunAt:time.Time`<br>`RunToken:string`<br>`LastResult:string` |
| DailyTodoBinding | `server/internal/model/daily_todo.go` | `ID:uint`<br>`TargetID:uint`<br>`HabitID:uint`<br>`OccurrenceKey:string`<br>`RecordID:string`<br>`Date:string` |
| DailyTodoAttempt | `server/internal/model/daily_todo.go` | `ID:uint`<br>`TargetID:uint`<br>`HabitID:uint`<br>`OccurrenceKey:string`<br>`Date:string`<br>`RunToken:string`<br>`ClientToken:string`<br>`Action:string`<br>`OperationJSON:string`<br>`RecordID:string`<br>`State:string` |
| IntegrationMappingTemplate | `server/internal/model/daily_todo.go` | `ID:uint`<br>`OwnerID:uint`<br>`Provider:string`<br>`Entity:string`<br>`Name:string`<br>`ConfigJSON:string` |
| HabitGoalRevision | `server/internal/model/habit_goal_revision.go` | `ID:uint`<br>`UserID:uint`<br>`HabitID:uint`<br>`Revision:int`<br>`GoalPeriod:string`<br>`GoalMetric:string`<br>`GoalValue:int`<br>`RecordUnit:string`<br>`RecordType:string`<br>`ScheduleRule:string`<br>`EffectiveAt:time.Time` |
| HabitOccurrenceCancellation | `server/internal/model/habit_occurrence_cancellation.go` | `ID:uint`<br>`UserID:uint`<br>`HabitID:uint`<br>`Key:string`<br>`Date:string`<br>`PlannedTime:string`<br>`Cancelled:bool`<br>`Revision:int`<br>`SourceID:*string`<br>`UpdatedAt:time.Time` |
| IntegrationToken | `server/internal/model/integration_token.go` | `ID:uint`<br>`UserID:uint`<br>`User:User`<br>`TokenHash:string`<br>`IssueRequestID:*string`<br>`Name:string`<br>`Scopes:[]string`<br>`RecordSourceID:*uint`<br>`CreatedAt:time.Time`<br>`ExpiresAt:*time.Time`<br>`LastUsedAt:*time.Time`<br>`RevokedAt:*time.Time` |
| InboxWriteReceipt | `server/internal/model/integration_token.go` | `UserID:uint`<br>`User:User`<br>`RequestID:string`<br>`TitleHash:string`<br>`TaskID:uint`<br>`CreatedAt:time.Time` |
| MigrationReport | `server/internal/model/migration_report.go` | `ID:uint`<br>`UserID:uint`<br>`ConflictPolicy:string`<br>`Status:string`<br>`Fingerprint:string`<br>`Created:string`<br>`SourceID:string`<br>`IDMap:string`<br>`CreatedAt:time.Time` |
| User | `server/internal/model/models.go` | `ID:uint`<br>`Username:string`<br>`Email:string`<br>`Password:string`<br>`PasswordLoginEnabled:*bool`<br>`Nickname:string`<br>`Avatar:string`<br>`Timezone:string`<br>`CreatedAt:time.Time`<br>`UpdatedAt:time.Time`<br>`DeletedAt:gorm.DeletedAt` |
| List | `server/internal/model/models.go` | `ID:uint`<br>`UserID:uint`<br>`Name:string`<br>`Icon:string`<br>`Color:string`<br>`SortOrder:int`<br>`IsInbox:bool`<br>`CalDAVURL:string`<br>`CreatedAt:time.Time`<br>`UpdatedAt:time.Time`<br>`DeletedAt:gorm.DeletedAt` |
| Task | `server/internal/model/models.go` | `ID:uint`<br>`UserID:uint`<br>`ListID:uint`<br>`List:List`<br>`Title:string`<br>`Description:string`<br>`DueDate:*FlexibleTime`<br>`DueTime:*string`<br>`IsCompleted:bool`<br>`IsCancelled:bool`<br>`CompletedAt:*time.Time`<br>`Priority:string`<br>`SortOrder:int`<br>`RepeatType:string`<br>`RepeatInterval:int`<br>`RepeatDays:string`<br>`ReminderAt:*FlexibleTime`<br>`ReminderAdvanceMinutes:int`<br>`ParentTaskID:*uint`<br>`LegacySubtaskID:*uint`<br>`Tags:[]Tag`<br>`SystemTagID:*uint`<br>`CalDAVUID:string`<br>`CalDAVTag:string`<br>`TaskType:string`<br>`MoodBefore:int`<br>`MoodAfter:int`<br>`IsMilestone:bool`<br>`RelatedQuestID:*uint`<br>`ObsidianLink:string`<br>`OutputLevel:string`<br>`CreatedAt:time.Time`<br>`UpdatedAt:time.Time`<br>`DeletedAt:gorm.DeletedAt` |
| Habit | `server/internal/model/models.go` | `ID:uint`<br>`UserID:uint`<br>`Name:string`<br>`Icon:string`<br>`Color:string`<br>`RecordType:string`<br>`RecordUnit:string`<br>`RecordTimeLabel:string`<br>`Frequency:string`<br>`ScheduleRule:string`<br>`AllowMultiplePerDay:bool`<br>`GoalPeriod:string`<br>`GoalMetric:string`<br>`GoalValue:int`<br>`TargetDays:int`<br>`StreakCount:int`<br>`PreferredPeriod:string`<br>`SystemTagID:*uint`<br>`GenerateTask:bool`<br>`DurationMin:int`<br>`SpecificTime:string`<br>`ShowCheckinDialog:bool`<br>`ReminderAt:string`<br>`CreatedAt:time.Time`<br>`UpdatedAt:time.Time`<br>`DeletedAt:gorm.DeletedAt` |
| HabitLog | `server/internal/model/models.go` | `ID:uint`<br>`HabitID:uint`<br>`ClientKey:*string`<br>`OccurrenceKey:*string`<br>`Date:string`<br>`Period:string`<br>`CountValue:*int`<br>`OccurredAt:*time.Time`<br>`DurationMin:int`<br>`Note:string`<br>`TaskID:*uint`<br>`CreatedAt:time.Time`<br>`DeletedAt:gorm.DeletedAt` |
| UserConfig | `server/internal/model/models.go` | `ID:uint`<br>`UserID:uint`<br>`Key:string`<br>`Value:string`<br>`CreatedAt:time.Time`<br>`UpdatedAt:time.Time`<br>`DeletedAt:gorm.DeletedAt` |
| SyncLog | `server/internal/model/models.go` | `ID:uint`<br>`UserID:uint`<br>`LastSyncedAt:time.Time`<br>`CreatedAt:time.Time`<br>`UpdatedAt:time.Time` |
| CalDAVSyncState | `server/internal/model/models.go` | `ID:uint`<br>`UserID:uint`<br>`ProjectPath:string`<br>`SyncToken:string`<br>`LastSyncedAt:time.Time`<br>`CreatedAt:time.Time`<br>`UpdatedAt:time.Time` |
| CLILoginSession | `server/internal/model/oauth.go` | `CodeHash:string`<br>`PollHash:string`<br>`UserID:uint`<br>`ExpiresAt:time.Time` |
| OAuthIdentity | `server/internal/model/oauth.go` | `ID:uint`<br>`UserID:uint`<br>`Provider:string`<br>`ProviderUserID:string` |
| OAuthLoginSession | `server/internal/model/oauth.go` | `ID:string`<br>`StateHash:string`<br>`PollHash:string`<br>`CodeVerifier:string`<br>`Status:string`<br>`ErrorCode:string`<br>`ErrorStage:string`<br>`RecoveryToken:string`<br>`DeviceCodeCiphertext:string`<br>`DevicePollInterval:int`<br>`RecoveryAttempts:int`<br>`TargetUserID:uint`<br>`ResultUserID:uint`<br>`ExpiresAt:time.Time` |
| SeasonFocus | `server/internal/model/plan.go` | `ID:uint`<br>`UserID:uint`<br>`SeasonKey:string`<br>`Title:string`<br>`Why:string`<br>`Status:string`<br>`DropReason:string`<br>`SortOrder:int`<br>`CreatedAt:time.Time`<br>`UpdatedAt:time.Time`<br>`DeletedAt:gorm.DeletedAt` |
| Trial | `server/internal/model/plan.go` | `ID:uint`<br>`UserID:uint`<br>`FocusID:*uint`<br>`Title:string`<br>`Hypothesis:string`<br>`Reality:string`<br>`Status:string`<br>`DropReason:string`<br>`StartedAt:time.Time`<br>`EndedAt:*time.Time`<br>`CreatedAt:time.Time`<br>`UpdatedAt:time.Time`<br>`DeletedAt:gorm.DeletedAt` |
| RecordType | `server/internal/model/record.go` | `ID:uint`<br>`UserID:uint`<br>`Kind:string`<br>`Name:string`<br>`Icon:string`<br>`Color:string`<br>`SortOrder:int`<br>`DisabledAt:*time.Time`<br>`Revision:int`<br>`CreatedAt:time.Time`<br>`UpdatedAt:time.Time` |
| RecordSource | `server/internal/model/record.go` | `ID:uint`<br>`UserID:uint`<br>`Name:string`<br>`DisabledAt:*time.Time`<br>`Revision:int`<br>`CreatedAt:time.Time`<br>`UpdatedAt:time.Time` |
| OutputRecord | `server/internal/model/record.go` | `ID:uint`<br>`UserID:uint`<br>`TypeID:uint`<br>`Title:string`<br>`Description:string`<br>`OccurredAt:*time.Time`<br>`OccurredDate:string`<br>`SourceID:*uint`<br>`ExternalID:*string`<br>`SourceURL:string`<br>`LocalNote:string`<br>`ClientRequestID:*string`<br>`RequestFingerprint:*string`<br>`SourceRevision:int`<br>`LocalRevision:int`<br>`CreatedAt:time.Time`<br>`UpdatedAt:time.Time`<br>`DeletedAt:gorm.DeletedAt` |
| SummaryRecord | `server/internal/model/record.go` | `ID:uint`<br>`UserID:uint`<br>`TypeID:uint`<br>`Title:string`<br>`ContentMarkdown:string`<br>`PeriodStart:string`<br>`PeriodEnd:string`<br>`RecordedAt:time.Time`<br>`SourceID:*uint`<br>`ExternalID:*string`<br>`SourceURL:string`<br>`LocalNote:string`<br>`ClientRequestID:*string`<br>`RequestFingerprint:*string`<br>`SourceRevision:int`<br>`LocalRevision:int`<br>`CreatedAt:time.Time`<br>`UpdatedAt:time.Time`<br>`DeletedAt:gorm.DeletedAt` |
| RecordExternalKey | `server/internal/model/record.go` | `UserID:uint`<br>`SourceID:uint`<br>`ExternalID:string`<br>`Kind:string`<br>`RecordID:uint`<br>`CreatedAt:time.Time`<br>`UpdatedAt:time.Time`<br>`DeletedAt:gorm.DeletedAt` |
| OutputRecordTag | `server/internal/model/record.go` | `RecordID:uint`<br>`TagID:uint` |
| SummaryRecordTag | `server/internal/model/record.go` | `RecordID:uint`<br>`TagID:uint` |
| RecordLink | `server/internal/model/record.go` | `UserID:uint`<br>`RecordKind:string`<br>`RecordID:uint`<br>`TargetKind:string`<br>`TargetID:uint`<br>`CreatedAt:time.Time` |
| RecordIntentReceipt | `server/internal/model/record.go` | `UserID:uint`<br>`RequestID:string`<br>`RequestHash:string`<br>`Kind:string`<br>`Operation:string`<br>`RecordID:uint`<br>`LocalRevision:int`<br>`SourceRevision:int`<br>`Deleted:bool`<br>`CreatedAt:time.Time` |
| Reflection | `server/internal/model/reflection.go` | `ID:uint`<br>`UserID:uint`<br>`ClientRequestID:*string`<br>`EntryType:string`<br>`QuestionID:string`<br>`DimensionKey:DimensionKey`<br>`Content:string`<br>`CreationContentHash:string`<br>`Context:string`<br>`CreatedAt:time.Time`<br>`UpdatedAt:time.Time`<br>`DeletedAt:gorm.DeletedAt` |
| ReminderConfig | `server/internal/model/reminder.go` | `ID:uint`<br>`UserID:uint`<br>`WorkMinutes:int`<br>`MicroRestSeconds:int`<br>`LongRestMinutes:int`<br>`MicroRestsBeforeLong:int`<br>`LockScreenMode:string`<br>`NotifyBeforeSec:int`<br>`AutoLoop:bool`<br>`AutoStartOnLaunch:bool`<br>`MicroRestStrict:bool`<br>`LongRestStrict:bool`<br>`AllowPostponeMicro:bool`<br>`AllowPostponeLong:bool`<br>`CreatedAt:time.Time`<br>`UpdatedAt:time.Time` |
| ReminderSession | `server/internal/model/reminder.go` | `ID:uint`<br>`UserID:uint`<br>`StartedAt:time.Time`<br>`WorkEndedAt:*time.Time`<br>`RestEndedAt:*time.Time`<br>`WorkSeconds:int`<br>`RestSeconds:int`<br>`SkippedRest:bool`<br>`Device:string`<br>`CreatedAt:time.Time` |
| ReminderRestFact | `server/internal/model/reminder.go` | `ID:uint`<br>`UserID:uint`<br>`ClientKey:string`<br>`DeviceID:string`<br>`StartedAt:time.Time`<br>`EndedAt:time.Time`<br>`DurationSeconds:int`<br>`CreatedAt:time.Time` |
| SavedQuote | `server/internal/model/review_archive.go` | `ID:uint`<br>`UserID:uint`<br>`QuoteText:string`<br>`SourceLabel:string`<br>`PeriodKey:string`<br>`CreatedAt:time.Time`<br>`DeletedAt:gorm.DeletedAt` |
| MilestoneRecord | `server/internal/model/review_archive.go` | `ID:uint`<br>`UserID:uint`<br>`Kind:string`<br>`Title:string`<br>`Note:string`<br>`OccurredOn:string`<br>`CreatedAt:time.Time`<br>`UpdatedAt:time.Time`<br>`DeletedAt:gorm.DeletedAt` |
| WorkSession | `server/internal/model/session.go` | `ID:uint`<br>`UserID:uint`<br>`SessionType:string`<br>`TargetMinutes:int`<br>`NaturallyCompleted:bool`<br>`StartedAt:time.Time`<br>`EndedAt:*time.Time`<br>`DurationSec:int`<br>`PausedAt:*time.Time`<br>`PausedDurationSec:int`<br>`Revision:int`<br>`Device:string`<br>`TaskID:*uint`<br>`SystemTagID:*uint`<br>`CreatedAt:time.Time` |
| Subtask | `server/internal/model/subtask.go` | `ID:uint`<br>`TaskID:uint`<br>`Title:string`<br>`IsCompleted:bool`<br>`SortOrder:int`<br>`CreatedAt:time.Time`<br>`UpdatedAt:time.Time` |
| Tag | `server/internal/model/tag.go` | `ID:uint`<br>`Name:string`<br>`Color:string`<br>`UserID:uint`<br>`CreatedAt:time.Time`<br>`UpdatedAt:time.Time`<br>`DeletedAt:gorm.DeletedAt` |
| TaskTag | `server/internal/model/tag.go` | `TaskID:uint`<br>`TagID:uint` |
| LegacySystemTagAlias | `server/internal/model/tag.go` | `UserID:uint`<br>`SystemTagID:uint`<br>`TagID:uint` |
| HabitTag | `server/internal/model/tag.go` | `HabitID:uint`<br>`TagID:uint` |
| WorkSessionTag | `server/internal/model/tag.go` | `WorkSessionID:uint`<br>`TagID:uint` |
| ReflectionTag | `server/internal/model/tag.go` | `ReflectionID:uint`<br>`TagID:uint` |
| Webhook | `server/internal/model/webhook.go` | `ID:uint`<br>`UserID:uint`<br>`URL:string`<br>`Event:string`<br>`Secret:string`<br>`Name:string`<br>`IsActive:bool`<br>`CreatedAt:time.Time`<br>`UpdatedAt:time.Time` |

## 扫描到的 AutoMigrate

| Model | 触发位置 |
|---|---|
| User | `server/internal/config/database.go` |
| OAuthIdentity | `server/internal/config/database.go` |
| OAuthLoginSession | `server/internal/config/database.go` |
| CLILoginSession | `server/internal/config/database.go` |
| AuthRefreshSession | `server/internal/config/database.go` |
| IntegrationToken | `server/internal/config/database.go` |
| InboxWriteReceipt | `server/internal/config/database.go` |
| List | `server/internal/config/database.go` |
| Task | `server/internal/config/database.go` |
| Subtask | `server/internal/config/database.go` |
| Tag | `server/internal/config/database.go` |
| TaskTag | `server/internal/config/database.go` |
| LegacySystemTagAlias | `server/internal/config/database.go` |
| HabitTag | `server/internal/config/database.go` |
| WorkSession | `server/internal/config/database.go` |
| WorkSessionTag | `server/internal/config/database.go` |
| ReflectionTag | `server/internal/config/database.go` |
| Habit | `server/internal/config/database.go` |
| HabitLog | `server/internal/config/database.go` |
| HabitOccurrenceCancellation | `server/internal/config/database.go` |
| HabitGoalRevision | `server/internal/config/database.go` |
| UserConfig | `server/internal/config/database.go` |
| DailyKnowledgeItem | `server/internal/config/database.go` |
| DailyKnowledgeDecision | `server/internal/config/database.go` |
| DailyTodoTarget | `server/internal/config/database.go` |
| DailyTodoBinding | `server/internal/config/database.go` |
| DailyTodoAttempt | `server/internal/config/database.go` |
| IntegrationMappingTemplate | `server/internal/config/database.go` |
| Webhook | `server/internal/config/database.go` |
| SystemTag | `server/internal/config/database.go` |
| BehaviorEvent | `server/internal/config/database.go` |
| Reflection | `server/internal/config/database.go` |
| RecordType | `server/internal/config/database.go` |
| RecordSource | `server/internal/config/database.go` |
| OutputRecord | `server/internal/config/database.go` |
| SummaryRecord | `server/internal/config/database.go` |
| RecordExternalKey | `server/internal/config/database.go` |
| ActionExternalKey | `server/internal/config/database.go` |
| OutputRecordTag | `server/internal/config/database.go` |
| SummaryRecordTag | `server/internal/config/database.go` |
| RecordLink | `server/internal/config/database.go` |
| RecordIntentReceipt | `server/internal/config/database.go` |
| ReminderRestFact | `server/internal/config/database.go` |
| CalDAVSyncState | `server/internal/config/database.go` |
| MigrationReport | `server/internal/config/database.go` |
| SeasonFocus | `server/internal/config/database.go` |
| Trial | `server/internal/config/database.go` |
| SavedQuote | `server/internal/config/database.go` |
| MilestoneRecord | `server/internal/config/database.go` |
| User | `server/internal/config/integration_token_migration_test.go` |
| IntegrationToken | `server/internal/config/integration_token_migration_test.go` |
| User | `server/internal/config/tag_migration_test.go` |
| List | `server/internal/config/tag_migration_test.go` |
| Tag | `server/internal/config/tag_migration_test.go` |
| SystemTag | `server/internal/config/tag_migration_test.go` |
| Task | `server/internal/config/tag_migration_test.go` |
| TaskTag | `server/internal/config/tag_migration_test.go` |
| BehaviorEvent | `server/internal/config/tag_migration_test.go` |
| Habit | `server/internal/config/tag_migration_test.go` |
| WorkSession | `server/internal/config/tag_migration_test.go` |
| Reflection | `server/internal/config/tag_migration_test.go` |
| LegacySystemTagAlias | `server/internal/config/tag_migration_test.go` |
| HabitTag | `server/internal/config/tag_migration_test.go` |
| WorkSessionTag | `server/internal/config/tag_migration_test.go` |
| ReflectionTag | `server/internal/config/tag_migration_test.go` |
| ActionExternalKey | `server/internal/handler/action_ingest_core_test.go` |
| CLILoginSession | `server/internal/handler/auth_cli_test.go` |
| SeasonFocus | `server/internal/handler/plan_test.go` |
| Trial | `server/internal/handler/plan_test.go` |
| ReminderConfig | `server/internal/handler/reminder.go` |
| ReminderSession | `server/internal/handler/reminder.go` |
| SavedQuote | `server/internal/handler/review_archive_test.go` |
| MilestoneRecord | `server/internal/handler/review_archive_test.go` |
| WorkSession | `server/internal/handler/session.go` |
| User | `server/internal/handler/test_helper.go` |
| OAuthIdentity | `server/internal/handler/test_helper.go` |
| OAuthLoginSession | `server/internal/handler/test_helper.go` |
| AuthRefreshSession | `server/internal/handler/test_helper.go` |
| IntegrationToken | `server/internal/handler/test_helper.go` |
| InboxWriteReceipt | `server/internal/handler/test_helper.go` |
| List | `server/internal/handler/test_helper.go` |
| Task | `server/internal/handler/test_helper.go` |
| Subtask | `server/internal/handler/test_helper.go` |
| Tag | `server/internal/handler/test_helper.go` |
| TaskTag | `server/internal/handler/test_helper.go` |
| LegacySystemTagAlias | `server/internal/handler/test_helper.go` |
| HabitTag | `server/internal/handler/test_helper.go` |
| WorkSessionTag | `server/internal/handler/test_helper.go` |
| ReflectionTag | `server/internal/handler/test_helper.go` |
| Habit | `server/internal/handler/test_helper.go` |
| HabitLog | `server/internal/handler/test_helper.go` |
| HabitOccurrenceCancellation | `server/internal/handler/test_helper.go` |
| HabitGoalRevision | `server/internal/handler/test_helper.go` |
| UserConfig | `server/internal/handler/test_helper.go` |
| DailyKnowledgeItem | `server/internal/handler/test_helper.go` |
| DailyKnowledgeDecision | `server/internal/handler/test_helper.go` |
| DailyTodoTarget | `server/internal/handler/test_helper.go` |
| DailyTodoBinding | `server/internal/handler/test_helper.go` |
| DailyTodoAttempt | `server/internal/handler/test_helper.go` |
| IntegrationMappingTemplate | `server/internal/handler/test_helper.go` |
| SystemTag | `server/internal/handler/test_helper.go` |
| BehaviorEvent | `server/internal/handler/test_helper.go` |
| Reflection | `server/internal/handler/test_helper.go` |
| RecordType | `server/internal/handler/test_helper.go` |
| RecordSource | `server/internal/handler/test_helper.go` |
| OutputRecord | `server/internal/handler/test_helper.go` |
| SummaryRecord | `server/internal/handler/test_helper.go` |
| RecordExternalKey | `server/internal/handler/test_helper.go` |
| ActionExternalKey | `server/internal/handler/test_helper.go` |
| OutputRecordTag | `server/internal/handler/test_helper.go` |
| SummaryRecordTag | `server/internal/handler/test_helper.go` |
| RecordLink | `server/internal/handler/test_helper.go` |
| RecordIntentReceipt | `server/internal/handler/test_helper.go` |
| WorkSession | `server/internal/handler/test_helper.go` |
| ReminderConfig | `server/internal/handler/test_helper.go` |
| ReminderSession | `server/internal/handler/test_helper.go` |
| ReminderRestFact | `server/internal/handler/test_helper.go` |
| CalDAVSyncState | `server/internal/handler/test_helper.go` |
| MigrationReport | `server/internal/handler/test_helper.go` |
| Webhook | `server/internal/handler/test_helper.go` |

共扫描到 120 个 Model/位置组合。
