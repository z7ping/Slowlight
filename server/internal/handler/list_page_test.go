package handler

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"
	"time"

	"slowlight/internal/model"
)

func TestListPageCursorScopeAndLimit(t *testing.T) {
	for _, raw := range []string{"limit=0", "limit=21", "limit=abc", "limit=3&limit=4", "cursor=x", "limit=3&cursor=", "limit=3&cursor=bad"} {
		values, _ := url.ParseQuery(raw)
		if _, err := parseListPage(values, "habit:1:1", 20); err == nil {
			t.Errorf("accepted invalid input %s", raw)
		}
	}
	first, err := parseListPage(url.Values{"limit": {"3"}, "month": {"2026-04"}}, "habit:1:1", 20)
	if err != nil {
		t.Fatal(err)
	}
	cursor := first.next(listPageCursor{ID: 42, Date: "2026-04-02", CreatedAt: time.Now().UTC(), SortOrder: 1})
	values := url.Values{"limit": {"20"}, "month": {"2026-04"}, "cursor": {cursor}}
	next, err := parseListPage(values, "habit:1:1", 20)
	if err != nil || next.Before == nil || next.Before.ID != 42 || next.Before.Date != "2026-04-02" {
		t.Fatalf("invalid round trip: %+v, %v", next, err)
	}
	if _, err := parseListPage(values, "habit:2:1", 20); err == nil {
		t.Fatal("accepted another account's cursor")
	}
	values.Set("month", "2026-05")
	if _, err := parseListPage(values, "habit:1:1", 20); err == nil {
		t.Fatal("accepted another filter's cursor")
	}
}

func TestHabitLogsBoundedPageAndIndependentCounts(t *testing.T) {
	db, handler, userID := setupHabitTest(t)
	router := newHabitRouter(handler, userID)
	habit := model.Habit{UserID: userID, Name: "分页", Frequency: "daily"}
	if err := db.Create(&habit).Error; err != nil { t.Fatal(err) }
	stamp := time.Date(2026, 4, 15, 12, 0, 0, 0, time.UTC)
	var ids []uint
	for _, day := range []string{"2026-03-31", "2026-04-01", "2026-04-15", "2026-04-15", "2026-04-15", "2026-05-01"} {
		log := model.HabitLog{HabitID: habit.ID, Date: day, CreatedAt: stamp}
		if err := db.Create(&log).Error; err != nil { t.Fatal(err) }
		ids = append(ids, log.ID)
	}
	path := "/habits/" + itoa(habit.ID) + "/logs?limit=2&start_date=2026-04-01&end_date=2026-04-30"
	type response struct {
		Logs []model.HabitLog `json:"logs"`
		Total int64 `json:"total"`
		Days int64 `json:"distinct_days"`
		Next *string `json:"next_cursor"`
	}
	read := func(path string) response {
		t.Helper()
		w := httptest.NewRecorder()
		router.ServeHTTP(w, httptest.NewRequest(http.MethodGet, path, nil))
		var page response
		if w.Code != http.StatusOK || json.Unmarshal(w.Body.Bytes(), &page) != nil {
			t.Fatalf("page response %d %s", w.Code, w.Body.String())
		}
		return page
	}
	first := read(path)
	if len(first.Logs) != 2 || first.Total != 4 || first.Days != 2 || first.Next == nil || first.Logs[0].ID != ids[4] || first.Logs[1].ID != ids[3] {
		t.Fatalf("first page: %+v", first)
	}
	second := read(path + "&cursor=" + url.QueryEscape(*first.Next))
	if len(second.Logs) != 2 || second.Total != 4 || second.Days != 2 || second.Next != nil || second.Logs[0].ID != ids[2] || second.Logs[1].ID != ids[1] {
		t.Fatalf("second page: %+v", second)
	}
}

func TestTaskBoundedPageKeepsLegacyArray(t *testing.T) {
	db, handler, user, list := setupTaskTest(t)
	router := newTaskRouter(handler, user.ID)
	stamp := time.Date(2026, 4, 15, 12, 0, 0, 0, time.UTC)
	var ids []uint
	for _, rank := range []int{2, 1, 1, 2} {
		task := model.Task{UserID: user.ID, ListID: list.ID, Title: "分页任务", SortOrder: rank, CreatedAt: stamp}
		if err := db.Create(&task).Error; err != nil { t.Fatal(err) }
		ids = append(ids, task.ID)
	}
	type response struct {
		Items []model.Task `json:"items"`
		Total int64 `json:"total"`
		Next *string `json:"next_cursor"`
	}
	read := func(path string) response {
		t.Helper()
		w := httptest.NewRecorder()
		router.ServeHTTP(w, httptest.NewRequest(http.MethodGet, path, nil))
		var page response
		if w.Code != http.StatusOK || json.Unmarshal(w.Body.Bytes(), &page) != nil {
			t.Fatalf("page response %d %s", w.Code, w.Body.String())
		}
		return page
	}
	first := read("/tasks?limit=2")
	if len(first.Items) != 2 || first.Total != 4 || first.Next == nil || first.Items[0].ID != ids[2] || first.Items[1].ID != ids[1] {
		t.Fatalf("first page: %+v", first)
	}
	second := read("/tasks?limit=2&cursor=" + url.QueryEscape(*first.Next))
	if len(second.Items) != 2 || second.Total != 4 || second.Next != nil || second.Items[0].ID != ids[3] || second.Items[1].ID != ids[0] {
		t.Fatalf("second page: %+v", second)
	}
	w := httptest.NewRecorder()
	router.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/tasks", nil))
	var legacy []model.Task
	if w.Code != http.StatusOK || json.Unmarshal(w.Body.Bytes(), &legacy) != nil || len(legacy) != 4 {
		t.Fatalf("legacy response changed: %d %s", w.Code, w.Body.String())
	}
}
