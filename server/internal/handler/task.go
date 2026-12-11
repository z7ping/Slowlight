package handler

import (
	"slowlight/internal/diagnostics"
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"

	"slowlight/internal/model"
)

type TaskHandler struct {
	DB *gorm.DB
	// Internal staging only; NewTaskHandler intentionally leaves this off.
	hierarchyEnabled bool
}

func NewTaskHandler(db *gorm.DB, hierarchy ...bool) *TaskHandler {
	return &TaskHandler{DB: db, hierarchyEnabled: len(hierarchy) > 0 && hierarchy[0]}
}

// fillSubtaskProgress 为任务列表填充子任务进度
func (h *TaskHandler) fillSubtaskProgress(tasks []model.Task) error {
	if len(tasks) == 0 {
		return nil
	}
	taskIDs := make([]uint, len(tasks))
	for i, t := range tasks {
		taskIDs[i] = t.ID
	}

	type progress struct {
		TaskID    uint
		Total     int
		Completed int
	}
	var results []progress
	query := `
		SELECT task_id,
			COUNT(*) as total,
			COUNT(*) FILTER (WHERE is_completed) as completed
		FROM subtasks WHERE task_id IN ?
		GROUP BY task_id
	`
	if h.hierarchyEnabled {
		query = `
			SELECT child.parent_task_id AS task_id,
				COUNT(*) AS total,
				COUNT(*) FILTER (WHERE child.is_completed) AS completed
			FROM tasks child JOIN tasks parent
				ON child.parent_task_id = parent.id AND child.user_id = parent.user_id
			WHERE child.deleted_at IS NULL AND parent.deleted_at IS NULL AND parent.id IN ?
			GROUP BY child.parent_task_id
		`
	}
	if err := h.DB.Raw(query, taskIDs).Scan(&results).Error; err != nil {
		return err
	}

	m := make(map[uint]progress)
	for _, r := range results {
		m[r.TaskID] = r
	}
	for i := range tasks {
		if p, ok := m[tasks[i].ID]; ok {
			tasks[i].SubtaskCount = p.Total
			tasks[i].CompletedSubtask = p.Completed
		}
	}
	return nil
}

// FillSubtaskProgress 公开方法，供其他 handler 使用
func (h *TaskHandler) FillSubtaskProgress(tasks []model.Task) {
	h.fillSubtaskProgress(tasks)
}

// updateTaskTags 更新任务的标签关联
func (h *TaskHandler) updateTaskTags(taskID uint, tagIDs []uint) {
	// 先删除所有旧的标签关联
	h.DB.Where("task_id = ?", taskID).Delete(&model.TaskTag{})

	// 添加新的标签关联
	for _, tagID := range tagIDs {
		taskTag := model.TaskTag{TaskID: taskID, TagID: tagID}
		h.DB.Create(&taskTag)
	}
}

func (h *TaskHandler) validateTaskReferences(c *gin.Context, userID uint, task *model.Task) bool {
	if task.ListID != 0 {
		var count int64
		h.DB.Model(&model.List{}).
			Where("id = ? AND user_id = ?", task.ListID, userID).
			Count(&count)
		if count == 0 {
			c.JSON(http.StatusBadRequest, gin.H{"error": "清单不存在"})
			return false
		}
	}

	if task.SystemTagID != nil {
		var count int64
		h.DB.Model(&model.SystemTag{}).
			Where("id = ? AND user_id = ?", *task.SystemTagID, userID).
			Count(&count)
		if count == 0 {
			c.JSON(http.StatusBadRequest, gin.H{"error": "观察标签不存在"})
			return false
		}
	}

	if task.RelatedQuestID != nil {
		var count int64
		h.DB.Model(&model.Task{}).
			Where("id = ? AND user_id = ?", *task.RelatedQuestID, userID).
			Count(&count)
		if count == 0 {
			c.JSON(http.StatusBadRequest, gin.H{"error": "关联任务不存在"})
			return false
		}
	}

	if len(task.TagIDs) > 0 {
		unique := make(map[uint]struct{}, len(task.TagIDs))
		for _, tagID := range task.TagIDs {
			unique[tagID] = struct{}{}
		}
		ids := make([]uint, 0, len(unique))
		for tagID := range unique {
			ids = append(ids, tagID)
		}
		var count int64
		h.DB.Model(&model.Tag{}).
			Where("user_id = ? AND id IN ?", userID, ids).
			Count(&count)
		if count != int64(len(ids)) {
			c.JSON(http.StatusBadRequest, gin.H{"error": "标签不存在"})
			return false
		}
	}

	return true
}

