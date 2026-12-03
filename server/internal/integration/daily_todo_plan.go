package integration

import (
	"fmt"
	"reflect"
	"strings"
	"time"
)

// DailyTodoKey identifies one habit occurrence, not a habit or its title.
// Callers must scope all inputs to a single owner and target table.
type DailyTodoKey struct {
	HabitID    uint
	Occurrence string
}

type DailyTodoState string

const (
	DailyTodoPending   DailyTodoState = "pending"
	DailyTodoCompleted DailyTodoState = "completed"
	DailyTodoCancelled DailyTodoState = "cancelled"
)

// Fields contains normalized values keyed by verified Feishu field IDs.
// The adapter must resolve field IDs to current names before any remote write.
type DailyTodoOccurrence struct {
	Key              DailyTodoKey
	Date, Title      string
	State            DailyTodoState
	Fields           map[string]any
	RestoreConfirmed bool
}

type DailyTodoRow struct {
	RecordID, Date, Title string
	State                 DailyTodoState
	Fields                map[string]any
}

// A removal is explicit: absence from a rolling window is not a cancellation.
type DailyTodoRemoval struct {
	Key  DailyTodoKey
	Date string
}

type DailyTodoChange struct {
	Before, After any
}

type DailyTodoOperation struct {
	Key      DailyTodoKey
	RecordID string
	Action   string // create, bind, update, cancel, unchanged, conflict
	Changes  map[string]DailyTodoChange
	Reason   string
}

type DailyTodoPlanInput struct {
	Today string
	// CompleteSnapshot must only be set after all remote pages were read successfully.
	CompleteSnapshot bool
	Desired          []DailyTodoOccurrence
	Removals         []DailyTodoRemoval
	Rows             []DailyTodoRow
	Bindings         map[DailyTodoKey]string
	AllowedFields    map[string]bool
	StatusField      string
	StatusValues     map[DailyTodoState]any
}

func validTodoDate(s string) bool {
	d, err := time.Parse("2006-01-02", s)
	return err == nil && d.Format("2006-01-02") == s
}

func validTodoKey(k DailyTodoKey) bool {
	return k.HabitID != 0 && strings.TrimSpace(k.Occurrence) != ""
}

func todoChanges(old, desired map[string]any) map[string]DailyTodoChange {
	changes := make(map[string]DailyTodoChange)
	for field, after := range desired {
		before, exists := old[field]
		if !exists || !reflect.DeepEqual(before, after) {
			changes[field] = DailyTodoChange{Before: before, After: after}
		}
	}
	return changes
}

