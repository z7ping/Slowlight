package handler

import "testing"

func TestMigrationHierarchyValidation(t *testing.T) {
	parent, child, alias := uint(1), uint(2), uint(7)
	snapshot := MigrationSnapshot{Tasks: []MigrationTask{
		{LocalID: child, ListID: 3, Title: "child"},
		{LocalID: parent, ListID: 3, Title: "parent"},
	}}
	hierarchy := &migrationTaskHierarchy{Version: 1, Links: []migrationTaskHierarchyLink{
		{TaskID: child, ParentTaskID: &parent, LegacySubtaskID: &alias},
	}}
	if err := hierarchy.validate(snapshot); err != nil { t.Fatal(err) }
	snapshot.Tasks[0].ListID = 4
	if err := hierarchy.validate(snapshot); err == nil { t.Fatal("cross-list relation accepted") }
	snapshot.Tasks[0].ListID = 3
	hierarchy.Links = append(hierarchy.Links, migrationTaskHierarchyLink{TaskID: parent, ParentTaskID: &child})
	if err := hierarchy.validate(snapshot); err == nil { t.Fatal("cycle accepted") }
	hierarchy.Links = hierarchy.Links[:1]
	snapshot.Subtasks = []MigrationSubtask{{LocalID: alias, TaskID: parent, Title: "duplicate source"}}
	if err := hierarchy.validate(snapshot); err == nil { t.Fatal("duplicate legacy identity accepted") }
}
