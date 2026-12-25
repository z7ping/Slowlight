package handler

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strconv"
	"testing"

	"github.com/gin-gonic/gin"

	"slowlight/internal/model"
)

func TestReviewArchive_SavedQuotesAndMilestonesIsolation(t *testing.T) {
	db := setupTestDB(t)
	tx := beginTx(t, db)
	if err := tx.AutoMigrate(&model.SavedQuote{}, &model.MilestoneRecord{}); err != nil {
		t.Fatalf("AutoMigrate failed: %v", err)
	}
	h := NewReviewArchiveHandler(tx)
	gin.SetMode(gin.TestMode)

	newRouter := func(userID uint) *gin.Engine {
		r := gin.New()
		r.Use(func(c *gin.Context) {
			c.Set("userID", userID)
			c.Next()
		})
		r.GET("/api/saved-quotes", h.ListSavedQuotes)
		r.POST("/api/saved-quotes", h.CreateSavedQuote)
		r.DELETE("/api/saved-quotes/:id", h.DeleteSavedQuote)
		r.GET("/api/milestones", h.ListMilestones)
		r.POST("/api/milestones", h.CreateMilestone)
		r.PUT("/api/milestones/:id", h.UpdateMilestone)
		r.DELETE("/api/milestones/:id", h.DeleteMilestone)
		return r
	}

	r1 := newRouter(101)
	r2 := newRouter(202)

	// 1. 保存收藏金句（幂等去重）
	body, _ := json.Marshal(map[string]string{
		"quote_text":   "晚上写的，第二天多半要重写。",
		"source_label": "本周的信",
		"period_key":   "2026-W52",
	})
	w := httptest.NewRecorder()
	r1.ServeHTTP(w, httptest.NewRequest(http.MethodPost, "/api/saved-quotes", bytes.NewReader(body)))
	if w.Code != http.StatusCreated {
		t.Fatalf("expected 201, got %d: %s", w.Code, w.Body.String())
	}
	var quote model.SavedQuote
	_ = json.Unmarshal(w.Body.Bytes(), &quote)

	// 另一用户不可删除
	wDelOther := httptest.NewRecorder()
	r2.ServeHTTP(wDelOther, httptest.NewRequest(http.MethodDelete, "/api/saved-quotes/"+strconv.FormatUint(uint64(quote.ID), 10), nil))
	if wDelOther.Code != http.StatusNotFound {
		t.Fatalf("expected 404 for cross-user delete, got %d", wDelOther.Code)
	}

	// 2. 创建大事记并校验非法类型拒绝
	badBody, _ := json.Marshal(map[string]string{"kind": "invalid", "title": "bad"})
	wBad := httptest.NewRecorder()
	r1.ServeHTTP(wBad, httptest.NewRequest(http.MethodPost, "/api/milestones", bytes.NewReader(badBody)))
	if wBad.Code != http.StatusBadRequest {
		t.Fatalf("expected 400 for invalid milestone kind, got %d", wBad.Code)
	}

	goodBody, _ := json.Marshal(map[string]string{
		"kind":        "turning",
		"title":       "重新开始晨跑",
		"note":        "第一天只跑了十分钟",
		"occurred_on": "2026-12-25",
	})
	wMile := httptest.NewRecorder()
	r1.ServeHTTP(wMile, httptest.NewRequest(http.MethodPost, "/api/milestones", bytes.NewReader(goodBody)))
	if wMile.Code != http.StatusCreated {
		t.Fatalf("expected 201 for milestone, got %d: %s", wMile.Code, wMile.Body.String())
	}
}
