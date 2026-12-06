import 'package:sqflite/sqflite.dart';

import '../db/local_db.dart';
import '../db/task_hierarchy_schema.dart';
import '../models/subtask.dart';
import '../models/tag.dart';
import '../models/task.dart';
import '../models/todo_list.dart';
import '../utils/local_time_boundary.dart';

/// Local Task 的 SQLite 实现。
///
/// 约定：
/// - instant（created/completed/updated/reminder）统一存 UTC；
/// - due_date 是用户日历日期，保持 YYYY-MM-DD；
/// - 外部调用经 TaskRepository，不直接依赖本实现。
class LocalTaskRepository {
  final _db = LocalDb();

  String _nowUtc() => LocalTimeBoundary.nowUtc().toIso8601String();

  String? _calendarDate(DateTime? value) => value == null
      ? null
      : '${value.year.toString().padLeft(4, '0')}-'
          '${value.month.toString().padLeft(2, '0')}-'
          '${value.day.toString().padLeft(2, '0')}';

  Future<List<Task>> getByListId(int listId) async {
    final db = await _db.database;
    final rows = await db.query(
      'tasks',
      where: 'list_id = ? AND deleted_at IS NULL',
      whereArgs: [listId],
      orderBy: 'sort_order ASC, created_at ASC',
    );
    return Future.wait(rows.map((row) => _fromMapWithRelations(db, row)));
  }

  Future<List<Task>> getTodayTasks() async {
    final db = await _db.database;
    final date = LocalTimeBoundary.dateKey(DateTime.now());
    final rows = await db.query(
      'tasks',
      where:
          'deleted_at IS NULL AND is_cancelled = 0 AND (due_date = ? OR due_date IS NULL OR (due_date < ? AND is_completed = 0))',
      whereArgs: [date, date],
      orderBy: "CASE WHEN due_date IS NULL THEN 1 "
          "WHEN due_date = '$date' AND is_completed = 1 THEN 0 "
          "WHEN due_date = '$date' AND is_completed = 0 THEN 1 "
          'ELSE 2 END, created_at DESC',
    );
    return Future.wait(rows.map((row) => _fromMapWithRelations(db, row)));
  }

  Future<List<Task>> getAllActive() async {
    final db = await _db.database;
    final rows = await db.query(
      'tasks',
      where: 'deleted_at IS NULL AND is_completed = 0 AND is_cancelled = 0',
      orderBy: 'sort_order ASC, created_at ASC',
    );
    return Future.wait(rows.map((row) => _fromMapWithRelations(db, row)));
  }

  Future<List<Task>> getCompleted() async {
    final db = await _db.database;
    final rows = await db.query(
      'tasks',
      where: 'deleted_at IS NULL AND is_completed = 1',
      orderBy: 'completed_at DESC',
    );
    return Future.wait(rows.map((row) => _fromMapWithRelations(db, row)));
  }

  Future<List<Task>> getAll() async {
    final db = await _db.database;
    final rows = await db.query(
      'tasks',
      where: 'deleted_at IS NULL',
      orderBy: 'created_at DESC',
    );
    return Future.wait(rows.map((row) => _fromMapWithRelations(db, row)));
  }

  Future<List<Task>> getForMonth(int year, int month) async {
    final db = await _db.database;
    final monthText = month.toString().padLeft(2, '0');
    final rows = await db.query(
      'tasks',
      where: 'deleted_at IS NULL AND due_date LIKE ?',
      whereArgs: ['$year-$monthText%'],
      orderBy: 'due_date ASC, sort_order ASC',
    );
    return Future.wait(rows.map((row) => _fromMapWithRelations(db, row)));
  }

  Future<List<Task>> search(String query) async {
    final value = query.trim();
    if (value.isEmpty) return const [];
    final db = await _db.database;
    final rows = await db.query(
      'tasks',
      where: 'deleted_at IS NULL AND title LIKE ?',
      whereArgs: ['%$value%'],
      orderBy: 'created_at DESC',
    );
    return Future.wait(rows.map((row) => _fromMapWithRelations(db, row)));
  }

