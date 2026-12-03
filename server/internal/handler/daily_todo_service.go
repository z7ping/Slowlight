package handler

import (
	"context"
	"encoding/json"
	"fmt"
	"time"

	"gorm.io/gorm"
	"slowlight/internal/integration"
	"slowlight/internal/model"
)

const dailyTodoInterval=5*time.Minute

type DailyTodoService struct{ DB *gorm.DB }

type DailyTodoPrepared struct{
	Digest string
	day string
	Items []integration.DailyTodoMutation
	remote *integration.DailyTodoRemote
	snapshot *integration.DailyTodoSnapshot
	config integration.DailyTodoConfig
}

// Preview and Run both use the same server-side projection. A run re-reads
// local and remote facts under the persistent claim before accepting approval.
func(s DailyTodoService) Preview(ctx context.Context,userID,targetID uint,now time.Time)(DailyTodoPrepared,error){
	var target model.DailyTodoTarget
	if err:=s.DB.WithContext(ctx).Where("id = ? AND user_id = ?",targetID,userID).First(&target).Error;err!=nil{return DailyTodoPrepared{},err}
	if target.RunToken!=""{return DailyTodoPrepared{},fmt.Errorf("每日 TODO 目标正在执行或需核对上次结果")}
	return s.prepare(ctx,target,now)
}

func(s DailyTodoService) prepare(ctx context.Context,target model.DailyTodoTarget,now time.Time)(DailyTodoPrepared,error){
	var p DailyTodoPrepared
	if err:=json.Unmarshal([]byte(target.ConfigJSON),&p.config);err!=nil{return p,fmt.Errorf("每日 TODO 配置无效")}
	if err:=p.config.Validate();err!=nil{return p,err}
	if len(p.config.Habits)==0{return p,fmt.Errorf("每日 TODO 尚未启用习惯")}
	db:=s.DB.WithContext(ctx)
	var user model.User
	if err:=db.Select("timezone").First(&user,target.UserID).Error;err!=nil{return p,err}
	loc:=model.UserLocation(user.Timezone)
	today:=habitCivilDay(now.In(loc))
	from,through:=today.Format("2006-01-02"),today.AddDate(0,0,p.config.WindowDays-1).Format("2006-01-02")
	enabled:=map[uint]integration.DailyTodoHabitConfig{}
	ids:=make([]uint,0,len(p.config.Habits))
	for _,h:=range p.config.Habits{enabled[h.HabitID]=h;ids=append(ids,h.HabitID)}
	// Distinguish explicitly deleted owned habits from missing/foreign IDs.
	// Only the former can produce cancellation candidates.
	var owned []model.Habit
	if err:=db.Unscoped().Where("user_id = ? AND id IN ?",target.UserID,ids).Find(&owned).Error;err!=nil{return p,err}
	if len(owned)!=len(ids){return p,fmt.Errorf("每日 TODO 存在无法确认归属的习惯")}
	active:=[]dailyTodoHabitSelection{}
	for _,h:=range owned{if !h.DeletedAt.Valid{active=append(active,dailyTodoHabitSelection{HabitID:h.ID,Title:enabled[h.ID].Title})}}
	var slots []dailyTodoSlot
	if p.config.CategoryField!=""{
		spec,_:=resolveTagLinkSpec("habit")
		h:=NewTagLinksHandler(db)
		for _,selection:=range active{
			cfg:=enabled[selection.HabitID]
			if cfg.Category!=""{continue}
			tags,err:=h.list(db,spec,selection.HabitID,target.UserID);if err!=nil{return p,err}
			if len(tags)>1{return p,fmt.Errorf("每日 TODO 习惯 %d 存在多个分类，请确认飞书分类映射",selection.HabitID)}
			if len(tags)==1{cfg.Category=tags[0].Name}
			enabled[selection.HabitID]=cfg
		}
	}
	if len(active)>0{
		var err error
		slots,err=loadDailyTodoSlots(db,target.UserID,active,from,through,now,false)
		if err!=nil{return p,err}
	}
	store:=integration.DailyTodoStore{DB:s.DB}
	bindings,err:=store.Bindings(ctx,target);if err!=nil{return p,err}
	remote,err:=integration.NewDailyTodoRemote(ctx,integration.NewHandler(db),target.UserID,target.AppToken,target.TableID);if err!=nil{return p,err}
	snapshot,err:=remote.Snapshot(ctx);if err!=nil{return p,err}
	_,states,err:=integration.ResolveDailyTodoFields(snapshot,p.config.Mapping.FieldTypes,p.config.Mapping.StatusField,p.config.Mapping.StatusOptionIDs);if err!=nil{return p,err}
	input:=integration.DailyTodoPlanInput{Today:from,Bindings:map[integration.DailyTodoKey]string{}}
	dates:=map[integration.DailyTodoKey]string{}
	for _,b:=range bindings{input.Bindings[integration.DailyTodoKey{HabitID:b.HabitID,Occurrence:b.OccurrenceKey}]=b.RecordID}
	m:=p.config.Mapping
	for _,slot:=range slots{
		date,err:=time.ParseInLocation("2006-01-02",slot.Date,loc);if err!=nil{return p,err}
		state:=integration.DailyTodoPending;if slot.Completed{state=integration.DailyTodoCompleted}
		fields:=map[string]any{m.TitleField:slot.Title,m.DateField:date.UnixMilli(),m.StatusField:states[state]}
		if slot.HasPlan{
			if p.config.TimeField!=""{fields[p.config.TimeField]=slot.PlannedTime}
			if p.config.DurationField!=""{fields[p.config.DurationField]=slot.DurationMin}
			if p.config.CategoryField!=""{fields[p.config.CategoryField]=enabled[slot.Key.HabitID].Category}
		}
		input.Desired=append(input.Desired,integration.DailyTodoOccurrence{Key:slot.Key,Date:slot.Date,Title:slot.Title,State:state,Fields:fields})
		dates[slot.Key]=slot.Date
	}
	for _,b:=range bindings{
		key:=integration.DailyTodoKey{HabitID:b.HabitID,Occurrence:b.OccurrenceKey}
		// Never interpret a disabled habit or a row outside the current
		// complete window as removal. Only cancel future, previously bound rows.
		if _,ok:=enabled[b.HabitID];ok&&b.Date>from&&b.Date<=through&&dates[key]==""{
			input.Removals=append(input.Removals,integration.DailyTodoRemoval{Key:key,Date:b.Date})
			dates[key]=b.Date
		}
	}
	ops,err:=integration.PreviewDailyTodoSnapshot(snapshot,m,input,loc);if err!=nil{return p,err}
	for _,op:=range ops{p.Items=append(p.Items,integration.DailyTodoMutation{Operation:op,Date:dates[op.Key]})}
	p.day=from
	p.Digest,err=integration.DailyTodoPlanDigest(target.ID,target.Revision,from,p.Items)
	if err!=nil{return p,err}
	p.remote,p.snapshot=remote,snapshot
	return p,nil
}

