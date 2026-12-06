package handler

import (
	"errors"
	"fmt"
	"net/http"
	"time"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
	"gorm.io/gorm/clause"

	"slowlight/internal/model"
)

var errTaskHierarchyConflict = errors.New("invalid or changed task hierarchy")

// The hierarchy path is staged behind the handler's internal cutover switch.
// No production constructor enables it until migration, every legacy writer,
// imports and client sync share the same authority. Do not expose a standalone
// environment switch that can create two independent sources of truth.
func withTaskHierarchyTx(db *gorm.DB, userID uint, write func(*gorm.DB) error) error {
	return db.Transaction(func(tx *gorm.DB) error {
		var user model.User
		if err := tx.Clauses(clause.Locking{Strength: "UPDATE"}).
			Select("id").First(&user, userID).Error; err != nil {
			return err
		}
		return write(tx)
	})
}

func loadHierarchyTask(tx *gorm.DB, userID, id uint) (model.Task, error) {
	var task model.Task
	err := tx.Clauses(clause.Locking{Strength: "UPDATE"}).
		Where("user_id = ? AND id = ?", userID, id).First(&task).Error
	return task, err
}

func hierarchyRepeatEnabled(repeat string) bool {
	return repeat != "" && repeat != "none"
}

func validateHierarchyList(tx *gorm.DB, userID, listID uint) error {
	var list model.List
	err := tx.Clauses(clause.Locking{Strength: "UPDATE"}).
		Select("id").Where("user_id = ? AND id = ?", userID, listID).First(&list).Error
	if errors.Is(err, gorm.ErrRecordNotFound) {
		return errTaskHierarchyConflict
	}
	return err
}

func validateHierarchyParent(tx *gorm.DB, task model.Task, parentID *uint) error {
	if err := validateHierarchyList(tx, task.UserID, task.ListID); err != nil {
		return err
	}
	var children int64
	if task.ID != 0 {
		if err := tx.Model(&model.Task{}).
			Where("user_id = ? AND parent_task_id = ?", task.UserID, task.ID).
			Count(&children).Error; err != nil {
			return err
		}
	}
	if hierarchyRepeatEnabled(task.RepeatType) && (parentID != nil || children > 0) {
		return errTaskHierarchyConflict
	}
	if parentID == nil {
		return nil
	}
	if *parentID == 0 || *parentID == task.ID || children > 0 {
		return errTaskHierarchyConflict
	}
	parent, err := loadHierarchyTask(tx, task.UserID, *parentID)
	if errors.Is(err, gorm.ErrRecordNotFound) {
		return errTaskHierarchyConflict
	}
	if err != nil {
		return err
	}
	if parent.ParentTaskID != nil || parent.ListID != task.ListID ||
		hierarchyRepeatEnabled(parent.RepeatType) {
		return errTaskHierarchyConflict
	}
	return nil
}

// Allocate from the original subtask sequence, not the independent Task ID
// namespace. A detached or deleted Task retains its alias permanently.
// During cutover the sequence high-water mark must include old explicit IDs.
func allocateHierarchyLegacyID(tx *gorm.DB) (uint, error) {
	for attempts := 0; attempts < 32; attempts++ {
		var id uint
		if err := tx.Raw("SELECT nextval(pg_get_serial_sequence('subtasks', 'id'))").Scan(&id).Error; err != nil {
			return 0, err
		}
		var count int64
		if err := tx.Unscoped().Model(&model.Task{}).
			Where("legacy_subtask_id = ?", id).Count(&count).Error; err != nil {
			return 0, err
		}
		var oldCount int64
		if err := tx.Model(&model.Subtask{}).Where("id = ?", id).Count(&oldCount).Error; err != nil {
			return 0, err
		}
		if id != 0 && count == 0 && oldCount == 0 {
			return id, nil
		}
	}
	return 0, fmt.Errorf("legacy task identity allocation exhausted")
}

func createHierarchyTask(tx *gorm.DB, task *model.Task, parentID *uint) error {
	if err := validateHierarchyParent(tx, *task, parentID); err != nil {
		return err
	}
	task.ParentTaskID = parentID
	task.LegacySubtaskID = nil
	if parentID != nil {
		alias, err := allocateHierarchyLegacyID(tx)
		if err != nil {
			return err
		}
		task.LegacySubtaskID = &alias
	}
	return tx.Omit("List", "Tags").Create(task).Error
}

func sameHierarchyParent(a, b *uint) bool {
	return (a == nil && b == nil) || (a != nil && b != nil && *a == *b)
}

