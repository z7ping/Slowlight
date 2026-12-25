package handler

import (
	"log/slog"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"

	"slowlight/internal/diagnostics"
	"slowlight/internal/model"
)

// ReviewArchiveHandler 提供收藏金句（SavedQuote）与大事记节点（MilestoneRecord）的 CRUD。
type ReviewArchiveHandler struct {
	db *gorm.DB
}

func NewReviewArchiveHandler(db *gorm.DB) *ReviewArchiveHandler {
	return &ReviewArchiveHandler{db: db}
}

func validMilestoneKind(kind string) bool {
	switch kind {
	case "highlight", "turning", "low", "dropped":
		return true
	default:
		return false
	}
}

// GET /api/saved-quotes
func (h *ReviewArchiveHandler) ListSavedQuotes(c *gin.Context) {
	userID := c.GetUint("userID")
	var quotes []model.SavedQuote
	if err := h.db.Where("user_id = ?", userID).Order("id DESC").Limit(200).Find(&quotes).Error; err != nil {
		slog.Error("读取收藏金句失败", append(diagnostics.ErrorAttrs(err), slog.String("operation", "saved_quotes.list"), slog.String("stage", "query"))...)
		c.JSON(http.StatusInternalServerError, gin.H{"error": "读取收藏金句失败"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"quotes": quotes})
}

// POST /api/saved-quotes
func (h *ReviewArchiveHandler) CreateSavedQuote(c *gin.Context) {
	userID := c.GetUint("userID")
	var req struct {
		QuoteText   string `json:"quote_text"`
		SourceLabel string `json:"source_label"`
		PeriodKey   string `json:"period_key"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "请求格式无效"})
		return
	}
	text := strings.TrimSpace(req.QuoteText)
	if text == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "金句内容不能为空"})
		return
	}
	var existing model.SavedQuote
	if err := h.db.Where("user_id = ? AND quote_text = ?", userID, text).First(&existing).Error; err == nil {
		c.JSON(http.StatusOK, existing)
		return
	}
	item := model.SavedQuote{
		UserID:      userID,
		QuoteText:   text,
		SourceLabel: strings.TrimSpace(req.SourceLabel),
		PeriodKey:   strings.TrimSpace(req.PeriodKey),
	}
	if err := h.db.Create(&item).Error; err != nil {
		slog.Error("保存收藏金句失败", append(diagnostics.ErrorAttrs(err), slog.String("operation", "saved_quotes.create"), slog.String("stage", "insert"))...)
		c.JSON(http.StatusInternalServerError, gin.H{"error": "保存收藏金句失败"})
		return
	}
	c.JSON(http.StatusCreated, item)
}

// DELETE /api/saved-quotes/:id
func (h *ReviewArchiveHandler) DeleteSavedQuote(c *gin.Context) {
	userID := c.GetUint("userID")
	id, err := strconv.ParseUint(c.Param("id"), 10, 64)
	if err != nil || id == 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "无效的 ID"})
		return
	}
	res := h.db.Where("id = ? AND user_id = ?", id, userID).Delete(&model.SavedQuote{})
	if res.Error != nil {
		slog.Error("删除收藏金句失败", append(diagnostics.ErrorAttrs(res.Error), slog.String("operation", "saved_quotes.delete"), slog.String("stage", "delete"))...)
		c.JSON(http.StatusInternalServerError, gin.H{"error": "删除收藏金句失败"})
		return
	}
	if res.RowsAffected == 0 {
		c.JSON(http.StatusNotFound, gin.H{"error": "未找到该收藏金句"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"deleted": true})
}

// GET /api/milestones
func (h *ReviewArchiveHandler) ListMilestones(c *gin.Context) {
	userID := c.GetUint("userID")
	kind := strings.TrimSpace(c.Query("kind"))
	q := h.db.Where("user_id = ?", userID)
	if kind != "" && validMilestoneKind(kind) {
		q = q.Where("kind = ?", kind)
	}
	var items []model.MilestoneRecord
	if err := q.Order("occurred_on DESC, id DESC").Limit(300).Find(&items).Error; err != nil {
		slog.Error("读取大事记失败", append(diagnostics.ErrorAttrs(err), slog.String("operation", "milestones.list"), slog.String("stage", "query"))...)
		c.JSON(http.StatusInternalServerError, gin.H{"error": "读取大事记失败"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"milestones": items})
}

// POST /api/milestones
func (h *ReviewArchiveHandler) CreateMilestone(c *gin.Context) {
	userID := c.GetUint("userID")
	var req struct {
		Kind       string `json:"kind"`
		Title      string `json:"title"`
		Note       string `json:"note"`
		OccurredOn string `json:"occurred_on"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "请求格式无效"})
		return
	}
	title := strings.TrimSpace(req.Title)
	if title == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "请填写大事记标题"})
		return
	}
	kind := strings.TrimSpace(req.Kind)
	if kind == "" {
		kind = "highlight"
	}
	if !validMilestoneKind(kind) {
		c.JSON(http.StatusBadRequest, gin.H{"error": "不支持的大事记类型"})
		return
	}
	occurredOn := strings.TrimSpace(req.OccurredOn)
	if occurredOn == "" {
		occurredOn = time.Now().Format("2006-01-02")
	}
	item := model.MilestoneRecord{
		UserID:     userID,
		Kind:       kind,
		Title:      title,
		Note:       strings.TrimSpace(req.Note),
		OccurredOn: occurredOn,
	}
	if err := h.db.Create(&item).Error; err != nil {
		slog.Error("创建大事记失败", append(diagnostics.ErrorAttrs(err), slog.String("operation", "milestones.create"), slog.String("stage", "insert"))...)
		c.JSON(http.StatusInternalServerError, gin.H{"error": "创建大事记失败"})
		return
	}
	c.JSON(http.StatusCreated, item)
}

