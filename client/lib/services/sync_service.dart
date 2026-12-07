import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import '../db/cloud_cache_db.dart';
import '../db/cloud_task_hierarchy_projection.dart';
import 'cloud_task_hierarchy_intent.dart';
import '../models/habit_occurrence.dart';
import '../models/habit_checkin_error.dart';
import '../models/tag.dart';
import '../models/task.dart';
import '../models/todo_list.dart';
import 'api/task_api.dart';
import 'auth_service.dart';
import 'api_service.dart';
import 'data_mode_manager.dart';
import 'data_change_events.dart';
import 'sync_incremental_pull.dart';
import 'sync_remote_api.dart';

enum SyncStatusEnum { idle, syncing, error }

class ConflictInfo {
  final dynamic local;
  final dynamic remote;
  final String table;
  final int recordId;

  ConflictInfo({
    required this.local,
    required this.remote,
    required this.table,
    required this.recordId,
  });

  factory ConflictInfo.localWins(
    dynamic local,
    dynamic remote,
    String table,
    int recordId,
  ) => ConflictInfo(
        local: local,
        remote: remote,
        table: table,
        recordId: recordId,
      );

  factory ConflictInfo.remoteWins(
    dynamic local,
    dynamic remote,
    String table,
    int recordId,
  ) => ConflictInfo(
        local: local,
        remote: remote,
        table: table,
        recordId: recordId,
      );

  factory ConflictInfo.noConflict(
    dynamic local,
    String table,
    int recordId,
  ) => ConflictInfo(
        local: local,
        remote: null,
        table: table,
        recordId: recordId,
      );
}

enum ConflictStrategy { localWins, remoteWins, merge, askUser }

class SyncConflictPolicy {
  const SyncConflictPolicy._();

  static ConflictStrategy requestedStrategy({
    bool? keepLocal,
    ConflictStrategy strategy = ConflictStrategy.merge,
  }) {
    if (keepLocal == true) return ConflictStrategy.localWins;
    if (keepLocal == false) return ConflictStrategy.remoteWins;
    return strategy;
  }
}

class SyncOperation {
  final String table;
  final int recordId;
  final String action;
  final dynamic data;
  final int priority;
  final DateTime createdAt;
  int retryCount;

  SyncOperation({
    required this.table,
    required this.recordId,
    required this.action,
    this.data,
    this.priority = 0,
    DateTime? createdAt,
    this.retryCount = 0,
  }) : createdAt = createdAt ?? DateTime.now();

  Map<String, dynamic> toMap() => {
        'table': table,
        'record_id': recordId,
        'action': action,
        'data': data,
        'priority': priority,
        'created_at': createdAt.toIso8601String(),
        'retry_count': retryCount,
      };
}

/// A failed queue item, read from the actual pending Cloud Cache rows.
/// This is not a claim that another item was verified on the server.
class SyncPendingFailure {
  final String entityType;
  final int entityLocalId;
  final String operation;
  final int retryCount;
  final String error;

  const SyncPendingFailure({
    required this.entityType,
    required this.entityLocalId,
    required this.operation,
    required this.retryCount,
    required this.error,
  });
}

/// Result of reading remote evidence. No cloud write is sent by reconciliation.
class SyncReconciliationReport {
  final int verified;
  final int conflicts;
  final int unknown;

  const SyncReconciliationReport({
    required this.verified,
    required this.conflicts,
    required this.unknown,
  });
}

/// Evidence from one attempted ordinary Cloud Cache queue batch.
/// These are completed _syncItem calls, not proof that every cloud source,
/// pull, or standalone intent has settled.
class SyncQueueRunEvidence {
  final int attempted;
  final int failed;
  final int unknown;
  const SyncQueueRunEvidence({
    required this.attempted,
    required this.failed,
    this.unknown = 0,
  });

  int get processed => attempted - failed;
  bool get partiallyProcessed =>
      attempted > 0 && processed > 0 && failed > 0;
}

/// Cloud Data Mode 的离线缓存 / 同步可靠性层。
///
/// Local Data 的普通 CRUD 不进入本队列；Local → Cloud 属于显式迁移能力。
class SyncService extends ChangeNotifier {
  static final SyncService _instance = SyncService._();
  factory SyncService() => _instance;
  SyncService._();

  static const _deviceIdKey = 'slowlight_sync_device_id';

  final CloudCacheDb _db = CloudCacheDb();
  Timer? _periodicTimer;
  SyncStatusEnum _status = SyncStatusEnum.idle;
  String? _lastError;
  SyncQueueRunEvidence? _lastQueueRun;
  bool _lastNetworkUnreachable = false;
  int _pendingCount = 0;
  String _deviceId = '';
  bool _initialized = false;
  int? _initializedAccountId;
  bool _reconciling = false;
  bool _queueRunning = false;
  int? _initializedGeneration;

  @visibleForTesting
  Future<Map<String, dynamic>?> Function(
    Database, String, int, Map<String, Object?>,
  )? debugRemoteRead;

  /// Intercepts the remote push only in regression tests, to exercise
  /// concurrent local edits while the real queue processor is in flight.
  @visibleForTesting
  Future<void> Function(Database, Map<String, Object?>)? debugQueuePush;

  SyncStatusEnum get status => _status;
  String? get lastError => _lastError;
  SyncQueueRunEvidence? get lastQueueRun => _lastQueueRun;
  /// True only when the running queue/pull observed an actual SocketException.
  /// This suggests unreachable transport, not proof the device is offline.
  bool get lastNetworkUnreachable => _lastNetworkUnreachable;
  int get pendingCount => _pendingCount;
  bool get isSyncing => _status == SyncStatusEnum.syncing;
  String get deviceId => _deviceId;

  /// Read-only failure scope for X09. Never clears or replays queued writes.
  /// The queue is per-account through CloudCacheDb.
  Future<List<SyncPendingFailure>> getPendingFailures({
    int? expectedAccountId, int? expectedGeneration,
  }) async {
    _requireCloudMode();
    final generation = expectedGeneration ?? DataModeManager().generation;
    final accountId = expectedAccountId ?? (await AuthService.getUser())?.id;
    if (accountId == null || !await _scopeMatches(accountId, generation)) {
      throw StateError('云端账号已变化，请重新核对');
    }
    final db = await _db.database;
    await _requireQueueScope(db, accountId, generation);
    final rows = await db.query(
      'sync_queue',
      columns: [
        'entity_type', 'entity_local_id', 'operation',
        'retry_count', 'last_error',
      ],
      where: "retry_count > 0 OR (last_error IS NOT NULL AND last_error != '')",
      orderBy: 'updated_at DESC, id DESC',
    );
    await _requireQueueScope(db, accountId, generation);
    return rows.map((row) => SyncPendingFailure(
      entityType: row['entity_type'] as String? ?? 'unknown',
      entityLocalId: row['entity_local_id'] as int? ?? 0,
      operation: row['operation'] as String? ?? 'unknown',
      retryCount: row['retry_count'] as int? ?? 0,
      error: row['last_error'] as String? ?? '',
    )).toList(growable: false);
  }

  /// Reconcile only failed/uncertain queue entries against authoritative
  /// remote GETs. Never replay an ambiguous request. A verified record is
  /// removed only if its queue row is still the same as when we read it.
  Future<SyncReconciliationReport> reconcileFailedWrites({
    int? expectedAccountId, int? expectedGeneration,
  }) async {
    _requireCloudMode();
    if (_queueRunning || _reconciling) {
      throw StateError('同步或远端核对正在执行，请完成后重试');
    }
    _reconciling = true;
    try {
    final generation = expectedGeneration ?? DataModeManager().generation;
    final accountId = expectedAccountId ?? (await AuthService.getUser())?.id;
    if (accountId == null) throw StateError('云端账号未确认');
    final db = await _db.database;
    await _initScope(db, accountId, generation);
    final queued = await db.query('sync_queue',
      where: "retry_count > 0 OR (last_error IS NOT NULL AND last_error != '')",
      orderBy: 'created_at ASC');
    var verified = 0;
    var conflicts = 0;
    var unknown = 0;
    Future<bool> accountUnchanged() async {
      try {
        await _requireQueueScope(db, accountId, generation);
        return true;
      } on StateError {
        return false;
      }
    }
    for (final item in queued) {
      if (!await accountUnchanged()) {
        throw StateError('同步期间账号已变化，停止核对旧账号队列');
      }
      final table = item['entity_type'] as String;
      final operation = item['operation'] as String;
      final id = item['entity_local_id'] as int;
      final serverId = item['entity_server_id'] as int?;
      // Unknown create outcomes without a server-assigned ID cannot be
      // deduplicated through an ordinary read. Keep them for manual review.
      if (serverId == null || serverId <= 0) {
        unknown++;
        continue;
      }
      if (operation != 'delete' &&
          !(operation == 'update' &&
            const {'lists', 'tags', 'system_tags'}.contains(table))) {
        unknown++;
        continue;
      }
      try {
        final rows = await db.query(table,
          where: 'id = ?', whereArgs: [id], limit: 1);
        if (rows.isEmpty) {
          unknown++;
          continue;
        }
        final local = rows.single;
        if (local['server_id'] != serverId) {
          unknown++;
          continue;
        }
        Future<bool> simpleTaskDeletion(DatabaseExecutor d) async =>
            table == 'tasks' && operation == 'delete' &&
            local['deleted_at'] != null &&
            !await _hasHierarchyConflict(d, local) &&
            (await d.query('sync_intents', columns: ['entity_local_id'],
                where: "entity_type = 'tasks' AND entity_local_id = ?",
                whereArgs: [id], limit: 1)).isEmpty &&
            (await d.query('tasks', columns: ['id'],
                where: 'parent_task_id = ?', whereArgs: [id], limit: 1)).isEmpty;
        Map<String, dynamic>? remote;
        var confirmedTaskMissing = false;
        try {
          remote = debugRemoteRead == null
              ? await _fetchRemote(db, table, serverId, local, accountId)
              : await debugRemoteRead!(db, table, serverId, local);
        } on TaskMissingException {
          if (!await simpleTaskDeletion(db)) rethrow;
          confirmedTaskMissing = true;
        }
        if (!await accountUnchanged()) {
          throw StateError('同步期间账号已变化，停止核对旧账号队列');
        }
        bool applied = false;
        if (operation == 'delete' && remote == null) {
          // For read-by-list APIs a successful complete listing with no ID
          // is proof the requested deletion already took effect.
          applied = confirmedTaskMissing ||
              const {'lists', 'tags', 'system_tags', 'habits'}.contains(table);
        } else if (operation == 'update' && remote != null) {
          final normalized = await _normalizeRemote(
              db, table, remote);
          final fields = table == 'lists'
              ? const ['name', 'icon', 'color', 'is_inbox']
              : table == 'tags'
                  ? const ['name', 'color']
                  : const ['name', 'icon', 'color', 'dimension_key'];
          applied = fields.every((key) =>
              normalized[key] == local[key]);
        }

        final hasStatus = await _hasColumn(db, table, 'sync_status');
        final currentResult = await db.transaction<bool>((txn) async {
          await _requireQueueScope(db, accountId, generation);
          final current = await txn.query('sync_queue',
              where: 'id = ?', whereArgs: [item['id']], limit: 1);
          final fresh = await txn.query(table,
              where: 'id = ?', whereArgs: [id], limit: 1);
          if (current.isEmpty || fresh.isEmpty ||
              !_sameQueueSnapshot(item, current.single) ||
              !mapEquals(fresh.single, local) ||
              (confirmedTaskMissing && !await simpleTaskDeletion(txn))) {
            return false;
          }
          if (applied) {
            final changed = await txn.delete('sync_queue',
                where: 'id = ?', whereArgs: [item['id']]);
            if (changed != 1) return false;
            final stillPending = await txn.query('sync_queue',
                columns: ['id'],
                where: 'entity_type = ? AND entity_local_id = ?',
                whereArgs: [table, id], limit: 1);
            if (hasStatus && stillPending.isEmpty) {
              await txn.update(table, {'sync_status': 'synced'},
                  where: 'id = ?', whereArgs: [id]);
            }
          } else if (hasStatus) {
            await txn.update(table, {'sync_status': 'conflict'},
                where: 'id = ?', whereArgs: [id]);
          }
          await _requireQueueScope(db, accountId, generation);
          return true;
        });
        if (!currentResult) {
          unknown++;
        } else if (applied) {
          verified++;
        } else {
          conflicts++;
        }
      } catch (error) {
        if (!await accountUnchanged()) {
          throw StateError('云端账号已变化，原核对结果已作废');
        }
        // Network errors, 404 without a trusted complete listing, and
        // JSON mismatch are inconclusive; never retry here.
        unknown++;
      }
    }
    final count = Sqflite.firstIntValue(await db.rawQuery(
        'SELECT COUNT(*) FROM sync_queue')) ?? 0;
    await _requireQueueScope(db, accountId, generation);
    _pendingCount = count;
    if (verified > 0 || conflicts > 0) notifyListeners();
    return SyncReconciliationReport(
      verified: verified, conflicts: conflicts, unknown: unknown);
    } finally {
      _reconciling = false;
    }
  }

