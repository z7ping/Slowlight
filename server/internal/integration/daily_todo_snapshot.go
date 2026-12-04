package integration

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/url"
	"sort"
	"strings"
	"time"

	"slowlight/internal/diagnostics"
)

// DailyTodoField and DailyTodoRemoteRecord preserve the real field/record IDs.
// The record API returns field names, not field IDs.
type DailyTodoField struct {
	ID       string `json:"field_id"`
	Name     string `json:"field_name"`
	Type     int    `json:"type"`
	Property struct {
		Options []struct {
			ID   string `json:"id"`
			Name string `json:"name"`
		} `json:"options"`
	} `json:"property"`
}

// DailyTodoTable is the minimal read-only target selection metadata.
type DailyTodoTable struct {
	ID string `json:"table_id"`
	Name string `json:"name"`
}

func readDailyTodoTables(ctx context.Context, client *http.Client, token, appToken string) ([]DailyTodoTable, error) {
	if strings.TrimSpace(token)=="" || !todoIdentifier(appToken) {
		return nil, fmt.Errorf("每日 TODO 多维表格或授权未确认")
	}
	endpoint := "https://open.feishu.cn/open-apis/bitable/v1/apps/" + appToken + "/tables"
	tables, err := readTodoPages[DailyTodoTable](ctx, client, token, endpoint, func(t DailyTodoTable) string { return t.ID })
	if err != nil { return nil, err }
	for _, table := range tables {
		if strings.TrimSpace(table.Name)=="" { return nil, fmt.Errorf("每日 TODO 数据表名称缺失") }
	}
	if tables == nil { tables = []DailyTodoTable{} }
	return tables, nil
}

type DailyTodoRemoteRecord struct {
	ID     string                     `json:"record_id"`
	Fields map[string]json.RawMessage `json:"fields"`
}

type DailyTodoSnapshot struct {
	Fields   []DailyTodoField
	Records  []DailyTodoRemoteRecord
	complete bool
}

// ReadDailyTodoSnapshot reads a single explicitly selected target using an
// authenticated tenant token. It never performs a remote mutation.
func ReadDailyTodoSnapshot(ctx context.Context, token, appToken, tableID string) (*DailyTodoSnapshot, error) {
	client := &http.Client{Timeout: 15 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	return readDailyTodoSnapshot(ctx, client, token, appToken, tableID)
}

func readDailyTodoFields(ctx context.Context, client *http.Client, token, appToken, tableID string) ([]DailyTodoField, error) {
	if strings.TrimSpace(token) == "" || !todoIdentifier(appToken) || !todoIdentifier(tableID) {
		return nil, fmt.Errorf("每日 TODO 目标表或授权未确认")
	}
	base := "https://open.feishu.cn/open-apis/bitable/v1/apps/" + appToken + "/tables/" + tableID
	fields, err := readTodoPages[DailyTodoField](ctx, client, token, base+"/fields", func(f DailyTodoField) string { return f.ID })
	if err != nil { return nil, err }
	names := make(map[string]bool)
	for _, f := range fields {
		if strings.TrimSpace(f.Name) == "" || f.Type <= 0 || names[f.Name] {
			return nil, diagnostics.Failure("field_definition_invalid","每日 TODO 字段定义无效或重复",nil)
		}
		names[f.Name] = true
	}
	if fields == nil { fields = []DailyTodoField{} }
	return fields, nil
}

func readDailyTodoSnapshot(ctx context.Context, client *http.Client, token, appToken, tableID string) (*DailyTodoSnapshot, error) {
	fields, err := readDailyTodoFields(ctx, client, token, appToken, tableID)
	if err != nil { return nil, err }
	base := "https://open.feishu.cn/open-apis/bitable/v1/apps/" + appToken + "/tables/" + tableID
	records, err := readTodoPages[DailyTodoRemoteRecord](ctx, client, token, base+"/records", func(r DailyTodoRemoteRecord) string { return r.ID })
	if err != nil { return nil, err }
	for _, r := range records {
		if r.Fields == nil { return nil, diagnostics.Failure("record_fields_missing","每日 TODO 记录字段缺失",nil) }
	}
	return &DailyTodoSnapshot{Fields: fields, Records: records, complete: true}, nil
}

func todoIdentifier(s string) bool {
	if s == "" {
		return false
	}
	for _, c := range s {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '_' || c == '-') {
			return false
		}
	}
	return true
}