// Updates may contain ordinary Task fields, but the hierarchy identity is
// resolved only from the explicit parent argument. All relation changes use
// a compare-and-set expectation to reject stale clients.
func updateHierarchyTask(tx *gorm.DB, userID, id uint, updates map[string]interface{}, parentProvided bool, parentID, expectedParentID *uint) (model.Task, error) {
	task, err := loadHierarchyTask(tx, userID, id)
	if err != nil {
		return task, err
	}
	if parentProvided && !sameHierarchyParent(task.ParentTaskID, expectedParentID) {
		return task, errTaskHierarchyConflict
	}
	if task.IsCancelled {
		_, completionChanged := updates["is_completed"]
		_, completionTimeChanged := updates["completed_at"]
		if completionChanged || completionTimeChanged {
			return task, errTaskHierarchyConflict
		}
	}
	next := task
	if listID, ok := updates["list_id"].(uint); ok {
		next.ListID = listID
	}
	if repeat, ok := updates["repeat_type"].(string); ok {
		next.RepeatType = repeat
	}
	if parentProvided {
		next.ParentTaskID = parentID
	}
	if err := validateHierarchyParent(tx, next, next.ParentTaskID); err != nil {
		return task, err
	}
	if parentProvided && !sameHierarchyParent(task.ParentTaskID, parentID) {
		updates["parent_task_id"] = parentID
		if parentID != nil {
			if _, explicit := updates["sort_order"]; !explicit {
				var rank int
				if err := tx.Model(&model.Task{}).
					Where("user_id = ? AND parent_task_id = ?", userID, *parentID).
					Select("COALESCE(MAX(sort_order), -1)").Scan(&rank).Error; err != nil { return task, err }
				updates["sort_order"] = rank + 1
			}
		}
		if parentID != nil && task.LegacySubtaskID == nil {
			alias, err := allocateHierarchyLegacyID(tx)
			if err != nil {
				return task, err
			}
			updates["legacy_subtask_id"] = alias
		}
	}
	if next.ListID != task.ListID {
		// Every live child is moved with its parent; no completion state or
		// BehaviorEvent is changed by this bulk metadata update.
		if err := tx.Model(&model.Task{}).
			Where("user_id = ? AND parent_task_id = ?", userID, id).
			Update("list_id", next.ListID).Error; err != nil {
			return task, err
		}
	}
	if len(updates) > 0 {
		query := tx.Model(&task).Where("user_id = ?", userID)
		_, completionChanged := updates["is_completed"]
		_, completionTimeChanged := updates["completed_at"]
		if completionChanged || completionTimeChanged {
			query = query.Where("is_cancelled = false")
		}
		result := query.Updates(updates)
		if result.Error != nil {
			return task, result.Error
		}
		if result.RowsAffected != 1 {
			return task, errTaskHierarchyConflict
		}
	}
	return loadHierarchyTask(tx, userID, id)
}

// Validate the complete original membership under the same per-account
// transaction lock used by all hierarchy mutations.
func validateRootGroup(tx *gorm.DB, userID, id, listID uint, expected []uint) error {
	root, err := loadHierarchyTask(tx, userID, id)
	if err != nil { return err }
	if root.ParentTaskID != nil || root.ListID != listID ||
		hierarchyRepeatEnabled(root.RepeatType) || len(expected) == 0 {
		return errTaskHierarchyConflict
	}
	var children []model.Task
	if err := tx.Clauses(clause.Locking{Strength: "UPDATE"}).
		Where("user_id = ? AND parent_task_id = ?", userID, id).
		Find(&children).Error; err != nil { return err }
	if len(children) != len(expected) { return errTaskHierarchyConflict }
	ids := make(map[uint]bool, len(expected))
	for _, childID := range expected {
		if childID == 0 || ids[childID] { return errTaskHierarchyConflict }
		ids[childID] = true
	}
	for _, child := range children {
		if !ids[child.ID] || child.ListID != listID || hierarchyRepeatEnabled(child.RepeatType) {
			return errTaskHierarchyConflict
		}
	}
	return nil
}

func deleteHierarchyTask(tx *gorm.DB, userID, id uint) error {
	task, err := loadHierarchyTask(tx, userID, id)
	if err != nil {
		return err
	}
	if err := tx.Model(&model.Task{}).
		Where("user_id = ? AND parent_task_id = ?", userID, task.ID).
		Update("parent_task_id", nil).Error; err != nil {
		return err
	}
	// Only this Task is deleted; detached children keep their history and alias.
	return tx.Where("user_id = ? AND id = ?", userID, task.ID).Delete(&model.Task{}).Error
}

func hierarchyLegacyRows(db *gorm.DB, userID, parentID uint) ([]model.Subtask, error) {
	var children []model.Task
	if err := db.Where("user_id = ? AND parent_task_id = ?", userID, parentID).
		Order("sort_order ASC, created_at ASC, id ASC").Find(&children).Error; err != nil {
		return nil, err
	}
	rows := make([]model.Subtask, 0, len(children))
	for _, child := range children {
		view, ok := child.LegacySubtaskView(userID, parentID)
		if !ok {
			return nil, fmt.Errorf("missing legacy identity for hierarchy child")
		}
		rows = append(rows, view)
	}
	return rows, nil
}