// CreateTask 创建任务
func (h *TaskHandler) CreateTask(c *gin.Context) {
	userID := c.GetUint("userID")
	var request struct {
		model.Task
		ParentTaskID *uint `json:"parent_task_id"`
	}
	if err := c.ShouldBindJSON(&request); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "任务创建参数无效"})
		return
	}
	task, parentID := request.Task, request.ParentTaskID
	if task.IsCancelled {
		c.JSON(http.StatusBadRequest, gin.H{"error": "请通过任务取消接口变更状态"})
		return
	}
	if !h.hierarchyEnabled && parentID != nil {
		c.JSON(http.StatusConflict, gin.H{"error": "父子任务协议尚未启用"})
		return
	}
	if strings.TrimSpace(task.Title) == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "任务标题不能为空"})
		return
	}
	if !h.validateTaskReferences(c, userID, &task) {
		return
	}

	task.UserID = userID

	write := func(tx *gorm.DB) error {
		return persistTaskCreation(tx, &task, parentID, h.hierarchyEnabled)
	}
	var err error
	if h.hierarchyEnabled {
		err = withTaskHierarchyTx(h.DB, userID, write)
	} else {
		err = h.DB.Transaction(write)
	}
	if err != nil {
		if h.hierarchyEnabled {
			writeHierarchyError(c, err)
			return
		}
		c.JSON(http.StatusInternalServerError, gin.H{
			"code": "task_create_db_error",
			"error": "任务保存失败，请稍后重试",
		})
		return
	}

	h.DB.Preload("List").Preload("Tags").First(&task, task.ID)

	// 触发 Webhook
	triggerWebhooks(h.DB, userID, model.EventTaskCreated, map[string]interface{}{
		"id": task.ID, "title": task.Title, "list_id": task.ListID, "priority": task.Priority,
	})

	h.writeTaskJSON(c, http.StatusCreated, task)
}

// GetTasks 获取任务列表
func (h *TaskHandler) GetTasks(c *gin.Context) {
	userID := c.GetUint("userID")
	var tasks []model.Task
	page, err := parseListPage(c.Request.URL.Query(), "tasks:"+strconv.FormatUint(uint64(userID), 10), 30)
	cancelled := ""
	if page.Limit > 0 {
		cancelled = c.Query("is_cancelled")
	}
	completed := c.Query("is_completed")
	if err != nil || (cancelled != "" && cancelled != "true" && cancelled != "false") ||
		(page.Limit > 0 && completed != "" && completed != "true" && completed != "false") ||
		(cancelled == "true" && completed == "true") {
		c.JSON(http.StatusBadRequest, gin.H{"error": "分页参数、游标或任务状态无效"})
		return
	}
	query := h.DB.Model(&model.Task{}).Where("user_id = ?", userID)

	if cancelled != "" {
		query = query.Where("is_cancelled = ?", cancelled == "true")
	} else if c.Query("include_cancelled") != "true" || c.Query("is_completed") == "false" {
		query = query.Where("is_cancelled = false")
	}

	// 按清单筛选
	if listID := c.Query("list_id"); listID != "" {
		query = query.Where("list_id = ?", listID)
	}

	// 按完成状态筛选
	if isCompleted := c.Query("is_completed"); isCompleted != "" {
		query = query.Where("is_completed = ?", isCompleted == "true")
	}

	if page.Limit > 0 {
		var total int64
		if err := query.Session(&gorm.Session{}).Count(&total).Error; err != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "读取任务总数失败"})
			return
		}
		rows := query.Session(&gorm.Session{}).Preload("List").Preload("Tags")
		if key := page.Before; key != nil {
			rows = rows.Where("(sort_order > ? OR (sort_order = ? AND (created_at < ? OR (created_at = ? AND id < ?))))", key.SortOrder, key.SortOrder, key.CreatedAt, key.CreatedAt, key.ID)
		}
		tasks = make([]model.Task, 0)
		if err := rows.Order("sort_order ASC, created_at DESC, id DESC").Limit(page.Limit+1).Find(&tasks).Error; err != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "读取任务列表失败"})
			return
		}
		var next *string
		if len(tasks) > page.Limit {
			tasks = tasks[:page.Limit]
			last := tasks[len(tasks)-1]
			token := page.next(listPageCursor{ID: last.ID, SortOrder: last.SortOrder, CreatedAt: last.CreatedAt})
			next = &token
		}
		if err := h.fillSubtaskProgress(tasks); err != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "子任务进度读取失败"})
			return
		}
		c.JSON(http.StatusOK, gin.H{"items": h.taskListResponse(tasks), "total": total, "next_cursor": next})
		return
	}
	if err := query.Preload("List").Preload("Tags").Order("sort_order ASC, created_at DESC").Find(&tasks).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "读取任务列表失败"})
		return
	}
	if err := h.fillSubtaskProgress(tasks); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "子任务进度读取失败"})
		return
	}
	h.writeTaskListJSON(c, tasks)
}

// GetTask 获取单个任务
func (h *TaskHandler) GetTask(c *gin.Context) {
	userID := c.GetUint("userID")
	id := c.Param("id")
	var task model.Task

	if err := h.DB.Preload("List").Preload("Tags").Where("user_id = ?", userID).First(&task, id).Error; err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			c.JSON(http.StatusNotFound, gin.H{"error": "任务不存在"})
		} else {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "任务读取失败"})
		}
		return
	}
	// Fill the detail and its counters from the same authoritative rows.
	var err error
	if h.hierarchyEnabled {
		task.Subtasks, err = hierarchyLegacyRows(h.DB, userID, task.ID)
	} else {
		err = h.DB.Where("task_id = ?", task.ID).
			Order("sort_order ASC, created_at ASC, id ASC").Find(&task.Subtasks).Error
	}
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "子任务读取失败"})
		return
	}
	task.SubtaskCount = len(task.Subtasks)
	task.CompletedSubtask = 0
	for _, subtask := range task.Subtasks {
		if subtask.IsCompleted {
			task.CompletedSubtask++
		}
	}
	h.writeTaskJSON(c, http.StatusOK, task)
}

