package integration

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"
)

type todoTransport func(*http.Request) (*http.Response, error)

func (f todoTransport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func todoResponse(status int, body string) *http.Response {
	return &http.Response{StatusCode: status, Body: io.NopCloser(strings.NewReader(body)), Header: make(http.Header)}
}

const todoFieldsPage = `{"code":0,"data":{"items":[{"field_id":"fld1","field_name":"标题","type":1},{"field_id":"fld2","field_name":"状态","type":3,"property":{"options":[{"id":"opt1","name":"待完成"},{"id":"opt2","name":"已完成"},{"id":"opt3","name":"已取消"}]}}],"has_more":false,"total":2}}`

func TestDailyTodoSnapshotReadsEveryPage(t *testing.T) {
	calls := 0
	client := &http.Client{Transport: todoTransport(func(r *http.Request) (*http.Response, error) {
		calls++
		if r.Method != http.MethodGet || r.URL.Host != "open.feishu.cn" || r.Header.Get("Authorization") != "Bearer test-token" {
			t.Fatal("unexpected request")
		}
		if strings.HasSuffix(r.URL.Path, "/fields") {
			return todoResponse(200, todoFieldsPage), nil
		}
		if r.URL.Query().Get("page_token") == "" {
			return todoResponse(200, `{"code":0,"data":{"items":[{"record_id":"rec1","fields":{"标题":"播客"}}],"has_more":true,"page_token":"a+b/=" ,"total":2}}`), nil
		}
		if r.URL.Query().Get("page_token") != "a+b/=" {
			t.Fatal("page token not preserved")
		}
		return todoResponse(200, `{"code":0,"data":{"items":[{"record_id":"rec2","fields":{}}],"has_more":false,"total":2}}`), nil
	})}
	snapshot, err := readDailyTodoSnapshot(context.Background(), client, "test-token", "base1", "tbl1")
	if err != nil || calls != 3 || len(snapshot.Records) != 2 || len(snapshot.Fields) != 2 {
		t.Fatalf("snapshot: %v, %v, calls=%d", snapshot, err, calls)
	}
	names, values, err := ResolveDailyTodoFields(snapshot, map[string]int{"fld1": 1, "fld2": 3}, "fld2", map[DailyTodoState]string{DailyTodoPending: "opt1", DailyTodoCompleted: "opt2", DailyTodoCancelled: "opt3"})
	if err != nil || names["fld1"] != "标题" || values[DailyTodoCompleted] != "已完成" {
		t.Fatal(names, values, err)
	}
}

func TestDailyTodoSnapshotRejectsPartialPages(t *testing.T) {
	for _, tc := range []struct {
		name string
		body string
		code int
	}{
		{"api error", `{"code":1254001}`, 200},
		{"http error", `{"code":0}`, 500},
		{"invalid JSON", `{`, 200},
		{"missing code", `{"data":{"items":[],"has_more":false}}`, 200},
		{"missing cursor", `{"code":0,"data":{"items":[],"has_more":true}}`, 200},
		{"repeated cursor", `{"code":0,"data":{"items":[],"has_more":true,"page_token":"p"}}`, 200},
		{"duplicate record", `{"code":0,"data":{"items":[{"record_id":"rec1","fields":{}}],"has_more":false}}`, 200},
		{"missing pagination flag", `{"code":0,"data":{"items":[]}}`, 200},
		{"wrong total", `{"code":0,"data":{"items":[],"has_more":false,"total":3}}`, 200},
		{"missing fields", `{"code":0,"data":{"items":[{"record_id":"rec2"}],"has_more":false}}`, 200},
	} {
		t.Run(tc.name, func(t *testing.T) {
			client := &http.Client{Transport: todoTransport(func(r *http.Request) (*http.Response, error) {
				if strings.HasSuffix(r.URL.Path, "/fields") {
					return todoResponse(200, todoFieldsPage), nil
				}
				if r.URL.Query().Get("page_token") == "" {
					return todoResponse(200, `{"code":0,"data":{"items":[{"record_id":"rec1","fields":{}}],"has_more":true,"page_token":"p","total":2}}`), nil
				}
				return todoResponse(tc.code, tc.body), nil
			})}
			if snapshot, err := readDailyTodoSnapshot(context.Background(), client, "token", "base", "tbl"); err == nil || snapshot != nil {
				t.Fatal("partial snapshot accepted", snapshot, err)
			}
		})
	}
}

func TestDailyTodoFieldMappingRejectsStaleOptions(t *testing.T) {
	var response struct {
		Data struct{ Items []DailyTodoField }
	}
	if err := json.Unmarshal([]byte(todoFieldsPage), &response); err != nil {
		t.Fatal(err)
	}
	snapshot := &DailyTodoSnapshot{Fields: response.Data.Items}
	for _, id := range []string{"missing", "opt1"} {
		_, _, err := ResolveDailyTodoFields(snapshot, map[string]int{"fld2": 3}, "fld2", map[DailyTodoState]string{DailyTodoPending: "opt1", DailyTodoCompleted: id, DailyTodoCancelled: "opt3"})
		if err == nil {
			t.Fatal("invalid option accepted", id)
		}
	}
	if _, _, err := ResolveDailyTodoFields(snapshot, map[string]int{"fld1": 2, "fld2": 3}, "fld2", nil); err == nil {
		t.Fatal("invalid field type accepted")
	}
}

func TestDailyTodoSnapshotTransportFailure(t *testing.T) {
	client := &http.Client{Transport: todoTransport(func(r *http.Request) (*http.Response, error) {
		return nil, fmt.Errorf("network failed")
	})}
	if snapshot, err := readDailyTodoSnapshot(context.Background(), client, "token", "base", "tbl"); err == nil || snapshot != nil {
		t.Fatal("network failure accepted")
	}
}

func TestDailyTodoSnapshotPreview(t *testing.T) {
	var response struct {
		Data struct{ Items []DailyTodoField }
	}
	if err := json.Unmarshal([]byte(todoFieldsPage), &response); err != nil {
		t.Fatal(err)
	}
	loc := time.FixedZone("account", 8*60*60)
	date := time.Date(2026, 12, 4, 0, 0, 0, 0, loc).UnixMilli()
	snapshot := &DailyTodoSnapshot{Fields: append(response.Data.Items, DailyTodoField{ID: "fld3", Name: "日期", Type: 5}, DailyTodoField{ID: "fld4", Name: "时长", Type: 2}), complete: true}
	var remote DailyTodoRemoteRecord
	if err := json.Unmarshal([]byte(fmt.Sprintf(`{"record_id":"rec1","fields":{"标题":[{"type":"text","text":"通勤"},{"type":"text","text":"播客"}],"状态":"待完成","日期":%d,"时长":30,"其他":"保留"}}`, date)), &remote); err != nil {
		t.Fatal(err)
	}
	snapshot.Records = []DailyTodoRemoteRecord{remote}
	mapping := DailyTodoFieldMapping{TitleField: "fld1", StatusField: "fld2", DateField: "fld3", FieldTypes: map[string]int{"fld1": 1, "fld2": 3, "fld3": 5, "fld4": 2}, StatusOptionIDs: map[DailyTodoState]string{DailyTodoPending: "opt1", DailyTodoCompleted: "opt2", DailyTodoCancelled: "opt3"}}
	d := DailyTodoOccurrence{Key: DailyTodoKey{1, "day:2026-12-04"}, Date: "2026-12-04", Title: "通勤播客", State: DailyTodoPending, Fields: map[string]any{"fld1": "通勤播客", "fld2": "待完成", "fld3": date, "fld4": 30}}
	in := DailyTodoPlanInput{Today: "2026-12-03", Desired: []DailyTodoOccurrence{d}}
	ops, err := PreviewDailyTodoSnapshot(snapshot, mapping, in, loc)
	if err != nil || len(ops) != 1 || ops[0].Action != "bind" || ops[0].RecordID != "rec1" || len(ops[0].Changes) != 0 {
		t.Fatal(ops, err)
	}
	in.Bindings = map[DailyTodoKey]string{d.Key: "rec1"}
	in.Desired[0].State = DailyTodoCompleted
	in.Desired[0].Fields["fld2"] = "已完成"
	ops, err = PreviewDailyTodoSnapshot(snapshot, mapping, in, loc)
	if err != nil || len(ops) != 1 || ops[0].Action != "update" || len(ops[0].Changes) != 1 || ops[0].Changes["fld2"].After != "已完成" {
		t.Fatal(ops, err)
	}
	snapshot.Records[0].Fields["日期"] = json.RawMessage(`"wrong"`)
	if _, err := PreviewDailyTodoSnapshot(snapshot, mapping, in, loc); err == nil {
		t.Fatal("invalid identity accepted")
	}
	snapshot.complete = false
	if _, err := PreviewDailyTodoSnapshot(snapshot, mapping, in, loc); err == nil {
		t.Fatal("incomplete snapshot accepted")
	}
}
