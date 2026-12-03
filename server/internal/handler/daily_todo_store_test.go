package handler

import (
	"context"
	"testing"
	"time"

	"slowlight/internal/integration"
	"slowlight/internal/model"
)

func TestDailyTodoStoreClaimAndRecovery(t *testing.T){
	db,_,userID:=setupHabitTest(t)
	other:=createTestUser(t,db)
	store:=integration.DailyTodoStore{DB:db}
	ctx:=context.Background()
	now:=time.Now().UTC()
	c:=integration.DailyTodoConfig{WindowDays:14,ExclusiveConfirmed:true,Habits:[]integration.DailyTodoHabitConfig{{HabitID:1}},Mapping:integration.DailyTodoFieldMapping{TitleField:"fldTitle",DateField:"fldDate",StatusField:"fldStatus",FieldTypes:map[string]int{"fldTitle":1,"fldDate":5,"fldStatus":3},StatusOptionIDs:map[integration.DailyTodoState]string{integration.DailyTodoPending:"opt1",integration.DailyTodoCompleted:"opt2",integration.DailyTodoCancelled:"opt3"}}}
	target,err:=store.SaveConfig(ctx,userID,uniqueName("base"),uniqueName("table"),0,c)
	if err!=nil||target.Revision!=1{t.Fatal(target,err)}
	if _,err=store.SaveConfig(ctx,other.ID,target.AppToken,target.TableID,1,c);err==nil{t.Fatal("target shared across accounts")}
	if err=store.SetAuto(ctx,userID,target.ID,1,true);err==nil{t.Fatal("auto enabled without verified manual run")}
	claimed,err:=store.Claim(ctx,userID,target.ID,1,false,now);if err!=nil{t.Fatal(err)}
	if _,err=store.Claim(ctx,userID,target.ID,1,false,now);err==nil{t.Fatal("parallel claim accepted")}
	j:=integration.DailyTodoDBJournal{Store:store,Target:claimed}
	item:=integration.DailyTodoMutation{Date:"2026-12-04",Operation:integration.DailyTodoOperation{Key:integration.DailyTodoKey{HabitID:1,Occurrence:"day:2026-12-04"},Action:"bind",RecordID:"rec1"}}
	token,err:=integration.DailyTodoUUID();if err!=nil{t.Fatal(err)}
	if err=j.Begin(ctx,item,token);err!=nil{t.Fatal(err)}
	if err=j.Finish(ctx,item,token,integration.DailyTodoReceipt{State:integration.DailyTodoConfirmed,RecordID:"rec1"});err!=nil{t.Fatal(err)}
	if err=store.Release(ctx,claimed,true,"confirmed",now);err!=nil{t.Fatal(err)}
	if err=store.SetAuto(ctx,userID,target.ID,1,true);err!=nil{t.Fatal(err)}
	if _,err=store.Claim(ctx,other.ID,target.ID,1,true,time.Now().Add(time.Minute));err==nil{t.Fatal("foreign claim accepted")}
	claimed,err=store.Claim(ctx,userID,target.ID,1,true,time.Now().Add(time.Minute));if err!=nil{t.Fatal(err)}
	j.Target=claimed
	item.Operation.Key.Occurrence="day:2026-12-05";item.Date="2026-12-05";item.Operation.Action="create";item.Operation.RecordID=""
	token,err=integration.DailyTodoUUID();if err!=nil{t.Fatal(err)}
	if err=j.Begin(ctx,item,token);err!=nil{t.Fatal(err)}
	if err=j.Finish(ctx,item,token,integration.DailyTodoReceipt{State:integration.DailyTodoUnknown,RecordID:"rec2"});err!=nil{t.Fatal(err)}
	if err=store.Release(ctx,claimed,false,"unknown",now);err!=nil{t.Fatal(err)}
	if _,err=store.Claim(ctx,userID,target.ID,1,false,now);err==nil{t.Fatal("unknown write did not block re-send")}
	if _,err=store.SaveConfig(ctx,userID,target.AppToken,target.TableID,1,c);err==nil{t.Fatal("unknown write allowed mapping change")}
	var attempt model.DailyTodoAttempt
	if err=db.Where("client_token = ?",token).First(&attempt).Error;err!=nil{t.Fatal(err)}
	if err=store.ConfirmReconciled(ctx,userID,target.ID,attempt.ID,1,"rec-wrong");err==nil{t.Fatal("wrong receipt accepted")}
	if err=store.ConfirmReconciled(ctx,userID,target.ID,attempt.ID,1,"rec2");err!=nil{t.Fatal(err)}
	bindings,err:=store.Bindings(ctx,target);if err!=nil||len(bindings)!=2{t.Fatal(bindings,err)}
	target,err=store.SaveConfig(ctx,userID,target.AppToken,target.TableID,1,c)
	if err!=nil||target.Revision!=2||target.AutoEnabled||target.ManualVerified{t.Fatal(target,err)}
	bindings,err=store.Bindings(ctx,target);if err!=nil||len(bindings)!=2{t.Fatal("bindings lost",bindings,err)}
}