// UpdateTask 更新任务
func (h *TaskHandler) UpdateTask(c *gin.Context) {
	userID := c.GetUint("userID")
	id := c.Param("id")
	var task model.Task

	if err := h.DB.Where("user_id = ?", userID).First(&task, id).Error; err != nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "任务不存在"})
		return
	}

	var raw map[string]json.RawMessage
	if err := c.ShouldBindJSON(&raw); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}
	if _, provided := raw["is_cancelled"]; provided {
		c.JSON(http.StatusBadRequest, gin.H{"error": "请通过任务取消接口变更状态"})
		return
	}
	if order, provided := raw["children_order"]; provided {
		if !h.hierarchyEnabled {
			c.JSON(http.StatusConflict, gin.H{"error": "父子任务协议尚未启用"})
			return
		}
		if len(raw) != 1 {
			c.JSON(http.StatusBadRequest, gin.H{"error": "整组排序不得同时修改其他属性"})
			return
		}
		h.reorderChildren(c, userID, task.ID, order)
		return
	}
	if !h.hierarchyEnabled {
		_, parentProvided := raw["parent_task_id"]
		_, expectedProvided := raw["expected_parent_task_id"]
		_, rankProvided := raw["expected_sort_order"]
		_, groupProvided := raw["expected_group_list_id"]
		_, membersProvided := raw["expected_child_ids"]
		if parentProvided || expectedProvided || rankProvided || groupProvided || membersProvided {
			c.JSON(http.StatusConflict, gin.H{"error": "父子任务协议尚未启用"})
			return
		}
	}
	payload, err := json.Marshal(raw)
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "任务更新数据无效"})
		return
	}
	var updateData model.Task
	if err := json.Unmarshal(payload, &updateData); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}
	if _, ok := raw["title"]; ok && strings.TrimSpace(updateData.Title) == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "任务标题不能为空"})
		return
	}
	if _, ok := raw["list_id"]; ok && updateData.ListID == 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "清单不能为空"})
		return
	}
	if !h.validateTaskReferences(c, userID, &updateData) {
		return
	}

	// The task postpone toast uses a due-date-only conditional PUT. Never
	// apply an old undo over a newer task date, or write unrelated fields.
	if expectedJSON, conditional := raw["expected_due_date"]; conditional {
		if len(raw) != 2 {
			c.JSON(http.StatusBadRequest, gin.H{"error": "条件撤销仅允许修改任务日期"})
			return
		}
		if _, present := raw["due_date"]; !present {
			c.JSON(http.StatusBadRequest, gin.H{"error": "条件撤销缺少原日期"})
			return
		}
		var expected model.FlexibleTime
		if err := json.Unmarshal(expectedJSON, &expected); err != nil || !expected.Valid {
			c.JSON(http.StatusBadRequest, gin.H{"error": "待撤销日期无效"})
			return
		}
		// New clients send a civil YYYY-MM-DD; legacy clients send the
		// original instant. Compare civil dates in the server's existing
		// Beijing date encoding, then CAS on the exact stored timestamp.
		expectedRaw := strings.Trim(string(expectedJSON), `"`)
		isCivilDate := len(expectedRaw) == len("2006-01-02") && !strings.Contains(expectedRaw, "T")
		matches := task.DueDate != nil && task.DueDate.Valid && task.DueDate.Time.Equal(expected.Time)
		if isCivilDate && task.DueDate != nil && task.DueDate.Valid {
			matches = task.DueDate.Time.In(model.BeijingLocation()).Format("2006-01-02") == expectedRaw
		}
		if !matches {
			c.JSON(http.StatusConflict, gin.H{"error": "任务日期已变化，无法撤销顺延"})
			return
		}
		result := h.DB.Model(&model.Task{}).
			Where("id = ? AND user_id = ? AND due_date = ? AND is_completed = ? AND is_cancelled = false",
				task.ID, userID, task.DueDate.Time, false).
			Update("due_date", updateData.DueDate)
		if result.Error != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "任务日期恢复失败"})
			return
		}
		if result.RowsAffected != 1 {
			c.JSON(http.StatusConflict, gin.H{"error": "任务日期已变化，无法撤销顺延"})
			return
		}
		h.DB.Preload("List").Preload("Tags").First(&task, task.ID)
		triggerWebhooks(h.DB, userID, model.EventTaskUpdated, map[string]interface{}{
			"id": task.ID, "title": task.Title, "list_id": task.ListID,
			"is_completed": task.IsCompleted,
		})
		h.writeTaskJSON(c, http.StatusOK, task)
		return
	}

	updates := map[string]interface{}{}
	mutableFields := map[string]interface{}{
		"list_id": updateData.ListID, "title": updateData.Title,
		"description": updateData.Description, "due_date": updateData.DueDate,
		"due_time": updateData.DueTime, "is_completed": updateData.IsCompleted,
		"completed_at": updateData.CompletedAt, "priority": updateData.Priority,
		"sort_order": updateData.SortOrder, "repeat_type": updateData.RepeatType,
		"repeat_interval": updateData.RepeatInterval, "repeat_days": updateData.RepeatDays,
		"reminder_at":              updateData.ReminderAt,
		"reminder_advance_minutes": updateData.ReminderAdvanceMinutes,
		"system_tag_id":            updateData.SystemTagID, "task_type": updateData.TaskType,
		"mood_before": updateData.MoodBefore, "mood_after": updateData.MoodAfter,
		"is_milestone": updateData.IsMilestone, "related_quest_id": updateData.RelatedQuestID,
		"obsidian_link": updateData.ObsidianLink, "output_level": updateData.OutputLevel,
	}
	for field, value := range mutableFields {
		if _, provided := raw[field]; provided {
			updates[field] = value
		}
	}
	if h.hierarchyEnabled {
		var parent, expected *uint
		parentJSON, parentProvided := raw["parent_task_id"]
		expectedJSON, expectedProvided := raw["expected_parent_task_id"]
		if parentProvided != expectedProvided ||
			(parentProvided && (json.Unmarshal(parentJSON, &parent) != nil ||
				json.Unmarshal(expectedJSON, &expected) != nil)) {
			c.JSON(http.StatusBadRequest, gin.H{"error": "父任务变更须提供原关系与目标关系"})
			return
		}
		var groupList uint
		var groupIDs []uint
		groupJSON, groupProvided := raw["expected_group_list_id"]
		memberJSON, membersProvided := raw["expected_child_ids"]
		if groupProvided != membersProvided || (groupProvided &&
			(!parentProvided || parent != nil || expected != nil ||
				json.Unmarshal(groupJSON, &groupList) != nil || groupList == 0 ||
				json.Unmarshal(memberJSON, &groupIDs) != nil || len(groupIDs) == 0)) {
			c.JSON(http.StatusBadRequest, gin.H{"error": "整组操作缺少原清单或子任务范围"})
			return
		}
		var expectedRank *int
		if rankJSON, provided := raw["expected_sort_order"]; provided {
			if json.Unmarshal(rankJSON, &expectedRank) != nil || expectedRank == nil ||
				!parentProvided || parent == nil || !sameHierarchyParent(parent, expected) {
				c.JSON(http.StatusBadRequest, gin.H{"error": "排序变更须提供原排序及不变的父关系"})
				return
			}
			if _, ok := updates["sort_order"]; !ok {
				c.JSON(http.StatusBadRequest, gin.H{"error": "缺少目标排序"})
				return
			}
		}
		err := withTaskHierarchyTx(h.DB, userID, func(tx *gorm.DB) error {
			if groupProvided {
				if err := validateRootGroup(tx, userID, task.ID, groupList, groupIDs); err != nil { return err }
			}
			if expectedRank != nil {
				current, err := loadHierarchyTask(tx, userID, task.ID)
				if err != nil {
					return err
				}
				if current.SortOrder != *expectedRank ||
					!sameHierarchyParent(current.ParentTaskID, expected) {
					return errTaskHierarchyConflict
				}
			}
			var err error
			task, err = updateHierarchyTask(tx, userID, task.ID, updates, parentProvided, parent, expected)
			if err != nil {
				return err
			}
			if _, provided := raw["tag_ids"]; provided {
				return replaceHierarchyTaskTags(tx, task.ID, updateData.TagIDs)
			}
			return nil
		})
		if err != nil {
			writeHierarchyError(c, err)
			return
		}
	} else {
		if len(updates) > 0 {
			result := h.DB.Model(&task)
			_, completionProvided := updates["is_completed"]
			_, completionTimeProvided := updates["completed_at"]
			if completionProvided || completionTimeProvided {
				result = result.Where("is_cancelled = false")
			}
			result = result.Updates(updates)
			if err := result.Error; err != nil {
				c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
				return
			}
			if result.RowsAffected != 1 {
				c.JSON(http.StatusConflict, gin.H{"error": "任务状态已变化，请刷新后重试"})
				return
			}
		}
		// 更新标签关联（如果提供了 tag_ids）
		if _, provided := raw["tag_ids"]; provided {
			h.updateTaskTags(task.ID, updateData.TagIDs)
		}
	}

	h.DB.Preload("List").Preload("Tags").First(&task, id)

	// 触发 Webhook
	triggerWebhooks(h.DB, userID, model.EventTaskUpdated, map[string]interface{}{
		"id": task.ID, "title": task.Title, "list_id": task.ListID, "is_completed": task.IsCompleted,
	})

	h.writeTaskJSON(c, http.StatusOK, task)
}

