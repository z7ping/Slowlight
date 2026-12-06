package handler

import (
	"errors"
	"fmt"
	"net/http"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
	"gorm.io/gorm/clause"

	"slowlight/internal/model"
)

type InboxHandler struct {
	DB *gorm.DB
	hierarchyEnabled bool
}

func NewInboxHandler(db *gorm.DB, hierarchy ...bool) *InboxHandler {
	return &InboxHandler{DB: db, hierarchyEnabled: len(hierarchy) > 0 && hierarchy[0]}
}

// getOrCreateInbox 获取或创建用户的收集箱列表
func (h *InboxHandler) getOrCreateInbox(userID uint) (*model.List, error) {
	var list model.List
	err := h.DB.Where("user_id = ? AND is_inbox = ?", userID, true).First(&list).Error
	if err == nil {
		return &list, nil
	}
	if !errors.Is(err, gorm.ErrRecordNotFound) {
		return nil, err
	}

	// 同名的旧清单或软删除清单继续占用名称；逐个尝试，保留原有数据。
	for attempt := 0; ; attempt++ {
		name := "收集箱"
		switch {
		case attempt == 1:
			name = "默认收集箱"
		case attempt > 1:
			name = fmt.Sprintf("默认收集箱 %d", attempt)
		}
		list = model.List{
			UserID:    userID,
			Name:      name,
			Icon:      "📥",
			Color:     "#909399",
			SortOrder: -1,
			IsInbox:   true,
		}
		created := h.DB.Clauses(clause.OnConflict{
			Columns:   []clause.Column{{Name: "user_id"}, {Name: "name"}},
			DoNothing: true,
		}).Create(&list)
		if created.Error != nil {
			return nil, created.Error
		}
		if created.RowsAffected == 1 {
			return &list, nil
		}
		// 并发补齐时复用已提交的收集箱，事务仍可继续。
		err := h.DB.Where("user_id = ? AND is_inbox = ?", userID, true).First(&list).Error
		if !errors.Is(err, gorm.ErrRecordNotFound) {
			return &list, err
		}
	}
}

// GetInbox 获取收集箱任务列表
func (h *InboxHandler) GetInbox(c *gin.Context) {
	userID := c.GetUint("userID")

	inbox, err := h.getOrCreateInbox(userID)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "获取收集箱失败"})
		return
	}

	var tasks []model.Task
	h.DB.Preload("List").
		Preload("Tags").
		Where("user_id = ? AND list_id = ? AND is_completed = ? AND is_cancelled = false", userID, inbox.ID, false).
		Order("created_at DESC").
		Find(&tasks)

	// 填充子任务进度
	taskHandler := NewTaskHandler(h.DB, h.hierarchyEnabled)
	if err := taskHandler.fillSubtaskProgress(tasks); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "子任务进度读取失败"})
		return
	}

	c.JSON(http.StatusOK, gin.H{
		"inbox": inbox,
		"tasks": taskHandler.taskListResponse(tasks),
	})
}

// QuickAdd 快速添加到收集箱（只需标题）
func (h *InboxHandler) QuickAdd(c *gin.Context) {
	if c.GetBool(integrationContextKey) {
		h.quickAddWithReceipt(c)
		return
	}
	userID := c.GetUint("userID")

	var req struct {
		Title       string `json:"title" binding:"required"`
		SystemTagID *uint  `json:"system_tag_id"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "标题不能为空"})
		return
	}

	inbox, err := h.getOrCreateInbox(userID)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "获取收集箱失败"})
		return
	}

	task, err := h.createInboxTask(userID, inbox, req.Title, req.SystemTagID)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusCreated, task)
}

func (h *InboxHandler) createInboxTask(userID uint, inbox *model.List, title string, systemTagID *uint) (*model.Task, error) {
	task := &model.Task{
		UserID:      userID,
		ListID:      inbox.ID,
		Title:       title,
		Priority:    "none",
		SystemTagID: systemTagID,
	}
	if err := h.DB.Create(task).Error; err != nil {
		return nil, err
	}
	task.List = *inbox
	return task, nil
}

// MoveTo 将收集箱中的任务移动到其他清单
func (h *InboxHandler) MoveTo(c *gin.Context) {
	userID := c.GetUint("userID")
	taskID := c.Param("id")

	var req struct {
		ListID uint `json:"list_id" binding:"required"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "目标清单 ID 不能为空"})
		return
	}

	// 验证任务属于当前用户的收集箱
	inbox, err := h.getOrCreateInbox(userID)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "获取收集箱失败"})
		return
	}

	var task model.Task
	if err := h.DB.Where("id = ? AND user_id = ? AND list_id = ?", taskID, userID, inbox.ID).First(&task).Error; err != nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "任务不存在或不在收集箱中"})
		return
	}

	// 验证目标清单属于当前用户
	var targetList model.List
	if err := h.DB.Where("id = ? AND user_id = ?", req.ListID, userID).First(&targetList).Error; err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "目标清单不存在"})
		return
	}

	if h.hierarchyEnabled {
		err := withTaskHierarchyTx(h.DB, userID, func(tx *gorm.DB) error {
			current, err := loadHierarchyTask(tx, userID, task.ID)
			if err != nil { return err }
			if current.ListID != inbox.ID { return errTaskHierarchyConflict }
			task, err = updateHierarchyTask(tx, userID, task.ID,
				map[string]interface{}{"list_id": req.ListID}, false, nil, nil)
			return err
		})
		if err != nil { writeHierarchyError(c, err); return }
	} else {
		task.ListID = req.ListID
		if err := h.DB.Save(&task).Error; err != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
			return
		}
	}
	task.List = targetList
	NewTaskHandler(h.DB, h.hierarchyEnabled).writeTaskJSON(c, http.StatusOK, task)
}

// GetCount 获取收集箱任务数量（用于角标显示）
func (h *InboxHandler) GetCount(c *gin.Context) {
	userID := c.GetUint("userID")

	var count int64
	h.DB.Raw(`
		SELECT COUNT(*) FROM tasks
		WHERE user_id = ? AND is_completed = false AND is_cancelled = false
		AND list_id = (SELECT id FROM lists WHERE user_id = ? AND is_inbox = true AND deleted_at IS NULL LIMIT 1)
		AND deleted_at IS NULL
	`, userID, userID).Scan(&count)

	c.JSON(http.StatusOK, gin.H{"count": count})
}