func readTodoPages[T any](ctx context.Context, client *http.Client, token, endpoint string, id func(T) string) (items []T, failure error) {
	started:=time.Now()
	pages, records:=0,0
	operation:="read"
	for _, suffix:=range []string{"tables","fields","records"} { if strings.HasSuffix(endpoint,"/"+suffix) { operation=suffix; break } }
	defer func(){
		log:=diagnostics.ForContext(ctx).With("event.name","feishu.pagination.completed","operation","feishu.pagination","stage",operation,"page.count",pages,"record.count",records,"duration_ms",time.Since(started).Milliseconds())
		if failure!=nil { log.With(diagnostics.ErrorAttrs(failure)...).Warn("飞书分页读取失败","outcome","failed") } else { log.Info("飞书分页读取完成","outcome","success","provider","feishu","provider.operation",operation) }
	}()
	var all []T
	seenIDs, seenTokens := make(map[string]bool), make(map[string]bool)
	pageToken := ""
	var expectedTotal *int
	for page := 0; page < 1000; page++ {
		// 飞书 bitable 单页上限 500，与 feishu_provider.go 的 records 拉取保持一致。
		// 每页 100 时 1300+ 条记录需 13+ 页、单页约 4.5s，会撞上反向代理 60s 超时。
		query := url.Values{"page_size": {"500"}}
		if pageToken != "" {
			query.Set("page_token", pageToken)
		}
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint+"?"+query.Encode(), nil)
		if err != nil {
			return nil, diagnostics.Failure("request_build_failed","每日 TODO 无法构造读取请求",err)
		}
		req.Header.Set("Authorization", "Bearer "+token)
		resp, err := client.Do(req)
		if err != nil {
			return nil, diagnostics.ProviderFailure("feishu",operation,"每日 TODO 读取请求失败",0,nil,"",err)
		}
		var result struct {
			Code *int `json:"code"`
			Data *struct {
				Items     []T    `json:"items"`
				HasMore   *bool  `json:"has_more"`
				PageToken string `json:"page_token"`
				Total     *int   `json:"total"`
			} `json:"data"`
		}
		pages++
		err = decodeFeishuResponse(resp, &result)
		resp.Body.Close()
		if err != nil || result.Code == nil || *result.Code != 0 || result.Data == nil || result.Data.HasMore == nil || result.Data.Items == nil {
			return nil, diagnostics.ProviderFailure("feishu",operation,"每日 TODO 分页响应无效或读取失败",resp.StatusCode,result.Code,resp.Header.Get("X-Tt-Logid"),err)
		}
		data := result.Data
		if data.Total != nil {
			if *data.Total < 0 || expectedTotal != nil && *expectedTotal != *data.Total {
				return nil, diagnostics.Failure("pagination_total_changed","每日 TODO 分页期间记录总数发生变化",nil)
			}
			expectedTotal = data.Total
		}
		for _, item := range data.Items {
			key := id(item)
			if !todoIdentifier(key) || seenIDs[key] {
				return nil, diagnostics.Failure("pagination_invalid_id","每日 TODO 分页记录标识缺失或重复",nil)
			}
			seenIDs[key] = true
			all = append(all, item)
			records++
		}
		if !*data.HasMore {
			if expectedTotal != nil && len(all) != *expectedTotal {
				return nil, diagnostics.Failure("pagination_incomplete","每日 TODO 分页数量不完整",nil)
			}
			return all, nil
		}
		if data.PageToken == "" || seenTokens[data.PageToken] {
			return nil, diagnostics.Failure("pagination_invalid_cursor","每日 TODO 分页游标缺失或重复",nil)
		}
		pageToken = data.PageToken
		seenTokens[pageToken] = true
	}
	return nil, diagnostics.Failure("pagination_limit","每日 TODO 分页超过安全上限",nil)
}