// PUT /api/milestones/:id
func (h *ReviewArchiveHandler) UpdateMilestone(c *gin.Context) {
	userID := c.GetUint("userID")
	id, err := strconv.ParseUint(c.Param("id"), 10, 64)
	if err != nil || id == 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "无效的 ID"})
		return
	}
	var item model.MilestoneRecord
	if err := h.db.Where("id = ? AND user_id = ?", id, userID).First(&item).Error; err != nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "未找到该大事记"})
		return
	}
	var req struct {
		Kind       *string `json:"kind"`
		Title      *string `json:"title"`
		Note       *string `json:"note"`
		OccurredOn *string `json:"occurred_on"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "请求格式无效"})
		return
	}
	if req.Kind != nil {
		k := strings.TrimSpace(*req.Kind)
		if !validMilestoneKind(k) {
			c.JSON(http.StatusBadRequest, gin.H{"error": "不支持的大事记类型"})
			return
		}
		item.Kind = k
	}
	if req.Title != nil {
		t := strings.TrimSpace(*req.Title)
		if t == "" {
			c.JSON(http.StatusBadRequest, gin.H{"error": "标题不能为空"})
			return
		}
		item.Title = t
	}
	if req.Note != nil {
		item.Note = strings.TrimSpace(*req.Note)
	}
	if req.OccurredOn != nil && strings.TrimSpace(*req.OccurredOn) != "" {
		item.OccurredOn = strings.TrimSpace(*req.OccurredOn)
	}
	if err := h.db.Save(&item).Error; err != nil {
		slog.Error("更新大事记失败", append(diagnostics.ErrorAttrs(err), slog.String("operation", "milestones.update"), slog.String("stage", "save"))...)
		c.JSON(http.StatusInternalServerError, gin.H{"error": "更新大事记失败"})
		return
	}
	c.JSON(http.StatusOK, item)
}

// DELETE /api/milestones/:id
func (h *ReviewArchiveHandler) DeleteMilestone(c *gin.Context) {
	userID := c.GetUint("userID")
	id, err := strconv.ParseUint(c.Param("id"), 10, 64)
	if err != nil || id == 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "无效的 ID"})
		return
	}
	res := h.db.Where("id = ? AND user_id = ?", id, userID).Delete(&model.MilestoneRecord{})
	if res.Error != nil {
		slog.Error("删除大事记失败", append(diagnostics.ErrorAttrs(res.Error), slog.String("operation", "milestones.delete"), slog.String("stage", "delete"))...)
		c.JSON(http.StatusInternalServerError, gin.H{"error": "删除大事记失败"})
		return
	}
	if res.RowsAffected == 0 {
		c.JSON(http.StatusNotFound, gin.H{"error": "未找到该大事记"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"deleted": true})
}
