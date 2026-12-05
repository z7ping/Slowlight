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
}