// DeleteTask 删除任务
func (h *TaskHandler) DeleteTask(c *gin.Context) {
	userID := c.GetUint("userID")
	id := c.Param("id")
	expectedParent, conditional := c.GetQuery("expected_parent_task_id")
	groupListRaw, groupProvided := c.GetQuery("expected_group_list_id")
	var groupList uint
	var groupIDs []uint
	if groupProvided {
		parsed, err := strconv.ParseUint(groupListRaw, 10, 64)
		var body struct { ExpectedChildIDs []uint `json:"expected_child_ids"` }
		if err != nil || parsed == 0 || conditional ||
			c.ShouldBindJSON(&body) != nil || len(body.ExpectedChildIDs) == 0 {
			c.JSON(http.StatusBadRequest, gin.H{"error": "整组删除范围无效"})
			return
		}
		if !h.hierarchyEnabled {
			c.JSON(http.StatusConflict, gin.H{"error": "父子任务协议尚未启用"})
			return
		}
		groupList, groupIDs = uint(parsed), body.ExpectedChildIDs
	}
	var parentID uint
	if conditional {
		parsed, err := strconv.ParseUint(expectedParent, 10, 64)
		if err != nil || parsed == 0 {
			c.JSON(http.StatusBadRequest, gin.H{"error": "原父任务身份无效"})
			return
		}
		if !h.hierarchyEnabled {
			c.JSON(http.StatusConflict, gin.H{"error": "父子任务协议尚未启用"})
			return
		}
		parentID = uint(parsed)
	}

	if h.hierarchyEnabled {
		taskID, err := strconv.ParseUint(id, 10, 64)
		if err != nil || taskID == 0 {
			c.JSON(http.StatusBadRequest, gin.H{"error": "无效的任务 ID"})
			return
		}
		err = withTaskHierarchyTx(h.DB, userID, func(tx *gorm.DB) error {
			if groupProvided {
				if err := validateRootGroup(tx, userID, uint(taskID), groupList, groupIDs); err != nil { return err }
			}
			if conditional {
				current, err := loadHierarchyTask(tx, userID, uint(taskID))
				if err != nil { return err }
				if current.ParentTaskID == nil || *current.ParentTaskID != parentID {
					return errTaskHierarchyConflict
				}
			}
			return deleteHierarchyTask(tx, userID, uint(taskID))
		})
		if err != nil {
			writeHierarchyError(c, err)
			return
		}
	} else {
		result := h.DB.Where("user_id = ?", userID).Delete(&model.Task{}, id)
		if result.Error != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "任务删除失败"})
			return
		}
		if result.RowsAffected == 0 {
			c.JSON(http.StatusNotFound, gin.H{"error": "任务不存在"})
			return
		}
	}

	// 触发 Webhook
	triggerWebhooks(h.DB, userID, model.EventTaskDeleted, map[string]interface{}{
		"id": id,
	})

	c.JSON(http.StatusOK, gin.H{"message": "删除成功"})
}

