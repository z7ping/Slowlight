import 'package:sqflite/sqflite.dart';

import '../models/task.dart';
import '../repositories/cloud_cache_repository.dart';
import 'cloud_sync_coordinator.dart';
import 'cloud_task_hierarchy_intent.dart';
import 'sync_service.dart';

/// 将 Cloud 模式下离线的 Task complete/uncomplete 保存为“目标状态”。
///
/// 普通 Task 字段仍通过 sync_queue push；completion 意图由
/// CloudSyncCoordinator 在普通 push 成功后调用服务端 /complete 对齐。
class CloudTaskCompletionCache {
  Future<Task> toggle(int publicTaskId) async {
    final task = await SyncService().writeCache<Task>((txn, _) async {
      final row = await _findTask(txn, publicTaskId);
      final current = (row['is_completed'] as int? ?? 0) == 1;
      return _writeTarget(txn, row,
          completed: !current, expectedCompleted: current,
          expectedCompletedAt: current
              ? DateTime.tryParse(row['completed_at']?.toString() ?? '') : null);
    });
    await CloudSyncCoordinator().refreshStandalonePendingCount();
    return task;
  }

  Future<Task> setTarget(
    int publicTaskId, {
    required bool completed,
    required bool expectedCompleted,
    DateTime? expectedCompletedAt,
  }) async {
    if (completed == expectedCompleted) {
      throw ArgumentError('完成状态条件不完整');
    }
    final task = await SyncService().writeCache<Task>((db, _) async {
    final row = await _findTask(db, publicTaskId);
    if (((row['is_completed'] as int? ?? 0) == 1) != expectedCompleted) {
      throw StateError('本地缓存中的任务状态已变化');
    }
    if (expectedCompleted && expectedCompletedAt == null &&
        ((row['parent_task_id'] == null && row['hierarchy_protocol'] != 1) ||
            row['completed_at'] != null)) {
      throw ArgumentError('完成状态条件不完整');
    }
    if (expectedCompleted && expectedCompletedAt != null) {
      final value = DateTime.tryParse(row['completed_at'] as String? ?? '');
      if (value == null || !value.isAtSameMomentAs(expectedCompletedAt)) {
        throw StateError('本地缓存中的任务完成记录已变化');
      }
    }
    return _writeTarget(db, row,
        completed: completed,
        expectedCompleted: expectedCompleted,
        expectedCompletedAt: expectedCompletedAt);
    });
    await CloudSyncCoordinator().refreshStandalonePendingCount();
    return task;
  }

  Future<Task> _writeTarget(
    Transaction txn,
    Map<String, Object?> row, {
    required bool completed,
    required bool expectedCompleted,
    DateTime? expectedCompletedAt,
  }) async {
    final localId = row['id'] as int;
    await CloudTaskHierarchyIntent.requireUnreserved(txn, localId);
    final now = DateTime.now().toUtc().toIso8601String();

    final sent = await txn.query('sync_intents',
        where: "entity_type = 'tasks' AND entity_local_id = ? AND "
            "intent = 'completion' AND value IN ('0:sent', '1:sent')",
        whereArgs: [localId], limit: 1);
    if (sent.isNotEmpty) {
      throw StateError('上一次任务完成结果尚未确认，请先核对后再修改');
    }
    final changed = await txn.update(
        'tasks',
        {
          'is_completed': completed ? 1 : 0,
          'completed_at': completed ? now : null,
          'updated_at': now,
          'last_modified': now,
          'sync_status': 'pending',
        },
        where: 'id = ? AND deleted_at IS NULL AND is_cancelled = 0 AND is_completed = ?'
            '${expectedCompletedAt != null ? ' AND completed_at = ?' :
                expectedCompleted ? ' AND completed_at IS NULL' : ''}',
        whereArgs: [
          localId,
          expectedCompleted ? 1 : 0,
          if (expectedCompletedAt != null)
            expectedCompletedAt.toUtc().toIso8601String(),
        ],
      );
      if (changed != 1) {
        throw StateError('本地缓存中的任务状态已变化');
      }
      await txn.insert(
        'sync_intents',
        {
          'entity_type': 'tasks',
          'entity_local_id': localId,
          'intent': 'completion',
          'value': completed ? '1' : '0',
          'created_at': now,
          'updated_at': now,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    // Read the exact row while still inside the original account transaction.
    return CloudCacheRepository().taskByLocalId(txn, localId);
  }

  Future<Map<String, Object?>> _findTask(DatabaseExecutor db, int publicTaskId) async {
    final rows = publicTaskId < 0
        ? await db.query(
            'tasks',
            where: 'id = ? AND deleted_at IS NULL',
            whereArgs: [-publicTaskId],
            limit: 1,
          )
        : await db.query(
            'tasks',
            where: 'server_id = ? AND deleted_at IS NULL',
            whereArgs: [publicTaskId],
            limit: 1,
          );
    if (rows.isEmpty) {
      throw StateError('Cloud cache task not found: $publicTaskId');
    }
    return rows.first;
  }
}
