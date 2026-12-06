import 'package:sqflite/sqflite.dart';

/// Additive storage preparation for the one-level Task hierarchy.
/// No data conversion or sync is enabled here. Parent IDs are database-local
/// task IDs; the Cloud Cache must resolve remote IDs before writing relations.
/// The legacy identity is scoped to this database, not a remote identifier.
class TaskHierarchySchema {
  static Future<void> ensure(DatabaseExecutor db) async {
    final columns = (await db.rawQuery('PRAGMA table_info(tasks)'))
        .map((row) => row['name'].toString())
        .toSet();
    for (final name in ['parent_task_id', 'legacy_subtask_id']) {
      if (!columns.contains(name)) {
        await db.execute('ALTER TABLE tasks ADD COLUMN $name INTEGER');
      }
    }
    await db.execute('CREATE INDEX IF NOT EXISTS idx_tasks_parent_task_id '
        'ON tasks(parent_task_id)');
    await db.execute('CREATE UNIQUE INDEX IF NOT EXISTS '
        'idx_tasks_legacy_subtask_id ON tasks(legacy_subtask_id) '
        'WHERE legacy_subtask_id IS NOT NULL');
  }

  /// Read-only inventory of the Local Data database. Never call this against
  /// Cloud Cache: server migrations have their own authoritative identities.
  static Future<Map<String, int>> inspectLocal(DatabaseExecutor db) async {
    final rows = await db.rawQuery(localInventorySql);
    return {
      for (final row in rows)
        row['status'] as String: row['total'] as int,
    };
  }

  static const localInventorySql = '''
SELECT status, COUNT(*) AS total
FROM (
  SELECT CASE
    WHEN mapped.id IS NOT NULL THEN 'mapped_review'
    WHEN p.id IS NULL THEN 'missing_parent'
    WHEN p.deleted_at IS NOT NULL THEN 'deleted_parent'
    WHEN l.id IS NULL THEN 'invalid_list'
    WHEN p.parent_task_id IS NOT NULL THEN 'nested_parent'
    WHEN COALESCE(p.repeat_type, 'none') NOT IN ('', 'none') THEN 'repeating_parent'
    WHEN s.title IS NULL OR TRIM(s.title) = '' THEN 'invalid_title'
    WHEN s.created_at IS NULL OR s.updated_at IS NULL
      OR s.is_completed IS NULL OR s.is_completed NOT IN (0, 1)
      OR s.sort_order IS NULL THEN 'invalid_history'
    ELSE 'ready'
  END AS status
  FROM subtasks s
  LEFT JOIN tasks p ON p.id = s.task_id
  LEFT JOIN lists l ON l.id = p.list_id AND l.deleted_at IS NULL
  LEFT JOIN tasks mapped ON mapped.legacy_subtask_id = s.id
) inventory
GROUP BY status
''';

  static const localMappingConflictsSql = '''
SELECT COUNT(*) AS total
FROM tasks mapped
LEFT JOIN subtasks s ON s.id = mapped.legacy_subtask_id
LEFT JOIN tasks p ON p.id = s.task_id
LEFT JOIN lists l ON l.id = p.list_id AND l.deleted_at IS NULL
WHERE mapped.legacy_subtask_id IS NOT NULL
  AND (s.id IS NULL OR p.id IS NULL OR p.deleted_at IS NOT NULL
    OR p.parent_task_id IS NOT NULL OR l.id IS NULL
    OR COALESCE(p.repeat_type, 'none') NOT IN ('', 'none')
    OR s.title IS NULL OR TRIM(s.title) = ''
    OR s.created_at IS NULL OR s.updated_at IS NULL
    OR s.is_completed IS NULL OR s.is_completed NOT IN (0, 1)
    OR s.sort_order IS NULL
    OR mapped.deleted_at IS NOT NULL OR mapped.server_id IS NOT NULL
    OR mapped.parent_task_id IS NOT s.task_id
    OR mapped.list_id IS NOT p.list_id
    OR mapped.title IS NOT s.title
    OR mapped.is_completed IS NOT s.is_completed
    OR mapped.sort_order IS NOT s.sort_order
    OR mapped.created_at IS NOT s.created_at
    OR mapped.updated_at IS NOT s.updated_at
    OR mapped.completed_at IS NOT NULL)
''';

  static const localInsertSql = '''
INSERT INTO tasks (
  list_id, parent_task_id, legacy_subtask_id, title,
  is_completed, sort_order, created_at, updated_at, completed_at,
  priority, repeat_type, repeat_interval, task_type, sync_status
)
SELECT p.list_id, p.id, s.id, s.title,
  s.is_completed, s.sort_order, s.created_at, s.updated_at, NULL,
  'none', 'none', 1, 'daily', 'synced'
FROM subtasks s JOIN tasks p ON p.id = s.task_id
WHERE NOT EXISTS (
  SELECT 1 FROM tasks mapped WHERE mapped.legacy_subtask_id = s.id
)
ORDER BY s.task_id, s.sort_order, s.id
''';

  /// Stage conversion within the caller's exclusive Local Data transaction.
  /// NOT called on open/upgrade. The same transaction must switch all local
  /// readers, writers and import/export semantics before committing. A caller
  /// must propagate every error so the transaction rolls back in full.
  /// Old rows remain intact; no server ID or fabricated completion instant is
  /// copied to the new task, and no cloud operation is enqueued.
  static Future<int> stageLocalMigration(Transaction txn) async {
    final pending = (await txn.rawQuery(
      "SELECT COUNT(*) AS total FROM sync_queue "
      "WHERE entity_type IN ('task', 'tasks', 'subtask', 'subtasks')",
    )).single['total'] as int;
    if (pending != 0) {
      throw StateError('存在历史任务同步队列，须先核对后再迁移');
    }
    final inventory = await inspectLocal(txn);
    for (final entry in inventory.entries) {
      if (entry.key != 'ready' && entry.key != 'mapped_review') {
        throw StateError('旧子任务迁移受阻：${entry.key} (${entry.value})');
      }
    }
    final conflicts =
        (await txn.rawQuery(localMappingConflictsSql)).single['total'] as int;
    if (conflicts != 0) {
      throw StateError('旧子任务映射冲突：$conflicts');
    }
    final ready = inventory['ready'] ?? 0;
    await txn.execute(localInsertSql);
    final inserted =
        (await txn.rawQuery('SELECT changes() AS total')).single['total'] as int;
    if (inserted != ready) {
      throw StateError('旧子任务迁移数量不一致');
    }
    return inserted;
  }
}
