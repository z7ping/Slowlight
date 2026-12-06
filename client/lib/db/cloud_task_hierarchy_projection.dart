import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../models/task.dart';
import '../services/cloud_task_hierarchy_intent.dart';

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
    await CloudTaskHierarchyIntent.requireUnreserved(db, localId);
    final rows = await db.query('tasks', columns: ['id'],
        where: '(id = ? AND parent_task_id IS NOT NULL) OR '
            '(parent_task_id = ? AND deleted_at IS NULL)',
        whereArgs: [localId, localId], limit: 1);
    if (rows.isNotEmpty) {
      throw StateError('父子任务离线写入协议尚未启用，已保留待同步操作');
    }
  }

  static bool _repeats(Object? value) =>
      !const [null, '', 'none'].contains(value);

  static Future<Map<String, Object?>> _liveTask(
      DatabaseExecutor db, int id) async {
    final rows = await db.query('tasks',
        where: 'id = ? AND deleted_at IS NULL', whereArgs: [id], limit: 1);
    if (rows.length != 1) throw StateError('父子任务已不存在');
    return rows.single;
  }

  static Future<List<Map<String, Object?>>> _queue(
      DatabaseExecutor db, int id) => db.query('sync_queue',
        where: "entity_type = 'tasks' AND entity_local_id = ?",
        whereArgs: [id]);

  /// The parent may still be an offline root create. Its local ID is durable
  /// across assignment of a server ID; never use -localId as a remote ID.
  static Future<void> validateNewChild(DatabaseExecutor db, int parentLocalId,
      int listLocalId, String repeatType) async {
    await CloudTaskHierarchyIntent.requireUnreserved(db, parentLocalId);
    final parent = await _liveTask(db, parentLocalId);
    if (parent['parent_task_id'] != null ||
        parent['list_id'] != listLocalId ||
        _repeats(parent['repeat_type']) || _repeats(repeatType)) {
      throw StateError('父子任务须同清单、一级且不重复');
    }
    final queue = await _queue(db, parentLocalId);
    if (parent['server_id'] == null) {
      if (parent['sync_status'] != 'pending' || queue.length != 1 ||
          queue.single['operation'] != 'create' ||
          (queue.single['last_error'] as String? ?? '').isNotEmpty) {
        throw StateError('父任务创建状态尚未确认');
      }
    } else if (parent['sync_status'] != 'synced' || queue.isNotEmpty) {
      throw StateError('父任务仍有待确认修改');
    }
  }

  /// An unsynced root may have queued child creates. Do not deadlock the
  /// root behind its own dependents. Already-synced children are not allowed
  /// through the legacy root-create path.
  static Future<void> requireRootCreateSafe(
      DatabaseExecutor db, int localId) async {
    if (!await _hasHierarchyColumns(db)) return;
    await CloudTaskHierarchyIntent.requireUnreserved(db, localId);
    final root = await _liveTask(db, localId);
    if (root['parent_task_id'] != null) {
      throw StateError('不能把子任务上传为普通任务');
    }
    final children = await db.query('tasks',
        where: 'parent_task_id = ? AND deleted_at IS NULL',
        whereArgs: [localId]);
    for (final child in children) {
      final queue = await _queue(db, child['id'] as int);
      if (child['server_id'] != null || child['list_id'] != root['list_id'] ||
          _repeats(root['repeat_type']) || _repeats(child['repeat_type']) ||
          queue.length != 1 || queue.single['operation'] != 'create') {
        throw StateError('父任务存在未确认的子任务依赖');
      }
    }
  }

  // A structural offline operation captures the complete confirmed group,
  // not a series of independent child updates. The existing queue owns it.
  static Future<Map<String, dynamic>?> captureRootGroup(DatabaseExecutor db,
      int rootId, int? targetList) async {
    await CloudTaskHierarchyIntent.requireUnreserved(db, rootId);
    final root = await _liveTask(db, rootId);
    final children = await db.query('tasks',
        where: 'parent_task_id = ? AND deleted_at IS NULL',
        whereArgs: [rootId], orderBy: 'id');
    if (children.isEmpty) return null;
    final sourceList = root['list_id'] as int;
    if (root['parent_task_id'] != null || _repeats(root['repeat_type'])) {
      throw StateError('父任务身份已变化');
    }
    Future<int> confirmedList(int id) async {
      final rows = await db.query('lists', where: 'id = ? AND deleted_at IS NULL',
          whereArgs: [id], limit: 1);
      if (rows.length != 1 || rows.single['sync_status'] != 'synced' ||
          (rows.single['server_id'] as int? ?? 0) <= 0) {
        throw StateError('请先同步清单身份');
      }
      return rows.single['server_id'] as int;
    }
    for (final row in [root, ...children]) {
      final id = row['id'] as int;
      await CloudTaskHierarchyIntent.requireUnreserved(db, id);
      if (row['sync_status'] != 'synced' ||
          (row['server_id'] as int? ?? 0) <= 0 ||
          row['list_id'] != sourceList || _repeats(row['repeat_type']) ||
          (await _queue(db, id)).isNotEmpty ||
          (await db.query('sync_intents', where: "entity_type = 'tasks' AND entity_local_id = ?",
              whereArgs: [id], limit: 1)).isNotEmpty) {
        throw StateError('请先同步父子任务已有修改，再执行整组操作');
      }
    }
    return {
      'root_server_id': root['server_id'],
      'source_list_local_id': sourceList,
      'source_list_id': await confirmedList(sourceList),
      'target_list_local_id': targetList,
      'target_list_id': targetList == null ? null : await confirmedList(targetList),
      'children': [
        for (final row in children)
          {'local_id': row['id'], 'server_id': row['server_id']},
      ],
    };
  }

  static Map<String, dynamic>? decodeRootGroup(String? payload) {
    if (payload == null) return null;
    final value = jsonDecode(payload);
    if (value is! Map || !value.containsKey('hierarchy_group')) return null;
    final group = value['hierarchy_group'];
    if (group is! Map || group['root_server_id'] is! int ||
        group['source_list_id'] is! int || group['source_list_local_id'] is! int ||
        group['children'] is! List || (group['children'] as List).isEmpty ||
        (group['target_list_id'] == null) != (group['target_list_local_id'] == null)) {
      throw const FormatException('父子整组操作快照无效');
    }
    return Map<String, dynamic>.from(group);
  }

  static List<int> groupServerIds(Map<String, dynamic> group) =>
      (group['children'] as List).map((row) => (row as Map)['server_id'] as int).toList();

  static Future<void> verifyRootGroup(DatabaseExecutor db, int rootId,
      Map<String, dynamic> group, {required bool deleting}) async {
    final roots = await db.query('tasks', where: 'id = ?', whereArgs: [rootId]);
    final target = group['target_list_local_id'];
    final source = group['source_list_local_id'];
    final expectedList = deleting ? source : target;
    if (roots.length != 1 || deleting != (target == null)) {
      throw StateError('整组操作快照已变化');
    }
    final root = roots.single;
    if (root['server_id'] != group['root_server_id'] ||
        root['parent_task_id'] != null || root['list_id'] != expectedList ||
        (root['deleted_at'] != null) != deleting || _repeats(root['repeat_type'])) {
      throw StateError('父任务整组操作快照已变化');
    }
    await CloudTaskHierarchyIntent.requireUnreserved(db, rootId, allowGroupOwner: rootId);
    final children = group['children'] as List;
    final expectedIds = <int>{};
    final serverIds = <int>{};
    for (final entry in children) {
      final id = (entry as Map)['local_id'] as int;
      final sid = entry['server_id'] as int;
      if (id == rootId || sid <= 0 || !expectedIds.add(id) || !serverIds.add(sid)) {
        throw StateError('整组身份映射无效');
      }
      await CloudTaskHierarchyIntent.requireUnreserved(db, id, allowGroupOwner: rootId);
      final child = await _liveTask(db, id);
      if (child['server_id'] != sid || child['sync_status'] != 'synced' ||
          child['list_id'] != expectedList ||
          child['parent_task_id'] != (deleting ? null : rootId) ||
          (await _queue(db, id)).isNotEmpty ||
          (await db.query('sync_intents', where: "entity_type = 'tasks' AND entity_local_id = ?",
              whereArgs: [id], limit: 1)).isNotEmpty) {
        throw StateError('子任务整组操作快照已变化');
      }
    }
    final attached = await db.query('tasks', columns: ['id'],
        where: 'parent_task_id = ? AND deleted_at IS NULL', whereArgs: [rootId]);
    if (deleting ? attached.isNotEmpty :
        attached.length != expectedIds.length ||
            !attached.every((row) => expectedIds.contains(row['id']))) {
      throw StateError('整组子任务范围已变化');
    }
    for (final mapping in [
      (source, group['source_list_id']),
      if (!deleting) (target, group['target_list_id']),
    ]) {
      final lists = await db.query('lists', where: 'id = ? AND deleted_at IS NULL',
          whereArgs: [mapping.$1]);
      if (lists.length != 1 || lists.single['server_id'] != mapping.$2 ||
          lists.single['sync_status'] != 'synced') {
        throw StateError('整组操作清单身份已变化');
      }
    }
  }

  /// A root with children can change ordinary fields offline without
  /// changing membership or moving its children to a different list.
  static Future<bool> requireRootMetadataSafe(DatabaseExecutor db,
      int localId, int listLocalId, String repeatType,
      {required bool forEdit}) async {
    await CloudTaskHierarchyIntent.requireUnreserved(db, localId);
    final root = await _liveTask(db, localId);
    if (root['parent_task_id'] != null) throw StateError('父任务身份已变化');
    final children = await db.query('tasks', columns: ['id', 'list_id'],
        where: 'parent_task_id = ? AND deleted_at IS NULL',
        whereArgs: [localId]);
    if (children.isEmpty) return false;
    if (root['list_id'] != listLocalId || _repeats(repeatType) ||
        root['sync_status'] == 'conflict' ||
        children.any((child) => child['list_id'] != listLocalId)) {
      throw StateError('含子任务的父任务离线暂不支持跨清单或重复');
    }
    final queue = await _queue(db, localId);
    if (queue.any((row) =>
        (forEdit && (row['last_error'] as String? ?? '').isNotEmpty) ||
        !const ['create', 'update'].contains(row['operation']))) {
      throw StateError('父任务存在未确认修改');
    }
    return true;
  }

  static Future<int> resolveParentForCreate(
      DatabaseExecutor db, int localId) async {
    await CloudTaskHierarchyIntent.requireUnreserved(db, localId);
    final child = await _liveTask(db, localId);
    final parentLocalId = child['parent_task_id'] as int?;
    if (parentLocalId == null || parentLocalId == localId) {
      throw StateError('子任务父关系无效');
    }
    await validateNewChild(db, parentLocalId,
        child['list_id'] as int, child['repeat_type'] as String? ?? 'none');
    final descendants = await db.query('tasks', columns: ['id'],
        where: 'parent_task_id = ? AND deleted_at IS NULL',
        whereArgs: [localId], limit: 1);
    final parent = await _liveTask(db, parentLocalId);
    final remoteId = parent['server_id'] as int?;
    if (descendants.isNotEmpty || remoteId == null || remoteId <= 0 ||
        parent['sync_status'] != 'synced') {
      throw StateError('等待父任务同步确认');
    }
    return remoteId;
  }

  /// Metadata edits do not change parent membership. A pending create may
  /// be edited only before its first dispatch; an ambiguous write must not
  /// be overwritten by a new ordinary queue revision.
  static Future<void> requireChildMetadataSafe(DatabaseExecutor db,
      int localId, int listLocalId, String repeatType,
      {required bool forEdit}) async {
    await CloudTaskHierarchyIntent.requireUnreserved(db, localId);
    final child = await _liveTask(db, localId);
    final parentId = child['parent_task_id'] as int?;
    if (parentId == null || parentId == localId ||
        child['list_id'] != listLocalId || _repeats(repeatType) ||
        child['sync_status'] == 'conflict') {
      throw StateError('子任务属性修改不能变更父关系、清单或重复规则');
    }
    await validateNewChild(db, parentId, listLocalId, repeatType);
    final descendants = await db.query('tasks', columns: ['id'],
        where: 'parent_task_id = ? AND deleted_at IS NULL',
        whereArgs: [localId], limit: 1);
    if (descendants.isNotEmpty) throw StateError('不支持多级子任务');
    final queue = await _queue(db, localId);
    final remoteId = child['server_id'] as int?;
    if (remoteId == null || remoteId <= 0) {
      if (!forEdit || queue.length != 1 ||
          queue.single['operation'] != 'create' ||
          (queue.single['last_error'] as String? ?? '').isNotEmpty) {
        throw StateError('子任务创建尚未确认');
      }
    } else if (queue.any((row) =>
        row['operation'] != 'update' ||
        (forEdit && (row['last_error'] as String? ?? '').isNotEmpty))) {
      throw StateError('子任务已有待确认修改');
    }
  }

  /// Rank changes are explicit queue data, not an accidental side effect
  /// of editing a title. Repeated unsent edits retain the first known rank.
  static ({int expected, int target})? decodeRankPayload(String? payload) {
    if (payload == null) return null;
    final raw = jsonDecode(payload);
    if (raw is! Map || !raw.containsKey('hierarchy_rank')) return null;
    final rank = raw['hierarchy_rank'];
    if (rank is! Map || rank['expected'] is! int || rank['target'] is! int) {
      throw const FormatException('子任务排序意图无效');
    }
    return (expected: rank['expected'] as int, target: rank['target'] as int);
  }

  static Future<Map<String, dynamic>?> rankPayloadForEdit(
      DatabaseExecutor db, int localId, int current, int? target) async {
    final rows = await _queue(db, localId);
    if (rows.length > 1) throw StateError('子任务存在重复同步队列');
    final prior = rows.isEmpty ? null
        : decodeRankPayload(rows.single['payload'] as String?);
    if (prior != null && prior.target != current) {
      throw StateError('子任务排序意图已变化');
    }
    final expected = prior?.expected ?? current;
    final desired = target ?? current;
    if (expected == desired) return null;
    return {'hierarchy_rank': {'expected': expected, 'target': desired}};
  }

  static Future<int> resolveParentForMetadata(
      DatabaseExecutor db, int localId) async {
    final child = await _liveTask(db, localId);
    await requireChildMetadataSafe(db, localId, child['list_id'] as int,
        child['repeat_type'] as String? ?? 'none', forEdit: false);
    final parent = await _liveTask(db, child['parent_task_id'] as int);
    final remoteId = parent['server_id'] as int?;
    if (remoteId == null || remoteId <= 0) {
      throw StateError('等待父任务同步确认');
    }
    return remoteId;
  }

  /// Called inside the same transaction as the first-pass row upsert.
  /// Missing or dirty identities abort instead of silently unlinking a child.
  static Future<void> applySnapshot(DatabaseExecutor db, List<Task> items,
      Map<int, int> localIds, {bool conflictRecovery = false}) async {
    if (!validateSnapshot(items)) {
      throw const FormatException('缺少父子任务协议');
    }
    final staged = await db.query('sync_intents', columns: ['entity_local_id'],
        where: "entity_type = 'tasks' AND intent = 'hierarchy'", limit: 1);
    if (staged.isNotEmpty && !conflictRecovery) {
      throw StateError('父子任务操作尚未确认，暂不覆盖快照');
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
