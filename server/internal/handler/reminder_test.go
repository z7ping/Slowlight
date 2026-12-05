package handler

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"fmt"
	"testing"
	"time"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"

	"slowlight/internal/model"
)

func setupReminderTest(t *testing.T) (*gorm.DB, *ReminderHandler, uint) {
	db := setupTestDB(t)
	tx := beginTx(t, db)
	handler := NewReminderHandler(tx)
	user := createTestUser(t, tx)
	return tx, handler, user.ID
}

func newReminderRouter(h *ReminderHandler, userID uint) *gin.Engine {
	r := newTestGin()
	r.Use(func(c *gin.Context) { withUser(c, userID); c.Next() })
	r.GET("/reminder/config", h.GetConfig)
	r.POST("/reminder/config", h.SaveConfig)
	r.POST("/reminder/start-work", h.StartWork)
	r.POST("/reminder/start-rest", h.StartRest)
	r.POST("/reminder/end-rest", h.EndRest)
	r.POST("/reminder/skip-rest", h.SkipRest)
	r.POST("/reminder/rest-facts", h.UploadRestFact)
	r.GET("/reminder/rest-facts", h.ListRestFacts)
	r.GET("/reminder/stats", h.GetStats)
	r.GET("/reminder/today", h.GetTodayStats)
	return r
}

func TestGetConfig_Default(t *testing.T) {
	_, handler, userID := setupReminderTest(t)
	r := newReminderRouter(handler, userID)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/reminder/config", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("GetConfig 返回 %d", w.Code)
	}

	var config model.ReminderConfig
	json.Unmarshal(w.Body.Bytes(), &config)

	assertEqual(t, config.WorkMinutes, 25, "WorkMinutes (default)")
	assertEqual(t, config.LongRestMinutes, 5, "LongRestMinutes (default)")
	assertEqual(t, config.AutoLoop, true, "AutoLoop (default)")
	assertEqual(t, config.LockScreenMode, "fullscreen", "LockScreenMode (default)")
}

func TestGetConfig_Saved(t *testing.T) {
	db, handler, userID := setupReminderTest(t)
	r := newReminderRouter(handler, userID)

	db.Create(&model.ReminderConfig{
		UserID:         userID,
		WorkMinutes:    25,
		LongRestMinutes: 5,
		AutoLoop:       true,
	})

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/reminder/config", nil)
	r.ServeHTTP(w, req)

	var config model.ReminderConfig
	json.Unmarshal(w.Body.Bytes(), &config)

	assertEqual(t, config.WorkMinutes, 25, "WorkMinutes")
	assertEqual(t, config.AutoLoop, true, "AutoLoop")
}

func TestSaveConfig(t *testing.T) {
	_, handler, userID := setupReminderTest(t)
	r := newReminderRouter(handler, userID)

	body := map[string]interface{}{
		"work_minutes":     30,
		"long_rest_minutes": 5,
		"auto_loop":        true,
	}
	jsonBody, _ := json.Marshal(body)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("POST", "/reminder/config", bytes.NewBuffer(jsonBody))
	req.Header.Set("Content-Type", "application/json")
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("SaveConfig 返回 %d. Body: %s", w.Code, w.Body.String())
	}

	var result map[string]interface{}
	json.Unmarshal(w.Body.Bytes(), &result)

	config := result["config"].(map[string]interface{})
	if config["work_minutes"].(float64) != 30 {
		t.Errorf("work_minutes = %v, 期望 30", config["work_minutes"])
	}
}

func TestSaveConfig_Update(t *testing.T) {
	db, handler, userID := setupReminderTest(t)
	r := newReminderRouter(handler, userID)

	db.Create(&model.ReminderConfig{
		UserID:          userID,
		WorkMinutes:     50,
		LongRestMinutes: 10,
	})

	// 只更新 work_minutes
	body := map[string]interface{}{"work_minutes": 25}
	jsonBody, _ := json.Marshal(body)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("POST", "/reminder/config", bytes.NewBuffer(jsonBody))
	req.Header.Set("Content-Type", "application/json")
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("返回 %d", w.Code)
	}

	// 验证 rest_minutes 保持不变
	var config model.ReminderConfig
	db.Where("user_id = ?", userID).First(&config)
	assertEqual(t, config.WorkMinutes, 25, "WorkMinutes")
	assertEqual(t, config.LongRestMinutes, 10, "LongRestMinutes (unchanged)")
}

