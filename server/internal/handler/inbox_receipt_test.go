package handler

import (
	"context"
	"errors"
	"fmt"
	"os"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
	"gorm.io/driver/postgres"
	"gorm.io/gorm"
	"gorm.io/gorm/logger"

	"slowlight/internal/model"
)

func TestInboxReceiptPostgres(t *testing.T) {
	db := setupTestDB(t)
	user := createTestUser(t, db)
	other := createTestUser(t, db)
	// 旧账号保留同名普通清单，首次集成写入需要并发补齐真正的收集箱。
	legacyList := model.List{UserID: user.ID, Name: "收集箱"}
	require.NoError(t, db.Create(&legacyList).Error)
	oldFallback := model.List{UserID: user.ID, Name: "默认收集箱"}
	require.NoError(t, db.Create(&oldFallback).Error)
	require.NoError(t, db.Delete(&oldFallback).Error)
	t.Cleanup(func() {
		for _, id := range []uint{user.ID, other.ID} {
			db.Unscoped().Where("user_id = ?", id).Delete(&model.Task{})
			db.Unscoped().Where("user_id = ?", id).Delete(&model.List{})
			db.Unscoped().Delete(&model.User{}, id)
		}
	})

	ctx := context.Background()
	inbox := NewInboxHandler(db)
	const first = "00000000-0000-4000-8000-000000000001"
	const second = "00000000-0000-4000-8000-000000000002"
	const failed = "00000000-0000-4000-8000-000000000003"
	const title = "回执并发测试"

	type outcome struct {
		result inboxWriteResult
		err    error
	}
	const requests = 10
	outcomes := make(chan outcome, requests+1)
	start := make(chan struct{})
	var writers sync.WaitGroup
	for range requests {
		writers.Add(1)
		go func() {
			defer writers.Done()
			<-start
			result, err := inbox.writeWithReceipt(ctx, user.ID, first, title)
			outcomes <- outcome{result, err}
		}()
	}
	writers.Add(1)
	go func() {
		defer writers.Done()
		<-start
		result, err := inbox.writeWithReceipt(ctx, user.ID, second, title)
		outcomes <- outcome{result, err}
	}()
	close(start)
	writers.Wait()
	close(outcomes)

	created := 0
	ids := make(map[string]uint)
	for item := range outcomes {
		require.NoError(t, item.err)
		require.NotZero(t, item.result.ID)
		if id, exists := ids[item.result.RequestID]; exists {
			require.Equal(t, id, item.result.ID)
		}
		ids[item.result.RequestID] = item.result.ID
		if item.result.Status == "created" {
			created++
		}
	}
	require.Equal(t, 2, created)
	require.NotEqual(t, ids[first], ids[second])
	var taskCount, listCount int64
	require.NoError(t, db.Model(&model.Task{}).Where("user_id = ?", user.ID).Count(&taskCount).Error)
	require.NoError(t, db.Model(&model.List{}).Where("user_id = ? AND is_inbox", user.ID).Count(&listCount).Error)
	require.EqualValues(t, 2, taskCount)
	require.EqualValues(t, 1, listCount)

	_, err := inbox.writeWithReceipt(ctx, user.ID, first, "另一个标题")
	require.ErrorIs(t, err, errInboxRequestConflict)
	otherResult, err := inbox.writeWithReceipt(ctx, other.ID, first, title)
	require.NoError(t, err)
	require.NotEqual(t, ids[first], otherResult.ID)

	// 模拟任务创建后、写入回执之前失败，任务和回执都必须回滚。
	failingDB, err := gorm.Open(postgres.Open(os.Getenv("TEST_DATABASE_URL")), &gorm.Config{
		Logger: logger.Default.LogMode(logger.Silent),
	})
	require.NoError(t, err)
	sqlDB, err := failingDB.DB()
	require.NoError(t, err)
	defer sqlDB.Close()
	failure := errors.New("测试事务回滚")
	require.NoError(t, failingDB.Callback().Create().After("gorm:create").Register("test:fail_inbox_task", func(tx *gorm.DB) {
		if tx.Statement.Table == "tasks" {
			tx.AddError(failure)
		}
	}))
	_, err = NewInboxHandler(failingDB).writeWithReceipt(ctx, user.ID, failed, "回滚样例")
	require.ErrorIs(t, err, failure)
	var rolledBack int64
	require.NoError(t, db.Model(&model.Task{}).Where("user_id = ? AND title = ?", user.ID, "回滚样例").Count(&rolledBack).Error)
	require.Zero(t, rolledBack)
	retry, err := inbox.writeWithReceipt(ctx, user.ID, failed, "回滚样例")
	require.NoError(t, err)
	require.Equal(t, "created", retry.Status)

	// 原任务移动或软删除后，重试只返回原有回执。
	require.NoError(t, db.Model(&model.Task{}).Where("id = ?", ids[first]).Update("list_id", legacyList.ID).Error)
	moved, err := inbox.writeWithReceipt(ctx, user.ID, first, title)
	require.NoError(t, err)
	require.Equal(t, ids[first], moved.ID)
	require.Equal(t, "replayed", moved.Status)
	require.NoError(t, db.Delete(&model.Task{}, ids[first]).Error)
	deleted, err := inbox.writeWithReceipt(ctx, user.ID, first, title)
	require.NoError(t, err)
	require.Equal(t, moved, deleted)

	now := time.Now().UTC()
	require.NoError(t, db.Model(&model.InboxWriteReceipt{}).Where("user_id = ? AND request_id = ?", user.ID, first).
		Update("created_at", now.Add(-inboxReceiptRetention-time.Hour)).Error)
	require.NoError(t, deleteExpiredInboxReceipts(db.Where("user_id = ?", user.ID), now))
	var stored []model.InboxWriteReceipt
	require.NoError(t, db.Where("user_id IN ?", []uint{user.ID, other.ID}).Find(&stored).Error)
	require.Len(t, stored, 3, fmt.Sprintf("账号 %d 的到期回执应被清除", user.ID))
}
