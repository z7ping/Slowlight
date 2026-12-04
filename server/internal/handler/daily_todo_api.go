package handler

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
	"gorm.io/gorm/clause"
	"slowlight/internal/diagnostics"
	"slowlight/internal/integration"
	"slowlight/internal/model"
)

const dailyTodoTemplateProvider="feishu"
const dailyTodoTemplateEntity="habit_occurrence"

type DailyTodoHandler struct{ DB *gorm.DB }
func NewDailyTodoHandler(db *gorm.DB)*DailyTodoHandler{return &DailyTodoHandler{DB:db}}
func(h *DailyTodoHandler) service()DailyTodoService{return DailyTodoService{DB:h.DB}}
func(h *DailyTodoHandler) store()integration.DailyTodoStore{return integration.DailyTodoStore{DB:h.DB}}

type dailyTodoTemplate struct {
	Name string
	Fields map[string]string
	Statuses map[integration.DailyTodoState]string
	Builtin bool
	ExactMapping map[string]any `json:"ExactMapping,omitempty"`
}

func(h *DailyTodoHandler) templates(db *gorm.DB,userID uint)([]dailyTodoTemplate,error){
	var rows []model.IntegrationMappingTemplate
	if err:=db.Where("provider = ? AND entity = ? AND owner_id IN ?",dailyTodoTemplateProvider,dailyTodoTemplateEntity,[]uint{0,userID}).Order("owner_id, id").Find(&rows).Error;err!=nil{return nil,err}
	items:=make([]dailyTodoTemplate,0,len(rows))
	for _,row:=range rows{
		var item dailyTodoTemplate
		if err:=json.Unmarshal([]byte(row.ConfigJSON),&item);err!=nil{return nil,err}
		item.Name=row.Name
		item.Builtin=row.OwnerID==0
		items=append(items,item)
	}
	return items,nil
}

