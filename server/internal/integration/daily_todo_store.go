package integration

import (
	"slowlight/internal/diagnostics"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"time"

	"gorm.io/gorm"
	"gorm.io/gorm/clause"
	"slowlight/internal/model"
)

// DailyTodoConfig contains no secret. The caller must validate field IDs
// against a fresh snapshot before saving or approving a run.
type DailyTodoConfig struct {
	Mapping DailyTodoFieldMapping
	Habits []DailyTodoHabitConfig
	WindowDays int
	TimeField, DurationField, CategoryField string
	ExclusiveConfirmed bool
}
type DailyTodoHabitConfig struct {
	HabitID uint
	Title, Category string
}

func (c DailyTodoConfig) Validate() error {
	if c.WindowDays<1 || c.WindowDays>90 || len(c.Habits)>500 {
		return diagnostics.Failure("window_or_habits_invalid","每日 TODO 窗口或启用习惯无效",nil)
	}
	ids:=map[uint]bool{}
	for _,h:=range c.Habits {
		if h.HabitID==0 || ids[h.HabitID] || len([]rune(h.Title))>500 || len([]rune(h.Category))>100 { return diagnostics.Failure("habit_config_invalid","每日 TODO 习惯配置无效",nil) }
		ids[h.HabitID]=true
	}
	m:=c.Mapping
	required:=map[string]int{}
	add:=func(id string,kind int)bool{
		if !todoIdentifier(id) || required[id]!=0 || m.FieldTypes[id]!=kind {return false}
		required[id]=kind;return true
	}
	if !add(m.TitleField,1)||!add(m.DateField,5)||!add(m.StatusField,3) {return diagnostics.Failure("required_mapping_invalid","每日 TODO 必填字段映射无效",nil)}
	if c.TimeField!=""&&!add(c.TimeField,1) || c.DurationField!=""&&!add(c.DurationField,2) || c.CategoryField!=""&&!add(c.CategoryField,1) {return diagnostics.Failure("optional_mapping_invalid","每日 TODO 可选字段映射无效",nil)}
	if len(required)!=len(m.FieldTypes) {return fmt.Errorf("每日 TODO 存在未声明的字段用途")}
	options:=map[string]bool{}
	for _,s:=range []DailyTodoState{DailyTodoPending,DailyTodoCompleted,DailyTodoCancelled}{
		id:=m.StatusOptionIDs[s]
		if !todoIdentifier(id)||options[id]{return diagnostics.Failure("status_mapping_invalid","每日 TODO 状态映射无效",nil)}
		options[id]=true
	}
	return nil
}

type DailyTodoStore struct{ DB *gorm.DB }

func (s DailyTodoStore) SaveConfig(ctx context.Context,userID uint,app,table string,revision uint64,c DailyTodoConfig,display ...string)(model.DailyTodoTarget,error){
	var target model.DailyTodoTarget
	if userID==0||!todoIdentifier(app)||!todoIdentifier(table)||len(app)>128||len(table)>128 {return target,diagnostics.Failure("invalid_target","每日 TODO 目标无效",nil)}
	if err:=c.Validate();err!=nil{return target,err}
	raw,err:=json.Marshal(c);if err!=nil{return target,err}
	metadata:="";if len(display)>0{metadata=display[0]}
	err=s.DB.WithContext(ctx).Transaction(func(tx *gorm.DB)error{
		err:=tx.Clauses(clause.Locking{Strength:"UPDATE"}).Where("app_token = ? AND table_id = ?",app,table).First(&target).Error
		if errors.Is(err,gorm.ErrRecordNotFound){
			if revision!=0{return diagnostics.Failure("revision_changed","每日 TODO 配置版本过期",nil)}
			target=model.DailyTodoTarget{UserID:userID,AppToken:app,TableID:table,ConfigJSON:string(raw),DisplayJSON:metadata,Revision:1}
			return tx.Create(&target).Error
		}
		if err!=nil{return err}
		if target.UserID!=userID||target.Revision!=revision||target.RunToken!="" {return diagnostics.Failure("target_claim_conflict","每日 TODO 目标已占用、版本过期或正在执行",nil)}
		var unresolved int64
		if err:=tx.Model(&model.DailyTodoAttempt{}).Where("target_id = ? AND state IN ?",target.ID,[]string{DailyTodoPendingAttempt,DailyTodoUnknown}).Count(&unresolved).Error;err!=nil{return err}
		if unresolved!=0{return diagnostics.Failure("unconfirmed_receipt","每日 TODO 存在未确认记录，先核对再修改配置",nil)}
		if err:=tx.Model(&target).Updates(map[string]any{"config_json":string(raw),"display_json":metadata,"preview_json":"","revision":revision+1,"manual_verified":false,"auto_enabled":false}).Error;err!=nil{return err}
		return tx.First(&target,target.ID).Error
	})
	return target,err
}