func TestStartWork(t *testing.T) {
	_, handler, userID := setupReminderTest(t)
	r := newReminderRouter(handler, userID)

	body := map[string]interface{}{"device": "web"}
	jsonBody, _ := json.Marshal(body)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("POST", "/reminder/start-work", bytes.NewBuffer(jsonBody))
	req.Header.Set("Content-Type", "application/json")
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("StartWork 返回 %d. Body: %s", w.Code, w.Body.String())
	}

	var result map[string]interface{}
	json.Unmarshal(w.Body.Bytes(), &result)
	assertEqual(t, result["message"], "工作阶段已开始", "message")
}

func TestStartWork_AutoEndPrevious(t *testing.T) {
	db, handler, userID := setupReminderTest(t)
	r := newReminderRouter(handler, userID)

	// 创建一个未结束的会话（过去1小时开始）
	db.Create(&model.ReminderSession{
		UserID:    userID,
		StartedAt: pastTime(60),
	})

	body := map[string]interface{}{"device": "web"}
	jsonBody, _ := json.Marshal(body)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("POST", "/reminder/start-work", bytes.NewBuffer(jsonBody))
	req.Header.Set("Content-Type", "application/json")
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("返回 %d", w.Code)
	}

	// 验证新会话已创建
	var count int64
	db.Model(&model.ReminderSession{}).Where("user_id = ?", userID).Count(&count)
	if count != 2 {
		t.Errorf("应有 2 个会话(旧+新), 实际 %d", count)
	}
}

func TestStartRest(t *testing.T) {
	db, handler, userID := setupReminderTest(t)
	r := newReminderRouter(handler, userID)

	// 创建一个进行中的工作会话
	db.Create(&model.ReminderSession{
		UserID:    userID,
		StartedAt: pastTime(30),
	})

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("POST", "/reminder/start-rest", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("StartRest 返回 %d. Body: %s", w.Code, w.Body.String())
	}

	var result map[string]interface{}
	json.Unmarshal(w.Body.Bytes(), &result)
	assertEqual(t, result["message"], "休息阶段已开始", "message")
}

func TestStartRest_NoActiveWork(t *testing.T) {
	_, handler, userID := setupReminderTest(t)
	r := newReminderRouter(handler, userID)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("POST", "/reminder/start-rest", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusBadRequest {
		t.Errorf("无工作阶段应返回 400, 实际 %d", w.Code)
	}
}

func TestEndRest(t *testing.T) {
	db, handler, userID := setupReminderTest(t)
	r := newReminderRouter(handler, userID)

	past := pastTime(30)
	workEnd := pastTime(5)
	db.Create(&model.ReminderSession{
		UserID:       userID,
		StartedAt:    past,
		WorkEndedAt:  &workEnd,
		WorkSeconds:  1500,
	})

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("POST", "/reminder/end-rest", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("EndRest 返回 %d. Body: %s", w.Code, w.Body.String())
	}

	var result map[string]interface{}
	json.Unmarshal(w.Body.Bytes(), &result)
	assertEqual(t, result["message"], "休息阶段已结束", "message")
}

func TestEndRest_NoActiveRest(t *testing.T) {
	_, handler, userID := setupReminderTest(t)
	r := newReminderRouter(handler, userID)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("POST", "/reminder/end-rest", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusBadRequest {
		t.Errorf("无休息阶段应返回 400, 实际 %d", w.Code)
	}
}

func TestSkipRest(t *testing.T) {
	db, handler, userID := setupReminderTest(t)
	r := newReminderRouter(handler, userID)

	past := pastTime(30)
	workEnd := pastTime(5)
	db.Create(&model.ReminderSession{
		UserID:       userID,
		StartedAt:    past,
		WorkEndedAt:  &workEnd,
		WorkSeconds:  1500,
	})

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("POST", "/reminder/skip-rest", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("SkipRest 返回 %d", w.Code)
	}

	var result map[string]interface{}
	json.Unmarshal(w.Body.Bytes(), &result)
	assertEqual(t, result["message"], "休息已跳过", "message")
}

func TestSkipRest_NoActiveRest(t *testing.T) {
	_, handler, userID := setupReminderTest(t)
	r := newReminderRouter(handler, userID)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("POST", "/reminder/skip-rest", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusBadRequest {
		t.Errorf("无休息阶段应返回 400, 实际 %d", w.Code)
	}
}

func TestGetReminderStats_Empty(t *testing.T) {
	_, handler, userID := setupReminderTest(t)
	r := newReminderRouter(handler, userID)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/reminder/stats", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("返回 %d", w.Code)
	}

	var stats model.ReminderStats
	json.Unmarshal(w.Body.Bytes(), &stats)

	if stats.SessionCount != 0 {
		t.Errorf("空数据 SessionCount = %d, 期望 0", stats.SessionCount)
	}
}

func TestGetReminderTodayStats_Empty(t *testing.T) {
	_, handler, userID := setupReminderTest(t)
	r := newReminderRouter(handler, userID)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/reminder/today", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("返回 %d", w.Code)
	}
}

func TestGetReminderStats_WithSessions(t *testing.T) {
	db, handler, userID := setupReminderTest(t)
	r := newReminderRouter(handler, userID)

	// 创建已完成的会话（有 rest_ended_at）
	now := time.Now()
	createdAt := now.Add(-60 * time.Minute)
	startedAt := now.Add(-60 * time.Minute)
	workEnded := now.Add(-30 * time.Minute)
	restEnded := now.Add(-20 * time.Minute)

	db.Create(&model.ReminderSession{
		UserID:       userID,
		StartedAt:    startedAt,
		WorkEndedAt:  &workEnded,
		RestEndedAt:  &restEnded,
		WorkSeconds:  1800,
		RestSeconds:  600,
		SkippedRest:  false,
		CreatedAt:    createdAt,
	})

	db.Create(&model.ReminderSession{
		UserID:       userID,
		StartedAt:    startedAt.Add(-60 * time.Minute),
		WorkEndedAt:  &startedAt,
		RestEndedAt:  &startedAt,
		WorkSeconds:  1200,
		RestSeconds:  0,
		SkippedRest:  true,
		CreatedAt:    createdAt.Add(-60 * time.Minute),
	})

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/reminder/stats?period=all", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("GetReminderStats 返回 %d", w.Code)
	}

	var stats model.ReminderStats
	json.Unmarshal(w.Body.Bytes(), &stats)

	assertEqual(t, stats.SessionCount, 2, "SessionCount")
	assertEqual(t, stats.SkipCount, 1, "SkipCount")
	if stats.TotalWorkSeconds != 3000 {
		t.Errorf("TotalWorkSeconds = %d, 期望 3000", stats.TotalWorkSeconds)
	}
	if stats.TotalRestSeconds != 600 {
		t.Errorf("TotalRestSeconds = %d, 期望 600", stats.TotalRestSeconds)
	}
}