func todoAPIError(c *gin.Context,err error){
	safeErr:=err
	if errors.Is(err,gorm.ErrRecordNotFound){safeErr=diagnostics.Failure("target_not_found","每日 TODO 目标或记录不存在",err)}
	diagnostics.ForContext(c.Request.Context()).With(diagnostics.ErrorAttrs(safeErr)...).Warn("每日 TODO 操作未完成", "event.name", "feishu.daily_todo.rejected", "http.route", c.FullPath())
	if errors.Is(err,gorm.ErrRecordNotFound){c.JSON(http.StatusNotFound,gin.H{"error":"每日 TODO 目标或记录不存在"});return}
	msg:="每日 TODO 操作未完成，请刷新记录后重试"
	if err!=nil&&strings.HasPrefix(err.Error(),"每日 TODO"){msg=err.Error()}
	c.JSON(http.StatusConflict,gin.H{"error":msg})
}
func(h *DailyTodoHandler) target(ctx context.Context,userID,id uint)(model.DailyTodoTarget,error){
	var t model.DailyTodoTarget
	if userID==0||id==0{return t,diagnostics.Failure("target_unconfirmed","每日 TODO 目标未确认",nil)}
	err:=h.DB.WithContext(ctx).Where("id = ? AND user_id = ?",id,userID).First(&t).Error
	return t,err
}
// Cached display facts are never used to authorize a write. Names are not IDs.
type dailyTodoDisplay struct {
	TableName string `json:"table_name"`
	Fields []integration.DailyTodoField `json:"fields"`
	Link string `json:"link,omitempty"`
	ReadAt time.Time `json:"read_at"`
}
func dailyTodoDisplayMetadata(ctx context.Context,remote *integration.DailyTodoRemote,table string,fields []integration.DailyTodoField)dailyTodoDisplay{
	d:=dailyTodoDisplay{Fields:fields,ReadAt:time.Now().UTC()}
	if tables,err:=remote.Tables(ctx);err==nil{
		for _,item:=range tables{if item.ID==table{d.TableName=item.Name;break}}
	}
	return d
}
func dailyTodoDisplayLink(raw,app,table string)string{
	a,t,err:=dailyTodoDiscoveryFromLink(raw);if err!=nil||a!=app||t!=table{return ""}
	u,err:=url.Parse(strings.TrimSpace(raw));if err!=nil{return ""}
	// The tenant domain is retained only when supplied by the user.
	host:=strings.ToLower(u.Hostname())
	if host=="feishu.cn"||host=="feishu.com"{return ""}
	u.Path="/base/"+app;u.RawPath="";u.RawQuery=url.Values{"table":[]string{table}}.Encode();u.Fragment=""
	return u.String()
}
type dailyTodoPreviewSummary struct {
	State string `json:"state"`
	Message string `json:"message,omitempty"`
	Issues []integration.DailyTodoRecordIssue `json:"issues,omitempty"`
	Count int `json:"count"`
	CheckedAt time.Time `json:"checked_at"`
	Revision uint64 `json:"revision"`
}
func todoTargetJSON(t model.DailyTodoTarget)(gin.H,error){
	var config integration.DailyTodoConfig
	if err:=json.Unmarshal([]byte(t.ConfigJSON),&config);err!=nil{return nil,err}
	var display dailyTodoDisplay
	if t.DisplayJSON!=""{_ = json.Unmarshal([]byte(t.DisplayJSON),&display)}
	var preview dailyTodoPreviewSummary
	if t.PreviewJSON!=""{_ = json.Unmarshal([]byte(t.PreviewJSON),&preview)}
	if preview.Revision!=t.Revision{preview=dailyTodoPreviewSummary{}}
	return gin.H{"id":t.ID,"app_token":t.AppToken,"table_id":t.TableID,"revision":t.Revision,"config":config,"auto_enabled":t.AutoEnabled,"manual_verified":t.ManualVerified,"busy":t.RunToken!="","started_at":t.RunStartedAt,"last_result":t.LastResult,"next_run_at":t.NextRunAt,"display":display,"preview_summary":preview},nil
}
// Reject requests captured under a previous account even if the client
// refreshes its authorization header during a mode/account switch.
func(h *DailyTodoHandler) CheckAccount(c *gin.Context){
	id,err:=strconv.ParseUint(c.Query("account_id"),10,64)
	if err!=nil||id==0||uint64(c.GetUint("userID"))!=id{
		c.AbortWithStatusJSON(http.StatusConflict,gin.H{"error":"每日 TODO 云端账号已变化，请重新进入工作区"})
		return
	}
	c.Next()
}
func(h *DailyTodoHandler) Workspace(c *gin.Context){
	userID:=c.GetUint("userID")
	db:=h.DB.WithContext(c.Request.Context())
	var targets []model.DailyTodoTarget
	if err:=db.Where("user_id = ?",userID).Order("id").Find(&targets).Error;err!=nil{todoAPIError(c,err);return}
	out:=make([]gin.H,0,len(targets))
	for _,t:=range targets{
		item,err:=todoTargetJSON(t);if err!=nil{todoAPIError(c,err);return}
		out=append(out,item)
	}
	var user model.User
	if err:=db.Select("timezone").First(&user,userID).Error;err!=nil{todoAPIError(c,err);return}
	var habits []struct{ID uint `json:"id"`;Name string `json:"name"`}
	if err:=db.Model(&model.Habit{}).Select("id, name").Where("user_id = ? AND deleted_at IS NULL",userID).Order("id").Scan(&habits).Error;err!=nil{todoAPIError(c,err);return}
	templates,err:=h.templates(db,userID);if err!=nil{todoAPIError(c,err);return}
	c.JSON(http.StatusOK,gin.H{"targets":out,"habits":habits,"templates":templates,"today":time.Now().In(model.UserLocation(user.Timezone)).Format("2006-01-02")})
}

