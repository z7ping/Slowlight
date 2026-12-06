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

func TestHierarchyLegacyHTTPUsesSingleTaskAuthority(t *testing.T) {
	db, handler, user, list := setupTaskTest(t)
	parent := createTestTask(t, db, user.ID, list.ID, "parent")
	legacyHandler := NewSubtaskHandler(db)
	legacyHandler.hierarchyEnabled = true
	router := newSubtaskRouter(legacyHandler, user.ID)
	base := "/tasks/" + itoa(parent.ID) + "/subtasks"
	request := func(method, path string, body string) *httptest.ResponseRecorder {
		t.Helper()
		req := httptest.NewRequest(method, path, bytes.NewBufferString(body))
		req.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		router.ServeHTTP(w, req)
		return w
	}
	w := request(http.MethodPost, base, `{"title":"legacy child","sort_order":4}`)
	var view model.Subtask
	if err := json.Unmarshal(w.Body.Bytes(), &view); w.Code != http.StatusCreated || err != nil || view.ID == 0 {
		t.Fatalf("legacy create: %d %s %v", w.Code, w.Body.String(), err)
	}
	var child model.Task
	if err := db.Where("user_id = ? AND legacy_subtask_id = ?", user.ID, view.ID).First(&child).Error; err != nil {
		t.Fatal(err)
	}
	var oldRows int64
	if err := db.Model(&model.Subtask{}).Where("task_id = ?", parent.ID).Count(&oldRows).Error; err != nil || oldRows != 0 {
		t.Fatal("legacy adapter wrote a second authority")
	}
	path := base + "/" + itoa(view.ID)
	w = request(http.MethodPut, path, `{"is_completed":true,"sort_order":0}`)
	if w.Code != http.StatusOK {
		t.Fatalf("legacy completion: %d %s", w.Code, w.Body.String())
	}
	if err := db.First(&child, child.ID).Error; err != nil || !child.IsCompleted || child.CompletedAt == nil || child.SortOrder != 0 {
		t.Fatalf("legacy update not reflected in task: %+v %v", child, err)
	}
	var facts int64
	if err := db.Model(&model.BehaviorEvent{}).Where("user_id = ? AND entity_type = ? AND entity_id = ? AND event_type = ?", user.ID, "task", child.ID, "task_completed").Count(&facts).Error; err != nil || facts != 1 {
		t.Fatalf("completion facts: %d %v", facts, err)
	}
	w = request(http.MethodPatch, path+"/complete", "")
	if w.Code != http.StatusOK {
		t.Fatalf("legacy undo: %d %s", w.Code, w.Body.String())
	}
	if err := db.Model(&model.BehaviorEvent{}).Where("user_id = ? AND entity_type = ? AND entity_id = ? AND event_type = ?", user.ID, "task", child.ID, "task_completed").Count(&facts).Error; err != nil || facts != 0 {
		t.Fatalf("undo facts: %d %v", facts, err)
	}
	handler.hierarchyEnabled = true
	taskRouter := newTaskRouter(handler, user.ID)
	w = httptest.NewRecorder()
	taskRouter.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/tasks/"+itoa(parent.ID), nil))
	var detail model.Task
	if err := json.Unmarshal(w.Body.Bytes(), &detail); w.Code != http.StatusOK || err != nil || len(detail.Subtasks) != 1 || detail.Subtasks[0].ID != view.ID {
		t.Fatalf("task detail legacy projection: %d %s %v", w.Code, w.Body.String(), err)
	}
	w = request(http.MethodDelete, path, "")
	if w.Code != http.StatusOK {
		t.Fatalf("legacy delete: %d %s", w.Code, w.Body.String())
	}
	if err := db.First(&child, child.ID).Error; !errors.Is(err, gorm.ErrRecordNotFound) {
		t.Fatalf("legacy deletion did not remove task: %v", err)
	}
}

