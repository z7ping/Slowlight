package integration

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/url"
	"reflect"
	"strings"
	"time"

	"slowlight/internal/diagnostics"
)

// DailyTodoRemote uses the existing Feishu credentials and snapshot adapter.
// All endpoints are fixed to Feishu; no caller-supplied host is accepted.
type DailyTodoRemote struct {
	client *http.Client
	token, app, table string
}

func NewDailyTodoRemote(ctx context.Context, h *Handler, userID uint, app, table string) (*DailyTodoRemote,error) {
	if !todoIdentifier(table){return nil,fmt.Errorf("每日 TODO 目标无效")}
	return newDailyTodoRemote(ctx,h,userID,app,table)
}

func NewDailyTodoDiscoveryRemote(ctx context.Context,h *Handler,userID uint,app string)(*DailyTodoRemote,error){
	return newDailyTodoRemote(ctx,h,userID,app,"")
}

func newDailyTodoRemote(ctx context.Context, h *Handler, userID uint, app, table string) (*DailyTodoRemote,error) {
	if !todoIdentifier(app){return nil,fmt.Errorf("每日 TODO 目标无效")}
	credentials,err:=h.getCredentials(userID,"feishu")
	if err!=nil{return nil,diagnostics.Failure("feishu_credentials_read","每日 TODO 无法读取飞书凭据",err)}
	id,_:=credentials["app_id"].(string)
	secret,_:=credentials["app_secret"].(string)
	if strings.TrimSpace(id)==""||strings.TrimSpace(secret)==""{return nil,fmt.Errorf("每日 TODO 飞书凭据未配置")}
	client:=&http.Client{Timeout:15*time.Second,CheckRedirect:func(*http.Request,[]*http.Request)error{return http.ErrUseLastResponse}}
	body,err:=json.Marshal(map[string]string{"app_id":id,"app_secret":secret});if err!=nil{return nil,err}
	req,err:=http.NewRequestWithContext(ctx,http.MethodPost,"https://open.feishu.cn/open-apis/auth/v3/tenant_access_token/internal",bytes.NewReader(body));if err!=nil{return nil,err}
	req.Header.Set("Content-Type","application/json")
	resp,err:=client.Do(req);if err!=nil{return nil,diagnostics.ProviderFailure("feishu","authorize","每日 TODO 飞书授权请求失败",0,nil,"",err)}
	defer resp.Body.Close()
	var data struct{Code *int `json:"code"`;Token string `json:"tenant_access_token"`}
	if err:=decodeFeishuResponse(resp,&data);err!=nil||data.Code==nil||*data.Code!=0||strings.TrimSpace(data.Token)==""{return nil,diagnostics.ProviderFailure("feishu","authorize","每日 TODO 飞书授权失败",resp.StatusCode,data.Code,resp.Header.Get("X-Tt-Logid"),err)}
	return &DailyTodoRemote{client:client,token:data.Token,app:app,table:table},nil
}
// Tables is read-only discovery. A table ID is still mandatory for fields and records.
func(r *DailyTodoRemote) Tables(ctx context.Context)([]DailyTodoTable,error){
	return readDailyTodoTables(ctx,r.client,r.token,r.app)
}
func(r *DailyTodoRemote) Fields(ctx context.Context)([]DailyTodoField,error){
	return readDailyTodoFields(ctx,r.client,r.token,r.app,r.table)
}
func(r *DailyTodoRemote) Snapshot(ctx context.Context)(*DailyTodoSnapshot,error){
	return readDailyTodoSnapshot(ctx,r.client,r.token,r.app,r.table)
}
func(r *DailyTodoRemote) recordURL(id string)string{
	base:="https://open.feishu.cn/open-apis/bitable/v1/apps/"+r.app+"/tables/"+r.table+"/records"
	if id!=""{base+="/"+id};return base
}

type dailyTodoRecordResponse struct{
	Code *int `json:"code"`
	Data *struct{Record DailyTodoRemoteRecord `json:"record"`} `json:"data"`
}