// A Base link without a table is valid for discovery, never for saving a target.
func dailyTodoTargetFromLink(raw string)(string,string,error){
	app,table,err:=dailyTodoDiscoveryFromLink(raw)
	if err!=nil{return "","",err}
	if table==""{return "","",diagnostics.Failure("target_not_selected","每日 TODO 请先选择目标数据表",nil)}
	return app,table,nil
}
func dailyTodoDiscoveryFromLink(raw string)(string,string,error){
	u,err:=url.Parse(strings.TrimSpace(raw))
	if err!=nil||u.Scheme!="https"||u.User!=nil||u.Port()!=""{return "","",fmt.Errorf("每日 TODO 请输入飞书多维表格 HTTPS 链接")}
	host:=strings.ToLower(u.Hostname())
	if host!="feishu.cn"&&host!="feishu.com"&&!strings.HasSuffix(host,".feishu.cn")&&!strings.HasSuffix(host,".feishu.com"){return "","",fmt.Errorf("每日 TODO 链接不是飞书域名")}
	path:=strings.Split(strings.Trim(u.Path,"/"),"/")
	query,err:=url.ParseQuery(u.RawQuery)
	if err!=nil{return "","",fmt.Errorf("每日 TODO 链接参数无效")}
	table:=query.Get("table")
	valid:=func(s string)bool{
		if s==""||len(s)>128{return false}
		for _,r:=range s{if !(r>='a'&&r<='z'||r>='A'&&r<='Z'||r>='0'&&r<='9'||r=='_'||r=='-'){return false}}
		return true
	}
	if len(path)!=2||path[0]!="base"||!valid(path[1]){return "","",fmt.Errorf("每日 TODO 请复制飞书多维表格的 base 链接")}
	if values,ok:=query["table"];ok&&(len(values)!=1||!valid(table)){return "","",fmt.Errorf("每日 TODO 数据表链接参数无效")}
	return path[1],table,nil
}
func(h *DailyTodoHandler) Inspect(c *gin.Context){
	var req struct{Link string `json:"link"`}
	if c.ShouldBindJSON(&req)!=nil{todoAPIError(c,fmt.Errorf("每日 TODO 链接无效"));return}
	app,table,err:=dailyTodoDiscoveryFromLink(req.Link);if err!=nil{todoAPIError(c,err);return}
	ctx,cancel:=context.WithTimeout(c.Request.Context(),90*time.Second);defer cancel()
	provider:=integration.NewHandler(h.DB.WithContext(ctx))
	if table==""{
		remote,err:=integration.NewDailyTodoDiscoveryRemote(ctx,provider,c.GetUint("userID"),app)
		if err!=nil{todoAPIError(c,err);return}
		tables,err:=remote.Tables(ctx);if err!=nil{todoAPIError(c,err);return}
		c.JSON(http.StatusOK,gin.H{"app_token":app,"table_id":"","tables":tables})
		return
	}
	remote,err:=integration.NewDailyTodoRemote(ctx,provider,c.GetUint("userID"),app,table)
	if err!=nil{todoAPIError(c,err);return}
	fields,err:=remote.Fields(ctx);if err!=nil{todoAPIError(c,err);return}
	display:=dailyTodoDisplayMetadata(ctx,remote,table,fields)
	display.Link=dailyTodoDisplayLink(req.Link,app,table)
	// Backfill display-only facts for existing saved targets. A concurrent
	// configuration change must not be overwritten by stale metadata.
	db:=h.DB.WithContext(ctx)
	var target model.DailyTodoTarget
	if db.Where("user_id = ? AND app_token = ? AND table_id = ?",c.GetUint("userID"),app,table).First(&target).Error==nil{
		var old dailyTodoDisplay
		_ = json.Unmarshal([]byte(target.DisplayJSON),&old)
		if display.TableName==""{display.TableName=old.TableName}
		if display.Link==""{display.Link=old.Link}
		if raw,e:=json.Marshal(display);e==nil{
			db.Model(&model.DailyTodoTarget{}).Where("id = ? AND user_id = ? AND revision = ? AND run_token = ''",target.ID,target.UserID,target.Revision).Update("display_json",string(raw))
		}
	}
	c.JSON(http.StatusOK,gin.H{"app_token":app,"table_id":table,"fields":fields,"display":display})
}
func(h *DailyTodoHandler) Save(c *gin.Context){
	var req struct{
		Link string `json:"link"`
		Revision uint64 `json:"revision"`
		Config integration.DailyTodoConfig `json:"config"`
	}
	if c.ShouldBindJSON(&req)!=nil{todoAPIError(c,diagnostics.Failure("invalid_config","每日 TODO 配置格式无效",nil));return}
	app,table,err:=dailyTodoTargetFromLink(req.Link);if err!=nil{todoAPIError(c,err);return}
	ctx,cancel:=context.WithTimeout(c.Request.Context(),90*time.Second);defer cancel()
	target,err:=h.service().SaveConfig(ctx,c.GetUint("userID"),app,table,req.Revision,req.Config,dailyTodoDisplayLink(req.Link,app,table))
	if err!=nil{todoAPIError(c,err);return}
	out,err:=todoTargetJSON(target);if err!=nil{todoAPIError(c,err);return}
	c.JSON(http.StatusOK,out)
}
type dailyTodoRequest struct{
	TargetID uint `json:"target_id"`
	Revision uint64 `json:"revision"`
	Digest string `json:"digest"`
	Options DailyTodoOptions `json:"options"`
	AttemptIDs []uint `json:"attempt_ids"`
	AttemptID uint `json:"attempt_id"`
	RecordID string `json:"record_id"`
	Enabled bool `json:"enabled"`
	Confirmed bool `json:"confirmed"`
}
func todoRequest(c *gin.Context)(dailyTodoRequest,bool){
	var r dailyTodoRequest
	if c.ShouldBindJSON(&r)!=nil||r.TargetID==0||r.Revision==0{todoAPIError(c,diagnostics.Failure("invalid_target_revision","每日 TODO 目标或版本无效",nil));return r,false}
	return r,true
}
// Presentation only: convert date timestamps to the account's civil clock;
// keep the actual operation and approval digest unchanged.
func dailyTodoMutationDisplay(item integration.DailyTodoMutation,dateField string,loc *time.Location)gin.H{
	display:=map[string]any{}
	format:=func(v any)any{
		switch n:=v.(type){
		case float64:return time.UnixMilli(int64(n)).In(loc).Format("2006-01-02 15:04")
		case int64:return time.UnixMilli(n).In(loc).Format("2006-01-02 15:04")
		default:return v
		}
	}
	if change,ok:=item.Operation.Changes[dateField];ok{
		display[dateField]=map[string]any{"Before":format(change.Before),"After":format(change.After)}
	}
	return gin.H{"Operation":item.Operation,"Date":item.Date,"Title":item.Title,"display_changes":display}
}