  Future<void> init({bool startPeriodic = true}) async {
    _requireCloudMode();
    final generation = DataModeManager().generation;
    final accountId = (await AuthService.getUser())?.id;
    if (accountId == null) throw StateError('云端账号未确认');
    final db = await _db.database;
    await _initScope(db, accountId, generation);
    _periodicTimer?.cancel();
    if (startPeriodic && DataModeManager().isCloud) _startPeriodicSync();
  }

  Future<void> _initScope(Database db, int accountId, int generation) async {
    await _requireQueueScope(db, accountId, generation);
    if (_initialized && _initializedAccountId == accountId &&
        _initializedGeneration == generation) return;
    final device = await ensureDeviceId();
    final count = await _countQueue(db);
    await _requireQueueScope(db, accountId, generation);
    if (_initialized && _initializedAccountId == accountId &&
        _initializedGeneration == generation) return;
    _lastQueueRun = null;
    _lastNetworkUnreachable = false;
    _lastError = null;
    _status = SyncStatusEnum.idle;
    _deviceId = device;
    _pendingCount = count;
    _initialized = true;
    _initializedAccountId = accountId;
    _initializedGeneration = generation;
    notifyListeners();
  }

  /// Mutate the original account's cache and queue in one SQLite transaction.
  /// Never reacquire a database or start a nested transaction inside [action].
  Future<T> writeCache<T>(
      Future<T> Function(Transaction txn, String deviceId) action,
      {int? expectedAccountId, int? expectedGeneration}) async {
    _requireCloudMode();
    final generation = DataModeManager().generation;
    final accountId = (await AuthService.getUser())?.id;
    if ((expectedAccountId != null && expectedAccountId != accountId) ||
        (expectedGeneration != null && expectedGeneration != generation)) {
      throw const HabitCheckinRejected('账号或数据模式已变化，请重新打开编辑器');
    }
    if (accountId == null) throw StateError('云端账号未确认');
    final db = await _db.database;
    await _requireQueueScope(db, accountId, generation);
    final deviceId = await ensureDeviceId();
    await _requireQueueScope(db, accountId, generation);
    var count = 0;
    final result = await db.transaction<T>((txn) async {
      await _requireQueueScope(db, accountId, generation);
      final value = await action(txn, deviceId);
      count = Sqflite.firstIntValue(await txn.rawQuery(
          'SELECT COUNT(*) FROM sync_queue')) ?? 0;
      await _requireQueueScope(db, accountId, generation);
      return value;
    });
    await _requireQueueScope(db, accountId, generation);
    if (!_initialized || _initializedAccountId != accountId ||
        _initializedGeneration != generation) {
      _lastQueueRun = null;
      _lastNetworkUnreachable = false;
      _lastError = null;
      _status = SyncStatusEnum.idle;
      _initialized = true;
      _initializedAccountId = accountId;
      _initializedGeneration = generation;
    }
    _deviceId = deviceId;
    _pendingCount = count;
    notifyListeners();
    DataChangeEvents().publish(DataChangeDomain.workspace);
    return result;
  }

  Future<void> enqueue({
    required String entityType,
    required int entityLocalId,
    int? entityServerId,
    required String operation,
    Map<String, dynamic>? payload,
    bool replaceUnknown = false,
  }) => writeCache<void>((txn, deviceId) => enqueueInTransaction(
    txn, deviceId: deviceId, entityType: entityType,
    entityLocalId: entityLocalId, entityServerId: entityServerId,
    operation: operation, payload: payload, replaceUnknown: replaceUnknown,
  ));

  /// Caller owns the transaction that writes the matching cache entity.
  Future<void> enqueueInTransaction(
    Transaction txn, {
    required String deviceId,
    required String entityType,
    required int entityLocalId,
    int? entityServerId,
    required String operation,
    Map<String, dynamic>? payload,
    bool replaceUnknown = false,
  }) async {
    final now = _now();
    final existing = await txn.query(
      'sync_queue',
      where: 'entity_type = ? AND entity_local_id = ?',
      whereArgs: [entityType, entityLocalId],
      orderBy: 'id DESC',
    );
    final uncertain = existing.where(_queueMayHaveUnconfirmedWrite);
    final preserve = !replaceUnknown && uncertain.isNotEmpty;
    final evidence = preserve ? uncertain.first : null;
    final retryCount = evidence?['retry_count'] ?? 0;
    final lastError = evidence?['last_error'] ?? '';
    final values = <String, Object?>{
      'entity_server_id': entityServerId,
      'operation': operation,
      'payload': payload == null ? null : jsonEncode(payload),
      'retry_count': retryCount,
      'last_error': lastError,
      'updated_at': now,
    };
    if (existing.isNotEmpty && operation != 'create') {
      await txn.update('sync_queue', values,
          where: 'id = ?', whereArgs: [existing.first['id']]);
    } else {
      await txn.insert('sync_queue', {
        'entity_type': entityType,
        'entity_local_id': entityLocalId,
        ...values,
        'created_at': now,
      });
    }

    if (await _hasColumn(txn, entityType, 'sync_status')) {
      await txn.update(
        entityType,
        {
          'sync_status': preserve ? 'conflict' :
              entityType == 'habit_logs' && operation == 'delete'
                  ? 'pending_delete' : 'pending',
          'version': await _currentVersion(txn, entityType, entityLocalId) + 1,
          'last_modified': now,
          'device_id': deviceId,
        },
        where: 'id = ?',
        whereArgs: [entityLocalId],
      );
    }
  }

  Future<bool> manualSync({int? expectedAccountId, int? expectedGeneration}) =>
      _runQueue(limit: 50, pull: true, expectedAccountId: expectedAccountId,
          expectedGeneration: expectedGeneration);

  Future<bool> _doSync() => _runQueue(limit: 50, pull: true);

  /// One execution lock, independent of the account's display state.
  /// A new account can initialize its own display while an old run unwinds,
  /// but cannot start another queue processor until the old one has exited.
  Future<bool> _runQueue({required int limit, required bool pull,
      int? expectedAccountId, int? expectedGeneration}) async {
    if (!DataModeManager().isCloud || _queueRunning || _reconciling) {
      return false;
    }
    _queueRunning = true;
    final generation = expectedGeneration ?? DataModeManager().generation;
    int? accountId = expectedAccountId;
    try {
      accountId ??= (await AuthService.getUser())?.id;
      if (accountId == null || !await _scopeMatches(accountId, generation)) {
        return false;
      }
      final db = await _db.database;
      await _initScope(db, accountId, generation);
      await _requireQueueScope(db, accountId, generation);
      _periodicTimer?.cancel();
      _status = SyncStatusEnum.syncing;
      _lastError = null;
      _lastQueueRun = null;
      _lastNetworkUnreachable = false;
      notifyListeners();

      String? firstFailure;
      var attempted = 0;
      var failed = 0;
      var unknown = 0;
      for (final item in await _orderedQueue(db, limit)) {
        attempted++;
        final failure = await _processQueueItem(db, item, accountId, generation);
        await _requireQueueScope(db, accountId, generation);
        if (failure != null) {
          failed++;
          if (failure.unknown) unknown++;
          firstFailure ??= failure.message;
        }
      }
      final count = await _countQueue(db);
      await _requireQueueScope(db, accountId, generation);
      _pendingCount = count;
      _lastQueueRun = SyncQueueRunEvidence(
          attempted: attempted, failed: failed, unknown: unknown);
      if (attempted > failed) DataChangeEvents().publish(DataChangeDomain.workspace);
      if (firstFailure != null) {
        _status = SyncStatusEnum.error;
        _lastError = '本轮处理 $attempted 项，其中 $failed 项未完成；'
            '剩余 $_pendingCount 项待处理。首项：$firstFailure';
        notifyListeners();
        return false;
      }
      if (pull) {
        // Bounded push must finish all ordinary writes before pulling over them.
        if (count > 0) {
          _status = SyncStatusEnum.idle;
          notifyListeners();
          return false;
        }
        await pullFromServer(expectedAccountId: accountId,
            expectedGeneration: generation);
        await _requireQueueScope(db, accountId, generation);
        var conflicts = 0;
        for (final table in conflictEntityTypes) {
          conflicts += Sqflite.firstIntValue(await db.rawQuery(
              "SELECT COUNT(*) FROM $table WHERE sync_status = 'conflict'")) ?? 0;
        }
        final remaining = await _countQueue(db);
        await _requireQueueScope(db, accountId, generation);
        _pendingCount = remaining;
        if (conflicts > 0) {
          _status = SyncStatusEnum.error;
          _lastError = '仍有 $conflicts 项同步冲突待处理';
          notifyListeners();
          return false;
        }
      }
      _status = SyncStatusEnum.idle;
      notifyListeners();
      return !pull || _pendingCount == 0;
    } catch (e) {
      if (accountId != null && await _scopeMatches(accountId, generation) &&
          _initializedAccountId == accountId &&
          _initializedGeneration == generation) {
        if (e is SocketException) _lastNetworkUnreachable = true;
        _status = SyncStatusEnum.error;
        _lastError = e.toString();
        notifyListeners();
      } else if (_initializedAccountId == accountId &&
          _initializedGeneration == generation) {
        // Clear only the old display; never overwrite a newer scope's state.
        _initialized = false;
        _lastQueueRun = null;
        _lastError = null;
        _lastNetworkUnreachable = false;
        _pendingCount = 0;
        _status = SyncStatusEnum.idle;
        notifyListeners();
      }
      return false;
    } finally {
      _queueRunning = false;
    }
  }

  Future<bool> _scopeMatches(int accountId, int generation) async {
    final user = await AuthService.getUser();
    return DataModeManager().isCloud &&
        DataModeManager().generation == generation && user?.id == accountId;
  }

  Future<int> _countQueue(DatabaseExecutor db) async =>
      Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM sync_queue')) ?? 0;

  Future<void> _requireQueueScope(Database db, int accountId, int generation) async {
    final user = await AuthService.getUser();
    if (!DataModeManager().isCloud ||
        DataModeManager().generation != generation ||
        user?.id != accountId || _db.currentAccountId != accountId || !db.isOpen) {
      throw StateError('同步期间账号或数据模式已变化，旧推送已取消');
    }
  }

  Future<List<Map<String, Object?>>> _orderedQueue(Database db, int limit) async {
    final hierarchy = await _hasColumn(db, 'tasks', 'parent_task_id');
    final dependencyOrder = hierarchy
        ? "CASE WHEN entity_type = 'tasks' AND operation = 'create' "
          "AND EXISTS (SELECT 1 FROM tasks t WHERE "
          "t.id = sync_queue.entity_local_id AND t.parent_task_id IS NOT NULL) "
          "THEN 1 ELSE 0 END ASC, "
        : '';
    return db.rawQuery(
      '''SELECT * FROM sync_queue
         ORDER BY CASE entity_type
           WHEN 'lists' THEN 0 WHEN 'system_tags' THEN 1 WHEN 'tags' THEN 2
           WHEN 'habits' THEN 3 WHEN 'tasks' THEN 4 WHEN 'habit_logs' THEN 5
           ELSE 9 END ASC, ${dependencyOrder}created_at ASC, id ASC LIMIT ?''',
      [limit],
    );
  }

  static const _unconfirmedWrite = '写入已发起，结果尚未确认（禁止自动重发）';

  bool _hasUnconfirmedWrite(String error) =>
      error.startsWith(_unconfirmedWrite);

  bool _queueMayHaveUnconfirmedWrite(Map<String, Object?> row) {
    final error = row['last_error'] as String? ?? '';
    return _hasUnconfirmedWrite(error) ||
        ((row['retry_count'] as int? ?? 0) > 0 &&
            _isAmbiguousSyncError(error));
  }

  /// A legacy failed create is also unsafe to discard: the old client did
  /// not persist its send checkpoint before the request.
  bool habitCreateMayHaveBeenSent(Map<String, Object?> queue) =>
      queue['entity_type'] == 'habit_logs' &&
      queue['operation'] == 'create' &&
      (_hasUnconfirmedWrite(queue['last_error'] as String? ?? '') ||
          (queue['retry_count'] as int? ?? 0) > 0 ||
          (queue['last_error'] as String? ?? '').isNotEmpty);

  /// 返回单项错误供外层汇总；真正冲突必须由用户确认，禁止自动推送。
  bool _isAmbiguousSyncError(String error) {
    final value = error.toLowerCase();
    return value.contains('timeoutexception') ||
        value.contains('timeout') ||
        value.contains('connection reset') ||
        value.contains('connection closed') ||
        value.contains('connection terminated') ||
        value.contains('socketexception') ||
        value.contains('broken pipe') ||
        value.contains('network connection lost');
  }