func (s DailyTodoStore) SetAuto(ctx context.Context,userID,targetID uint,revision uint64,enabled bool)error{
	return s.DB.WithContext(ctx).Transaction(func(tx *gorm.DB)error{
		var target model.DailyTodoTarget
		if err:=tx.Clauses(clause.Locking{Strength:"UPDATE"}).Where("id = ? AND user_id = ?",targetID,userID).First(&target).Error;err!=nil{return err}
		if target.Revision!=revision||(enabled&&target.RunToken!=""){return diagnostics.Failure("revision_or_run_changed","每日 TODO 配置已变化或同步正在执行",nil)}
		if enabled {
			var c DailyTodoConfig
			if json.Unmarshal([]byte(target.ConfigJSON),&c)!=nil||c.Validate()!=nil||len(c.Habits)==0||!c.ExclusiveConfirmed||!target.ManualVerified{return fmt.Errorf("每日 TODO 首次手动成功并确认唯一执行端后才能开启自动同步")}
			var unresolved int64
			if err:=tx.Model(&model.DailyTodoAttempt{}).Where("target_id = ? AND state IN ?",target.ID,[]string{DailyTodoPendingAttempt,DailyTodoUnknown}).Count(&unresolved).Error;err!=nil{return err}
			if unresolved!=0{return diagnostics.Failure("unconfirmed_receipt","每日 TODO 存在未确认记录",nil)}
		}
		return tx.Model(&target).Updates(map[string]any{"auto_enabled":enabled,"next_run_at":time.Now().UTC()}).Error
	})
}

func(s DailyTodoStore) Claim(ctx context.Context,userID,targetID uint,revision uint64,automatic bool,now time.Time)(model.DailyTodoTarget,error){
	var target model.DailyTodoTarget
	token,err:=DailyTodoUUID();if err!=nil{return target,err}
	err=s.DB.WithContext(ctx).Transaction(func(tx *gorm.DB)error{
		if err:=tx.Clauses(clause.Locking{Strength:"UPDATE"}).Where("id = ? AND user_id = ?",targetID,userID).First(&target).Error;err!=nil{return err}
		if target.Revision!=revision||target.RunToken!=""{return diagnostics.Failure("revision_or_run_changed","每日 TODO 配置已变化或目标正在执行",nil)}
		if automatic&&(!target.AutoEnabled||!target.ManualVerified||target.NextRunAt.After(now)){return diagnostics.Failure("auto_not_due","每日 TODO 自动同步未到执行条件",nil)}
		var unresolved int64
		if err:=tx.Model(&model.DailyTodoAttempt{}).Where("target_id = ? AND state IN ?",target.ID,[]string{DailyTodoPendingAttempt,DailyTodoUnknown}).Count(&unresolved).Error;err!=nil{return err}
		if unresolved!=0{return diagnostics.Failure("unconfirmed_receipt","每日 TODO 存在未确认记录，禁止重发",nil)}
		if err:=tx.Model(&target).Updates(map[string]any{"run_token":token,"run_started_at":now.UTC()}).Error;err!=nil{return err}
		return tx.First(&target,target.ID).Error
	})
	return target,err
}

