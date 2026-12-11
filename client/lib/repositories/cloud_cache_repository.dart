import 'sqlite_list_page.dart';
import '../models/habit_log.dart';
import '../models/list_page.dart';
import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../db/cloud_cache_db.dart';
import '../models/habit_timezone_policy.dart';
import '../models/habit_occurrence.dart';
import '../models/habit_checkin_error.dart';
import '../models/habit_goal_progress.dart';
import '../utils/habit_record_key.dart';
import '../utils/search_sql_like.dart';
import '../models/tag.dart';
import '../models/task.dart';
import '../models/todo_list.dart';
import '../services/auth_service.dart';
import '../services/sync_service.dart';
import '../db/cloud_task_hierarchy_projection.dart';
import '../services/cloud_task_hierarchy_intent.dart';
import 'today_task_query.dart';

/// Cloud Data Mode 的离线缓存访问层。
///
/// SQLite 内部始终使用本地自增 ID / 本地外键；对 Cloud UI 暴露：
/// - 已同步实体：server_id；
/// - 离线新建实体：负数临时 ID（-local_id）。
///
/// 这样不会把 Cloud cache 的内部 ID 泄漏成服务端 ID，也不需要修改领域 DTO。
class CloudCacheRepository {
  final CloudCacheDb _cache = CloudCacheDb();

  Future<Database> get _db => _cache.database;

  Future<List<TodoList>> getLists() async {
    final db = await _db;
    final rows = await db.query(
      'lists',
      where: 'deleted_at IS NULL',
      orderBy: 'sort_order ASC, created_at ASC, id ASC',
    );
    return [for (final row in rows) _listFromRow(row)];
  }

  Future<TodoList> createList({
    required String name,
    String icon = '📁',
    String color = '#1890ff',
    bool isInbox = false,
  }) =>
      SyncService().writeCache<TodoList>((db, deviceId) async {
    final now = _now();
    final localId = await db.insert('lists', {
      'name': name,
      'icon': icon,
      'color': color,
      'is_inbox': isInbox ? 1 : 0,
      'created_at': now,
      'updated_at': now,
      'sync_status': 'pending',
      'last_modified': now,
    });
    await SyncService().enqueueInTransaction(db, deviceId: deviceId,
      entityType: 'lists',
      entityLocalId: localId,
      operation: 'create',
    );
    return _listFromRow(
      (await db.query('lists', where: 'id = ?', whereArgs: [localId])).single,
    );
  });

  Future<TodoList> updateList({
    required int publicId,
    String? name,
    String? icon,
    String? color,
  }) =>
      SyncService().writeCache<TodoList>((db, deviceId) async {
    final row = await _rowByPublicId(db, 'lists', publicId);
    final localId = row['id'] as int;
    final serverId = row['server_id'] as int?;
    final now = _now();
    await db.update(
      'lists',
      {
        if (name != null) 'name': name,
        if (icon != null) 'icon': icon,
        if (color != null) 'color': color,
        'updated_at': now,
        'last_modified': now,
      },
      where: 'id = ?',
      whereArgs: [localId],
    );
    // 尚未创建到服务端时，原 create queue 会在 push 时读取最新 row。
    if (serverId != null) {
      await SyncService().enqueueInTransaction(db, deviceId: deviceId,
        entityType: 'lists',
        entityLocalId: localId,
        entityServerId: serverId,
        operation: 'update',
      );
    }
    return _listFromRow(
      (await db.query('lists', where: 'id = ?', whereArgs: [localId])).single,
    );
  });

  Future<void> deleteList(int publicId, {bool deleteTasks = false}) =>
      SyncService().writeCache<void>((db, deviceId) async {
    final row = await _rowByPublicId(db, 'lists', publicId);
    final localId = row['id'] as int;
    if (row['is_inbox'] == 1) throw StateError('默认收集箱不可删除');
    final groups = await db.query('sync_queue', columns: ['payload'],
        where: "entity_type = 'tasks' AND payload LIKE '%\"hierarchy_group\"%'");
    for (final queued in groups) {
      final group = CloudTaskHierarchyProjection.decodeRootGroup(queued['payload'] as String?);
      if (group != null && (group['source_list_local_id'] == localId ||
          group['target_list_local_id'] == localId)) {
        throw StateError('清单存在待确认的父子任务整组操作');
      }
    }

    // Cloud cache is not authoritative for remote task membership.
    // Even after a local preview, an offline cascade could silently remove
    // records added on another device. Require an online confirmed deletion
    // for nonempty lists; server DELETE without opt-in keeps legacy safety.
    final active = await db.query(
      'tasks',
      columns: ['id'],
      where: 'list_id = ? AND deleted_at IS NULL',
      whereArgs: [localId],
      limit: 1,
    );
    if (active.isNotEmpty) {
      throw StateError(deleteTasks
          ? '云端任务范围无法离线核对，请联网后删除清单与任务'
          : '清单下有任务，删除任务须明确确认');
    }
    final related = await db.query(
      'tasks',
      columns: ['id'],
      where: 'list_id = ?',
      whereArgs: [localId],
    );
    for (final task in related) {
      final queued = await db.query(
        'sync_queue',
        columns: ['id'],
        where: 'entity_type = ? AND entity_local_id = ?',
        whereArgs: ['tasks', task['id']],
        limit: 1,
      );
      if (queued.isNotEmpty) {
        throw StateError('该清单仍有未同步任务，请先同步后再删除');
      }
    }
    final deleted = await db.update(
      'lists',
      {'deleted_at': _now()},
      where: 'id = ? AND deleted_at IS NULL AND is_inbox = 0',
      whereArgs: [localId],
    );
    if (deleted != 1) throw StateError('清单状态已变化，请刷新后重试');
    await SyncService().enqueueInTransaction(db, deviceId: deviceId,
      entityType: 'lists',
      entityLocalId: localId,
      entityServerId: row['server_id'] as int?,
      operation: 'delete',
    );
  });

