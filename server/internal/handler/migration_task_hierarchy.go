package handler

import (
	"fmt"
	"time"

	"gorm.io/gorm"

	"slowlight/internal/model"
)

type migrationTaskHierarchy struct {
	Version int `json:"version"`
	Links []migrationTaskHierarchyLink `json:"links"`
}

type migrationTaskHierarchyLink struct {
	TaskID uint `json:"task_id"`
	ParentTaskID *uint `json:"parent_task_id"`
	LegacySubtaskID *uint `json:"legacy_subtask_id"`
}

func (h *migrationTaskHierarchy) validate(snapshot MigrationSnapshot) error {
	if h == nil { return nil }
	if h.Version != 1 || len(h.Links) == 0 { return fmt.Errorf("unsupported task hierarchy version") }
	tasks := map[uint]MigrationTask{}
	for _, task := range snapshot.Tasks {
		if task.LocalID == 0 || tasks[task.LocalID].LocalID != 0 { return errTaskHierarchyConflict }
		tasks[task.LocalID] = task
	}
	links := map[uint]migrationTaskHierarchyLink{}
	aliases := map[uint]bool{}
	for _, subtask := range snapshot.Subtasks {
		if subtask.LocalID == 0 || aliases[subtask.LocalID] { return errTaskHierarchyConflict }
		aliases[subtask.LocalID] = true
	}
	for _, link := range h.Links {
		task, ok := tasks[link.TaskID]
		if !ok || links[link.TaskID].TaskID != 0 || (link.ParentTaskID == nil && link.LegacySubtaskID == nil) {
			return errTaskHierarchyConflict
		}
		if link.ParentTaskID != nil {
			parent, ok := tasks[*link.ParentTaskID]
			if !ok || parent.LocalID == task.LocalID || parent.ListID != task.ListID ||
				hierarchyRepeatEnabled(task.RepeatType) || hierarchyRepeatEnabled(parent.RepeatType) {
				return errTaskHierarchyConflict
			}
		}
		if link.LegacySubtaskID != nil {
			if *link.LegacySubtaskID == 0 || aliases[*link.LegacySubtaskID] { return errTaskHierarchyConflict }
			aliases[*link.LegacySubtaskID] = true
		}
		links[link.TaskID] = link
	}
	for _, link := range h.Links {
		if link.ParentTaskID != nil && links[*link.ParentTaskID].ParentTaskID != nil {
			return errTaskHierarchyConflict
		}
	}
	for _, subtask := range snapshot.Subtasks {
		if links[subtask.TaskID].ParentTaskID != nil { return errTaskHierarchyConflict }
	}
	return nil
}

func applyMigrationTaskTimes(task *model.Task, created, updated string) error {
	for _, field := range []struct{ raw string; target *time.Time }{
		{created, &task.CreatedAt}, {updated, &task.UpdatedAt},
	} {
		if field.raw == "" { continue }
		value, err := time.Parse(time.RFC3339Nano, field.raw)
		if err != nil { return fmt.Errorf("迁移任务历史时间无效") }
		*field.target = value
	}
	return nil
}

// The import transaction creates all Task identities first (including forward
// references), then resolves relations and legacy aliases in the target DB.
func importTaskHierarchy(tx *gorm.DB, userID uint, snapshot MigrationSnapshot,
	taskIDs, hierarchyAliasIDs map[uint]uint) error {
	for _, link := range snapshot.TaskHierarchy.Links {
		id := taskIDs[link.TaskID]
		if id == 0 { return errTaskHierarchyConflict }
		task, err := loadHierarchyTask(tx, userID, id)
		if err != nil { return err }
		var parent *uint
		if link.ParentTaskID != nil {
			mapped := taskIDs[*link.ParentTaskID]
			if mapped == 0 { return errTaskHierarchyConflict }
			parent = &mapped
			if err := validateHierarchyParent(tx, task, parent); err != nil { return err }
		}
		alias, err := allocateHierarchyLegacyID(tx)
		if err != nil { return err }
		result := tx.Model(&model.Task{}).Where("user_id = ? AND id = ?", userID, id).
			UpdateColumns(map[string]interface{}{"parent_task_id": parent, "legacy_subtask_id": alias})
		if result.Error != nil { return result.Error }
		if result.RowsAffected != 1 { return errTaskHierarchyConflict }
		if link.LegacySubtaskID != nil { hierarchyAliasIDs[*link.LegacySubtaskID] = alias }
	}
	for _, item := range snapshot.Tasks {
		if item.RelatedQuestID == nil { continue }
		id, related := taskIDs[item.LocalID], taskIDs[*item.RelatedQuestID]
		if id == 0 || related == 0 { return errTaskHierarchyConflict }
		if err := tx.Model(&model.Task{}).Where("user_id = ? AND id = ?", userID, id).
			UpdateColumn("related_quest_id", related).Error; err != nil { return err }
	}
	return nil
}
