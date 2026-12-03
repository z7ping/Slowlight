package integration

import (
	"fmt"
	"reflect"
	"time"
)

// VerifyDailyTodoReceipt is a read-only reconciliation gate. For an unknown
// create without returned ID, the user must explicitly select a record.
// It never assumes absence proves the original request failed.
func VerifyDailyTodoReceipt(snapshot *DailyTodoSnapshot,mapping DailyTodoFieldMapping,item DailyTodoMutation,recordID string,loc *time.Location)error{
	if snapshot==nil||!snapshot.complete||loc==nil||!todoIdentifier(recordID)||!validTodoDate(item.Date){return fmt.Errorf("每日 TODO 核对上下文无效")}
	op:=item.Operation
	if op.RecordID!=""&&op.RecordID!=recordID{return fmt.Errorf("每日 TODO 核对记录与原行不一致")}
	if op.Action!="create"&&op.Action!="update"&&op.Action!="cancel"&&op.Action!="bind"{return fmt.Errorf("每日 TODO 不支持核对此操作")}
	names,_,err:=ResolveDailyTodoFields(snapshot,mapping.FieldTypes,mapping.StatusField,mapping.StatusOptionIDs);if err!=nil{return err}
	for _,row:=range snapshot.Records{
		if row.ID!=recordID{continue}
		date,err:=todoRecordValue(row,names[mapping.DateField],mapping.FieldTypes[mapping.DateField])
		millis,ok:=date.(float64)
		if err!=nil||!ok||time.UnixMilli(int64(millis)).In(loc).Format("2006-01-02")!=item.Date{return fmt.Errorf("每日 TODO 核对日期不一致")}
		for id,change:=range op.Changes{
			name,ok:=names[id];if !ok{return fmt.Errorf("每日 TODO 核对字段已失效")}
			actual,ae:=todoRecordValue(row,name,mapping.FieldTypes[id])
			expected,ee:=todoExpectedValue(change.After,mapping.FieldTypes[id])
			if ae!=nil||ee!=nil||!reflect.DeepEqual(actual,expected){return fmt.Errorf("每日 TODO 当前原行与写入目标不一致")}
		}
		return nil
	}
	return fmt.Errorf("每日 TODO 尚未找到已确认的原行，禁止盲目重发")
}