// Run accepts a digest for manual execution. Automatic execution is allowed
// only by the store's verified/enabled/due guard and uses the fresh plan.
func(s DailyTodoService) Run(ctx context.Context,userID,targetID uint,revision uint64,approved string,automatic bool,now time.Time)(integration.DailyTodoExecutionResult,error){
	return s.run(ctx,userID,targetID,revision,approved,automatic,now,nil)
}

// PreviewRetry and RunRetry select only the latest explicitly rejected
// attempts; a fresh plan supplies the values instead of replaying old payloads.
func(s DailyTodoService) PreviewRetry(ctx context.Context,userID,targetID uint,now time.Time,attemptIDs []uint)(DailyTodoPrepared,error){
	var target model.DailyTodoTarget
	if err:=s.DB.WithContext(ctx).Where("id = ? AND user_id = ?",targetID,userID).First(&target).Error;err!=nil{return DailyTodoPrepared{},err}
	if target.RunToken!=""{return DailyTodoPrepared{},fmt.Errorf("每日 TODO 目标正在执行")}
	p,err:=s.prepare(ctx,target,now);if err!=nil{return p,err}
	err=s.filterRetry(ctx,target,&p,attemptIDs)
	return p,err
}
func(s DailyTodoService) RunRetry(ctx context.Context,userID,targetID uint,revision uint64,approved string,now time.Time,attemptIDs []uint)(integration.DailyTodoExecutionResult,error){
	if len(attemptIDs)==0{return integration.DailyTodoExecutionResult{},fmt.Errorf("每日 TODO 未选择失败行")}
	return s.run(ctx,userID,targetID,revision,approved,false,now,attemptIDs)
}
func(s DailyTodoService) filterRetry(ctx context.Context,target model.DailyTodoTarget,p *DailyTodoPrepared,attemptIDs []uint)error{
	if len(attemptIDs)==0||len(attemptIDs)>1000{return fmt.Errorf("每日 TODO 失败行选择无效")}
	db:=s.DB.WithContext(ctx)
	var attempts []model.DailyTodoAttempt
	if err:=db.Where("target_id = ? AND id IN ? AND state = ?",target.ID,attemptIDs,integration.DailyTodoRejected).Find(&attempts).Error;err!=nil{return err}
	if len(attempts)!=len(attemptIDs){return fmt.Errorf("每日 TODO 存在无效、重复或非明确失败的重试记录")}
	keys:=map[integration.DailyTodoKey]string{}
	for _,a:=range attempts{
		var newer int64
		if err:=db.Model(&model.DailyTodoAttempt{}).Where("target_id = ? AND habit_id = ? AND occurrence_key = ? AND id > ?",target.ID,a.HabitID,a.OccurrenceKey,a.ID).Count(&newer).Error;err!=nil{return err}
		if newer!=0{return fmt.Errorf("每日 TODO 重试记录不是该实例的最新尝试")}
		keys[integration.DailyTodoKey{HabitID:a.HabitID,Occurrence:a.OccurrenceKey}]=a.Date
	}
	items:=make([]integration.DailyTodoMutation,0,len(keys))
	for _,item:=range p.Items{if date,ok:=keys[item.Operation.Key];ok&&date==item.Date{items=append(items,item)}}
	if len(items)!=len(keys){return fmt.Errorf("每日 TODO 部分失败实例已不在当前预览范围")}
	p.Items=items
	digest,err:=integration.DailyTodoPlanDigest(target.ID,target.Revision,p.day,p.Items);if err!=nil{return err}
	p.Digest=digest
	return nil
}
func(s DailyTodoService) run(ctx context.Context,userID,targetID uint,revision uint64,approved string,automatic bool,now time.Time,attemptIDs []uint)(result integration.DailyTodoExecutionResult,err error){
	store:=integration.DailyTodoStore{DB:s.DB}
	if !automatic&&approved==""{return result,fmt.Errorf("每日 TODO 缺少已确认预览")}
	target,err:=store.Claim(ctx,userID,targetID,revision,automatic,now);if err!=nil{return result,err}
	outcome:="failed"
	defer func(){
		c,cancel:=context.WithTimeout(context.WithoutCancel(ctx),10*time.Second)
		defer cancel()
		if releaseErr:=store.Release(c,target,!automatic&&len(attemptIDs)==0,outcome,time.Now().Add(dailyTodoInterval));releaseErr!=nil&&err==nil{err=releaseErr}
	}()
	p,err:=s.prepare(ctx,target,now);if err!=nil{return result,err}
	if len(attemptIDs)>0{if err:=s.filterRetry(ctx,target,&p,attemptIDs);err!=nil{return result,err}}
	if !p.config.ExclusiveConfirmed{return result,fmt.Errorf("每日 TODO 尚未确认同一批行的唯一执行端")}
	if !automatic&&approved!=p.Digest{return result,fmt.Errorf("每日 TODO 预览已变化，请重新确认")}
	writer,err:=p.remote.Writer(p.snapshot,p.config.Mapping);if err!=nil{return result,err}
	result,err=integration.ExecuteDailyTodoMutations(ctx,p.Items,integration.DailyTodoDBJournal{Store:store,Target:target},writer)
	if result.Unknown>0{outcome="unknown"}else if err==nil&&result.Rejected==0{outcome="confirmed"}else if result.Confirmed>0{outcome="partial"}
	if err==nil&&result.Rejected>0{err=fmt.Errorf("每日 TODO 有明确失败的行，请重新预览后重试")}
	return result,err
}