func(s DailyTodoStore) Release(ctx context.Context,t model.DailyTodoTarget,manualVerified bool,outcome string,next time.Time)error{
	if t.RunToken==""{return diagnostics.Failure("run_lock_missing","每日 TODO 未持有执行权",nil)}
	changes:=map[string]any{"run_token":"","run_started_at":nil,"last_result":outcome,"next_run_at":next.UTC(),"preview_json":""}
	if manualVerified&&outcome=="confirmed"{changes["manual_verified"]=true}
	if outcome=="unknown"{changes["auto_enabled"]=false}
	r:=s.DB.WithContext(ctx).Model(&model.DailyTodoTarget{}).Where("id = ? AND user_id = ? AND run_token = ?",t.ID,t.UserID,t.RunToken).Updates(changes)
	if r.Error!=nil{return r.Error};if r.RowsAffected!=1{return diagnostics.Failure("run_lock_lost","每日 TODO 执行权已失效",nil)};return nil
}

func(s DailyTodoStore) Bindings(ctx context.Context,t model.DailyTodoTarget)([]model.DailyTodoBinding,error){
	var rows []model.DailyTodoBinding
	err:=s.DB.WithContext(ctx).Where("target_id = ?",t.ID).Find(&rows).Error
	return rows,err
}

type DailyTodoDBJournal struct{ Store DailyTodoStore; Target model.DailyTodoTarget }

func(j DailyTodoDBJournal) locked(tx *gorm.DB)error{
	var t model.DailyTodoTarget
	if j.Target.RunToken==""{return diagnostics.Failure("run_lock_missing","每日 TODO 未持有执行权",nil)}
	return tx.Clauses(clause.Locking{Strength:"UPDATE"}).Where("id = ? AND user_id = ? AND run_token = ?",j.Target.ID,j.Target.UserID,j.Target.RunToken).First(&t).Error
}

func(j DailyTodoDBJournal) Begin(ctx context.Context,item DailyTodoMutation,token string)error{
	raw,err:=json.Marshal(item);if err!=nil{return err}
	op:=item.Operation
	return j.Store.DB.WithContext(ctx).Transaction(func(tx *gorm.DB)error{
		if err:=j.locked(tx);err!=nil{return err}
		return tx.Create(&model.DailyTodoAttempt{TargetID:j.Target.ID,HabitID:op.Key.HabitID,OccurrenceKey:op.Key.Occurrence,Date:item.Date,RunToken:j.Target.RunToken,ClientToken:token,Action:op.Action,OperationJSON:string(raw),RecordID:op.RecordID,State:DailyTodoPendingAttempt}).Error
	})
}

func(j DailyTodoDBJournal) Finish(ctx context.Context,item DailyTodoMutation,token string,receipt DailyTodoReceipt)error{
	op:=item.Operation
	return j.Store.DB.WithContext(ctx).Transaction(func(tx *gorm.DB)error{
		if err:=j.locked(tx);err!=nil{return err}
		if receipt.State!=DailyTodoConfirmed&&receipt.State!=DailyTodoRejected&&receipt.State!=DailyTodoUnknown{return diagnostics.Failure("invalid_receipt_state","每日 TODO 回执状态无效",nil)}
		if receipt.State==DailyTodoConfirmed{
			if !todoIdentifier(receipt.RecordID)||(op.RecordID!=""&&op.RecordID!=receipt.RecordID){return fmt.Errorf("每日 TODO 回执记录 ID 无效")}
			// Existing bindings may never silently move to a different record.
			var existing model.DailyTodoBinding
			err:=tx.Where("target_id = ? AND habit_id = ? AND occurrence_key = ?",j.Target.ID,op.Key.HabitID,op.Key.Occurrence).First(&existing).Error
			if errors.Is(err,gorm.ErrRecordNotFound){
				if err:=tx.Create(&model.DailyTodoBinding{TargetID:j.Target.ID,HabitID:op.Key.HabitID,OccurrenceKey:op.Key.Occurrence,Date:item.Date,RecordID:receipt.RecordID}).Error;err!=nil{return err}
			}else if err!=nil{return err}else if existing.RecordID!=receipt.RecordID||existing.Date!=item.Date{return diagnostics.Failure("record_binding_conflict","每日 TODO 原行绑定冲突",nil)}
		}
		r:=tx.Model(&model.DailyTodoAttempt{}).Where("target_id = ? AND run_token = ? AND client_token = ? AND state = ?",j.Target.ID,j.Target.RunToken,token,DailyTodoPendingAttempt).Updates(map[string]any{"state":receipt.State,"record_id":receipt.RecordID})
		if r.Error!=nil{return r.Error};if r.RowsAffected!=1{return fmt.Errorf("每日 TODO 回执不存在或已处理")};return nil
	})
}

