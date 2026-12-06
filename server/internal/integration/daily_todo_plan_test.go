package integration

import "testing"

func todoFixture() DailyTodoPlanInput {
	return DailyTodoPlanInput{Today: "2026-12-03", CompleteSnapshot: true, AllowedFields: map[string]bool{"title": true, "status": true, "duration": true}, StatusField: "status", StatusValues: map[DailyTodoState]any{DailyTodoPending: "todo", DailyTodoCompleted: "done", DailyTodoCancelled: "cancelled"}, Bindings: map[DailyTodoKey]string{}}
}
func todoDesired(id uint, occurrence, date, title string, state DailyTodoState) DailyTodoOccurrence {
	return DailyTodoOccurrence{Key: DailyTodoKey{id, occurrence}, Date: date, Title: title, State: state, Fields: map[string]any{"title": title, "status": todoFixture().StatusValues[state], "duration": 30}}
}
func todoRow(id string, d DailyTodoOccurrence) DailyTodoRow {
	return DailyTodoRow{RecordID: id, Date: d.Date, Title: d.Title, State: d.State, Fields: d.Fields}
}
func todoPlan(t *testing.T, in DailyTodoPlanInput) []DailyTodoOperation {
	t.Helper()
	ops, err := PlanDailyTodo(in)
	if err != nil {
		t.Fatal(err)
	}
	return ops
}
func TestDailyTodoPlanBindRenameAndRepeat(t *testing.T) {
	in := todoFixture()
	d := todoDesired(1, "day:2026-12-04", "2026-12-04", "播客", DailyTodoPending)
	in.Desired = []DailyTodoOccurrence{d}
	in.Rows = []DailyTodoRow{todoRow("rec1", d)}
	if op := todoPlan(t, in)[0]; op.Action != "bind" || op.RecordID != "rec1" {
		t.Fatal(op)
	}
	in.Bindings[d.Key] = "rec1"
	renamed := todoDesired(1, d.Key.Occurrence, d.Date, "通勤听播客", DailyTodoCompleted)
	in.Desired[0] = renamed
	if op := todoPlan(t, in)[0]; op.Action != "update" || op.RecordID != "rec1" || len(op.Changes) != 2 {
		t.Fatal(op)
	}
	in.Rows[0] = todoRow("rec1", renamed)
	in.Rows[0].Fields = map[string]any{"title": renamed.Title, "status": "done", "duration": 30, "notes": "外部备注"}
	if op := todoPlan(t, in)[0]; op.Action != "unchanged" || len(op.Changes) != 0 {
		t.Fatal(op)
	}
}
func TestDailyTodoPlanAmbiguityAndMissingBinding(t *testing.T) {
	in := todoFixture()
	d := todoDesired(1, "day:2026-12-04", "2026-12-04", "播客", DailyTodoPending)
	in.Desired = []DailyTodoOccurrence{d}
	if op := todoPlan(t, in)[0]; op.Action != "create" {
		t.Fatal(op)
	}
	in.Rows = []DailyTodoRow{todoRow("rec1", d), todoRow("rec2", d)}
	if op := todoPlan(t, in)[0]; op.Action != "conflict" {
		t.Fatal(op)
	}
	in.Bindings[d.Key] = "missing"
	if op := todoPlan(t, in)[0]; op.Action != "conflict" {
		t.Fatal(op)
	}
	delete(in.Bindings, d.Key)
	in.Rows = nil
	other := d
	other.Key.Occurrence = "event:another"
	in.Desired = append(in.Desired, other)
	for _, op := range todoPlan(t, in) {
		if op.Action != "conflict" {
			t.Fatal(op)
		}
	}
}
func TestDailyTodoPlanCancellationAndRestore(t *testing.T) {
	in := todoFixture()
	future := todoDesired(1, "day:2026-12-04", "2026-12-04", "播客", DailyTodoPending)
	past := todoDesired(1, "day:2026-12-02", "2026-12-02", "播客", DailyTodoPending)
	done := todoDesired(1, "day:2026-12-05", "2026-12-05", "播客", DailyTodoCompleted)
	in.Rows = []DailyTodoRow{todoRow("future", future), todoRow("past", past), todoRow("done", done)}
	in.Bindings = map[DailyTodoKey]string{future.Key: "future", past.Key: "past", done.Key: "done"}
	if ops := todoPlan(t, in); len(ops) != 0 {
		t.Fatal(ops)
	}
	in.Removals = []DailyTodoRemoval{{future.Key, future.Date}, {past.Key, past.Date}, {done.Key, done.Date}}
	ops := todoPlan(t, in)
	if len(ops) != 1 || ops[0].Action != "cancel" || len(ops[0].Changes) != 1 {
		t.Fatal(ops)
	}
	in.Rows[0].State = DailyTodoCancelled
	in.Rows[0].Fields = map[string]any{"title": future.Title, "status": "cancelled", "duration": 30}
	in.Removals = nil
	in.Desired = []DailyTodoOccurrence{future}
	if op := todoPlan(t, in)[0]; op.Action != "conflict" {
		t.Fatal(op)
	}
	in.Desired[0].RestoreConfirmed = true
	if op := todoPlan(t, in)[0]; op.Action != "update" || len(op.Changes) != 1 {
		t.Fatal(op)
	}
}
func TestDailyTodoPlanRejectsIncompleteAndUnsafeFields(t *testing.T) {
	in := todoFixture()
	in.CompleteSnapshot = false
	if _, err := PlanDailyTodo(in); err == nil {
		t.Fatal("incomplete snapshot accepted")
	}
	in.CompleteSnapshot = true
	d := todoDesired(1, "day:2026-12-04", "2026-12-04", "播客", DailyTodoPending)
	d.Fields["unowned"] = "unsafe"
	in.Desired = []DailyTodoOccurrence{d}
	if _, err := PlanDailyTodo(in); err == nil {
		t.Fatal("unauthorized field accepted")
	}
	delete(d.Fields, "unowned")
	in.Rows = []DailyTodoRow{todoRow("rec1", d)}
	in.Rows[0].State = "unknown"
	if op := todoPlan(t, in)[0]; op.Action != "conflict" {
		t.Fatal(op)
	}
}

func TestDailyTodoExplicitCancellationPreservesSource(t *testing.T) {
	in := todoFixture()
	pending := todoDesired(1, "day:2026-12-04", "2026-12-04", "播客", DailyTodoPending)
	cancelled := todoDesired(1, pending.Key.Occurrence, pending.Date, pending.Title, DailyTodoCancelled)
	in.Desired = []DailyTodoOccurrence{cancelled}
	if ops := todoPlan(t, in); len(ops) != 0 {
		t.Fatal(ops)
	}
	in.Rows = []DailyTodoRow{todoRow("rec1", pending)}
	in.Rows[0].Fields["notes"] = "保留备注"
	op := todoPlan(t, in)[0]
	if op.Action != "cancel" || op.RecordID != "rec1" || len(op.Changes) != 1 {
		t.Fatal(op)
	}
	in.Rows[0].State = DailyTodoCompleted
	if op := todoPlan(t, in)[0]; op.Action != "conflict" {
		t.Fatal(op)
	}
	in.Rows[0] = todoRow("rec1", cancelled)
	if op := todoPlan(t, in)[0]; op.Action != "bind" || len(op.Changes) != 0 {
		t.Fatal(op)
	}
}