  Future<ListPage<Task>> getTaskPage(TaskPageQuery query, String scope,
      {ListPageCursor? cursor}) async {
    final db = await _db;
    return db.transaction((tx) async {
      final listId = query.listId == null ? null : await _localId(tx, 'lists', query.listId!);
      return readTaskPage<Task>(tx, query, listId, scope, ListPageSource.cache,
        cursor, (row) => _taskFromRow(tx, row));
    });
  }

  Future<List<Task>> getAllTasks() async {
    final db = await _db;
    final rows = await db.query(
      'tasks',
      where: 'deleted_at IS NULL',
      orderBy: 'created_at DESC',
    );
    return Future.wait(rows.map((row) => _taskFromRow(db, row)));
  }

  Future<List<Task>> getTasks(int listPublicId) async {
    final db = await _db;
    final listLocalId = await _localId(db, 'lists', listPublicId);
    final rows = await db.query(
      'tasks',
      where: 'list_id = ? AND deleted_at IS NULL',
      whereArgs: [listLocalId],
      orderBy: 'created_at DESC',
    );
    return Future.wait(rows.map((row) => _taskFromRow(db, row)));
  }

  Future<List<Task>> getTodayTasks() async {
    final db = await _db;
    final rows = await queryTodayTasks(db, DateTime.now());
    return Future.wait(rows.map((row) => _taskFromRow(db, row)));
  }

  Future<List<Task>> getCompletedTasks() async {
    final all = await getAllTasks();
    return all.where((task) => task.isCompleted).toList(growable: false);
  }

  Future<List<Task>> searchTasks(String query) async {
    final text = query.trim().toLowerCase();
    if (text.isEmpty) return const [];
    final all = await getAllTasks();
    return all
        .where((task) =>
            task.title.toLowerCase().contains(text) ||
            (task.description ?? '').toLowerCase().contains(text))
        .toList(growable: false);
  }

  Future<List<Task>> getTasksForMonth(int year, int month) async {
    final all = await getAllTasks();
    return all.where((task) {
      final due = task.dueDate;
      return due != null && due.year == year && due.month == month;
    }).toList(growable: false);
  }

  Future<Task> createTask({
    required int listId,
    required String title,
    int? parentTaskId,
    int sortOrder = 0,
    String? description,
    String priority = 'none',
    DateTime? dueDate,
    String? dueTime,
    String repeatType = 'none',
    int repeatInterval = 1,
    String repeatDays = '',
    DateTime? reminderAt,
    int reminderAdvanceMinutes = 0,
    List<int>? tagIds,
    int? systemTagId,
    String taskType = 'daily',
    int moodBefore = 0,
    int moodAfter = 0,
    bool isMilestone = false,
    int? relatedQuestId,
    String obsidianLink = '',
    String outputLevel = '',
    int? expectedAccountId,
    int? expectedGeneration,
  }) =>
      SyncService().writeCache<Task>((db, deviceId) async {
    final listLocalId = await _localId(db, 'lists', listId);
    final parentLocalId = parentTaskId == null ? null
        : await _localId(db, 'tasks', parentTaskId);
    if (parentLocalId != null) {
      await CloudTaskHierarchyProjection.validateNewChild(db,
          parentLocalId, listLocalId, repeatType);
    }
    final systemTagLocalId = systemTagId == null
        ? null
        : await _localId(db, 'system_tags', systemTagId);
    final relatedLocalId = relatedQuestId == null
        ? null
        : await _localId(db, 'tasks', relatedQuestId);
    final now = _now();
    final protocol = await db.query('tasks', columns: ['id'],
        where: 'hierarchy_protocol = 1 AND deleted_at IS NULL', limit: 1);
    final localId = await db.insert('tasks', {
      'list_id': listLocalId,
      'parent_task_id': parentLocalId,
      'hierarchy_protocol': parentLocalId != null || protocol.isNotEmpty ? 1 : 0,
      'sort_order': sortOrder,
      'title': title,
      'description': description ?? '',
      'priority': priority,
      'due_date': _dateKey(dueDate),
      'due_time': dueTime,
      'repeat_type': repeatType,
      'repeat_interval': repeatInterval,
      'repeat_days': repeatDays,
      'reminder_at': reminderAt?.toUtc().toIso8601String(),
      'reminder_advance_minutes': reminderAdvanceMinutes,
      'system_tag_id': systemTagLocalId,
      'task_type': taskType,
      'mood_before': moodBefore,
      'mood_after': moodAfter,
      'is_milestone': isMilestone ? 1 : 0,
      'related_quest_id': relatedLocalId,
      'obsidian_link': obsidianLink,
      'output_level': outputLevel,
      'created_at': now,
      'updated_at': now,
      'sync_status': 'pending',
      'last_modified': now,
    });
    await _replaceTaskTags(db, localId, tagIds ?? const []);
    await SyncService().enqueueInTransaction(db, deviceId: deviceId,
      entityType: 'tasks',
      entityLocalId: localId,
      operation: 'create',
    );
    return taskByLocalId(db, localId);
  }, expectedAccountId: expectedAccountId, expectedGeneration: expectedGeneration);