func(h *DailyTodoHandler) Preview(c *gin.Context){
	r,ok:=todoRequest(c);if !ok{return}
	ctx,cancel:=context.WithTimeout(c.Request.Context(),90*time.Second);defer cancel()
	userID:=c.GetUint("userID")
	t,err:=h.target(ctx,userID,r.TargetID);if err!=nil{todoAPIError(c,err);return}
	if t.Revision!=r.Revision{todoAPIError(c,diagnostics.Failure("revision_changed","每日 TODO 配置已变化，请重新加载",nil));return}
	var p DailyTodoPrepared
	if len(r.AttemptIDs)>0{p,err=h.service().PreviewRetry(ctx,userID,t.ID,time.Now(),r.AttemptIDs,r.Options)}else{p,err=h.service().PreviewOptions(ctx,userID,t.ID,time.Now(),r.Options)}
	previewErr:=err
	if previewErr!=nil {
		log:=diagnostics.ForContext(ctx).With("event.name","feishu.daily_todo.preview.failed","operation","preview","stage","prepare","outcome","failed")
		var invalid *integration.DailyTodoRecordIssues
		if errors.As(previewErr,&invalid){log.With(diagnostics.ErrorAttrs(diagnostics.Failure("invalid_remote_records","每日 TODO 原表存在无法匹配的记录",previewErr))...).Warn("每日 TODO 预览受阻","issue.count",len(invalid.Issues))}else{log.With(diagnostics.ErrorAttrs(previewErr)...).Warn("每日 TODO 预览失败")}
	}
	// Recheck revision after remote I/O so a concurrent configuration save
	// cannot be displayed as a current approved preview.
	latest,err:=h.target(ctx,userID,t.ID);if err!=nil{todoAPIError(c,err);return}
	if latest.Revision!=r.Revision||latest.RunToken!=""||!latest.UpdatedAt.Equal(t.UpdatedAt){todoAPIError(c,diagnostics.Failure("revision_or_run_changed","每日 TODO 配置或执行状态已变化",nil));return}
	summary:=dailyTodoPreviewSummary{State:"ready",Revision:t.Revision,CheckedAt:time.Now().UTC()}
	if previewErr!=nil{
		summary.State="read_error"
		summary.Message="每日 TODO 预览未完成，请重新读取"
		if strings.HasPrefix(previewErr.Error(),"每日 TODO"){summary.Message=previewErr.Error()}
		var issues *integration.DailyTodoRecordIssues
		if errors.As(previewErr,&issues){
			summary.State="blocked";summary.Issues=issues.Issues
			ids:=map[string]bool{};for _,issue:=range issues.Issues{ids[issue.RecordID]=true};summary.Count=len(ids)
		}
	}else{
		for _,item:=range p.Items{
			switch item.Operation.Action{case "conflict":summary.State="conflict";case "create","bind","update","cancel":summary.Count++}
		}
		if summary.State=="ready"&&summary.Count==0{summary.State="empty"}
	}
	// Preview is read-only to Feishu. Persist only display summary, not an
	// executable digest. Never promote historical/retry preview to rolling status.
	if len(r.AttemptIDs)==0&&!r.Options.historical(){
		raw,e:=json.Marshal(summary);if e!=nil{todoAPIError(c,e);return}
		updates:=map[string]any{"preview_json":string(raw)}
		if p.snapshot!=nil{
			var display dailyTodoDisplay
			_ = json.Unmarshal([]byte(latest.DisplayJSON),&display)
			display.Fields=p.snapshot.Fields;display.ReadAt=summary.CheckedAt
			if data,e:=json.Marshal(display);e==nil{updates["display_json"]=string(data)}
		}
		result:=h.DB.WithContext(ctx).Model(&model.DailyTodoTarget{}).Where("id = ? AND user_id = ? AND revision = ? AND run_token = '' AND updated_at = ?",t.ID,userID,t.Revision,t.UpdatedAt).Updates(updates)
		if result.Error!=nil{todoAPIError(c,diagnostics.Failure("preview_summary_store_failed","每日 TODO 预览摘要保存失败，请重新读取",result.Error));return}
		if result.RowsAffected!=1{todoAPIError(c,diagnostics.Failure("preview_revision_changed","每日 TODO 配置或执行状态已变化，请重新读取",nil));return}
	}
	if previewErr!=nil{
		var issues *integration.DailyTodoRecordIssues
		if errors.As(previewErr,&issues){c.JSON(http.StatusConflict,gin.H{"error":summary.Message,"preview_summary":summary,"fields":p.snapshot.Fields});return}
		c.JSON(http.StatusConflict,gin.H{"error":summary.Message,"preview_summary":summary});return
	}
	var owner model.User
	if err:=h.DB.WithContext(ctx).Select("timezone").First(&owner,userID).Error;err!=nil{todoAPIError(c,err);return}
	loc:=model.UserLocation(owner.Timezone)
	items:=make([]gin.H,0,len(p.Items))
	for _,item:=range p.Items{
		items=append(items,dailyTodoMutationDisplay(item,p.config.Mapping.DateField,loc))
	}
	c.JSON(http.StatusOK,gin.H{"digest":p.Digest,"items":items,"revision":t.Revision,"fields":p.snapshot.Fields,"preview_summary":summary})
}
func(h *DailyTodoHandler) Execute(c *gin.Context){
	r,ok:=todoRequest(c);if !ok{return}
	if r.Digest==""||!r.Confirmed{todoAPIError(c,diagnostics.Failure("preview_approval_required","每日 TODO 请先确认当前预览",nil));return}
	ctx,cancel:=context.WithTimeout(c.Request.Context(),4*time.Minute);defer cancel()
	result,err:=h.service().RunOptions(ctx,c.GetUint("userID"),r.TargetID,r.Revision,r.Digest,time.Now(),r.Options,r.AttemptIDs)
	if err!=nil{
		diagnostics.ForContext(c.Request.Context()).With(diagnostics.ErrorAttrs(err)...).Error("每日 TODO 执行结果未完全确认", "event.name", "feishu.daily_todo.execute.unconfirmed", "confirmed.count",result.Confirmed,"rejected.count",result.Rejected,"unknown.count",result.Unknown,"unchanged.count",result.Unchanged,"skipped.count",result.Skipped)
		msg:="每日 TODO 本次结果未完全确认，请先刷新同步记录"
		if strings.HasPrefix(err.Error(),"每日 TODO"){msg=err.Error()}
		c.JSON(http.StatusConflict,gin.H{"error":msg,"result":result});return
	}
	diagnostics.ForContext(c.Request.Context()).Info("每日 TODO 执行返回", "event.name", "feishu.daily_todo.execute.returned", "outcome", "confirmed", "confirmed.count",result.Confirmed,"rejected.count",result.Rejected,"unknown.count",result.Unknown,"unchanged.count",result.Unchanged,"skipped.count",result.Skipped)
	c.JSON(http.StatusOK,gin.H{"result":result})
}
func(h *DailyTodoHandler) Auto(c *gin.Context){
	r,ok:=todoRequest(c);if !ok{return}
	if err:=h.store().SetAuto(c.Request.Context(),c.GetUint("userID"),r.TargetID,r.Revision,r.Enabled);err!=nil{todoAPIError(c,err);return}
	c.JSON(http.StatusOK,gin.H{"enabled":r.Enabled})
}
func(h *DailyTodoHandler) Records(c *gin.Context){
	id,err:=strconv.ParseUint(c.Query("target_id"),10,64);if err!=nil||id==0{todoAPIError(c,diagnostics.Failure("invalid_target","每日 TODO 目标无效",nil));return}
	ctx:=c.Request.Context()
	t,err:=h.target(ctx,c.GetUint("userID"),uint(id));if err!=nil{todoAPIError(c,err);return}
	db:=h.DB.WithContext(ctx)
	query:=db.Where("target_id = ?",t.ID)
	if raw:=c.Query("before_id");raw!=""{before,e:=strconv.ParseUint(raw,10,64);if e!=nil||before==0{todoAPIError(c,diagnostics.Failure("invalid_cursor","每日 TODO 记录游标无效",nil));return};query=query.Where("id < ?",before)}
	var rows []model.DailyTodoAttempt
	if err:=query.Order("id DESC").Limit(101).Find(&rows).Error;err!=nil{todoAPIError(c,err);return}
	more:=len(rows)>100
	if more{rows=rows[:100]}
	out:=make([]gin.H,0,len(rows))
	for _,row:=range rows{
		var mutation integration.DailyTodoMutation
		if err:=json.Unmarshal([]byte(row.OperationJSON),&mutation);err!=nil{todoAPIError(c,err);return}
		out=append(out,gin.H{"id":row.ID,"date":row.Date,"record_id":row.RecordID,"state":row.State,"item":mutation,"created_at":row.CreatedAt})
	}
	var next uint
	if more{next=rows[len(rows)-1].ID}
	var unresolved int64
	if err:=db.Model(&model.DailyTodoAttempt{}).Where("target_id = ? AND state IN ?",t.ID,[]string{integration.DailyTodoPendingAttempt,integration.DailyTodoUnknown}).Count(&unresolved).Error;err!=nil{todoAPIError(c,err);return}
	c.JSON(http.StatusOK,gin.H{"items":out,"next":next,"unresolved":unresolved})
}
func(h *DailyTodoHandler) Reconcile(c *gin.Context){
	r,ok:=todoRequest(c);if !ok{return}
	if !r.Confirmed||r.AttemptID==0||r.RecordID==""{todoAPIError(c,fmt.Errorf("每日 TODO 请明确确认核对的原行"));return}
	ctx,cancel:=context.WithTimeout(c.Request.Context(),90*time.Second);defer cancel()
	if err:=h.service().Reconcile(ctx,c.GetUint("userID"),r.TargetID,r.AttemptID,r.Revision,r.RecordID);err!=nil{todoAPIError(c,err);return}
	c.JSON(http.StatusOK,gin.H{"confirmed":true})
}
func(h *DailyTodoHandler) Recover(c *gin.Context){
	r,ok:=todoRequest(c);if !ok{return}
	if !r.Confirmed{todoAPIError(c,fmt.Errorf("每日 TODO 请确认所有旧服务实例已停止或升级"));return}
	if _,err:=h.target(c.Request.Context(),c.GetUint("userID"),r.TargetID);err!=nil{todoAPIError(c,err);return}
	if err:=h.service().Recover(c.Request.Context(),c.GetUint("userID"),r.TargetID,r.Revision,time.Now());err!=nil{todoAPIError(c,err);return}
	c.JSON(http.StatusOK,gin.H{"recovered":true})
}

