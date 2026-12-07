import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../models/task.dart';
import 'api/task_api.dart';
import 'network_retry.dart';

/// Durable relationship-only intent using the existing account-scoped outbox.
/// This is staged for already-synced identities; the UI must not enqueue new
/// relations until server capability and the full cutover are available.
/// Confirmed rows are not changed optimistically.
class CloudTaskHierarchyIntent {
  CloudTaskHierarchyIntent(this.db, this.accountId, this.valid, {
    Future<Task> Function(int)? read,
    Future<Task> Function(int, int?, int?, Future<void> Function())? write,
    Future<List<Task>> Function(int)? readSiblings,
    Future<Map<int, int>> Function(int, Map<int, int>, List<int>,
        Future<void> Function())? writeOrder,
  }) : _readSiblings = readSiblings ?? ((id) =>
           TaskApi.getTasks(id, expectedAccountId: accountId)),
       _writeOrder = writeOrder ?? ((id, expected, ordered, beforeSend) =>
           TaskApi.reorderChildren(id, expected: expected, orderedIds: ordered,
               expectedAccountId: accountId, beforeSend: beforeSend)),
       _read = read ?? ((id) => TaskApi.getTask(id, expectedAccountId: accountId)),
       _write = write ?? ((id, target, expected, beforeSend) =>
           TaskApi.setParentRelation(id, parentTaskId: target,
               expectedParentTaskId: expected, expectedAccountId: accountId,
               beforeSend: beforeSend));

  final Database db;
  final int accountId;
  final Future<bool> Function() valid;
  final Future<List<Task>> Function(int) _readSiblings;
  final Future<Map<int, int>> Function(int, Map<int, int>, List<int>,
      Future<void> Function()) _writeOrder;
  final Future<Task> Function(int) _read;
  final Future<Task> Function(int, int?, int?, Future<void> Function()) _write;

  static const kind = 'hierarchy';

  /// Prevent ordinary edits from racing a relationship receipt for the
  /// child or either parent. Unrelated tasks may continue to be edited.
  static Future<void> requireUnreserved(DatabaseExecutor db, int localId,
      {int? allowGroupOwner}) async {
    final groups = await db.query('sync_queue', columns: ['entity_local_id', 'payload'],
        where: "entity_type = 'tasks' AND payload LIKE '%\"hierarchy_group\"%'");
    for (final row in groups) {
      if (row['entity_local_id'] == allowGroupOwner) continue;
      final group = (jsonDecode(row['payload'] as String) as Map)['hierarchy_group'] as Map;
      if (row['entity_local_id'] == localId ||
          (group['children'] as List).any((child) => (child as Map)['local_id'] == localId)) {
        throw StateError('父子任务整组操作尚未确认');
      }
    }
    final rows = await db.query('sync_intents',
        where: "entity_type = 'tasks' AND intent = ?", whereArgs: [kind]);
    for (final row in rows) {
      final value = _decode(row['value']);
      if (row['entity_local_id'] == localId ||
          value['expected_local_id'] == localId ||
          value['target_local_id'] == localId ||
          (value['child_local_ids'] is List &&
              (value['child_local_ids'] as List).contains(localId))) {
        throw StateError('父子关系尚未确认，请先核对后再修改任务');
      }
    }
  }

  static Future<Map<String, Object?>> _confirmedTask(
      DatabaseExecutor db, int id) async {
    final rows = await db.query('tasks',
        where: 'id = ? AND deleted_at IS NULL', whereArgs: [id], limit: 1);
    if (rows.isEmpty || rows.single['sync_status'] != 'synced' ||
        (rows.single['server_id'] as int? ?? 0) <= 0) {
      throw StateError('父子关系须等待任务身份及已有修改确认');
    }
    final queued = await db.query('sync_queue', columns: ['id'],
        where: "entity_type = 'tasks' AND entity_local_id = ?",
        whereArgs: [id], limit: 1);
    if (queued.isNotEmpty) throw StateError('任务仍有待同步修改');
    return rows.single;
  }