  Future<Task> updateTask({
    required int taskId,
    required int listId,
    required String title,
    int? sortOrder,
    String? description,
    String priority = 'none',
    DateTime? dueDate,
    String? dueTime,
    String repeatType = 'none',
    int repeatInterval = 1,
    String repeatDays = '',
    DateTime? reminderAt,
    int reminderAdvanceMinutes = 0,
    List<int>? tagIds,
    int? systemTagId,
    String taskType = 'daily',
    int moodBefore = 0,
    int moodAfter = 0,
    bool isMilestone = false,
    int? relatedQuestId,
    String obsidianLink = '',
    String outputLevel = '',
  }) =>
      SyncService().writeCache<Task>((db, deviceId) async {
    final row = await _rowByPublicId(db, 'tasks', taskId);
    final localId = row['id'] as int;
    final serverId = row['server_id'] as int?;
    final listLocalId = await _localId(db, 'lists', listId);
    var rootWithChildren = false;
    Map<String, dynamic>? group;
    if (row['parent_task_id'] != null) {
      await CloudTaskHierarchyProjection.requireChildMetadataSafe(
          db, localId, listLocalId, repeatType, forEdit: true);
    } else {
      if (row['list_id'] != listLocalId) {
        group = await CloudTaskHierarchyProjection.captureRootGroup(db, localId, listLocalId);
      }
      if (group != null) {
        if (!const ['', 'none'].contains(repeatType)) {
          throw StateError('含子任务的任务暂不支持重复');
        }
        rootWithChildren = true;
        await db.update('tasks', {'list_id': listLocalId, 'updated_at': _now()},
            where: 'parent_task_id = ? AND deleted_at IS NULL', whereArgs: [localId]);
      } else {
        rootWithChildren = await CloudTaskHierarchyProjection.requireRootMetadataSafe(
            db, localId, listLocalId, repeatType, forEdit: true);
      }
      if (!rootWithChildren) {
        await CloudTaskHierarchyProjection.requireLegacyWriteSafe(db, localId);
      }
      if (sortOrder != null) {
        throw StateError('该排序入口仅支持子任务');
      }
    }
    final systemTagLocalId = systemTagId == null
        ? null
        : await _localId(db, 'system_tags', systemTagId);
    final relatedLocalId = relatedQuestId == null
        ? null
        : await _localId(db, 'tasks', relatedQuestId);
    final rankPayload = row['parent_task_id'] != null && serverId != null
        ? await CloudTaskHierarchyProjection.rankPayloadForEdit(
            db, localId, row['sort_order'] as int? ?? 0, sortOrder)
        : null;
    final now = _now();
    await db.update(
      'tasks',
      {
        'list_id': listLocalId,
        'title': title,
        if (sortOrder != null) 'sort_order': sortOrder,
        'description': description ?? '',
        'priority': priority,
        'due_date': _dateKey(dueDate),
        'due_time': dueTime,
        'repeat_type': repeatType,
        'repeat_interval': repeatInterval,
        'repeat_days': repeatDays,
        'reminder_at': reminderAt?.toUtc().toIso8601String(),
        'reminder_advance_minutes': reminderAdvanceMinutes,
        'system_tag_id': systemTagLocalId,
        'task_type': taskType,
        'mood_before': moodBefore,
        'mood_after': moodAfter,
        'is_milestone': isMilestone ? 1 : 0,
        'related_quest_id': relatedLocalId,
        'obsidian_link': obsidianLink,
        'output_level': outputLevel,
        'updated_at': now,
        'last_modified': now,
      },
      where: 'id = ?',
      whereArgs: [localId],
    );
    if (tagIds != null) await _replaceTaskTags(db, localId, tagIds);
    if (serverId != null) {
      await SyncService().enqueueInTransaction(db, deviceId: deviceId,
        entityType: 'tasks',
        entityLocalId: localId,
        entityServerId: serverId,
        operation: 'update',
        payload: group != null ? {'hierarchy_group': group}
            : rootWithChildren
                ? {'hierarchy_root': true, 'list_local_id': listLocalId}
                : rankPayload,
      );
    }
    return taskByLocalId(db, localId);
  });

  /// A connected UI must not bypass reservations created while offline.
  Future<void> requireTaskWriteUnreserved(int publicId) async {
    final db = await _db;
    final rows = await db.query('tasks', columns: ['id'],
        where: publicId < 0 ? 'id = ?' : 'server_id = ?',
        whereArgs: [publicId < 0 ? -publicId : publicId], limit: 1);
    if (rows.isNotEmpty) {
      await CloudTaskHierarchyIntent.requireUnreserved(db, rows.single['id'] as int);
    }
  }

  Future<void> stageParentRelation(int publicId, int? targetPublicId, int? expectedPublicId) =>
      SyncService().writeCache<void>((db, _) async {
    final row = await _rowByPublicId(db, 'tasks', publicId);
    final current = await _publicForeignId(db, 'tasks', row['parent_task_id'] as int?);
    if (current != expectedPublicId) throw StateError('本地父关系已变化');
    final target = targetPublicId == null ? null : await _localId(db, 'tasks', targetPublicId);
    await CloudTaskHierarchyIntent.stage(db, row['id'] as int, target);
  });

  Future<void> reorderChildren(int parentPublicId, List<int> orderedPublicIds,
      {Map<int, int>? expected}) =>
      SyncService().writeCache<void>((db, _) async {
    final parent = await _localId(db, 'tasks', parentPublicId);
    final ordered = <int>[];
    for (final id in orderedPublicIds) {
      ordered.add(await _localId(db, 'tasks', id));
    }
    if (expected != null) {
      for (final id in orderedPublicIds) {
        final row = await _rowByPublicId(db, 'tasks', id);
        if (row['parent_task_id'] != parent ||
            expected[id] != (row['sort_order'] as int? ?? 0)) {
          throw StateError('本地排序快照已变化');
        }
      }
      if (expected.length != ordered.length) throw StateError('排序范围已变化');
    }
    await CloudTaskHierarchyIntent.stageReorder(db, parent, ordered);
  });