  Future<Task?> getById(int id) async {
    final db = await _db.database;
    final rows = await db.query(
      'tasks',
      where: 'id = ? AND deleted_at IS NULL',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return _fromMapWithRelations(db, rows.first);
  }

  Future<Task> create({
    int? parentTaskId,
    required int listId,
    required String title,
    String? description,
    String priority = 'none',
    DateTime? dueDate,
    String? dueTime,
    String repeatType = 'none',
    int repeatInterval = 1,
    String repeatDays = '',
    DateTime? reminderAt,
    int reminderAdvanceMinutes = 0,
    int? systemTagId,
    List<int>? tagIds,
    String taskType = 'daily',
    int moodBefore = 0,
    int moodAfter = 0,
    bool isMilestone = false,
    int? relatedQuestId,
    String obsidianLink = '',
    String outputLevel = '',
  }) async {
    final db = await _db.database;
    final now = _nowUtc();
    final id = await db.transaction((txn) async {
      int? alias;
      int? rank;
      if (parentTaskId != null) {
        await _validateParent(txn, parentTaskId, listId, repeatType);
        await _convertLegacyChildren(txn, parentTaskId);
        alias = await _nextLegacyId(txn);
        rank = (Sqflite.firstIntValue(await txn.rawQuery(
            'SELECT MAX(sort_order) FROM tasks WHERE parent_task_id = ? AND deleted_at IS NULL',
            [parentTaskId])) ?? -1) + 1;
      }
      final taskId = await txn.insert('tasks', {
        'parent_task_id': parentTaskId,
        'legacy_subtask_id': alias,
        if (rank != null) 'sort_order': rank,
        'list_id': listId,
        'title': title,
        'description': description ?? '',
        'priority': priority,
        'due_date': _calendarDate(dueDate),
        'due_time': dueTime,
        'repeat_type': repeatType,
        'repeat_interval': repeatInterval,
        'repeat_days': repeatDays,
        'reminder_at': reminderAt?.toUtc().toIso8601String(),
        'reminder_advance_minutes': reminderAdvanceMinutes,
        'system_tag_id': systemTagId,
        'task_type': taskType,
        'mood_before': moodBefore,
        'mood_after': moodAfter,
        'is_milestone': isMilestone ? 1 : 0,
        'related_quest_id': relatedQuestId,
        'obsidian_link': obsidianLink,
        'output_level': outputLevel,
        'created_at': now,
        'updated_at': now,
      });
      for (final tagId in tagIds ?? const <int>[]) {
        await txn.insert('task_tags', {'task_id': taskId, 'tag_id': tagId});
      }
      return taskId;
    });
    final result = await getById(id);
    if (result == null) throw Exception('创建任务失败');
    return result;
  }

  Future<Task> update({
    required int id,
    required int listId,
    required String title,
    String? description,
    String priority = 'none',
    DateTime? dueDate,
    String? dueTime,
    String repeatType = 'none',
    int repeatInterval = 1,
    String repeatDays = '',
    DateTime? reminderAt,
    int reminderAdvanceMinutes = 0,
    int? systemTagId,
    List<int>? tagIds,
    String taskType = 'daily',
    int moodBefore = 0,
    int moodAfter = 0,
    bool isMilestone = false,
    int? relatedQuestId,
    String obsidianLink = '',
    String outputLevel = '',
  }) async {
    final db = await _db.database;
    final now = _nowUtc();
    await db.transaction((txn) async {
      final current = await _liveTask(txn, id);
      final parent = current['parent_task_id'] as int?;
      if (parent != null) {
        await _validateParent(txn, parent, listId, repeatType);
      } else {
        final progress = await _progress(txn, id);
        if (progress['total']! > 0 && _repeats(repeatType)) {
          throw StateError('含子任务的任务暂不支持重复');
        }
        if (current['list_id'] != listId) {
          await txn.update('tasks', {'list_id': listId, 'updated_at': now},
              where: 'parent_task_id = ? AND deleted_at IS NULL', whereArgs: [id]);
        }
      }
      await txn.update(
        'tasks',
        {
          'list_id': listId,
          'title': title,
          'description': description ?? '',
          'priority': priority,
          'due_date': _calendarDate(dueDate),
          'due_time': dueTime,
          'repeat_type': repeatType,
          'repeat_interval': repeatInterval,
          'repeat_days': repeatDays,
          'reminder_at': reminderAt?.toUtc().toIso8601String(),
          'reminder_advance_minutes': reminderAdvanceMinutes,
          'system_tag_id': systemTagId,
          'task_type': taskType,
          'mood_before': moodBefore,
          'mood_after': moodAfter,
          'is_milestone': isMilestone ? 1 : 0,
          'related_quest_id': relatedQuestId,
          'obsidian_link': obsidianLink,
          'output_level': outputLevel,
          'updated_at': now,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      if (tagIds != null) {
        await txn.delete('task_tags', where: 'task_id = ?', whereArgs: [id]);
        for (final tagId in tagIds) {
          await txn.insert('task_tags', {'task_id': id, 'tag_id': tagId});
        }
      }
    });
    final result = await getById(id);
    if (result == null) throw Exception('更新任务失败');
    return result;
  }

  /// Compare-and-set only the completion fields. No stale row can toggle a
  /// newly-completed or already-undone task.
  Future<Task> setTaskCompletion(int id, {
    required bool completed,
    required bool expectedCompleted,
    DateTime? expectedCompletedAt,
  }) async {
    final db = await _db.database;
    if (completed == expectedCompleted) {
      throw ArgumentError('完成状态条件不完整');
    }
    if (expectedCompleted && expectedCompletedAt == null) {
      final row = await _liveTask(db, id);
      if (row['legacy_subtask_id'] == null || row['completed_at'] != null) {
        throw ArgumentError('完成状态条件不完整');
      }
    }
    final now = _nowUtc();
    final affected = await db.update(
      'tasks',
      {
        'is_completed': completed ? 1 : 0,
        'completed_at': completed ? now : null,
        'updated_at': now,
      },
      where: 'id = ? AND deleted_at IS NULL AND is_cancelled = 0 AND is_completed = ? AND '
          '${expectedCompleted && expectedCompletedAt != null ? 'completed_at = ?' : 'completed_at IS NULL'}'
          '${expectedCompleted && expectedCompletedAt == null ? ' AND legacy_subtask_id IS NOT NULL' : ''}',
      whereArgs: [
        id, expectedCompleted ? 1 : 0,
        if (expectedCompleted && expectedCompletedAt != null)
          expectedCompletedAt.toUtc().toIso8601String(),
      ],
    );
    if (affected != 1) throw StateError('任务状态已变化，请刷新后重试');
    final result = await getById(id);
    if (result == null) throw Exception('任务状态保存后不可读取');
    return result;
  }

  Future<Task> setCancellation(Task task) async {
    final db = await _db.database;
    final row = await _liveTask(db, task.id);
    final rawVersion = row['updated_at'] as String?;
    final version = rawVersion == null ? null : DateTime.tryParse(rawVersion);
    if (version == null || task.updatedAt == null ||
        !version.isAtSameMomentAs(task.updatedAt!)) {
      throw StateError('任务状态已变化，请刷新后重试');
    }
    final affected = await db.update(
      'tasks',
      {
        'is_cancelled': task.isCancelled ? 0 : 1,
        'completed_at': null,
        'updated_at': _nowUtc(),
      },
      where: 'id = ? AND deleted_at IS NULL AND is_completed = 0 '
          'AND is_cancelled = ? AND updated_at = ?',
      whereArgs: [task.id, task.isCancelled ? 1 : 0, rawVersion],
    );
    if (affected != 1) throw StateError('任务状态已变化，请刷新后重试');
    final updated = await getById(task.id);
    if (updated == null) throw StateError('任务状态保存后不可读取');
    return updated;
  }

  Future<Task> complete(int id) async {
    final db = await _db.database;
    final now = _nowUtc();
    final affected = await db.update(
      'tasks',
      {'is_completed': 1, 'completed_at': now, 'updated_at': now},
      where: 'id = ? AND deleted_at IS NULL AND is_cancelled = 0',
      whereArgs: [id],
    );
    if (affected != 1) throw StateError('任务状态已变化，请刷新后重试');
    final result = await getById(id);
    if (result == null) throw Exception('完成任务失败');
    return result;
  }

  /// Only revert a postpone while its resulting calendar date is still present.
  /// One-row compare-and-set avoids overwriting concurrent date edits.
  Future<Task> restorePostponedDueDate(int id, {
    required DateTime expectedDueDate,
    DateTime? originalDueDate,
  }) async {
    final db = await _db.database;
    final affected = await db.update(
      'tasks',
      {
        'due_date': _calendarDate(originalDueDate),
        'updated_at': _nowUtc(),
      },
      where: 'id = ? AND deleted_at IS NULL AND due_date = ? AND is_completed = 0 AND is_cancelled = 0',
      whereArgs: [id, _calendarDate(expectedDueDate)],
    );
    if (affected != 1) {
      throw StateError('任务日期已变化，无法撤销顺延');
    }
    final result = await getById(id);
    if (result == null) throw Exception('任务已不可读取，撤销结果待核对');
    return result;
  }

  Future<Task> postpone(int id) async {
    final db = await _db.database;
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    final affected = await db.update(
      'tasks',
      {
        'due_date': LocalTimeBoundary.dateKey(tomorrow),
        'updated_at': _nowUtc(),
      },
      where: 'id = ? AND deleted_at IS NULL AND is_cancelled = 0',
      whereArgs: [id],
    );
    if (affected != 1) throw StateError('任务状态已变化，请刷新后重试');
    final result = await getById(id);
    if (result == null) throw Exception('顺延任务失败');
    return result;
  }

  Future<void> delete(int id) async {
    final db = await _db.database;
    await db.transaction((txn) async {
      final current = await _liveTask(txn, id);
      if (current['parent_task_id'] == null) {
        // A legacy repeating parent cannot become a hierarchy parent, but
        // its checklist must still survive deletion as independent Tasks.
        await _convertLegacyChildren(txn, id, detach: _repeats(current['repeat_type']));
      }
      final now = _nowUtc();
      await txn.update('tasks', {'parent_task_id': null, 'updated_at': now},
          where: 'parent_task_id = ? AND deleted_at IS NULL', whereArgs: [id]);
      await txn.update('tasks', {'deleted_at': now, 'updated_at': now},
          where: 'id = ? AND deleted_at IS NULL', whereArgs: [id]);
    });
  }

  static bool _repeats(Object? value) =>
      !const [null, '', 'none'].contains(value);

  Future<Map<String, Object?>> _liveTask(DatabaseExecutor db, int id) async {
    final rows = await db.query('tasks', where: 'id = ? AND deleted_at IS NULL',
        whereArgs: [id], limit: 1);
    if (rows.isEmpty) throw StateError('任务已不存在');
    return rows.single;
  }

  Future<void> _validateParent(DatabaseExecutor db, int id,
      int listId, Object? repeatType) async {
    final parent = await _liveTask(db, id);
    if (parent['parent_task_id'] != null || parent['list_id'] != listId ||
        _repeats(parent['repeat_type']) || _repeats(repeatType)) {
      throw StateError('父子任务须同清单、一级且不重复');
    }
    final lists = await db.query('lists', columns: ['id'],
        where: 'id = ? AND deleted_at IS NULL', whereArgs: [listId], limit: 1);
    if (lists.isEmpty) throw StateError('清单已不存在');
  }

  Future<int> _nextLegacyId(DatabaseExecutor db) async {
    return (Sqflite.firstIntValue(await db.rawQuery(
        "SELECT MAX(id) FROM (SELECT id FROM subtasks UNION ALL "
        "SELECT legacy_subtask_id AS id FROM tasks WHERE legacy_subtask_id IS NOT NULL UNION ALL "
        "SELECT seq AS id FROM sqlite_sequence WHERE name = 'subtasks')"))
        ?? 0) + 1;
  }

  // Only convert the selected parent's unmapped rows, inside the same write
  // transaction. The old rows are retained as historical source evidence.
  Future<void> _convertLegacyChildren(Transaction txn, int parentId, {bool detach = false}) async {
    final old = await txn.rawQuery('''
      SELECT s.* FROM subtasks s
      WHERE s.task_id = ? AND NOT EXISTS
        (SELECT 1 FROM tasks t WHERE t.legacy_subtask_id = s.id)
    ''', [parentId]);
    if (old.isEmpty) return;
    final parent = await _liveTask(txn, parentId);
    if (!detach) {
      await _validateParent(txn, parentId, parent['list_id'] as int, 'none');
    } else {
      final lists = await txn.query('lists', columns: ['id'],
          where: 'id = ? AND deleted_at IS NULL', whereArgs: [parent['list_id']], limit: 1);
      if (lists.isEmpty || parent['parent_task_id'] != null) {
        throw StateError('旧子任务归属无效，已保留原数据');
      }
    }
    final pending = Sqflite.firstIntValue(await txn.rawQuery(
        "SELECT COUNT(*) FROM sync_queue WHERE entity_type IN ('task','tasks','subtask','subtasks')")) ?? 0;
    if (pending != 0) throw StateError('旧任务仍有待同步记录，请先核对');
    for (final s in old) {
      if ((s['title'] as String? ?? '').trim().isEmpty ||
          s['created_at'] == null || s['updated_at'] == null ||
          !const [0, 1].contains(s['is_completed']) || s['sort_order'] == null) {
        throw StateError('旧子任务历史不完整，已保留原数据');
      }
    }
    final scoped = TaskHierarchySchema.localInsertSql.replaceFirst(
        'WHERE NOT EXISTS (', 'WHERE p.id = ? AND NOT EXISTS (');
    final sql = detach ? scoped.replaceFirst('SELECT p.list_id, p.id, s.id,', 'SELECT p.list_id, NULL, s.id,') : scoped;
    await txn.execute(sql, [parentId]);
    if (Sqflite.firstIntValue(await txn.rawQuery('SELECT changes()')) != old.length) {
      throw StateError('子任务转换数量不一致');
    }
  }

  Future<List<Task>> getChildren(int parentId) async {
    final db = await _db.database;
    await db.transaction((txn) async {
      final parent = await _liveTask(txn, parentId);
      if (!_repeats(parent['repeat_type']) && parent['parent_task_id'] == null) {
        await _convertLegacyChildren(txn, parentId);
      }
    });
    final rows = await db.query('tasks',
        where: 'parent_task_id = ? AND deleted_at IS NULL', whereArgs: [parentId],
        orderBy: 'sort_order ASC, created_at ASC, id ASC');
    return Future.wait(rows.map((row) => _fromMapWithRelations(db, row)));
  }

  Future<void> setParent(int id, int? target, int? expected) async {
    final db = await _db.database;
    await db.transaction((txn) async {
      final current = await _liveTask(txn, id);
      if (current['parent_task_id'] != expected) throw StateError('父关系已变化');
      if (target == expected) return;
      if (target != null) {
        if (target == id || (await _progress(txn, id))['total']! > 0) {
          throw StateError('不能形成多级或循环关系');
        }
        await _validateParent(txn, target, current['list_id'] as int,
            current['repeat_type']);
        await _convertLegacyChildren(txn, target);
      }
      final alias = current['legacy_subtask_id'] ?? (target == null ? null : await _nextLegacyId(txn));
      final rank = target == null ? null :
          (Sqflite.firstIntValue(await txn.rawQuery(
              'SELECT MAX(sort_order) FROM tasks WHERE parent_task_id = ? AND deleted_at IS NULL', [target])) ?? -1) + 1;
      await txn.update('tasks', {'parent_task_id': target, 'legacy_subtask_id': alias,
        if (rank != null) 'sort_order': rank, 'updated_at': _nowUtc()},
          where: 'id = ? AND deleted_at IS NULL', whereArgs: [id]);
    });
  }

  Future<void> reorderChildren(int parentId, List<Task> expected, List<int> ordered) async {
    final db = await _db.database;
    await db.transaction((txn) async {
      await _convertLegacyChildren(txn, parentId);
      final rows = await txn.query('tasks', columns: ['id', 'sort_order'],
          where: 'parent_task_id = ? AND deleted_at IS NULL', whereArgs: [parentId]);
      final actual = {for (final row in rows) row['id'] as int: row['sort_order'] as int? ?? 0};
      if (actual.length != expected.length || actual.length != ordered.length ||
          ordered.toSet().length != actual.length ||
          !ordered.every(actual.containsKey) ||
          expected.map((t) => t.id).toSet().length != actual.length ||
          !expected.every((t) => actual[t.id] == t.sortOrder)) {
        throw StateError('子任务顺序已变化，请刷新');
      }
      for (var i = 0; i < ordered.length; i++) {
        final changed = await txn.update('tasks', {'sort_order': i, 'updated_at': _nowUtc()},
            where: 'id = ? AND parent_task_id = ? AND deleted_at IS NULL',
            whereArgs: [ordered[i], parentId]);
        if (changed != 1) throw StateError('子任务顺序已变化');
      }
    });
  }

  Future<Map<String, int>> _progress(DatabaseExecutor db, int taskId) async {
    final row = (await db.rawQuery('''
      SELECT COUNT(*) AS total, COALESCE(SUM(is_completed), 0) AS completed
      FROM (
        SELECT is_completed FROM tasks WHERE parent_task_id = ? AND deleted_at IS NULL
        UNION ALL
        SELECT s.is_completed FROM subtasks s WHERE s.task_id = ? AND NOT EXISTS
          (SELECT 1 FROM tasks t WHERE t.legacy_subtask_id = s.id)
      )
    ''', [taskId, taskId])).single;
    return {'total': row['total'] as int, 'completed': row['completed'] as int};
  }

  Future<List<Subtask>> getSubtasks(int taskId) async {
    final db = await _db.database;
    final rows = await db.rawQuery('''
      SELECT id, task_id, title, is_completed, sort_order, created_at
      FROM subtasks s WHERE task_id = ? AND NOT EXISTS
        (SELECT 1 FROM tasks t WHERE t.legacy_subtask_id = s.id)
      UNION ALL
      SELECT legacy_subtask_id AS id, parent_task_id AS task_id, title,
        is_completed, sort_order, created_at FROM tasks
      WHERE parent_task_id = ? AND deleted_at IS NULL AND legacy_subtask_id IS NOT NULL
      ORDER BY sort_order, created_at, id
    ''', [taskId, taskId]);
    return rows.map(_subtaskFromMap).toList();
  }

  Future<Subtask> createSubtask(int taskId, String title) async {
    final parent = await getById(taskId);
    if (parent == null) throw StateError('任务不存在');
    if (!parent.isRepeat && parent.parentTaskId == null) {
      final child = await create(listId: parent.listId, title: title, parentTaskId: taskId);
      final db = await _db.database;
      final alias = (await db.query('tasks', columns: ['legacy_subtask_id'],
          where: 'id = ?', whereArgs: [child.id])).single['legacy_subtask_id'];
      return (await getSubtasks(taskId)).singleWhere((s) => s.id == alias);
    }
    if (parent.parentTaskId != null) throw StateError('不支持多级子任务');
    final db = await _db.database;
    final id = await db.transaction((txn) async {
      final alias = await _nextLegacyId(txn);
      final now = _nowUtc();
      await txn.insert('subtasks', {'id': alias, 'task_id': taskId, 'title': title,
        'created_at': now, 'updated_at': now});
      return alias;
    });
    return (await getSubtasks(taskId)).singleWhere((s) => s.id == id);
  }

  Future<Subtask> toggleSubtask(int taskId, int subtaskId) async {
    final db = await _db.database;
    await db.transaction((txn) async {
      final mapped = await txn.query('tasks', where: 'legacy_subtask_id = ?',
          whereArgs: [subtaskId], limit: 1);
      if (mapped.isNotEmpty) {
        final row = mapped.single;
        if (row['parent_task_id'] != taskId || row['deleted_at'] != null) {
          throw StateError('子任务关系已变化');
        }
        final completed = row['is_completed'] == 1;
        final now = _nowUtc();
        final changed = await txn.update('tasks', {
          'is_completed': completed ? 0 : 1,
          'completed_at': completed ? null : now, 'updated_at': now,
        }, where: 'id = ? AND parent_task_id = ? AND deleted_at IS NULL',
            whereArgs: [row['id'], taskId]);
        if (changed != 1) throw StateError('子任务状态已变化');
      } else {
        final rows = await txn.query('subtasks', where: 'id = ? AND task_id = ?',
            whereArgs: [subtaskId, taskId]);
        if (rows.isEmpty) throw StateError('子任务不存在');
        final current = rows.single;
        await txn.update('subtasks', {'is_completed': current['is_completed'] == 1 ? 0 : 1,
          'updated_at': _nowUtc()}, where: 'id = ? AND task_id = ?',
          whereArgs: [subtaskId, taskId]);
      }
    });
    return (await getSubtasks(taskId)).singleWhere((s) => s.id == subtaskId);
  }

  Future<void> deleteSubtask(int taskId, int subtaskId) async {
    final db = await _db.database;
    await db.transaction((txn) async {
      final mapped = await txn.query('tasks', where: 'legacy_subtask_id = ?',
          whereArgs: [subtaskId], limit: 1);
      if (mapped.isNotEmpty) {
        final row = mapped.single;
        if (row['parent_task_id'] != taskId || row['deleted_at'] != null) {
          throw StateError('子任务关系已变化');
        }
        final now = _nowUtc();
        final changed = await txn.update('tasks', {'deleted_at': now, 'updated_at': now},
            where: 'id = ? AND parent_task_id = ? AND deleted_at IS NULL',
            whereArgs: [row['id'], taskId]);
        if (changed != 1) throw StateError('子任务已变化');
      } else {
        await txn.delete('subtasks', where: 'id = ? AND task_id = ?',
            whereArgs: [subtaskId, taskId]);
      }
    });
  }

  Future<Map<String, int>> getSubtaskProgress(int taskId) async =>
      _progress(await _db.database, taskId);

  Subtask _subtaskFromMap(Map<String, dynamic> map) => Subtask(
        id: map['id'] as int,
        taskId: map['task_id'] as int,
        title: map['title'] as String,
        isCompleted: (map['is_completed'] as int? ?? 0) == 1,
        sortOrder: map['sort_order'] as int? ?? 0,
        createdAt: DateTime.parse(map['created_at'] as String).toLocal(),
      );

  Future<Task> _fromMapWithRelations(
    Database db,
    Map<String, dynamic> map,
  ) async {
    final taskId = map['id'] as int;

    TodoList? list;
    final listId = map['list_id'] as int?;
    if (listId != null) {
      final listRows = await db.query(
        'lists',
        where: 'id = ?',
        whereArgs: [listId],
        limit: 1,
      );
      if (listRows.isNotEmpty) list = TodoList.fromJson(listRows.first);
    }

    final tagRows = await db.rawQuery(
      '''SELECT t.* FROM tags t
         INNER JOIN task_tags tt ON t.id = tt.tag_id
         WHERE tt.task_id = ?''',
      [taskId],
    );
    final tags = tagRows
        .map(
          (row) => Tag(
            id: row['id'] as int,
            name: row['name'] as String,
            color: row['color'] as String? ?? '#0075de',
            createdAt: DateTime.parse(row['created_at'] as String).toLocal(),
          ),
        )
        .toList();

    final progress = await _progress(db, taskId);
    DateTime? instant(Object? raw) => raw == null
        ? null
        : DateTime.tryParse(raw.toString())?.toLocal();

    return Task(
      id: taskId,
      listId: listId ?? 0,
      parentTaskId: map['parent_task_id'] as int?,
      hasHierarchyRelation: true,
      sortOrder: map['sort_order'] as int? ?? 0,
      title: map['title'] as String? ?? '',
      description: map['description'] as String?,
      priority: map['priority'] as String? ?? 'none',
      dueDate:
          map['due_date'] == null ? null : DateTime.parse(map['due_date'] as String),
      dueTime: map['due_time'] as String?,
      isCompleted: (map['is_completed'] as int? ?? 0) == 1,
      completedAt: instant(map['completed_at']),
      isCancelled: map['is_cancelled'] == 1,
      updatedAt: instant(map['updated_at']),
      repeatType: map['repeat_type'] as String? ?? 'none',
      repeatInterval: map['repeat_interval'] as int? ?? 1,
      repeatDays: map['repeat_days'] as String? ?? '',
      reminderAt: instant(map['reminder_at']),
      reminderAdvanceMinutes:
          map['reminder_advance_minutes'] as int? ?? 0,
      createdAt: instant(map['created_at']) ?? DateTime.now(),
      list: list,
      subtaskCount: progress['total'] ?? 0,
      completedSubtask: progress['completed'] ?? 0,
      tags: tags,
      systemTagId: map['system_tag_id'] as int?,
      taskType: map['task_type'] as String? ?? 'daily',
      moodBefore: map['mood_before'] as int? ?? 0,
      moodAfter: map['mood_after'] as int? ?? 0,
      isMilestone: (map['is_milestone'] as int? ?? 0) == 1,
      relatedQuestId: map['related_quest_id'] as int?,
      obsidianLink: map['obsidian_link'] as String? ?? '',
      outputLevel: map['output_level'] as String? ?? '',
      version: map['version'] as int? ?? 1,
      syncStatus: map['sync_status'] as String? ?? 'synced',
      lastModified: instant(map['last_modified']),
      deviceId: map['device_id'] as String? ?? '',
    );
  }
}