  /// The caller owns the account-validated cache transaction. IDs here are
  /// SQLite row IDs, never the negative public IDs or server IDs.
  static Future<void> stage(Transaction txn, int taskLocalId,
      int? targetLocalId) async {
    final existing = await txn.query('sync_intents',
        where: "entity_type = 'tasks' AND intent = ?", whereArgs: [kind],
        limit: 1);
    if (existing.isNotEmpty) {
      throw StateError('已有待确认父子关系，请先核对');
    }
    final child = await _confirmedTask(txn, taskLocalId);
    final originalLocal = child['parent_task_id'] as int?;
    if (targetLocalId == originalLocal) return;
    final original = originalLocal == null ? null
        : await _confirmedTask(txn, originalLocal);
    final target = targetLocalId == null ? null
        : await _confirmedTask(txn, targetLocalId);
    bool repeats(Map<String, Object?> row) =>
        !const [null, '', 'none'].contains(row['repeat_type']);
    if (target != null) {
      final descendants = await txn.query('tasks', columns: ['id'],
          where: 'parent_task_id = ? AND deleted_at IS NULL',
          whereArgs: [taskLocalId], limit: 1);
      if (targetLocalId == taskLocalId || target['parent_task_id'] != null ||
          target['list_id'] != child['list_id'] || descendants.isNotEmpty ||
          repeats(child) || repeats(target)) {
        throw StateError('父子任务关系不合法');
      }
    }
    final involved = <int>{taskLocalId, if (originalLocal != null) originalLocal,
      if (targetLocalId != null) targetLocalId};
    for (final id in involved) {
      await requireUnreserved(txn, id);
      final intents = await txn.query('sync_intents',
          where: "entity_type = 'tasks' AND entity_local_id = ?",
          whereArgs: [id], limit: 1);
      if (intents.isNotEmpty) throw StateError('任务存在待确认操作');
    }
    final now = DateTime.now().toUtc().toIso8601String();
    await txn.insert('sync_intents', {
      'entity_type': 'tasks', 'entity_local_id': taskLocalId, 'intent': kind,
      'value': jsonEncode({
        'task_server_id': child['server_id'],
        'expected_server_id': original?['server_id'],
        'target_server_id': target?['server_id'],
        'expected_local_id': originalLocal, 'target_local_id': targetLocalId,
        'state': 'pending',
      }),
      'created_at': now, 'updated_at': now,
    });
  }

  /// Reuse the hierarchy outbox; reserve every member until confirmed.
  static Future<void> stageReorder(Transaction txn, int parentLocalId,
      List<int> orderedLocalIds) async {
    final existing = await txn.query('sync_intents',
        where: "entity_type = 'tasks' AND intent = ?", whereArgs: [kind], limit: 1);
    if (existing.isNotEmpty) throw StateError('已有待确认父子任务操作');
    final parent = await _confirmedTask(txn, parentLocalId);
    if (parent['parent_task_id'] != null ||
        !const [null, '', 'none'].contains(parent['repeat_type'])) {
      throw StateError('父任务关系无效');
    }
    final children = await txn.query('tasks',
        where: 'parent_task_id = ? AND deleted_at IS NULL',
        whereArgs: [parentLocalId]);
    final byId = {for (final child in children) child['id'] as int: child};
    if (byId.length < 2 || orderedLocalIds.length != byId.length ||
        orderedLocalIds.toSet().length != byId.length ||
        !orderedLocalIds.every(byId.containsKey)) {
      throw StateError('子任务范围已变化');
    }
    for (final id in [parentLocalId, ...orderedLocalIds]) {
      await requireUnreserved(txn, id);
      await _confirmedTask(txn, id);
      final pending = await txn.query('sync_intents',
          where: "entity_type = 'tasks' AND entity_local_id = ?",
          whereArgs: [id], limit: 1);
      if (pending.isNotEmpty) throw StateError('任务存在待确认操作');
    }
    final expected = <Map<String, int>>[];
    final targets = <int>[];
    for (final id in orderedLocalIds) {
      final child = byId[id]!;
      if (child['list_id'] != parent['list_id'] ||
          !const [null, '', 'none'].contains(child['repeat_type'])) {
        throw StateError('子任务清单或重复规则已变化');
      }
      final remoteId = child['server_id'] as int;
      expected.add({'id': remoteId, 'sort_order': child['sort_order'] as int? ?? 0});
      targets.add(remoteId);
    }
    if (List.generate(expected.length, (i) => expected[i]['sort_order'] == i)
        .every((same) => same)) return;
    final now = DateTime.now().toUtc().toIso8601String();
    await txn.insert('sync_intents', {
      'entity_type': 'tasks', 'entity_local_id': parentLocalId, 'intent': kind,
      'value': jsonEncode({'mode': 'reorder', 'state': 'pending',
        'parent_server_id': parent['server_id'], 'child_local_ids': orderedLocalIds,
        'expected': expected, 'ordered_ids': targets}),
      'created_at': now, 'updated_at': now,
    });
  }