  Future<void> deleteTask(int publicId) =>
      SyncService().writeCache<void>((db, deviceId) async {
    final row = await _rowByPublicId(db, 'tasks', publicId);
    final localId = row['id'] as int;
    final parentLocalId = row['parent_task_id'] as int?;
    Map<String, dynamic>? payload;
    if (parentLocalId == null) {
      final group = await CloudTaskHierarchyProjection.captureRootGroup(db, localId, null);
      if (group == null) {
        await CloudTaskHierarchyProjection.requireLegacyWriteSafe(db, localId);
      } else {
        payload = {'hierarchy_group': group};
        await db.update('tasks', {'parent_task_id': null, 'updated_at': _now()},
            where: 'parent_task_id = ? AND deleted_at IS NULL', whereArgs: [localId]);
      }
    } else {
      await CloudTaskHierarchyProjection.requireChildMetadataSafe(
          db, localId, row['list_id'] as int, row['repeat_type'] as String? ?? 'none',
          forEdit: true);
      final pending = await db.query('sync_intents', columns: ['intent'],
          where: "entity_type = 'tasks' AND entity_local_id = ?",
          whereArgs: [localId], limit: 1);
      if (pending.isNotEmpty) throw StateError('子任务已有待确认操作');
      if (row['server_id'] == null) {
        // requireChildMetadataSafe confirms a single unsent create. Cancel
        // that create instead of uploading a tombstone with no remote ID.
        await db.delete('sync_queue',
            where: "entity_type = 'tasks' AND entity_local_id = ?",
            whereArgs: [localId]);
        await db.update('tasks', {'deleted_at': _now(), 'sync_status': 'synced'},
            where: 'id = ?', whereArgs: [localId]);
        return;
      }
      final parentServerId = await CloudTaskHierarchyProjection
          .resolveParentForMetadata(db, localId);
      payload = {'hierarchy_delete_parent': parentServerId,
        'hierarchy_delete_parent_local': parentLocalId};
    }
    await db.update(
      'tasks',
      {'deleted_at': _now()},
      where: 'id = ?',
      whereArgs: [localId],
    );
    await SyncService().enqueueInTransaction(db, deviceId: deviceId,
      entityType: 'tasks',
      entityLocalId: localId,
      entityServerId: row['server_id'] as int?,
      operation: 'delete',
      payload: payload,
    );
  });

  Future<List<Map<String, dynamic>>> getHabits({
    String? search,
    bool pendingOnly = false,
  }) async {
    final db = await _db;
    return _getHabits(db, search: search, pendingOnly: pendingOnly);
  }

  Future<List<Map<String, dynamic>>> _getHabits(DatabaseExecutor db, {
    int? onlyLocalId,
    String? search,
    bool pendingOnly = false,
  }) async {
    if (pendingOnly && search == null) {
      throw ArgumentError('pendingOnly requires a search term');
    }
    final pattern = search == null ? null : searchSqlLikePattern(search);
    final pendingClause = pendingOnly
        ? """AND (habits.sync_status != 'synced' OR EXISTS (
            SELECT 1 FROM habit_logs p WHERE p.habit_id = habits.id
              AND p.sync_status NOT IN ('synced', 'pending_delete')))"""
        : '';
    final rows = pattern == null
        ? await db.query(
            'habits',
            where: onlyLocalId == null ? 'deleted_at IS NULL' :
                'deleted_at IS NULL AND id = ?',
            whereArgs: onlyLocalId == null ? null : [onlyLocalId],
            orderBy: 'created_at ASC',
          )
        : await db.rawQuery('''
            SELECT habits.*,
              (SELECT l.note FROM habit_logs l
                WHERE l.habit_id = habits.id AND l.sync_status != 'pending_delete'
                  AND LOWER(l.note) LIKE ? ESCAPE '!'
                ORDER BY l.created_at DESC, l.id DESC LIMIT 1) AS search_note,
              (SELECT l.created_at FROM habit_logs l
                WHERE l.habit_id = habits.id AND l.sync_status != 'pending_delete'
                  AND LOWER(l.note) LIKE ? ESCAPE '!'
                ORDER BY l.created_at DESC, l.id DESC LIMIT 1) AS search_note_at
            FROM habits
            WHERE habits.deleted_at IS NULL
              AND (LOWER(habits.name) LIKE ? ESCAPE '!' OR EXISTS (
                SELECT 1 FROM habit_logs l WHERE l.habit_id = habits.id
                  AND l.sync_status != 'pending_delete'
                  AND LOWER(l.note) LIKE ? ESCAPE '!'))
              $pendingClause
            ORDER BY habits.created_at ASC
          ''', [pattern, pattern, pattern, pattern]);
    final user = await AuthService.getUser();
    final result = <Map<String, dynamic>>[];
    for (final row in rows) {
      final publicId = _publicId(row);
      final localId = row['id'] as int;
      final logs = await db.query(
        'habit_logs',
        where: "habit_id = ? AND sync_status != 'pending_delete'",
        whereArgs: [localId],
      );
      final days = logs.map((value) => value['date']?.toString() ?? '').toList();
      final now = DateTime.now();
      final today = _dateKey(now);
      final sevenStart = _dateKey(
        DateTime(now.year, now.month, now.day - 6),
      )!;
      final goalRows = logs.map((e) => Map<String, dynamic>.from(e));
      final goal = HabitGoalProgress.current(Map<String, dynamic>.from(row), goalRows);
      final rule = HabitOccurrence.rule(row['schedule_rule'],
        legacyFrequency:row['frequency']?.toString() ?? 'daily');
      final cancelledKeys = _jsonList(row['cancelled_occurrence_keys'])
          .map((key) => key.toString()).toSet();
      final cancelledDays = cancelledKeys.where((key) => key.startsWith('day:'))
          .map((key) => key.substring(4)).toList();
      var currentCancelled = cancelledKeys.contains('day:$today');
      bool? canCheckIn;
      String? offScheduleDate;
      int count = 0, target = 0;
      if (rule != null) {
        try {
          final occurrence = HabitOccurrence.calculate(rule, DateTime.now(),
            requestKey:'event:probe-availability');
          currentCancelled = currentCancelled || cancelledKeys.contains(occurrence.key);
          if (occurrence.periodStart != null) {
            count = logs.where((log) {
              final d=log['date']?.toString() ?? '';
              return d.compareTo(occurrence.periodStart!) >= 0 &&
                d.compareTo(occurrence.periodEnd!) < 0;
            }).length;
            target=occurrence.target;
            // Achieving a target must not block independent later facts.
            canCheckIn=occurrence.sameDayMultiple || !days.contains(today);
          } else if (occurrence.singleRecordDay) {
            canCheckIn = !days.contains(today);
          } else {
            canCheckIn = !logs.any((log)=>log['occurrence_key']==occurrence.key);
          }
        } on HabitOffScheduleConfirmation catch (error) {
          canCheckIn = false;
          if (!days.contains(today)) offScheduleDate = error.date;
        } catch (_) { canCheckIn=false; }
      }
      result.add({
        'id': publicId,
        'user_id': user?.id ?? 0,
        'name': row['name'] ?? '',
        if (pattern != null) 'search_note': row['search_note'] ?? '',
        if (pattern != null) 'search_note_at': row['search_note_at'],
        'icon': row['icon'] ?? '✅',
        'color': row['color'] ?? '#52c41a',
        'frequency': row['frequency'] ?? 'daily',
        'schedule_rule': _jsonMap(row['schedule_rule']),
        'record_type': row['record_type'] ?? 'legacy',
        'record_unit': row['record_unit'] ?? '次',
        'record_time_label': row['record_time_label'] ?? '',
        'allow_multiple_per_day': (row['allow_multiple_per_day'] as int? ?? 0) == 1,
        'goal_period': row['goal_period'] ?? 'none',
        'goal_metric': row['goal_metric'] ?? 'events',
        'goal_value': row['goal_value'] ?? 0,
        'goal_history': _jsonList(row['goal_history']),
        'goal_progress': goal,
        'goal_met': HabitGoalProgress.met(Map<String, dynamic>.from(row), goal),
        'target_days': row['target_days'] ?? 0,
        'streak_count': row['streak_count'] ?? 0,
        'preferred_period': row['preferred_period'] ?? '',
        'system_tag_id': await _publicForeignId(
          db,
          'system_tags',
          row['system_tag_id'] as int?,
        ),
        'generate_task': (row['generate_task'] as int? ?? 0) == 1,
        'show_checkin_dialog':
            (row['show_checkin_dialog'] as int? ?? 0) == 1,
        'duration_min': row['duration_min'] ?? 0,
        'specific_time': row['specific_time'] ?? '',
        'reminder_at': _jsonMap(row['reminder_at']),
        'checked_today': days.contains(today),
        'supports_occurrence_cancellation': row['cancelled_occurrence_keys'] != null,
        'current_slot_cancelled':currentCancelled,
        'cancelled_days':cancelledDays,
        'cancelled_occurrence_keys':cancelledKeys.toList(),
        if (currentCancelled || canCheckIn != null) 'can_check_in': !currentCancelled && (canCheckIn ?? false),
        if (offScheduleDate != null) 'off_schedule_date': offScheduleDate,
        'period_count':count,
        'period_target':target,
        'checked_days': days.where((day) => day.compareTo(sevenStart) >= 0 &&
            day.compareTo(today!) <= 0).toSet().toList(),
        'created_at': row['created_at'],
      });
    }
    return result;
  }