func(r *DailyTodoRemote) requestRecord(ctx context.Context,method,endpoint string,fields map[string]any)(dailyTodoRecordResponse,int,error){
	var out dailyTodoRecordResponse
	var body []byte
	var err error
	if fields!=nil{body,err=json.Marshal(map[string]any{"fields":fields});if err!=nil{return out,0,err}}
	req,err:=http.NewRequestWithContext(ctx,method,endpoint,bytes.NewReader(body));if err!=nil{return out,0,err}
	req.Header.Set("Authorization","Bearer "+r.token)
	if fields!=nil{req.Header.Set("Content-Type","application/json")}
	started:=time.Now()
	operation:="read_record";if method==http.MethodPost{operation="create_record"}else if method==http.MethodPut{operation="update_record"}
	resp,err:=r.client.Do(req);if err!=nil{
		failure:=diagnostics.ProviderFailure("feishu",operation,"每日 TODO 飞书记录请求失败",0,nil,"",err)
		diagnostics.ForContext(ctx).With(diagnostics.ErrorAttrs(failure)...).Warn("飞书记录请求失败","event.name","feishu.record.request.failed","duration_ms",time.Since(started).Milliseconds())
		return out,0,failure
	}
	defer resp.Body.Close()
	// Feishu uses both HTTP status and API code. Preserve both for rejection
	// classification; do not interpret a malformed response as success.
	err=json.NewDecoder(resp.Body).Decode(&out)
	if err!=nil||resp.StatusCode<200||resp.StatusCode>=300||out.Code==nil||*out.Code!=0{
		failure:=diagnostics.ProviderFailure("feishu",operation,"每日 TODO 飞书记录响应异常",resp.StatusCode,out.Code,resp.Header.Get("X-Tt-Logid"),err)
		diagnostics.ForContext(ctx).With(diagnostics.ErrorAttrs(failure)...).Warn("飞书记录响应异常","event.name","feishu.record.response.failed","duration_ms",time.Since(started).Milliseconds())
		if err!=nil {err=failure}
	}
	return out,resp.StatusCode,err
}
func(r *DailyTodoRemote) readRecord(ctx context.Context,id string)(DailyTodoRemoteRecord,error){
	if !todoIdentifier(r.table)||!todoIdentifier(id){return DailyTodoRemoteRecord{},fmt.Errorf("每日 TODO 目标表或原行 ID 无效")}
	reply,status,err:=r.requestRecord(ctx,http.MethodGet,r.recordURL(id),nil)
	if err!=nil||status<200||status>=300||reply.Code==nil||*reply.Code!=0||reply.Data==nil||reply.Data.Record.ID!=id||reply.Data.Record.Fields==nil{return DailyTodoRemoteRecord{},fmt.Errorf("每日 TODO 原行读取失败")}
	return reply.Data.Record,nil
}
func todoRecordValue(row DailyTodoRemoteRecord,name string,kind int)(any,error){
	raw,ok:=row.Fields[name]
	if !ok{return nil,nil}
	return normalizeTodoField(raw,kind)
}
func todoExpectedValue(v any,kind int)(any,error){
	raw,err:=json.Marshal(v);if err!=nil{return nil,err};return normalizeTodoField(raw,kind)
}

// Only documented validation failures are treated as confirmed rejection.
// Timeouts, token conflicts, rate limits and ambiguous errors remain unknown.
func todoDefinitelyRejected(status int,code *int)bool{
	if code==nil||*code==0{return false}
	if status==401||status==403{return true}
	switch *code{
	case 1254003,1254004,1254006,1254040,1254041,1254042,1254060:
		return status>=200&&status<500
	default:return false
	}
}

func(r *DailyTodoRemote) Writer(snapshot *DailyTodoSnapshot,mapping DailyTodoFieldMapping)(DailyTodoWriter,error){
	if !todoIdentifier(r.table)||snapshot==nil||!snapshot.complete{return nil,fmt.Errorf("每日 TODO 目标表未确认或快照不完整")}
	names,_,err:=ResolveDailyTodoFields(snapshot,mapping.FieldTypes,mapping.StatusField,mapping.StatusOptionIDs)
	if err!=nil{return nil,err}
	original:=map[string]DailyTodoRemoteRecord{}
	for _,row:=range snapshot.Records{original[row.ID]=row}
	return func(ctx context.Context,item DailyTodoMutation,clientToken string)DailyTodoReceipt{
		op:=item.Operation
		rejected:=DailyTodoReceipt{State:DailyTodoRejected,RecordID:op.RecordID}
		unknown:=DailyTodoReceipt{State:DailyTodoUnknown,RecordID:op.RecordID}
		if op.Action!="create"&&op.Action!="update"&&op.Action!="cancel"{return rejected}
		if op.Action=="cancel"&&(len(op.Changes)!=1||op.Changes[mapping.StatusField].After==nil){return rejected}
		fields:=map[string]any{}
		for id,change:=range op.Changes{
			name,ok:=names[id];if !ok{return rejected}
			value,err:=todoExpectedValue(change.After,mapping.FieldTypes[id]);if err!=nil{return rejected}
			fields[name]=value
		}
		if len(fields)==0{return rejected}
		method,endpoint:=http.MethodPost,r.recordURL("")
		if op.Action=="create"{
			if op.RecordID!=""||len(clientToken)!=36{return rejected}
			endpoint+="?"+url.Values{"client_token":{clientToken}}.Encode()
		}else{
			before,ok:=original[op.RecordID];if !ok{return rejected}
			current,err:=r.readRecord(ctx,op.RecordID);if err!=nil{return rejected}
			// Recheck all owned fields, including identity/date/status, before
			// updating or cancelling; do not overwrite observed external edits.
			for id,name:=range names{
				a,ae:=todoRecordValue(before,name,mapping.FieldTypes[id])
				b,be:=todoRecordValue(current,name,mapping.FieldTypes[id])
				if ae!=nil||be!=nil||!reflect.DeepEqual(a,b){return rejected}
			}
			method,endpoint=http.MethodPut,r.recordURL(op.RecordID)
		}
		if ctx.Err()!=nil{return rejected}
		reply,status,err:=r.requestRecord(ctx,method,endpoint,fields)
		if err!=nil{return unknown}
		if todoDefinitelyRejected(status,reply.Code){return rejected}
		if status<200||status>=300||reply.Code==nil||*reply.Code!=0||reply.Data==nil||!todoIdentifier(reply.Data.Record.ID){return unknown}
		id:=reply.Data.Record.ID
		if op.RecordID!=""&&id!=op.RecordID{return unknown}
		unknown.RecordID=id
		readBack,err:=r.readRecord(ctx,id)
		if err!=nil{return unknown}
		for fieldID,change:=range op.Changes{
			actual,ae:=todoRecordValue(readBack,names[fieldID],mapping.FieldTypes[fieldID])
			expected,ee:=todoExpectedValue(change.After,mapping.FieldTypes[fieldID])
			if ae!=nil||ee!=nil||!reflect.DeepEqual(actual,expected){return unknown}
		}
		return DailyTodoReceipt{State:DailyTodoConfirmed,RecordID:id}
	},nil
}
