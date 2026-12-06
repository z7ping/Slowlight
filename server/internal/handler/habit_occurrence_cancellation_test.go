package handler

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http/httptest"
	"testing"
	"time"

	"slowlight/internal/model"

	"github.com/gin-gonic/gin"
)

func TestHabitOccurrenceCancellationAndHistory(t *testing.T) {
	db := beginTx(t, setupTestDB(t))
	user := createTestUser(t, db)
	now := time.Now().In(model.UserLocation(user.Timezone))
	habit := model.Habit{UserID: user.ID, Name: "阅读", Frequency: "daily", CreatedAt: now.AddDate(0, 0, -7)}
	if err := db.Create(&habit).Error; err != nil {
		t.Fatal(err)
	}
	h := &HabitHandler{DB: db}
	r := newTestGin()
	r.Use(func(c *gin.Context) { withUser(c, user.ID) })
	r.GET("/habits/:id/occurrences", h.GetHabitOccurrences)
	r.PUT("/habits/:id/occurrences", h.SetHabitOccurrenceCancellation)
	r.POST("/habits/:id/occurrences/import", h.ImportHabitOccurrenceCancellations)
	r.POST("/habits/:id/checkin", h.CheckInHabit)
	base := fmt.Sprintf("/habits/%d", habit.ID)
	do := func(method, path string, payload any, want int) *httptest.ResponseRecorder {
		t.Helper()
		body, err := json.Marshal(payload)
		if err != nil {
			t.Fatal(err)
		}
		req := httptest.NewRequest(method, base+path, bytes.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		got := httptest.NewRecorder()
		r.ServeHTTP(got, req)
		if got.Code != want {
			t.Fatalf("%s %s: %d %s", method, path, got.Code, got.Body.String())
		}
		return got
	}
	today := now.Format("2006-01-02")
	change := func(cancelled bool, revision int, want int) {
		t.Helper()
		do("PUT", "/occurrences", map[string]any{
			"date": today, "occurrence_key": "day:" + today, "cancelled": cancelled, "expected_revision": revision,
		}, want)
	}
	change(true, 0, 200)
	do("POST", "/checkin", map[string]any{}, 409)
	change(false, 1, 200)
	change(true, 0, 409)
	do("POST", "/checkin", map[string]any{}, 200)
	change(true, 2, 409)

	yesterday := now.AddDate(0, 0, -1).Format("2006-01-02")
	importRows := func(dry bool) {
		t.Helper()
		do("POST", "/occurrences/import", map[string]any{
			"dry_run": dry, "items": []map[string]string{{"date": yesterday, "source_id": "feishu:recExample001"}},
		}, 200)
	}
	count := func(entity any, want int64) {
		t.Helper()
		var got int64
		if err := db.Model(entity).Where("habit_id = ?", habit.ID).Count(&got).Error; err != nil || got != want {
			t.Fatalf("记录数量: got %d, want %d, error %v", got, want, err)
		}
	}
	importRows(true)
	count(&model.HabitOccurrenceCancellation{}, 1)
	importRows(false)
	importRows(false)
	count(&model.HabitOccurrenceCancellation{}, 2)
	count(&model.HabitLog{}, 1)
	got := do("GET", "/occurrences?date="+yesterday, nil, 200)
	var result struct {
		Cancellations []model.HabitOccurrenceCancellation `json:"cancellations"`
	}
	if err := json.Unmarshal(got.Body.Bytes(), &result); err != nil ||
		len(result.Cancellations) != 1 || result.Cancellations[0].Date != yesterday {
		t.Fatalf("历史排期回执不符: %s", got.Body.String())
	}
}
