package config

import (
	"errors"
	"fmt"

	"gorm.io/gorm"
)

// LegacySubtaskPreflight is a read-only inventory. It is intentionally not
// called at startup: compatibility writers must be switched atomically
// before any old row becomes an independent task.
type LegacySubtaskPreflight struct {
	Status string
	Total  int64
}

// Missing/deleted parents and invalid list ownership cannot be assigned
// safely. Repeating parents remain on the legacy path until repeat semantics
// have a verified migration. Existing mappings must be reconciled, not replayed.
const legacySubtaskPreflightSQL = `
SELECT status, COUNT(*) AS total
FROM (
    SELECT CASE
        WHEN mapped.id IS NOT NULL THEN 'mapped_review'
        WHEN p.id IS NULL THEN 'missing_parent'
        WHEN p.deleted_at IS NOT NULL THEN 'deleted_parent'
        WHEN l.id IS NULL OR l.user_id <> p.user_id THEN 'invalid_list'
        WHEN p.parent_task_id IS NOT NULL THEN 'nested_parent'
        WHEN COALESCE(p.repeat_type, 'none') NOT IN ('', 'none') THEN 'repeating_parent'
        WHEN s.title IS NULL OR TRIM(s.title) = '' THEN 'invalid_title'
        WHEN s.created_at IS NULL OR s.updated_at IS NULL OR s.is_completed IS NULL OR s.sort_order IS NULL THEN 'invalid_history'
        ELSE 'ready'
    END AS status
    FROM subtasks s
    LEFT JOIN tasks p ON p.id = s.task_id
    LEFT JOIN lists l ON l.id = p.list_id AND l.deleted_at IS NULL
    LEFT JOIN tasks mapped ON mapped.legacy_subtask_id = s.id
) inventory
GROUP BY status
ORDER BY status
`

func InspectLegacySubtaskMigration(db *gorm.DB) ([]LegacySubtaskPreflight, error) {
	var rows []LegacySubtaskPreflight
	if err := db.Raw(legacySubtaskPreflightSQL).Scan(&rows).Error; err != nil {
		return nil, err
	}
	return rows, nil
}

// The cutover must hold the same transaction across conversion and the
// switch of every legacy writer/reader. This helper is deliberately not
// called by InitDB or any HTTP endpoint. Do not commit its writes while
// subtasks is still the live authority.
var errLegacySubtaskMigrationBlocked = errors.New("legacy subtask migration blocked")

// A mapped row is never replayed or overwritten. A mismatch must be resolved
// before initial cutover; in particular a tombstone must not be resurrected.
const legacySubtaskMappingConflictsSQL = `
SELECT COUNT(*)
FROM tasks mapped
LEFT JOIN subtasks s ON s.id = mapped.legacy_subtask_id
LEFT JOIN tasks p ON p.id = s.task_id
LEFT JOIN lists l ON l.id = p.list_id AND l.deleted_at IS NULL
WHERE mapped.legacy_subtask_id IS NOT NULL
  AND (s.id IS NULL OR p.id IS NULL OR p.deleted_at IS NOT NULL
    OR p.parent_task_id IS NOT NULL
    OR COALESCE(p.repeat_type, 'none') NOT IN ('', 'none')
    OR l.id IS NULL OR l.user_id <> p.user_id
    OR s.title IS NULL OR TRIM(s.title) = ''
    OR s.created_at IS NULL OR s.updated_at IS NULL
    OR s.is_completed IS NULL OR s.sort_order IS NULL
    OR mapped.deleted_at IS NOT NULL
    OR mapped.user_id IS DISTINCT FROM p.user_id
    OR mapped.list_id IS DISTINCT FROM p.list_id
    OR mapped.parent_task_id IS DISTINCT FROM s.task_id
    OR mapped.title IS DISTINCT FROM s.title
    OR mapped.is_completed IS DISTINCT FROM s.is_completed
    OR mapped.sort_order IS DISTINCT FROM s.sort_order
    OR mapped.created_at IS DISTINCT FROM s.created_at
    OR mapped.updated_at IS DISTINCT FROM s.updated_at
    OR mapped.completed_at IS NOT NULL)
`

// Use explicit columns and raw SQL rather than Task.Create/AfterSave:
// historical completion has no known instant, and must not emit an event.
const legacySubtaskInsertSQL = `
INSERT INTO tasks (
    user_id, list_id, parent_task_id, legacy_subtask_id, title,
    is_completed, sort_order, created_at, updated_at, completed_at,
    priority, repeat_type, repeat_interval, task_type
)
SELECT p.user_id, p.list_id, p.id, s.id, s.title,
    s.is_completed, s.sort_order, s.created_at, s.updated_at, NULL,
    'none', 'none', 1, 'daily'
FROM subtasks s
JOIN tasks p ON p.id = s.task_id
WHERE NOT EXISTS (
    SELECT 1 FROM tasks mapped WHERE mapped.legacy_subtask_id = s.id
)
ORDER BY s.task_id, s.sort_order, s.id
`

// stageLegacySubtaskMigration is only for the exclusive cutover transaction
// (or a disposable test DB). The caller must roll back on ANY error and must
// NOT commit until compatibility writers and readers have been switched.
// PostgreSQL table locks exclude ordinary writes including old imports,
// CalDAV and legacy API writes; this is not a normal request-time operation.
func stageLegacySubtaskMigration(tx *gorm.DB) (int64, error) {
	if err := tx.Exec("LOCK TABLE lists, tasks, subtasks IN SHARE ROW EXCLUSIVE MODE").Error; err != nil {
		return 0, err
	}
	inventory, err := InspectLegacySubtaskMigration(tx)
	if err != nil {
		return 0, err
	}
	var ready int64
	for _, row := range inventory {
		switch row.Status {
		case "ready":
			ready = row.Total
		case "mapped_review":
			// Reconcile existing mappings below.
		default:
			return 0, fmt.Errorf("%w: %s (%d)", errLegacySubtaskMigrationBlocked, row.Status, row.Total)
		}
	}
	var conflicts int64
	if err := tx.Raw(legacySubtaskMappingConflictsSQL).Scan(&conflicts).Error; err != nil {
		return 0, err
	}
	if conflicts != 0 {
		return 0, fmt.Errorf("%w: conflicting mappings (%d)", errLegacySubtaskMigrationBlocked, conflicts)
	}
	result := tx.Exec(legacySubtaskInsertSQL)
	if result.Error != nil {
		return 0, result.Error
	}
	if result.RowsAffected != ready {
		return 0, fmt.Errorf("%w: expected %d inserts, got %d", errLegacySubtaskMigrationBlocked, ready, result.RowsAffected)
	}
	return result.RowsAffected, nil
}