  Future<({int attempted, int failed, int unknown, bool networkUnreachable})>
      run({bool readOnly = false}) async {
    final rows = await db.query('sync_intents',
        where: "entity_type = 'tasks' AND intent = ?", whereArgs: [kind]);
    var attempted = 0, failed = 0, unknown = 0;
    var networkUnreachable = false;
    for (final row in rows) {
      if (!await valid()) break;
      Map<String, dynamic> pendingValue;
      try {
        pendingValue = _decode(row['value']);
        if (!const ['pending', 'sent'].contains(pendingValue['state'])) {
          throw const FormatException('父子关系意图状态无效');
        }
      } catch (_) {
        // Invalid persisted evidence must not abort unrelated sync work.
        attempted++;
        failed++;
        continue;
      }
      if (readOnly && pendingValue['state'] != 'sent') continue;
      attempted++;
      // An explicitly reviewed unsent conflict cannot become a new write
      // because the server happens to return to the old state later.
      // Sent intents may still reconcile a matching receipt via GET only.
      if (pendingValue['needs_review'] == true && pendingValue['state'] != 'sent') {
        failed++;
        continue;
      }
      try {
        if (!await _apply(row)) {
          failed++;
          await _markReview(row);
        }
      } catch (error) {
        failed++;
        final network = NetworkRetry.isNetworkFailure(error);
        networkUnreachable |= network;
        if (!network) await _markReview(row);
      }
    }
    if (await valid()) {
      final pending = await db.query('sync_intents',
          where: "entity_type = 'tasks' AND intent = ?", whereArgs: [kind]);
      for (final row in pending) {
        try {
          if (_decode(row['value'])['state'] != 'pending') unknown++;
        } catch (_) {
          unknown++;
        }
      }
    }
    return (attempted: attempted, failed: failed, unknown: unknown,
        networkUnreachable: networkUnreachable);
  }

  Future<void> _markReview(Map<String, Object?> original) async {
    if (!await valid()) return;
    final rows = await db.query('sync_intents',
        where: "entity_type = 'tasks' AND intent = ? AND entity_local_id = ? AND updated_at = ?",
        whereArgs: [kind, original['entity_local_id'], original['updated_at']], limit: 1);
    if (rows.isEmpty) return;
    final row = rows.single;
    final raw = row['value'] as String;
    final value = _decode(raw);
    if (value['needs_review'] == true) return;
    if (!await valid()) return;
    await db.update('sync_intents',
        {'value': jsonEncode({...value, 'needs_review': true})},
        where: _where, whereArgs: _args(row, raw));
  }

  static Map<String, dynamic> _decode(Object? raw) =>
      Map<String, dynamic>.from(jsonDecode(raw as String) as Map);

  static const _where = "entity_type = 'tasks' AND intent = ? "
      "AND entity_local_id = ? AND value = ? AND updated_at = ?";
  List<Object?> _args(Map<String, Object?> row, String value) =>
      [kind, row['entity_local_id'], value, row['updated_at']];