  Future<Map<String, dynamic>> createHabit({
    required String name,
    String icon = '✅',
    String color = '#52c41a',
    String frequency = 'daily',
    Map<String, dynamic>? scheduleRule,
    String recordType = 'check',
    String recordUnit = '次',
    String recordTimeLabel = '',
    bool allowMultiplePerDay = false,
    String goalPeriod = 'none',
    String goalMetric = 'events',
    int goalValue = 0,
    int targetDays = 0,
    int? systemTagId,
    String preferredPeriod = '',
    int durationMin = 0,
    bool generateTask = false,
    bool showCheckinDialog = false,
    String specificTime = '',
    Map<String, dynamic>? reminderAt,
    int? expectedAccountId,
    int? expectedGeneration,
  }) =>
      SyncService().writeCache<Map<String, dynamic>>((db, deviceId) async {
    final systemTagLocalId = systemTagId == null
        ? null
        : await _localId(db, 'system_tags', systemTagId);
    final now = _now();
    final localId = await db.insert('habits', {
      'name': name,
      'icon': icon,
      'color': color,
      'frequency': frequency,
      'schedule_rule': jsonEncode(scheduleRule ?? const <String, dynamic>{}),
      'record_type': recordType,
      'record_unit': recordUnit,
      'record_time_label': recordTimeLabel,
      'allow_multiple_per_day': allowMultiplePerDay ? 1 : 0,
      'goal_period': goalPeriod,
      'goal_metric': goalMetric,
      'goal_value': goalValue,
      'target_days': targetDays,
      'system_tag_id': systemTagLocalId,
      'preferred_period': preferredPeriod,
      'duration_min': durationMin,
      'generate_task': generateTask ? 1 : 0,
      'show_checkin_dialog': showCheckinDialog ? 1 : 0,
      'specific_time': specificTime,
      'reminder_at': jsonEncode(reminderAt ?? const {}),
      'created_at': now,
      'updated_at': now,
      'sync_status': 'pending',
      'last_modified': now,
    });
    await SyncService().enqueueInTransaction(db, deviceId: deviceId,
      entityType: 'habits',
      entityLocalId: localId,
      operation: 'create',
    );
    return (await _getHabits(db, onlyLocalId: localId)).single;
  }, expectedAccountId: expectedAccountId, expectedGeneration: expectedGeneration);