func(h *DailyTodoHandler) SaveTemplate(c *gin.Context){
	var r struct{TargetID uint `json:"target_id"`;Revision uint64 `json:"revision"`;Name string `json:"name"`;TargetSpecific bool `json:"target_specific"`}
	if c.ShouldBindJSON(&r)!=nil{todoAPIError(c,fmt.Errorf("每日 TODO 模板无效"));return}
	r.Name=strings.TrimSpace(r.Name)
	if r.Name==""||len([]rune(r.Name))>60{todoAPIError(c,fmt.Errorf("每日 TODO 模板名称应为1–60个字符"));return}
	ctx,cancel:=context.WithTimeout(c.Request.Context(),90*time.Second);defer cancel()
	userID:=c.GetUint("userID")
	t,err:=h.target(ctx,userID,r.TargetID);if err!=nil{todoAPIError(c,err);return}
	if t.Revision!=r.Revision||t.RunToken!=""{todoAPIError(c,diagnostics.Failure("revision_or_run_changed","每日 TODO 配置已变化或正在同步",nil));return}
	var cfg integration.DailyTodoConfig
	if json.Unmarshal([]byte(t.ConfigJSON),&cfg)!=nil||cfg.Validate()!=nil{todoAPIError(c,diagnostics.Failure("invalid_config","每日 TODO 配置无效",nil));return}
	remote,err:=integration.NewDailyTodoRemote(ctx,integration.NewHandler(h.DB.WithContext(ctx)),userID,t.AppToken,t.TableID);if err!=nil{todoAPIError(c,err);return}
	snapshot,err:=remote.Snapshot(ctx);if err!=nil{todoAPIError(c,err);return}
	m:=cfg.Mapping
	names,states,err:=integration.ResolveDailyTodoFields(snapshot,m.FieldTypes,m.StatusField,m.StatusOptionIDs);if err!=nil{todoAPIError(c,err);return}
	tpl:=dailyTodoTemplate{Name:r.Name,Fields:map[string]string{},Statuses:map[integration.DailyTodoState]string{}}
	for role,id:=range map[string]string{"title":m.TitleField,"date":m.DateField,"status":m.StatusField,"time":cfg.TimeField,"duration":cfg.DurationField,"category":cfg.CategoryField}{if id!=""{tpl.Fields[role]=names[id]}}
	for state,v:=range states{tpl.Statuses[state]=fmt.Sprint(v)}
	if r.TargetSpecific {
		ids:=map[string]string{}
		for role,id:=range map[string]string{"title":m.TitleField,"date":m.DateField,"status":m.StatusField,"time":cfg.TimeField,"duration":cfg.DurationField,"category":cfg.CategoryField}{if id!=""{ids[role]=id}}
		tpl.ExactMapping=map[string]any{"schema_version":1,"provider":dailyTodoTemplateProvider,"entity":dailyTodoTemplateEntity,"app_token":t.AppToken,"table_id":t.TableID,"field_ids":ids,"status_option_ids":m.StatusOptionIDs}
	}
	err=h.DB.WithContext(ctx).Transaction(func(tx *gorm.DB)error{
		var user model.User
		if err:=tx.Clauses(clause.Locking{Strength:"UPDATE"}).Select("id").First(&user,userID).Error;err!=nil{return err}
		var current model.DailyTodoTarget
		if err:=tx.Clauses(clause.Locking{Strength:"UPDATE"}).Where("id = ? AND user_id = ?",t.ID,userID).First(&current).Error;err!=nil{return err}
		if current.Revision!=r.Revision||current.RunToken!=""{return diagnostics.Failure("revision_changed","每日 TODO 配置已变化",nil)}
		scope:=tx.Model(&model.IntegrationMappingTemplate{}).Where("owner_id = ? AND provider = ? AND entity = ?",userID,dailyTodoTemplateProvider,dailyTodoTemplateEntity)
		var count,existing int64
		if err:=scope.Count(&count).Error;err!=nil{return err}
		if err:=tx.Model(&model.IntegrationMappingTemplate{}).Where("owner_id = ? AND provider = ? AND entity = ? AND name = ?",userID,dailyTodoTemplateProvider,dailyTodoTemplateEntity,r.Name).Count(&existing).Error;err!=nil{return err}
		if existing==0&&count>=50{return fmt.Errorf("每日 TODO 个人模板最多50个")}
		raw,err:=json.Marshal(tpl);if err!=nil{return err}
		return tx.Clauses(clause.OnConflict{Columns:[]clause.Column{{Name:"owner_id"},{Name:"provider"},{Name:"entity"},{Name:"name"}},DoUpdates:clause.Assignments(map[string]any{"config_json":string(raw),"updated_at":time.Now()})}).Create(&model.IntegrationMappingTemplate{OwnerID:userID,Provider:dailyTodoTemplateProvider,Entity:dailyTodoTemplateEntity,Name:r.Name,ConfigJSON:string(raw)}).Error
	})
	if err!=nil{todoAPIError(c,err);return}
	c.JSON(http.StatusOK,gin.H{"template":tpl})
}
