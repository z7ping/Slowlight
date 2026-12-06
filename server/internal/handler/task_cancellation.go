package handler

import (
	"errors"
	"net/http"
	"strconv"
	"time"

	"slowlight/internal/model"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
)

func (h *TaskHandler) SetTaskCancellation(c *gin.Context) {
	id, err := strconv.ParseUint(c.Param("id"), 10, strconv.IntSize)
	if err != nil || id == 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "任务 ID 无效"})
		return
	}
	var request struct {
		IsCancelled *bool      `json:"is_cancelled"`
		ExpectedAt  *time.Time `json:"expected_updated_at"`
	}
	if err := c.ShouldBindJSON(&request); err != nil || request.IsCancelled == nil || request.ExpectedAt == nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "取消或恢复任务须提供目标状态和原更新时间"})
		return
	}
	userID := c.GetUint("userID")
	var task model.Task
	err = h.DB.WithContext(c.Request.Context()).Transaction(func(tx *gorm.DB) error {
		if err := tx.Where("user_id = ?", userID).First(&task, uint(id)).Error; err != nil {
			return err
		}
		if task.IsCompleted || !task.UpdatedAt.Equal(*request.ExpectedAt) || task.IsCancelled == *request.IsCancelled {
			return errTaskHierarchyConflict
		}
		result := tx.Model(&model.Task{}).
			Where("id = ? AND user_id = ? AND updated_at = ? AND is_cancelled = ? AND is_completed = false",
				task.ID, userID, task.UpdatedAt, task.IsCancelled).
			Updates(map[string]interface{}{"is_cancelled": *request.IsCancelled, "completed_at": nil})
		if result.Error != nil {
			return result.Error
		}
		if result.RowsAffected != 1 {
			return errTaskHierarchyConflict
		}
		if err := tx.Preload("List").Preload("Tags").First(&task, task.ID).Error; err != nil {
			return err
		}
		return nil
	})
	switch {
	case errors.Is(err, gorm.ErrRecordNotFound):
		c.JSON(http.StatusNotFound, gin.H{"error": "任务不存在"})
	case errors.Is(err, errTaskHierarchyConflict):
		c.JSON(http.StatusConflict, gin.H{"error": "任务状态已变化，请刷新后重试"})
	case err != nil:
		c.JSON(http.StatusInternalServerError, gin.H{"error": "任务状态保存失败"})
	default:
		triggerWebhooks(h.DB, userID, model.EventTaskUpdated, map[string]interface{}{
			"id": task.ID, "title": task.Title, "list_id": task.ListID,
			"is_completed": task.IsCompleted, "is_cancelled": task.IsCancelled,
		})
		h.writeTaskJSON(c, http.StatusOK, task)
	}
}
