package handler

import (
	"bytes"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"

	"gorm.io/gorm"

	"slowlight/internal/model"
)

func TestHierarchyWriteContract(t *testing.T) {
	db, _, user, list := setupTaskTest(t)
	parent := createTestTask(t, db, user.ID, list.ID, "parent")
	otherList := createTestList(t, db, user.ID, "other list")
	otherUser := createTestUser(t, db)
	foreignList := createTestList(t, db, otherUser.ID, "foreign")
	foreign := createTestTask(t, db, otherUser.ID, foreignList.ID, "foreign")
	child := model.Task{UserID: user.ID, ListID: list.ID, Title: "child", RepeatType: "none", SortOrder: 4}
	if err := withTaskHierarchyTx(db, user.ID, func(tx *gorm.DB) error {
		return createHierarchyTask(tx, &child, &parent.ID)
	}); err != nil {
		t.Fatal(err)
	}
	if child.LegacySubtaskID == nil || child.ParentTaskID == nil {
		t.Fatal("child missing relationship or legacy alias")
	}
	alias := *child.LegacySubtaskID
	apply := func(id uint, updates map[string]interface{}, change bool, target, expected *uint) error {
		return withTaskHierarchyTx(db, user.ID, func(tx *gorm.DB) error {
			_, err := updateHierarchyTask(tx, user.ID, id, updates, change, target, expected)
			return err
		})
	}
	for _, target := range []uint{child.ID, foreign.ID} {
		if err := apply(child.ID, map[string]interface{}{}, true, &target, &parent.ID); !errors.Is(err, errTaskHierarchyConflict) {
			t.Fatalf("invalid target %d: %v", target, err)
		}
	}
	grandchild := model.Task{UserID: user.ID, ListID: list.ID, Title: "grandchild", RepeatType: "none"}
	if err := withTaskHierarchyTx(db, user.ID, func(tx *gorm.DB) error {
		return createHierarchyTask(tx, &grandchild, &child.ID)
	}); !errors.Is(err, errTaskHierarchyConflict) {
		t.Fatalf("nested child accepted: %v", err)
	}
	if err := apply(child.ID, map[string]interface{}{}, true, nil, nil); !errors.Is(err, errTaskHierarchyConflict) {
		t.Fatalf("stale detach accepted: %v", err)
	}
	if err := apply(child.ID, map[string]interface{}{"list_id": otherList.ID}, false, nil, nil); !errors.Is(err, errTaskHierarchyConflict) {
		t.Fatalf("cross-list child accepted: %v", err)
	}
	if err := apply(parent.ID, map[string]interface{}{"repeat_type": "daily"}, false, nil, nil); !errors.Is(err, errTaskHierarchyConflict) {
		t.Fatalf("repeat parent accepted: %v", err)
	}
	if err := apply(parent.ID, map[string]interface{}{"list_id": otherList.ID}, false, nil, nil); err != nil {
		t.Fatal(err)
	}
	var current model.Task
	if err := db.First(&current, child.ID).Error; err != nil || current.ListID != otherList.ID {
		t.Fatalf("child not moved with parent: %+v %v", current, err)
	}
	if err := apply(child.ID, map[string]interface{}{}, true, nil, &parent.ID); err != nil {
		t.Fatal(err)
	}
	if err := apply(child.ID, map[string]interface{}{"sort_order": 0}, true, &parent.ID, nil); err != nil {
		t.Fatal(err)
	}
	views, err := hierarchyLegacyRows(db, user.ID, parent.ID)
	if err != nil || len(views) != 1 || views[0].ID != alias || views[0].SortOrder != 0 {
		t.Fatalf("legacy alias/order changed: %+v %v", views, err)
	}
	if err := withTaskHierarchyTx(db, user.ID, func(tx *gorm.DB) error {
		return deleteHierarchyTask(tx, user.ID, parent.ID)
	}); err != nil {
		t.Fatal(err)
	}
	current = model.Task{}
	if err := db.First(&current, child.ID).Error; err != nil || current.ParentTaskID != nil ||
		current.LegacySubtaskID == nil || *current.LegacySubtaskID != alias {
		t.Fatalf("parent deletion damaged child: %+v %v", current, err)
	}
}

func TestHierarchyTaskHTTPContract(t *testing.T) {
	db, handler, user, list := setupTaskTest(t)
	handler.hierarchyEnabled = true
	parent := createTestTask(t, db, user.ID, list.ID, "parent")
	router := newTaskRouter(handler, user.ID)
	request := func(method, path string, payload interface{}) *httptest.ResponseRecorder {
		t.Helper()
		body, err := json.Marshal(payload)
		if err != nil {
			t.Fatal(err)
		}
		req := httptest.NewRequest(method, path, bytes.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		router.ServeHTTP(w, req)
		return w
	}
	w := request(http.MethodPost, "/tasks", map[string]interface{}{
		"title": "child", "list_id": list.ID, "parent_task_id": parent.ID,
		"due_date": "2026-12-10",
	})
	if w.Code != http.StatusCreated {
		t.Fatalf("create child: %d %s", w.Code, w.Body.String())
	}
	var child taskHierarchyResponse
	if err := json.Unmarshal(w.Body.Bytes(), &child); err != nil ||
		child.ParentTaskID == nil || *child.ParentTaskID != parent.ID || child.DueDate == nil {
		t.Fatalf("child response missing relation or schedule: %s %v", w.Body.String(), err)
	}
	path := "/tasks/" + itoa(child.ID)
	w = request(http.MethodPut, path, map[string]interface{}{"parent_task_id": nil, "expected_parent_task_id": nil})
	if w.Code != http.StatusConflict {
		t.Fatalf("stale relation accepted: %d %s", w.Code, w.Body.String())
	}
	w = request(http.MethodPut, path, map[string]interface{}{"parent_task_id": nil, "expected_parent_task_id": parent.ID})
	if w.Code != http.StatusOK {
		t.Fatalf("detach: %d %s", w.Code, w.Body.String())
	}
	w = request(http.MethodPut, path, map[string]interface{}{"parent_task_id": parent.ID, "expected_parent_task_id": nil})
	if w.Code != http.StatusOK {
		t.Fatalf("reattach: %d %s", w.Code, w.Body.String())
	}
	w = request(http.MethodGet, "/tasks/"+itoa(parent.ID), nil)
	var detail model.Task
	if err := json.Unmarshal(w.Body.Bytes(), &detail); w.Code != http.StatusOK || err != nil || detail.SubtaskCount != 1 || len(detail.Subtasks) != 1 {
		t.Fatalf("parent detail: %d %s %v", w.Code, w.Body.String(), err)
	}
	w = request(http.MethodDelete, "/tasks/"+itoa(parent.ID), nil)
	if w.Code != http.StatusOK {
		t.Fatalf("delete parent: %d %s", w.Code, w.Body.String())
	}
	var current model.Task
	if err := db.First(&current, child.ID).Error; err != nil || current.ParentTaskID != nil || current.DueDate == nil {
		t.Fatalf("child not preserved: %+v %v", current, err)
	}
}
