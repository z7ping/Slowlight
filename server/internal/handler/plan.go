package handler

import (
	"errors"
	"net/http"
	"strconv"
	"strings"
	"time"

	"slowlight/internal/model"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
)

type PlanHandler struct {
	DB *gorm.DB
}

func NewPlanHandler(db *gorm.DB) *PlanHandler {
	return &PlanHandler{DB: db}
}

type createFocusRequest struct {
	SeasonKey string `json:"season_key"`
	Title     string `json:"title" binding:"required"`
	Why       string `json:"why"`
}

type updateFocusRequest struct {
	Title      *string `json:"title"`
	Why        *string `json:"why"`
	Status     *string `json:"status"`
	DropReason *string `json:"drop_reason"`
}

type createTrialRequest struct {
	FocusID    *uint  `json:"focus_id"`
	Title      string `json:"title" binding:"required"`
	Hypothesis string `json:"hypothesis"`
	Reality    string `json:"reality"`
}

type updateTrialRequest struct {
	FocusID    *uint   `json:"focus_id"`
	Title      *string `json:"title"`
	Hypothesis *string `json:"hypothesis"`
	Reality    *string `json:"reality"`
	Status     *string `json:"status"`
	DropReason *string `json:"drop_reason"`
}

func defaultSeasonKey(now time.Time) string {
	quarter := ((int(now.Month()) - 1) / 3) + 1
	return strconv.Itoa(now.Year()) + "-Q" + strconv.Itoa(quarter)
}

func isValidPlanStatus(status string) bool {
	return status == "active" || status == "completed" || status == "dropped"
}

func (h *PlanHandler) ListFocuses(c *gin.Context) {
	userID := c.GetUint("userID")
	seasonKey := strings.TrimSpace(c.Query("season_key"))
	query := h.DB.Where("user_id = ?", userID)
	if seasonKey != "" {
		query = query.Where("season_key = ?", seasonKey)
	}
	var focuses []model.SeasonFocus
	if err := query.Order("sort_order ASC, id DESC").Find(&focuses).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "读取本季重心失败"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"focuses": focuses})
}

func (h *PlanHandler) CreateFocus(c *gin.Context) {
	userID := c.GetUint("userID")
	var req createFocusRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "请填写有效的本季重心标题"})
		return
	}
	title := strings.TrimSpace(req.Title)
	if title == "" || len([]rune(title)) > 120 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "本季重心标题需为 1–120 字"})
		return
	}
	seasonKey := strings.TrimSpace(req.SeasonKey)
	if seasonKey == "" {
		seasonKey = defaultSeasonKey(time.Now())
	}
	if len(seasonKey) > 16 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "季度标识无效"})
		return
	}

	var activeCount int64
	if err := h.DB.Model(&model.SeasonFocus{}).
		Where("user_id = ? AND season_key = ? AND status = ?", userID, seasonKey, "active").
		Count(&activeCount).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "检查本季重心数量失败"})
		return
	}
	if activeCount >= 2 {
		c.JSON(http.StatusConflict, gin.H{"error": "本季最多同时保留 2 个进行中的重心"})
		return
	}

	focus := model.SeasonFocus{
		UserID:    userID,
		SeasonKey: seasonKey,
		Title:     title,
		Why:       strings.TrimSpace(req.Why),
		Status:    "active",
		SortOrder: int(activeCount),
	}
	if err := h.DB.Create(&focus).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "创建本季重心失败"})
		return
	}
	c.JSON(http.StatusCreated, focus)
}

func (h *PlanHandler) UpdateFocus(c *gin.Context) {
	userID := c.GetUint("userID")
	id, err := strconv.ParseUint(c.Param("id"), 10, 64)
	if err != nil || id == 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "无效的重心 ID"})
		return
	}
	var req updateFocusRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "请求参数格式无效"})
		return
	}

	var focus model.SeasonFocus
	if err := h.DB.Where("id = ? AND user_id = ?", id, userID).First(&focus).Error; err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			c.JSON(http.StatusNotFound, gin.H{"error": "未找到对应重心"})
			return
		}
		c.JSON(http.StatusInternalServerError, gin.H{"error": "读取重心失败"})
		return
	}

	if req.Title != nil {
		trimmed := strings.TrimSpace(*req.Title)
		if trimmed == "" || len([]rune(trimmed)) > 120 {
			c.JSON(http.StatusBadRequest, gin.H{"error": "本季重心标题需为 1–120 字"})
			return
		}
		focus.Title = trimmed
	}
	if req.Why != nil {
		focus.Why = strings.TrimSpace(*req.Why)
	}
	if req.DropReason != nil {
		focus.DropReason = strings.TrimSpace(*req.DropReason)
	}
	if req.Status != nil {
		nextStatus := strings.TrimSpace(*req.Status)
		if !isValidPlanStatus(nextStatus) {
			c.JSON(http.StatusBadRequest, gin.H{"error": "状态仅支持 active / completed / dropped"})
			return
		}
		if nextStatus == "active" && focus.Status != "active" {
			var activeCount int64
			if err := h.DB.Model(&model.SeasonFocus{}).
				Where("user_id = ? AND season_key = ? AND status = ? AND id <> ?", userID, focus.SeasonKey, "active", focus.ID).
				Count(&activeCount).Error; err != nil {
				c.JSON(http.StatusInternalServerError, gin.H{"error": "检查本季重心数量失败"})
				return
			}
			if activeCount >= 2 {
				c.JSON(http.StatusConflict, gin.H{"error": "本季最多同时保留 2 个进行中的重心"})
				return
			}
		}
		focus.Status = nextStatus
	}

	if err := h.DB.Save(&focus).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "更新本季重心失败"})
		return
	}
	c.JSON(http.StatusOK, focus)
}

