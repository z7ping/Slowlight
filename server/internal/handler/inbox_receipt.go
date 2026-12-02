package handler

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"log"
	"net/http"
	"regexp"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
	"gorm.io/gorm/clause"

	"slowlight/internal/model"
)

const inboxReceiptRetention = 7 * 24 * time.Hour

var (
	inboxRequestIDPattern   = regexp.MustCompile("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
	errInboxRequestConflict = errors.New("inbox request ID already used for a different title")
)

type inboxWriteResult struct {
	ID        uint   `json:"id"`
	Title     string `json:"title"`
	RequestID string `json:"request_id"`
	Status    string `json:"status"`
}

func (h *InboxHandler) quickAddWithReceipt(c *gin.Context) {
	headers := c.Request.Header.Values("Idempotency-Key")
	if len(headers) != 1 || !inboxRequestIDPattern.MatchString(strings.ToLower(headers[0])) {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Idempotency-Key 必须为 UUID"})
		return
	}
	requestID := strings.ToLower(headers[0])

	var req struct {
		Title string `json:"title"`
	}
	if err := decodeIntegrationJSON(c, &req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "请求体只接受 title"})
		return
	}
	title := strings.TrimSpace(req.Title)
	if !validIntegrationText(title, 500) {
		c.JSON(http.StatusBadRequest, gin.H{"error": "标题须为 1 至 500 个字符"})
		return
	}

	result, err := h.writeWithReceipt(c.Request.Context(), c.GetUint("userID"), requestID, title)
	switch {
	case errors.Is(err, errInboxRequestConflict):
		c.JSON(http.StatusConflict, gin.H{"error": "该请求 ID 已用于不同标题", "request_id": requestID})
	case err != nil:
		c.JSON(http.StatusInternalServerError, gin.H{"error": "收集箱写入结果未确认", "request_id": requestID})
	default:
		c.JSON(http.StatusCreated, result)
	}
}

func (h *InboxHandler) writeWithReceipt(ctx context.Context, userID uint, requestID, title string) (inboxWriteResult, error) {
	digest := sha256.Sum256([]byte(title))
	titleHash := hex.EncodeToString(digest[:])
	result := inboxWriteResult{Title: title, RequestID: requestID}
	db := h.DB.Session(&gorm.Session{Context: ctx, Logger: integrationDBLogger})
	err := db.Transaction(func(tx *gorm.DB) error {
		receipt := model.InboxWriteReceipt{UserID: userID, RequestID: requestID, TitleHash: titleHash}
		reservation := tx.Clauses(clause.OnConflict{
			Columns:   []clause.Column{{Name: "user_id"}, {Name: "request_id"}},
			DoNothing: true,
		}).Create(&receipt)
		if reservation.Error != nil {
			return reservation.Error
		}
		if reservation.RowsAffected == 0 {
			// PostgreSQL 等待并发事务提交；此查询可读取对方已完成的回执。
			if err := tx.Where("user_id = ? AND request_id = ?", userID, requestID).Take(&receipt).Error; err != nil {
				return err
			}
			if receipt.TitleHash != titleHash {
				return errInboxRequestConflict
			}
			result.ID = receipt.TaskID
			result.Status = "replayed"
			return nil
		}

		inboxHandler := NewInboxHandler(tx)
		inbox, err := inboxHandler.getOrCreateInbox(userID)
		if err != nil {
			return err
		}
		task, err := inboxHandler.createInboxTask(userID, inbox, title, nil)
		if err != nil {
			return err
		}
		if err := tx.Model(&receipt).Update("task_id", task.ID).Error; err != nil {
			return err
		}
		result.ID = task.ID
		result.Status = "created"
		return nil
	})
	return result, err
}

func deleteExpiredInboxReceipts(db *gorm.DB, now time.Time) error {
	return db.Where("created_at < ?", now.Add(-inboxReceiptRetention)).Delete(&model.InboxWriteReceipt{}).Error
}

func StartInboxReceiptCleanup(db *gorm.DB) {
	go func() {
		ticker := time.NewTicker(time.Hour)
		defer ticker.Stop()
		for {
			ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
			err := deleteExpiredInboxReceipts(db.WithContext(ctx), time.Now().UTC())
			cancel()
			if err != nil {
				log.Print("清理过期收集箱回执失败")
			}
			<-ticker.C
		}
	}()
}
