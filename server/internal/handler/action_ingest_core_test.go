package handler

import (
	"encoding/json"
	"errors"
	"testing"
	"time"

	"gorm.io/gorm"

	"slowlight/internal/model"
)

func TestExternalActionStagedCreateReplay(t *testing.T) {
	db := beginTx(t, setupTestDB(t))
	// Staged only: do not open the storage in production before lifecycle gates.
	if err := db.AutoMigrate(&model.ActionExternalKey{}); err != nil { t.Fatal(err) }
	user, other := createTestUser(t, db), createTestUser(t, db)
	list := createTestList(t, db, user.ID, "action list")
	source, err := saveRecordSource(db, user.ID, 0, 0, "action source", false)
	if err != nil { t.Fatal(err) }
	body, err := json.Marshal(actionTaskBody{Title: "action", ListID: list.ID, Priority: "none"})
	if err != nil { t.Fatal(err) }
	input := actionCreateDraft{Kind: "task", ExternalID: "task-1", Body: body}
	first, err := createExternalAction(db, user.ID, source.ID, input, false, nil)
	if err != nil || first.Status != "created" || first.Key.TargetID == 0 { t.Fatalf("create: %+v %v", first, err) }
	if err := db.Model(&model.Task{}).Where("id = ?", first.Key.TargetID).Update("title", "local edit").Error; err != nil { t.Fatal(err) }
	replay, err := createExternalAction(db, user.ID, source.ID, input, false, nil)
	if err != nil || replay.Status != "unchanged" || replay.Key.TargetID != first.Key.TargetID { t.Fatalf("replay: %+v %v", replay, err) }
	var row model.Task
	if err := db.First(&row, first.Key.TargetID).Error; err != nil || row.Title != "local edit" { t.Fatalf("local edit lost: %v", err) }
	changed := input
	changed.Body, _ = json.Marshal(actionTaskBody{Title: "different", ListID: list.ID})
	if _, err := createExternalAction(db, user.ID, source.ID, changed, false, nil); !errors.Is(err, errRecordConflict) { t.Fatalf("changed replay: %v", err) }
	if _, err := createExternalAction(db, other.ID, source.ID, input, false, nil); err == nil { t.Fatal("cross-account source accepted") }
	if err := db.Delete(&row).Error; err != nil { t.Fatal(err) }
	if _, err := createExternalAction(db, user.ID, source.ID, input, false, nil); !errors.Is(err, errRecordDeleted) { t.Fatalf("deleted target replay: %v", err) }

	habitBody := json.RawMessage(`{"name":"reading","record_type":"duration","record_unit":"分钟","schedule_rule":{"version":1,"kind":"interval","unit":"day","every":1,"anchor_date":"2026-12-06","anchor_time":"20:00","reminder_mode":"off","reminder_time":"20:00"}}`)
	habitInput := actionCreateDraft{Kind: "habit", ExternalID: "habit-1", Body: habitBody}
	habit, err := createExternalAction(db, user.ID, source.ID, habitInput, false, nil)
	if err != nil || habit.Status != "created" { t.Fatalf("habit: %+v %v", habit, err) }
	if replay, err := createExternalAction(db, user.ID, source.ID, habitInput, false, nil); err != nil || replay.Key.TargetID != habit.Key.TargetID || replay.Status != "unchanged" { t.Fatalf("habit replay: %+v %v", replay, err) }
	var revisions, logs int64
	if err := db.Model(&model.HabitGoalRevision{}).Where("habit_id = ?", habit.Key.TargetID).Count(&revisions).Error; err != nil || revisions != 1 { t.Fatalf("goal revisions: %d %v", revisions, err) }
	if err := db.Model(&model.HabitLog{}).Where("habit_id = ?", habit.Key.TargetID).Count(&logs).Error; err != nil || logs != 0 { t.Fatalf("fabricated logs: %d %v", logs, err) }
	cross := habitInput
	cross.ExternalID = input.ExternalID
	if _, err := createExternalAction(db, user.ID, source.ID, cross, false, nil); !errors.Is(err, errRecordConflict) { t.Fatalf("cross-kind key: %v", err) }
	guard := func(*gorm.DB) error { return errRecordSourceForbidden }
	if _, err := createExternalAction(db, user.ID, source.ID, habitInput, false, guard); !errors.Is(err, errRecordSourceForbidden) { t.Fatalf("guard bypass: %v", err) }
}

func TestActionTaskRejectsCompletionInjection(t *testing.T) {
	if _, err := parseActionTask(1, []byte(`{"title":"x","list_id":1,"is_completed":true}`)); err == nil { t.Fatal("completion injected") }
	if _, err := parseActionTask(1, []byte(`{"title":"x","list_id":1,"due_time":"09:00"}`)); err == nil { t.Fatal("time without date") }
}

