package handler

import (
	"crypto/sha256"
	"fmt"
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"time"

	"slowlight/internal/model"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
	"gorm.io/gorm/clause"
)

type ReflectionHandler struct {
	DB *gorm.DB
}

func NewReflectionHandler(db *gorm.DB) *ReflectionHandler {
	return &ReflectionHandler{DB: db}
}

type reflectionRequest struct {
	ClientRequestID string `json:"client_request_id"`
	EntryType    string                 `json:"entry_type"`
	QuestionID   string                 `json:"question_id"`
	DimensionKey model.DimensionKey     `json:"dimension_key"`
	Content      string                 `json:"content" binding:"required"`
	TagIDs       []uint                 `json:"tag_ids"`
	Context      map[string]interface{} `json:"context"`
}

type reflectionResponse struct {
	ID           uint                   `json:"id"`
	EntryType    string                 `json:"entry_type"`
	QuestionID   string                 `json:"question_id,omitempty"`
	DimensionKey model.DimensionKey     `json:"dimension_key,omitempty"`
	Content      string                 `json:"content"`
	Context      map[string]interface{} `json:"context"`
	CreatedAt    time.Time              `json:"created_at"`
	UpdatedAt    time.Time              `json:"updated_at"`
	CreationContentHash string `json:"creation_content_hash,omitempty"`
}

func (h *ReflectionHandler) Create(c *gin.Context) {
	userID := c.GetUint("userID")
	var req reflectionRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "参数错误: " + err.Error()})
		return
	}
    if len(req.ClientRequestID) > 100 {
        c.JSON(http.StatusBadRequest, gin.H{"error": "client_request_id 过长"})
        return
    }
	content := strings.TrimSpace(req.Content)
	if content == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "内容不能为空"})
		return
	}
	entryType := req.EntryType
	if entryType == "" {
		entryType = "reflection"
	}
	if entryType != "reflection" && entryType != "observation" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "entry_type 仅支持 reflection / observation"})
		return
	}
	if !model.IsValidDimensionKey(req.DimensionKey) {
		c.JSON(http.StatusBadRequest, gin.H{"error": "无效的 dimension_key"})
		return
	}
	if len(req.TagIDs) > 64 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "最多关联 64 个标签"})
		return
	}
	seen := make(map[uint]struct{}, len(req.TagIDs))
	unique := make([]uint, 0, len(req.TagIDs))
	for _, id := range req.TagIDs {
		if id == 0 {
			c.JSON(http.StatusBadRequest, gin.H{"error": "标签 ID 无效"})
			return
		}
		if _, ok := seen[id]; !ok {
			seen[id] = struct{}{}
			unique = append(unique, id)
		}
	}
	if len(unique) > 0 {
		var count int64
		if err := h.DB.Model(&model.Tag{}).
			Where("user_id = ? AND id IN ?", userID, unique).
			Count(&count).Error; err != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "校验标签失败"})
			return
		}
		if count != int64(len(unique)) {
			c.JSON(http.StatusBadRequest, gin.H{"error": "标签不存在或不属于当前用户"})
			return
		}
	}
	contextBytes, _ := json.Marshal(req.Context)
	stamp := time.Now().UTC().Truncate(time.Microsecond)
	entry := model.Reflection{
		UserID:       userID,
        ClientRequestID: func() *string {
            if req.ClientRequestID == "" { return nil }
            id := req.ClientRequestID
            return &id
        }(),
		EntryType:    entryType,
		QuestionID:   strings.TrimSpace(req.QuestionID),
		DimensionKey: req.DimensionKey,
		Content:      content,
		CreationContentHash: reflectionContentHash(content),
		CreatedAt: stamp,
		UpdatedAt: stamp,
		Context:      string(contextBytes),
	}
	if entry.Context == "" || entry.Context == "null" {
		entry.Context = "{}"
	}
    errRequestCollision := errors.New("相同提交标识对应不同的反思内容")
    replayed := false
    if err := h.DB.Transaction(func(tx *gorm.DB) error {
        var saved model.Reflection
        if req.ClientRequestID != "" {
            // The unique index is the atomic guard for a response lost after commit.
            result := tx.Clauses(clause.OnConflict{
                Columns: []clause.Column{{Name: "user_id"}, {Name: "client_request_id"}},
                DoNothing: true,
            }).Create(&entry)
            if result.Error != nil { return result.Error }
            if result.RowsAffected == 0 {
                if err := tx.Where("user_id = ? AND client_request_id = ?",
                    userID, req.ClientRequestID).First(&saved).Error; err != nil { return err }
                if !reflectionCreationMatches(saved, content) || saved.EntryType != entryType ||
                    saved.QuestionID != entry.QuestionID || saved.DimensionKey != entry.DimensionKey {
                    return errRequestCollision
                }
                entry = saved
                replayed = true
                return nil
            }
        } else if err := tx.Create(&entry).Error; err != nil {
            return err
        }
        for _, id := range unique {
            if err := tx.Create(&model.ReflectionTag{
                ReflectionID: entry.ID,
                TagID: id,
            }).Error; err != nil {
                return err
            }
        }
        return nil
    }); err != nil {
        if errors.Is(err, errRequestCollision) {
            c.JSON(http.StatusConflict, gin.H{"error": err.Error()})
            return
        }
        c.JSON(http.StatusInternalServerError, gin.H{"error": "保存反思及标签失败"})
        return
    }
    code := http.StatusCreated
    if replayed { code = http.StatusOK }
    c.JSON(code, reflectionToResponse(entry))
}