func TestHierarchyUnknownHistoricalCompletionUndo(t *testing.T) {
	db, handler, user, list := setupTaskTest(t)
	handler.hierarchyEnabled = true
	parent := createTestTask(t, db, user.ID, list.ID, "parent")
	child := model.Task{UserID: user.ID, ListID: list.ID, Title: "historical child"}
	if err := withTaskHierarchyTx(db, user.ID, func(tx *gorm.DB) error {
		return createHierarchyTask(tx, &child, &parent.ID)
	}); err != nil {
		t.Fatal(err)
	}
	// Historical source proves completed status but not the actual instant.
	if err := db.Model(&model.Task{}).Where("id = ?", child.ID).Updates(map[string]interface{}{
		"is_completed": true, "completed_at": nil,
	}).Error; err != nil {
		t.Fatal(err)
	}
	router := newTaskRouter(handler, user.ID)
	path := "/tasks/" + itoa(child.ID) + "/complete"
	request := func(body string) *httptest.ResponseRecorder {
		t.Helper()
		req := httptest.NewRequest(http.MethodPatch, path, bytes.NewBufferString(body))
		req.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		router.ServeHTTP(w, req)
		return w
	}
	undo := `{"is_completed":false,"expected_completed":true,"expected_completed_at":null}`
	if w := request(undo); w.Code != http.StatusOK {
		t.Fatalf("historical undo: %d %s", w.Code, w.Body.String())
	}
	if w := request(`{"is_completed":true,"expected_completed":false}`); w.Code != http.StatusOK {
		t.Fatalf("real completion: %d %s", w.Code, w.Body.String())
	}
	if w := request(undo); w.Code != http.StatusConflict {
		t.Fatalf("stale historical undo: %d %s", w.Code, w.Body.String())
	}
	var current model.Task
	if err := db.First(&current, child.ID).Error; err != nil || !current.IsCompleted || current.CompletedAt == nil {
		t.Fatalf("real completion damaged: %+v %v", current, err)
	}
}

