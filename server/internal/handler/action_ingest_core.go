package handler

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"strings"
	"time"
	"unicode/utf8"

	"gorm.io/gorm"

	"slowlight/internal/model"
)

type actionCreateDraft struct {
	Kind string
	ExternalID string
	Body json.RawMessage
}

type actionCreateResult struct {
	Status string
	Key model.ActionExternalKey
}

// Separate allowlisted DTOs prevent identity, completion, tag and history
// injection. The existing habit parser remains the recurrence authority.
type actionTaskBody struct {
	Title string `json:"title"`
	ListID uint `json:"list_id"`
	Description string `json:"description"`
	DueDate string `json:"due_date"`
	DueTime string `json:"due_time"`
	Priority string `json:"priority"`
}

type actionHabitBody struct {
	Name string `json:"name"`
	RecordType string `json:"record_type"`
	RecordUnit string `json:"record_unit"`
	ScheduleRule json.RawMessage `json:"schedule_rule"`
	DurationMin int `json:"duration_min"`
	SpecificTime string `json:"specific_time"`
	AllowMultiplePerDay bool `json:"allow_multiple_per_day"`
}

func actionClock(value string) bool {
	if len(value) != 5 { return false }
	_, err := time.Parse("15:04", value)
	return err == nil
}

func actionText(value string, maxRunes int) bool {
	return strings.TrimSpace(value) != "" && !strings.ContainsRune(value, 0) && utf8.ValidString(value) && utf8.RuneCountInString(value) <= maxRunes
}

// Parse a new-task request using existing civil-date encoding. This initial
// internal stage intentionally accepts root tasks only and no completion state.
func parseActionTask(userID uint, body []byte) (model.Task, error) {
	var input actionTaskBody
	if err := decodeRecordObject(body, &input); err != nil { return model.Task{}, err }
	if !actionText(input.Title, 500) || input.ListID == 0 || !utf8.ValidString(input.Description) || strings.ContainsRune(input.Description, 0) { return model.Task{}, errRecordInput }
	if input.Priority == "" { input.Priority = "none" }
	switch input.Priority {
	case "none", "low", "medium", "high":
	default: return model.Task{}, errRecordInput
	}
	task := model.Task{UserID: userID, ListID: input.ListID, Title: strings.TrimSpace(input.Title), Description: input.Description, Priority: input.Priority}
	if input.DueDate != "" {
		date, err := time.ParseInLocation("2006-01-02", input.DueDate, model.BeijingLocation())
		if err != nil || date.Format("2006-01-02") != input.DueDate { return model.Task{}, errRecordInput }
		task.DueDate = &model.FlexibleTime{Time: date.UTC(), Valid: true}
	}
	if input.DueTime != "" {
		if task.DueDate == nil || !actionClock(input.DueTime) { return model.Task{}, errRecordInput }
		task.DueTime = &input.DueTime
	}
	return task, nil
}

func parseActionHabit(tx *gorm.DB, userID uint, body []byte) (model.Habit, error) {
	var input actionHabitBody
	if err := decodeRecordObject(body, &input); err != nil { return model.Habit{}, err }
	if !actionText(input.Name, 100) || !actionText(input.RecordUnit, 20) || input.DurationMin < 0 || input.DurationMin > 1440 ||
		(input.SpecificTime != "" && !actionClock(input.SpecificTime)) { return model.Habit{}, errRecordInput }
	if input.RecordType != "check" && input.RecordType != "duration" && input.RecordType != "count" { return model.Habit{}, errRecordInput }
	var rule map[string]interface{}
	if err := decodeRecordObject(input.ScheduleRule, &rule); err != nil || len(rule) == 0 { return model.Habit{}, errRecordInput }
	payload := map[string]interface{}{
		"name": input.Name, "record_type": input.RecordType, "record_unit": input.RecordUnit,
		"frequency": "custom", "schedule_rule": rule, "duration_min": input.DurationMin,
		"specific_time": input.SpecificTime, "allow_multiple_per_day": input.AllowMultiplePerDay,
	}
	habit, err := NewHabitHandler(tx).buildHabitForCreate(userID, payload)
	if err != nil { return model.Habit{}, errRecordInput }
	return habit, nil
}

