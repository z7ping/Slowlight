package handler

import (
	"slowlight/internal/diagnostics"
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
	"gorm.io/gorm/clause"

	"slowlight/internal/model"
)

const (
	ScopeTasksRead  = "tasks:read"
	ScopeReviewRead = "review:read"
	ScopeInboxWrite = "inbox:write"

	integrationTokenPrefix = "sl_int_"
	integrationTokenLength = len(integrationTokenPrefix) + 43
	integrationTokenTTL    = 30 * 24 * time.Hour
	integrationUsageInterval = 5 * time.Minute
	integrationContextKey  = "authenticatedIntegration"
)

type IntegrationTokenHandler struct {
	DB *gorm.DB
	actionIngestEnabled bool
}

var integrationDBLogger = diagnostics.NewDBLogger()

func NewIntegrationTokenHandler(db *gorm.DB, enableActionIngest ...bool) *IntegrationTokenHandler {
	return &IntegrationTokenHandler{DB: db.Session(&gorm.Session{Logger: integrationDBLogger}), actionIngestEnabled: len(enableActionIngest)>0 && enableActionIngest[0]}
}

// Authorize 只绑定到支持集成授权的端点。既有客户端仍走同一个会话校验。
func (h *IntegrationTokenHandler) Authorize(scope string) gin.HandlerFunc {
	sessionAuth := AuthMiddleware()
	return func(c *gin.Context) {
		bearer, isBearer := strings.CutPrefix(c.GetHeader("Authorization"), "Bearer ")
		if !isBearer || !strings.HasPrefix(bearer, integrationTokenPrefix) {
			sessionAuth(c)
			return
		}

		const invalid = "集成令牌无效、已到期或已撤销"
		if len(bearer) != integrationTokenLength {
			c.AbortWithStatusJSON(http.StatusUnauthorized, gin.H{"error": invalid})
			return
		}

		db := h.DB.WithContext(c.Request.Context())
		activeAccount := db.Model(&model.User{}).Select("1").Where("users.id = integration_tokens.user_id")
		var token model.IntegrationToken
		err := db.Where("token_hash = ? AND (expires_at IS NULL OR expires_at > ?) AND revoked_at IS NULL",
			refreshHash(bearer), time.Now().UTC()).
			Where("EXISTS (?)", activeAccount).Take(&token).Error
		switch {
		case errors.Is(err, gorm.ErrRecordNotFound):
			c.AbortWithStatusJSON(http.StatusUnauthorized, gin.H{"error": invalid})
		case err != nil:
			c.AbortWithStatusJSON(http.StatusInternalServerError, gin.H{"error": "集成身份验证暂不可用"})
		case !slices.Contains(token.Scopes, scope):
			c.AbortWithStatusJSON(http.StatusForbidden, gin.H{"error": "集成令牌缺少所需权限"})
		default:
			// A list cascade also deletes tasks. A list undo can restore tasks.
			// Do not allow the list scope to bypass the separate task permissions.
			route := c.Request.Method + " " + c.FullPath()
			if token.RecordSourceID != nil {
				if !authorizeBoundRecordSource(c, db, token, route) { return }
			} else if scope == ScopeRecordIngest {
				c.AbortWithStatusJSON(http.StatusForbidden, gin.H{"error": "来源写入需要绑定来源的令牌"})
				return
			}
			if (route == "DELETE /api/lists/:id" && c.Query("delete_tasks") == "true" &&
				!slices.Contains(token.Scopes, "mcp:tasks:delete")) ||
				(route == "POST /api/lists/undo" && !slices.Contains(token.Scopes, "mcp:tasks:write")) {
				c.AbortWithStatusJSON(http.StatusForbidden, gin.H{"error": "集成令牌缺少关联任务权限"})
				return
			}
			if route == "DELETE /api/lists/:id" && c.Query("delete_tasks") == "true" {
				if _, ok := c.GetQuery("expected_tasks"); !ok {
					c.AbortWithStatusJSON(http.StatusBadRequest, gin.H{"error": "级联删除须先核对任务数量"})
					return
				}
			}
			// Observation tags may mutate canonical tags and four types of associations.
			// Require the full affected permission set, even when current usage is zero.
			if route == "DELETE /api/system-tags/:id" || route == "POST /api/system-tags/undo" {
				required := []string{"mcp:tasks:write", "mcp:habits:write", "mcp:sessions:write", "mcp:reflections:write", "mcp:tag-links:write"}
				if c.Request.Method == "DELETE" {
					required = append(required, "mcp:tags:delete")
				} else {
					required = append(required, "mcp:tags:write")
				}
				for _, needed := range required {
					if !slices.Contains(token.Scopes, needed) {
						c.AbortWithStatusJSON(http.StatusForbidden, gin.H{"error": "集成令牌缺少观察标签关联操作权限"})
						return
					}
				}
				if c.Request.Method == "DELETE" {
					for _, field := range []string{"expected_tasks", "expected_habits", "expected_sessions", "expected_reflections"} {
						if _, ok := c.GetQuery(field); !ok {
							c.AbortWithStatusJSON(http.StatusBadRequest, gin.H{"error": "删除观察标签须核对四类关联数量"})
							return
						}
					}
				}
			}
			if !validateIntegrationRouteInput(c) {
				return
			}
			// Record successful authorizations at most once per interval. This is
			// metadata, not part of the business transaction or a usage audit log.
			now := time.Now().UTC()
			if token.LastUsedAt == nil || token.LastUsedAt.Before(now.Add(-integrationUsageInterval)) {
				if err := db.Model(&model.IntegrationToken{}).
					Where("id = ? AND user_id = ? AND revoked_at IS NULL AND (expires_at IS NULL OR expires_at > ?)", token.ID, token.UserID, now).
					Where("last_used_at IS NULL OR last_used_at < ?", now.Add(-integrationUsageInterval)).
					Update("last_used_at", now).Error; err != nil {
					diagnostics.ForContext(c.Request.Context()).With(diagnostics.ErrorAttrs(err)...).Warn("令牌使用时间记录失败", "event.name", "integration.token.usage.failed", "operation", "authorize", "stage", "usage_metadata", "outcome", "failed")
				}
			}
			c.Header("Cache-Control", "no-store")
			c.Set("userID", token.UserID)
			c.Set(integrationContextKey, true)
			c.Set(recordIntegrationTokenKey, token)
			c.Next()
		}
	}
}