  Future<({String message, bool unknown})?> _processQueueItem(
    Database db,
    Map<String, Object?> item,
    int accountId,
    int generation,
  ) async {
    await _requireQueueScope(db, accountId, generation);
    final table = item['entity_type'] as String;
    final localId = item['entity_local_id'] as int;
    final operation = item['operation'] as String;
    // Old failed queues may predate the ambiguity guard. Do not replay a
    // timeout/reset write just because the application restarted.
    if (_queueMayHaveUnconfirmedWrite(item) &&
        table != 'habit_logs' &&
        await _hasColumn(db, table, 'sync_status')) {
      await db.update(table, {'sync_status': 'conflict'},
          where: 'id = ?', whereArgs: [localId]);
      return (message: '$table #$localId 的历史 $operation 回执未知，已阻止自动重发',
          unknown: true);
    }
    if (await _hasColumn(db, table, 'sync_status')) {
      final rows = await db.query(table,
          columns: ['sync_status'],
          where: 'id = ?',
          whereArgs: [localId],
          limit: 1);
      if (rows.isNotEmpty && rows.first['sync_status'] == 'conflict') {
        return (message: '$table #$localId 存在待处理的冲突',
            unknown: false);
      }
    }
    // An offline create can be edited without replacing its create queue.
    // Capture the local revision before constructing the request.
    final trackCreateRevision = operation == 'create' &&
        table != 'habit_logs' &&
        await _hasColumn(db, table, 'last_modified');
    final initialRows = trackCreateRevision
        ? await db.query(table, columns: ['last_modified'],
            where: 'id = ?', whereArgs: [localId], limit: 1)
        : const <Map<String, Object?>>[];
    final initialRevision = initialRows.isEmpty
        ? null : initialRows.single['last_modified'];

    // Persist the uncertain outcome immediately before the first actual HTTP
    // dispatch. A process death or closed DB after dispatch cannot erase it.
    var snapshot = item;
    var marked = false;
    var active = true;
    Future<void> beforeSend() async {
      if (!active) throw StateError('同步请求已结束');
      await _requireQueueScope(db, accountId, generation);
      final next = await db.transaction<Map<String, Object?>>((txn) async {
        final current = await txn.query('sync_queue',
            where: 'id = ?', whereArgs: [snapshot['id']], limit: 1);
        if (!active || current.isEmpty ||
            !_sameQueueSnapshot(snapshot, current.single)) {
          throw StateError('同步队列已变化，旧请求未发送');
        }
        if (marked) return snapshot; // same-account 401 retry
        final updated = <String, Object?>{
          'last_error': _unconfirmedWrite,
          'updated_at': _now(),
        };
        await txn.update('sync_queue', updated,
            where: 'id = ?', whereArgs: [snapshot['id']]);
        return {...snapshot, ...updated};
      });
      snapshot = next;
      marked = true;
      if (!active) throw StateError('同步请求已结束');
      await _requireQueueScope(db, accountId, generation);
      if (!active) throw StateError('同步请求已结束');
    }

    try {
      if (debugQueuePush == null) {
        await _requireQueueScope(db, accountId, generation);
        await _syncItem(db, Map<String, dynamic>.from(item), accountId,
            generation, beforeSend);
      } else {
        await debugQueuePush!(db, item);
      }
      active = false;

      // Another user action may have replaced this queue row while the
      // network request was in flight. A successful *old* response must not
      // remove the newer operation or mark its record as already synced.
      final hasStatus = await _hasColumn(db, table, 'sync_status');
      final acknowledged = await db.transaction<bool>((txn) async {
        final current = await txn.query(
          'sync_queue',
          where: 'id = ?', whereArgs: [item['id']], limit: 1,
        );
        if (current.isEmpty ||
            !_sameQueueSnapshot(snapshot, current.single)) return false;
        if (trackCreateRevision && marked) {
          final fresh = await txn.query(table,
              where: 'id = ?', whereArgs: [localId], limit: 1);
          if (fresh.isEmpty) return false;
          final row = fresh.single;
          if (row['last_modified'] != initialRevision) {
            // The create succeeded, but the submitted fields are obsolete.
            // Keep the known remote identity and send only the newer edit.
            final sid = row['server_id'] as int?;
            if (sid == null || sid <= 0) return false;
            await txn.update('sync_queue', {
              'entity_server_id': sid,
              'operation': row['deleted_at'] != null ? 'delete' : 'update',
              'retry_count': 0,
              'last_error': '',
              'updated_at': _now(),
            }, where: 'id = ?', whereArgs: [item['id']]);
            await txn.update(table, {'sync_status': 'pending'},
                where: 'id = ?', whereArgs: [localId]);
            return false;
          }
        }
        final removed = await txn.delete(
          'sync_queue', where: 'id = ?', whereArgs: [item['id']],
        );
        if (removed != 1) return false;
        final newer = await txn.query(
          'sync_queue',
          columns: ['id'],
          where: 'entity_type = ? AND entity_local_id = ?',
          whereArgs: [table, localId],
          limit: 1,
        );
        if (newer.isNotEmpty) return true;

        if (table == 'habit_logs' && operation == 'delete') {
          await txn.delete('habit_logs',
              where: 'id = ?', whereArgs: [localId]);
        } else if (hasStatus) {
          await txn.update(table, {'sync_status': 'synced'},
              where: 'id = ?', whereArgs: [localId]);
        }
        return true;
      });
      return acknowledged
          ? null
          : (message: '$table #$localId 同步期间发生新修改，旧回执未清除新队列',
              unknown: false);
    } catch (e) {
      active = false;
      if (e is SocketException && await _scopeMatches(accountId, generation)) {
        _lastNetworkUnreachable = true;
      }
      final retries = (item['retry_count'] as int? ?? 0) + 1;
      final errorText = e.toString();
      final confirmedRejection =
          (e is TaskCreateException && e.confirmedNotCreated) ||
          (e is TaskUpdateException && e.confirmedNotUpdated);
      final ambiguous = (marked && !confirmedRejection) ||
          e is TimeoutException || _isAmbiguousSyncError(errorText);
      final hasStatus = await _hasColumn(db, table, 'sync_status');
      // A late error from an old request cannot overwrite the retry count,
      // error message or operation of the user's newer queue row.
      final recorded = await db.transaction<bool>((txn) async {
        final current = await txn.query(
          'sync_queue',
          where: 'id = ?', whereArgs: [item['id']], limit: 1,
        );
        if (current.isEmpty ||
            !_sameQueueSnapshot(snapshot, current.single)) {
          if (ambiguous && hasStatus) {
            // The older write may have committed. Block automatic replay of
            // the newer operation until the user confirms remote state.
            await txn.update(table, {'sync_status': 'conflict'},
                where: 'id = ?', whereArgs: [localId]);
          }
          return false;
        }
        await txn.update('sync_queue', {
          'retry_count': retries,
          'last_error': marked && ambiguous
              ? '$_unconfirmedWrite：$errorText' : errorText,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        }, where: 'id = ?', whereArgs: [item['id']]);
        final hierarchyRejected = table == 'tasks' &&
            (item['payload'] as String? ?? '').contains('"hierarchy_') &&
            (confirmedRejection || e is StateError || e is TaskMissingException);
        if ((ambiguous || hierarchyRejected) && table != 'habit_logs' && hasStatus) {
          await txn.update(table, {'sync_status': 'conflict'},
              where: 'id = ?', whereArgs: [localId]);
        }
        return true;
      });
      if (!recorded) {
        return (message: '$table #$localId 旧操作回执已过期，'
            '新操作保持原样；请核对云端状态', unknown: ambiguous);
      }
      if (ambiguous && table != 'habit_logs' && hasStatus) {
        return (message: '$table #$localId 的 $operation 结果未知，请先核对云端记录再处理',
            unknown: true);
      }
      // A definite failure keeps the same queue row, untouched by any
      // read-back or implicit retry; history intents retain their own keys.
      return (message: '$table #$localId: $errorText', unknown: ambiguous);
    }
  }

  /// The entire queued operation is the receipt identity, not just its ID.
  /// In particular, enqueue may replace operation/payload/retry metadata
  /// while a previous HTTP request is still waiting for a response.
  bool _sameQueueSnapshot(
    Map<String, Object?> original, Map<String, Object?> current,
  ) => const [
    'id', 'entity_type', 'entity_local_id', 'entity_server_id',
    'operation', 'payload', 'retry_count', 'last_error',
    'created_at', 'updated_at',
  ].every((key) => original[key] == current[key]);

  Future<void> _syncItem(Database db, Map<String, dynamic> item,
      int accountId, int generation, Future<void> Function() beforeSend) async {
    _requireCloudMode();
    final table = item['entity_type'] as String;
    final op = item['operation'] as String;
    final localId = item['entity_local_id'] as int;
    final serverId = item['entity_server_id'] as int?;
    switch (table) {
      case 'tasks':
        return _pushTask(db, op, localId, serverId, accountId, generation,
            beforeSend, queuePayload: item['payload'] as String?);
      case 'lists':
        return _pushList(db, op, localId, serverId, accountId, beforeSend);
      case 'tags':
        return _pushTag(db, op, localId, serverId, accountId, beforeSend);
      case 'system_tags':
        return _pushSystemTag(db, op, localId, serverId, accountId, beforeSend);
      case 'habits':
        return _pushHabit(db, op, localId, serverId, accountId, beforeSend);
      case 'habit_logs':
        return _pushHabitLog(db, op, localId, serverId, accountId, beforeSend);
      default:
        throw StateError('Unsupported sync entity: $table');
    }
  }

