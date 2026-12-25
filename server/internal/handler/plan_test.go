package handler

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"

	"slowlight/internal/model"

	"github.com/gin-gonic/gin"
)

func TestPlan_SeasonFocusMaxTwoAndDropRestore(t *testing.T) {
	db := setupTestDB(t)
	tx := beginTx(t, db)
	if err := tx.AutoMigrate(&model.SeasonFocus{}, &model.Trial{}); err != nil {
		t.Fatalf("AutoMigrate failed: %v", err)
	}
	user := createTestUser(t, tx)
	h := NewPlanHandler(tx)
	r := newTestGin()
	r.Use(func(c *gin.Context) {
		withUser(c, user.ID)
		c.Next()
	})
	r.GET("/season-focuses", h.ListFocuses)
	r.POST("/season-focuses", h.CreateFocus)
	r.PUT("/season-focuses/:id", h.UpdateFocus)

	post := func(payload string) *httptest.ResponseRecorder {
		w := httptest.NewRecorder()
		req, _ := http.NewRequest("POST", "/season-focuses", bytes.NewReader([]byte(payload)))
		req.Header.Set("Content-Type", "application/json")
		r.ServeHTTP(w, req)
		return w
	}

	w1 := post(`{"season_key":"2026-Q4","title":"完成 V2 商用版","why":"核心目标"}`)
	assertEqual(t, w1.Code, http.StatusCreated, "first focus created")
	var f1 model.SeasonFocus
	_ = json.Unmarshal(w1.Body.Bytes(), &f1)

	w2 := post(`{"season_key":"2026-Q4","title":"坚持每周跑步 3 次","why":"精力基线"}`)
	assertEqual(t, w2.Code, http.StatusCreated, "second focus created")

	// 第三个进行中重心必须返回 409 Conflict
	w3 := post(`{"season_key":"2026-Q4","title":"第三个重心"}`)
	assertEqual(t, w3.Code, http.StatusConflict, "third active focus blocked")

	// 放下第一个并记录原因后，允许新建另一个
	wDrop := httptest.NewRecorder()
	reqDrop, _ := http.NewRequest("PUT", fmt.Sprintf("/season-focuses/%d", f1.ID), bytes.NewReader([]byte(`{"status":"dropped","drop_reason":"本季先聚焦身体"}`)))
	reqDrop.Header.Set("Content-Type", "application/json")
	r.ServeHTTP(wDrop, reqDrop)
	assertEqual(t, wDrop.Code, http.StatusOK, "drop focus ok")

	w4 := post(`{"season_key":"2026-Q4","title":"补位的新重心"}`)
	assertEqual(t, w4.Code, http.StatusCreated, "new focus allowed after drop")
}

func TestPlan_TrialLifecycleAndUserIsolation(t *testing.T) {
	db := setupTestDB(t)
	tx := beginTx(t, db)
	if err := tx.AutoMigrate(&model.SeasonFocus{}, &model.Trial{}); err != nil {
		t.Fatalf("AutoMigrate failed: %v", err)
	}
	user := createTestUser(t, tx)
	other := createTestUser(t, tx)
	h := NewPlanHandler(tx)
	r := newTestGin()
	r.Use(func(c *gin.Context) {
		withUser(c, user.ID)
		c.Next()
	})
	r.GET("/trials", h.ListTrials)
	r.POST("/trials", h.CreateTrial)
	r.PUT("/trials/:id", h.UpdateTrial)

	tx.Create(&model.Trial{UserID: other.ID, Title: "他人的实验", Status: "active"})

	wCreate := httptest.NewRecorder()
	reqCreate, _ := http.NewRequest("POST", "/trials", bytes.NewReader([]byte(`{"title":"睡前不看手机","hypothesis":"入睡会更快"}`)))
	reqCreate.Header.Set("Content-Type", "application/json")
	r.ServeHTTP(wCreate, reqCreate)
	assertEqual(t, wCreate.Code, http.StatusCreated, "trial created")
	var created model.Trial
	_ = json.Unmarshal(wCreate.Body.Bytes(), &created)

	wUpdate := httptest.NewRecorder()
	reqUpdate, _ := http.NewRequest("PUT", fmt.Sprintf("/trials/%d", created.ID), bytes.NewReader([]byte(`{"reality":"前三天有效，周末仍会超时","status":"completed"}`)))
	reqUpdate.Header.Set("Content-Type", "application/json")
	r.ServeHTTP(wUpdate, reqUpdate)
	assertEqual(t, wUpdate.Code, http.StatusOK, "trial updated")

	wList := httptest.NewRecorder()
	reqList, _ := http.NewRequest("GET", "/trials", nil)
	r.ServeHTTP(wList, reqList)
	assertEqual(t, wList.Code, http.StatusOK, "list trials ok")
	var resp struct {
		Trials []model.Trial `json:"trials"`
	}
	_ = json.Unmarshal(wList.Body.Bytes(), &resp)
	assertEqual(t, len(resp.Trials), 1, "isolated to current user")
	assertEqual(t, resp.Trials[0].Reality, "前三天有效，周末仍会超时", "reality saved")
}
