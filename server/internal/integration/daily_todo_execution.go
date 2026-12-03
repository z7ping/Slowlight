package integration

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"sort"
	"time"
)

const (
	DailyTodoConfirmed = "confirmed"
	DailyTodoRejected  = "rejected"
	DailyTodoUnknown   = "unknown"
	DailyTodoPendingAttempt = "pending"
)

type DailyTodoMutation struct {
	Operation DailyTodoOperation
	Date      string
	Title string
}

type DailyTodoReceipt struct {
	State    string
	RecordID string
}

type DailyTodoExecutionResult struct {
	Confirmed, Rejected, Unknown, Unchanged, Skipped int
}

type DailyTodoJournal interface {
	Begin(context.Context, DailyTodoMutation, string) error
	Finish(context.Context, DailyTodoMutation, string, DailyTodoReceipt) error
}

type DailyTodoWriter func(context.Context, DailyTodoMutation, string) DailyTodoReceipt

// DailyTodoUUID generates a Feishu-compatible UUIDv4 without a new dependency.
func DailyTodoUUID() (string, error) {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "", err
	}
	b[6] = (b[6] & 0x0f) | 0x40
	b[8] = (b[8] & 0x3f) | 0x80
	s := hex.EncodeToString(b[:])
	return s[:8]+"-"+s[8:12]+"-"+s[12:16]+"-"+s[16:20]+"-"+s[20:], nil
}

// DailyTodoPlanDigest binds manual approval to a target, configuration revision,
// current civil day, and complete, deterministic server-generated operations.
func DailyTodoPlanDigest(target uint, revision uint64, day string, items []DailyTodoMutation) (string, error) {
	if target == 0 || revision == 0 || !validTodoDate(day) {
		return "", fmt.Errorf("每日 TODO 预览上下文无效")
	}
	ordered := append([]DailyTodoMutation(nil), items...)
	sort.Slice(ordered, func(i, j int) bool {
		a, b := ordered[i].Operation.Key, ordered[j].Operation.Key
		if a.HabitID != b.HabitID { return a.HabitID < b.HabitID }
		return a.Occurrence < b.Occurrence
	})
	data, err := json.Marshal(struct {
		Target uint
		Revision uint64
		Day string
		Items []DailyTodoMutation
	}{target, revision, day, ordered})
	if err != nil { return "", err }
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:]), nil
}

func validateDailyTodoMutations(items []DailyTodoMutation) error {
	keys := make(map[DailyTodoKey]bool)
	records := make(map[string]bool)
	for _, item := range items {
		op := item.Operation
		if !validTodoKey(op.Key) || len(op.Key.Occurrence)>120 || !validTodoDate(item.Date) || keys[op.Key] {
			return fmt.Errorf("每日 TODO 执行实例无效或重复")
		}
		keys[op.Key] = true
		switch op.Action {
		case "skip":
			if op.RecordID!="" || len(op.Changes)!=0 { return fmt.Errorf("每日 TODO 跳过计划无效") }
		case "create":
			if op.RecordID != "" || len(op.Changes)==0 { return fmt.Errorf("每日 TODO 新建计划无效") }
		case "update", "cancel":
			if !todoIdentifier(op.RecordID) || len(op.Changes)==0 { return fmt.Errorf("每日 TODO 更新计划无效") }
		case "bind", "unchanged":
			if !todoIdentifier(op.RecordID) || len(op.Changes)!=0 { return fmt.Errorf("每日 TODO 绑定计划无效") }
		default:
			return fmt.Errorf("每日 TODO 预览仍有冲突或未知操作")
		}
		if op.RecordID != "" {
			if records[op.RecordID] { return fmt.Errorf("每日 TODO 多个实例操作同一原行") }
			records[op.RecordID] = true
		}
	}
	return nil
}

// ExecuteDailyTodoMutations only accepts a fresh server-generated plan.
// The caller must hold the persistent target claim throughout execution.
// A rejected row may be retried from a new plan. Unknown stops the entire run
// and is never retransmitted by this function.
func ExecuteDailyTodoMutations(ctx context.Context, items []DailyTodoMutation, journal DailyTodoJournal, write DailyTodoWriter) (DailyTodoExecutionResult, error) {
	var result DailyTodoExecutionResult
	if journal==nil || write==nil { return result, fmt.Errorf("每日 TODO 执行器未就绪") }
	if err:=validateDailyTodoMutations(items); err!=nil { return result, err }
	for _, item := range items {
		if err:=ctx.Err(); err!=nil { return result, err }
		op:=item.Operation
		if op.Action=="unchanged" { result.Unchanged++; continue }
		if op.Action=="skip" { result.Skipped++; continue }
		token, err:=DailyTodoUUID()
		if err!=nil { return result, err }
		if err:=journal.Begin(ctx,item,token); err!=nil { return result, err }
		receipt:=DailyTodoReceipt{State:DailyTodoConfirmed, RecordID:op.RecordID}
		if op.Action!="bind" { receipt=write(ctx,item,token) }
		switch receipt.State {
		case DailyTodoConfirmed:
			if !todoIdentifier(receipt.RecordID) || (op.RecordID!="" && receipt.RecordID!=op.RecordID) {
				receipt=DailyTodoReceipt{State:DailyTodoUnknown,RecordID:op.RecordID}
			}
		case DailyTodoRejected, DailyTodoUnknown:
		default:
			receipt=DailyTodoReceipt{State:DailyTodoUnknown,RecordID:op.RecordID}
		}
		// Finalize even if the caller canceled after sending the request.
		// A failed finalize leaves the durable pending attempt for reconciliation.
		finishCtx,cancel:=context.WithTimeout(context.WithoutCancel(ctx),10*time.Second)
		err=journal.Finish(finishCtx,item,token,receipt)
		cancel()
		if err!=nil { result.Unknown++; return result, fmt.Errorf("每日 TODO 写入结果未能持久化: %w",err) }
		switch receipt.State {
		case DailyTodoConfirmed: result.Confirmed++
		case DailyTodoRejected: result.Rejected++
		case DailyTodoUnknown: result.Unknown++; return result,fmt.Errorf("每日 TODO 写入结果未确认，停止后续写入")
		}
	}
	return result,nil
}