func reflectionContentHash(content string) string {
	return fmt.Sprintf("%x", sha256.Sum256([]byte(content)))
}

// Creation identity remains immutable even after a user edits a response.
func reflectionCreationMatches(entry model.Reflection, content string) bool {
	if entry.CreationContentHash == "" {
		return entry.Content == content
	}
	return entry.CreationContentHash == reflectionContentHash(content)
}

func (h *ReflectionHandler) Update(c *gin.Context) {
	userID := c.GetUint("userID")
	id, err := strconv.ParseUint(c.Param("id"), 10, 64)
	var req struct {
		Content string `json:"content" binding:"required"`
		ExpectedRevision string `json:"expected_revision" binding:"required"`
	}
	if userID == 0 || err != nil || id == 0 || c.ShouldBindJSON(&req) != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error":"回应参数无效"})
		return
	}
	content := strings.TrimSpace(req.Content)
	revision, err := time.Parse(time.RFC3339Nano, req.ExpectedRevision)
	if err != nil || content == "" || len(content) > 256*1024 {
		c.JSON(http.StatusBadRequest, gin.H{"error":"回应内容或版本无效"})
		return
	}
	conflict := errors.New("回应版本已变化")
	var saved model.Reflection
	err = h.DB.Transaction(func(tx *gorm.DB) error {
		scope := func() *gorm.DB {
			return tx.Model(&model.Reflection{}).Where("id = ? AND user_id = ? AND entry_type = ?", id, userID, "reflection")
		}
		if err := scope().Clauses(clause.Locking{Strength:"UPDATE"}).Take(&saved).Error; err != nil { return err }
		if !saved.UpdatedAt.Equal(revision) { return conflict }
		if saved.Content == content { return nil }
		hash := saved.CreationContentHash
		if hash == "" { hash = reflectionContentHash(saved.Content) }
		stamp := time.Now().UTC().Truncate(time.Microsecond)
		if !stamp.After(saved.UpdatedAt) {
			stamp = saved.UpdatedAt.UTC().Truncate(time.Microsecond).Add(time.Microsecond)
		}
		result := scope().Where("updated_at = ?", saved.UpdatedAt).UpdateColumns(map[string]interface{}{
			"content": content, "updated_at": stamp, "creation_content_hash": hash,
		})
		if result.Error != nil { return result.Error }
		if result.RowsAffected != 1 { return conflict }
		return scope().Take(&saved).Error
	})
	switch {
	case errors.Is(err, gorm.ErrRecordNotFound):
		c.JSON(http.StatusNotFound, gin.H{"error":"回应不存在"})
	case errors.Is(err, conflict):
		c.JSON(http.StatusConflict, gin.H{"error":"回应版本已变化，请重新核对"})
	case err != nil:
		c.JSON(http.StatusInternalServerError, gin.H{"error":"更新回应未确认"})
	default:
		c.JSON(http.StatusOK, reflectionToResponse(saved))
	}
}