  Future<void> _pushTask(
    Database db,
    String op,
    int localId,
    int? queuedServerId,
    int accountId,
    int generation,
    Future<void> Function() beforeSend, {
    String? queuePayload,
  }) async {
    final group = CloudTaskHierarchyProjection.decodeRootGroup(queuePayload);
    if (group != null) {
      await CloudTaskHierarchyProjection.verifyRootGroup(db, localId, group, deleting: op == 'delete');
      final remote = await TaskApi.getTask(group['root_server_id'] as int,
          expectedAccountId: accountId);
      if (remote.id != group['root_server_id'] || !remote.hasHierarchyRelation ||
          remote.parentTaskId != null || remote.listId != group['source_list_id']) {
        throw StateError('云端父任务整组范围已变化');
      }
    }
    // Child creates reuse the ordinary queue checkpoint.
    if (op == 'delete' && group != null) {
      await TaskApi.deleteTask(group['root_server_id'] as int,
          expectedAccountId: accountId,
          expectedGroupListId: group['source_list_id'] as int,
          expectedChildIds: CloudTaskHierarchyProjection.groupServerIds(group),
          beforeSend: () async {
            await CloudTaskHierarchyProjection.verifyRootGroup(db, localId, group, deleting: true);
            await beforeSend();
          }).timeout(const Duration(seconds: 10));
      return;
    }
    if (op == 'delete') {
      final data = queuePayload == null ? null : jsonDecode(queuePayload);
      final expectedParent = data is Map ? data['hierarchy_delete_parent'] : null;
      if (expectedParent == null) {
        await CloudTaskHierarchyProjection.requireLegacyWriteSafe(db, localId);
      } else {
        if (expectedParent is! int || expectedParent <= 0 ||
            queuedServerId == null || queuedServerId <= 0) {
          throw StateError('子任务删除快照无效');
        }
        final rows = await db.query('tasks', where: 'id = ?', whereArgs: [localId]);
        final parentLocal = data['hierarchy_delete_parent_local'];
        if (rows.length != 1 || rows.single['server_id'] != queuedServerId ||
            rows.single['deleted_at'] == null ||
            rows.single['parent_task_id'] != parentLocal || parentLocal is! int) {
          throw StateError('子任务删除快照已变化');
        }
        await CloudTaskHierarchyIntent.requireUnreserved(db, localId);
        final parentRows = await db.query('tasks', where: 'id = ? AND deleted_at IS NULL',
            whereArgs: [parentLocal]);
        if (parentRows.length != 1 || parentRows.single['server_id'] != expectedParent) {
          throw StateError('父任务身份已变化');
        }
        final remote = await TaskApi.getTask(queuedServerId, expectedAccountId: accountId);
        if (remote.id != queuedServerId || !remote.hasHierarchyRelation ||
            remote.parentTaskId != expectedParent) {
          throw StateError('云端子任务关系已变化，拒绝删除');
        }
      }
      if (queuedServerId != null && queuedServerId > 0) {
        await TaskApi.deleteTask(queuedServerId, expectedAccountId: accountId,
            expectedParentTaskId: expectedParent as int?, beforeSend: beforeSend)
            .timeout(const Duration(seconds: 10));
      }
      return;
    }
    final row = await _row(db, 'tasks', localId);
    final listId = await _serverId(db, 'lists', row['list_id'] as int? ?? 0);
    if (listId <= 0) throw StateError('Task list has not been synced');
    final parentLocalId = row['parent_task_id'] as int?;
    int? parentServerId;
    if (op == 'create') {
      if (parentLocalId == null) {
        await CloudTaskHierarchyProjection.requireRootCreateSafe(db, localId);
      } else {
        final resolved = await CloudTaskHierarchyProjection.resolveParentForCreate(
            db, localId);
        parentServerId = resolved;
        final remoteParent = await TaskApi.getTask(resolved,
            expectedAccountId: accountId);
        if (remoteParent.id != parentServerId ||
            !remoteParent.hasHierarchyRelation ||
            remoteParent.parentTaskId != null || remoteParent.isRepeat ||
            remoteParent.listId != listId) {
          throw StateError('服务端尚未确认父任务或层级协议');
        }
      }
    }
    Future<void> checkCreateBeforeSend() async {
      if (parentLocalId != null) {
        final currentParent = await CloudTaskHierarchyProjection
            .resolveParentForCreate(db, localId);
        if (currentParent != parentServerId) {
          throw StateError('父任务映射已变化，停止旧请求');
        }
      } else {
        await CloudTaskHierarchyProjection.requireRootCreateSafe(db, localId);
      }
      await beforeSend();
    }
    final systemTagId = await _mapSystemTag(db, row['system_tag_id'] as int?);
    final relatedLocalId = row['related_quest_id'] as int?;
    final relatedServerId = relatedLocalId == null
        ? null
        : await _serverId(db, 'tasks', relatedLocalId);
    final tagIds = await _remoteTagIds(db, localId);

    Future<Task> create() => TaskApi.createTask(
          expectedAccountId: accountId, beforeSend: checkCreateBeforeSend,
          listId: listId,
          parentTaskId: parentServerId,
          sortOrder: parentServerId == null ? null : row['sort_order'] as int? ?? 0,
          title: row['title'] as String,
          description: row['description'] as String?,
          priority: row['priority'] as String? ?? 'none',
          dueDate: _parseDate(row['due_date']),
          dueTime: row['due_time'] as String?,
          repeatType: row['repeat_type'] as String? ?? 'none',
          repeatInterval: row['repeat_interval'] as int? ?? 1,
          repeatDays: row['repeat_days'] as String? ?? '',
          reminderAt: _parseDate(row['reminder_at']),
          reminderAdvanceMinutes:
              row['reminder_advance_minutes'] as int? ?? 0,
          tagIds: tagIds,
          systemTagId: systemTagId,
          taskType: row['task_type'] as String? ?? 'daily',
          moodBefore: row['mood_before'] as int? ?? 0,
          moodAfter: row['mood_after'] as int? ?? 0,
          isMilestone: (row['is_milestone'] as int? ?? 0) == 1,
          relatedQuestId: relatedServerId != null && relatedServerId > 0
              ? relatedServerId
              : null,
          obsidianLink: row['obsidian_link'] as String? ?? '',
          outputLevel: row['output_level'] as String? ?? '',
        );

    if (op == 'create') {
      final remote = await create().timeout(const Duration(seconds: 10));
      if (remote.id <= 0) throw const FormatException('任务创建回执身份无效');
      await _requireQueueScope(db, accountId, generation);
      await db.transaction((txn) async {
        await _requireQueueScope(db, accountId, generation);
        final fresh = await txn.query('tasks',
            where: 'id = ?', whereArgs: [localId], limit: 1);
        if (fresh.isEmpty || fresh.single['parent_task_id'] != parentLocalId ||
            (fresh.single['server_id'] != null &&
                fresh.single['server_id'] != remote.id)) {
          throw StateError('任务创建回执已过期');
        }
        if (parentLocalId != null) {
          final confirmed = await CloudTaskHierarchyProjection
              .resolveParentForCreate(txn, localId);
          if (confirmed != remote.parentTaskId) {
            throw StateError('子任务创建回执关系已变化');
          }
        }
        await txn.update('tasks', {'server_id': remote.id},
            where: 'id = ?', whereArgs: [localId]);
        await _requireQueueScope(db, accountId, generation);
      });
      return;
    }

    final sid = queuedServerId ?? row['server_id'] as int?;
    if (sid == null || sid <= 0) throw StateError('Task has no server id');
    int? preservedParent;
    final queuedData = queuePayload == null ? null : jsonDecode(queuePayload);
    final preserveRoot = group != null ||
        (queuedData is Map && queuedData['hierarchy_root'] == true);
    final rank = CloudTaskHierarchyProjection.decodeRankPayload(queuePayload);
    if (preserveRoot && (parentLocalId != null ||
        (group == null && queuedData['list_local_id'] != row['list_id']) ||
        (group != null && (group['target_list_id'] != listId ||
            group['root_server_id'] != sid)))) {
      throw StateError('父任务离线修改快照已变化');
    }
    if (rank != null && (parentLocalId == null ||
        rank.target != row['sort_order'])) {
      throw StateError('子任务排序意图与本地记录不一致');
    }
    if (parentLocalId != null) {
      if (row['server_id'] != sid) throw StateError('子任务身份已变化');
      final confirmedParent = await CloudTaskHierarchyProjection
          .resolveParentForMetadata(db, localId);
      preservedParent = confirmedParent;
      final remote = await TaskApi.getTask(sid, expectedAccountId: accountId);
      if (remote.id != sid || !remote.hasHierarchyRelation ||
          remote.parentTaskId != confirmedParent || remote.listId != listId ||
          (rank != null && remote.sortOrder != rank.expected)) {
        throw StateError('云端父子关系已变化或协议未启用，请核对后重试');
      }
    } else if (group != null) {
      // Source membership was verified above, and is checked again in the
      // same server transaction as the move.
      await CloudTaskHierarchyProjection.verifyRootGroup(db, localId, group, deleting: false);
    } else if (preserveRoot) {
      if (row['server_id'] != sid ||
          !await CloudTaskHierarchyProjection.requireRootMetadataSafe(
              db, localId, row['list_id'] as int, row['repeat_type'] as String? ?? 'none',
              forEdit: false)) {
        throw StateError('父任务范围已变化');
      }
      final remote = await TaskApi.getTask(sid, expectedAccountId: accountId);
      if (!remote.hasHierarchyRelation || remote.id != sid ||
          remote.parentTaskId != null || remote.listId != listId || remote.isRepeat) {
        throw StateError('云端父任务已变化，请刷新核对');
      }
    } else {
      await CloudTaskHierarchyProjection.requireLegacyWriteSafe(db, localId);
    }
    Future<void> checkUpdateBeforeSend() async {
      if (preservedParent != null) {
        final current = await CloudTaskHierarchyProjection
            .resolveParentForMetadata(db, localId);
        final fresh = await _row(db, 'tasks', localId);
        if (current != preservedParent || fresh['server_id'] != sid ||
            fresh['parent_task_id'] != parentLocalId ||
            fresh['last_modified'] != row['last_modified']) {
          throw StateError('子任务身份或内容已变化，停止旧请求');
        }
      } else if (group != null) {
        final fresh = await _row(db, 'tasks', localId);
        if (fresh['last_modified'] != row['last_modified']) {
          throw StateError('父任务内容已变化');
        }
        await CloudTaskHierarchyProjection.verifyRootGroup(db, localId, group, deleting: false);
      } else if (preserveRoot) {
        final fresh = await _row(db, 'tasks', localId);
        if (fresh['server_id'] != sid ||
            fresh['last_modified'] != row['last_modified'] ||
            !await CloudTaskHierarchyProjection.requireRootMetadataSafe(
              db, localId, row['list_id'] as int, row['repeat_type'] as String? ?? 'none',
              forEdit: false)) {
          throw StateError('父任务内容已变化，停止旧请求');
        }
      } else {
        await CloudTaskHierarchyProjection.requireLegacyWriteSafe(db, localId);
      }
      await beforeSend();
    }
    await TaskApi.updateTask(
      expectedAccountId: accountId, beforeSend: checkUpdateBeforeSend,
      taskId: sid,
      preserveParentTaskId: preservedParent,
      preserveRoot: preserveRoot,
      expectedGroupListId: group?['source_list_id'] as int?,
      expectedChildIds: group == null ? null : CloudTaskHierarchyProjection.groupServerIds(group),
      sortOrder: rank?.target,
      expectedSortOrder: rank?.expected,
      listId: listId,
      title: row['title'] as String,
      description: row['description'] as String?,
      priority: row['priority'] as String? ?? 'none',
      dueDate: _parseDate(row['due_date']),
      dueTime: row['due_time'] as String?,
      repeatType: row['repeat_type'] as String? ?? 'none',
      repeatInterval: row['repeat_interval'] as int? ?? 1,
      repeatDays: row['repeat_days'] as String? ?? '',
      reminderAt: _parseDate(row['reminder_at']),
      reminderAdvanceMinutes: row['reminder_advance_minutes'] as int? ?? 0,
      tagIds: tagIds,
      systemTagId: systemTagId,
      taskType: row['task_type'] as String? ?? 'daily',
      moodBefore: row['mood_before'] as int? ?? 0,
      moodAfter: row['mood_after'] as int? ?? 0,
      isMilestone: (row['is_milestone'] as int? ?? 0) == 1,
      relatedQuestId:
          relatedServerId != null && relatedServerId > 0 ? relatedServerId : null,
      obsidianLink: row['obsidian_link'] as String? ?? '',
      outputLevel: row['output_level'] as String? ?? '',
    ).timeout(const Duration(seconds: 10));
  }

  Future<void> _pushList(
    Database db,
    String op,
    int localId,
    int? queuedServerId,
    int accountId,
    Future<void> Function() beforeSend,
  ) async {
    if (op == 'delete') {
      if (queuedServerId != null && queuedServerId > 0) {
        await ApiService.deleteList(queuedServerId, expectedAccountId: accountId, beforeSend: beforeSend)
            .timeout(const Duration(seconds: 10));
      }
      return;
    }
    final row = await _row(db, 'lists', localId);
    if (op == 'create') {
      final remote = await ApiService.createList(
        expectedAccountId: accountId, beforeSend: beforeSend,
        name: row['name'] as String,
        icon: row['icon'] as String? ?? '📋',
        color: row['color'] as String? ?? '#1890ff',
        isInbox: (row['is_inbox'] as int? ?? 0) == 1,
      ).timeout(const Duration(seconds: 10));
      await db.update('lists', {'server_id': remote.id},
          where: 'id = ?', whereArgs: [localId]);
      return;
    }
    final sid = queuedServerId ?? row['server_id'] as int?;
    if (sid == null || sid <= 0) throw StateError('List has no server id');
    await ApiService.updateList(
      expectedAccountId: accountId, beforeSend: beforeSend,
      id: sid,
      name: row['name'] as String?,
      icon: row['icon'] as String?,
      color: row['color'] as String?,
    ).timeout(const Duration(seconds: 10));
  }

  Future<void> _pushTag(
    Database db,
    String op,
    int localId,
    int? queuedServerId,
    int accountId,
    Future<void> Function() beforeSend,
  ) async {
    if (op == 'delete') {
      if (queuedServerId != null && queuedServerId > 0) {
        await ApiService.deleteTag(queuedServerId, expectedAccountId: accountId, beforeSend: beforeSend)
            .timeout(const Duration(seconds: 10));
      }
      return;
    }
    final row = await _row(db, 'tags', localId);
    if (op == 'create') {
      final remote = await ApiService.createTag(
        expectedAccountId: accountId, beforeSend: beforeSend,
        name: row['name'] as String,
        color: row['color'] as String? ?? '#0075de',
      ).timeout(const Duration(seconds: 10));
      await db.update('tags', {'server_id': remote.id},
          where: 'id = ?', whereArgs: [localId]);
      return;
    }
    final sid = queuedServerId ?? row['server_id'] as int?;
    if (sid == null || sid <= 0) throw StateError('Tag has no server id');
    await ApiService.updateTag(
      expectedAccountId: accountId, beforeSend: beforeSend,
      id: sid,
      name: row['name'] as String?,
      color: row['color'] as String?,
    ).timeout(const Duration(seconds: 10));
  }

  Future<void> _pushSystemTag(
    Database db,
    String op,
    int localId,
    int? queuedServerId,
    int accountId,
    Future<void> Function() beforeSend,
  ) async {
    if (op == 'delete') {
      if (queuedServerId != null && queuedServerId > 0) {
        await ApiService.deleteSystemTag(queuedServerId, expectedAccountId: accountId, beforeSend: beforeSend)
            .timeout(const Duration(seconds: 10));
      }
      return;
    }
    final row = await _row(db, 'system_tags', localId);
    final dimensionKey = row['dimension_key'] as String? ?? '';
    if (op == 'create') {
      final remote = await SyncRemoteApi.createSystemTag(
        expectedAccountId: accountId, beforeSend: beforeSend,
        name: row['name'] as String,
        icon: row['icon'] as String? ?? '🏷️',
        color: row['color'] as String? ?? '#1890ff',
        dimensionKey: dimensionKey,
      ).timeout(const Duration(seconds: 10));
      await db.update('system_tags', {'server_id': remote['id']},
          where: 'id = ?', whereArgs: [localId]);
      return;
    }
    final sid = queuedServerId ?? row['server_id'] as int?;
    if (sid == null || sid <= 0) {
      throw StateError('SystemTag has no server id');
    }
    await SyncRemoteApi.updateSystemTag(
      sid,
      expectedAccountId: accountId, beforeSend: beforeSend,
      name: row['name'] as String?,
      icon: row['icon'] as String?,
      color: row['color'] as String?,
      dimensionKey: dimensionKey,
    );
  }