// GetTasksByList 获取指定清单的任务
func (h *TaskHandler) GetTasksByList(c *gin.Context) {
	userID := c.GetUint("userID")
	listID := c.Param("id")
	var tasks []model.Task

	if err := h.DB.Preload("List").Preload("Tags").
		Where("list_id = ? AND user_id = ? AND (is_cancelled = false OR ?)", listID, userID, c.Query("include_cancelled") == "true").
		Order("sort_order ASC, created_at DESC, id ASC").
		Find(&tasks).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "任务列表读取失败"})
		return
	}
	if err := h.fillSubtaskProgress(tasks); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "子任务进度读取失败"})
		return
	}
	h.writeTaskListJSON(c, tasks)
}

// GetTodayTasks 获取今日任务（含已完成，未完成在前）
func (h *TaskHandler) GetTodayTasks(c *gin.Context) {
	userID := c.GetUint("userID")
	var tasks []model.Task

	// 用用户时区算"今日"
	var user model.User
	h.DB.Select("timezone").First(&user, userID)
	loc := model.UserLocation(user.Timezone)
	now := time.Now().In(loc)
	today := now.Format("2006-01-02")
	start := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, loc)
	end := time.Date(now.Year(), now.Month(), now.Day()+1, 0, 0, 0, 0, loc)

	// 无日期任务完成后仅在用户当地完成当天保留，排在待办之后。
	h.DB.Preload("List").Preload("Tags").
		Where(`user_id = ? AND is_cancelled = false AND (
			due_date = ? OR (due_date < ? AND is_completed = false)
			OR (due_date IS NULL AND (
				is_completed = false OR (completed_at >= ? AND completed_at < ?)
			))
		)`, userID, today, today, start, end).
		Order("CASE WHEN due_date IS NULL AND is_completed THEN 2 " +
			"WHEN is_completed THEN 0 ELSE 1 END, priority DESC, created_at DESC").
		Find(&tasks)
	if err := h.fillSubtaskProgress(tasks); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "子任务进度读取失败"})
		return
	}
	h.writeTaskListJSON(c, tasks)
}

