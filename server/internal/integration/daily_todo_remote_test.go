package integration

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"testing"
)

func todoWriteFixture(t *testing.T)(*DailyTodoSnapshot,DailyTodoFieldMapping){
	t.Helper()
	var fields []DailyTodoField
	if err:=json.Unmarshal([]byte(`[{"field_id":"fldTitle","field_name":"标题","type":1},{"field_id":"fldDate","field_name":"日期","type":5},{"field_id":"fldStatus","field_name":"状态","type":3,"property":{"options":[{"id":"opt1","name":"todo"},{"id":"opt2","name":"done"},{"id":"opt3","name":"cancelled"}]}}]`),&fields);err!=nil{t.Fatal(err)}
	var row DailyTodoRemoteRecord
	if err:=json.Unmarshal([]byte(`{"record_id":"rec1","fields":{"标题":"播客","日期":1796342400000,"状态":"todo","备注":"外部内容"}}`),&row);err!=nil{t.Fatal(err)}
	return &DailyTodoSnapshot{Fields:fields,Records:[]DailyTodoRemoteRecord{row},complete:true},DailyTodoFieldMapping{TitleField:"fldTitle",DateField:"fldDate",StatusField:"fldStatus",FieldTypes:map[string]int{"fldTitle":1,"fldDate":5,"fldStatus":3},StatusOptionIDs:map[DailyTodoState]string{DailyTodoPending:"opt1",DailyTodoCompleted:"opt2",DailyTodoCancelled:"opt3"}}
}
func todoWriteItem(action,record string)DailyTodoMutation{
	return DailyTodoMutation{Date:"2026-12-04",Operation:DailyTodoOperation{Key:DailyTodoKey{HabitID:1,Occurrence:"day:2026-12-04"},Action:action,RecordID:record,Changes:map[string]DailyTodoChange{"fldStatus":{Before:"todo",After:"done"}}}}
}
func TestDailyTodoRemoteCreateRequiresReadback(t *testing.T){
	snapshot,mapping:=todoWriteFixture(t)
	for _,readback:=range []string{"done","todo"}{
		calls:=0
		token:="12345678-1234-4123-8123-123456789012"
		r:=&DailyTodoRemote{token:"secret",app:"base",table:"tbl",client:&http.Client{Transport:todoTransport(func(req *http.Request)(*http.Response,error){
			calls++
			if req.Header.Get("Authorization")!="Bearer secret"{t.Fatal("missing authorization")}
			if calls==1{
				if req.Method!=http.MethodPost||req.URL.Query().Get("client_token")!=token{t.Fatal(req.Method,req.URL)}
				var body struct{Fields map[string]any}
				if err:=json.NewDecoder(req.Body).Decode(&body);err!=nil||len(body.Fields)!=1||body.Fields["状态"]!="done"{t.Fatal(body,err)}
				return todoResponse(200,`{"code":0,"data":{"record":{"record_id":"rec2"}}}`),nil
			}
			if req.Method!=http.MethodGet||req.URL.Path!="/open-apis/bitable/v1/apps/base/tables/tbl/records/rec2"{t.Fatal(req.Method,req.URL)}
			return todoResponse(200,fmt.Sprintf(`{"code":0,"data":{"record":{"record_id":"rec2","fields":{"状态":%q}}}}`,readback)),nil
		})}}
		writer,err:=r.Writer(snapshot,mapping);if err!=nil{t.Fatal(err)}
		receipt:=writer(context.Background(),todoWriteItem("create",""),token)
		want:=DailyTodoUnknown;if readback=="done"{want=DailyTodoConfirmed}
		if calls!=2||receipt.State!=want||receipt.RecordID!="rec2"{t.Fatal(calls,receipt,want)}
	}
}
func TestDailyTodoRemoteRejectsExternalChangeBeforeUpdate(t *testing.T){
	snapshot,mapping:=todoWriteFixture(t)
	calls:=0
	r:=&DailyTodoRemote{token:"secret",app:"base",table:"tbl",client:&http.Client{Transport:todoTransport(func(req *http.Request)(*http.Response,error){
		calls++
		if req.Method!=http.MethodGet{t.Fatal("external change overwritten")}
		return todoResponse(200,`{"code":0,"data":{"record":{"record_id":"rec1","fields":{"标题":"其他人修改","日期":1796342400000,"状态":"todo"}}}}`),nil
	})}}
	writer,err:=r.Writer(snapshot,mapping);if err!=nil{t.Fatal(err)}
	receipt:=writer(context.Background(),todoWriteItem("update","rec1"),"unused")
	if calls!=1||receipt.State!=DailyTodoRejected{t.Fatal(calls,receipt)}
	item:=todoWriteItem("update","rec1");item.Operation.Changes["unowned"]=DailyTodoChange{After:"bad"}
	if got:=writer(context.Background(),item,"unused");got.State!=DailyTodoRejected||calls!=1{t.Fatal(got,calls)}
}
func TestDailyTodoRemoteDistinguishesKnownRejectionFromUnknown(t *testing.T){
	snapshot,mapping:=todoWriteFixture(t)
	for _,tc:=range []struct{body string;want string}{{`{"code":1254060}`,DailyTodoRejected},{`{"code":1255006}`,DailyTodoUnknown},{`{"code":0}`,DailyTodoUnknown},{`{`,DailyTodoUnknown}}{
		r:=&DailyTodoRemote{token:"secret",app:"base",table:"tbl",client:&http.Client{Transport:todoTransport(func(req *http.Request)(*http.Response,error){return todoResponse(200,tc.body),nil})}}
		writer,err:=r.Writer(snapshot,mapping);if err!=nil{t.Fatal(err)}
		if got:=writer(context.Background(),todoWriteItem("create",""),"12345678-1234-4123-8123-123456789012");got.State!=tc.want{t.Fatal(tc,got)}
	}
}
