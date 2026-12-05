import 'package:sqflite/sqflite.dart';

import '../db/local_db.dart';

/// Local Data Mode 下的工作/休息会话仓储。
///
/// 会话数据完全保存在本地 SQLite，不依赖 Slowlight Server。
/// work_sessions schema 由 LocalDb 统一维护。
class LocalSessionRepository {
  final LocalDb _localDb = LocalDb();

  Future<Database> _db() => _localDb.database;

  Future<Map<String, dynamic>> startSession(
    String sessionType, {
    int? taskId,
    int? targetMinutes,
    String device = 'desktop',
    bool requireInactive = false,
  }) async {
    if (!const {'work', 'break', 'long_break'}.contains(sessionType)) {
      throw ArgumentError.value(sessionType, 'sessionType', '不支持的会话类型');
    }
    if (targetMinutes != null && (targetMinutes < 1 || targetMinutes > 180)) {
      throw ArgumentError.value(targetMinutes, 'targetMinutes', '会话目标时长需在 1 到 180 分钟之间');
    }

    final db = await _db();
    final now = DateTime.now().toUtc();
    return db.transaction<Map<String, dynamic>>((txn) async {
      // 与服务端保持一致：启动新会话时自动结束已有活跃会话。
      final active = await txn.query(
        'work_sessions',
        where: 'ended_at IS NULL',
        orderBy: 'started_at DESC',
        limit: 1,
      );
      if (active.isNotEmpty) {
        if (requireInactive) {
          throw StateError('已存在活动专注会话，请先重新核对');
        }
        final row = active.first;
        final durationSec = _activeSeconds(row, now);
        final pausedDurationSec = _finalPausedSeconds(row, now);
        final resolvedSystemTagId = await _resolveSystemTagId(
          txn,
          currentSystemTagId: row['system_tag_id'] as int?,
          taskId: row['task_id'] as int?,
        );
        await txn.update(
          'work_sessions',
          {
            'ended_at': now.toIso8601String(),
            'duration_sec': durationSec,
            'paused_at': null,
            'paused_duration_sec': pausedDurationSec,
            'system_tag_id': resolvedSystemTagId,
          },
          where: 'id = ?',
          whereArgs: [row['id']],
        );
      }

      final id = await txn.insert('work_sessions', {
        'session_type': sessionType,
        'task_id': taskId,
        'target_minutes': targetMinutes ?? 0,
        'started_at': now.toIso8601String(),
        'ended_at': null,
        'duration_sec': 0,
        'paused_at': null,
        'paused_duration_sec': 0,
        'revision': 0,
        'device': device,
        'system_tag_id': null,
        'created_at': now.toIso8601String(),
      });
      return {'message': '会话已开始', 'session': await _getById(txn, id)};
    });
  }

  Future<Map<String, dynamic>> endSession({
    int? systemTagId,
    int? sessionId,
    int? expectedRevision,
    bool naturallyCompleted = false,
  }) async {
    if (expectedRevision != null && sessionId == null) {
      throw StateError('结束会话必须同时指定会话 ID');
    }
    if (naturallyCompleted && (sessionId == null || expectedRevision == null)) {
      throw StateError('自然完成需要已确认的会话 ID 和版本');
    }
    final db = await _db();
    final now = DateTime.now().toUtc();
    return db.transaction<Map<String, dynamic>>((txn) async {
      final active = await txn.query(
        'work_sessions',
        where: sessionId == null ? 'ended_at IS NULL' : 'ended_at IS NULL AND id = ?',
        whereArgs: sessionId == null ? null : [sessionId],
        orderBy: 'started_at DESC',
        limit: 1,
      );
      if (active.isEmpty) {
        throw StateError('没有进行中的会话');
      }

      final row = active.first;
      if (expectedRevision != null &&
          (row['revision'] as int? ?? 0) != expectedRevision) {
        throw StateError('会话版本已变更，请重新核对');
      }
      final endedSessionId = row['id'] as int;
      final durationSec = _activeSeconds(row, now);
      final target = row['target_minutes'] as int? ?? 0;
      final completedNaturally = naturallyCompleted &&
          row['session_type'] == 'work' &&
          target > 0 &&
          durationSec >= target * 60;
      final pausedDurationSec = _finalPausedSeconds(row, now);
      final resolvedSystemTagId = await _resolveSystemTagId(
        txn,
        currentSystemTagId: row['system_tag_id'] as int?,
        taskId: row['task_id'] as int?,
        fallbackSystemTagId: systemTagId,
      );

      await txn.update(
        'work_sessions',
        {
          'ended_at': now.toIso8601String(),
          'duration_sec': durationSec,
          'paused_at': null,
          'paused_duration_sec': pausedDurationSec,
          'system_tag_id': resolvedSystemTagId,
          'naturally_completed': completedNaturally ? 1 : 0,
        },
        where: 'id = ? AND ended_at IS NULL',
        whereArgs: [endedSessionId],
      );
      return {
        'message': '会话已结束',
        'session': await _getById(txn, endedSessionId),
        'duration': durationSec,
        'completed_work_rounds': await _completedWorkRounds(txn),
      };
    });
  }

