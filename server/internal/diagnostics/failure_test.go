package diagnostics

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"strings"
	"testing"
)

type fakeSQLFailure struct{}
func (fakeSQLFailure) Error() string { return "secret-sql-value" }
func (fakeSQLFailure) SQLState() string { return "23505" }

func TestErrorAttrsSafeClassification(t *testing.T) {
	code:=1254003
	cases:=[]struct{name string; err error; want map[string]any}{
		{"unknown",errors.New("secret-unknown"),map[string]any{"error.code":"unclassified"}},
		{"sql",fmt.Errorf("secret-wrapper: %w",fakeSQLFailure{}),map[string]any{"error.code":"database_sqlstate","db.sqlstate":"23505"}},
		{"timeout", &url.Error{Op:"Get",URL:"https://example.test/?token=secret-url",Err:context.DeadlineExceeded},map[string]any{"error.code":"deadline_exceeded"}},
		{"provider",ProviderFailure("feishu","records","安全描述",429,&code,"logid-123",errors.New("secret-provider")),map[string]any{"error.code":"provider_request_failed","provider.error_code":float64(code),"http.response.status_code":float64(429),"provider.request_id":"logid-123","error.message":"安全描述"}},
		{"invalid correlation",ProviderFailure("feishu","records","安全描述",500,nil,"secret-url?key=x",nil),map[string]any{"error.code":"provider_request_failed"}},
		{"wrapped",Failure("operation_failed","安全描述",fmt.Errorf("secret-wrapper: %w",context.Canceled)),map[string]any{"error.code":"operation_failed","error.cause_code":"context_canceled"}},
	}
	for _,tc:=range cases{t.Run(tc.name,func(t *testing.T){
		var buf bytes.Buffer
		NewLogger(&buf,nil,nil).With(ErrorAttrs(tc.err)...).Error("失败","event.name","test.failed")
		if strings.Contains(buf.String(),"secret-"){t.Fatal("unsafe raw error text")}
		var row map[string]any
		if err:=json.Unmarshal(buf.Bytes(),&row);err!=nil{t.Fatal(err)}
		for k,v:=range tc.want{if row[k]!=v{t.Fatalf("%s: got %v want %v",k,row[k],v)}}
		for _,k:=range []string{"error.type","error.code","error.message","error.cause_types"}{if row[k]==nil{t.Fatal("missing",k)}}
	})}
}

func TestRunCorrelation(t *testing.T) {
	var buf bytes.Buffer
	old:=active.Load();active.Store(NewLogger(&buf,nil,nil));defer active.Store(old)
	ctx:=NewRun(WithRequestID(context.Background(),"request-example"))
	id:=RunID(ctx)
	if id==""||id==RunID(NewRun(context.Background())){t.Fatal("run ID invalid")}
	ForContext(ctx).Info("start","event.name","test.started")
	ForContext(ctx).Info("finish","event.name","test.finished")
	for _,line:=range strings.Split(strings.TrimSpace(buf.String()),"\n"){
		var row map[string]any
		if err:=json.Unmarshal([]byte(line),&row);err!=nil{t.Fatal(err)}
		if row["run_id"]!=id||row["request_id"]!="request-example"{t.Fatal("correlation lost")}
	}
}