// PostponeTask 顺延任务到用户时区的明天
func (h *TaskHandler) PostponeTask(c *gin.Context) {
	userID := c.GetUint("userID")
	id := c.Param("id")
	var task model.Task

	if err := h.DB.Where("user_id = ?", userID).First(&task, id).Error; err != nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "任务不存在"})
		return
	}

	// 以用户当地的日历日加一天，避免夏令时跨日漂移。
	var user model.User
	h.DB.Select("timezone").First(&user, userID)
	loc := model.UserLocation(user.Timezone)
	tomorrow := time.Now().In(loc).AddDate(0, 0, 1).Format("2006-01-02")

	result := h.DB.Model(&task).Where("is_cancelled = false").Update("due_date", tomorrow)
	if result.Error != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "任务顺延失败"})
		return
	}
	if result.RowsAffected != 1 {
		c.JSON(http.StatusConflict, gin.H{"error": "已取消任务须先恢复待办"})
		return
	}
	h.DB.Preload("List").Preload("Tags").First(&task, task.ID)
	h.fillSubtaskProgress([]model.Task{task})
	h.writeTaskJSON(c, http.StatusOK, task)
}

// GetCompletedTasks 获取已完成任务
func (h *TaskHandler) GetCompletedTasks(c *gin.Context) {
	userID := c.GetUint("userID")
	var tasks []model.Task

	h.DB.Preload("List").Preload("Tags").
		Where("user_id = ? AND is_completed = ?", userID, true).
		Order("completed_at DESC").
		Find(&tasks)
	if err := h.fillSubtaskProgress(tasks); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "子任务进度读取失败"})
		return
	}
	h.writeTaskListJSON(c, tasks)
}

// CompleteTask supports both legacy no-body toggle and conditional target writes.
// New callers must supply is_completed and expected_completed. An undo also
// supplies the completion timestamp returned by the successful completion call.
func (h *TaskHandler) CompleteTask(c *gin.Context) {
	userID := c.GetUint("userID")
	id := c.Param("id")

	var requested struct {
		IsCompleted         *bool      `json:"is_completed"`
		ExpectedCompleted   *bool      `json:"expected_completed"`
		ExpectedCompletedAt json.RawMessage `json:"expected_completed_at"`
	}
	conditional := c.Request.ContentLength != 0
	var expectedAt *time.Time
	if conditional {
		if err := c.ShouldBindJSON(&requested); err != nil ||
			requested.IsCompleted == nil || requested.ExpectedCompleted == nil {
			c.JSON(http.StatusBadRequest, gin.H{"error": "完成状态参数无效"})
			return
		}
		if len(requested.ExpectedCompletedAt) > 0 &&
			json.Unmarshal(requested.ExpectedCompletedAt, &expectedAt) != nil {
			c.JSON(http.StatusBadRequest, gin.H{"error": "原完成时间无效"})
			return
		}
		if *requested.ExpectedCompleted && expectedAt == nil &&
			(!h.hierarchyEnabled || string(requested.ExpectedCompletedAt) != "null") {
			c.JSON(http.StatusBadRequest, gin.H{"error": "撤销缺少原完成时间"})
			return
		}
		if *requested.IsCompleted == *requested.ExpectedCompleted {
			c.JSON(http.StatusBadRequest, gin.H{"error": "目标状态与预期状态相同"})
			return
		}
	}

	var task model.Task
	var desired bool
	now := time.Now().UTC().Truncate(time.Microsecond)
	errConflict := errors.New("task completion changed")
	write := func(tx *gorm.DB) error {
		if err := tx.Where("user_id = ?", userID).First(&task, id).Error; err != nil {
			return err
		}
		expected := task.IsCompleted
		desired = !expected
		if conditional {
			expected = *requested.ExpectedCompleted
			desired = *requested.IsCompleted
			if task.IsCompleted != expected {
				return errConflict
			}
			if expected {
				if expectedAt == nil {
					// Only migrated legacy rows can explicitly acknowledge an
					// unknown historical completion time. A later real completion
					// has a timestamp and therefore fails this stale undo.
					if !h.hierarchyEnabled || task.LegacySubtaskID == nil || task.CompletedAt != nil {
						return errConflict
					}
				} else if task.CompletedAt == nil || !task.CompletedAt.Equal(*expectedAt) {
					return errConflict
				}
			}
		}

		return h.applyTaskCompletion(tx, &task, userID, expected, desired, now, errConflict)
	}
	var err error
	if h.hierarchyEnabled {
		err = withTaskHierarchyTx(h.DB, userID, write)
	} else {
		err = h.DB.Transaction(write)
	}
	if err != nil {
		switch {
		case errors.Is(err, gorm.ErrRecordNotFound):
			c.JSON(http.StatusNotFound, gin.H{"error": "任务不存在"})
		case errors.Is(err, errConflict):
			c.JSON(http.StatusConflict, gin.H{"error": "完成状态已变化，请刷新后重试"})
		default:
			c.JSON(http.StatusInternalServerError, gin.H{"error": "任务完成状态保存失败"})
		}
		return
	}

	h.DB.Preload("List").Preload("Tags").First(&task, task.ID)
	if desired {
		triggerWebhooks(h.DB, userID, model.EventTaskCompleted, map[string]interface{}{
			"id": task.ID, "title": task.Title, "list_id": task.ListID,
		})
	}
	h.writeTaskJSON(c, http.StatusOK, task)
}