func replaceHierarchyTaskTags(tx *gorm.DB, taskID uint, tagIDs []uint) error {
	if err := tx.Where("task_id = ?", taskID).Delete(&model.TaskTag{}).Error; err != nil {
		return err
	}
	for _, id := range tagIDs {
		if err := tx.Clauses(clause.OnConflict{DoNothing: true}).
			Create(&model.TaskTag{TaskID: taskID, TagID: id}).Error; err != nil {
			return err
		}
	}
	return nil
}

func writeHierarchyError(c *gin.Context, err error) {
	switch {
	case errors.Is(err, gorm.ErrRecordNotFound):
		c.JSON(http.StatusNotFound, gin.H{"error": "任务不存在"})
	case errors.Is(err, errTaskHierarchyConflict):
		c.JSON(http.StatusConflict, gin.H{"error": "父子任务关系不合法或已变化，请刷新后重试"})
	default:
		c.JSON(http.StatusInternalServerError, gin.H{"error": "任务保存失败"})
	}
}

type taskHierarchyResponse struct {
	model.Task
	ParentTaskID *uint `json:"parent_task_id"`
}

func (h *TaskHandler) writeTaskJSON(c *gin.Context, status int, task model.Task) {
	if h.hierarchyEnabled {
		c.JSON(status, taskHierarchyResponse{Task: task, ParentTaskID: task.ParentTaskID})
		return
	}
	c.JSON(status, task)
}

func (h *TaskHandler) taskListResponse(tasks []model.Task) interface{} {
	if h.hierarchyEnabled {
		rows := make([]taskHierarchyResponse, 0, len(tasks))
		for _, task := range tasks {
			rows = append(rows, taskHierarchyResponse{Task: task, ParentTaskID: task.ParentTaskID})
		}
		return rows
	}
	return tasks
}

func (h *TaskHandler) writeTaskListJSON(c *gin.Context, tasks []model.Task) {
	c.JSON(http.StatusOK, h.taskListResponse(tasks))
}

func loadLegacyHierarchyChild(tx *gorm.DB, userID, parentID, alias uint) (model.Task, error) {
	if _, err := loadHierarchyTask(tx, userID, parentID); err != nil {
		return model.Task{}, err
	}
	var child model.Task
	err := tx.Clauses(clause.Locking{Strength: "UPDATE"}).
		Where("user_id = ? AND parent_task_id = ? AND legacy_subtask_id = ?", userID, parentID, alias).
		First(&child).Error
	return child, err
}

func createLegacyHierarchyChild(db *gorm.DB, userID uint, source model.Subtask) (model.Subtask, error) {
	var view model.Subtask
	err := withTaskHierarchyTx(db, userID, func(tx *gorm.DB) error {
		parent, err := loadHierarchyTask(tx, userID, source.TaskID)
		if err != nil {
			return err
		}
		child := model.Task{UserID: userID, ListID: parent.ListID, Title: source.Title, SortOrder: source.SortOrder}
		if err := createHierarchyTask(tx, &child, &parent.ID); err != nil {
			return err
		}
		if source.IsCompleted {
			handler := TaskHandler{DB: tx}
			if err := handler.applyTaskCompletion(tx, &child, userID, false, true, time.Now().UTC().Truncate(time.Microsecond), errTaskHierarchyConflict); err != nil {
				return err
			}
		}
		var ok bool
		view, ok = child.LegacySubtaskView(userID, parent.ID)
		if !ok {
			return errTaskHierarchyConflict
		}
		return nil
	})
	return view, err
}

func mutateLegacyHierarchyChild(db *gorm.DB, userID, parentID, alias uint, update func(model.Subtask) map[string]interface{}) (model.Subtask, error) {
	var view model.Subtask
	err := withTaskHierarchyTx(db, userID, func(tx *gorm.DB) error {
		child, err := loadLegacyHierarchyChild(tx, userID, parentID, alias)
		if err != nil {
			return err
		}
		before, ok := child.LegacySubtaskView(userID, parentID)
		if !ok {
			return errTaskHierarchyConflict
		}
		fields := update(before)
		desired, completionProvided := fields["is_completed"].(bool)
		delete(fields, "is_completed")
		child, err = updateHierarchyTask(tx, userID, child.ID, fields, false, nil, nil)
		if err != nil {
			return err
		}
		if completionProvided && child.IsCancelled {
			return errTaskHierarchyConflict
		}
		if completionProvided && desired != child.IsCompleted {
			handler := TaskHandler{DB: tx}
			if err := handler.applyTaskCompletion(tx, &child, userID, child.IsCompleted, desired, time.Now().UTC().Truncate(time.Microsecond), errTaskHierarchyConflict); err != nil {
				return err
			}
		}
		view, ok = child.LegacySubtaskView(userID, parentID)
		if !ok {
			return errTaskHierarchyConflict
		}
		return nil
	})
	return view, err
}