  Future<void> updateHabit(int publicId, Map<String, dynamic> data,
      {int? expectedAccountId, int? expectedGeneration}) =>
      SyncService().writeCache<void>((db, deviceId) async {
    final row = await _rowByPublicId(db, 'habits', publicId);
    final localId = row['id'] as int;
    final serverId = row['server_id'] as int?;
    final updates = Map<String, dynamic>.from(data);
    const contract = ['goal_period', 'goal_metric', 'goal_value',
      'record_type', 'record_unit', 'schedule_rule'];
    final changed = contract.any((field) {
      if (!updates.containsKey(field)) return false;
      if (field == 'schedule_rule') {
        return _stableRule(row[field]) != _stableRule(updates[field]);
      }
      return row[field] != updates[field];
    });
    if (changed) {
      // Server appends the authoritative revision inside the same update
      // transaction. A disconnected edit has no trustworthy version time,
      // so never accept a change that could rewrite earlier goal evidence.
      throw const HabitGoalVersionRequiresOnline();
    }
    if (updates.containsKey('system_tag_id')) {
      final publicTagId = updates['system_tag_id'] as int?;
      updates['system_tag_id'] = publicTagId == null
          ? null
          : await _localId(db, 'system_tags', publicTagId);
    }
    for (final key in ['allow_multiple_per_day', 'generate_task', 'show_checkin_dialog']) {
      if (updates[key] is bool) updates[key] = updates[key] == true ? 1 : 0;
    }
    if (updates.containsKey('schedule_rule')) {
      updates['schedule_rule'] = jsonEncode(updates['schedule_rule'] ?? const {});
    }
    if (updates.containsKey('reminder_at')) {
      updates['reminder_at'] = jsonEncode(updates['reminder_at'] ?? const {});
    }
    updates['updated_at'] = _now();
    updates['last_modified'] = _now();
    await db.update('habits', updates, where: 'id = ?', whereArgs: [localId]);
    if (serverId != null) {
      await SyncService().enqueueInTransaction(db, deviceId: deviceId,
        entityType: 'habits',
        entityLocalId: localId,
        entityServerId: serverId,
        operation: 'update',
      );
    }
  }, expectedAccountId: expectedAccountId, expectedGeneration: expectedGeneration);

  Future<Map<String, dynamic>> checkInHabit(
    int publicId, {
    String note = '',
    String? date,
    int? durationMin,
    String? period,
    String? occurrenceKey,
    String? confirmedOffScheduleDate,
    int? countValue,
    String? occurredAt,
    String? clientKey,
    int? expectedAccountId,
    int? expectedGeneration,
  }) =>
      SyncService().writeCache<Map<String, dynamic>>((db, deviceId) async {
    HabitLog.validateDate(date);
    // Cached writes build both calendar dates and V3 occurrence keys on
    // the device. Only allow them when its calendar matches this account's
    // authoritative server timezone; online writes remain server-owned.
    final account = await AuthService.getUser();
    HabitTimezonePolicy.requireCompatibleDeviceCalendar(
      account?.timezone, recordDate: date,
    );
    final habit = await _rowByPublicId(db, 'habits', publicId);
    final hid = habit['id'] as int;
    final now = DateTime.now();
    final day = date ?? _dateKey(now)!;
    final rule = HabitOccurrence.rule(habit['schedule_rule'],
      legacyFrequency:habit['frequency']?.toString() ?? 'daily');
    if (date != null && DateTime.tryParse(date)?.isAfter(DateTime(now.year,now.month,now.day)) == true) {
      throw const HabitCheckinRejected('不能记录未来日期');
    }
    if (rule != null && date != null) {
      final created = DateTime.tryParse(habit['created_at']?.toString() ?? '')?.toLocal();
      if (created != null && day.compareTo(_dateKey(created)!) < 0) {
        throw const HabitCheckinRejected('打卡日期早于习惯创建日期');
      }
    }
    final event = rule == null ? null : HabitOccurrence.calculate(
      rule, now, date: day, requestKey: occurrenceKey,
      confirmedOffScheduleDate: confirmedOffScheduleDate);
    final effectiveKey = clientKey ?? createHabitRecordKey();
    final replay = await db.query('habit_logs', where: 'client_key = ?',
        whereArgs: [effectiveKey], limit: 1);
    if (replay.isNotEmpty) return <String,dynamic>{
        'log': await _habitLogMap(db, replay.first), 'already_checked': true};
    final byDay = event == null || event.singleRecordDay;
    final existing=await db.query('habit_logs',
      where: byDay ? 'habit_id = ? AND date = ? AND ? = 0' : 'habit_id = ? AND occurrence_key = ?',
      whereArgs: byDay ? [hid, day, event == null ? habit['allow_multiple_per_day'] ?? 0 : 0] : [hid, event!.key], limit: 1);
    if (existing.isNotEmpty) return <String,dynamic>{
      'log':await _habitLogMap(db, existing.first),'already_checked':true};
    final stamp=_now();
    final at=date==null?now:DateTime(DateTime.parse(day).year,DateTime.parse(day).month,DateTime.parse(day).day,12);
    final id=await db.insert('habit_logs',{
      'habit_id':hid,'date':day,'occurrence_key':event?.key,
      'client_key':effectiveKey,
      'occurred_at':(occurredAt ?? at.toUtc().toIso8601String()),
      'count_value':countValue,
      'period':period ?? '', 'duration_min':durationMin ?? 0,
      'note':note,'created_at':stamp,'sync_status':'pending','last_modified':stamp,
    });
    await SyncService().enqueueInTransaction(db, deviceId: deviceId, entityType:'habit_logs',
      entityLocalId:id,operation:'create');
    final row=(await db.query('habit_logs',where:'id = ?',whereArgs:[id])).single;
    return {'log':await _habitLogMap(db,row),'checked':true};
  }, expectedAccountId: expectedAccountId, expectedGeneration: expectedGeneration);

  Future<void> deleteHabitLog(int publicHabitId, int publicLogId, {
    int? expectedAccountId, int? expectedGeneration,
  }) =>
      SyncService().writeCache<void>((db, deviceId) =>
          _deleteHabitLog(db, deviceId, publicHabitId, publicLogId),
          expectedAccountId: expectedAccountId, expectedGeneration: expectedGeneration);