func(s DailyTodoStore) Due(ctx context.Context,now time.Time)([]model.DailyTodoTarget,error){
	var targets []model.DailyTodoTarget
	err:=s.DB.WithContext(ctx).Where("auto_enabled = ? AND manual_verified = ? AND run_token = '' AND next_run_at <= ?",true,true,now.UTC()).Order("next_run_at, id").Limit(100).Find(&targets).Error
	return targets,err
}

// ConfirmReconciled commits an explicitly verified remote record for an
// unresolved attempt. The service must first verify the current remote fields.
// It never reissues the original mutation. Config revisions cannot change
// while unresolved attempts exist.
func(s DailyTodoStore) ConfirmReconciled(ctx context.Context,userID,targetID,attemptID uint,revision uint64,recordID string)error{
	if !todoIdentifier(recordID){return fmt.Errorf("每日 TODO 原行 ID 无效")}
	return s.DB.WithContext(ctx).Transaction(func(tx *gorm.DB)error{
		var target model.DailyTodoTarget
		if err:=tx.Clauses(clause.Locking{Strength:"UPDATE"}).Where("id = ? AND user_id = ?",targetID,userID).First(&target).Error;err!=nil{return err}
		if target.Revision!=revision||target.RunToken!=""{return fmt.Errorf("每日 TODO 配置已变化或执行权尚未释放")}
		var a model.DailyTodoAttempt
		if err:=tx.Where("id = ? AND target_id = ? AND state IN ?",attemptID,targetID,[]string{DailyTodoPendingAttempt,DailyTodoUnknown}).First(&a).Error;err!=nil{return err}
		if a.RecordID!=""&&a.RecordID!=recordID{return fmt.Errorf("每日 TODO 核对记录与原始回执不一致")}
		var existing model.DailyTodoBinding
		err:=tx.Where("target_id = ? AND habit_id = ? AND occurrence_key = ?",targetID,a.HabitID,a.OccurrenceKey).First(&existing).Error
		if errors.Is(err,gorm.ErrRecordNotFound){
			if err:=tx.Create(&model.DailyTodoBinding{TargetID:targetID,HabitID:a.HabitID,OccurrenceKey:a.OccurrenceKey,Date:a.Date,RecordID:recordID}).Error;err!=nil{return err}
		}else if err!=nil{return err}else if existing.RecordID!=recordID||existing.Date!=a.Date{return diagnostics.Failure("record_binding_conflict","每日 TODO 原行绑定冲突",nil)}
		r:=tx.Model(&a).Where("state IN ?",[]string{DailyTodoPendingAttempt,DailyTodoUnknown}).Updates(map[string]any{"state":DailyTodoConfirmed,"record_id":recordID})
		if r.Error!=nil{return r.Error};if r.RowsAffected!=1{return fmt.Errorf("每日 TODO 核对结果已变化")};return nil
	})
}
