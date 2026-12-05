package model

import (
	"testing"
	"time"

	"gorm.io/gorm"
)

func TestLegacySubtaskViewIdentityAndScope(t *testing.T) {
	parent, legacy := uint(10), uint(20)
	child := Task{ID: 30, UserID: 1, ParentTaskID: &parent, LegacySubtaskID: &legacy,
		Title: "child", IsCompleted: true, SortOrder: 3,
		CreatedAt: time.Unix(100, 0), UpdatedAt: time.Unix(200, 0)}
	view, ok := child.LegacySubtaskView(1, parent)
	if !ok || view.ID != legacy || view.TaskID != parent || !view.IsCompleted ||
		view.Title != child.Title || view.SortOrder != child.SortOrder ||
		!view.CreatedAt.Equal(child.CreatedAt) || !view.UpdatedAt.Equal(child.UpdatedAt) {
		t.Fatalf("invalid legacy projection: %+v, %v", view, ok)
	}
	if _, ok := child.LegacySubtaskView(2, parent); ok {
		t.Fatal("foreign account")
	}
	if _, ok := child.LegacySubtaskView(1, 99); ok {
		t.Fatal("foreign parent")
	}
	detached := child
	detached.ParentTaskID = nil
	if _, ok := detached.LegacySubtaskView(1, parent); ok {
		t.Fatal("detached child")
	}
	unmapped := child
	unmapped.LegacySubtaskID = nil
	if _, ok := unmapped.LegacySubtaskView(1, parent); ok {
		t.Fatal("new task ID cannot impersonate a legacy ID")
	}
	child.DeletedAt = gorm.DeletedAt{Time: time.Now(), Valid: true}
	if _, ok := child.LegacySubtaskView(1, parent); ok {
		t.Fatal("deleted child")
	}
}
