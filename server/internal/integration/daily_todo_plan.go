package integration

import (
	"fmt"
	"reflect"
	"sort"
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
	Historical bool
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
	Candidates []string
	CanCreate bool
}

// Choices apply to one manual preview only; they never grant future automatic authorization.
type DailyTodoChoice struct {
	Key DailyTodoKey
	RecordID string
	Restore bool
	Skip bool
	Create bool
}

type DailyTodoPlanInput struct {
	Choices []DailyTodoChoice
	Today string
	// CompleteSnapshot must only be set after all remote pages were read successfully.
	CompleteSnapshot bool
	Desired          []DailyTodoOccurrence
	Removals         []DailyTodoRemoval
	Rows             []DailyTodoRow
	Bindings         map[DailyTodoKey]string
	AllowedFields    map[string]bool
	StatusField      string
	DateField        string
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
		if !validTodoKey(d.Key) || seen[d.Key] || !validTodoDate(d.Date) || strings.TrimSpace(d.Title) == "" || (d.State != DailyTodoPending && d.State != DailyTodoCompleted && d.State != DailyTodoCancelled) {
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
	choices := make(map[DailyTodoKey]DailyTodoChoice)
	for _, c := range in.Choices {
		if !seen[c.Key] || choices[c.Key].Key.HabitID != 0 || (c.Skip && (c.RecordID != "" || c.Restore || c.Create)) || (c.Create && (c.RecordID!="" || c.Restore)) || (!c.Skip && !c.Create && c.RecordID == "") {
			return nil, fmt.Errorf("每日 TODO 人工处理选项无效或已过期")
		}
		choices[c.Key] = c
		if c.RecordID != "" {
			if owner, exists := reserved[c.RecordID]; exists && owner != c.Key {
				return nil, fmt.Errorf("每日 TODO 人工选择的原行已被占用")
			}
			reserved[c.RecordID] = c.Key
		}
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
		choice := choices[d.Key]
		if choice.Skip {
			out = append(out, DailyTodoOperation{Key:d.Key, Action:"skip", Reason:"本次手动跳过"})
			continue
		}
		if (d.State == DailyTodoCancelled || d.Historical && d.RestoreConfirmed && d.State == DailyTodoPending) && choice.Create {
			return nil, fmt.Errorf("取消或恢复历史排期需要对应的飞书原行")
		}
		if bound && (choice.Create || choice.RecordID != "" && choice.RecordID != id) {
			return nil, fmt.Errorf("每日 TODO 不允许迁移已有原行绑定")
		}
		if !bound {
			m := match{d.Date, d.Title}
			ids := candidates[m]
			if choice.Create {
				for _,candidate:=range ids{
					if owner,occupied:=reserved[candidate];!occupied||owner==d.Key{return nil,fmt.Errorf("每日 TODO 仍有未绑定候选，不能直接创建")}
				}
				out=append(out,DailyTodoOperation{Key:d.Key,Action:"create",Changes:todoChanges(nil,d.Fields)})
				continue
			} else if choice.RecordID != "" {
				row, exists := rows[choice.RecordID]
				if !exists || row.Date != d.Date || row.Title != d.Title {
					return nil, fmt.Errorf("每日 TODO 选择的候选日期或标题已变化")
				}
				id = choice.RecordID
			} else {
				if counts[m] > 1 || len(ids) > 1 {
					op := conflict(d.Key, "", "同日同标题存在多个候选，需要人工确认")
					for _, candidate := range ids {
						if owner, occupied := reserved[candidate]; !occupied || owner == d.Key {
							op.Candidates = append(op.Candidates, candidate)
						}
					}
					sort.Strings(op.Candidates)
					op.CanCreate = len(op.Candidates)==0 && d.State != DailyTodoCancelled
					out = append(out, op)
					continue
				}
				if len(ids) == 0 {
					if d.State == DailyTodoCancelled || d.Historical && d.RestoreConfirmed && d.State == DailyTodoPending { continue }
					out = append(out, DailyTodoOperation{Key: d.Key, Action: "create", Changes: todoChanges(nil, d.Fields)})
					continue
				}
				id = ids[0]
			}
			if owner, occupied := reserved[id]; occupied && owner != d.Key {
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
		if d.State == DailyTodoCancelled {
			if r.State == DailyTodoCompleted {
				out = append(out, conflict(d.Key, id, "飞书原行已完成，不能覆盖为取消"))
				continue
			}
			reserved[id] = d.Key
			if r.State == DailyTodoCancelled {
				action := "unchanged"
				if !bound { action = "bind" }
				out = append(out, DailyTodoOperation{Key:d.Key,RecordID:id,Action:action})
			} else {
				out = append(out, DailyTodoOperation{Key:d.Key,RecordID:id,Action:"cancel",Changes:todoChanges(r.Fields,map[string]any{in.StatusField:in.StatusValues[DailyTodoCancelled]})})
			}
			continue
		}
		if d.RestoreConfirmed && r.State == DailyTodoCompleted && d.State != DailyTodoCompleted {
			out = append(out, conflict(d.Key, id, "飞书原行已完成，不能覆盖为待完成"))
			continue
		}
		if r.State == DailyTodoCancelled && !d.RestoreConfirmed && !(choice.Restore && choice.RecordID == id) {
			out = append(out, conflict(d.Key, id, "已取消原行需要明确恢复"))
			continue
		}
		if !bound && r.State == DailyTodoCompleted && d.State != DailyTodoCompleted && choice.RecordID != id {
			out = append(out, conflict(d.Key, id, "已有完成记录，需要确认绑定"))
			continue
		}
		reserved[id] = d.Key
		desired := d.Fields
		// Historical facts may complete an existing record but must not
		// rewrite the title, time, duration or classification of a past row.
		if d.Historical || d.RestoreConfirmed && r.State == DailyTodoCancelled { desired = map[string]any{in.StatusField:d.Fields[in.StatusField]} } else if in.DateField!="" {
			// Matching already established equal civil dates. Preserve the
			// original timestamp (including its time-of-day) on existing rows.
			desired=make(map[string]any,len(d.Fields))
			for field,value:=range d.Fields { if field!=in.DateField { desired[field]=value } }
		}
		changes := todoChanges(r.Fields, desired)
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
		if choice := choices[r.Key]; choice.Skip {
			out = append(out, DailyTodoOperation{Key:r.Key, Action:"skip", Reason:"本次手动跳过"})
			continue
		} else if choice.RecordID != "" || choice.Create { return nil,fmt.Errorf("每日 TODO 取消冲突不可强制覆盖") }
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
