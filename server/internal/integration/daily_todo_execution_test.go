package integration

import (
	"context"
	"errors"
	"regexp"
	"testing"
)

type todoTestJournal struct {
	begun map[string]DailyTodoMutation
	receipts []DailyTodoReceipt
	failBegin, failFinish bool
}

func (j *todoTestJournal) Begin(_ context.Context, item DailyTodoMutation, token string) error {
	if j.failBegin { return errors.New("journal unavailable") }
	if j.begun == nil { j.begun=map[string]DailyTodoMutation{} }
	if _, exists:=j.begun[token]; exists { return errors.New("duplicate token") }
	j.begun[token]=item
	return nil
}
func (j *todoTestJournal) Finish(ctx context.Context, _ DailyTodoMutation, token string, receipt DailyTodoReceipt) error {
	if ctx.Err()!=nil || j.failFinish { return errors.New("finish failed") }
	if _,ok:=j.begun[token];!ok{return errors.New("not journaled")}
	j.receipts=append(j.receipts,receipt)
	return nil
}
func todoExecItem(id uint,action,record string) DailyTodoMutation {
	item:=DailyTodoMutation{Date:"2026-12-04",Operation:DailyTodoOperation{Key:DailyTodoKey{HabitID:id,Occurrence:"day:2026-12-04"},Action:action,RecordID:record}}
	if action=="create"||action=="update"||action=="cancel"{item.Operation.Changes=map[string]DailyTodoChange{"status":{Before:"todo",After:"done"}}}
	return item
}
func TestDailyTodoExecutionJournalBeforeWrite(t *testing.T){
	j:=&todoTestJournal{}
	items:=[]DailyTodoMutation{todoExecItem(1,"bind","rec1"),todoExecItem(2,"create",""),todoExecItem(3,"unchanged","rec3"),todoExecItem(4,"update","rec4")}
	calls:=0
	result,err:=ExecuteDailyTodoMutations(context.Background(),items,j,func(_ context.Context,item DailyTodoMutation,token string)DailyTodoReceipt{
		calls++
		if _,ok:=j.begun[token];!ok{t.Fatal("remote write before durable journal")}
		if !regexp.MustCompile("^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$").MatchString(token){t.Fatal("invalid client token")}
		if item.Operation.Action=="create"{return DailyTodoReceipt{State:DailyTodoConfirmed,RecordID:"rec2"}}
		return DailyTodoReceipt{State:DailyTodoConfirmed,RecordID:item.Operation.RecordID}
	})
	if err!=nil||calls!=2||result.Confirmed!=3||result.Unchanged!=1||len(j.receipts)!=3{t.Fatal(result,err,calls,j.receipts)}
}
func TestDailyTodoExecutionUnknownStopsAndRejectionContinues(t *testing.T){
	j:=&todoTestJournal{}
	items:=[]DailyTodoMutation{todoExecItem(1,"create",""),todoExecItem(2,"create",""),todoExecItem(3,"create",""),todoExecItem(4,"create","")}
	calls:=0
	result,err:=ExecuteDailyTodoMutations(context.Background(),items,j,func(_ context.Context,_ DailyTodoMutation,_ string)DailyTodoReceipt{
		calls++
		switch calls{case 1:return DailyTodoReceipt{State:DailyTodoConfirmed,RecordID:"rec1"};case 2:return DailyTodoReceipt{State:DailyTodoRejected};default:return DailyTodoReceipt{State:DailyTodoUnknown}}
	})
	if err==nil||calls!=3||result.Confirmed!=1||result.Rejected!=1||result.Unknown!=1||len(j.receipts)!=3{t.Fatal(result,err,calls)}
}
func TestDailyTodoExecutionPersistenceFailure(t *testing.T){
	for _,j:=range []*todoTestJournal{{failBegin:true},{failFinish:true}}{
		calls:=0
		result,err:=ExecuteDailyTodoMutations(context.Background(),[]DailyTodoMutation{todoExecItem(1,"create",""),todoExecItem(2,"create","")},j,func(_ context.Context,_ DailyTodoMutation,_ string)DailyTodoReceipt{calls++;return DailyTodoReceipt{State:DailyTodoConfirmed,RecordID:"rec1"}})
		if err==nil||j.failBegin&&calls!=0||j.failFinish&&(calls!=1||result.Unknown!=1){t.Fatal(result,err,calls)}
	}
}
func TestDailyTodoExecutionRejectsConflictsAndWrongRecord(t *testing.T){
	j:=&todoTestJournal{}
	calls:=0
	writer:=func(_ context.Context,_ DailyTodoMutation,_ string)DailyTodoReceipt{calls++;return DailyTodoReceipt{State:DailyTodoConfirmed,RecordID:"rec-wrong"}}
	for _,items:=range [][]DailyTodoMutation{{todoExecItem(1,"conflict","")},{todoExecItem(1,"update","rec1"),todoExecItem(2,"bind","rec1")}}{
		if _,err:=ExecuteDailyTodoMutations(context.Background(),items,j,writer);err==nil||calls!=0{t.Fatal("unsafe plan accepted")}
	}
	result,err:=ExecuteDailyTodoMutations(context.Background(),[]DailyTodoMutation{todoExecItem(1,"update","rec1")},j,writer)
	if err==nil||result.Unknown!=1||len(j.receipts)!=1||j.receipts[0].State!=DailyTodoUnknown{t.Fatal(result,err,j.receipts)}
}
func TestDailyTodoDigestInvalidatesChangedPlan(t *testing.T){
	a,b:=todoExecItem(1,"create",""),todoExecItem(2,"create","")
	first,err:=DailyTodoPlanDigest(1,1,"2026-12-03",[]DailyTodoMutation{a,b});if err!=nil{t.Fatal(err)}
	second,err:=DailyTodoPlanDigest(1,1,"2026-12-03",[]DailyTodoMutation{b,a});if err!=nil||first!=second{t.Fatal(first,second,err)}
	changed,err:=DailyTodoPlanDigest(1,2,"2026-12-03",[]DailyTodoMutation{a,b});if err!=nil||first==changed{t.Fatal("revision did not invalidate digest")}
	a.Operation.Changes["status"]=DailyTodoChange{Before:"todo",After:"cancelled"}
	changed,err=DailyTodoPlanDigest(1,1,"2026-12-03",[]DailyTodoMutation{a,b});if err!=nil||first==changed{t.Fatal("operation did not invalidate digest")}
}
func TestDailyTodoExecutionFinishesAfterCancellation(t *testing.T){
	ctx,cancel:=context.WithCancel(context.Background())
	j:=&todoTestJournal{}
	result,err:=ExecuteDailyTodoMutations(ctx,[]DailyTodoMutation{todoExecItem(1,"create","")},j,func(_ context.Context,_ DailyTodoMutation,_ string)DailyTodoReceipt{cancel();return DailyTodoReceipt{State:DailyTodoConfirmed,RecordID:"rec1"}})
	if err!=nil||result.Confirmed!=1||len(j.receipts)!=1{t.Fatal(result,err)}
}
