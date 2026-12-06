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
  }) : _read = read ?? ((id) => TaskApi.getTask(id, expectedAccountId: accountId)),
       _write = write ?? ((id, target, expected, beforeSend) =>
           TaskApi.setParentRelation(id, parentTaskId: target,
               expectedParentTaskId: expected, expectedAccountId: accountId,
               beforeSend: beforeSend));

  final Database db;
  final int accountId;
  final Future<bool> Function() valid;
  final Future<Task> Function(int) _read;
  final Future<Task> Function(int, int?, int?, Future<void> Function()) _write;

  static const kind = 'hierarchy';

  /// Prevent ordinary edits from racing a relationship receipt for the
  /// child or either parent. Unrelated tasks may continue to be edited.
  static Future<void> requireUnreserved(DatabaseExecutor db, int localId) async {
    final rows = await db.query('sync_intents',
        where: "entity_type = 'tasks' AND intent = ?", whereArgs: [kind]);
    for (final row in rows) {
      final value = _decode(row['value']);
      if (row['entity_local_id'] == localId ||
          value['expected_local_id'] == localId ||
          value['target_local_id'] == localId) {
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

  Future<({int attempted, int failed, int unknown, bool networkUnreachable})>
      run() async {
    final rows = await db.query('sync_intents',
        where: "entity_type = 'tasks' AND intent = ?", whereArgs: [kind]);
    var attempted = 0, failed = 0, unknown = 0;
    var networkUnreachable = false;
    for (final row in rows) {
      if (!await valid()) break;
      attempted++;
      try {
        if (!await _apply(row)) failed++;
      } catch (error) {
        failed++;
        networkUnreachable |= NetworkRetry.isNetworkFailure(error);
      }
    }
    if (await valid()) {
      final pending = await db.query('sync_intents',
          where: "entity_type = 'tasks' AND intent = ?", whereArgs: [kind]);
      for (final row in pending) {
        if (_decode(row['value'])['state'] == 'sent') unknown++;
      }
    }
    return (attempted: attempted, failed: failed, unknown: unknown,
        networkUnreachable: networkUnreachable);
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
}
