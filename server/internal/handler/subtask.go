package handler

import (
	"errors"
	"net/http"
	"strconv"
	"strings"
	"unicode/utf8"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
	"gorm.io/gorm/clause"

	"slowlight/internal/model"
)

type SubtaskHandler struct {
	DB *gorm.DB
	// Same staged cutover contract as TaskHandler; disabled in production.
	hierarchyEnabled bool
}

func NewSubtaskHandler(db *gorm.DB, hierarchy ...bool) *SubtaskHandler {
	return &SubtaskHandler{DB: db, hierarchyEnabled: len(hierarchy) > 0 && hierarchy[0]}
}

// verifyTaskOwnership 验证任务是否属于当前用户
func (h *SubtaskHandler) verifyTaskOwnership(c *gin.Context, taskID uint) bool {
	userID := c.GetUint("userID")
	var task model.Task
	if err := h.DB.Where("id = ? AND user_id = ?", taskID, userID).First(&task).Error; err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			c.JSON(http.StatusNotFound, gin.H{"error": "任务不存在或无权访问"})
		} else {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "无法核对任务归属"})
		}
		return false
	}
	return true
}

// GetSubtasks 获取任务的子任务列表
func (h *SubtaskHandler) GetSubtasks(c *gin.Context) {
	taskID, err := strconv.ParseUint(c.Param("id"), 10, 64)
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "无效的任务 ID"})
		return
	}

	if !h.verifyTaskOwnership(c, uint(taskID)) {
		return
	}

	var subtasks []model.Subtask
	if h.hierarchyEnabled {
		rows, err := hierarchyLegacyRows(h.DB, c.GetUint("userID"), uint(taskID))
		if err != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "子任务读取失败"})
			return
		}
		c.JSON(http.StatusOK, rows)
		return
	}
	if err := h.DB.Where("task_id = ?", taskID).
		Order("sort_order ASC, created_at ASC, id ASC").
		Find(&subtasks).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "子任务读取失败"})
		return
	}

	c.JSON(http.StatusOK, subtasks)
}

// CreateSubtask 创建子任务
func (h *SubtaskHandler) CreateSubtask(c *gin.Context) {
	taskID, err := strconv.ParseUint(c.Param("id"), 10, 64)
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "无效的任务 ID"})
		return
	}

	if !h.verifyTaskOwnership(c, uint(taskID)) {
		return
	}

	var request struct {
		Title       string `json:"title"`
		IsCompleted bool   `json:"is_completed"`
		SortOrder   int    `json:"sort_order"`
	}
	if err := c.ShouldBindJSON(&request); err != nil || !validLegacySubtaskTitle(request.Title) {
		c.JSON(http.StatusBadRequest, gin.H{"error": "子任务标题或参数无效"})
		return
	}
	// Legacy request bodies cannot choose identity, parent or timestamps.
	subtask := model.Subtask{TaskID: uint(taskID), Title: request.Title,
		IsCompleted: request.IsCompleted, SortOrder: request.SortOrder}
	if h.hierarchyEnabled {
		view, err := createLegacyHierarchyChild(h.DB, c.GetUint("userID"), subtask)
		if err != nil {
			writeHierarchyError(c, err)
			return
		}
		c.JSON(http.StatusCreated, view)
		return
	}
	if err := h.DB.Create(&subtask).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "子任务保存失败"})
		return
	}

	c.JSON(http.StatusCreated, subtask)
}

// UpdateSubtask 更新子任务
func (h *SubtaskHandler) UpdateSubtask(c *gin.Context) {
	taskID, err := strconv.ParseUint(c.Param("id"), 10, 64)
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "无效的任务 ID"})
		return
	}

	if !h.verifyTaskOwnership(c, uint(taskID)) {
		return
	}

	var request struct {
		Title       *string `json:"title"`
		IsCompleted *bool   `json:"is_completed"`
		SortOrder   *int    `json:"sort_order"`
	}
	if err := c.ShouldBindJSON(&request); err != nil ||
		(request.Title != nil && !validLegacySubtaskTitle(*request.Title)) {
		c.JSON(http.StatusBadRequest, gin.H{"error": "子任务更新参数无效"})
		return
	}
	h.mutateLegacySubtask(c, uint(taskID), func(_ model.Subtask) map[string]interface{} {
		updates := map[string]interface{}{}
		if request.Title != nil {
			updates["title"] = *request.Title
		}
		if request.IsCompleted != nil {
			updates["is_completed"] = *request.IsCompleted
		}
		if request.SortOrder != nil {
			updates["sort_order"] = *request.SortOrder
		}
		return updates
	})
}