// ResolveDailyTodoFields validates the mapped field types and resolves stable
// status option IDs to the current labels accepted by the record API.
// The caller supplies the accepted field types for each explicitly owned field.
func ResolveDailyTodoFields(snapshot *DailyTodoSnapshot, mappedTypes map[string]int, statusField string, statusOptionIDs map[DailyTodoState]string) (map[string]string, map[DailyTodoState]any, error) {
	if snapshot == nil || mappedTypes[statusField] != 3 {
		return nil, nil, diagnostics.Failure("status_field_invalid","每日 TODO 状态字段未映射为单选",nil)
	}
	byID := make(map[string]DailyTodoField)
	for _, f := range snapshot.Fields {
		byID[f.ID] = f
	}
	names := make(map[string]string)
	for id, kind := range mappedTypes {
		f, exists := byID[id]
		if !exists || kind <= 0 || f.Type != kind || strings.TrimSpace(f.Name) == "" {
			return nil, nil, diagnostics.Failure("mapped_field_invalid","每日 TODO 字段已失效或类型不匹配",nil)
		}
		names[id] = f.Name
	}
	options := make(map[string]string)
	usedNames := make(map[string]bool)
	for _, option := range byID[statusField].Property.Options {
		if option.ID == "" || strings.TrimSpace(option.Name) == "" || options[option.ID] != "" || usedNames[option.Name] {
			return nil, nil, diagnostics.Failure("status_options_invalid","每日 TODO 状态选项定义无效",nil)
		}
		options[option.ID] = option.Name
		usedNames[option.Name] = true
	}
	values := make(map[DailyTodoState]any)
	used := make(map[string]bool)
	for _, state := range []DailyTodoState{DailyTodoPending, DailyTodoCompleted, DailyTodoCancelled} {
		id := statusOptionIDs[state]
		label := options[id]
		if label == "" || used[id] {
			return nil, nil, diagnostics.Failure("status_mapping_invalid","每日 TODO 状态选项缺失或重复",nil)
		}
		used[id] = true
		values[state] = label
	}
	return names, values, nil
}

// DailyTodoFieldMapping references only fields explicitly confirmed by the user.
// Dates are calendar days in the account/target timezone, not the server timezone.
type DailyTodoFieldMapping struct {
	TitleField, DateField, StatusField string
	FieldTypes                         map[string]int
	StatusOptionIDs                    map[DailyTodoState]string
}

// PreviewDailyTodoSnapshot converts remote names and values to the planner's
// stable IDs. An unreadable identity is a blocking error, not an absent record.
// DailyTodoRecordIssues is a read-only validation result. Titles are taken
// from the actual remote row; the record ID is retained for diagnosis.
type DailyTodoRecordIssue struct {
	RecordID string `json:"record_id"`
	Title string `json:"title"`
	FieldID string `json:"field_id"`
	FieldName string `json:"field_name"`
	Reason string `json:"reason"`
}
type DailyTodoRecordIssues struct { Issues []DailyTodoRecordIssue }
func(e *DailyTodoRecordIssues) Error() string {
	ids:=map[string]bool{}
	for _,issue:=range e.Issues { ids[issue.RecordID]=true }
	return fmt.Sprintf("每日 TODO 预览受阻：%d 条飞书记录需要修正",len(ids))
}

