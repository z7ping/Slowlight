package config

import "gorm.io/gorm"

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