  Future<bool> _apply(Map<String, Object?> row) async {
    final localId = row['entity_local_id'] as int;
    final raw = row['value'] as String;
    final intent = _decode(raw);
    if (intent['mode'] == 'reorder') {
      return _applyReorder(row, intent, raw);
    }
    final serverId = intent['task_server_id'] as int;
    final original = intent['expected_server_id'] as int?;
    final target = intent['target_server_id'] as int?;
    final targetLocal = intent['target_local_id'] as int?;
    final expectedLocal = intent['expected_local_id'] as int?;
    final state = intent['state'];
    if (state != 'pending' && state != 'sent') {
      throw const FormatException('父子关系意图状态无效');
    }
    Future<bool> current(String value) async => await valid() &&
        (await db.query('sync_intents', where: _where,
            whereArgs: _args(row, value), limit: 1)).isNotEmpty;
    Future<void> verifyLocal(DatabaseExecutor txn) async {
      final child = await _confirmedTask(txn, localId);
      if (child['server_id'] != serverId ||
          child['parent_task_id'] != expectedLocal) {
        throw StateError('本地父子关系已变化');
      }
      if (targetLocal != null) {
        final parent = await _confirmedTask(txn, targetLocal);
        if (parent['server_id'] != target ||
            parent['list_id'] != child['list_id'] ||
            parent['parent_task_id'] != null) {
          throw StateError('目标父任务身份或关系已变化');
        }
      }
    }
    if (!await current(raw)) return false;
    await verifyLocal(db);
    var remote = await _read(serverId);
    if (!await current(raw) || remote.id != serverId ||
        !remote.hasHierarchyRelation) return false;
    var receiptValue = raw;
    if (remote.parentTaskId != target) {
      // An external edit wins. A sent request is never replayed based on a
      // differing GET: it might have committed before another device edited.
      if (state == 'sent' || remote.parentTaskId != original) return false;
      final sent = jsonEncode({...intent, 'state': 'sent'});
      var reserved = false;
      try {
        remote = await _write(serverId, target, original, () async {
          if (!await current(reserved ? sent : raw)) {
            throw StateError('父子关系意图已变化');
          }
          await verifyLocal(db);
          if (!reserved) {
            final changed = await db.update('sync_intents', {'value': sent},
                where: _where, whereArgs: _args(row, raw));
            if (changed != 1) throw StateError('父子关系意图已变化');
            reserved = true;
          }
          if (!await current(sent)) throw StateError('父子关系意图已变化');
        });
      } catch (error) {
        if (reserved && NetworkRetry.requestNotSent(error) && await valid()) {
          await db.update('sync_intents', {'value': raw},
              where: _where, whereArgs: _args(row, sent));
        }
        rethrow;
      }
      if (!reserved) return false;
      receiptValue = sent;
    }
    if (remote.id != serverId || !remote.hasHierarchyRelation ||
        remote.parentTaskId != target || !await current(receiptValue)) {
      return false;
    }
    return db.transaction((txn) async {
      if (!await valid()) throw StateError('云端账号已变化');
      await verifyLocal(txn);
      final removed = await txn.delete('sync_intents',
          where: _where, whereArgs: _args(row, receiptValue));
      if (removed != 1) return false;
      final changed = await txn.update('tasks', {'parent_task_id': targetLocal},
          where: 'id = ? AND server_id = ? AND deleted_at IS NULL',
          whereArgs: [localId, serverId]);
      if (changed != 1 || !await valid()) {
        throw StateError('父子关系回执已过期');
      }
      return true;
    });
  }

