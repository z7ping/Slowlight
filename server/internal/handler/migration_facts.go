package handler

import (
 "bytes"
 "encoding/json"
 "fmt"
 "strings"
 "time"

 "gorm.io/gorm"
 "slowlight/internal/model"
)

type migrationBehaviorEvent struct {
 ID uint `json:"id"`
 EventType string `json:"event_type"`
 EntityType string `json:"entity_type"`
 EntityID uint `json:"entity_id"`
 SystemTagID *uint `json:"system_tag_id"`
 DurationMin int `json:"duration_min"`
 OccurredAt time.Time `json:"occurred_at"`
 Metadata string `json:"metadata"`
 IsDeleted bool `json:"is_deleted"`
 CreatedAt time.Time `json:"created_at"`
}
type migrationOccurrenceException struct {
 HabitID uint `json:"habit_id"`
 Key string `json:"occurrence_key"`
 Date string `json:"date"`
 PlannedTime string `json:"planned_time"`
 Cancelled bool `json:"cancelled"`
 Revision int `json:"revision"`
}
type migrationFactDomain struct {
 Version int `json:"version"`
 Events []migrationBehaviorEvent `json:"behavior_events"`
 Exceptions []migrationOccurrenceException `json:"habit_occurrence_cancellations"`
}
func(d *migrationFactDomain) UnmarshalJSON(data []byte)error{
 type wire migrationFactDomain
 var v wire
 dec:=json.NewDecoder(bytes.NewReader(data));dec.DisallowUnknownFields()
 if err:=dec.Decode(&v);err!=nil{return err}
 if v.Version!=1||v.Events==nil||v.Exceptions==nil{return errMigrationIncomplete}
 *d=migrationFactDomain(v);return nil
}
func(d *migrationFactDomain) counts()map[string]int{
 if d==nil{return nil}
 return map[string]int{"behavior_events":len(d.Events),"habit_occurrence_cancellations":len(d.Exceptions)}
}
func validMigrationTime(t *time.Time)bool{return t!=nil&&!t.IsZero()}
func(e migrationOccurrenceException) key()string{return fmt.Sprintf("%d:%s",e.HabitID,e.Key)}
func(e migrationOccurrenceException) valid()bool{
 if e.HabitID==0||e.Revision<1{return false}
 if _,ok:=readOccurrenceDate(e.Date,time.UTC);!ok{return false}
 if e.PlannedTime!=""&&!actionClock(e.PlannedTime){return false}
 if e.Key=="day:"+e.Date{return true}
 if !strings.HasPrefix(e.Key,"slot:"){return false}
 slot,err:=time.Parse("20060102T150405Z",strings.TrimPrefix(e.Key,"slot:"))
 return err==nil&&e.Key=="slot:"+slot.UTC().Format("20060102T150405Z")&&e.PlannedTime!=""
}

