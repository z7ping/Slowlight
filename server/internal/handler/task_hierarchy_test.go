package handler

import (
	"errors"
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
