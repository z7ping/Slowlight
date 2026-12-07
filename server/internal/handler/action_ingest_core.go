package handler

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"strings"
	"time"
	"unicode/utf8"

	"gorm.io/gorm"
	"gorm.io/gorm/clause"

	"slowlight/internal/model"
)

type actionCreateDraft struct {
	Kind string
	ExternalID string
	Body json.RawMessage
	ExpectedSourceRevision *int
}

type actionCreateResult struct {
	Status string
	Key model.ActionExternalKey
	Task *model.Task // internal post-commit effect snapshot; never a receipt field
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
	GoalPeriod string `json:"goal_period"`
	GoalMetric string `json:"goal_metric"`
	GoalValue int `json:"goal_value"`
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
	if input.GoalPeriod == "" { input.GoalPeriod = "none" }
	if input.GoalMetric == "" { input.GoalMetric = "events" }
	payload := map[string]interface{}{
		"goal_period":input.GoalPeriod,"goal_metric":input.GoalMetric,"goal_value":input.GoalValue,
		"name": input.Name, "record_type": input.RecordType, "record_unit": input.RecordUnit,
		"frequency": "custom", "schedule_rule": rule, "duration_min": input.DurationMin,
		"specific_time": input.SpecificTime, "allow_multiple_per_day": input.AllowMultiplePerDay,
	}
	habit, err := NewHabitHandler(tx).buildHabitForCreate(userID, payload)
	if err != nil { return model.Habit{}, errRecordInput }
	return habit, nil
}

// Staged create/replay/CAS. Storage is installed, but the public endpoint
// remains disabled until authorization and the remaining lifecycle gates.
func createExternalAction(db *gorm.DB, userID, sourceID uint, input actionCreateDraft, hierarchyEnabled bool, guard recordSourceGuard) (actionCreateResult, error) {
	var result actionCreateResult
	if sourceID == 0 || !validExternalRecordID(input.ExternalID) ||
		(input.Kind != "task" && input.Kind != "habit") || len(input.Body) > maxRecordWriteBytes ||
		(input.ExpectedSourceRevision != nil && *input.ExpectedSourceRevision < 0) {
		return result, errRecordInput
	}
	// Hash compacted request bytes (including key order), without persisting
	// user content. A changed request requires explicit source CAS and the
	// exact last confirmed target version; replays never overwrite local edits.
	var object map[string]json.RawMessage
	if err := decodeRecordObject(input.Body, &object); err != nil || object == nil { return result, errRecordInput }
	var compact bytes.Buffer
	if err := json.Compact(&compact, input.Body); err != nil { return result, errRecordInput }
	digest := sha256.Sum256(compact.Bytes())
	hash := hex.EncodeToString(digest[:])
	err := recordTransaction(db, userID, func(tx *gorm.DB, _ *time.Location) error {
		if guard != nil { if err := guard(tx); err != nil { return err } }
		source, err := readExternalRecordSource(tx, userID, sourceID)
		if err != nil { return err }
		// Output/summary keys must never be mistaken for new action keys.
		if err := rejectRecordIdentityForAction(tx,userID,sourceID,input.ExternalID);err!=nil{return err}
		var key model.ActionExternalKey
		err = tx.Where("user_id = ? AND source_id = ? AND external_id = ?", userID, sourceID, input.ExternalID).Take(&key).Error
		if err == nil {
			if key.Kind != input.Kind || key.TargetID == 0 || key.SourceRevision < 1 { return errRecordConflict }
			stamp,err:=actionTargetVersion(tx,userID,key)
			if err!=nil{return err}
			if key.RequestHash==hash {
				result=actionCreateResult{Status:"unchanged",Key:key}
				return nil
			}
			if source.DisabledAt!=nil{return errRecordSourceDisabled}
			if input.ExpectedSourceRevision==nil||*input.ExpectedSourceRevision!=key.SourceRevision||
				key.TargetUpdatedAt==nil||!stamp.Equal(*key.TargetUpdatedAt){return errRecordConflict}
			if err:=updateExternalActionTarget(tx,userID,key,input.Body,hierarchyEnabled);err!=nil{return err}
			next,err:=actionTargetVersion(tx,userID,key)
			if err!=nil{return err}
			change:=tx.Model(&model.ActionExternalKey{}).
				Where("user_id = ? AND source_id = ? AND external_id = ? AND source_revision = ?",userID,sourceID,input.ExternalID,key.SourceRevision).
				Updates(map[string]interface{}{"request_hash":hash,"source_revision":key.SourceRevision+1,"target_updated_at":next})
			if change.Error!=nil{return change.Error};if change.RowsAffected!=1{return errRecordConflict}
			if err:=tx.Where("user_id = ? AND source_id = ? AND external_id = ?",userID,sourceID,input.ExternalID).Take(&key).Error;err!=nil{return err}
			result=actionCreateResult{Status:"updated",Key:key}
			return loadActionEffect(tx,userID,&result)
		}
		if !errors.Is(err, gorm.ErrRecordNotFound) { return err }
		if source.DisabledAt != nil { return errRecordSourceDisabled }
		if input.ExpectedSourceRevision!=nil&&*input.ExpectedSourceRevision!=0{return errRecordConflict}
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
		stamp,err:=actionTargetVersion(tx,userID,key)
		if err!=nil{return err};key.TargetUpdatedAt=&stamp
		if err := tx.Create(&key).Error; err != nil { return err }
		result = actionCreateResult{Status: "created", Key: key}
		return loadActionEffect(tx,userID,&result)
	})
	if err != nil { return actionCreateResult{}, err }
	return result, nil
}