  Future<void> _deleteHabitLog(Transaction db, String deviceId,
      int publicHabitId, int publicLogId) async {
    final habitId = await _localId(db, 'habits', publicHabitId);
    final logId = await _localId(db, 'habit_logs', publicLogId);
    final rows = await db.query('habit_logs',
        where: 'id = ? AND habit_id = ?', whereArgs: [logId, habitId], limit: 1);
    if (rows.isEmpty) throw StateError('记录不属于此习惯');
    final row = rows.first;
    final serverId = row['server_id'] as int?;
    // The create checkpoint is written under the same SQLite lock before
    // HTTP dispatch. A cancellation either wins before that checkpoint, or
    // retains the original client key and queue until the outcome is known.
    final creates = await db.query('sync_queue',
        where: 'entity_type = ? AND entity_local_id = ? AND operation = ?',
        whereArgs: ['habit_logs', logId, 'create']);
    if (creates.any(SyncService().habitCreateMayHaveBeenSent)) {
      throw StateError('打卡提交结果尚未确认，请先同步确认原记录后再撤销');
    }
    if (serverId == null) {
      await db.delete('sync_queue', where: 'entity_type = ? AND entity_local_id = ?',
          whereArgs: ['habit_logs', logId]);
      await db.delete('habit_logs', where: 'id = ?', whereArgs: [logId]);
      return;
    }
    await db.update('habit_logs', {'sync_status': 'pending_delete'},
        where: 'id = ?', whereArgs: [logId]);
    await SyncService().enqueueInTransaction(db, deviceId: deviceId, entityType:'habit_logs',entityLocalId:logId,
        entityServerId:serverId,operation:'delete');
  }

  Future<ListPage<HabitLog>> getHabitLogPage(int publicId, HabitPageQuery query,
      String scope, {ListPageCursor? cursor}) async {
    final db = await _db;
    return db.transaction((tx) async {
      final habit = await _rowByPublicId(tx, 'habits', publicId);
      if (habit['deleted_at'] != null) throw StateError('习惯不存在');
      return readHabitPage<HabitLog>(tx, habit['id'] as int, query, scope, ListPageSource.cache,
        cursor, (row) async => HabitLog.parseHistory([await _habitLogMap(tx, row)]).single);
    });
  }

  Future<Map<String, dynamic>> getHabitLogs(int publicId, {String? month}) async {
    HabitLog.validateMonth(month);
    final db = await _db;
    final habitLocalId = await _localId(db, 'habits', publicId);
    final rows = await db.query(
      'habit_logs',
      where: month == null ? "habit_id = ? AND sync_status != 'pending_delete'" : "habit_id = ? AND date LIKE ? AND sync_status != 'pending_delete'",
      whereArgs: month == null ? [habitLocalId] : [habitLocalId, '$month%'],
      orderBy: 'date DESC, created_at DESC, id DESC',
    );
    final logs = <Map<String, dynamic>>[];
    for (final row in rows) {
      logs.add(await _habitLogMap(db, row));
    }
    return {'logs': logs};
  }

  Future<void> deleteHabit(int publicId) =>
      SyncService().writeCache<void>((db, deviceId) async {
    final row = await _rowByPublicId(db, 'habits', publicId);
    final localId = row['id'] as int;
    await db.update('habits', {'deleted_at': _now()},
        where: 'id = ?', whereArgs: [localId]);
    await SyncService().enqueueInTransaction(db, deviceId: deviceId,
      entityType: 'habits',
      entityLocalId: localId,
      entityServerId: row['server_id'] as int?,
      operation: 'delete',
    );
  });

  /// Offline cancellation must identify an exact persisted log. A
  /// day-level "uncheck_today" queue item can delete the wrong record when
  /// the device reconnects after midnight or in a different timezone.
  Future<Map<String, dynamic>> uncheckInHabit(int publicId) =>
      SyncService().writeCache<Map<String, dynamic>>((db, deviceId) async {
    final account = await AuthService.getUser();
    HabitTimezonePolicy.requireCompatibleDeviceCalendar(account?.timezone);
    final habitRow = await _rowByPublicId(db, 'habits', publicId);
    final habitLocalId = habitRow['id'] as int;
    final day = _dateKey(DateTime.now())!;
    final rows = await db.query(
      'habit_logs',
      where: "habit_id = ? AND date = ? AND sync_status != 'pending_delete'",
      whereArgs: [habitLocalId, day],
      orderBy: 'created_at DESC, id DESC',
      limit: 2,
    );
    if (rows.isEmpty) throw StateError('今天没有可撤销的已确认记录');
    if (rows.length != 1) {
      throw StateError('今天有多条记录，请从明细中逐条撤销');
    }
    final logPublicId = _publicId(rows.single);
    // Reuse the existing exact-log tombstone + sync queue rather than
    // creating a second, date-dependent cancellation mechanism.
    await _deleteHabitLog(db, deviceId, publicId, logPublicId);
    return {'checked': false};
  });

  /// Read a task from the caller's already-scoped cache/transaction.
  Future<Task> taskByLocalId(DatabaseExecutor db, int localId) async {
    final row = (await db.query(
      'tasks',
      where: 'id = ? AND deleted_at IS NULL',
      whereArgs: [localId],
      limit: 1,
    )).single;
    return _taskFromRow(db, row);
  }