// Legacy local triggers store date and the original log creation timestamp.
// Only an exact source log is accepted, never a guess among same-day records.
func migrationEventLog(e migrationBehaviorEvent,logs []MigrationLog)(uint,map[string]json.RawMessage,error){
 var meta map[string]json.RawMessage
 if json.Unmarshal([]byte(e.Metadata),&meta)!=nil||meta==nil{return 0,nil,errMigrationIncomplete}
 if e.EventType!="habit_checked"{return 0,meta,nil}
 var date string
 for _,key:=range []string{"date","habit_date"}{
  if raw,ok:=meta[key];ok{
   var v string
   if json.Unmarshal(raw,&v)!=nil||v==""||(date!=""&&v!=date){return 0,nil,errMigrationIncomplete}
   date=v
  }
 }
 if _,ok:=readOccurrenceDate(date,time.UTC);!ok{return 0,nil,errMigrationIncomplete}
 var explicit uint
 if raw,ok:=meta["habit_log_id"];ok{
  if json.Unmarshal(raw,&explicit)!=nil||explicit==0{return 0,nil,errMigrationIncomplete}
 }
 var matching []MigrationLog
 for _,log:=range logs{
  if log.HabitID!=e.EntityID||log.Date!=date{continue}
  if explicit!=0{
   if log.LocalID==explicit{matching=append(matching,log)}
  }else if validMigrationTime(log.CreatedAt)&&log.CreatedAt.Equal(e.CreatedAt){
   matching=append(matching,log)
  }
 }
 if len(matching)!=1{return 0,nil,errMigrationIncomplete}
 meta["habit_date"],_=json.Marshal(date)
 return matching[0].LocalID,meta,nil
}
func(d *migrationFactDomain) validate(s MigrationSnapshot)error{
 if d==nil{return nil}
 if s.SourceID==""{return errMigrationIncomplete}
 habits:=map[uint]bool{};tasks:=map[uint]MigrationTask{};sessions:=map[uint]MigrationSession{};system:=map[uint]bool{}
 for _,r:=range s.SystemTags{
  if !model.IsValidDimensionKey(r.DimensionKey){return errMigrationIncomplete}
  system[r.LocalID]=true
 }
 for _,r:=range s.Habits{
  if !validMigrationTime(r.CreatedAt)||!validMigrationTime(r.UpdatedAt){return errMigrationIncomplete}
  habits[r.LocalID]=true
 }
 for _,r:=range s.Tasks{
  var task model.Task
  if r.CreatedAt==""||r.UpdatedAt==""||applyMigrationTaskTimes(&task,r.CreatedAt,r.UpdatedAt)!=nil{return errMigrationIncomplete}
  tasks[r.LocalID]=r
 }
 for _,r:=range s.HabitLogs{
  if !validMigrationTime(r.CreatedAt)||(r.ClientKey!=nil&&(len(*r.ClientKey)==0||len(*r.ClientKey)>64)){return errMigrationIncomplete}
 }
 for _,r:=range s.Sessions{
  if !validMigrationTime(r.CreatedAt)||r.EndedAt==""||r.PausedAt!=nil||
    r.TargetMinutes<0||r.PausedDurationSec<0||r.DurationSec<0||r.Revision<0||
    (r.NaturallyCompleted&&r.SessionType!="work"){return errMigrationIncomplete}
  sessions[r.LocalID]=r
 }
 seen:=map[uint]bool{};usedLogs:=map[uint]bool{};usedEntities:=map[string]bool{}
 for _,e:=range d.Events{
  if e.ID==0||seen[e.ID]||e.EntityID==0||e.CreatedAt.IsZero()||e.OccurredAt.IsZero()||e.DurationMin<0||
    (e.SystemTagID!=nil&&!system[*e.SystemTagID]){return errMigrationIncomplete}
  seen[e.ID]=true
  switch e.EventType{
  case "habit_checked":
   if e.EntityType!="habit"||!habits[e.EntityID]{return errMigrationIncomplete}
  case "task_completed":
   t,ok:=tasks[e.EntityID]
   if e.EntityType!="task"||!ok||(!e.IsDeleted&&(!t.IsCompleted||t.IsCancelled)){return errMigrationIncomplete}
  case "session_ended":
   session,ok:=sessions[e.EntityID]
   if e.EntityType!="session"||!ok||session.SessionType!="work"{return errMigrationIncomplete}
  default:return errMigrationIncomplete
  }
  log,_,err:=migrationEventLog(e,s.HabitLogs);if err!=nil{return err}
  if log!=0{
   if usedLogs[log]{return errMigrationIncomplete};usedLogs[log]=true
  }else if !e.IsDeleted{
   key:=fmt.Sprintf("%s:%d",e.EntityType,e.EntityID)
   if usedEntities[key]{return errMigrationIncomplete};usedEntities[key]=true
  }
 }
 seenExceptions:=map[string]bool{}
 for _,e:=range d.Exceptions{
  if !e.valid()||!habits[e.HabitID]||seenExceptions[e.key()]{return errMigrationIncomplete}
  seenExceptions[e.key()]=true
  if e.Cancelled{
   for _,log:=range s.HabitLogs{
    if log.HabitID==e.HabitID&&(e.Key=="day:"+log.Date||
      (log.OccurrenceKey!=nil&&*log.OccurrenceKey==e.Key)){return errMigrationIncomplete}
   }
  }
 }
 return nil
}
func importFactMigration(tx *gorm.DB,userID uint,s MigrationSnapshot,ids map[string]map[uint]uint)(map[string]interface{},error){
 out:=map[string]interface{}{}
 d:=s.FactDomain
 if d==nil{return out,nil}
 events:=map[uint]uint{};exceptions:=map[string]uint{}
 for _,e:=range d.Events{
  owner:=ids[e.EntityType][e.EntityID];if owner==0{return nil,errMigrationIncomplete}
  log,meta,err:=migrationEventLog(e,s.HabitLogs);if err!=nil{return nil,err}
  metadata:=e.Metadata
  if log!=0{
   mapped:=ids["habit_log"][log];if mapped==0{return nil,errMigrationIncomplete}
   meta["habit_log_id"],_=json.Marshal(mapped)
   raw,err:=json.Marshal(meta);if err!=nil{return nil,err};metadata=string(raw)
  }
  var tag *uint
  if e.SystemTagID!=nil{v:=ids["system_tag"][*e.SystemTagID];if v==0{return nil,errMigrationIncomplete};tag=&v}
  row:=model.BehaviorEvent{UserID:userID,EventType:e.EventType,EntityType:e.EntityType,
   EntityID:owner,SystemTagID:tag,DurationMin:e.DurationMin,OccurredAt:e.OccurredAt,Metadata:metadata,
   IsDeleted:e.IsDeleted,CreatedAt:e.CreatedAt}
  if err:=tx.Create(&row).Error;err!=nil{return nil,err}
  if row.ID==0{return nil,errMigrationIncomplete};events[e.ID]=row.ID
 }
 if len(d.Exceptions)>0{
  var user model.User
  if err:=tx.Select("timezone").First(&user,userID).Error;err!=nil{return nil,err}
  loc:=model.UserLocation(user.Timezone)
  for _,e:=range d.Exceptions{
   habit:=ids["habit"][e.HabitID];if habit==0{return nil,errMigrationIncomplete}
   if strings.HasPrefix(e.Key,"slot:"){
    at,err:=time.Parse("20060102T150405Z",strings.TrimPrefix(e.Key,"slot:"))
    if err!=nil||at.In(loc).Format("2006-01-02")!=e.Date||at.In(loc).Format("15:04")!=e.PlannedTime{return nil,errMigrationIncomplete}
   }
   if _,err:=ownedHabitForOccurrence(tx,userID,habit,true);err!=nil{return nil,err}
   if e.Cancelled{
    checked,err:=habitHasOccurrenceLog(tx,habit,e.Date,e.Key)
    if err!=nil{return nil,err};if checked{return nil,errMigrationIncomplete}
   }
   var prior model.HabitOccurrenceCancellation
   if err:=tx.Where("user_id = ? AND habit_id = ? AND occurrence_key = ?",userID,habit,e.Key).Limit(1).Find(&prior).Error;err!=nil{return nil,err}
   if prior.ID!=0{
    if prior.Date!=e.Date||prior.PlannedTime!=e.PlannedTime||prior.Cancelled!=e.Cancelled||prior.Revision!=e.Revision{return nil,errMigrationIncomplete}
   }else{
    prior=model.HabitOccurrenceCancellation{UserID:userID,HabitID:habit,Key:e.Key,Date:e.Date,PlannedTime:e.PlannedTime,Cancelled:e.Cancelled,Revision:e.Revision}
    if err:=tx.Create(&prior).Error;err!=nil{return nil,err}
   }
   if prior.ID==0{return nil,errMigrationIncomplete};exceptions[e.key()]=prior.ID
  }
 }
 out["behavior_events"]=events;out["habit_occurrence_cancellations"]=exceptions
 return out,nil
}
