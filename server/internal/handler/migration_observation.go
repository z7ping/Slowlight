package handler

import (
 "bytes"
 "encoding/json"
 "fmt"
 "strconv"
 "strings"
 "time"

 "gorm.io/gorm"
 "gorm.io/gorm/clause"
 "slowlight/internal/model"
)

// Keep the extension out of the legacy fingerprint when no rows exist.
// IDs in this wire type are source-local identities, never target identities.
type migrationReflection struct {
 ID uint `json:"id"`
 EntryType string `json:"entry_type"`
 QuestionID string `json:"question_id"`
 DimensionKey model.DimensionKey `json:"dimension_key"`
 Content string `json:"content"`
 ContextJSON string `json:"context_json"`
 CreatedAt time.Time `json:"created_at"`
 UpdatedAt time.Time `json:"updated_at"`
 DeletedAt *time.Time `json:"deleted_at"`
}
type migrationObservationLink struct {
 EntityID uint `json:"entity_id"`
 TagID uint `json:"tag_id"`
}
type migrationObservationDomain struct {
 Version int `json:"version"`
 Reflections []migrationReflection `json:"reflections"`
 HabitTags []migrationObservationLink `json:"habit_tags"`
 SessionTags []migrationObservationLink `json:"work_session_tags"`
 ReflectionTags []migrationObservationLink `json:"reflection_tags"`
}
func (d *migrationObservationDomain) UnmarshalJSON(data []byte) error {
 type wire migrationObservationDomain
 var w wire
 dec:=json.NewDecoder(bytes.NewReader(data));dec.DisallowUnknownFields()
 if err:=dec.Decode(&w);err!=nil{return err}
 if w.Version!=1||w.Reflections==nil||w.HabitTags==nil||w.SessionTags==nil||w.ReflectionTags==nil{return errMigrationIncomplete}
 *d=migrationObservationDomain(w);return nil
}
func(d *migrationObservationDomain) counts()map[string]int{
 if d==nil{return nil}
 return map[string]int{"reflections":len(d.Reflections),"habit_tags":len(d.HabitTags),"work_session_tags":len(d.SessionTags),"reflection_tags":len(d.ReflectionTags)}
}
func(d *migrationObservationDomain) links()[]struct{kind,table string;rows []migrationObservationLink}{
 return []struct{kind,table string;rows []migrationObservationLink}{
  {"habit","habit_tags",d.HabitTags},{"session","work_session_tags",d.SessionTags},{"reflection","reflection_tags",d.ReflectionTags},
 }
}
func migrationObservationContext(raw string,system map[uint]uint)(string,error){
 var ctx map[string]json.RawMessage
 if err:=json.Unmarshal([]byte(raw),&ctx);err!=nil||ctx==nil{return "",errMigrationIncomplete}
 if value,ok:=ctx["observation_tag_id"];ok{
  var id uint
  if err:=json.Unmarshal(value,&id);err!=nil{
   var str string
   if json.Unmarshal(value,&str)!=nil{return "",errMigrationIncomplete}
   n,e:=strconv.ParseUint(str,10,64);if e!=nil{return "",errMigrationIncomplete};id=uint(n)
  }
  if system[id]==0{return "",errMigrationIncomplete}
  ctx["observation_tag_id"],_=json.Marshal(system[id])
  data,err:=json.Marshal(ctx);return string(data),err
 }
 return raw,nil
}
func migrationObservationQuestion(id string,habits,system map[uint]uint)(string,error){
 for _,prefix:=range []string{"habit_streak_","new_habit_","focus_imbalance_"}{
  if !strings.HasPrefix(id,prefix){continue}
  suffix:=strings.TrimPrefix(id,prefix)
  if prefix=="focus_imbalance_"&&model.IsValidDimensionKey(model.DimensionKey(suffix))&&suffix!=""{return id,nil}
  n,e:=strconv.ParseUint(suffix,10,64);if e!=nil||n==0{return "",errMigrationIncomplete}
  ids:=habits;if prefix=="focus_imbalance_"{ids=system}
  mapped:=ids[uint(n)];if mapped==0{return "",errMigrationIncomplete}
  return fmt.Sprintf("%s%d",prefix,mapped),nil
 }
 return id,nil
}
func migrationPeriodRequest(question string)*string{
 for _,p:=range []string{"today","week","month","quarter","year","custom","30d"}{
  if strings.HasPrefix(question,"review-"+p+":"){v:="period:"+question;return &v}
 }
 return nil
}
func(d *migrationObservationDomain) validate(s MigrationSnapshot)error{
 if d==nil{return nil}
 if s.SourceID==""{return errMigrationIncomplete}
 ids:=map[string]map[uint]uint{"habit":{},"session":{},"reflection":{},"tag":{},"system_tag":{}}
 for _,r:=range s.Habits{ids["habit"][r.LocalID]=r.LocalID}
 for _,r:=range s.Sessions{ids["session"][r.LocalID]=r.LocalID}
 for _,r:=range s.Tags{ids["tag"][r.LocalID]=r.LocalID}
 for _,r:=range s.SystemTags{ids["system_tag"][r.LocalID]=r.LocalID}
 periods:=map[string]bool{}
 for _,r:=range d.Reflections{
  if r.ID==0||ids["reflection"][r.ID]!=0||strings.TrimSpace(r.Content)==""||strings.ContainsRune(r.Content,0)||
     (r.EntryType!="observation"&&r.EntryType!="reflection")||!model.IsValidDimensionKey(r.DimensionKey)||
     len([]rune(r.QuestionID))>120||!migrationStampValid(r.CreatedAt,r.UpdatedAt)||
     (r.DeletedAt!=nil&&r.DeletedAt.IsZero()){return errMigrationIncomplete}
  if _,err:=migrationObservationContext(r.ContextJSON,ids["system_tag"]);err!=nil{return err}
  if _,err:=migrationObservationQuestion(r.QuestionID,ids["habit"],ids["system_tag"]);err!=nil{return err}
  if key:=migrationPeriodRequest(r.QuestionID);key!=nil&&r.EntryType=="reflection"&&r.DeletedAt==nil{
   if len(*key)>100||periods[*key]{return errMigrationIncomplete};periods[*key]=true
  }
  ids["reflection"][r.ID]=r.ID
 }
 for _,group:=range d.links(){
  seen:=map[[2]uint]bool{};counts:=map[uint]int{}
  for _,r:=range group.rows{
   key:=[2]uint{r.EntityID,r.TagID}
   if ids[group.kind][r.EntityID]==0||ids["tag"][r.TagID]==0||seen[key]||counts[r.EntityID]>=64{return errMigrationIncomplete}
   seen[key]=true;counts[r.EntityID]++
  }
 }
 return nil
}
func importObservationMigration(tx *gorm.DB,userID uint,d *migrationObservationDomain,ids map[string]map[uint]uint)(map[string]interface{},error){
 out:=map[string]interface{}{}
 if d==nil{return out,nil}
 reflectionIDs:=map[uint]uint{}
 ids["reflection"]=reflectionIDs
 for _,r:=range d.Reflections{
  question,err:=migrationObservationQuestion(r.QuestionID,ids["habit"],ids["system_tag"]);if err!=nil{return nil,err}
  context,err:=migrationObservationContext(r.ContextJSON,ids["system_tag"]);if err!=nil{return nil,err}
  row:=model.Reflection{UserID:userID,EntryType:r.EntryType,QuestionID:question,DimensionKey:r.DimensionKey,
    Content:r.Content,Context:context,CreatedAt:r.CreatedAt,UpdatedAt:r.UpdatedAt}
  if r.DeletedAt!=nil{row.DeletedAt=gorm.DeletedAt{Time:*r.DeletedAt,Valid:true}}
  if r.EntryType=="reflection"&&r.DeletedAt==nil{
   if key:=migrationPeriodRequest(question);key!=nil{
    // Never overwrite or duplicate a previously saved response, even a
    // legacy row which predates period-specific idempotency keys.
    var n int64
    if err:=tx.Model(&model.Reflection{}).Where("user_id = ? AND entry_type = ? AND question_id = ?",userID,"reflection",question).Count(&n).Error;err!=nil{return nil,err}
    if n!=0{return nil,errMigrationIncomplete}
    row.ClientRequestID=key
   }
  }
  if err:=tx.Create(&row).Error;err!=nil{return nil,err}
  if row.ID==0{return nil,errMigrationIncomplete};reflectionIDs[r.ID]=row.ID
 }
 out["reflections"]=reflectionIDs
 for _,group:=range d.links(){
  spec,ok:=resolveTagLinkSpec(group.kind);if !ok||spec.links!=group.table{return nil,errMigrationIncomplete}
  receipt:=map[string]uint{};mappedPairs:=map[[2]uint]bool{}
  for _,r:=range group.rows{
   owner,tag:=ids[group.kind][r.EntityID],ids["tag"][r.TagID]
   pair:=[2]uint{owner,tag}
   if owner==0||tag==0||mappedPairs[pair]{return nil,errMigrationIncomplete}
   mappedPairs[pair]=true
   // Cloud conflict choices may reuse an existing habit; merge explicit
   // links without removing its labels. Lock the same owner as TagLinks.Put.
   var target struct{ID uint}
   if err:=tx.Table(spec.table).Clauses(clause.Locking{Strength:"UPDATE"}).Select("id").
      Where("id = ? AND user_id = ?",owner,userID).Take(&target).Error;err!=nil{return nil,err}
   var present int64
   if err:=tx.Table(spec.links).Where(spec.foreignKey+" = ? AND tag_id = ?",owner,tag).Count(&present).Error;err!=nil{return nil,err}
   if present==0{
    var total int64
    if err:=tx.Table(spec.links).Where(spec.foreignKey+" = ?",owner).Count(&total).Error;err!=nil{return nil,err}
    if total>=64{return nil,errMigrationIncomplete}
    if err:=tx.Table(spec.links).Create(map[string]interface{}{spec.foreignKey:owner,"tag_id":tag}).Error;err!=nil{return nil,err}
   }else if present!=1{return nil,errMigrationIncomplete}
   receipt[fmt.Sprintf("%d:%d",r.EntityID,r.TagID)]=tag
  }
  out[group.table]=receipt
 }
 return out,nil
}