// applyTaskCompletion is shared by the Task endpoint and the staged legacy adapter.
func (h *TaskHandler) applyTaskCompletion(tx *gorm.DB, task *model.Task, userID uint, expected, desired bool, now time.Time, errConflict error) error {
	// CAS keeps two clients that read the same completion state from both
	// committing. Include completed_at to reject an old undo after a new
	// completion cycle, even when both observed is_completed == true.
	query := tx.Model(&model.Task{}).
		Where("id = ? AND user_id = ? AND is_completed = ? AND is_cancelled = false", task.ID, userID, expected)
	if task.CompletedAt != nil {
		query = query.Where("completed_at = ?", *task.CompletedAt)
	} else {
		query = query.Where("completed_at IS NULL")
	}
	var completedAt *time.Time
	if desired {
		completedAt = &now
	}
	result := query.Updates(map[string]interface{}{
		"is_completed": desired, "completed_at": completedAt,
	})
	if result.Error != nil {
		return result.Error
	}
	if result.RowsAffected != 1 {
		return errConflict
	}

	if err := tx.Preload("List").First(task, task.ID).Error; err != nil {
		return err
	}
	if !desired {
		// Model.AfterSave deliberately skips partial updates without
		// UserID. Remove events explicitly, in the same transaction.
		return tx.Where(
			"user_id = ? AND event_type = ? AND entity_type = ? AND entity_id = ?",
			userID, "task_completed", "task", task.ID,
		).Delete(&model.BehaviorEvent{}).Error
	}

	if task.RepeatType != "none" {
		if err := h.createNextRepeatTaskWithDB(tx, *task); err != nil {
			return err
		}
	}
	metadata, _ := json.Marshal(map[string]interface{}{
		"title": task.Title, "list_name": task.List.Name,
		"task_type": task.TaskType, "output_level": task.OutputLevel,
		"mood_before": task.MoodBefore, "mood_after": task.MoodAfter,
		"milestone": task.IsMilestone,
	})
	return tx.Create(&model.BehaviorEvent{
		UserID: userID, EventType: "task_completed",
		EntityType: "task", EntityID: task.ID,
		SystemTagID: task.SystemTagID,
		OccurredAt: now, Metadata: string(metadata),
	}).Error
}

// createNextRepeatTask 创建下一个重复任务
func (h *TaskHandler) createNextRepeatTask(task model.Task) {
	_ = h.createNextRepeatTaskWithDB(h.DB, task)
}

// The guarded completion path creates the next occurrence within its CAS
// transaction; a rejected or failed completion must not spawn a task.
func (h *TaskHandler) createNextRepeatTaskWithDB(db *gorm.DB, task model.Task) error {
	var nextDueDate time.Time
	now := time.Now()

	switch task.RepeatType {
	case "daily":
		if task.DueDate != nil {
			nextDueDate = task.DueDate.AddDate(0, 0, task.RepeatInterval)
		} else {
			nextDueDate = now.AddDate(0, 0, task.RepeatInterval)
		}
	case "weekly":
		if task.RepeatDays != "" {
			nextDueDate = h.nextWeekday(now, task.RepeatDays, task.RepeatInterval)
		} else if task.DueDate != nil {
			nextDueDate = task.DueDate.AddDate(0, 0, 7*task.RepeatInterval)
		} else {
			nextDueDate = now.AddDate(0, 0, 7*task.RepeatInterval)
		}
	case "monthly":
		if task.DueDate != nil {
			nextDueDate = task.DueDate.AddDate(0, task.RepeatInterval, 0)
		} else {
			nextDueDate = now.AddDate(0, task.RepeatInterval, 0)
		}
	case "yearly":
		if task.DueDate != nil {
			nextDueDate = task.DueDate.AddDate(task.RepeatInterval, 0, 0)
		} else {
			nextDueDate = now.AddDate(task.RepeatInterval, 0, 0)
		}
	default:
		return nil
	}

	nextTask := model.Task{
		UserID:         task.UserID,
		ListID:         task.ListID,
		Title:          task.Title,
		Description:    task.Description,
		DueDate:        &model.FlexibleTime{Time: nextDueDate, Valid: true},
		DueTime:        task.DueTime,
		Priority:       task.Priority,
		RepeatType:     task.RepeatType,
		RepeatInterval: task.RepeatInterval,
		RepeatDays:     task.RepeatDays,
		ReminderAt:     task.ReminderAt,
	}
	return db.Create(&nextTask).Error
}

// nextWeekday 计算下一个指定星期几的日期
func (h *TaskHandler) nextWeekday(from time.Time, repeatDays string, interval int) time.Time {
	for i := 1; i <= 7*interval; i++ {
		candidate := from.AddDate(0, 0, i)
		weekday := int(candidate.Weekday())
		if weekday == 0 {
			weekday = 7
		}
		for _, d := range strings.Split(repeatDays, ",") {
			if d == strconv.Itoa(weekday) {
				return candidate
			}
		}
	}
	return from.AddDate(0, 0, 7*interval)
}

