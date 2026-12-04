package integration

import (
	"testing"
	"slowlight/internal/model"
)

func TestDailyTodoSavedOverview(t *testing.T) {
	target:=model.DailyTodoTarget{Revision:3,ConfigJSON:`{"WindowDays":1,"Habits":[{"HabitID":1},{"HabitID":2}]}`,DisplayJSON:`{"table_name":"每日TODO"}`,PreviewJSON:`{"revision":3,"state":"blocked","count":3}`,LastResult:"confirmed",ManualVerified:true}
	o,err:=DailyTodoSavedOverview(target,0)
	if err!=nil||o.TableName!="每日TODO"||o.HabitCount!=2||o.WindowDays!=1||o.State!="blocked"||o.ProblemCount!=3{t.Fatal(o,err)}
	o,err=DailyTodoSavedOverview(target,1)
	if err!=nil||o.State!="unknown"{t.Fatal(o,err)}
	target.Revision=4;target.ManualVerified=false
	o,err=DailyTodoSavedOverview(target,0)
	if err!=nil||o.State!="saved"||o.ProblemCount!=0{t.Fatal(o,err)}
}
