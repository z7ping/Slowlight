package handler

import (
	"crypto/subtle"
	"encoding/base64"
	"errors"
	"net/http"
	"time"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
	"gorm.io/gorm/clause"

	"slowlight/internal/model"
)

const cliLoginLifetime = 5 * time.Minute

var errCLILoginUnavailable = errors.New("CLI login unavailable")

type cliLoginRequest struct {
	Code      string `json:"code"`
	PollToken string `json:"poll_token"`
}

func validCLILoginSecret(value string) bool {
	if len(value) != base64.RawURLEncoding.EncodedLen(32) {
		return false
	}
	decoded, err := base64.RawURLEncoding.Strict().DecodeString(value)
	return err == nil && len(decoded) == 32
}

func bindCLILogin(c *gin.Context, requirePoll bool) (cliLoginRequest, bool) {
	var req cliLoginRequest
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 1024)
	if c.ShouldBindJSON(&req) != nil || !validCLILoginSecret(req.Code) ||
		(requirePoll && !validCLILoginSecret(req.PollToken)) {
		c.JSON(http.StatusBadRequest, gin.H{"error": "CLI 授权参数无效"})
		return req, false
	}
	return req, true
}

func (h *AuthHandler) StartCLILogin(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	code, err := oauthRandom()
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "无法生成 CLI 授权码"})
		return
	}
	poll, err := oauthRandom()
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "无法生成 CLI 轮询凭据"})
		return
	}
	now := time.Now().UTC()
	if err := h.DB.Where("expires_at <= ?", now).Delete(&model.CLILoginSession{}).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "无法清理过期的 CLI 授权"})
		return
	}
	grant := model.CLILoginSession{CodeHash: refreshHash(code), PollHash: refreshHash(poll), ExpiresAt: now.Add(cliLoginLifetime)}
	if err := h.DB.Create(&grant).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "无法创建 CLI 授权"})
		return
	}
	c.JSON(http.StatusCreated, gin.H{"code": code, "poll_token": poll, "expires_in": int(cliLoginLifetime.Seconds())})
}

func (h *AuthHandler) ApproveCLILogin(c *gin.Context) {
	req, ok := bindCLILogin(c, false)
	if !ok {
		return
	}
	userID := c.GetUint("userID")
	if userID == 0 {
		c.JSON(http.StatusUnauthorized, gin.H{"error": "请先登录 Slowlight"})
		return
	}
	updated := h.DB.Model(&model.CLILoginSession{}).
		Where("code_hash = ? AND expires_at > ? AND claimed_at IS NULL AND user_id IN ?", refreshHash(req.Code), time.Now().UTC(), []uint{0, userID}).
		Update("user_id", userID)
	if updated.Error != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "CLI 授权结果未确认"})
		return
	}
	if updated.RowsAffected != 1 {
		c.JSON(http.StatusConflict, gin.H{"error": "CLI 授权码已失效或已被使用"})
		return
	}
	c.Status(http.StatusNoContent)
}

func (h *AuthHandler) PollCLILogin(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	req, ok := bindCLILogin(c, true)
	if !ok {
		return
	}
	var token, refresh string
	err := h.DB.Transaction(func(tx *gorm.DB) error {
		var grant model.CLILoginSession
		err := tx.Clauses(clause.Locking{Strength: "UPDATE"}).
			First(&grant, "code_hash = ?", refreshHash(req.Code)).Error
		if errors.Is(err, gorm.ErrRecordNotFound) {
			return errCLILoginUnavailable
		}
		if err != nil {
			return err
		}
		now := time.Now().UTC()
		if subtle.ConstantTimeCompare([]byte(grant.PollHash), []byte(refreshHash(req.PollToken))) != 1 ||
			!grant.ExpiresAt.After(now) || grant.ClaimedAt != nil {
			return errCLILoginUnavailable
		}
		if grant.UserID == 0 {
			return nil
		}
		var user model.User
		err = tx.Select("id").First(&user, grant.UserID).Error
		if errors.Is(err, gorm.ErrRecordNotFound) {
			return errCLILoginUnavailable
		}
		if err != nil {
			return err
		}
		updated := tx.Model(&grant).Where("claimed_at IS NULL").Update("claimed_at", now)
		if updated.Error != nil {
			return updated.Error
		}
		if updated.RowsAffected != 1 {
			return errCLILoginUnavailable
		}
		token, refresh, err = issueAuthSession(tx, grant.UserID, "cli")
		return err
	})
	if errors.Is(err, errCLILoginUnavailable) {
		c.JSON(http.StatusGone, gin.H{"error": "CLI 授权会话已失效"})
		return
	}
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "CLI 登录结果未确认"})
		return
	}
	if token == "" {
		c.JSON(http.StatusOK, gin.H{"status": "pending"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"status": "complete", "token": token, "refresh_token": refresh})
}
