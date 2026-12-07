package handler

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"regexp"
	"strconv"
	"time"

	"slowlight/internal/model"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
	"gorm.io/gorm/clause"
)

var restFactKey = regexp.MustCompile(`^rest-[0-9a-f]{32}$`)
var restFactDevice = regexp.MustCompile(`^[0-9a-f]{64}$`)
var errRestFactConflict = errors.New("rest fact identity conflict")

type restFactInput struct {
	AccountID       uint      `json:"account_id"`
	ClientKey       string    `json:"client_key"`
	DeviceID        string    `json:"device_id"`
	StartedAt       time.Time `json:"started_at"`
	EndedAt         time.Time `json:"ended_at"`
	DurationSeconds int       `json:"duration_seconds"`
}

func (r restFactInput) valid(now time.Time) bool {
	// Limit pathological durations/clock values without silently correcting them.
	return r.AccountID > 0 && restFactKey.MatchString(r.ClientKey) &&
		restFactDevice.MatchString(r.DeviceID) && !r.StartedAt.IsZero() &&
		r.StartedAt.Nanosecond()%1000000 == 0 && r.EndedAt.Nanosecond()%1000000 == 0 &&
		r.EndedAt.After(r.StartedAt) && !r.EndedAt.After(now.Add(5*time.Minute)) &&
		r.DurationSeconds > 0 && r.DurationSeconds <= 86400 &&
		r.EndedAt.Sub(r.StartedAt)/time.Second == time.Duration(r.DurationSeconds) &&
		r.EndedAt.Sub(r.StartedAt) <= 24*time.Hour
}

// UploadRestFact is session-authenticated. Unlike the old live reminder
// transitions, an immutable fact never opens or advances a work session.
func (h *ReminderHandler) UploadRestFact(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 4096)
	decoder := json.NewDecoder(c.Request.Body)
	decoder.DisallowUnknownFields()
	var input restFactInput
	if err := decoder.Decode(&input); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"code": "invalid_rest_fact"})
		return
	}
	var trailing interface{}
	if err := decoder.Decode(&trailing); err != io.EOF {
		c.JSON(http.StatusBadRequest, gin.H{"code": "invalid_rest_fact"})
		return
	}
	account := c.GetUint("userID")
	if account == 0 || account != input.AccountID {
		c.JSON(http.StatusForbidden, gin.H{"code": "rest_account_mismatch"})
		return
	}
	if !input.valid(time.Now()) {
		c.JSON(http.StatusBadRequest, gin.H{"code": "invalid_rest_fact"})
		return
	}

	candidate := model.ReminderRestFact{
		UserID: account, ClientKey: input.ClientKey, DeviceID: input.DeviceID,
		StartedAt: input.StartedAt.UTC(), EndedAt: input.EndedAt.UTC(),
		DurationSeconds: input.DurationSeconds,
	}
	var fact model.ReminderRestFact
	err := h.DB.WithContext(c.Request.Context()).Transaction(func(tx *gorm.DB) error {
		// The unique account/client key protects lost replies and concurrent
		// retries. The first accepted payload is immutable.
		if err := tx.Clauses(clause.OnConflict{
			Columns: []clause.Column{{Name: "user_id"}, {Name: "client_key"}},
			DoNothing: true,
		}).Create(&candidate).Error; err != nil {
			return err
		}
		if err := tx.Where("user_id = ? AND client_key = ?", account, input.ClientKey).Take(&fact).Error; err != nil {
			return err
		}
		if fact.DeviceID != input.DeviceID || !fact.StartedAt.Equal(input.StartedAt) ||
			!fact.EndedAt.Equal(input.EndedAt) || fact.DurationSeconds != input.DurationSeconds {
			return errRestFactConflict
		}
		return nil
	})
	if errors.Is(err, errRestFactConflict) {
		c.JSON(http.StatusConflict, gin.H{"code": "rest_fact_conflict"})
		return
	}
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"code": "rest_fact_unconfirmed"})
		return
	}
	fact.StartedAt, fact.EndedAt = fact.StartedAt.UTC(), fact.EndedAt.UTC()
	c.JSON(http.StatusOK, gin.H{"version": 1, "rest_fact": fact})
}


// ListRestFacts returns a bounded, complete start-time window from one
// authenticated account. No legacy paired sessions are inferred as facts.
// The single SELECT gives a consistent statement snapshot; overflow is an
// explicit error, never a truncated successful history.
func (h *ReminderHandler) ListRestFacts(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	account := c.GetUint("userID")
	requested, err := strconv.ParseUint(c.Query("account_id"), 10, 64)
	// Agents need not discover an account ID: the authenticated owner is authoritative.
	// Keep explicit assertions mandatory for existing device-session callers.
	if c.GetBool(integrationContextKey) && !c.Request.URL.Query().Has("account_id") {
		requested, err = uint64(account), nil
	}
	if err != nil || requested == 0 {
		c.JSON(http.StatusBadRequest, gin.H{"code": "invalid_rest_account"})
		return
	}
	if account == 0 || uint64(account) != requested {
		c.JSON(http.StatusForbidden, gin.H{"code": "rest_account_mismatch"})
		return
	}
	db := h.DB.WithContext(c.Request.Context()).Where("user_id = ?", account)
	if key := c.Query("client_key"); key != "" {
		if !restFactKey.MatchString(key) || c.Query("from") != "" || c.Query("until") != "" {
			c.JSON(http.StatusBadRequest, gin.H{"code": "invalid_rest_key"})
			return
		}
		var fact model.ReminderRestFact
		err := db.Where("client_key = ?", key).Take(&fact).Error
		if errors.Is(err, gorm.ErrRecordNotFound) {
			c.JSON(http.StatusNotFound, gin.H{"version": 1, "account_id": account, "client_key": key, "code": "rest_fact_not_found"})
			return
		}
		if err != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"code": "rest_fact_unconfirmed"})
			return
		}
		fact.StartedAt, fact.EndedAt = fact.StartedAt.UTC(), fact.EndedAt.UTC()
		c.JSON(http.StatusOK, gin.H{"version": 1, "rest_fact": fact})
		return
	}
	from, e1 := time.Parse(time.RFC3339Nano, c.Query("from"))
	until, e2 := time.Parse(time.RFC3339Nano, c.Query("until"))
	if e1 != nil || e2 != nil || !until.After(from) || until.Sub(from) > 33*24*time.Hour {
		c.JSON(http.StatusBadRequest, gin.H{"code": "invalid_rest_window"})
		return
	}
	const maxFacts = 2000
	facts := make([]model.ReminderRestFact, 0)
	if err := db.Where("started_at >= ? AND started_at < ?", from, until).
		Order("started_at ASC, id ASC").Limit(maxFacts+1).Find(&facts).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"code": "rest_fact_unconfirmed"})
		return
	}
	if len(facts) > maxFacts {
		c.JSON(http.StatusRequestEntityTooLarge, gin.H{"code": "rest_history_capacity"})
		return
	}
	for i := range facts {
		facts[i].StartedAt, facts[i].EndedAt = facts[i].StartedAt.UTC(), facts[i].EndedAt.UTC()
	}
	c.JSON(http.StatusOK, gin.H{"version": 1, "account_id": account,
		"from": from.UTC(), "until": until.UTC(), "complete": true, "rows": facts})
}