// Some legacy handlers bind GORM models rather than request DTOs.
// Reject identity/association fields for integration callers before binding.
var integrationBodyFields = map[string][]string{
	"POST /api/tasks": {"title", "list_id", "description", "due_date", "due_time", "priority", "sort_order", "repeat_type", "repeat_interval", "repeat_days", "reminder_at", "reminder_advance_minutes", "tag_ids", "system_tag_id", "task_type", "mood_before", "mood_after", "is_milestone", "related_quest_id", "obsidian_link", "output_level"},
	"PUT /api/tasks/:id": {"title", "list_id", "description", "due_date", "due_time", "priority", "sort_order", "repeat_type", "repeat_interval", "repeat_days", "reminder_at", "reminder_advance_minutes", "tag_ids", "system_tag_id", "task_type", "mood_before", "mood_after", "is_milestone", "related_quest_id", "obsidian_link", "output_level", "expected_due_date"},
	"PATCH /api/tasks/:id/cancellation": {"is_cancelled", "expected_updated_at"},
	"PATCH /api/tasks/:id/complete": {"is_completed", "expected_completed", "expected_completed_at"},
	"POST /api/sessions/start": {"session_type", "target_minutes", "task_id", "device", "require_inactive"},
	"POST /api/sessions/end": {"session_id", "expected_revision", "system_tag_id", "naturally_completed"},
	"POST /api/sessions/pause": {"session_id", "expected_revision"},
	"POST /api/sessions/resume": {"session_id", "expected_revision"},
	"POST /api/habits/:id/checkin": {"date", "note", "duration_min", "count_value", "occurred_at", "period", "client_key", "occurrence_key", "confirmed_off_schedule_date"},
	"PUT /api/habits/:id/occurrences": {"date", "occurrence_key", "cancelled", "expected_revision"},
	"POST /api/tags": {"name", "color"},
	"PUT /api/tags/:id": {"name", "color"},
	"POST /api/tasks/:id/subtasks": {"title", "is_completed", "sort_order"},
	"PUT /api/tasks/:id/subtasks/:subtaskId": {"title", "is_completed", "sort_order"},
}