  Future<Task> _taskFromRow(DatabaseExecutor db, Map<String, Object?> row) async {
    final localId = row['id'] as int;
    final publicListId =
        await _publicForeignId(db, 'lists', row['list_id'] as int?);
    TodoList? list;
    if (row['list_id'] != null) {
      final listRows = await db.query(
        'lists',
        where: 'id = ?',
        whereArgs: [row['list_id']],
        limit: 1,
      );
      if (listRows.isNotEmpty) list = _listFromRow(listRows.first);
    }
    final tagRows = await db.rawQuery(
      '''SELECT t.* FROM tags t
         INNER JOIN task_tags tt ON t.id = tt.tag_id
         WHERE tt.task_id = ?''',
      [localId],
    );
    final tags = <Tag>[];
    for (final tag in tagRows) {
      tags.add(Tag(
        id: _publicId(tag),
        name: tag['name'] as String? ?? '',
        color: tag['color'] as String? ?? '#0075de',
        createdAt: _instant(tag['created_at']) ?? DateTime.now(),
      ));
    }
    final progress = (await db.rawQuery(
        'SELECT COUNT(*) AS total, COALESCE(SUM(is_completed), 0) AS done '
        'FROM tasks WHERE parent_task_id = ? AND deleted_at IS NULL', [localId])).single;
    final total = progress['total'] as int;
    return Task(
      id: _publicId(row),
      listId: publicListId ?? 0,
      hasHierarchyRelation: row['hierarchy_protocol'] == 1 ||
          row['parent_task_id'] != null || total > 0,
      subtaskCount: total,
      completedSubtask: progress['done'] as int,
      parentTaskId:
          await _publicForeignId(db, 'tasks', row['parent_task_id'] as int?),
      sortOrder: row['sort_order'] as int? ?? 0,
      title: row['title'] as String? ?? '',
      description: row['description'] as String?,
      priority: row['priority'] as String? ?? 'none',
      dueDate: row['due_date'] == null
          ? null
          : DateTime.tryParse(row['due_date'].toString()),
      dueTime: row['due_time'] as String?,
      isCompleted: (row['is_completed'] as int? ?? 0) == 1,
      completedAt: _instant(row['completed_at']),
      isCancelled: row['is_cancelled'] == 1,
      repeatType: row['repeat_type'] as String? ?? 'none',
      repeatInterval: row['repeat_interval'] as int? ?? 1,
      repeatDays: row['repeat_days'] as String? ?? '',
      reminderAt: _instant(row['reminder_at']),
      reminderAdvanceMinutes: row['reminder_advance_minutes'] as int? ?? 0,
      createdAt: _instant(row['created_at']) ?? DateTime.now(),
      list: list,
      tags: tags,
      systemTagId:
          await _publicForeignId(db, 'system_tags', row['system_tag_id'] as int?),
      taskType: row['task_type'] as String? ?? 'daily',
      moodBefore: row['mood_before'] as int? ?? 0,
      moodAfter: row['mood_after'] as int? ?? 0,
      isMilestone: (row['is_milestone'] as int? ?? 0) == 1,
      relatedQuestId:
          await _publicForeignId(db, 'tasks', row['related_quest_id'] as int?),
      obsidianLink: row['obsidian_link'] as String? ?? '',
      outputLevel: row['output_level'] as String? ?? '',
      version: row['version'] as int? ?? 1,
      syncStatus: row['sync_status'] as String? ?? 'synced',
      lastModified: _instant(row['last_modified']),
      deviceId: row['device_id'] as String? ?? '',
    );
  }

  TodoList _listFromRow(Map<String, Object?> row) => TodoList(
        id: _publicId(row),
        serverId: row['server_id'] as int?,
        name: row['name'] as String? ?? '',
        icon: row['icon'] as String? ?? '📋',
        color: row['color'] as String? ?? '#1890ff',
        isInbox: (row['is_inbox'] as int? ?? 0) == 1,
        createdAt: _instant(row['created_at']) ?? DateTime.now(),
      );

  Future<Map<String, dynamic>> _habitLogMap(
    DatabaseExecutor db,
    Map<String, Object?> row,
  ) async =>
      {
        'id': _publicId(row),
        'habit_id':
            await _publicForeignId(db, 'habits', row['habit_id'] as int?),
        'date': row['date'],
        'occurrence_key': row['occurrence_key'],
        'occurred_at': row['occurred_at'],
        'client_key': row['client_key'],
        'count_value': row['count_value'],
        'period': row['period'] ?? '',
        'duration_min': row['duration_min'] ?? 0,
        'note': row['note'] ?? '',
        'task_id': await _publicForeignId(db, 'tasks', row['task_id'] as int?),
        'created_at': row['created_at'],
      };

  Future<void> _replaceTaskTags(
    DatabaseExecutor db,
    int taskLocalId,
    List<int> publicTagIds,
  ) async {
    await db.delete('task_tags', where: 'task_id = ?', whereArgs: [taskLocalId]);
    for (final publicTagId in publicTagIds) {
      final tagLocalId = await _localId(db, 'tags', publicTagId);
      await db.insert(
        'task_tags',
        {'task_id': taskLocalId, 'tag_id': tagLocalId},
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }
  }

  Future<Map<String, Object?>> _rowByPublicId(
    DatabaseExecutor db,
    String table,
    int publicId,
  ) async {
    final rows = publicId < 0
        ? await db.query(
            table,
            where: 'id = ?',
            whereArgs: [-publicId],
            limit: 1,
          )
        : await db.query(
            table,
            where: 'server_id = ?',
            whereArgs: [publicId],
            limit: 1,
          );
    if (rows.isEmpty) {
      throw StateError('Cloud cache $table not found: $publicId');
    }
    return rows.first;
  }

  Future<int> _localId(DatabaseExecutor db, String table, int publicId) async {
    final row = await _rowByPublicId(db, table, publicId);
    return row['id'] as int;
  }

  Future<int?> _publicForeignId(
    DatabaseExecutor db,
    String table,
    int? localId,
  ) async {
    if (localId == null) return null;
    final rows = await db.query(
      table,
      columns: ['id', 'server_id'],
      where: 'id = ?',
      whereArgs: [localId],
      limit: 1,
    );
    return rows.isEmpty ? null : _publicId(rows.first);
  }

  int _publicId(Map<String, Object?> row) =>
      (row['server_id'] as int?) ?? -(row['id'] as int);

  DateTime? _instant(Object? value) =>
      value == null ? null : DateTime.tryParse(value.toString())?.toLocal();

  String? _dateKey(DateTime? value) => value == null
      ? null
      : '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';

  String _stableRule(Object? value) {
    final map = _jsonMap(value);
    final keys = map.keys.toList()..sort();
    return jsonEncode({for (final key in keys) key: map[key]});
  }

  List<dynamic> _jsonList(Object? value) {
    if (value is List) return value;
    if (value is String && value.isNotEmpty) {
      final decoded = jsonDecode(value);
      if (decoded is List) return decoded;
      throw const FormatException('历史目标版本格式不正确');
    }
    return const [];
  }

  Map<String, dynamic> _jsonMap(Object? value) {
    if (value is Map) return Map<String, dynamic>.from(value);
    if (value is String && value.isNotEmpty) {
      try {
        final decoded = jsonDecode(value);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }
    return <String, dynamic>{};
  }

  String _now() => DateTime.now().toUtc().toIso8601String();
}