func TestGetReminderStats_MonthPeriod(t *testing.T) {
	db, handler, userID := setupReminderTest(t)
	r := newReminderRouter(handler, userID)

	now := time.Now()
	startedAt := now.Add(-30 * time.Minute)
	workEnded := now.Add(-10 * time.Minute)
	restEnded := now

	db.Create(&model.ReminderSession{
		UserID:       userID,
		StartedAt:    startedAt,
		WorkEndedAt:  &workEnded,
		RestEndedAt:  &restEnded,
		WorkSeconds:  1200,
		RestSeconds:  600,
		CreatedAt:    now,
	})

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/reminder/stats?period=month", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("GetReminderStats 返回 %d", w.Code)
	}

	var stats model.ReminderStats
	json.Unmarshal(w.Body.Bytes(), &stats)

	assertEqual(t, stats.SessionCount, 1, "SessionCount")
	assertEqual(t, stats.TotalWorkSeconds, 1200, "TotalWorkSeconds")
	assertEqual(t, stats.TotalRestSeconds, 600, "TotalRestSeconds")
}

func TestUploadRestFactIdempotentAndAccountBound(t *testing.T) {
	db, h, account := setupReminderTest(t)
	other := createTestUser(t, db)
	r := newReminderRouter(h, account)
	now := time.Now().UTC().Add(-time.Minute).Truncate(time.Millisecond)
	input := restFactInput{
		AccountID: account,
		ClientKey: "rest-00000000000000000000000000000001",
		DeviceID: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
		StartedAt: now, EndedAt: now.Add(20*time.Second), DurationSeconds: 20,
	}
	post := func(router *gin.Engine, value restFactInput) *httptest.ResponseRecorder {
		wire, err := json.Marshal(value)
		if err != nil { t.Fatal(err) }
		w := httptest.NewRecorder()
		router.ServeHTTP(w, httptest.NewRequest("POST", "/reminder/rest-facts", bytes.NewReader(wire)))
		return w
	}
	read := func(w *httptest.ResponseRecorder) model.ReminderRestFact {
		t.Helper()
		var result struct { Version int `json:"version"`; Fact model.ReminderRestFact `json:"rest_fact"` }
		if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &result) != nil || result.Version != 1 || result.Fact.ID == 0 {
			t.Fatalf("invalid receipt %d %s", w.Code, w.Body.String())
		}
		return result.Fact
	}
	first := read(post(r,input))
	again := read(post(r,input))
	if first.ID != again.ID || first.UserID != account || !first.StartedAt.Equal(now) || first.DurationSeconds != 20 {
		t.Fatalf("wrong receipt %+v %+v", first, again)
	}
	changed := input
	changed.EndedAt = now.Add(21*time.Second)
	changed.DurationSeconds = 21
	if w := post(r,changed); w.Code != 409 { t.Fatalf("changed payload %d",w.Code) }
	if w := post(newReminderRouter(h,other.ID),input); w.Code != 403 { t.Fatalf("foreign account %d",w.Code) }
	foreign := input
	foreign.AccountID = other.ID
	foreignFact := read(post(newReminderRouter(h,other.ID),foreign))
	if foreignFact.ID == first.ID || foreignFact.UserID != other.ID { t.Fatal("account identities mixed") }
	bad := input
	bad.DurationSeconds = 19
	if w := post(r,bad); w.Code != 400 { t.Fatalf("wrong duration %d",w.Code) }
	var count int64
	if err := db.Model(&model.ReminderRestFact{}).Where("user_id = ?",account).Count(&count).Error; err != nil || count != 1 { t.Fatalf("fact count %d %v", count,err) }
	if err := db.Model(&model.ReminderSession{}).Where("user_id = ?",account).Count(&count).Error; err != nil || count != 0 { t.Fatalf("synthetic work session %d %v",count,err) }
}