func validateIntegrationRouteInput(c *gin.Context) bool {
	for _, param := range c.Params {
		if param.Key == "id" || strings.HasSuffix(param.Key, "Id") {
			id, err := strconv.ParseUint(param.Value, 10, 64)
			if err != nil || id == 0 {
				c.AbortWithStatusJSON(http.StatusBadRequest, gin.H{"error": "记录 ID 无效"})
				return false
			}
		}
	}
	allowed, constrained := integrationBodyFields[c.Request.Method+" "+c.FullPath()]
	if !constrained {
		return true
	}
	raw, err := io.ReadAll(http.MaxBytesReader(c.Writer, c.Request.Body, 1<<20))
	var fields map[string]json.RawMessage
	if err != nil || json.Unmarshal(raw, &fields) != nil || fields == nil {
		c.AbortWithStatusJSON(http.StatusBadRequest, gin.H{"error": "请求体必须为有效 JSON 对象"})
		return false
	}
	for key := range fields {
		if !slices.Contains(allowed, key) {
			c.AbortWithStatusJSON(http.StatusBadRequest, gin.H{"error": "集成写入包含不支持的字段"})
			return false
		}
	}
	// These invariants are enforced for any integration client, not just MCP.
	valid := true
	switch c.Request.Method + " " + c.FullPath() {
	case "POST /api/sessions/start":
		var guard bool
		valid = json.Unmarshal(fields["require_inactive"], &guard) == nil && guard
	case "POST /api/sessions/end", "POST /api/sessions/pause", "POST /api/sessions/resume":
		var sessionID *uint
		var revision *int
		valid = json.Unmarshal(fields["session_id"], &sessionID) == nil && sessionID != nil && *sessionID > 0 &&
			json.Unmarshal(fields["expected_revision"], &revision) == nil && revision != nil && *revision >= 0
	case "PATCH /api/tasks/:id/complete":
		var desired, expected *bool
		valid = json.Unmarshal(fields["is_completed"], &desired) == nil && desired != nil &&
			json.Unmarshal(fields["expected_completed"], &expected) == nil && expected != nil && *desired != *expected
		if valid && *expected {
			var at *time.Time
			valid = json.Unmarshal(fields["expected_completed_at"], &at) == nil && at != nil
		}
	case "POST /api/habits/:id/checkin":
		var key string
		valid = json.Unmarshal(fields["client_key"], &key) == nil && len(key) >= 16 && len(key) <= 64 && validIntegrationText(strings.TrimSpace(key), 64) && key == strings.TrimSpace(key)
	}
	if !valid {
		c.AbortWithStatusJSON(http.StatusBadRequest, gin.H{"error": "集成写入缺少安全条件或稳定记录标识"})
		return false
	}
	c.Request.Body = io.NopCloser(bytes.NewReader(raw))
	return true
}

func (h *IntegrationTokenHandler) accountDB(c *gin.Context) *gorm.DB {
	c.Header("Cache-Control", "no-store")
	db := h.DB.WithContext(c.Request.Context())
	var account model.User
	err := db.Select("id").Where("id = ?", c.GetUint("userID")).Take(&account).Error
	switch {
	case err == nil:
		return db
	case errors.Is(err, gorm.ErrRecordNotFound):
		c.JSON(http.StatusUnauthorized, gin.H{"error": "账号已不可用"})
	default:
		c.JSON(http.StatusInternalServerError, gin.H{"error": "无法核对账号状态"})
	}
	return nil
}

