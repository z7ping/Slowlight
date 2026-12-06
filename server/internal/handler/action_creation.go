package handler

import (
	"errors"
	"strings"

	"gorm.io/gorm"

	"slowlight/internal/model"
)

// Transaction-scoped creation is shared by ordinary handlers and staged
// external ingestion. The caller owns the transaction and post-commit effects.
func persistTaskCreation(tx *gorm.DB, task *model.Task, parentID *uint, hierarchyEnabled bool) error {
	if hierarchyEnabled {
		task.ID = 0
		if err := createHierarchyTask(tx, task, parentID); err != nil {
			return err
		}
	} else {
		if err := tx.Create(task).Error; err != nil {
			return err
		}
	}
	if hierarchyEnabled || len(task.TagIDs) != 0 {
		return replaceHierarchyTaskTags(tx, task.ID, task.TagIDs)
	}
	return nil
}

func (h *HabitHandler) buildHabitForCreate(userID uint, payload map[string]interface{}) (model.Habit, error) {
	name := strings.TrimSpace(habitString(payload, "name", ""))
	if name == "" {
		return model.Habit{}, errors.New("习惯名称不能为空")
	}

	scheduleJSON, scheduleErr := validateHabitSchedule(payload["schedule_rule"])
	if scheduleErr != nil {
		return model.Habit{}, scheduleErr
	}
	recordType := habitString(payload, "record_type", "legacy")
	if !validHabitRecordType(recordType) {
		return model.Habit{}, errors.New("无效的记录类型")
	}
	systemTagID, _ := habitUintPtr(payload, "system_tag_id")
	if systemTagID != nil && !h.ownsSystemTag(userID, *systemTagID) {
		return model.Habit{}, errors.New("观察标签不存在")
	}

	habit := model.Habit{
		UserID:            userID,
		Name:              name,
		Icon:              habitString(payload, "icon", "✅"),
		Color:             habitString(payload, "color", "#52c41a"),
		Frequency:         habitString(payload, "frequency", "daily"),
		ScheduleRule:      scheduleJSON,
		RecordType:        recordType,
		RecordUnit:        habitString(payload, "record_unit", "次"),
		RecordTimeLabel:   habitString(payload, "record_time_label", ""),
        AllowMultiplePerDay: habitBool(payload, "allow_multiple_per_day", false),
        GoalPeriod: habitString(payload, "goal_period", "none"),
        GoalMetric: habitString(payload, "goal_metric", "events"),
        GoalValue: habitInt(payload, "goal_value", 0),
		TargetDays:        habitInt(payload, "target_days", 0),
		PreferredPeriod:   habitString(payload, "preferred_period", ""),
		SystemTagID:       systemTagID,
		GenerateTask:      habitBool(payload, "generate_task", false),
		DurationMin:       habitInt(payload, "duration_min", 0),
		SpecificTime:      habitString(payload, "specific_time", ""),
		ShowCheckinDialog: habitBool(payload, "show_checkin_dialog", false),
		ReminderAt:        habitJSON(payload["reminder_at"], "{}"),
	}
	if err := validateHabitGoal(habit.GoalPeriod, habit.GoalMetric, habit.GoalValue); err != nil {
        return model.Habit{}, err
    }
	return habit, nil
}

func persistHabitCreation(tx *gorm.DB, habit *model.Habit) error {
	if err := tx.Create(habit).Error; err != nil {
		return err
	}
	return recordHabitGoalRevision(tx, *habit)
}