// PlanDailyTodo is read-only and does not infer removals, persist bindings, or
// retry writes. A later execution layer must revalidate snapshots and receipts.
func PlanDailyTodo(in DailyTodoPlanInput) ([]DailyTodoOperation, error) {
	if !in.CompleteSnapshot || !validTodoDate(in.Today) || in.StatusField == "" || !in.AllowedFields[in.StatusField] {
		return nil, fmt.Errorf("每日 TODO 预览缺少完整快照、日期或有效状态字段")
	}
	for _, state := range []DailyTodoState{DailyTodoPending, DailyTodoCompleted, DailyTodoCancelled} {
		if value, ok := in.StatusValues[state]; !ok || value == nil || value == "" {
			return nil, fmt.Errorf("每日 TODO 状态映射不完整")
		}
	}
	if reflect.DeepEqual(in.StatusValues[DailyTodoPending], in.StatusValues[DailyTodoCompleted]) || reflect.DeepEqual(in.StatusValues[DailyTodoPending], in.StatusValues[DailyTodoCancelled]) || reflect.DeepEqual(in.StatusValues[DailyTodoCompleted], in.StatusValues[DailyTodoCancelled]) {
		return nil, fmt.Errorf("每日 TODO 状态映射重复")
	}
	type match struct{ date, title string }
	rows := make(map[string]DailyTodoRow)
	candidates := make(map[match][]string)
	for _, r := range in.Rows {
		if strings.TrimSpace(r.RecordID) == "" {
			return nil, fmt.Errorf("飞书记录缺少 ID")
		}
		if _, exists := rows[r.RecordID]; exists {
			return nil, fmt.Errorf("飞书记录 ID 重复")
		}
		rows[r.RecordID] = r
		m := match{r.Date, r.Title}
		candidates[m] = append(candidates[m], r.RecordID)
	}
	reserved := make(map[string]DailyTodoKey)
	for k, id := range in.Bindings {
		if !validTodoKey(k) || strings.TrimSpace(id) == "" {
			return nil, fmt.Errorf("每日 TODO 绑定无效")
		}
		if _, exists := reserved[id]; exists {
			return nil, fmt.Errorf("多个实例绑定同一飞书记录")
		}
		reserved[id] = k
	}
	seen := make(map[DailyTodoKey]bool)
	counts := make(map[match]int)
	for _, d := range in.Desired {
		if !validTodoKey(d.Key) || seen[d.Key] || !validTodoDate(d.Date) || strings.TrimSpace(d.Title) == "" || (d.State != DailyTodoPending && d.State != DailyTodoCompleted) {
			return nil, fmt.Errorf("每日 TODO 排期实例无效或重复")
		}
		for f := range d.Fields {
			if f == "" || !in.AllowedFields[f] {
				return nil, fmt.Errorf("每日 TODO 包含未授权字段")
			}
		}
		if status, exists := d.Fields[in.StatusField]; !exists || !reflect.DeepEqual(status, in.StatusValues[d.State]) {
			return nil, fmt.Errorf("每日 TODO 排期状态与映射不一致")
		}
		seen[d.Key] = true
		counts[match{d.Date, d.Title}]++
	}
	for _, r := range in.Removals {
		if !validTodoKey(r.Key) || seen[r.Key] || !validTodoDate(r.Date) {
			return nil, fmt.Errorf("每日 TODO 取消实例无效或重复")
		}
		seen[r.Key] = true
	}
	out := make([]DailyTodoOperation, 0, len(in.Desired)+len(in.Removals))
	conflict := func(key DailyTodoKey, id, reason string) DailyTodoOperation {
		return DailyTodoOperation{Key: key, RecordID: id, Action: "conflict", Reason: reason}
	}
	knownState := func(r DailyTodoRow) bool {
		value, ok := in.StatusValues[r.State]
		actual, exists := r.Fields[in.StatusField]
		return ok && exists && reflect.DeepEqual(value, actual)
	}
	for _, d := range in.Desired {
		id, bound := in.Bindings[d.Key]
		if !bound {
			m := match{d.Date, d.Title}
			ids := candidates[m]
			if counts[m] > 1 || len(ids) > 1 {
				out = append(out, conflict(d.Key, "", "同日同标题存在多个候选，需要人工确认"))
				continue
			}
			if len(ids) == 0 {
				out = append(out, DailyTodoOperation{Key: d.Key, Action: "create", Changes: todoChanges(nil, d.Fields)})
				continue
			}
			id = ids[0]
			if _, occupied := reserved[id]; occupied {
				out = append(out, conflict(d.Key, id, "候选记录已绑定其他实例"))
				continue
			}
		}
		r, exists := rows[id]
		if !exists {
			out = append(out, conflict(d.Key, id, "绑定记录不存在，不能自动重建"))
			continue
		}
		if r.Date != d.Date {
			out = append(out, conflict(d.Key, id, "原行日期与排期实例不一致，需要确认"))
			continue
		}
		if !knownState(r) {
			out = append(out, conflict(d.Key, id, "原行状态未知或映射失效"))
			continue
		}
		if r.State == DailyTodoCancelled && !d.RestoreConfirmed {
			out = append(out, conflict(d.Key, id, "已取消原行需要明确恢复"))
			continue
		}
		if !bound && r.State == DailyTodoCompleted && d.State != DailyTodoCompleted {
			out = append(out, conflict(d.Key, id, "已有完成记录，需要确认绑定"))
			continue
		}
		changes := todoChanges(r.Fields, d.Fields)
		action := "unchanged"
		if !bound {
			action = "bind"
		}
		if len(changes) > 0 {
			action = "update"
		}
		out = append(out, DailyTodoOperation{Key: d.Key, RecordID: id, Action: action, Changes: changes})
	}
	for _, r := range in.Removals {
		id, bound := in.Bindings[r.Key]
		if !bound {
			continue
		}
		row, exists := rows[id]
		if !exists || !knownState(row) {
			out = append(out, conflict(r.Key, id, "取消前需要核对原行"))
			continue
		}
		if r.Date <= in.Today || row.State == DailyTodoCompleted || row.State == DailyTodoCancelled {
			continue
		}
		if row.Date != r.Date {
			out = append(out, conflict(r.Key, id, "原行日期已变更，不能自动取消"))
			continue
		}
		out = append(out, DailyTodoOperation{Key: r.Key, RecordID: id, Action: "cancel", Changes: todoChanges(row.Fields, map[string]any{in.StatusField: in.StatusValues[DailyTodoCancelled]})})
	}
	return out, nil
}