// Additional scopes are opt-in; the legacy defaults never expand.
var allowedAdditionalIntegrationScopes = map[string]bool{
	"mcp:analytics:read": true,
	"mcp:knowledge:write": true,
	"mcp:tag-impact:read": true,
	"mcp:undo-receipts:read": true,
	"mcp:rest-facts:read": true,
	"mcp:record-config:read": true,
	ScopeRecordIngest: true,
	"mcp:outputs:read": true,
	"mcp:summaries:read": true,
	"mcp:habits:delete": true,
	"mcp:habits:read": true,
	"mcp:habits:write": true,
	"mcp:inbox:read": true,
	"mcp:inbox:write": true,
	"mcp:lists:delete": true,
	"mcp:lists:read": true,
	"mcp:lists:write": true,
	"mcp:reflections:read": true,
	"mcp:reflections:write": true,
	"mcp:reminder:read": true,
	"mcp:reminder:write": true,
	"mcp:review:read": true,
	"mcp:sessions:read": true,
	"mcp:sessions:write": true,
	"mcp:system-tags:delete": true,
	"mcp:system-tags:read": true,
	"mcp:system-tags:write": true,
	"mcp:tag-links:read": true,
	"mcp:tag-links:write": true,
	"mcp:tags:delete": true,
	"mcp:tags:read": true,
	"mcp:tags:write": true,
	"mcp:tasks:delete": true,
	"mcp:tasks:read": true,
	"mcp:tasks:write": true,
}

func (h *IntegrationTokenHandler) Create(c *gin.Context) {
	var req struct {
		Name       string `json:"name"`
		InboxWrite bool   `json:"inbox_write"`
		Scopes     []string `json:"scopes"`
		RecordSourceID *uint `json:"record_source_id"`
		ExpiresInDays *int `json:"expires_in_days"`
		IncludeDefaultReads *bool `json:"include_default_reads"`
		IssueRequestID *string `json:"issue_request_id"`
	}
	if err := decodeIntegrationJSON(c, &req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "集成令牌参数无效"})
		return
	}
	// Omitted lifetime preserves the legacy 30-day default. Zero is explicit no expiry.
	var lifetime time.Duration = integrationTokenTTL
	if req.ExpiresInDays != nil {
		switch *req.ExpiresInDays {
		case 0:
			lifetime = 0
		case 30, 90, 365:
			lifetime = time.Duration(*req.ExpiresInDays) * 24 * time.Hour
		default:
			c.JSON(http.StatusBadRequest, gin.H{"error": "有效期仅支持 30、90、365 天或永久（0）"})
			return
		}
	}
	name := strings.TrimSpace(req.Name)
	if !validIntegrationText(name, 100) {
		c.JSON(http.StatusBadRequest, gin.H{"error": "名称须为 1 至 100 个字符"})
		return
	}

	if req.IssueRequestID != nil {
		id := strings.ToLower(*req.IssueRequestID)
		if !inboxRequestIDPattern.MatchString(id) {
			c.JSON(http.StatusBadRequest, gin.H{"error": "签发请求 ID 必须为 UUID"})
			return
		}
		req.IssueRequestID = &id
	}
	scopes := []string{}
	if req.IncludeDefaultReads == nil || *req.IncludeDefaultReads {
		scopes = append(scopes, ScopeTasksRead, ScopeReviewRead)
	}
	if req.RecordSourceID != nil {
		if *req.RecordSourceID == 0 || req.InboxWrite || !slices.Contains(req.Scopes, ScopeRecordIngest) {
			c.JSON(http.StatusBadRequest, gin.H{"error": "来源令牌必须绑定来源并明确授予写入权限，不能使用收集箱权限"})
			return
		}
		scopes = []string{}
	}
	if req.InboxWrite {
		scopes = append(scopes, ScopeInboxWrite)
	}
	for _, scope := range req.Scopes {
		if scope == scopeTaskIngest || scope == scopeHabitIngest {
			if !h.actionIngestEnabled || req.RecordSourceID == nil {
				c.JSON(http.StatusBadRequest, gin.H{"error": "任务/习惯来源接入未启用或未绑定来源"})
				return
			}
			if !slices.Contains(scopes, scope) { scopes = append(scopes, scope) }
			continue
		}
		if !(allowedAdditionalIntegrationScopes[scope] || scope == ScopeTasksRead || scope == ScopeReviewRead) ||
			(req.RecordSourceID != nil && !allowedSourceBoundScope(scope)) ||
			(req.RecordSourceID == nil && scope == ScopeRecordIngest) {
			c.JSON(http.StatusBadRequest, gin.H{"error": "不支持的集成权限"})
			return
		}
		if !slices.Contains(scopes, scope) {
			scopes = append(scopes, scope)
		}
	}

	if len(scopes) == 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "至少选择一项权限"})
		return
	}
	db := h.accountDB(c)
	if db == nil {
		return
	}
	secret, err := newRefreshSecret()
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "无法生成集成令牌"})
		return
	}

	value := integrationTokenPrefix + secret
	now := time.Now().UTC()
	var expiresAt *time.Time
	if lifetime > 0 {
		at := now.Add(lifetime)
		expiresAt = &at
	}
	token := model.IntegrationToken{
		UserID:    c.GetUint("userID"),
		TokenHash: refreshHash(value),
		IssueRequestID: req.IssueRequestID,
		Name:      name,
		Scopes:    scopes,
		RecordSourceID: req.RecordSourceID,
		CreatedAt: now,
		ExpiresAt: expiresAt,
	}
	alreadyIssued := errors.New("integration issue request already used")
	insert := func(tx *gorm.DB) error {
		if token.IssueRequestID == nil { return tx.Create(&token).Error }
		result := tx.Clauses(clause.OnConflict{
			Columns: []clause.Column{{Name: "user_id"}, {Name: "issue_request_id"}}, DoNothing: true,
		}).Create(&token)
		if result.Error != nil { return result.Error }
		if result.RowsAffected == 0 { return alreadyIssued }
		return nil
	}
	save := func() error {
		if token.RecordSourceID == nil { return insert(db) }
		return recordTransaction(db, token.UserID, func(tx *gorm.DB, _ *time.Location) error {
			source, err := readExternalRecordSource(tx, token.UserID, *token.RecordSourceID)
			if err != nil { return err }
			if source.DisabledAt != nil { return errRecordSourceDisabled }
			return insert(tx)
		})
	}
	if err := save(); err != nil {
		if errors.Is(err, alreadyIssued) {
			c.JSON(http.StatusConflict, gin.H{"error": "该请求已签发，请核对列表；明文不可再次获取", "code": "token_already_issued", "issue_request_id": req.IssueRequestID})
			return
		}
		if errors.Is(err, gorm.ErrRecordNotFound) || errors.Is(err, errRecordSourceDisabled) {
			c.JSON(http.StatusNotFound, gin.H{"error": "来源不存在或已停用"})
			return
		}
		c.JSON(http.StatusInternalServerError, gin.H{"error": "保存集成令牌失败"})
		return
	}
	c.JSON(http.StatusCreated, struct {
		model.IntegrationToken
		Token string `json:"token"`
	}{IntegrationToken: token, Token: value})
}

