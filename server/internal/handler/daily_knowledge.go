package handler

import (
 "errors"
 "net/http"
 "strconv"
 "strings"
 "time"
 "unicode/utf8"

 "github.com/gin-gonic/gin"
 "gorm.io/gorm"
 "gorm.io/gorm/clause"
 "slowlight/internal/diagnostics"
 "slowlight/internal/model"
)

type DailyKnowledgeHandler struct { DB *gorm.DB; Events *ChangeHub }

func NewDailyKnowledgeHandler(db *gorm.DB) *DailyKnowledgeHandler {
 return &DailyKnowledgeHandler{DB:db.Session(&gorm.Session{Logger:diagnostics.NewDBLogger()})}
}

// Reuse the established account assertion; a header never selects an account.
func (h *DailyKnowledgeHandler) Account(c *gin.Context) { recordConfigAccount(c) }

type knowledgeInput struct {
 Source string `json:"source"`
 ExternalID string `json:"external_id"`
 PublishDay string `json:"publish_day"`
 Title string `json:"title"`
 Category string `json:"category"`
 Summary string `json:"summary"`
 Body string `json:"body"`
 SourceURL string `json:"source_url"`
 Minutes int `json:"minutes"`
}
func validKnowledgeInput(v knowledgeInput) bool {
 for _, f := range []struct{value string; chars, bytes int}{
  {v.Source,100,400},{v.ExternalID,200,800},{v.Title,200,800},{v.Category,80,320},{v.Summary,600,2400},{v.Body,32000,128000},
 } {
  if strings.TrimSpace(f.value)=="" || !recordText(f.value,f.bytes) || utf8.RuneCountInString(f.value)>f.chars {return false}
 }
 return strings.TrimSpace(v.Source)==v.Source && strings.TrimSpace(v.ExternalID)==v.ExternalID &&
  recordDate(v.PublishDay) && recordURL(v.SourceURL) && v.Minutes>=1 && v.Minutes<=30
}
func knowledgeSame(row model.DailyKnowledgeItem, v knowledgeInput) bool {
 return row.Source==v.Source && row.ExternalID==v.ExternalID && row.PublishDay==v.PublishDay && row.Title==v.Title &&
 row.Category==v.Category && row.Summary==v.Summary && row.Body==v.Body && row.SourceURL==v.SourceURL && row.Minutes==v.Minutes
}
func (h *DailyKnowledgeHandler) Create(c *gin.Context) {
 c.Header("Cache-Control","no-store")
 var input knowledgeInput
 raw,err:=readRecordBody(c,256<<10)
 if err!=nil || decodeRecordObject(raw,&input)!=nil || !validKnowledgeInput(input) {
  respondRecordSourceError(c,errRecordInput);return
 }
 user:=c.GetUint("userID")
 var row model.DailyKnowledgeItem
 status:=http.StatusOK
 // The existing user-row transaction guard serializes identity and state writes.
 err=recordTransaction(h.DB.WithContext(c.Request.Context()),user,func(tx *gorm.DB,_ *time.Location)error{
  row=model.DailyKnowledgeItem{UserID:user,Source:input.Source,ExternalID:input.ExternalID,PublishDay:input.PublishDay,
   Title:input.Title,Category:input.Category,Summary:input.Summary,Body:input.Body,SourceURL:input.SourceURL,Minutes:input.Minutes,Revision:1}
  result:=tx.Clauses(clause.OnConflict{Columns:[]clause.Column{{Name:"user_id"},{Name:"source"},{Name:"external_id"}},DoNothing:true}).Create(&row)
  if result.Error!=nil{return result.Error}
  if result.RowsAffected==1{status=http.StatusCreated;return nil}
  if err:=tx.Where("user_id = ? AND source = ? AND external_id = ?",user,input.Source,input.ExternalID).Take(&row).Error;err!=nil{return err}
  if !knowledgeSame(row,input){return errRecordConflict}
  return nil
 })
 if errors.Is(err,errRecordConflict){c.JSON(http.StatusConflict,gin.H{"code":"knowledge_identity_conflict","error":"知识身份冲突：每篇使用独立稳定 external_id，不要只用日期；原请求重试沿用原 ID 和完整内容"});return}
 if err!=nil{respondRecordSourceError(c,err);return}
 // An ingestion token may submit content, never inspect personal read/favorite state.
 result:="unchanged";if status==http.StatusCreated{result="created";h.Events.publish(user,knowledgeChanged)}
 c.JSON(status,gin.H{"id":row.ID,"source":row.Source,"external_id":row.ExternalID,"status":result})
}
type knowledgeRow struct {
 model.DailyKnowledgeItem
 Decision string `json:"decision" gorm:"column:decision"`
}
func knowledgeQuery(db *gorm.DB,user uint,day string)*gorm.DB{
 return db.Table("daily_knowledge_items AS k").
  Select("k.*, COALESCE(d.decision, '') AS decision").
  Joins("LEFT JOIN daily_knowledge_decisions d ON d.user_id = k.user_id AND d.item_id = k.id AND d.day = ?",day).
  Where("k.user_id = ? AND k.publish_day <= ?",user,day)
}
func knowledgeByID(db *gorm.DB,user,id uint,day string)(knowledgeRow,error){
 var row knowledgeRow
 result:=knowledgeQuery(db,user,day).Where("k.id = ?",id).Limit(1).Scan(&row)
 if result.Error!=nil{return row,result.Error}
 if result.RowsAffected!=1{return row,gorm.ErrRecordNotFound}
 return row,nil
}
func (h *DailyKnowledgeHandler) List(c *gin.Context){
 c.Header("Cache-Control","no-store")
 if err:=recordQueryFields(c.Request.URL.Query(),"day","view","before_id");err!=nil{respondRecordSourceError(c,err);return}
 day,view:=c.Query("day"),c.DefaultQuery("view","queue")
 var before uint64
 var err error
 if s:=c.Query("before_id");s!=""{before,err=strconv.ParseUint(s,10,64);if err!=nil||before==0||uint64(uint(before))!=before||view=="queue"{respondRecordSourceError(c,errRecordInput);return}}
 if !recordDate(day)||(view!="queue"&&view!="history"&&view!="saved"){respondRecordSourceError(c,errRecordInput);return}
 q:=knowledgeQuery(h.DB.WithContext(c.Request.Context()),c.GetUint("userID"),day)
 if view=="queue"{
  // Today's items first, then a deterministic daily shuffle. SQL parameters
  // are bound; no untrusted input becomes a sort expression.
  offset,_:=strconv.Atoi(strings.ReplaceAll(day,"-",""))
  q=q.Where("d.item_id IS NULL").Clauses(clause.OrderBy{Expression:clause.Expr{SQL:"CASE WHEN k.publish_day = ? THEN 0 ELSE 1 END, (k.id * 37 + ?) % 1009, k.id",Vars:[]any{day,offset},WithoutParentheses:true}})
 }else{
  if view=="saved"{q=q.Where("k.saved = ?",true)}
  if before>0{q=q.Where("k.id < ?",before)}
  q=q.Order("k.id DESC")
 }
 rows:=make([]knowledgeRow,0,20)
 if err:=q.Limit(20).Scan(&rows).Error;err!=nil{respondRecordSourceError(c,err);return}
 c.JSON(http.StatusOK,rows)
}
func (h *DailyKnowledgeHandler) Get(c *gin.Context){
 c.Header("Cache-Control","no-store")
 id,err:=recordPathID(c)
 day:=c.Query("day")
 if err!=nil||!recordDate(day){respondRecordSourceError(c,errRecordInput);return}
 row,err:=knowledgeByID(h.DB.WithContext(c.Request.Context()),c.GetUint("userID"),id,day)
 if err!=nil{respondRecordSourceError(c,err);return}
 c.JSON(http.StatusOK,row)
}
type knowledgeStateInput struct{
 Day string `json:"day"`
 ExpectedRevision int `json:"expected_revision"`
 Saved *bool `json:"saved"`
 Read *bool `json:"read"`
 Decision *string `json:"decision"`
}
func validKnowledgeState(v knowledgeStateInput)bool{
 return recordDate(v.Day)&&v.ExpectedRevision>0&&v.Saved!=nil&&v.Read!=nil&&v.Decision!=nil&&
 (*v.Decision==""||*v.Decision=="skip"||*v.Decision=="save")
}
func (h *DailyKnowledgeHandler) SetState(c *gin.Context){
 c.Header("Cache-Control","no-store")
 id,err:=recordPathID(c)
 raw,bodyErr:=readRecordBody(c,4096)
 var v knowledgeStateInput
 if err!=nil||bodyErr!=nil||decodeRecordObject(raw,&v)!=nil||!validKnowledgeState(v){respondRecordSourceError(c,errRecordInput);return}
 user:=c.GetUint("userID")
 var result knowledgeRow
 changed:=false
 err=recordTransaction(h.DB.WithContext(c.Request.Context()),user,func(tx *gorm.DB,_ *time.Location)error{
  prior,err:=knowledgeByID(tx,user,id,v.Day);if err!=nil{return err}
  if prior.Revision!=v.ExpectedRevision{return errRecordConflict}
  if prior.Saved==*v.Saved&&prior.Read==*v.Read&&prior.Decision==*v.Decision{result=prior;return nil}
  change:=tx.Model(&model.DailyKnowledgeItem{}).Where("user_id = ? AND id = ? AND revision = ?",user,id,prior.Revision).
   Updates(map[string]any{"saved":*v.Saved,"read":*v.Read,"revision":prior.Revision+1})
  if change.Error!=nil{return change.Error};if change.RowsAffected!=1{return errRecordConflict}
  decision:=model.DailyKnowledgeDecision{UserID:user,ItemID:id,Day:v.Day,Decision:*v.Decision}
  if *v.Decision==""{
   if err:=tx.Where("user_id = ? AND item_id = ? AND day = ?",user,id,v.Day).Delete(&model.DailyKnowledgeDecision{}).Error;err!=nil{return err}
  }else if err:=tx.Clauses(clause.OnConflict{Columns:[]clause.Column{{Name:"user_id"},{Name:"item_id"},{Name:"day"}},DoUpdates:clause.AssignmentColumns([]string{"decision"})}).Create(&decision).Error;err!=nil{return err}
  result,err=knowledgeByID(tx,user,id,v.Day);changed=err==nil;return err
 })
 if err!=nil{respondRecordSourceError(c,err);return}
 if changed{h.Events.publish(user,knowledgeChanged)}
 c.JSON(http.StatusOK,result)
}