// SearchTasks 全局搜索任务（按标题和描述模糊匹配）
func (h *TaskHandler) SearchTasks(c *gin.Context) {
	userID := c.GetUint("userID")
	q := strings.TrimSpace(c.Query("q"))
	if q == "" {
		c.JSON(http.StatusOK, []model.Task{})
		return
	}

	var tasks []model.Task
	searchPattern := "%" + q + "%"

	h.DB.Preload("List").Preload("Tags").
		Where("user_id = ? AND (is_cancelled = false OR ?) AND (title ILIKE ? OR description ILIKE ?)", userID, c.Query("include_cancelled") == "true", searchPattern, searchPattern).
		Order("created_at DESC").
		Find(&tasks)

	if err := h.fillSubtaskProgress(tasks); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "子任务进度读取失败"})
		return
	}
	h.writeTaskListJSON(c, tasks)
}

// GetStats 任务统计：完成率、优先级分布、清单分布
func (h *TaskHandler) GetStats(c *gin.Context) {
	userID := c.GetUint("userID")

	var total, completed int64
	h.DB.Model(&model.Task{}).Where("user_id = ? AND is_cancelled = false", userID).Count(&total)
	h.DB.Model(&model.Task{}).Where("user_id = ? AND is_completed = true", userID).Count(&completed)

	// 按优先级统计
	var priorityStats []struct {
		Priority string `json:"priority"`
		Count    int64  `json:"count"`
	}
	h.DB.Model(&model.Task{}).
		Select("priority, count(*) as count").
		Where("user_id = ? AND is_completed = false AND is_cancelled = false", userID).
		Group("priority").
		Scan(&priorityStats)

	// 按清单统计
	var listStats []struct {
		ListID    uint   `json:"list_id"`
		ListName  string `json:"list_name"`
		Total     int64  `json:"total"`
		Completed int64  `json:"completed"`
	}
	h.DB.Raw(`
		SELECT t.list_id, l.name as list_name,
			COUNT(*) as total,
			SUM(CASE WHEN t.is_completed THEN 1 ELSE 0 END) as completed
		FROM tasks t
		JOIN lists l ON t.list_id = l.id
		WHERE t.user_id = ? AND t.is_cancelled = false
		GROUP BY t.list_id, l.name
	`, userID).Scan(&listStats)

	// 最近 7 天每日完成数
	var dailyStats []struct {
		Date  string `json:"date"`
		Count int64  `json:"count"`
	}
	h.DB.Raw(`
		SELECT DATE(updated_at) as date, COUNT(*) as count
		FROM tasks
		WHERE user_id = ? AND is_completed = true
			AND updated_at >= CURRENT_DATE - INTERVAL '7 days'
		GROUP BY DATE(updated_at)
		ORDER BY date
	`, userID).Scan(&dailyStats)

	c.JSON(http.StatusOK, gin.H{
		"total":     total,
		"completed": completed,
		"rate":      safeRate(completed, total),
		"priority":  priorityStats,
		"by_list":   listStats,
		"daily":     dailyStats,
	})
}

func safeRate(part, total int64) float64 {
	if total == 0 {
		return 0
	}
	return float64(part) / float64(total) * 100
}

// triggerWebhooks 同步读取配置，异步发送 Webhook
func triggerWebhooks(db *gorm.DB, userID uint, event string, data map[string]interface{}) {
	ctx:=diagnostics.NewRun(context.Background())
	log:=diagnostics.ForContext(ctx).With("operation","webhook_delivery")
	var webhooks []model.Webhook
	if err:=db.WithContext(ctx).Where("user_id = ? AND event = ? AND is_active = ?",userID,event,true).Find(&webhooks).Error;err!=nil{
		log.With(diagnostics.ErrorAttrs(err)...).Error("Webhook 配置读取失败","event.name","webhook.config.failed","stage","config","outcome","failed")
		return
	}
	if len(webhooks)==0{return}
	payload:=map[string]interface{}{"event":event,"data":data,"timestamp":time.Now().Unix()}
	go func(){
		started:=time.Now()
		log.Info("Webhook 投递开始","event.name","webhook.delivery.started","stage","start","record.count",len(webhooks))
		failed:=0
		for _,wh:=range webhooks{
			at:=time.Now()
			if err:=sendWebhook(wh.URL,wh.Secret,payload);err!=nil{
				failed++
				log.With(diagnostics.ErrorAttrs(err)...).Error("Webhook 投递失败","event.name","webhook.send.failed","stage","send","outcome","failed","duration_ms",time.Since(at).Milliseconds())
			}
		}
		outcome:="success";if failed>0{outcome="partial";if failed==len(webhooks){outcome="failed"}}
		log.Info("Webhook 投递结束","event.name","webhook.delivery.finished","stage","finish","outcome",outcome,"confirmed.count",len(webhooks)-failed,"failed.count",failed,"duration_ms",time.Since(started).Milliseconds())
	}()
}
