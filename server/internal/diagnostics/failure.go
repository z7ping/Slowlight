package diagnostics

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"io"
	"errors"
	"fmt"
	"net"
	"regexp"
	"runtime"
	"strings"
	"sync/atomic"
	"syscall"
	"time"
)

// Fault carries a source-controlled description and an unwrap-able cause.
// The description must be a literal, never provider/driver/user text.
type Fault struct {
	code, message string
	cause error
	provider, operation, requestID string
	status int
	providerCode *int
}

func Failure(code, message string, cause error) error {
	return &Fault{code:code, message:message, cause:cause}
}
func (e *Fault) Error() string { return e.message }
func (e *Fault) Unwrap() error { return e.cause }

var safeProviderID = regexp.MustCompile(`^[A-Za-z0-9_-]{1,128}$`)
var sqlStatePattern = regexp.MustCompile(`^[0-9A-Z]{5}$`)

// ProviderFailure accepts only a fixed provider/operation/description and
// numeric protocol facts. Never pass a URL, header dump or response body.
func ProviderFailure(provider, operation, message string, status int, code *int, requestID string, cause error) error {
	if !safeProviderID.MatchString(requestID) { requestID="" }
	return &Fault{code:"provider_request_failed",message:message,cause:cause,provider:provider,operation:operation,status:status,providerCode:code,requestID:requestID}
}

func ProviderCode(err error) (int,bool) {
	var fault *Fault
	if errors.As(err,&fault) && fault.providerCode!=nil { return *fault.providerCode,true }
	return 0,false
}

func classify(err error) (string,string,string) {
	if err==nil { return "unclassified","未提供异常原因","" }
	switch {
	case errors.Is(err,context.Canceled): return "context_canceled","操作已取消",""
	case errors.Is(err,context.DeadlineExceeded): return "deadline_exceeded","操作超过时间限制",""
	case errors.Is(err,syscall.ECONNREFUSED): return "connection_refused","远端拒绝连接",""
	case errors.Is(err,syscall.ECONNRESET): return "connection_reset","连接被重置",""
	case errors.Is(err,syscall.EADDRINUSE): return "address_in_use","监听地址或端口已占用",""
	case errors.Is(err,syscall.EACCES): return "permission_denied","操作权限不足",""
	}
	var state interface{ SQLState() string }
	if errors.As(err,&state) && sqlStatePattern.MatchString(state.SQLState()) {
		code:=state.SQLState()
		msg:=map[string]string{
			"23505":"唯一约束冲突","23503":"外键约束冲突","23502":"非空约束冲突",
			"42P01":"数据库表不存在","42703":"数据库列不存在","28P01":"数据库认证失败",
			"40001":"数据库事务序列化冲突","40P01":"数据库死锁","57014":"数据库查询取消",
			"53300":"数据库连接数超过限制","42501":"数据库权限不足",
		}[code]
		if msg=="" { msg="数据库返回 SQLSTATE 错误" }
		return "database_sqlstate",msg,code
	}
	var syntax *json.SyntaxError
	var mismatch *json.UnmarshalTypeError
	if errors.As(err,&syntax)||errors.As(err,&mismatch)||errors.Is(err,io.ErrUnexpectedEOF)||errors.Is(err,io.EOF) { return "response_decode_failed","响应编码或结构不完整","" }
	var dns *net.DNSError
	if errors.As(err,&dns) { return "dns_failed","域名解析失败","" }
	var network net.Error
	if errors.As(err,&network) {
		if network.Timeout() { return "network_timeout","网络请求超时","" }
		return "network_failed","网络请求失败",""
	}
	return "unclassified","未识别异常原因；请结合操作阶段及关联 ID 检查",""
}

// ErrorAttrs never formats an arbitrary error, SQL detail, URL or response.
// Prefer a typed Fault or standard errors.Is/As classification at the source.
func ErrorAttrs(err error) []any {
	code,msg,state:=classify(err)
	a:=[]any{"error.type",ErrorType(err)}
	var fault *Fault
	if errors.As(err,&fault) {
		if code!="unclassified" { a=append(a,"error.cause_code",code,"error.cause_message",msg) }
		code,msg=fault.code,fault.message
		if fault.provider!="" {
			a=append(a,"provider",fault.provider,"provider.operation",fault.operation)
			if fault.status>0 { a=append(a,"http.response.status_code",fault.status) }
			if fault.providerCode!=nil { a=append(a,"provider.error_code",*fault.providerCode) }
			if fault.requestID!="" { a=append(a,"provider.request_id",fault.requestID) }
		}
	}
	if state!="" { a=append(a,"db.sqlstate",state) }
	causes:=[]string{}
	for e,i:=err,0;e!=nil&&i<8;e,i=errors.Unwrap(e),i+1 {
		causes=append(causes,fmt.Sprintf("%T",e))
	}
	return append(a,"error.code",code,"error.message",msg,"error.cause_types",causes)
}

// SafeCallsite records only a compiled function name and line number; never
// evaluate GORM's SQL formatter or reveal filesystem paths.
func SafeCallsite() string {
	var pcs [32]uintptr
	n:=runtime.Callers(2,pcs[:])
	frames:=runtime.CallersFrames(pcs[:n])
	for {
		frame,more:=frames.Next()
		if strings.HasPrefix(frame.Function,"slowlight/") && !strings.Contains(frame.Function,"/diagnostics.") {
			return fmt.Sprintf("%s:%d",frame.Function,frame.Line)
		}
		if !more { break }
	}
	return "unknown"
}

type runIDKey struct{}
var runSequence atomic.Uint64
func NewRun(ctx context.Context) context.Context {
	var data [16]byte
	id:=""
	if _,err:=rand.Read(data[:]);err==nil { id=hex.EncodeToString(data[:]) } else {
		id=fmt.Sprintf("run-%d-%d",time.Now().UnixNano(),runSequence.Add(1))
	}
	return context.WithValue(ctx,runIDKey{},id)
}
func RunID(ctx context.Context) string {
	id,_:=ctx.Value(runIDKey{}).(string)
	return id
}

