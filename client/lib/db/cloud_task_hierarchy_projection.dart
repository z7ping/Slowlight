import 'package:sqflite/sqflite.dart';

import '../models/task.dart';

/// Cloud snapshots carry server IDs; SQLite foreign keys must always use
/// local row IDs. Relation writes remain disabled until the dedicated
/// offline intent/CAS protocol is complete.
class CloudTaskHierarchyProjection {
  static bool validateSnapshot(List<Task> items) {
    if (!items.any((task) => task.hasHierarchyRelation)) return false;
    if (items.any((task) => !task.hasHierarchyRelation)) {
      throw const FormatException('服务端父子任务快照不完整');
    }
    final byId = <int, Task>{};
    for (final task in items) {
      if (task.id <= 0 || byId.containsKey(task.id)) {
        throw const FormatException('服务端任务 ID 无效或重复');
      }
      byId[task.id] = task;
    }
    for (final task in items) {
      final parentId = task.parentTaskId;
      if (parentId == null) continue;
      final parent = byId[parentId];
      if (parent == null || parent.id == task.id ||
          parent.parentTaskId != null || parent.listId != task.listId ||
          parent.isRepeat || task.isRepeat) {
        throw const FormatException('服务端父子任务关系不合法或缺失');
      }
    }
    return true;
  }

  static Future<bool> _hasHierarchyColumns(DatabaseExecutor db) async {
    final columns = await db.rawQuery('PRAGMA table_info(tasks)');
    return columns.any((column) => column['name'] == 'parent_task_id');
  }

  /// A downgraded server must not silently erase known relationships.
  static Future<void> requireLegacySnapshotSafe(DatabaseExecutor db) async {
    if (!await _hasHierarchyColumns(db)) return;
    final rows = await db.query('tasks', columns: ['id'],
        where: 'parent_task_id IS NOT NULL AND deleted_at IS NULL', limit: 1);
    if (rows.isNotEmpty) {
      throw StateError('服务端未返回父子任务关系，已保留本机数据');
    }
  }

  /// The old queue has no expected parent, so it cannot safely push a child
  /// or mutate a parent with descendants. Do not send a lossy request.
  static Future<void> requireLegacyWriteSafe(
      DatabaseExecutor db, int localId) async {
    if (!await _hasHierarchyColumns(db)) return;
    final pending = await db.query('sync_intents', columns: ['entity_local_id'],
        where: "entity_type = 'tasks' AND intent = 'hierarchy'", limit: 1);
    if (pending.isNotEmpty) {
      throw StateError('父子任务关系尚未确认，暂缓普通任务推送');
    }
    final rows = await db.query('tasks', columns: ['id'],
        where: '(id = ? AND parent_task_id IS NOT NULL) OR '
            '(parent_task_id = ? AND deleted_at IS NULL)',
        whereArgs: [localId, localId], limit: 1);
    if (rows.isNotEmpty) {
      throw StateError('父子任务离线写入协议尚未启用，已保留待同步操作');
    }
  }

  /// Called inside the same transaction as the first-pass row upsert.
  /// Missing or dirty identities abort instead of silently unlinking a child.
  static Future<void> applySnapshot(DatabaseExecutor db, List<Task> items,
      Map<int, int> localIds) async {
    if (!validateSnapshot(items)) {
      throw const FormatException('缺少父子任务协议');
    }
    final rows = await db.query('tasks', columns: [
      'id', 'server_id', 'list_id', 'parent_task_id', 'sync_status', 'deleted_at',
    ]);
    final byLocal = {for (final row in rows) row['id'] as int: row};
    final completionIntents = await db.query('sync_intents',
        columns: ['entity_local_id'],
        where: "entity_type = 'tasks' AND intent IN ('completion', 'hierarchy')");
    final protectedIds = {
      for (final row in completionIntents) row['entity_local_id'] as int,
    };
    bool protected(Map<String, Object?> row) =>
        row['sync_status'] != 'synced' || protectedIds.contains(row['id']);
    Map<String, Object?> resolve(int serverId) {
      final row = byLocal[localIds[serverId]];
      if (row == null || row['server_id'] != serverId ||
          row['deleted_at'] != null) {
        throw StateError('父子任务本地身份映射不完整');
      }
      return row;
    }

    for (final task in items) {
      final row = resolve(task.id);
      final parentId = task.parentTaskId;
      final parent = parentId == null ? null : resolve(parentId);
      final desired = parent?['id'] as int?;
      final current = row['parent_task_id'] as int?;
      if (parent != null && (parent['list_id'] != row['list_id'] ||
          protected(parent) || protected(row))) {
        // Wait for existing metadata/completion intents to settle. The
        // eventual hierarchy-aware queue will reconcile these explicitly.
        throw StateError('父子任务存在未确认的本地变更');
      }
      if (current == desired) continue;
      if (protected(row)) {
        throw StateError('父子任务关系存在未确认的本地变更');
      }
      await db.update('tasks', {'parent_task_id': desired},
          where: 'id = ? AND server_id = ?',
          whereArgs: [row['id'], task.id]);
    }
  }
}
