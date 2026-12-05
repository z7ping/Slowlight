package config

import (
	"errors"
	"os"
	"testing"

	"gorm.io/driver/postgres"
	"gorm.io/gorm"
)

// Temporary tables shadow the real schema in this transaction. Never exercise
// cutover SQL against persistent user tables, even when TEST_DATABASE_URL is set.
func hierarchyMigrationTestDB(t *testing.T) *gorm.DB {
	t.Helper()
	dsn := os.Getenv("TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("requires TEST_DATABASE_URL")
	}
	db, err := gorm.Open(postgres.Open(dsn), &gorm.Config{})
	if err != nil {
		t.Fatal(err)
	}
	sqlDB, err := db.DB()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = sqlDB.Close() })
	tx := db.Begin()
	if tx.Error != nil {
		t.Fatal(tx.Error)
	}
	t.Cleanup(func() { tx.Rollback() })
	for _, query := range []string{
		"CREATE TEMP TABLE lists (id BIGINT PRIMARY KEY, user_id BIGINT NOT NULL, deleted_at TIMESTAMPTZ) ON COMMIT DROP",
		"CREATE TEMP TABLE tasks (id BIGSERIAL PRIMARY KEY, user_id BIGINT NOT NULL, list_id BIGINT NOT NULL, parent_task_id BIGINT, legacy_subtask_id BIGINT UNIQUE, title TEXT NOT NULL, is_completed BOOLEAN DEFAULT FALSE, sort_order BIGINT DEFAULT 0, created_at TIMESTAMPTZ, updated_at TIMESTAMPTZ, completed_at TIMESTAMPTZ, deleted_at TIMESTAMPTZ, priority TEXT, repeat_type TEXT, repeat_interval BIGINT, task_type TEXT) ON COMMIT DROP",
		"CREATE TEMP TABLE subtasks (id BIGINT PRIMARY KEY, task_id BIGINT NOT NULL, title TEXT, is_completed BOOLEAN, sort_order BIGINT, created_at TIMESTAMPTZ, updated_at TIMESTAMPTZ) ON COMMIT DROP",
		"INSERT INTO lists (id,user_id) VALUES (1,1),(2,2)",
		"INSERT INTO tasks (user_id,list_id,title,repeat_type) VALUES (1,1,'parent','none'),(2,2,'other','none')",
		"INSERT INTO subtasks VALUES (11,1,'first',TRUE,7,'2026-01-01T01:00:00Z','2026-01-02T01:00:00Z'),(12,1,'second',FALSE,8,'2026-01-01T01:00:00Z','2026-01-02T01:00:00Z'),(21,2,'other child',FALSE,3,'2026-01-01T01:00:00Z','2026-01-02T01:00:00Z')",
	} {
		if err := tx.Exec(query).Error; err != nil {
			t.Fatal(err)
		}
	}
	return tx
}

func hierarchyCount(t *testing.T, tx *gorm.DB, query string) int64 {
	t.Helper()
	var n int64
	if err := tx.Raw(query).Scan(&n).Error; err != nil {
		t.Fatal(err)
	}
	return n
}

func TestStageLegacySubtasksIdempotentAndPreservesFacts(t *testing.T) {
	tx := hierarchyMigrationTestDB(t)
	created, err := stageLegacySubtaskMigration(tx)
	if err != nil || created != 3 {
		t.Fatalf("initial migration: %d %v", created, err)
	}
	if n := hierarchyCount(t, tx, "SELECT COUNT(*) FROM tasks t JOIN subtasks s ON t.legacy_subtask_id=s.id JOIN tasks p ON p.id=s.task_id WHERE t.parent_task_id=p.id AND t.user_id=p.user_id AND t.list_id=p.list_id AND t.title=s.title AND t.sort_order=s.sort_order AND t.is_completed=s.is_completed AND t.completed_at IS NULL AND t.created_at=s.created_at AND t.updated_at=s.updated_at"); n != 3 {
		t.Fatalf("lost identity, history, order or completion: %d", n)
	}
	if n := hierarchyCount(t, tx, "SELECT COUNT(*) FROM subtasks"); n != 3 {
		t.Fatalf("legacy rows changed: %d", n)
	}
	created, err = stageLegacySubtaskMigration(tx)
	if err != nil || created != 0 {
		t.Fatalf("replay: %d %v", created, err)
	}
	if n := hierarchyCount(t, tx, "SELECT COUNT(*) FROM tasks"); n != 5 {
		t.Fatalf("duplicate tasks: %d", n)
	}
	// A deleted mapping is evidence, not permission to create another task.
	if err := tx.Exec("UPDATE tasks SET deleted_at=NOW() WHERE legacy_subtask_id=11").Error; err != nil {
		t.Fatal(err)
	}
	if _, err := stageLegacySubtaskMigration(tx); !errors.Is(err, errLegacySubtaskMigrationBlocked) {
		t.Fatalf("tombstone should block initial cutover: %v", err)
	}
	if n := hierarchyCount(t, tx, "SELECT COUNT(*) FROM tasks WHERE legacy_subtask_id=11"); n != 1 {
		t.Fatal("replay resurrected deleted mapping")
	}
}

func TestStageLegacySubtasksBlocksWholeCutover(t *testing.T) {
	tx := hierarchyMigrationTestDB(t)
	if err := tx.Exec("UPDATE tasks SET repeat_type='daily' WHERE id=1").Error; err != nil {
		t.Fatal(err)
	}
	if _, err := stageLegacySubtaskMigration(tx); !errors.Is(err, errLegacySubtaskMigrationBlocked) {
		t.Fatalf("repeating parent should block cutover: %v", err)
	}
	if n := hierarchyCount(t, tx, "SELECT COUNT(*) FROM tasks WHERE legacy_subtask_id IS NOT NULL"); n != 0 {
		t.Fatal("blocked migration partially committed")
	}
}

func TestStageLegacySubtasksRollback(t *testing.T) {
	tx := hierarchyMigrationTestDB(t)
	abort := errors.New("simulated cutover failure")
	err := tx.Transaction(func(inner *gorm.DB) error {
		if _, err := stageLegacySubtaskMigration(inner); err != nil {
			return err
		}
		return abort
	})
	if !errors.Is(err, abort) {
		t.Fatalf("unexpected transaction error: %v", err)
	}
	if n := hierarchyCount(t, tx, "SELECT COUNT(*) FROM tasks WHERE legacy_subtask_id IS NOT NULL"); n != 0 {
		t.Fatal("interrupted cutover left converted tasks")
	}
	if n := hierarchyCount(t, tx, "SELECT COUNT(*) FROM subtasks"); n != 3 {
		t.Fatal("interrupted cutover changed source data")
	}
}