// StartDailyTodoCron follows the existing server cron pattern. Nothing runs
// until a target has a confirmed manual run and explicit automatic enablement.
// Periodic reconciliation picks up committed habit changes and rolling dates
// without modifying habit write transactions or the standard Feishu workflow.
func StartDailyTodoCron(db *gorm.DB){
	go func(){
		ticker:=time.NewTicker(dailyTodoInterval)
		defer ticker.Stop()
		for now:=range ticker.C{
			ctx,cancel:=context.WithTimeout(context.Background(),30*time.Second)
			targets,err:= (integration.DailyTodoStore{DB:db}).Due(ctx,now)
			cancel()
			if err!=nil{continue}
			for _,t:=range targets{
				runCtx,done:=context.WithTimeout(context.Background(),4*time.Minute)
				_,_= (DailyTodoService{DB:db}).Run(runCtx,t.UserID,t.ID,t.Revision,"",true,time.Now())
				done()
			}
		}
	}()
}

// SaveConfig verifies the real target and selected habit ownership before
// reserving it. It does not grant write permission or enable automatic sync.
func(s DailyTodoService) SaveConfig(ctx context.Context,userID uint,app,table string,revision uint64,c integration.DailyTodoConfig)(model.DailyTodoTarget,error){
	var empty model.DailyTodoTarget
	if userID==0{return empty,fmt.Errorf("每日 TODO 账号未确认")}
	if c.WindowDays==0{c.WindowDays=14}
	if err:=c.Validate();err!=nil{return empty,err}
	db:=s.DB.WithContext(ctx)
	ids:=make([]uint,0,len(c.Habits))
	for _,h:=range c.Habits{ids=append(ids,h.HabitID)}
	var count int64
	if len(ids)>0{if err:=db.Model(&model.Habit{}).Where("user_id = ? AND id IN ?",userID,ids).Count(&count).Error;err!=nil{return empty,err}}
	if count!=int64(len(ids)){return empty,fmt.Errorf("每日 TODO 存在无权访问或已删除的习惯")}
	remote,err:=integration.NewDailyTodoRemote(ctx,integration.NewHandler(db),userID,app,table);if err!=nil{return empty,err}
	snapshot,err:=remote.Snapshot(ctx);if err!=nil{return empty,err}
	if _,_,err:=integration.ResolveDailyTodoFields(snapshot,c.Mapping.FieldTypes,c.Mapping.StatusField,c.Mapping.StatusOptionIDs);err!=nil{return empty,err}
	return (integration.DailyTodoStore{DB:s.DB}).SaveConfig(ctx,userID,app,table,revision,c)
}