func (h *IntegrationTokenHandler) List(c *gin.Context) {
	db := h.accountDB(c)
	if db == nil {
		return
	}
	tokens := []model.IntegrationToken{}
	if err := db.Where("user_id = ?", c.GetUint("userID")).Order("id DESC").Find(&tokens).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "读取集成令牌列表失败"})
		return
	}
	c.JSON(http.StatusOK, tokens)
}

func (h *IntegrationTokenHandler) Revoke(c *gin.Context) {
	id, err := strconv.ParseUint(c.Param("id"), 10, 63)
	if err != nil || id == 0 {
		c.JSON(http.StatusNotFound, gin.H{"error": "集成令牌不存在"})
		return
	}
	db := h.accountDB(c)
	if db == nil {
		return
	}
	result := db.Model(&model.IntegrationToken{}).
		Where("id = ? AND user_id = ?", id, c.GetUint("userID")).
		Update("revoked_at", gorm.Expr("COALESCE(revoked_at, ?)", time.Now().UTC()))
	switch {
	case result.Error != nil:
		c.JSON(http.StatusInternalServerError, gin.H{"error": "撤销集成令牌失败"})
	case result.RowsAffected == 0:
		c.JSON(http.StatusNotFound, gin.H{"error": "集成令牌不存在"})
	default:
		c.Status(http.StatusNoContent)
	}
}

func decodeIntegrationJSON(c *gin.Context, target any) error {
	body := http.MaxBytesReader(c.Writer, c.Request.Body, 8192)
	decoder := json.NewDecoder(body)
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(target); err != nil {
		return err
	}
	if err := decoder.Decode(new(any)); err != io.EOF {
		return errors.New("请求体必须只包含一个 JSON 对象")
	}
	return nil
}

func validIntegrationText(value string, max int) bool {
	return value != "" && utf8.RuneCountInString(value) <= max && !strings.ContainsRune(value, 0)
}