  Future<void> _pushHabit(
    Database db,
    String op,
    int localId,
    int? queuedServerId,
    int accountId,
    Future<void> Function() beforeSend,
  ) async {
    if (op == 'delete') {
      if (queuedServerId != null && queuedServerId > 0) {
        await ApiService.deleteHabit(queuedServerId, expectedAccountId: accountId, beforeSend: beforeSend)
            .timeout(const Duration(seconds: 10));
      }
      return;
    }
    if (op == 'uncheck_today') {
      // Legacy queued day-level cancellations contain no log ID. Replaying
      // tomorrow could delete a different real event. Keep this operation
      // visible as unresolved instead of silently deleting server history.
      throw StateError(
          '旧版按日撤销无法确认原日志，已停止自动重放；请联网核对习惯明细');
    }
    final row = await _row(db, 'habits', localId);
    final systemTagId = await _mapSystemTag(db, row['system_tag_id'] as int?);
    final reminderAt = _jsonMap(row['reminder_at']);
    final scheduleRule = _jsonMap(row['schedule_rule']);
    if (op == 'create') {
      final remote = await ApiService.createHabit(
        expectedAccountId: accountId, beforeSend: beforeSend,
        name: row['name'] as String,
        icon: row['icon'] as String? ?? '✅',
        color: row['color'] as String? ?? '#52c41a',
        frequency: row['frequency'] as String? ?? 'daily',
        scheduleRule: scheduleRule,
        recordType: row['record_type'] as String? ?? 'legacy',
        recordUnit: row['record_unit'] as String? ?? '次',
        recordTimeLabel: row['record_time_label'] as String? ?? '',
        allowMultiplePerDay: (row['allow_multiple_per_day'] as int? ?? 0) == 1,
        goalPeriod: row['goal_period'] as String? ?? 'none',
        goalMetric: row['goal_metric'] as String? ?? 'events',
        goalValue: row['goal_value'] as int? ?? 0,
        targetDays: row['target_days'] as int? ?? 0,
        systemTagId: systemTagId,
        preferredPeriod: row['preferred_period'] as String? ?? '',
        durationMin: row['duration_min'] as int? ?? 0,
        generateTask: (row['generate_task'] as int? ?? 0) == 1,
        showCheckinDialog: (row['show_checkin_dialog'] as int? ?? 0) == 1,
        specificTime: row['specific_time'] as String? ?? '',
        reminderAt: reminderAt,
      ).timeout(const Duration(seconds: 10));
      await db.update('habits', {'server_id': remote['id']},
          where: 'id = ?', whereArgs: [localId]);
      return;
    }
    final sid = queuedServerId ?? row['server_id'] as int?;
    if (sid == null || sid <= 0) throw StateError('Habit has no server id');
    await ApiService.updateHabit(sid, {
      'name': row['name'],
      'icon': row['icon'],
      'color': row['color'],
      'frequency': row['frequency'],
      'schedule_rule': scheduleRule,
      'record_type': row['record_type'],
      'record_unit': row['record_unit'],
      'record_time_label': row['record_time_label'],
      'allow_multiple_per_day': (row['allow_multiple_per_day'] as int? ?? 0) == 1,
      'goal_period': row['goal_period'],
      'goal_metric': row['goal_metric'],
      'goal_value': row['goal_value'],
      'target_days': row['target_days'],
      'system_tag_id': systemTagId,
      'preferred_period': row['preferred_period'],
      'duration_min': row['duration_min'],
      'generate_task': (row['generate_task'] as int? ?? 0) == 1,
      'show_checkin_dialog': (row['show_checkin_dialog'] as int? ?? 0) == 1,
      'specific_time': row['specific_time'],
      'reminder_at': reminderAt,
    }, expectedAccountId: accountId, beforeSend: beforeSend).timeout(const Duration(seconds: 10));
  }

  Future<void> _pushHabitLog(
    Database db,
    String op,
    int localId,
    int? queuedServerId,
    int accountId,
    Future<void> Function() beforeSend,
  ) async {
    if (op != 'create' && op != 'delete') {
      // Unrecognized history intents are not processed operations.
      // Keep the original queue row visible for reconciliation.
      throw StateError('Unsupported habit_log sync operation: $op');
    }
    final row = await _row(db, 'habit_logs', localId);
    if (op == 'delete') {
      final serverLogId = queuedServerId ?? row['server_id'] as int?;
      final habitServerId = await _serverId(db, 'habits', row['habit_id'] as int? ?? 0);
      if (serverLogId == null || serverLogId <= 0 || habitServerId <= 0) {
        throw StateError('习惯日志缺少远端记录或习惯映射，不能确认删除');
      }
      await ApiService.deleteHabitLog(habitServerId, serverLogId, expectedAccountId: accountId)
          .timeout(const Duration(seconds: 10));
      return;
    }
    final habitServerId =
        await _serverId(db, 'habits', row['habit_id'] as int? ?? 0);
    if (habitServerId <= 0) throw StateError('Habit has not been synced');
    final date = row['date'] as String?;
    final occurrenceKey = row['occurrence_key'] as String?;
    final clientKey = row['client_key'] as String?;
    // Legacy rows without a durable key may already have been submitted.
    // Never let the API generate a new key on each background retry.
    if (clientKey == null || clientKey.trim().isEmpty) {
      throw StateError('习惯日志缺少稳定请求标识，请先核对云端记录');
    }
    final result = await ApiService.checkInHabit(
      habitServerId,
      expectedAccountId: accountId,
      beforeSend: beforeSend,
      note: row['note'] as String? ?? '',
      date: date,
      durationMin: row['duration_min'] as int?,
      countValue: row['count_value'] as int?,
      occurredAt: row['occurred_at'] as String?,
      period: row['period'] as String?,
      clientKey: clientKey,
      occurrenceKey: occurrenceKey,
      // A queued off-schedule fact already carries consent for its saved date.
      confirmedOffScheduleDate:
          occurrenceKey == '${HabitOccurrence.offScheduleKeyPrefix}$date' ? date : null,
    ).timeout(const Duration(seconds: 10));
    final log = result['log'];
    final remoteId = log is Map ? log['id'] as int? : result['id'] as int?;
    if (remoteId == null || remoteId <= 0) {
      throw StateError('习惯日志写入回执缺少有效远端 ID，结果未确认');
    }
    await db.update('habit_logs', {'server_id': remoteId},
        where: 'id = ?', whereArgs: [localId]);
  }

  void _startPeriodicSync() {
    _periodicTimer?.cancel();
    _periodicTimer = Timer.periodic(const Duration(minutes: 5), (_) {
      if (DataModeManager().isCloud) _doSync();
    });
  }

  Future<String>? _deviceIdRead;

  /// Reuse the persisted sync device identity without opening Cloud Cache.
  Future<String> ensureDeviceId() => _deviceIdRead ??= _readDeviceId().whenComplete(() {
    _deviceIdRead = null;
  });

  Future<String> _readDeviceId() async {
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getString(_deviceIdKey);
    if (existing != null && existing.isNotEmpty) return existing;
    final host = Platform.localHostname.trim().isEmpty
        ? 'device'
        : Platform.localHostname.trim();
    final random = Random.secure()
        .nextInt(0x7fffffff)
        .toRadixString(16)
        .padLeft(8, '0');
    final created = '${host}_$random';
    if (!await prefs.setString(_deviceIdKey, created)) {
      throw StateError('设备标识持久化失败');
    }
    return created;
  }