// Reconcile verifies the selected remote record against the persisted attempt.
// Absence or mismatching values are not proof that a previous write failed.
func(s DailyTodoService) Reconcile(ctx context.Context,userID,targetID,attemptID uint,revision uint64,recordID string)error{
	db:=s.DB.WithContext(ctx)
	var target model.DailyTodoTarget
	if err:=db.Where("id = ? AND user_id = ?",targetID,userID).First(&target).Error;err!=nil{return err}
	if target.RunToken!=""||target.Revision!=revision{return fmt.Errorf("每日 TODO 执行权尚未释放或配置已变化")}
	var attempt model.DailyTodoAttempt
	if err:=db.Where("id = ? AND target_id = ? AND state IN ?",attemptID,targetID,[]string{integration.DailyTodoPendingAttempt,integration.DailyTodoUnknown}).First(&attempt).Error;err!=nil{return err}
	if attempt.RecordID!=""&&attempt.RecordID!=recordID{return fmt.Errorf("每日 TODO 核对记录与原始回执不一致")}
	var c integration.DailyTodoConfig
	if err:=json.Unmarshal([]byte(target.ConfigJSON),&c);err!=nil{return err}
	if err:=c.Validate();err!=nil{return err}
	var item integration.DailyTodoMutation
	if err:=json.Unmarshal([]byte(attempt.OperationJSON),&item);err!=nil{return err}
	if item.Operation.Key.HabitID!=attempt.HabitID||item.Operation.Key.Occurrence!=attempt.OccurrenceKey||item.Date!=attempt.Date||item.Operation.Action!=attempt.Action{return fmt.Errorf("每日 TODO 持久化执行记录不一致")}
	var user model.User
	if err:=db.Select("timezone").First(&user,userID).Error;err!=nil{return err}
	remote,err:=integration.NewDailyTodoRemote(ctx,integration.NewHandler(db),userID,target.AppToken,target.TableID);if err!=nil{return err}
	snapshot,err:=remote.Snapshot(ctx);if err!=nil{return err}
	if err:=integration.VerifyDailyTodoReceipt(snapshot,c.Mapping,item,recordID,model.UserLocation(user.Timezone));err!=nil{return err}
	return (integration.DailyTodoStore{DB:s.DB}).ConfirmReconciled(ctx,userID,targetID,attemptID,revision,recordID)
}