// Lock the actual owned target. A missing/soft-deleted target never frees a key.
func actionTargetVersion(tx *gorm.DB,userID uint,key model.ActionExternalKey)(time.Time,error){
 var row struct{UpdatedAt time.Time}
 var target interface{}=&model.Task{}
 if key.Kind=="habit"{target=&model.Habit{}}
 err:=tx.Model(target).Clauses(clause.Locking{Strength:"UPDATE"}).
   Select("updated_at").Where("user_id = ? AND id = ?",userID,key.TargetID).Take(&row).Error
 if errors.Is(err,gorm.ErrRecordNotFound){return time.Time{},errRecordDeleted}
 if err!=nil{return time.Time{},err}
 if row.UpdatedAt.IsZero(){return time.Time{},errRecordConflict}
 return row.UpdatedAt,nil
}

func updateExternalActionTarget(tx *gorm.DB,userID uint,key model.ActionExternalKey,body []byte,hierarchyEnabled bool)error{
 if key.Kind=="task"{
  next,err:=parseActionTask(userID,body);if err!=nil{return err}
  if err:=validateHierarchyList(tx,userID,next.ListID);err!=nil{return err}
  current,err:=loadHierarchyTask(tx,userID,key.TargetID);if err!=nil{return err}
  // Moving a user's hierarchy is not implicit external metadata ownership.
  if current.ListID!=next.ListID{
   var children int64
   if err:=tx.Model(&model.Task{}).Where("user_id = ? AND parent_task_id = ?",userID,current.ID).Count(&children).Error;err!=nil{return err}
   if current.ParentTaskID!=nil||children!=0{return errRecordConflict}
  }
  updates:=map[string]interface{}{"title":next.Title,"description":next.Description,"list_id":next.ListID,
    "due_date":next.DueDate,"due_time":next.DueTime,"priority":next.Priority}
  if hierarchyEnabled{
   _,err=updateHierarchyTask(tx,userID,key.TargetID,updates,false,nil,nil)
   if errors.Is(err,errTaskHierarchyConflict){return errRecordConflict};return err
  }
  change:=tx.Model(&current).Where("user_id = ?",userID).Updates(updates)
  if change.Error!=nil{return change.Error};if change.RowsAffected!=1{return errRecordConflict}
  return nil
 }
 next,err:=parseActionHabit(tx,userID,body);if err!=nil{return err}
 updates:=map[string]interface{}{"name":next.Name,"record_type":next.RecordType,"record_unit":next.RecordUnit,
   "schedule_rule":next.ScheduleRule,"duration_min":next.DurationMin,"specific_time":next.SpecificTime,
   "allow_multiple_per_day":next.AllowMultiplePerDay,"goal_period":next.GoalPeriod,
   "goal_metric":next.GoalMetric,"goal_value":next.GoalValue}
 err=persistHabitUpdate(tx,userID,key.TargetID,updates)
 if errors.Is(err,errHabitRecordContractUsed)||errors.Is(err,errHabitAnchorAfterHistory){return errRecordConflict}
 return err
}

