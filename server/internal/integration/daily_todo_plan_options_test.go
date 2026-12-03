package integration

import "testing"

func optionsFixture() DailyTodoPlanInput {
	return DailyTodoPlanInput{Today:"2026-12-03",CompleteSnapshot:true,AllowedFields:map[string]bool{"title":true,"status":true,"duration":true},StatusField:"status",StatusValues:map[DailyTodoState]any{DailyTodoPending:"todo",DailyTodoCompleted:"done",DailyTodoCancelled:"cancelled"},Bindings:map[DailyTodoKey]string{}}
}
func optionsDesired(id uint,key,date,title string,state DailyTodoState) DailyTodoOccurrence {
	return DailyTodoOccurrence{Key:DailyTodoKey{id,key},Date:date,Title:title,State:state,Fields:map[string]any{"title":title,"status":optionsFixture().StatusValues[state],"duration":30}}
}
func optionsRow(id string,d DailyTodoOccurrence) DailyTodoRow {return DailyTodoRow{RecordID:id,Date:d.Date,Title:d.Title,State:d.State,Fields:d.Fields}}
func optionsPlan(t *testing.T,in DailyTodoPlanInput) []DailyTodoOperation {t.Helper();ops,err:=PlanDailyTodo(in);if err!=nil{t.Fatal(err)};return ops}

func TestDailyTodoOptionsExplicitCandidateAndCreate(t *testing.T){
	in:=optionsFixture()
	a:=optionsDesired(1,"event:one","2026-12-04","播客",DailyTodoPending)
	b:=optionsDesired(1,"event:two","2026-12-04","播客",DailyTodoPending)
	in.Desired=[]DailyTodoOccurrence{a,b}
	in.Rows=[]DailyTodoRow{optionsRow("rec1",a)}
	ops:=optionsPlan(t,in)
	if len(ops)!=2||ops[0].Action!="conflict"||len(ops[0].Candidates)!=1||ops[0].CanCreate{t.Fatal(ops)}
	in.Choices=[]DailyTodoChoice{{Key:a.Key,Create:true}}
	if _,err:=PlanDailyTodo(in);err==nil{t.Fatal("create bypassed available candidate")}
	in.Choices=[]DailyTodoChoice{{Key:a.Key,RecordID:"rec1"}}
	ops=optionsPlan(t,in)
	if ops[0].Action!="bind"||ops[1].Action!="conflict"||!ops[1].CanCreate{t.Fatal(ops)}
	in.Choices=append(in.Choices,DailyTodoChoice{Key:b.Key,Create:true})
	ops=optionsPlan(t,in)
	if ops[0].Action!="bind"||ops[1].Action!="create"{t.Fatal(ops)}
	in.Bindings[a.Key]="rec1"
	in.Bindings[b.Key]="rec2"
	in.Rows=append(in.Rows,optionsRow("rec2",b));in.Choices=nil
	for _,op:=range optionsPlan(t,in){if op.Action!="unchanged"{t.Fatal(op)}}
}
func TestDailyTodoOptionsRestoreAndSkip(t *testing.T){
	in:=optionsFixture();a:=optionsDesired(1,"day:2026-12-04","2026-12-04","播客",DailyTodoPending)
	cancelled:=optionsDesired(1,a.Key.Occurrence,a.Date,a.Title,DailyTodoCancelled)
	in.Desired=[]DailyTodoOccurrence{a};in.Rows=[]DailyTodoRow{optionsRow("rec1",cancelled)};in.Bindings[a.Key]="rec1"
	if ops:=optionsPlan(t,in);ops[0].Action!="conflict"{t.Fatal(ops)}
	in.Choices=[]DailyTodoChoice{{Key:a.Key,RecordID:"rec1",Restore:true}}
	if ops:=optionsPlan(t,in);ops[0].Action!="update"||len(ops[0].Changes)!=1{t.Fatal(ops)}
	in.Choices=[]DailyTodoChoice{{Key:a.Key,Skip:true}}
	if ops:=optionsPlan(t,in);ops[0].Action!="skip"||len(ops[0].Changes)!=0{t.Fatal(ops)}
	in.Choices=[]DailyTodoChoice{{Key:a.Key,RecordID:"rec2",Restore:true}}
	if _,err:=PlanDailyTodo(in);err==nil{t.Fatal("binding was moved")}
}
func TestDailyTodoOptionsHistoryPreservesOwnedPlanFields(t *testing.T){
	in:=optionsFixture();a:=optionsDesired(1,"day:2026-12-01","2026-12-01","新名称",DailyTodoCompleted);a.Historical=true
	old:=optionsDesired(1,a.Key.Occurrence,a.Date,"旧名称",DailyTodoPending);old.Fields["duration"]=15
	in.Desired=[]DailyTodoOccurrence{a};in.Rows=[]DailyTodoRow{optionsRow("rec1",old)};in.Bindings[a.Key]="rec1"
	ops:=optionsPlan(t,in)
	if ops[0].Action!="update"||len(ops[0].Changes)!=1||ops[0].Changes["status"].After!="done"{t.Fatal(ops)}
	in.Rows[0].Date="2026-12-02"
	if ops:=optionsPlan(t,in);ops[0].Action!="conflict"{t.Fatal(ops)}
}