// Internal staged create/replay only. Deliberately unregistered: an external
// API must additionally dispatch post-commit task webhooks, implement reverse
// collision protection for output/summary, and enforce source-specific scopes.
func createExternalAction(db *gorm.DB, userID, sourceID uint, input actionCreateDraft, hierarchyEnabled bool, guard recordSourceGuard) (actionCreateResult, error) {
	var result actionCreateResult
	if sourceID == 0 || !validExternalRecordID(input.ExternalID) ||
		(input.Kind != "task" && input.Kind != "habit") || len(input.Body) > maxRecordWriteBytes {
		return result, errRecordInput
	}
	// Hash canonical JSON without persisting user content. Changed payloads
	// conflict until the explicit update/CAS implementation is available.
	var object map[string]json.RawMessage
	if err := decodeRecordObject(input.Body, &object); err != nil || object == nil { return result, errRecordInput }
	var canonical interface{}
	if err := json.Unmarshal(input.Body, &canonical); err != nil { return result, errRecordInput }
	encoded, err := json.Marshal(canonical)
	if err != nil { return result, errRecordInput }
	digest := sha256.Sum256(encoded)
	hash := hex.EncodeToString(digest[:])
	err = recordTransaction(db, userID, func(tx *gorm.DB, _ *time.Location) error {
		if guard != nil { if err := guard(tx); err != nil { return err } }
		source, err := readExternalRecordSource(tx, userID, sourceID)
		if err != nil { return err }
		// Output/summary keys must never be mistaken for new action keys.
		if _, err := readExternalRecordKey(tx, userID, sourceID, input.ExternalID); err == nil {
			return errRecordConflict
		} else if !errors.Is(err, gorm.ErrRecordNotFound) { return err }
		var key model.ActionExternalKey
		err = tx.Where("user_id = ? AND source_id = ? AND external_id = ?", userID, sourceID, input.ExternalID).Take(&key).Error
		if err == nil {
			if key.Kind != input.Kind || key.RequestHash != hash || key.TargetID == 0 || key.SourceRevision != 1 { return errRecordConflict }
			var count int64
			var target interface{} = &model.Task{}
			if key.Kind == "habit" { target = &model.Habit{} }
			if err := tx.Model(target).Where("user_id = ? AND id = ?", userID, key.TargetID).Count(&count).Error; err != nil { return err }
			if count != 1 { return errRecordDeleted }
			result = actionCreateResult{Status: "unchanged", Key: key}
			return nil
		}
		if !errors.Is(err, gorm.ErrRecordNotFound) { return err }
		if source.DisabledAt != nil { return errRecordSourceDisabled }
		key = model.ActionExternalKey{UserID: userID, SourceID: sourceID, ExternalID: input.ExternalID, Kind: input.Kind, RequestHash: hash, SourceRevision: 1}
		if input.Kind == "task" {
			task, err := parseActionTask(userID, input.Body)
			if err != nil { return err }
			if err := validateHierarchyList(tx, userID, task.ListID); err != nil { return err }
			if err := persistTaskCreation(tx, &task, nil, hierarchyEnabled); err != nil { return err }
			key.TargetID = task.ID
		} else {
			habit, err := parseActionHabit(tx, userID, input.Body)
			if err != nil { return err }
			if err := persistHabitCreation(tx, &habit); err != nil { return err }
			key.TargetID = habit.ID
		}
		if key.TargetID == 0 { return errRecordConflict }
		if err := tx.Create(&key).Error; err != nil { return err }
		result = actionCreateResult{Status: "created", Key: key}
		return nil
	})
	if err != nil { return actionCreateResult{}, err }
	return result, nil
}
