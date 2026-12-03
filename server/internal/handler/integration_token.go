package handler

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
	"gorm.io/gorm/logger"

	"slowlight/internal/model"
)

const (
	ScopeTasksRead  = "tasks:read"
	ScopeReviewRead = "review:read"
	ScopeInboxWrite = "inbox:write"

	integrationTokenPrefix = "sl_int_"
	integrationTokenLength = len(integrationTokenPrefix) + 43
	integrationTokenTTL    = 30 * 24 * time.Hour
	integrationContextKey  = "authenticatedIntegration"
)

type IntegrationTokenHandler struct {
	DB *gorm.DB
}

var integrationDBLogger = logger.New(log.Default(), logger.Config{
	SlowThreshold:             time.Second,
	IgnoreRecordNotFoundError: true,
	ParameterizedQueries:      true,
	LogLevel:                  logger.Warn,
})

func NewIntegrationTokenHandler(db *gorm.DB) *IntegrationTokenHandler {
	return &IntegrationTokenHandler{DB: db.Session(&gorm.Session{Logger: integrationDBLogger})}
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
		err := db.Where("token_hash = ? AND expires_at > ? AND revoked_at IS NULL",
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
			if !validateIntegrationRouteInput(c) {
				return
			}
			c.Header("Cache-Control", "no-store")
			c.Set("userID", token.UserID)
			c.Set(integrationContextKey, true)
			c.Next()
		}
	}
}

// Some legacy handlers bind GORM models rather than request DTOs.
// Reject identity/association fields for integration callers before binding.
var integrationBodyFields = map[string][]string{
	"POST /api/tasks": {"title", "list_id", "description", "due_date", "due_time", "is_completed", "completed_at", "priority", "sort_order", "repeat_type", "repeat_interval", "repeat_days", "reminder_at", "reminder_advance_minutes", "tag_ids", "system_tag_id", "task_type", "mood_before", "mood_after", "is_milestone", "related_quest_id", "obsidian_link", "output_level"},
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
	}
	if err := decodeIntegrationJSON(c, &req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "集成令牌参数无效"})
		return
	}
	name := strings.TrimSpace(req.Name)
	if !validIntegrationText(name, 100) {
		c.JSON(http.StatusBadRequest, gin.H{"error": "名称须为 1 至 100 个字符"})
		return
	}

	scopes := []string{ScopeTasksRead, ScopeReviewRead}
	if req.InboxWrite {
		scopes = append(scopes, ScopeInboxWrite)
	}
	for _, scope := range req.Scopes {
		if !allowedAdditionalIntegrationScopes[scope] {
			c.JSON(http.StatusBadRequest, gin.H{"error": "不支持的集成权限"})
			return
		}
		if !slices.Contains(scopes, scope) {
			scopes = append(scopes, scope)
		}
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
	token := model.IntegrationToken{
		UserID:    c.GetUint("userID"),
		TokenHash: refreshHash(value),
		Name:      name,
		Scopes:    scopes,
		CreatedAt: now,
		ExpiresAt: now.Add(integrationTokenTTL),
	}
	if err := db.Create(&token).Error; err != nil {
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