func (h *PlanHandler) DeleteFocus(c *gin.Context) {
	userID := c.GetUint("userID")
	id, err := strconv.ParseUint(c.Param("id"), 10, 64)
	if err != nil || id == 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "无效的重心 ID"})
		return
	}
	res := h.DB.Where("id = ? AND user_id = ?", id, userID).Delete(&model.SeasonFocus{})
	if res.Error != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "删除本季重心失败"})
		return
	}
	if res.RowsAffected == 0 {
		c.JSON(http.StatusNotFound, gin.H{"error": "未找到对应重心"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"deleted": true})
}

func (h *PlanHandler) ListTrials(c *gin.Context) {
	userID := c.GetUint("userID")
	status := strings.TrimSpace(c.Query("status"))
	query := h.DB.Where("user_id = ?", userID)
	if status != "" && isValidPlanStatus(status) {
		query = query.Where("status = ?", status)
	}
	var trials []model.Trial
	if err := query.Order("id DESC").Find(&trials).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "读取实验列表失败"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"trials": trials})
}

func (h *PlanHandler) CreateTrial(c *gin.Context) {
	userID := c.GetUint("userID")
	var req createTrialRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "请填写有效的实验标题"})
		return
	}
	title := strings.TrimSpace(req.Title)
	if title == "" || len([]rune(title)) > 140 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "实验标题需为 1–140 字"})
		return
	}
	trial := model.Trial{
		UserID:     userID,
		FocusID:    req.FocusID,
		Title:      title,
		Hypothesis: strings.TrimSpace(req.Hypothesis),
		Reality:    strings.TrimSpace(req.Reality),
		Status:     "active",
		StartedAt:  time.Now().UTC(),
	}
	if err := h.DB.Create(&trial).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "创建实验失败"})
		return
	}
	c.JSON(http.StatusCreated, trial)
}

func (h *PlanHandler) UpdateTrial(c *gin.Context) {
	userID := c.GetUint("userID")
	id, err := strconv.ParseUint(c.Param("id"), 10, 64)
	if err != nil || id == 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "无效的实验 ID"})
		return
	}
	var req updateTrialRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "请求参数格式无效"})
		return
	}
	var trial model.Trial
	if err := h.DB.Where("id = ? AND user_id = ?", id, userID).First(&trial).Error; err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			c.JSON(http.StatusNotFound, gin.H{"error": "未找到对应实验"})
			return
		}
		c.JSON(http.StatusInternalServerError, gin.H{"error": "读取实验失败"})
		return
	}

	if req.FocusID != nil {
		trial.FocusID = req.FocusID
	}
	if req.Title != nil {
		trimmed := strings.TrimSpace(*req.Title)
		if trimmed == "" || len([]rune(trimmed)) > 140 {
			c.JSON(http.StatusBadRequest, gin.H{"error": "实验标题需为 1–140 字"})
			return
		}
		trial.Title = trimmed
	}
	if req.Hypothesis != nil {
		trial.Hypothesis = strings.TrimSpace(*req.Hypothesis)
	}
	if req.Reality != nil {
		trial.Reality = strings.TrimSpace(*req.Reality)
	}
	if req.DropReason != nil {
		trial.DropReason = strings.TrimSpace(*req.DropReason)
	}
	if req.Status != nil {
		nextStatus := strings.TrimSpace(*req.Status)
		if !isValidPlanStatus(nextStatus) {
			c.JSON(http.StatusBadRequest, gin.H{"error": "状态仅支持 active / completed / dropped"})
			return
		}
		trial.Status = nextStatus
		if nextStatus == "active" {
			trial.EndedAt = nil
		} else if trial.EndedAt == nil {
			now := time.Now().UTC()
			trial.EndedAt = &now
		}
	}

	if err := h.DB.Save(&trial).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "更新实验失败"})
		return
	}
	c.JSON(http.StatusOK, trial)
}

func (h *PlanHandler) DeleteTrial(c *gin.Context) {
	userID := c.GetUint("userID")
	id, err := strconv.ParseUint(c.Param("id"), 10, 64)
	if err != nil || id == 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "无效的实验 ID"})
		return
	}
	res := h.DB.Where("id = ? AND user_id = ?", id, userID).Delete(&model.Trial{})
	if res.Error != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "删除实验失败"})
		return
	}
	if res.RowsAffected == 0 {
		c.JSON(http.StatusNotFound, gin.H{"error": "未找到对应实验"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"deleted": true})
}