func TestHierarchyMetadataAndRankCAS(t *testing.T) {
	db, handler, user, list := setupTaskTest(t)
	handler.hierarchyEnabled = true
	parent := createTestTask(t, db, user.ID, list.ID, "parent")
	child := model.Task{UserID: user.ID, ListID: list.ID, Title: "child", SortOrder: 4}
	if err := withTaskHierarchyTx(db, user.ID, func(tx *gorm.DB) error {
		return createHierarchyTask(tx, &child, &parent.ID)
	}); err != nil {
		t.Fatal(err)
	}
	router := newTaskRouter(handler, user.ID)
	request := func(fields map[string]interface{}) *httptest.ResponseRecorder {
		t.Helper()
		body, err := json.Marshal(fields)
		if err != nil {
			t.Fatal(err)
		}
		req := httptest.NewRequest(http.MethodPut, "/tasks/"+itoa(child.ID), bytes.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		router.ServeHTTP(w, req)
		return w
	}
	fields := map[string]interface{}{
		"parent_task_id": parent.ID, "expected_parent_task_id": parent.ID,
		"sort_order": 0, "expected_sort_order": 4, "title": "changed",
	}
	if w := request(fields); w.Code != http.StatusOK {
		t.Fatalf("metadata/rank: %d %s", w.Code, w.Body.String())
	}
	fields["title"] = "stale edit"
	fields["sort_order"] = 8
	if w := request(fields); w.Code != http.StatusConflict {
		t.Fatalf("stale rank accepted: %d %s", w.Code, w.Body.String())
	}
	var current model.Task
	if err := db.First(&current, child.ID).Error; err != nil || current.SortOrder != 0 ||
		current.Title != "changed" || current.ParentTaskID == nil || *current.ParentTaskID != parent.ID {
		t.Fatalf("stale rank changed metadata: %+v %v", current, err)
	}
	if w := request(map[string]interface{}{
		"parent_task_id": parent.ID, "expected_parent_task_id": parent.ID, "title": "metadata only",
	}); w.Code != http.StatusOK {
		t.Fatalf("metadata only: %d %s", w.Code, w.Body.String())
	}
	if err := db.First(&current, child.ID).Error; err != nil || current.SortOrder != 0 {
		t.Fatalf("metadata overwrote rank: %+v %v", current, err)
	}
}

func TestHierarchyWholeSiblingReorderHTTP(t *testing.T) {
	db, handler, user, list := setupTaskTest(t)
	parent := createTestTask(t, db, user.ID, list.ID, "parent")
	a := model.Task{UserID: user.ID, ListID: list.ID, Title: "a", SortOrder: 4}
	b := model.Task{UserID: user.ID, ListID: list.ID, Title: "b", SortOrder: 8}
	if err := withTaskHierarchyTx(db, user.ID, func(tx *gorm.DB) error {
		if err := createHierarchyTask(tx, &a, &parent.ID); err != nil {
			return err
		}
		return createHierarchyTask(tx, &b, &parent.ID)
	}); err != nil {
		t.Fatal(err)
	}
	router := newTaskRouter(handler, user.ID)
	request := func(order siblingReorder) *httptest.ResponseRecorder {
		t.Helper()
		body, err := json.Marshal(map[string]interface{}{"children_order": order})
		if err != nil {
			t.Fatal(err)
		}
		req := httptest.NewRequest(http.MethodPut, "/tasks/"+itoa(parent.ID), bytes.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		router.ServeHTTP(w, req)
		return w
	}
	order := siblingReorder{Expected: []siblingRank{{a.ID, 4}, {b.ID, 8}}, OrderedIDs: []uint{b.ID, a.ID}}
	if w := request(order); w.Code != http.StatusConflict {
		t.Fatalf("disabled reorder: %d %s", w.Code, w.Body.String())
	}
	handler.hierarchyEnabled = true
	if w := request(order); w.Code != http.StatusOK {
		t.Fatalf("reorder: %d %s", w.Code, w.Body.String())
	}
	order.OrderedIDs = []uint{a.ID, b.ID}
	if w := request(order); w.Code != http.StatusConflict {
		t.Fatalf("stale reorder: %d %s", w.Code, w.Body.String())
	}
	var currentA, currentB model.Task
	if err := db.First(&currentA, a.ID).Error; err != nil {
		t.Fatal(err)
	}
	if err := db.First(&currentB, b.ID).Error; err != nil {
		t.Fatal(err)
	}
	if currentA.SortOrder != 1 || currentB.SortOrder != 0 ||
		currentA.Title != a.Title || currentB.Title != b.Title {
		t.Fatalf("stale reorder changed tasks: %+v %+v", currentA, currentB)
	}
}

func TestHierarchyRootGroupMoveDeleteCAS(t *testing.T) {
	db, handler, user, list := setupTaskTest(t)
	handler.hierarchyEnabled = true
	parent := createTestTask(t, db, user.ID, list.ID, "parent")
	target := createTestList(t, db, user.ID, "target")
	a := model.Task{UserID: user.ID, ListID: list.ID, Title: "a", RepeatType: "none"}
	b := model.Task{UserID: user.ID, ListID: list.ID, Title: "b", RepeatType: "none"}
	if err := withTaskHierarchyTx(db, user.ID, func(tx *gorm.DB) error {
		if err := createHierarchyTask(tx, &a, &parent.ID); err != nil { return err }
		return createHierarchyTask(tx, &b, &parent.ID)
	}); err != nil { t.Fatal(err) }
	router := newTaskRouter(handler, user.ID)
	request := func(method, query string, fields map[string]interface{}) *httptest.ResponseRecorder {
		body, err := json.Marshal(fields)
		if err != nil { t.Fatal(err) }
		req := httptest.NewRequest(method, "/tasks/"+itoa(parent.ID)+query, bytes.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		router.ServeHTTP(w, req)
		return w
	}
	move := map[string]interface{}{"parent_task_id": nil, "expected_parent_task_id": nil,
		"list_id": target.ID, "expected_group_list_id": list.ID, "expected_child_ids": []uint{a.ID}}
	if w := request(http.MethodPut, "", move); w.Code != http.StatusConflict {
		t.Fatalf("partial group accepted: %d %s", w.Code, w.Body.String())
	}
	move["expected_child_ids"] = []uint{a.ID, b.ID}
	if w := request(http.MethodPut, "", move); w.Code != http.StatusOK {
		t.Fatalf("move: %d %s", w.Code, w.Body.String())
	}
	for _, id := range []uint{parent.ID,a.ID,b.ID} {
		var row model.Task
		if err := db.First(&row,id).Error; err != nil || row.ListID != target.ID {
			t.Fatalf("move did not preserve group: %+v %v",row,err)
		}
	}
	if w := request(http.MethodDelete,"?expected_group_list_id="+itoa(list.ID),
		map[string]interface{}{"expected_child_ids":[]uint{a.ID,b.ID}}); w.Code != http.StatusConflict {
		t.Fatalf("stale delete accepted: %d %s",w.Code,w.Body.String())
	}
	if w := request(http.MethodDelete,"?expected_group_list_id="+itoa(target.ID),
		map[string]interface{}{"expected_child_ids":[]uint{a.ID,b.ID}}); w.Code != http.StatusOK {
		t.Fatalf("delete: %d %s",w.Code,w.Body.String())
	}
	for _, id := range []uint{a.ID,b.ID} {
		var row model.Task
		if err := db.First(&row,id).Error; err != nil || row.ParentTaskID != nil || row.ListID != target.ID {
			t.Fatalf("delete did not retain child: %+v %v",row,err)
		}
	}
}