  // SQLite 事务确保重复点击/重试不会重置暂停时间或重复累计。
  Future<Map<String, dynamic>> pauseSession(int sessionId, int revision) =>
      _transitionSession(sessionId, revision, pause: true);

  Future<Map<String, dynamic>> resumeSession(int sessionId, int revision) =>
      _transitionSession(sessionId, revision, pause: false);

  Future<Map<String, dynamic>> _transitionSession(int sessionId, int revision, {required bool pause}) async {
    final db = await _db();
    final now = DateTime.now().toUtc();
    return db.transaction<Map<String, dynamic>>((txn) async {
      final rows = await txn.query('work_sessions',
          where: 'id = ? AND ended_at IS NULL', whereArgs: [sessionId], limit: 1);
      if (rows.isEmpty) throw StateError('会话不存在或已结束');
      final session = rows.first;
      final rawPausedAt = session['paused_at'] as String?;
      final currentRevision = session['revision'] as int? ?? 0;
      if (currentRevision != revision) {
        if (currentRevision == revision + 1 &&
            ((pause && rawPausedAt != null) || (!pause && rawPausedAt == null))) {
          return {'session': _toJson(session)}; // 一次成功写入的重复请求
        }
        throw StateError('会话状态已由其他操作改变，请刷新');
      }
      if (pause && rawPausedAt == null) {
        await txn.update('work_sessions',
            {'paused_at': now.toIso8601String(), 'revision': revision + 1},
            where: 'id = ? AND ended_at IS NULL AND paused_at IS NULL AND revision = ?',
            whereArgs: [sessionId, revision]);
      } else if (!pause && rawPausedAt != null) {
        final pausedAt = DateTime.parse(rawPausedAt);
        final extraSeconds = _durationSeconds(pausedAt, now);
        await txn.update('work_sessions',
            {
              'paused_at': null,
              'paused_duration_sec': (session['paused_duration_sec'] as int? ?? 0) + extraSeconds,
              'revision': revision + 1,
            },
            where: 'id = ? AND ended_at IS NULL AND paused_at = ? AND revision = ?',
            whereArgs: [sessionId, rawPausedAt, revision]);
      }
      return {'session': await _getById(txn, sessionId)};
    });
  }

  Future<Map<String, dynamic>> getActiveSession() async {
    final db = await _db();
    return db.transaction<Map<String, dynamic>>((txn) async {
    final completed = await _completedWorkRounds(txn);
    final rows = await txn.query(
      'work_sessions',
      where: 'ended_at IS NULL',
      orderBy: 'started_at DESC',
      limit: 1,
    );
    if (rows.isEmpty) {
      return {'active': false, 'config': _defaultConfig(), 'completed_work_rounds': completed};
    }
    return {
      'active': true,
      'session': _toJson(rows.first),
      'config': _defaultConfig(),
      'completed_work_rounds': completed,
    };
    });
  }

  Future<Map<String, dynamic>> getSessionStats({String period = 'week'}) async {
    final db = await _db();
    final rows = await db.query(
      'work_sessions',
      where: 'ended_at IS NOT NULL',
      orderBy: 'started_at ASC',
    );

    final now = DateTime.now();
    DateTime? since;
    switch (period) {
      case 'month':
        since = DateTime(now.year, now.month - 1, now.day, now.hour, now.minute);
        break;
      case 'all':
        since = null;
        break;
      default:
        since = now.subtract(const Duration(days: 7));
    }
    final cutoff = since;

    return _buildStats(
      rows.where((row) {
        if (cutoff == null) return true;
        final started = DateTime.parse(row['started_at'] as String).toLocal();
        return !started.isBefore(cutoff);
      }).toList(),
    );
  }

  Future<Map<String, dynamic>> getTodaySessionStats() async {
    final db = await _db();
    final rows = await db.query(
      'work_sessions',
      where: 'ended_at IS NOT NULL',
      orderBy: 'started_at ASC',
    );
    final now = DateTime.now();
    final todayRows = rows.where((row) {
      final started = DateTime.parse(row['started_at'] as String).toLocal();
      return started.year == now.year &&
          started.month == now.month &&
          started.day == now.day;
    }).toList();
    return _buildStats(todayRows);
  }

