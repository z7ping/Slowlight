package config

import (
	"fmt"

	"gorm.io/gorm"
)

// ResolveTaskHierarchy is invoked before any HTTP reader/writer is served.
// The explicit deployment request requires a backed-up, quiescent database;
// once committed the persisted marker, not the environment, is authoritative.
// A failed preflight rolls back the migration and prevents a requested
// cutover from starting in an ambiguous mode. Do not run old binaries after it.
func ResolveTaskHierarchy(db *gorm.DB, requested bool) (bool, error) {
	var active bool
	err := db.Transaction(func(tx *gorm.DB) error {
		if err := tx.Exec("CREATE TABLE IF NOT EXISTS task_hierarchy_state (id INTEGER PRIMARY KEY CHECK (id = 1), version INTEGER NOT NULL)").Error; err != nil {
			return err
		}
		if err := tx.Exec("LOCK TABLE task_hierarchy_state IN EXCLUSIVE MODE").Error; err != nil { return err }
		var versions []int
		if err := tx.Raw("SELECT version FROM task_hierarchy_state WHERE id = 1").Scan(&versions).Error; err != nil { return err }
		if len(versions) > 0 {
			if versions[0] != 1 { return fmt.Errorf("unsupported task hierarchy version") }
			active = true
			return nil
		}
		if !requested { return nil }
		if _, err := stageLegacySubtaskMigration(tx); err != nil { return err }
		// Keep alias allocation beyond both old explicit IDs and sequence history.
		if err := tx.Exec(`SELECT setval(pg_get_serial_sequence('subtasks','id'),
			GREATEST(COALESCE((SELECT MAX(id) FROM subtasks), 0),
			COALESCE((SELECT MAX(legacy_subtask_id) FROM tasks), 0),
			COALESCE(pg_sequence_last_value(pg_get_serial_sequence('subtasks','id')::regclass), 0), 1), true)`).Error; err != nil { return err }
		if err := tx.Exec("INSERT INTO task_hierarchy_state (id, version) VALUES (1, 1)").Error; err != nil { return err }
		active = true
		return nil
	})
	return active && err == nil, err
}