func (h *ReflectionHandler) List(c *gin.Context) {
	userID := c.GetUint("userID")
	limit := 20
	if raw := c.Query("limit"); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil && parsed > 0 {
			if parsed > 100 {
				parsed = 100
			}
			limit = parsed
		}
	}
    offset := 0
    if value := c.Query("offset"); value != "" {
        parsed, err := strconv.Atoi(value)
        if err != nil || parsed < 0 || parsed > 1000000 {
            c.JSON(http.StatusBadRequest, gin.H{"error":"offset 不合法"})
            return
        }
        offset = parsed
    }
    startText,endText := c.Query("start_at"),c.Query("end_at")
    var startAt,endAt time.Time
    if startText != "" || endText != "" {
        if startText == "" || endText == "" {
            c.JSON(http.StatusBadRequest,gin.H{"error":"必须同时提供 start_at 和 end_at"})
            return
        }
        var err error
        startAt,err=time.Parse(time.RFC3339Nano,startText)
        if err!=nil {
            c.JSON(http.StatusBadRequest,gin.H{"error":"start_at 不合法"})
            return
        }
        endAt,err=time.Parse(time.RFC3339Nano,endText)
        if err!=nil || !startAt.Before(endAt) || endAt.Sub(startAt)>62*24*time.Hour {
            c.JSON(http.StatusBadRequest,gin.H{"error":"end_at 不合法"})
            return
        }
    }
	var entries []model.Reflection
	query := h.DB.Where("user_id = ?", userID).Order("created_at DESC").Order("id DESC").Limit(limit).Offset(offset)
    if startText != "" {
        query = query.Where("created_at >= ? AND created_at < ?",startAt,endAt)
    }
    // Search is evaluated in the owner's SQL scope, not against an
    // arbitrary recent(100) sample. Escape LIKE wildcards as literals.
    if raw, ok := c.GetQuery("search"); ok {
        search := strings.TrimSpace(raw)
        if search == "" || len([]rune(search)) > 200 {
            c.JSON(http.StatusBadRequest, gin.H{"error":"搜索关键词需为 1-200 个字符"})
            return
        }
        needle := strings.ToLower(search)
        needle = strings.NewReplacer("!", "!!", "%", "!%", "_", "!_").Replace(needle)
        query = query.Where("LOWER(content) LIKE ? ESCAPE '!'", "%"+needle+"%")
    }
	if questionID := strings.TrimSpace(c.Query("question_id")); questionID != "" {
		query = query.Where("entry_type = ?", "reflection")
		if len(questionID) > 120 {
			c.JSON(http.StatusBadRequest, gin.H{"error": "question_id 过长"})
			return
		}
		start, end := c.Query("legacy_week_start"), c.Query("legacy_week_end")
		if start != "" || end != "" {
			if questionID != "review-week:"+start+":"+end || start == "" || end == "" {
				c.JSON(http.StatusBadRequest, gin.H{"error": "周期参数不匹配"})
				return
			}
			for _, day := range []string{start, end} {
				date, err := time.Parse("2006-01-02", day)
				if err != nil || date.Format("2006-01-02") != day {
					c.JSON(http.StatusBadRequest, gin.H{"error": "无效的周日期"})
					return
				}
			}
			// Pre-question-id weekly replies used JSON context only. The
			// account filter remains outside the grouped OR.
			query = query.Where(
				`(question_id = ? OR ((question_id IS NULL OR question_id = '') AND entry_type = ? AND context LIKE ? AND context LIKE ? AND context LIKE ?))`,
				questionID, "reflection",
				`%"source":"weekly_review"%`,
				`%"week_start":"`+start+`"%`,
				`%"week_end":"`+end+`"%`,
			)
		} else {
			query = query.Where("question_id = ?", questionID)
		}
	} else if c.Query("legacy_week_start") != "" || c.Query("legacy_week_end") != "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "缺少 question_id"})
		return
	}
	if key := model.DimensionKey(c.Query("dimension_key")); key != "" {
		if !model.IsValidDimensionKey(key) {
			c.JSON(http.StatusBadRequest, gin.H{"error": "无效的 dimension_key"})
			return
		}
		query = query.Where("dimension_key = ?", key)
	}
	if err := query.Find(&entries).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "获取反思失败"})
		return
	}
	items := make([]reflectionResponse, 0, len(entries))
	for _, entry := range entries {
		items = append(items, reflectionToResponse(entry))
	}
	c.JSON(http.StatusOK, gin.H{"items": items})
}

func reflectionToResponse(entry model.Reflection) reflectionResponse {
	contextValue := map[string]interface{}{}
	_ = json.Unmarshal([]byte(entry.Context), &contextValue)
	return reflectionResponse{
		ID:           entry.ID,
		EntryType:    entry.EntryType,
		QuestionID:   entry.QuestionID,
		DimensionKey: entry.DimensionKey,
		Content:      entry.Content,
		Context:      contextValue,
		CreatedAt:    entry.CreatedAt,
		UpdatedAt:    entry.UpdatedAt,
		CreationContentHash: entry.CreationContentHash,
	}
}