  Future<int> _completedWorkRounds(DatabaseExecutor db) async {
    final rows = await db.rawQuery(
      "SELECT COUNT(*) AS total FROM work_sessions "
      "WHERE session_type = 'work' AND naturally_completed = 1 AND ended_at IS NOT NULL",
    );
    return (rows.first['total'] as num?)?.toInt() ?? 0;
  }

  Future<int?> _resolveSystemTagId(
    DatabaseExecutor db, {
    int? currentSystemTagId,
    int? taskId,
    int? fallbackSystemTagId,
  }) async {
    // 与服务端 resolveSessionSystemTag + EndSession 的优先级一致：
    // 会话已有标签 > 关联任务标签 > 本次结束时显式选择。
    if (currentSystemTagId != null) return currentSystemTagId;
    if (taskId != null) {
      final tasks = await db.query(
        'tasks',
        columns: ['system_tag_id'],
        where: 'id = ? AND deleted_at IS NULL',
        whereArgs: [taskId],
        limit: 1,
      );
      if (tasks.isNotEmpty && tasks.first['system_tag_id'] != null) {
        return tasks.first['system_tag_id'] as int?;
      }
    }
    return fallbackSystemTagId;
  }

  int _durationSeconds(DateTime startedAt, DateTime endedAt) =>
      endedAt.difference(startedAt).inSeconds.clamp(0, 1 << 31).toInt();

  int _activeSeconds(Map<String, Object?> row, DateTime now) {
    final startedAt = DateTime.parse(row['started_at'] as String);
    final pausedAtRaw = row['paused_at'] as String?;
    final until = pausedAtRaw == null ? now : DateTime.parse(pausedAtRaw);
    final elapsed = _durationSeconds(startedAt, until);
    return (elapsed - (row['paused_duration_sec'] as int? ?? 0)).clamp(0, 1 << 31).toInt();
  }

  int _finalPausedSeconds(Map<String, Object?> row, DateTime now) {
    final pausedAtRaw = row['paused_at'] as String?;
    return (row['paused_duration_sec'] as int? ?? 0) +
        (pausedAtRaw == null ? 0 : _durationSeconds(DateTime.parse(pausedAtRaw), now));
  }

  Map<String, dynamic> _buildStats(List<Map<String, Object?>> rows) {
    var totalWorkSeconds = 0;
    var totalBreakSeconds = 0;
    var workCount = 0;
    var breakCount = 0;
    final daily = <String, Map<String, dynamic>>{};

    for (final row in rows) {
      final type = row['session_type'] as String? ?? 'work';
      final duration = row['duration_sec'] as int? ?? 0;
      final started = DateTime.parse(row['started_at'] as String).toLocal();
      final date = '${started.year.toString().padLeft(4, '0')}-'
          '${started.month.toString().padLeft(2, '0')}-'
          '${started.day.toString().padLeft(2, '0')}';
      final day = daily.putIfAbsent(
        date,
        () => {
          'date': date,
          'work_seconds': 0,
          'break_seconds': 0,
          'work_count': 0,
          'break_count': 0,
        },
      );

      if (type == 'work') {
        totalWorkSeconds += duration;
        workCount++;
        day['work_seconds'] = (day['work_seconds'] as int) + duration;
        day['work_count'] = (day['work_count'] as int) + 1;
      } else {
        totalBreakSeconds += duration;
        breakCount++;
        day['break_seconds'] = (day['break_seconds'] as int) + duration;
        day['break_count'] = (day['break_count'] as int) + 1;
      }
    }

    return {
      'total_work_seconds': totalWorkSeconds,
      'total_break_seconds': totalBreakSeconds,
      'work_count': workCount,
      'break_count': breakCount,
      'daily': daily.values.toList(),
    };
  }

  Future<Map<String, dynamic>> _getById(DatabaseExecutor db, int id) async {
    final rows = await db.query(
      'work_sessions',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) throw StateError('会话不存在');
    return _toJson(rows.first);
  }

  Map<String, dynamic> _toJson(Map<String, Object?> row) => {
        'id': row['id'],
        'session_type': row['session_type'],
        'task_id': row['task_id'],
        'target_minutes': row['target_minutes'] ?? 0,
        'naturally_completed': (row['naturally_completed'] as int? ?? 0) == 1,
        'started_at': row['started_at'],
        'ended_at': row['ended_at'],
        'duration_seconds': row['duration_sec'] ?? 0,
        'paused_at': row['paused_at'],
        'paused_duration_seconds': row['paused_duration_sec'] ?? 0,
        'revision': row['revision'] ?? 0,
        'device': row['device'] ?? '',
        'system_tag_id': row['system_tag_id'],
        'created_at': row['created_at'],
      };

  Map<String, dynamic> _defaultConfig() => {
        'work_minutes': 25,
        'break_minutes': 5,
        'long_break_minutes': 15,
        'sessions_before_long': 4,
        'lock_screen': false,
      };
}