func TestListRestFactsWindowAndReceiptIsolation(t *testing.T) {
	db, h, account := setupReminderTest(t)
	other := createTestUser(t, db)
	r := newReminderRouter(h, account)
	start := time.Date(2026,8,21,0,0,0,0,time.FixedZone("test",8*3600))
	end := start.Add(24*time.Hour)
	add := func(owner uint, n int, at time.Time) model.ReminderRestFact {
		t.Helper()
		row := model.ReminderRestFact{UserID:owner, ClientKey:fmt.Sprintf("rest-%032x",n),
			DeviceID:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
			StartedAt:at, EndedAt:at.Add(20*time.Second), DurationSeconds:20}
		if err := db.Create(&row).Error; err != nil { t.Fatal(err) }
		return row
	}
	first := add(account,1,start)
	last := add(account,2,end.Add(-time.Second))
	add(account,3,end)
	add(other.ID,1,start)
	add(account,4,start.Add(-time.Second))
	if err := db.Create(&model.ReminderSession{UserID:account,StartedAt:start,RestSeconds:999}).Error; err != nil { t.Fatal(err) }
	get := func(router *gin.Engine, q url.Values) *httptest.ResponseRecorder {
		w:=httptest.NewRecorder()
		router.ServeHTTP(w,httptest.NewRequest("GET","/reminder/rest-facts?"+q.Encode(),nil))
		return w
	}
	q:=url.Values{"account_id":{fmt.Sprint(account)},"from":{start.Format(time.RFC3339)},"until":{end.Format(time.RFC3339)}}
	w:=get(r,q)
	var result struct {
		Version int `json:"version"`
		AccountID uint `json:"account_id"`
		Complete bool `json:"complete"`
		From time.Time `json:"from"`
		Until time.Time `json:"until"`
		Rows []model.ReminderRestFact `json:"rows"`
	}
	if w.Code!=200 || json.Unmarshal(w.Body.Bytes(),&result)!=nil ||
		!result.Complete || result.Version!=1 || result.AccountID!=account ||
		!result.From.Equal(start) || !result.Until.Equal(end) ||
		len(result.Rows)!=2 || result.Rows[0].ID!=first.ID || result.Rows[1].ID!=last.ID {
		t.Fatalf("invalid window %d %+v",w.Code,result)
	}
	if w:=get(newReminderRouter(h,other.ID),q); w.Code!=403 { t.Fatalf("foreign range %d",w.Code) }
	q.Set("until",start.Add(34*24*time.Hour).Format(time.RFC3339))
	if w:=get(r,q);w.Code!=400{t.Fatalf("oversized range %d",w.Code)}
	lookup:=url.Values{"account_id":{fmt.Sprint(account)},"client_key":{first.ClientKey}}
	if w:=get(r,lookup);w.Code!=200{t.Fatalf("lookup %d",w.Code)}
	if w:=get(newReminderRouter(h,other.ID),lookup);w.Code!=403{t.Fatalf("foreign receipt %d",w.Code)}
	lookup.Set("client_key","rest-ffffffffffffffffffffffffffffffff")
	if w:=get(r,lookup);w.Code!=404{t.Fatalf("missing receipt %d",w.Code)}
}