  Future<int> _currentVersion(DatabaseExecutor db, String table, int id) async {
    if (!await _hasColumn(db, table, 'version')) return 0;
    final rows = await db.query(
      table,
      columns: ['version'],
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? 0 : (rows.first['version'] as int? ?? 0);
  }

  /// 兼容旧入口。失败记录不能被清除；仅刷新数量。
  Future<void> cleanupFailedItems() async {
    _requireCloudMode();
    final generation = DataModeManager().generation;
    final accountId = (await AuthService.getUser())?.id;
    if (accountId == null) return;
    final db = await _db.database;
    final count = await _countQueue(db);
    await _requireQueueScope(db, accountId, generation);
    _pendingCount = count;
    notifyListeners();
  }

  Future<void> syncBatch({int batchSize = 10, int? expectedAccountId,
      int? expectedGeneration}) async {
    await _runQueue(limit: batchSize, pull: false,
        expectedAccountId: expectedAccountId, expectedGeneration: expectedGeneration);
  }

  /// Legacy retry entry: failed writes are evidence, not a disposable
  /// backoff counter. Clearing retry_count/last_error before verification
  /// would bypass _processQueueItem's ambiguous-outcome replay guard.
  Future<void> retryFailed({int maxRetries = 3}) async {
    if (!DataModeManager().isCloud || _queueRunning || _reconciling) return;
    final generation = DataModeManager().generation;
    final accountId = (await AuthService.getUser())?.id;
    if (accountId == null) return;
    try {
      final db = await _db.database;
      await _initScope(db, accountId, generation);
      await reconcileFailedWrites(expectedAccountId: accountId,
          expectedGeneration: generation);
      await _requireQueueScope(db, accountId, generation);
      final failures = Sqflite.firstIntValue(await db.rawQuery(
          "SELECT COUNT(*) FROM sync_queue WHERE retry_count > 0 OR "
          "(last_error IS NOT NULL AND last_error != '')")) ?? 0;
      final count = await _countQueue(db);
      await _requireQueueScope(db, accountId, generation);
      if (failures > 0) {
        _pendingCount = count;
        _status = SyncStatusEnum.error;
        _lastError = '仍有 $failures 条失败或结果未知的同步记录，'
            '已保留原始回执；请核对冲突，不自动重发。';
        notifyListeners();
        return;
      }
      await _runQueue(limit: 50, pull: false, expectedAccountId: accountId,
          expectedGeneration: generation);
    } catch (error) {
      if (!await _scopeMatches(accountId, generation) ||
          _initializedAccountId != accountId ||
          _initializedGeneration != generation) return;
      _status = SyncStatusEnum.error;
      _lastError = '远端核对未完成，原始失败记录保持不变：$error';
      notifyListeners();
    }
  }

  Future<void> markSynced({
    required String entityType,
    required int entityLocalId,
    int? entityServerId,
  }) async {
    final db = await _db.database;
    await db.update(
      entityType,
      {
        'sync_status': 'synced',
        'last_modified': DateTime.now().toUtc().toIso8601String(),
        if (entityServerId != null) 'server_id': entityServerId,
      },
      where: 'id = ?',
      whereArgs: [entityLocalId],
    );
  }

  Future<ConflictInfo> detectConflict(int recordId, String table) async {
    _requireCloudMode();
    final generation = DataModeManager().generation;
    final accountId = (await AuthService.getUser())?.id;
    if (accountId == null) throw StateError('云端账号未确认');
    final db = await _db.database;
    await _requireQueueScope(db, accountId, generation);
    final rows = await db.query(table, where: 'id = ?', whereArgs: [recordId]);
    if (rows.isEmpty) {
      throw StateError('Local record not found in $table with id=$recordId');
    }
    final local = rows.first;
    final sid = local['server_id'] as int?;
    if (sid == null || sid <= 0 ||
        (local['sync_status'] as String? ?? 'synced') == 'synced') {
      return ConflictInfo.noConflict(local, table, recordId);
    }
    final remote = await _fetchRemote(db, table, sid, local, accountId);
    await _requireQueueScope(db, accountId, generation);
    return remote == null
        ? ConflictInfo.noConflict(local, table, recordId)
        : ConflictInfo(
            local: local,
            remote: remote,
            table: table,
            recordId: recordId,
          );
  }

  Future<bool> resolveConflict(
    int entityLocalId, {
    bool? keepLocal,
    Map<String, dynamic>? serverVersion,
    ConflictStrategy strategy = ConflictStrategy.merge,
    String entityType = 'tasks',
    int? expectedAccountId,
    int? expectedGeneration,
    int? expectedServerId,
  }) async {
    _requireCloudMode();
    if (_queueRunning || _reconciling) return false;
    if (!conflictEntityTypes.contains(entityType)) {
      throw ArgumentError.value(entityType, 'entityType');
    }
    final selected = SyncConflictPolicy.requestedStrategy(
      keepLocal: keepLocal, strategy: strategy);
    if (selected == ConflictStrategy.askUser) {
      throw StateError('Conflict requires explicit user choice');
    }
    _reconciling = true;
    final generation = expectedGeneration ?? DataModeManager().generation;
    try {
      final accountId = expectedAccountId ?? (await AuthService.getUser())?.id;
      if (accountId == null || !await _scopeMatches(accountId, generation)) {
        return false;
      }
      final db = await _db.database;
      await _initScope(db, accountId, generation);
      await _requireQueueScope(db, accountId, generation);
      final rows = await db.query(entityType,
          where: 'id = ?', whereArgs: [entityLocalId], limit: 1);
      if (rows.isEmpty) return false;
      final local = rows.single;
      if (expectedServerId != null && local['server_id'] != expectedServerId) {
        return false;
      }
      if (entityType == 'tasks' &&
          await _hasHierarchyConflict(db, local)) {
        if (selected != ConflictStrategy.remoteWins) return false;
        final resolved = await _recoverHierarchyConflict(db, entityLocalId, accountId, generation);
        if (resolved) {
          _pendingCount = await _countQueue(db);
          notifyListeners();
        }
        return resolved;
      }
      final sid = local['server_id'] as int?;
      if (sid == null || sid <= 0) return false;
      final queued = await db.query('sync_queue',
          where: 'entity_type = ? AND entity_local_id = ?',
          whereArgs: [entityType, entityLocalId], orderBy: 'id DESC');
      final operation = local['deleted_at'] != null ||
              (queued.isNotEmpty && queued.first['operation'] == 'delete')
          ? 'delete' : 'update';
      if (entityType == 'habit_logs' &&
          selected != ConflictStrategy.remoteWins) return false;

      Map<String, dynamic>? remote;
      final requiresReceiptCheck = queued.any(_queueMayHaveUnconfirmedWrite);
      // A user choice cannot erase an ambiguous receipt without fresh
      // evidence from the original account. Do not trust a cached preview.
      if (requiresReceiptCheck || selected != ConflictStrategy.localWins) {
        final raw = requiresReceiptCheck
            ? await _fetchRemote(db, entityType, sid, local, accountId)
            : serverVersion ??
                await _fetchRemote(db, entityType, sid, local, accountId);
        await _requireQueueScope(db, accountId, generation);
        if (raw == null || raw['id'] != sid) return false;
        if (entityType == 'tasks' && raw['parent_task_id'] != null) {
          if (selected != ConflictStrategy.remoteWins) return false;
          final resolved = await _recoverHierarchyConflict(db, entityLocalId, accountId, generation);
          if (resolved) {
            _pendingCount = await _countQueue(db);
            notifyListeners();
          }
          return resolved;
        }
        if (selected != ConflictStrategy.localWins) {
          remote = await _normalizeRemote(db, entityType, raw);
        }
      }
      final device = await ensureDeviceId();
      await _requireQueueScope(db, accountId, generation);
      final resolved = await db.transaction<bool>((txn) async {
        await _requireQueueScope(db, accountId, generation);
        final fresh = await txn.query(entityType,
            where: 'id = ?', whereArgs: [entityLocalId], limit: 1);
        final currentQueue = await txn.query('sync_queue',
            where: 'entity_type = ? AND entity_local_id = ?',
            whereArgs: [entityType, entityLocalId], orderBy: 'id DESC');
        if (fresh.isEmpty || !mapEquals(local, fresh.single) ||
            currentQueue.length != queued.length ||
            List.generate(queued.length, (i) =>
                _sameQueueSnapshot(queued[i], currentQueue[i])).contains(false)) {
          return false;
        }
        if (selected == ConflictStrategy.remoteWins) {
          await _applyRemote(txn, entityType, entityLocalId, remote!);
          await _removeQueue(txn, entityType, entityLocalId);
        } else {
          if (selected == ConflictStrategy.merge) {
            await txn.update(entityType, _merge(entityType, local, remote!),
                where: 'id = ?', whereArgs: [entityLocalId]);
          }
          await enqueueInTransaction(txn, deviceId: device,
              entityType: entityType, entityLocalId: entityLocalId,
              entityServerId: sid, operation: operation, replaceUnknown: true);
        }
        await _requireQueueScope(db, accountId, generation);
        return true;
      });
      if (!resolved) return false;
      final count = await _countQueue(db);
      await _requireQueueScope(db, accountId, generation);
      _pendingCount = count;
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    } finally {
      _reconciling = false;
    }
  }

  Future<bool> _hasHierarchyConflict(DatabaseExecutor db, Map<String, Object?> row) async {
    if (row['parent_task_id'] != null) return true;
    final id = row['id'];
    if ((await db.query('tasks', columns: ['id'],
        where: 'parent_task_id = ? AND deleted_at IS NULL',
        whereArgs: [id], limit: 1)).isNotEmpty) return true;
    if ((await db.query('sync_intents', columns: ['entity_local_id'],
        where: "entity_type = 'tasks' AND entity_local_id = ? AND intent = 'hierarchy'",
        whereArgs: [id], limit: 1)).isNotEmpty) return true;
    final queued = await db.query('sync_queue', columns: ['payload'],
        where: "entity_type = 'tasks' AND entity_local_id = ?", whereArgs: [id]);
    return queued.any((q) {
      final raw = q['payload'] as String?;
      if (raw == null) return false;
      final value = jsonDecode(raw);
      return value is Map && value.keys.any((key) => key.toString().startsWith('hierarchy_'));
    });
  }

  // Explicit "use server version" restores the connected hierarchy, never a
  // single scalar parent field. Preserve unrelated drafts and require an
  // authoritative 404 before interpreting absence as deletion.
  Future<bool> _recoverHierarchyConflict(Database db, int selected,
      int accountId, int generation) async {
    Future<List<Map<String, Object?>>> localTasks(DatabaseExecutor d) =>
        d.query('tasks', orderBy: 'id ASC');
    Future<List<Map<String, Object?>>> queues(DatabaseExecutor d) =>
        d.query('sync_queue', where: "entity_type = 'tasks'", orderBy: 'id ASC');
    Future<List<Map<String, Object?>>> intents(DatabaseExecutor d) =>
        d.query('sync_intents', where: "entity_type = 'tasks'",
            orderBy: 'entity_local_id ASC, intent ASC');
    bool same(List<Map<String, Object?>> a, List<Map<String, Object?>> b) =>
        a.length == b.length && List.generate(a.length, (i) => mapEquals(a[i], b[i])).every((v) => v);
    final before = await localTasks(db);
    final beforeQueue = await queues(db);
    final beforeIntents = await intents(db);
    final byLocal = {for (final row in before) row['id'] as int: row};
    final chosen = byLocal[selected];
    if (chosen == null || (chosen['server_id'] as int? ?? 0) <= 0) return false;
    final affected = <int>{selected};
    for (final queued in beforeQueue.where((q) => q['entity_local_id'] == selected)) {
      final group = CloudTaskHierarchyProjection.decodeRootGroup(queued['payload'] as String?);
      if (group != null) {
        affected.addAll((group['children'] as List).map((c) => (c as Map)['local_id'] as int));
      }
    }
    for (final row in beforeIntents.where((r) => r['entity_local_id'] == selected)) {
      if (row['intent'] != 'hierarchy') return false;
      final value = jsonDecode(row['value'] as String) as Map;
      for (final key in ['expected_local_id', 'target_local_id']) {
        if (value[key] is int) affected.add(value[key] as int);
      }
      if (value['child_local_ids'] is List) {
        affected.addAll((value['child_local_ids'] as List).cast<int>());
      }
    }
    final remote = await TaskApi.getAllTasks(requireComplete: true, expectedAccountId: accountId);
    await _requireQueueScope(db, accountId, generation);
    if (remote.isNotEmpty && !CloudTaskHierarchyProjection.validateSnapshot(remote)) return false;
    final byRemote = {for (final task in remote) task.id: task};
    final byServer = <int, int>{};
    for (final row in before) {
      final sid = row['server_id'];
      if (sid is! int) continue;
      if (byServer.containsKey(sid)) return false;
      byServer[sid] = row['id'] as int;
    }
    final remoteIds = <int>{};
    var changed = true;
    while (changed) {
      final size = affected.length + remoteIds.length;
      for (final id in affected.toList()) {
        final row = byLocal[id];
        if (row == null || (row['server_id'] as int? ?? 0) <= 0) return false;
        remoteIds.add(row['server_id'] as int);
        if (row['parent_task_id'] is int) affected.add(row['parent_task_id'] as int);
      }
      for (final row in before) {
        if (row['deleted_at'] == null && affected.contains(row['parent_task_id'])) {
          affected.add(row['id'] as int);
        }
      }
      for (final task in remote) {
        if (remoteIds.contains(task.id) || remoteIds.contains(task.parentTaskId)) {
          remoteIds.add(task.id);
          if (task.parentTaskId != null) remoteIds.add(task.parentTaskId!);
        }
      }
      for (final sid in remoteIds) {
        final id = byServer[sid];
        if (id != null) affected.add(id);
      }
      changed = size != affected.length + remoteIds.length;
    }
    // A different pending edit is not consent to discard that edit.
    for (final id in affected) {
      if (id != selected && (byLocal[id]!['sync_status'] != 'synced' ||
          beforeQueue.any((r) => r['entity_local_id'] == id) ||
          beforeIntents.any((r) => r['entity_local_id'] == id))) return false;
    }
    final missing = <int>{};
    for (final sid in remoteIds.where((id) => !byRemote.containsKey(id))) {
      try {
        await TaskApi.getTask(sid, expectedAccountId: accountId);
        return false; // changed between list reads; retry, never infer absence
      } on TaskMissingException {
        missing.add(sid);
      }
    }
    await _requireQueueScope(db, accountId, generation);
    final subset = remote.where((t) => remoteIds.contains(t.id)).toList();
    return db.transaction<bool>((txn) async {
      await _requireQueueScope(db, accountId, generation);
      if (!same(before, await localTasks(txn)) ||
          !same(beforeQueue, await queues(txn)) ||
          !same(beforeIntents, await intents(txn))) return false;
      await _removeQueue(txn, 'tasks', selected);
      await txn.delete('sync_intents',
          where: "entity_type = 'tasks' AND entity_local_id = ? AND intent = 'hierarchy'",
          whereArgs: [selected]);
      for (final id in affected) {
        await CloudTaskHierarchyIntent.requireUnreserved(txn, id);
        await txn.update('tasks', {'sync_status': 'synced'},
            where: 'id = ?', whereArgs: [id]);
      }
      for (final sid in missing) {
        final id = byServer[sid];
        if (id == null) continue;
        await txn.update('tasks', {'deleted_at': _now(), 'parent_task_id': null,
          'sync_status': 'synced'}, where: 'id = ?', whereArgs: [id]);
      }
      if (subset.isNotEmpty) {
        await _pullTaskRows(txn, subset, hierarchy: true, conflictRecovery: true);
      }
      await _requireQueueScope(db, accountId, generation);
      return true;
    });
  }

  static const conflictEntityTypes = <String>[
    'tasks', 'lists', 'tags', 'system_tags', 'habits', 'habit_logs',
  ];

  Future<List<Map<String, dynamic>>> getConflicts(String entityType) async {
    _requireCloudMode();
    final generation = DataModeManager().generation;
    final accountId = (await AuthService.getUser())?.id;
    if (accountId == null) throw StateError('云端账号未确认');
    final db = await _db.database;
    await _requireQueueScope(db, accountId, generation);
    final rows = await _readConflicts(db, entityType);
    await _requireQueueScope(db, accountId, generation);
    return rows;
  }

  Future<List<Map<String, dynamic>>> _readConflicts(
      Database db, String entityType) async {
    if (!conflictEntityTypes.contains(entityType)) {
      throw ArgumentError.value(entityType, 'entityType');
    }
    final rows = await db.query(entityType,
        where: 'sync_status = ?', whereArgs: ['conflict']);
    if (entityType != 'tasks') return rows.map(Map<String, dynamic>.from).toList();
    final byId = <int, Map<String, dynamic>>{
      for (final row in rows) row['id'] as int: Map<String, dynamic>.from(row),
    };
    final review = await db.query('sync_intents', columns: ['entity_local_id'],
        where: "entity_type = 'tasks' AND intent = 'hierarchy' AND value LIKE '%\"needs_review\":true%'");
    for (final intent in review) {
      final found = await db.query('tasks', where: 'id = ?',
          whereArgs: [intent['entity_local_id']], limit: 1);
      if (found.isNotEmpty) byId[found.single['id'] as int] = Map<String, dynamic>.from(found.single);
    }
    for (final row in byId.values) {
      row['_hierarchy_conflict'] = await _hasHierarchyConflict(db, row);
    }
    return byId.values.toList();
  }

  Future<List<Map<String, dynamic>>> getAllConflicts({
    int? expectedAccountId, int? expectedGeneration,
  }) async {
    _requireCloudMode();
    final generation = expectedGeneration ?? DataModeManager().generation;
    final accountId = expectedAccountId ?? (await AuthService.getUser())?.id;
    if (accountId == null || !await _scopeMatches(accountId, generation)) {
      throw StateError('云端账号已变化，请重新核对');
    }
    final db = await _db.database;
    final conflicts = <Map<String, dynamic>>[];
    for (final type in conflictEntityTypes) {
      await _requireQueueScope(db, accountId, generation);
      for (final item in await _readConflicts(db, type)) {
        conflicts.add({...item, '_entity_type': type});
      }
    }
    await _requireQueueScope(db, accountId, generation);
    return conflicts;
  }

  /// 只读获取服务端版本，不在界面加载时自动解决冲突。
  Future<Map<String, dynamic>?> fetchConflictRemote(
      String type, Map<String, dynamic> local, {
      int? expectedAccountId, int? expectedGeneration,
  }) async {
    _requireCloudMode();
    if (!conflictEntityTypes.contains(type)) {
      throw ArgumentError.value(type, 'type');
    }
    final sid = local['server_id'] as int?;
    if (sid == null || sid <= 0) return null;
    final generation = expectedGeneration ?? DataModeManager().generation;
    final accountId = expectedAccountId ?? (await AuthService.getUser())?.id;
    if (accountId == null || !await _scopeMatches(accountId, generation)) {
      throw StateError('云端账号已变化，请重新核对');
    }
    final db = await _db.database;
    await _requireQueueScope(db, accountId, generation);
    try {
      final remote = await _fetchRemote(db, type, sid, local, accountId);
      await _requireQueueScope(db, accountId, generation);
      return remote;
    } on TaskMissingException {
      await _requireQueueScope(db, accountId, generation);
      if (type == 'tasks' && local['_hierarchy_conflict'] == true) {
        return {'id': sid, 'title': '服务端已删除', '_deleted': true};
      }
      return null;
    }
  }

  Future<int> getServerId(String entityType, int localId) async {
    final db = await _db.database;
    return _serverId(db, entityType, localId);
  }

  Future<void> pullFromServer({int? expectedAccountId, int? expectedGeneration}) async {
    _requireCloudMode();
    final mode = DataModeManager();
    final generation = expectedGeneration ?? mode.generation;
    final accountId = expectedAccountId ?? (await AuthService.getUser())?.id;
    if (accountId == null || accountId <= 0) {
      throw StateError('云端账号未确认');
    }
    final db = await _db.database;

    Future<void> requireValid() async {
      final user = await AuthService.getUser();
      if (!mode.isCloud || mode.generation != generation ||
          user?.id != accountId || _db.currentAccountId != accountId ||
          !db.isOpen) {
        throw StateError('同步期间账号或数据模式已变化，旧拉取已取消');
      }
    }

    await requireValid();
    await _pullLists(db, accountId, requireValid);
    await requireValid();
    await _pullSystemTags(db, accountId, requireValid);
    await requireValid();
    await _pullTags(db, accountId, requireValid);
    await requireValid();
    await _pullHabits(db, accountId, requireValid);
    await requireValid();
    await _pullTasks(db, accountId, requireValid);
    await requireValid();
    await _pullHabitLogs(db, accountId, requireValid);
    await requireValid();
    // 游标与缓存及 HTTP 请求必须始终使用本轮捕获的同一个账号。
    final changed = await SyncIncrementalPull(accountId: accountId).applyDeleted(
      db, requireValid: requireValid,
    );
    await requireValid();
    if (changed) DataChangeEvents().publish(DataChangeDomain.workspace);
  }

  Future<void> _pullLists(Database db, int accountId,
      Future<void> Function() requireValid) async {
    final items =
        await ApiService.getLists(expectedAccountId: accountId).timeout(const Duration(seconds: 15));
    await requireValid();
    for (final item in items) {
      await _upsert(db, 'lists', item.id, {
        'name': item.name,
        'icon': item.icon,
        'color': item.color,
        'is_inbox': item.isInbox ? 1 : 0,
        'created_at': item.createdAt.toIso8601String(),
        'updated_at': _now(),
        'deleted_at': null,
      });
    }
  }

  Future<void> _pullSystemTags(Database db, int accountId,
      Future<void> Function() requireValid) async {
    final items =
        await ApiService.getSystemTags(expectedAccountId: accountId).timeout(const Duration(seconds: 15));
    await requireValid();
    for (final item in items) {
      final id = item['id'] as int?;
      if (id == null) continue;
      await _upsert(db, 'system_tags', id, {
        'name': item['name'] ?? '',
        'icon': item['icon'] ?? '🏷️',
        'color': item['color'] ?? '#1890ff',
        'dimension_key': item['dimension_key'] ?? '',
        'created_at': _dateString(item['created_at']),
        'updated_at': _dateString(item['updated_at']),
      });
    }
  }

  Future<void> _pullTags(Database db, int accountId,
      Future<void> Function() requireValid) async {
    final items =
        await ApiService.getTags(expectedAccountId: accountId).timeout(const Duration(seconds: 15));
    await requireValid();
    for (final item in items) {
      await _upsert(db, 'tags', item.id, {
        'name': item.name,
        'color': item.color,
        'created_at': item.createdAt.toIso8601String(),
        'updated_at': _now(),
      });
    }
  }

  Future<void> _pullHabits(Database db, int accountId,
      Future<void> Function() requireValid) async {
    final items =
        await ApiService.getHabits(expectedAccountId: accountId).timeout(const Duration(seconds: 15));
    await requireValid();
    for (final item in items) {
      final id = item['id'] as int?;
      if (id == null) continue;
      await _upsert(db, 'habits', id, {
        'name': item['name'] ?? '',
        'icon': item['icon'] ?? '✅',
        'color': item['color'] ?? '#52c41a',
        'frequency': item['frequency'] ?? 'daily',
        'record_type': item['record_type'] ?? 'legacy',
        'record_unit': item['record_unit'] ?? '次',
        'record_time_label': item['record_time_label'] ?? '',
        'allow_multiple_per_day': _boolInt(item['allow_multiple_per_day']),
        'goal_period': item['goal_period'] ?? 'none',
        'goal_metric': item['goal_metric'] ?? 'events',
        'goal_value': item['goal_value'] ?? 0,
        'goal_history': jsonEncode(item['goal_history'] ?? const []),
        'cancelled_occurrence_keys': item['supports_occurrence_cancellation'] == true
            ? jsonEncode(item['cancelled_occurrence_keys'] ?? const []) : null,
        'target_days': item['target_days'] ?? 0,
        'streak_count': item['streak_count'] ?? 0,
        'preferred_period': item['preferred_period'] ?? '',
        'system_tag_id':
            await _localId(db, 'system_tags', item['system_tag_id']),
        'generate_task': _boolInt(item['generate_task']),
        'duration_min': item['duration_min'] ?? 0,
        'show_checkin_dialog': _boolInt(item['show_checkin_dialog']),
        'specific_time': item['specific_time'] ?? '',
        'reminder_at': jsonEncode(item['reminder_at'] ?? {}),
        'schedule_rule': jsonEncode(_jsonMap(item['schedule_rule'])),
        'record_type': item['record_type'] ?? 'legacy',
        'record_unit': item['record_unit'] ?? '次',
        'record_time_label': item['record_time_label'] ?? '',
        'created_at': _dateString(item['created_at']),
        'updated_at': _dateString(item['updated_at']),
        'deleted_at': null,
      });
    }
  }

  Future<void> _pullTasks(Database db, int accountId,
      Future<void> Function() requireValid) async {
    final items =
        await TaskApi.getAllTasks(requireComplete: true, expectedAccountId: accountId).timeout(const Duration(seconds: 15));
    await requireValid();
    final hierarchy = CloudTaskHierarchyProjection.validateSnapshot(items);
    if (hierarchy) {
      // A relation snapshot must commit together with its task identities.
      await db.transaction((txn) async {
        await requireValid();
        await _pullTaskRows(txn, items, hierarchy: true);
        await requireValid();
      });
    } else {
      await CloudTaskHierarchyProjection.requireLegacySnapshotSafe(db);
      await _pullTaskRows(db, items, hierarchy: false);
    }
  }

  Future<void> _pullTaskRows(DatabaseExecutor db, List<Task> items,
      {required bool hierarchy, bool conflictRecovery = false}) async {
    final localIds = <int, int>{};
    final storesProtocol = await _hasColumn(db, 'tasks', 'hierarchy_protocol');
    if (hierarchy && !conflictRecovery) {
      final groups = await db.query('sync_queue', columns: ['id'],
          where: "entity_type = 'tasks' AND payload LIKE '%\"hierarchy_group\"%'", limit: 1);
      if (groups.isNotEmpty) throw StateError('父子任务整组操作尚未确认');
      final pendingDeletes = await db.query('tasks', columns: ['id'],
          where: "sync_status = 'pending_delete'", limit: 1);
      if (pendingDeletes.isNotEmpty) {
        throw StateError('任务删除尚未确认，暂不覆盖层级快照');
      }
    }

    // 第一遍先建立所有 server_id → local id，避免 relatedQuest 前向引用丢失。
    for (final item in items) {
      final listId = await _localId(db, 'lists', item.listId);
      if (listId == null) {
        if (hierarchy) throw StateError('任务清单映射不完整，停止层级拉取');
        continue;
      }
      final localId = await _upsert(db, 'tasks', item.id, {
        'list_id': listId,
        'title': item.title,
        'description': item.description ?? '',
        'due_date': item.dueDate == null ? null : _day(item.dueDate!),
        'due_time': item.dueTime,
        'is_completed': item.isCompleted ? 1 : 0,
        'is_cancelled': item.isCancelled ? 1 : 0,
        'completed_at': item.completedAt?.toUtc().toIso8601String(),
        'priority': item.priority,
        'repeat_type': item.repeatType,
        'repeat_interval': item.repeatInterval,
        'repeat_days': item.repeatDays,
        'reminder_at': item.reminderAt?.toUtc().toIso8601String(),
        'reminder_advance_minutes': item.reminderAdvanceMinutes,
        'system_tag_id': await _localId(db, 'system_tags', item.systemTagId),
        'task_type': item.taskType,
        'mood_before': item.moodBefore,
        'mood_after': item.moodAfter,
        'is_milestone': item.isMilestone ? 1 : 0,
        'related_quest_id': null,
        if (hierarchy) 'sort_order': item.sortOrder,
        if (storesProtocol) 'hierarchy_protocol': hierarchy ? 1 : 0,
        'obsidian_link': item.obsidianLink,
        'output_level': item.outputLevel,
        'created_at': item.createdAt.toIso8601String(),
        'updated_at': _now(),
        'deleted_at': null,
      });
      if (localId != null) localIds[item.id] = localId;
    }

    // 第二遍补任务关系和 tag many-to-many。
    if (hierarchy) {
      await CloudTaskHierarchyProjection.applySnapshot(db, items, localIds,
          conflictRecovery: conflictRecovery);
    }
    for (final item in items) {
      final localId = localIds[item.id];
      if (localId == null) continue;
      final statusRows = await db.query(
        'tasks',
        columns: ['sync_status'],
        where: 'id = ?',
        whereArgs: [localId],
        limit: 1,
      );
      if (statusRows.isNotEmpty &&
          (statusRows.first['sync_status'] as String? ?? 'synced') == 'synced') {
        final related = item.relatedQuestId == null
            ? null
            : (localIds[item.relatedQuestId!] ??
                await _localId(db, 'tasks', item.relatedQuestId));
        await db.update('tasks', {'related_quest_id': related},
            where: 'id = ?', whereArgs: [localId]);
        await db.delete('task_tags', where: 'task_id = ?', whereArgs: [localId]);
        for (final tag in item.tags) {
          final tagId = await _localId(db, 'tags', tag.id);
          if (tagId != null) {
            await db.insert(
              'task_tags',
              {'task_id': localId, 'tag_id': tagId},
              conflictAlgorithm: ConflictAlgorithm.ignore,
            );
          }
        }
      }
    }
  }

  Future<void> _pullHabitLogs(Database db, int accountId,
      Future<void> Function() requireValid) async {
    final habits = await db.query(
      'habits',
      columns: ['id', 'server_id'],
      where: 'server_id IS NOT NULL AND deleted_at IS NULL',
    );
    for (final habit in habits) {
      final localHabitId = habit['id'] as int;
      final remoteHabitId = habit['server_id'] as int;
      await requireValid();
      final response = await ApiService.getHabitLogs(remoteHabitId,
          expectedAccountId: accountId).timeout(const Duration(seconds: 15));
      await requireValid();
      final logs = response['logs'];
      if (logs is! List) continue;
      for (final raw in logs) {
        if (raw is! Map) continue;
        final item = Map<String, dynamic>.from(raw);
        final id = item['id'] as int?;
        if (id == null) continue;
        await _upsert(db, 'habit_logs', id, {
          'habit_id': localHabitId,
          'date': item['date'] ?? '',
          'occurrence_key': item['occurrence_key'],
          'occurred_at': item['occurred_at'],
          'count_value': item['count_value'],
          'period': item['period'] ?? '',
          'duration_min': item['duration_min'] ?? 0,
          'count_value': item['count_value'],
          'occurred_at': item['occurred_at'],
          'client_key': item['client_key'],
          'note': item['note'] ?? '',
          'task_id': await _localId(db, 'tasks', item['task_id']),
          'created_at': _dateString(item['created_at']),
        });
      }
    }
  }

  /// 更新 synced 缓存；pending/conflict 不覆盖；remote-only 插入。
  Future<int?> _upsert(
    DatabaseExecutor db,
    String table,
    int serverId,
    Map<String, Object?> values,
  ) async {
    final rows = await db.query(
      table,
      where: 'server_id = ?',
      whereArgs: [serverId],
      limit: 1,
    );
    // A pending offline log can already exist on the server after an
    // uncertain network result. Match its stable occurrence before INSERT.
    if (table == 'habit_logs' && rows.isEmpty &&
        values['occurrence_key'] != null && values['habit_id'] != null) {
      final match = await db.query('habit_logs',
        where: 'habit_id = ? AND occurrence_key = ?',
        whereArgs: [values['habit_id'], values['occurrence_key']], limit: 1);
      if (match.isNotEmpty) {
        final local = match.first;
        final status = local['sync_status']?.toString() ?? 'synced';
        if (status == 'pending' || status == 'conflict') {
          await db.update('habit_logs', {
            'server_id':serverId, 'sync_status':'conflict',
          }, where:'id = ?',whereArgs:[local['id']]);
          return local['id'] as int;
        }
        await db.update('habit_logs', {...values,'server_id':serverId},
          where:'id = ?',whereArgs:[local['id']]);
        return local['id'] as int;
      }
    }
    if (rows.isNotEmpty) {
      final local = rows.first;
      final taskIntentGuard = table == 'tasks'
          ? " AND NOT EXISTS (SELECT 1 FROM sync_intents i "
              "WHERE i.entity_type = 'tasks' AND i.entity_local_id = tasks.id "
              "AND i.intent = 'completion')"
          : '';
      final status = local['sync_status'] as String? ?? 'synced';
      if (status == 'pending_delete' && table == 'habit_logs') {
        return local['id'] as int;
      }
      if (status == 'pending' || status == 'conflict') {
        if (await _hasColumn(db, table, 'sync_status')) {
          await db.update(
            table,
            {'sync_status': 'conflict'},
            where: 'id = ?$taskIntentGuard',
            whereArgs: [local['id']],
          );
        }
        return local['id'] as int;
      }
      await db.update(
        table,
        {
          ...values,
          'server_id': serverId,
          if (await _hasColumn(db, table, 'sync_status'))
            'sync_status': 'synced',
          if (await _hasColumn(db, table, 'last_modified'))
            'last_modified': _now(),
        },
        where: 'id = ?$taskIntentGuard',
        whereArgs: [local['id']],
      );
      return local['id'] as int;
    }

    return db.insert(table, {
      ...values,
      'server_id': serverId,
      if (await _hasColumn(db, table, 'sync_status')) 'sync_status': 'synced',
      if (await _hasColumn(db, table, 'version')) 'version': 1,
      if (await _hasColumn(db, table, 'last_modified'))
        'last_modified': _now(),
      if (await _hasColumn(db, table, 'device_id')) 'device_id': '',
    });
  }

  Future<Map<String, dynamic>?> _fetchRemote(
    Database db,
    String table,
    int serverId,
    Map<String, Object?> local,
    int accountId,
  ) async {
    switch (table) {
      case 'tasks':
        return _taskMap(await TaskApi.getTask(serverId, expectedAccountId: accountId));
      case 'lists':
        final item =
            _first<TodoList>(await ApiService.getLists(expectedAccountId: accountId), (e) => e.id == serverId);
        return item == null ? null : _listMap(item);
      case 'tags':
        final item =
            _first<Tag>(await ApiService.getTags(expectedAccountId: accountId), (e) => e.id == serverId);
        return item == null ? null : _tagMap(item);
      case 'system_tags':
        return _mapById(await ApiService.getSystemTags(expectedAccountId: accountId), serverId);
      case 'habits':
        return _mapById(await ApiService.getHabits(expectedAccountId: accountId), serverId);
      case 'habit_logs':
        final localHabit = local['habit_id'] as int?;
        if (localHabit == null) return null;
        final remoteHabit = await _serverId(db, 'habits', localHabit);
        if (remoteHabit <= 0) return null;
        final logs = (await ApiService.getHabitLogs(remoteHabit, expectedAccountId: accountId))['logs'];
        if (logs is List) {
          for (final raw in logs) {
            if (raw is Map && raw['id'] == serverId) {
              return Map<String, dynamic>.from(raw);
            }
          }
        }
        return null;
      default:
        return null;
    }
  }

  Future<Map<String, dynamic>> _normalizeRemote(
    Database db,
    String table,
    Map<String, dynamic> remote,
  ) async {
    final result = Map<String, dynamic>.from(
      _pick(remote, _fields[table] ?? const <String>[]),
    );
    if (table == 'tasks') {
      result['list_id'] = await _localId(db, 'lists', remote['list_id']);
      result['system_tag_id'] =
          await _localId(db, 'system_tags', remote['system_tag_id']);
      result['related_quest_id'] =
          await _localId(db, 'tasks', remote['related_quest_id']);
      result['is_completed'] = _boolInt(remote['is_completed']);
      result['is_cancelled'] = _boolInt(remote['is_cancelled']);
      result['is_milestone'] = _boolInt(remote['is_milestone']);
    } else if (table == 'habits') {
      result['system_tag_id'] =
          await _localId(db, 'system_tags', remote['system_tag_id']);
      result['generate_task'] = _boolInt(remote['generate_task']);
      result['show_checkin_dialog'] = _boolInt(remote['show_checkin_dialog']);
      result['allow_multiple_per_day'] = _boolInt(remote['allow_multiple_per_day']);
      result['reminder_at'] = jsonEncode(remote['reminder_at'] ?? {});
      result['schedule_rule'] = jsonEncode(_jsonMap(remote['schedule_rule']));
    } else if (table == 'lists') {
      result['is_inbox'] = _boolInt(remote['is_inbox']);
    } else if (table == 'habit_logs') {
      result['habit_id'] = await _localId(db, 'habits', remote['habit_id']);
      result['task_id'] = await _localId(db, 'tasks', remote['task_id']);
    }
    return result;
  }

  Future<void> _applyRemote(
    DatabaseExecutor db,
    String table,
    int localId,
    Map<String, dynamic> remote,
  ) async {
    await db.update(
      table,
      {
        ...remote,
        if (const ['tasks', 'lists', 'habits'].contains(table))
          'deleted_at': null,
        'sync_status': 'synced',
        'last_modified': _now(),
      },
      where: 'id = ?',
      whereArgs: [localId],
    );
  }

  Map<String, Object?> _merge(
    String table,
    Map<String, Object?> local,
    Map<String, dynamic> remote,
  ) {
    final result = <String, Object?>{};
    for (final field in _fields[table] ?? const <String>[]) {
      final localValue = local[field];
      result[field] = _empty(localValue) ? remote[field] : localValue;
    }
    return result;
  }

  static const _fields = <String, List<String>>{
    'lists': ['name', 'icon', 'color', 'is_inbox'],
    'tags': ['name', 'color'],
    'system_tags': ['name', 'icon', 'color', 'dimension_key'],
    'habits': [
      'name',
      'icon',
      'color',
      'frequency',
      'record_type',
      'record_unit',
      'record_time_label',
      'allow_multiple_per_day', 'goal_period', 'goal_metric', 'goal_value',
      'target_days',
      'streak_count',
      'preferred_period',
      'system_tag_id',
      'generate_task',
      'duration_min',
      'show_checkin_dialog',
      'specific_time',
      'reminder_at',
      'schedule_rule',
      'record_type',
      'record_unit',
      'record_time_label',
    ],
    'tasks': [
      'list_id',
      'title',
      'description',
      'due_date',
      'due_time',
      'is_completed',
      'completed_at',
      'priority',
      'repeat_type',
      'repeat_interval',
      'repeat_days',
      'reminder_at',
      'reminder_advance_minutes',
      'system_tag_id',
      'task_type',
      'mood_before',
      'mood_after',
      'is_milestone',
      'related_quest_id',
      'obsidian_link',
      'output_level',
    ],
    'habit_logs': [
      'habit_id',
      'date',
      'period',
      'duration_min',
      'count_value',
      'occurred_at', 'client_key',
      'note',
      'task_id',
      'occurrence_key',
      'occurred_at',
      'count_value',
    ],
  };

  Future<void> _removeQueue(DatabaseExecutor db, String table, int id) => db.delete(
        'sync_queue',
        where: 'entity_type = ? AND entity_local_id = ?',
        whereArgs: [table, id],
      );

  Future<Map<String, Object?>> _row(Database db, String table, int id) async {
    final rows =
        await db.query(table, where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) throw StateError('$table record not found: $id');
    return rows.first;
  }

  Future<int> _serverId(Database db, String table, int localId) async {
    if (localId <= 0) return 0;
    final rows = await db.query(
      table,
      columns: ['server_id'],
      where: 'id = ?',
      whereArgs: [localId],
      limit: 1,
    );
    return rows.isEmpty ? 0 : (rows.first['server_id'] as int? ?? 0);
  }

  Future<int?> _localId(DatabaseExecutor db, String table, Object? serverId) async {
    final id = serverId is int
        ? serverId
        : int.tryParse(serverId?.toString() ?? '');
    if (id == null || id <= 0) return null;
    final rows = await db.query(
      table,
      columns: ['id'],
      where: 'server_id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first['id'] as int?;
  }

  Future<int?> _mapSystemTag(Database db, int? localId) async {
    if (localId == null) return null;
    final id = await _serverId(db, 'system_tags', localId);
    return id > 0 ? id : null;
  }

  Future<List<int>> _remoteTagIds(Database db, int taskId) async {
    final rows = await db.rawQuery(
      '''SELECT tags.server_id FROM task_tags
         INNER JOIN tags ON tags.id = task_tags.tag_id
         WHERE task_tags.task_id = ? AND tags.server_id IS NOT NULL''',
      [taskId],
    );
    return rows
        .map((e) => e['server_id'] as int?)
        .whereType<int>()
        .where((id) => id > 0)
        .toList();
  }

  Future<bool> _hasColumn(DatabaseExecutor db, String table, String column) async {
    final rows = await db.rawQuery('PRAGMA table_info($table)');
    return rows.any((row) => row['name'] == column);
  }

  void _requireCloudMode() {
    if (!DataModeManager().isCloud) {
      throw StateError(
        'SyncService only supports Cloud Data offline/sync. '
        'Local Data CRUD must not enter sync_queue.',
      );
    }
  }

  DateTime? _parseDate(Object? value) =>
      value == null ? null : DateTime.tryParse(value.toString());

  Map<String, dynamic> _jsonMap(Object? value) {
    if (value is Map<String, dynamic>) return value;
    try {
      final decoded = jsonDecode(value?.toString() ?? '{}');
      return decoded is Map<String, dynamic>
          ? decoded
          : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  String _dateString(Object? value) =>
      value?.toString().isNotEmpty == true ? value.toString() : _now();
  String _now() => DateTime.now().toUtc().toIso8601String();
  String _day(DateTime value) =>
      '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';

  int _boolInt(Object? value) {
    if (value is bool) return value ? 1 : 0;
    if (value is int) return value == 0 ? 0 : 1;
    return 0;
  }

  bool _empty(Object? value) =>
      value == null || (value is String && value.isEmpty);

  Map<String, Object?> _pick(
          Map<String, dynamic> source, List<String> fields) =>
      {
        for (final field in fields)
          if (source.containsKey(field)) field: source[field],
      };

  T? _first<T>(Iterable<T> values, bool Function(T) match) {
    for (final value in values) {
      if (match(value)) return value;
    }
    return null;
  }

  Map<String, dynamic>? _mapById(
      Iterable<Map<String, dynamic>> values, int id) {
    for (final value in values) {
      if (value['id'] == id) return value;
    }
    return null;
  }

  Map<String, dynamic> _taskMap(Task item) => {
        'id': item.id,
        'list_id': item.listId,
        'title': item.title,
        'description': item.description,
        'due_date': item.dueDate == null ? null : _day(item.dueDate!),
        'due_time': item.dueTime,
        'is_completed': item.isCompleted,
        'is_cancelled': item.isCancelled,
        'completed_at': item.completedAt?.toUtc().toIso8601String(),
        'priority': item.priority,
        'repeat_type': item.repeatType,
        'repeat_interval': item.repeatInterval,
        'repeat_days': item.repeatDays,
        'reminder_at': item.reminderAt?.toUtc().toIso8601String(),
        'reminder_advance_minutes': item.reminderAdvanceMinutes,
        'system_tag_id': item.systemTagId,
        'task_type': item.taskType,
        'mood_before': item.moodBefore,
        'mood_after': item.moodAfter,
        'is_milestone': item.isMilestone,
        'related_quest_id': item.relatedQuestId,
        if (item.hasHierarchyRelation) 'parent_task_id': item.parentTaskId,
        'obsidian_link': item.obsidianLink,
        'output_level': item.outputLevel,
      };

  Map<String, dynamic> _listMap(TodoList item) => {
        'id': item.id,
        'name': item.name,
        'icon': item.icon,
        'color': item.color,
        'is_inbox': item.isInbox,
      };

  Map<String, dynamic> _tagMap(Tag item) => {
        'id': item.id,
        'name': item.name,
        'color': item.color,
      };

  void dispose2() {
    _periodicTimer?.cancel();
    _periodicTimer = null;
  }
}