func TestExternalActionStagedConditionalUpdate(t *testing.T) {
 db:=beginTx(t,setupTestDB(t))
 if err:=db.AutoMigrate(&model.ActionExternalKey{});err!=nil{t.Fatal(err)}
 user:=createTestUser(t,db);list:=createTestList(t,db,user.ID,"cas list")
 source,err:=saveRecordSource(db,user.ID,0,0,"cas source",false);if err!=nil{t.Fatal(err)}
 input:=actionCreateDraft{Kind:"task",ExternalID:"cas-task"}
 input.Body,_=json.Marshal(actionTaskBody{Title:"first",ListID:list.ID})
 first,err:=createExternalAction(db,user.ID,source.ID,input,false,nil)
 if err!=nil||first.Key.TargetUpdatedAt==nil{t.Fatalf("create: %+v %v",first,err)}
 input.Body,_=json.Marshal(actionTaskBody{Title:"second",ListID:list.ID})
 one:=1;input.ExpectedSourceRevision=&one
 updated,err:=createExternalAction(db,user.ID,source.ID,input,false,nil)
 if err!=nil||updated.Status!="updated"||updated.Key.SourceRevision!=2||updated.Key.TargetID!=first.Key.TargetID{t.Fatalf("CAS: %+v %v",updated,err)}
 replay,err:=createExternalAction(db,user.ID,source.ID,input,false,nil)
 if err!=nil||replay.Status!="unchanged"||replay.Key.SourceRevision!=2{t.Fatalf("replay: %+v %v",replay,err)}
 if err:=db.Model(&model.Task{}).Where("id = ?",first.Key.TargetID).Updates(map[string]interface{}{"title":"manual edit","updated_at":updated.Key.TargetUpdatedAt.Add(time.Second)}).Error;err!=nil{t.Fatal(err)}
 input.Body,_=json.Marshal(actionTaskBody{Title:"third",ListID:list.ID})
 two:=2;input.ExpectedSourceRevision=&two
 if _,err:=createExternalAction(db,user.ID,source.ID,input,false,nil);!errors.Is(err,errRecordConflict){t.Fatalf("local edit CAS: %v",err)}
 var task model.Task
 if err:=db.First(&task,first.Key.TargetID).Error;err!=nil||task.Title!="manual edit"{t.Fatal("manual edit overwritten")}
}

func TestExternalActionStagedHabitCASAndLookup(t *testing.T){
 db:=beginTx(t,setupTestDB(t))
 if err:=db.AutoMigrate(&model.ActionExternalKey{});err!=nil{t.Fatal(err)}
 user,other:=createTestUser(t,db),createTestUser(t,db)
 source,err:=saveRecordSource(db,user.ID,0,0,"habit cas source",false);if err!=nil{t.Fatal(err)}
 input:=actionCreateDraft{Kind:"habit",ExternalID:"habit-cas",Body:json.RawMessage(`{"name":"reading","record_type":"duration","record_unit":"分钟","schedule_rule":{"version":1,"kind":"interval","unit":"day","every":1,"anchor_date":"2026-12-06","anchor_time":"20:00","reminder_mode":"off","reminder_time":"20:00"}}`)}
 first,err:=createExternalAction(db,user.ID,source.ID,input,false,nil);if err!=nil{t.Fatal(err)}
 // Same V3 schedule, new goal. Normal update logic creates exactly one new version.
 var payload map[string]interface{}
 if err:=json.Unmarshal(input.Body,&payload);err!=nil{t.Fatal(err)}
 payload["goal_period"]="day";payload["goal_metric"]="events";payload["goal_value"]=2
 input.Body,_=json.Marshal(payload);one:=1;input.ExpectedSourceRevision=&one
 updated,err:=createExternalAction(db,user.ID,source.ID,input,false,nil)
 if err!=nil||updated.Status!="updated"||updated.Key.SourceRevision!=2{t.Fatalf("habit CAS: %+v %v",updated,err)}
 confirmed,err:=readExternalActionGuarded(db,user.ID,source.ID,input.ExternalID,nil)
 if err!=nil||confirmed.Key.TargetID!=first.Key.TargetID||confirmed.Key.SourceRevision!=2{t.Fatalf("lookup: %+v %v",confirmed,err)}
 if _,err:=readExternalActionGuarded(db,other.ID,source.ID,input.ExternalID,nil);err==nil{t.Fatal("cross-account lookup accepted")}
 if _,err:=readExternalActionGuarded(db,user.ID,source.ID,input.ExternalID,func(*gorm.DB)error{return errRecordSourceForbidden});!errors.Is(err,errRecordSourceForbidden){t.Fatalf("guard: %v",err)}
 var revisions,logs int64
 if err:=db.Model(&model.HabitGoalRevision{}).Where("habit_id = ?",first.Key.TargetID).Count(&revisions).Error;err!=nil||revisions!=2{t.Fatalf("revisions: %d %v",revisions,err)}
 if err:=db.Model(&model.HabitLog{}).Where("habit_id = ?",first.Key.TargetID).Count(&logs).Error;err!=nil||logs!=0{t.Fatalf("fabricated logs: %d %v",logs,err)}
}