// A read-only, source-scoped reconciliation primitive for a lost write receipt.
// Do not expose this until the source-bound action permissions are registered.
func readExternalActionGuarded(db *gorm.DB,userID,sourceID uint,externalID string,guard recordSourceGuard)(actionCreateResult,error){
 return readExternalActionKindGuarded(db,userID,sourceID,"",externalID,guard)
}

// The staged adapter supplies an exact kind; never inspect a different kind's
// target (including its deletion status) with a single-kind capability.
func readExternalActionKindGuarded(db *gorm.DB,userID,sourceID uint,kind,externalID string,guard recordSourceGuard)(actionCreateResult,error){
 var result actionCreateResult
 if (kind!=""&&kind!="task"&&kind!="habit")||sourceID==0||!validExternalRecordID(externalID){return result,errRecordInput}
 err:=recordTransaction(db,userID,func(tx *gorm.DB,_ *time.Location)error{
  if guard!=nil{if err:=guard(tx);err!=nil{return err}}
  if _,err:=readExternalRecordSource(tx,userID,sourceID);err!=nil{return err}
  var key model.ActionExternalKey
  if err:=tx.Where("user_id = ? AND source_id = ? AND external_id = ?",userID,sourceID,externalID).Take(&key).Error;err!=nil{return err}
  if kind!=""&&key.Kind!=kind{return gorm.ErrRecordNotFound}
  if (key.Kind!="task"&&key.Kind!="habit")||key.TargetID==0||key.SourceRevision<1{return errRecordConflict}
  if err:=rejectRecordIdentityForAction(tx,userID,sourceID,externalID);err!=nil{return err}
  if _,err:=actionTargetVersion(tx,userID,key);err!=nil{return err}
  result=actionCreateResult{Status:"confirmed",Key:key}
  return nil
 })
 if err!=nil{return actionCreateResult{},err}
 return result,nil
}

// Both writer families serialize on the account row. The legacy record
// tables also retain ownership if an inconsistent restore has lost a key.
func rejectRecordIdentityForAction(tx *gorm.DB,userID,sourceID uint,externalID string)error{
 if _,err:=readExternalRecordKey(tx,userID,sourceID,externalID);err==nil{return errRecordConflict}else if !errors.Is(err,gorm.ErrRecordNotFound){return err}
 for _,table:=range []string{"output_records","summary_records"}{
  var count int64
  if err:=tx.Table(table).Where("user_id = ? AND source_id = ? AND external_id = ?",userID,sourceID,externalID).Count(&count).Error;err!=nil{return err}
  if count!=0{return errRecordConflict}
 }
 return nil
}

func rejectActionIdentityForRecord(tx *gorm.DB,userID,sourceID uint,externalID string)error{
 var count int64
 if err:=tx.Model(&model.ActionExternalKey{}).Where("user_id = ? AND source_id = ? AND external_id = ?",userID,sourceID,externalID).Count(&count).Error;err!=nil{return err}
 if count!=0{return errRecordConflict}
 return nil
}

func loadActionEffect(tx *gorm.DB,userID uint,result *actionCreateResult)error{
 if result.Key.Kind!="task"{return nil}
 var row model.Task
 if err:=tx.Where("user_id = ? AND id = ?",userID,result.Key.TargetID).Take(&row).Error;err!=nil{return err}
 result.Task=&row
 return nil
}

// Called by the future public handler with a root DB, never an existing
// transaction. Dispatch only after the write and identity commit succeeds.
// Replay and failed/unknown writes do not dispatch an additional webhook.
func writeExternalAction(db *gorm.DB,userID,sourceID uint,input actionCreateDraft,hierarchyEnabled bool,guard recordSourceGuard)(actionCreateResult,error){
 result,err:=createExternalAction(db,userID,sourceID,input,hierarchyEnabled,guard)
 if err!=nil{return actionCreateResult{},err}
 if task:=result.Task;task!=nil{
  switch result.Status{
  case "created":
   triggerWebhooks(db,userID,model.EventTaskCreated,map[string]interface{}{"id":task.ID,"title":task.Title,"list_id":task.ListID,"priority":task.Priority})
  case "updated":
   triggerWebhooks(db,userID,model.EventTaskUpdated,map[string]interface{}{"id":task.ID,"title":task.Title,"list_id":task.ListID,"is_completed":task.IsCompleted})
  }
 }
 return result,nil
}