  Future<bool> _applyReorder(Map<String, Object?> row,
      Map<String, dynamic> intent, String raw) async {
    final parentLocal = row['entity_local_id'] as int;
    final parentServer = intent['parent_server_id'] as int;
    final localIds = List<int>.from(intent['child_local_ids'] as List);
    final ordered = List<int>.from(intent['ordered_ids'] as List);
    final entries = intent['expected'] as List;
    final expected = <int, int>{for (final e in entries)
      e['id'] as int: e['sort_order'] as int};
    final desired = {for (var i = 0; i < ordered.length; i++) ordered[i]: i};
    if (localIds.length != ordered.length || expected.length != ordered.length ||
        desired.length != ordered.length || localIds.toSet().length != ordered.length ||
        !ordered.every(expected.containsKey) ||
        !const ['pending', 'sent'].contains(intent['state'])) {
      throw const FormatException('整组排序意图无效');
    }
    bool same(Map<int, int> a, Map<int, int> b) =>
        a.length == b.length && a.entries.every((e) => b[e.key] == e.value);
    Future<bool> current(String value) async => await valid() &&
        (await db.query('sync_intents', where: _where,
            whereArgs: _args(row, value), limit: 1)).isNotEmpty;
    Future<void> verifyLocal(DatabaseExecutor txn) async {
      final parent = await _confirmedTask(txn, parentLocal);
      if (parent['server_id'] != parentServer || parent['parent_task_id'] != null) {
        throw StateError('父任务身份已变化');
      }
      final children = await txn.query('tasks', columns: ['id'],
          where: 'parent_task_id = ? AND deleted_at IS NULL', whereArgs: [parentLocal]);
      if (children.length != localIds.length ||
          !children.every((c) => localIds.contains(c['id']))) {
        throw StateError('子任务范围已变化');
      }
      for (var i = 0; i < localIds.length; i++) {
        final child = await _confirmedTask(txn, localIds[i]);
        if (child['server_id'] != ordered[i] ||
            child['parent_task_id'] != parentLocal ||
            child['list_id'] != parent['list_id'] ||
            (child['sort_order'] as int? ?? 0) != expected[ordered[i]]) {
          throw StateError('子任务排序快照已变化');
        }
      }
    }
    if (!await current(raw)) return false;
    await verifyLocal(db);
    final parent = await _read(parentServer);
    if (parent.id != parentServer || !parent.hasHierarchyRelation ||
        parent.parentTaskId != null || parent.isRepeat) return false;
    final tasks = await _readSiblings(parent.listId);
    if (!await current(raw) || tasks.any((t) => !t.hasHierarchyRelation)) return false;
    final siblings = tasks.where((t) => t.parentTaskId == parentServer).toList();
    final remote = {for (final t in siblings) t.id: t.sortOrder};
    if (remote.length != siblings.length ||
        siblings.any((t) => t.listId != parent.listId || t.isRepeat)) return false;
    var receipt = raw;
    if (!same(remote, desired)) {
      if (intent['state'] == 'sent' || !same(remote, expected)) return false;
      final sent = jsonEncode({...intent, 'state': 'sent'});
      var reserved = false;
      Map<int, int> response;
      try {
        response = await _writeOrder(parentServer, expected, ordered, () async {
          if (!await current(reserved ? sent : raw)) {
            throw StateError('整组排序意图已变化');
          }
          await verifyLocal(db);
          if (!reserved) {
            final changed = await db.update('sync_intents', {'value': sent},
                where: _where, whereArgs: _args(row, raw));
            if (changed != 1) throw StateError('整组排序意图已变化');
            reserved = true;
          }
          if (!await current(sent)) throw StateError('整组排序意图已变化');
        });
      } catch (error) {
        if (reserved && NetworkRetry.requestNotSent(error) && await valid()) {
          await db.update('sync_intents', {'value': raw},
              where: _where, whereArgs: _args(row, sent));
        }
        rethrow;
      }
      if (!reserved || !same(response, desired)) return false;
      receipt = sent;
    }
    if (!await current(receipt)) return false;
    return db.transaction((txn) async {
      if (!await valid()) throw StateError('云端账号已变化');
      await verifyLocal(txn);
      final removed = await txn.delete('sync_intents',
          where: _where, whereArgs: _args(row, receipt));
      if (removed != 1) return false;
      for (var i = 0; i < localIds.length; i++) {
        final changed = await txn.update('tasks', {'sort_order': i},
            where: 'id = ? AND server_id = ? AND parent_task_id = ? AND deleted_at IS NULL',
            whereArgs: [localIds[i], ordered[i], parentLocal]);
        if (changed != 1) throw StateError('整组排序回执已过期');
      }
      if (!await valid()) throw StateError('云端账号已变化');
      return true;
    });
  }
}