// ToggleSubtask 切换子任务完成状态
func (h *SubtaskHandler) ToggleSubtask(c *gin.Context) {
	taskID, err := strconv.ParseUint(c.Param("id"), 10, 64)
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "无效的任务 ID"})
		return
	}

	if !h.verifyTaskOwnership(c, uint(taskID)) {
		return
	}

	h.mutateLegacySubtask(c, uint(taskID), func(subtask model.Subtask) map[string]interface{} {
		return map[string]interface{}{"is_completed": !subtask.IsCompleted}
	})
}

func validLegacySubtaskTitle(title string) bool {
	return strings.TrimSpace(title) != "" && utf8.RuneCountInString(title) <= 500
}

// Serialize old writes to one row and report only committed state. This
// preserves the original API contract while the Task cutover is disabled.
func (h *SubtaskHandler) mutateLegacySubtask(c *gin.Context, taskID uint, update func(model.Subtask) map[string]interface{}) {
	if h.hierarchyEnabled {
		alias, err := strconv.ParseUint(c.Param("subtaskId"), 10, 64)
		if err != nil || alias == 0 {
			c.JSON(http.StatusBadRequest, gin.H{"error": "无效的子任务 ID"})
			return
		}
		view, err := mutateLegacyHierarchyChild(h.DB, c.GetUint("userID"), taskID, uint(alias), update)
		if err != nil {
			writeHierarchyError(c, err)
			return
		}
		c.JSON(http.StatusOK, view)
		return
	}
	var subtask model.Subtask
	err := h.DB.Transaction(func(tx *gorm.DB) error {
		if err := tx.Clauses(clause.Locking{Strength: "UPDATE"}).
			Where("task_id = ? AND id = ?", taskID, c.Param("subtaskId")).
			First(&subtask).Error; err != nil {
			return err
		}
		updates := update(subtask)
		if len(updates) == 0 {
			return nil
		}
		result := tx.Model(&subtask).Where("task_id = ?", taskID).Updates(updates)
		if result.Error != nil {
			return result.Error
		}
		if result.RowsAffected != 1 {
			return gorm.ErrRecordNotFound
		}
		return tx.Where("task_id = ? AND id = ?", taskID, subtask.ID).First(&subtask).Error
	})
	if err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			c.JSON(http.StatusNotFound, gin.H{"error": "子任务不存在"})
		} else {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "子任务更新失败"})
		}
		return
	}
	c.JSON(http.StatusOK, subtask)
}

// DeleteSubtask 删除子任务
func (h *SubtaskHandler) DeleteSubtask(c *gin.Context) {
	taskID, err := strconv.ParseUint(c.Param("id"), 10, 64)
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "无效的任务 ID"})
		return
	}

	if !h.verifyTaskOwnership(c, uint(taskID)) {
		return
	}

	subtaskID := c.Param("subtaskId")

	if h.hierarchyEnabled {
		alias, err := strconv.ParseUint(subtaskID, 10, 64)
		if err != nil || alias == 0 {
			c.JSON(http.StatusBadRequest, gin.H{"error": "无效的子任务 ID"})
			return
		}
		err = withTaskHierarchyTx(h.DB, c.GetUint("userID"), func(tx *gorm.DB) error {
			child, err := loadLegacyHierarchyChild(tx, c.GetUint("userID"), uint(taskID), uint(alias))
			if err != nil {
				return err
			}
			return deleteHierarchyTask(tx, c.GetUint("userID"), child.ID)
		})
		if err != nil {
			writeHierarchyError(c, err)
			return
		}
		c.JSON(http.StatusOK, gin.H{"message": "删除成功"})
		return
	}

	result := h.DB.Where("task_id = ? AND id = ?", taskID, subtaskID).Delete(&model.Subtask{})
	if result.Error != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "子任务删除失败"})
		return
	}
	if result.RowsAffected == 0 {
		c.JSON(http.StatusNotFound, gin.H{"error": "子任务不存在"})
		return
	}

	c.JSON(http.StatusOK, gin.H{"message": "删除成功"})
}

// GetSubtaskProgress 获取子任务进度
func (h *SubtaskHandler) GetSubtaskProgress(c *gin.Context) {
	taskIDStr := c.Param("id")
	taskID, err := strconv.ParseUint(taskIDStr, 10, 64)
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "无效的任务 ID"})
		return
	}
	if !h.verifyTaskOwnership(c, uint(taskID)) {
		return
	}

	var progress struct {
		Total     int64
		Completed int64
	}
	query := h.DB.Model(&model.Subtask{}).Where("task_id = ?", taskID)
	if h.hierarchyEnabled {
		query = h.DB.Model(&model.Task{}).Where("user_id = ? AND parent_task_id = ?", c.GetUint("userID"), taskID)
	}
	if err := query.
		Select("COUNT(*) AS total, COUNT(*) FILTER (WHERE is_completed) AS completed").
		Scan(&progress).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "子任务进度读取失败"})
		return
	}

	c.JSON(http.StatusOK, gin.H{
		"task_id":   taskID,
		"total":     progress.Total,
		"completed": progress.Completed,
	})
}
