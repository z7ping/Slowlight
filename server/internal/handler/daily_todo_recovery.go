package handler

import (
	"context"
	"fmt"
	"time"

	"gorm.io/gorm"
	"gorm.io/gorm/clause"
	"slowlight/internal/integration"
	"slowlight/internal/model"
)

// Recover uses the same database fence as Run. A stale timestamp alone
// never permits takeover. Pending rows become unknown and remain blocked
// until explicitly reconciled; no Feishu write is performed here.
func(s DailyTodoService) Recover(ctx context.Context,userID,targetID uint,revision uint64,now time.Time)error{
	return s.withDailyTodoFence(ctx,targetID,func()error{
		return s.DB.WithContext(ctx).Transaction(func(tx *gorm.DB)error{
			var t model.DailyTodoTarget
			if err:=tx.Clauses(clause.Locking{Strength:"UPDATE"}).Where("id = ? AND user_id = ?",targetID,userID).First(&t).Error;err!=nil{return err}
			if t.Revision!=revision||t.RunToken==""||t.RunStartedAt==nil||now.Sub(*t.RunStartedAt)<10*time.Minute{return fmt.Errorf("每日 TODO 无可恢复的遗留执行锁（至少10分钟）")}
			if err:=tx.Model(&model.DailyTodoAttempt{}).Where("target_id = ? AND state = ?",t.ID,integration.DailyTodoPendingAttempt).Update("state",integration.DailyTodoUnknown).Error;err!=nil{return err}
			return tx.Model(&t).Updates(map[string]any{"run_token":"","run_started_at":nil,"auto_enabled":false,"manual_verified":false,"last_result":"unknown"}).Error
		})
	})
}