func PreviewDailyTodoSnapshot(snapshot *DailyTodoSnapshot, mapping DailyTodoFieldMapping, in DailyTodoPlanInput, loc *time.Location) ([]DailyTodoOperation, error) {
	if snapshot == nil || !snapshot.complete || loc == nil || mapping.FieldTypes[mapping.TitleField] != 1 || mapping.FieldTypes[mapping.DateField] != 5 || mapping.TitleField == mapping.DateField {
		return nil, diagnostics.Failure("snapshot_identity_invalid","每日 TODO 快照、日期或标题映射无效",nil)
	}
	names, states, err := ResolveDailyTodoFields(snapshot, mapping.FieldTypes, mapping.StatusField, mapping.StatusOptionIDs)
	if err != nil {
		return nil, err
	}
	allowed := make(map[string]bool)
	for id, kind := range mapping.FieldTypes {
		switch kind {
		case 1, 2, 3, 5, 7:
			allowed[id] = true
		default:
			return nil, diagnostics.Failure("unsupported_field_type","每日 TODO 暂不支持所选字段类型",nil)
		}
	}
	// Collect all invalid mapped values from the complete snapshot. Never pass
	// a partial set of rows to the matching engine, including during execution.
	rows := make([]DailyTodoRow, 0, len(snapshot.Records))
	issues := []DailyTodoRecordIssue{}
	ids := make([]string, 0, len(names))
	for id := range names { ids = append(ids, id) }
	sort.Strings(ids)
	for _, remote := range snapshot.Records {
		fields := make(map[string]any)
		title := ""
		if raw, ok := remote.Fields[names[mapping.TitleField]]; ok {
			if value, err := normalizeTodoField(raw, 1); err == nil { title, _ = value.(string) }
		}
		start := len(issues)
		for _, id := range ids {
			name := names[id]
			raw, ok := remote.Fields[name]
			var value any
			var err error
			if ok { value, err = normalizeTodoField(raw, mapping.FieldTypes[id]) }
			reason := ""
			switch {
			case err != nil: reason = "字段值类型或格式不可识别"
			case id == mapping.TitleField && strings.TrimSpace(title) == "": reason = "缺少标题"
			case id == mapping.DateField && value == nil: reason = "缺少日期"
			}
			if reason != "" {
				issues = append(issues, DailyTodoRecordIssue{RecordID: remote.ID, Title: title, FieldID:id, FieldName:name, Reason:reason})
			} else if ok { fields[id] = value }
		}
		if len(issues) != start { continue }
		millis, dateOK := fields[mapping.DateField].(float64)
		if !dateOK { return nil, diagnostics.Failure("record_date_invalid","每日 TODO 原行日期不可识别",nil) }
		row := DailyTodoRow{RecordID: remote.ID, Title: title, Date: time.UnixMilli(int64(millis)).In(loc).Format("2006-01-02"), Fields: fields}
		for state, value := range states {
			if fields[mapping.StatusField] == value { row.State = state }
		}
		rows = append(rows, row)
	}
	if len(issues) > 0 { return nil, &DailyTodoRecordIssues{Issues: issues} }
	// Ensure the matching identity and the planned values use the same values.
	// Normalize desired numeric values as well, so JSON numbers do not trigger
	// a spurious update solely because of the Go int/float64 representation.
	desired := make([]DailyTodoOccurrence, 0, len(in.Desired))
	for _, item := range in.Desired {
		fields := make(map[string]any)
		for id, value := range item.Fields {
			if !allowed[id] {
				return nil, diagnostics.Failure("unowned_field","每日 TODO 包含未授权字段",nil)
			}
			raw, err := json.Marshal(value)
			if err != nil {
				return nil, fmt.Errorf("每日 TODO 字段值无效")
			}
			fields[id], err = normalizeTodoField(raw, mapping.FieldTypes[id])
			if err != nil {
				return nil, err
			}
		}
		millis, ok := fields[mapping.DateField].(float64)
		if !ok || fields[mapping.TitleField] != item.Title || time.UnixMilli(int64(millis)).In(loc).Format("2006-01-02") != item.Date {
			return nil, diagnostics.Failure("occurrence_identity_mismatch","每日 TODO 排期身份与映射字段不一致",nil)
		}
		item.Fields = fields
		desired = append(desired, item)
	}
	in.Desired, in.Rows, in.CompleteSnapshot = desired, rows, true
	in.AllowedFields, in.StatusField, in.StatusValues = allowed, mapping.StatusField, states
	in.DateField = mapping.DateField
	return PlanDailyTodo(in)
}

func normalizeTodoField(raw json.RawMessage, kind int) (any, error) {
	var value any
	if err := json.Unmarshal(raw, &value); err != nil {
		return nil, fmt.Errorf("每日 TODO 字段响应无法解析")
	}
	if value == nil {
		return nil, nil
	}
	switch kind {
	case 1:
		if text, ok := value.(string); ok {
			return text, nil
		}
		// Feishu rich text may be a list of plain text segments. Do not
		// silently flatten links, mentions, or other unsupported content.
		if parts, ok := value.([]any); ok {
			var text strings.Builder
			for _, part := range parts {
				segment, ok := part.(map[string]any)
				if !ok || segment["type"] != "text" {
					return nil, fmt.Errorf("每日 TODO 文本含不支持的内容")
				}
				s, ok := segment["text"].(string)
				if !ok {
					return nil, fmt.Errorf("每日 TODO 文本内容不完整")
				}
				text.WriteString(s)
			}
			return text.String(), nil
		}
	case 2:
		if number, ok := value.(float64); ok {
			return number, nil
		}
	case 3:
		if label, ok := value.(string); ok {
			return label, nil
		}
	case 5:
		if millis, ok := value.(float64); ok && millis >= -62135596800000 && millis <= 253402300799999 && float64(int64(millis)) == millis {
			return millis, nil
		}
	case 7:
		if flag, ok := value.(bool); ok {
			return flag, nil
		}
	}
	return nil, fmt.Errorf("每日 TODO 字段值与已确认类型不匹配")
}
