import '../models/habit_log.dart';
import '../models/list_page.dart';
import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../models/task.dart';
import '../models/habit_checkin_error.dart';
import '../models/todo_list.dart';
import '../models/tag.dart';
import '../models/subtask.dart';
import '../repositories/cloud_cache_repository.dart';
import '../repositories/cloud_reference_cache_repository.dart';
import 'api/task_api.dart';
import 'api_service.dart';
import 'auth_service.dart';
import 'data_mode_manager.dart';
import 'cloud_sync_coordinator.dart';
import 'cloud_task_completion_cache.dart';
import 'data_source.dart';

class CloudApiService implements ApiDataSource {
  CloudApiService({this.habitEditorScope, this.taskCreationScope});
  final ({int generation, int? account})? habitEditorScope;
  final ({int generation, int? account})? taskCreationScope;

  Future<void> _requireTaskCreationScope() async {
    final scope = taskCreationScope;
    if (scope == null) return;
    final mode = DataModeManager();
    if (!mode.isCloud || scope.account == null || mode.generation != scope.generation ||
        await AuthService.captureCloudAccountId() != scope.account ||
        !mode.isCloud || mode.generation != scope.generation) {
      throw const TaskCreateException(message: '账号或数据模式已变化，请重新打开编辑器', confirmedNotCreated: true);
    }
  }

  Future<void> _requireHabitEditorScope() async {
    final scope = habitEditorScope;
    if (scope == null) return;
    if (!DataModeManager().isCloud ||
        DataModeManager().generation != scope.generation ||
        await AuthService.captureCloudAccountId() != scope.account ||
        !DataModeManager().isCloud ||
        DataModeManager().generation != scope.generation) {
      throw const HabitCheckinRejected('账号或数据模式已变化，请重新打开编辑器');
    }
  }

  final CloudCacheRepository _cache = CloudCacheRepository();
  final CloudReferenceCacheRepository _references =
      CloudReferenceCacheRepository();
  final CloudTaskCompletionCache _completionCache = CloudTaskCompletionCache();

  /// Never silently combine remote and cached pages. A transient first-page
  /// failure may return a marked cache snapshot; a remote continuation must
  /// be retried or explicitly restarted. Cache continuations stay in cache.
  Future<ListPage<T>> _boundedRead<T>(
    ListPageQuery query, String resource, ListPageCursor? cursor,
    Future<ListPage<T>> Function(String scope, int account) remote,
    Future<ListPage<T>> Function(String scope) cached, {bool cacheOnly = false}
  ) async {
    final mode = DataModeManager();
    final generation = mode.generation;
    if (!mode.isCloud) throw StateError('数据模式已变化，请重新加载');
    final account = await AuthService.captureCloudAccountId();
    Future<void> requireScope() async {
      if (account == null || !mode.isCloud || mode.generation != generation ||
          await AuthService.captureCloudAccountId() != account ||
          !mode.isCloud || mode.generation != generation) {
        throw StateError('账号或数据模式已变化，请重新加载');
      }
    }
    await requireScope();
    final scope = query.scope(resource, generation, account);
    if (cursor != null) {
      if (cursor.source == ListPageSource.local) {
        throw StateError('数据源已变化，请重新加载第一页');
      }
      cursor.requireScope(scope, cursor.source);
    }
    ListPage<T> page;
    if (cacheOnly || cursor?.source == ListPageSource.cache) {
      if (cursor?.source == ListPageSource.cloud) {
        throw StateError('数据源已变化，请重新加载第一页');
      }
      page = await cached(scope);
    } else {
      try {
        page = await remote(scope, account!);
      } catch (error) {
        if (cursor != null || !_isTransientNetworkError(error)) rethrow;
        await requireScope();
        page = await cached(scope);
      }
    }
    await requireScope();
    return page;
  }

  @override
  Future<ListPage<Task>> getTaskPage(TaskPageQuery query, {ListPageCursor? cursor}) =>
      _boundedRead(query, 'tasks', cursor,
        (scope, account) => TaskApi.getTaskPage(query, scope, account, cursor: cursor),
        (scope) => _cache.getTaskPage(query, scope, cursor: cursor),
        cacheOnly: query.listId != null && query.listId! < 0);

  @override
  Future<ListPage<HabitLog>> getHabitLogPage(int habitId, HabitPageQuery query, {ListPageCursor? cursor}) =>
      _boundedRead(query, 'habit:$habitId', cursor,
        (scope, account) => ApiService.getHabitLogPage(habitId, query, scope, account, cursor: cursor),
        (scope) => _cache.getHabitLogPage(habitId, query, scope, cursor: cursor),
        cacheOnly: habitId < 0);

  Future<T> _readThrough<T>(
    Future<T> Function() remote,
    Future<T> Function() cached,
  ) async {
    try {
      return await remote();
    } catch (error) {
      if (!_isTransientNetworkError(error)) rethrow;
      return cached();
    }
  }

  Future<T> _writeThrough<T>(
    Future<T> Function() remote,
    Future<T> Function() cached,
  ) async {
    try {
      final result = await remote();
      _refreshCacheSoon();
      return result;
    } catch (error) {
      if (!_isSafeOfflineWriteFailure(error)) rethrow;
      return cached();
    }
  }

  Future<void> _writeThroughVoid(
    Future<void> Function() remote,
    Future<void> Function() cached,
  ) async {
    try {
      await remote();
      _refreshCacheSoon();
    } catch (error) {
      if (!_isSafeOfflineWriteFailure(error)) rethrow;
      await cached();
    }
  }

  void _refreshCacheSoon() {
    unawaited(CloudSyncCoordinator().syncNow());
  }

  // A timed-out POST or a reset connection may have committed remotely.
  // Without a server-side idempotency key, replaying it as a new offline
  // create can duplicate tasks, lists or habits. Only failures known to
  // happen before reaching the server may enqueue an offline write.
  bool _isSafeOfflineWriteFailure(Object error) {
    final message = error.toString().toLowerCase();
    return message.contains('failed host lookup') ||
        message.contains('connection refused') ||
        message.contains('network is unreachable') ||
        message.contains('no route to host');
  }

  bool _containsTemporaryId(Iterable<int?> ids) =>
      ids.any((id) => id != null && id < 0);

  bool _isTransientNetworkError(Object error) {
    if (error is TimeoutException ||
        error is SocketException ||
        error is http.ClientException) {
      return true;
    }
    final text = error.toString().toLowerCase();
    return text.contains('socketexception') ||
        text.contains('timeoutexception') ||
        text.contains('failed host lookup') ||
        text.contains('connection refused') ||
        text.contains('connection reset') ||
        text.contains('network is unreachable') ||
        text.contains('clientexception');
  }

  @override
  Future<List<TodoList>> getLists() =>
      _readThrough(ApiService.getLists, _cache.getLists);

  @override
  Future<TodoList> createList({
    required String name,
    String icon = '📁',
    String color = '#1890ff',
    bool isInbox = false,
  }) =>
      _writeThrough(
        () => ApiService.createList(
          name: name,
          icon: icon,
          color: color,
          isInbox: isInbox,
        ),
        () => _cache.createList(
          name: name,
          icon: icon,
          color: color,
          isInbox: isInbox,
        ),
      );

  @override
  Future<TodoList> updateList({
    required int id,
    String? name,
    String? icon,
    String? color,
  }) {
    if (id < 0) {
      return _cache.updateList(
        publicId: id,
        name: name,
        icon: icon,
        color: color,
      );
    }
    return _writeThrough(
      () => ApiService.updateList(
        id: id,
        name: name,
        icon: icon,
        color: color,
      ),
      () => _cache.updateList(
        publicId: id,
        name: name,
        icon: icon,
        color: color,
      ),
    );
  }

  @override
  Future<void> deleteList(int id, {
    bool deleteTasks = false,
    int? expectedTaskCount,
  }) {
    if (id < 0) return _cache.deleteList(id, deleteTasks: deleteTasks);
    if (expectedTaskCount != null) {
      // A verified destructive operation is online-only. Offline fallback
      // would lose the server's actual membership and invalidate approval.
      return ApiService.deleteList(
        id, deleteTasks: deleteTasks,
        expectedTaskCount: expectedTaskCount,
      ).then((_) => _refreshCacheSoon());
    }
    return _writeThroughVoid(
      () => ApiService.deleteList(id, deleteTasks: deleteTasks),
      () => _cache.deleteList(id, deleteTasks: deleteTasks),
    );
  }

  @override
  Future<List<Task>> getTasks(int listId) {
    if (listId < 0) return _cache.getTasks(listId);
    return _readThrough(
      () => TaskApi.getTasks(listId),
      () => _cache.getTasks(listId),
    );
  }

  @override
  Future<Task> createTask({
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
    List<int>? tagIds,
    int? systemTagId,
    String taskType = 'daily',
    int moodBefore = 0,
    int moodAfter = 0,
    bool isMilestone = false,
    int? relatedQuestId,
    String obsidianLink = '',
    String outputLevel = '',
  }) async {
    if (taskCreationScope != null) await _requireTaskCreationScope();
    Future<Task> cached() async {
      if (taskCreationScope != null) await _requireTaskCreationScope();
      return _cache.createTask(
          listId: listId,
          title: title,
          description: description,
          priority: priority,
          dueDate: dueDate,
          dueTime: dueTime,
          repeatType: repeatType,
          repeatInterval: repeatInterval,
          repeatDays: repeatDays,
          reminderAt: reminderAt,
          reminderAdvanceMinutes: reminderAdvanceMinutes,
          tagIds: tagIds,
          systemTagId: systemTagId,
          taskType: taskType,
          moodBefore: moodBefore,
          moodAfter: moodAfter,
          isMilestone: isMilestone,
          relatedQuestId: relatedQuestId,
          obsidianLink: obsidianLink,
          outputLevel: outputLevel,
          expectedAccountId: taskCreationScope?.account,
          expectedGeneration: taskCreationScope?.generation,
        );
    }

    final refs = <int?>[
      listId,
      systemTagId,
      relatedQuestId,
      ...?tagIds,
    ];
    if (_containsTemporaryId(refs)) return cached();

    return _writeThrough(
      () => TaskApi.createTask(
        listId: listId,
        title: title,
        description: description,
        priority: priority,
        dueDate: dueDate,
        dueTime: dueTime,
        repeatType: repeatType,
        repeatInterval: repeatInterval,
        repeatDays: repeatDays,
        reminderAt: reminderAt,
        reminderAdvanceMinutes: reminderAdvanceMinutes,
        tagIds: tagIds,
        systemTagId: systemTagId,
        taskType: taskType,
        moodBefore: moodBefore,
        moodAfter: moodAfter,
        isMilestone: isMilestone,
        relatedQuestId: relatedQuestId,
        obsidianLink: obsidianLink,
        outputLevel: outputLevel,
        expectedAccountId: taskCreationScope?.account,
        beforeSend: taskCreationScope == null ? null : _requireTaskCreationScope,
      ),
      cached,
    );
  }

  @override
  Future<Task> updateTask({
    required int taskId,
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
    List<int>? tagIds,
    int? systemTagId,
    String taskType = 'daily',
    int moodBefore = 0,
    int moodAfter = 0,
    bool isMilestone = false,
    int? relatedQuestId,
    String obsidianLink = '',
    String outputLevel = '',
  }) {
    Future<Task> cached() => _cache.updateTask(
          taskId: taskId,
          listId: listId,
          title: title,
          description: description,
          priority: priority,
          dueDate: dueDate,
          dueTime: dueTime,
          repeatType: repeatType,
          repeatInterval: repeatInterval,
          repeatDays: repeatDays,
          reminderAt: reminderAt,
          reminderAdvanceMinutes: reminderAdvanceMinutes,
          tagIds: tagIds,
          systemTagId: systemTagId,
          taskType: taskType,
          moodBefore: moodBefore,
          moodAfter: moodAfter,
          isMilestone: isMilestone,
          relatedQuestId: relatedQuestId,
          obsidianLink: obsidianLink,
          outputLevel: outputLevel,
        );

    final refs = <int?>[
      taskId,
      listId,
      systemTagId,
      relatedQuestId,
      ...?tagIds,
    ];
    if (_containsTemporaryId(refs)) return cached();

    return _writeThrough(
      () async {
        final account = await _hierarchyAccount();
        await _cache.requireTaskWriteUnreserved(taskId);
        return TaskApi.updateTask(
        expectedAccountId: account,
        taskId: taskId,
        listId: listId,
        title: title,
        description: description,
        priority: priority,
        dueDate: dueDate,
        dueTime: dueTime,
        repeatType: repeatType,
        repeatInterval: repeatInterval,
        repeatDays: repeatDays,
        reminderAt: reminderAt,
        reminderAdvanceMinutes: reminderAdvanceMinutes,
        tagIds: tagIds,
        systemTagId: systemTagId,
        taskType: taskType,
        moodBefore: moodBefore,
        moodAfter: moodAfter,
        isMilestone: isMilestone,
        relatedQuestId: relatedQuestId,
        obsidianLink: obsidianLink,
        outputLevel: outputLevel,
        );
      },
      cached,
    );
  }

  @override
  Future<Task> completeTask(int taskId) {
    if (taskId < 0) return _completionCache.toggle(taskId);
    return _writeThrough(
      () async {
        final account = await _hierarchyAccount();
        await _cache.requireTaskWriteUnreserved(taskId);
        return TaskApi.completeTask(taskId, expectedAccountId: account);
      },
      () => _completionCache.toggle(taskId),
    );
  }

  @override
  Future<Task> setTaskCompletion(int taskId, {
    required bool completed,
    required bool expectedCompleted,
    DateTime? expectedCompletedAt,
  }) {
    if (taskId < 0) {
      return _completionCache.setTarget(
        taskId,
        completed: completed,
        expectedCompleted: expectedCompleted,
        expectedCompletedAt: expectedCompletedAt,
      );
    }
    return _writeThrough(
      () async {
        final account = await _hierarchyAccount();
        await _cache.requireTaskWriteUnreserved(taskId);
        return TaskApi.setTaskCompletion(
        taskId, expectedAccountId: account,
        completed: completed,
        expectedCompleted: expectedCompleted,
        expectedCompletedAt: expectedCompletedAt,
        );
      },
      () => _completionCache.setTarget(
        taskId,
        completed: completed,
        expectedCompleted: expectedCompleted,
        expectedCompletedAt: expectedCompletedAt,
      ),
    );
  }

  @override
  Future<void> deleteTask(int taskId) {
    if (taskId < 0) return _cache.deleteTask(taskId);
    return _writeThroughVoid(
      () async {
        final account = await _hierarchyAccount();
        await _cache.requireTaskWriteUnreserved(taskId);
        await TaskApi.deleteTask(taskId, expectedAccountId: account);
      },
      () => _cache.deleteTask(taskId),
    );
  }

  @override
  Future<List<Task>> getTodayTasks() =>
      _readThrough(TaskApi.getTodayTasks, _cache.getTodayTasks);

  @override
  Future<List<Task>> searchTasks(String query) => _readThrough(
        () => TaskApi.searchTasks(query),
        () => _cache.searchTasks(query),
      );

  @override
  Future<Task> postponeTask(int taskId) async {
    final account = await _hierarchyAccount();
    await _cache.requireTaskWriteUnreserved(taskId);
    return TaskApi.postponeTask(taskId, expectedAccountId: account);
  }

  @override
  Future<Task> restorePostponedDueDate(int taskId, {
    required DateTime expectedDueDate,
    DateTime? originalDueDate,
  }) {
    // Postpone itself requires the server; never queue a conditional undo
    // against an offline snapshot or a temporary local identifier.
    if (taskId < 0) {
      throw StateError('尚未同步的任务不能撤销云端顺延');
    }
    return TaskApi.restorePostponedDueDate(
      taskId,
      expectedDueDate: expectedDueDate,
      originalDueDate: originalDueDate,
    );
  }

  @override
  Future<List<Task>> getTasksForMonth(int year, int month) => _readThrough(
        () => TaskApi.getTasksForMonth(year, month),
        () => _cache.getTasksForMonth(year, month),
      );

  @override
  Future<List<Task>> getCompletedTasks() =>
      _readThrough(TaskApi.getCompletedTasks, _cache.getCompletedTasks);

  @override
  Future<List<Task>> getAllTasks() =>
      _readThrough(TaskApi.getAllTasks, _cache.getAllTasks);

  Future<int> _hierarchyAccount() async {
    final user = await AuthService.getUser();
    if (!DataModeManager().isCloud || user == null) throw StateError('云端账号未确认');
    return user.id;
  }

  Future<List<Task>> getChildren(Task parent) async {
    final rows = await (parent.id < 0 ? _cache.getTasks(parent.listId) : getTasks(parent.listId));
    if (parent.hasHierarchyRelation && rows.isNotEmpty &&
        rows.any((t) => !t.hasHierarchyRelation && t.id > 0)) {
      throw StateError('父子任务读取协议尚未确认');
    }
    final children = rows.where((t) => t.parentTaskId == parent.id).toList();
    children.sort((a, b) {
      final rank = a.sortOrder.compareTo(b.sortOrder);
      if (rank != 0) return rank;
      final stamp = a.createdAt.compareTo(b.createdAt);
      return stamp == 0 ? a.id.compareTo(b.id) : stamp;
    });
    return children;
  }

  Future<Task> createChild(Task parent, String title) async {
    if (!parent.hasHierarchyRelation || parent.isRepeat || parent.parentTaskId != null) {
      throw StateError('父任务关系无效');
    }
    if (taskCreationScope != null) await _requireTaskCreationScope();
    final account = taskCreationScope?.account ?? await _hierarchyAccount();
    await _cache.requireTaskWriteUnreserved(parent.id);
    final siblings = await getChildren(parent);
    final rank = siblings.fold<int>(-1,
        (max, item) => item.sortOrder > max ? item.sortOrder : max) + 1;
    Future<Task> cached() async {
      if (taskCreationScope != null) await _requireTaskCreationScope();
      final created = await _cache.createTask(listId: parent.listId,
          title: title, parentTaskId: parent.id, sortOrder: rank,
          expectedAccountId: taskCreationScope?.account,
          expectedGeneration: taskCreationScope?.generation);
      _refreshCacheSoon();
      return created;
    }
    if (parent.id < 0 || parent.listId < 0) return cached();
    return _writeThrough(() async {
      if (taskCreationScope != null) await _requireTaskCreationScope();
      final confirmed = await TaskApi.getTask(parent.id, expectedAccountId: account);
      if (!confirmed.hasHierarchyRelation || confirmed.parentTaskId != null ||
          confirmed.listId != parent.listId || confirmed.isRepeat) {
        throw StateError('父任务状态已变化');
      }
      return TaskApi.createTask(listId: parent.listId, title: title,
          parentTaskId: parent.id, sortOrder: rank, expectedAccountId: account,
          beforeSend: taskCreationScope == null ? null : _requireTaskCreationScope);
    }, cached);
  }

  Future<void> setParent(Task task, int? target) async {
    final account = await _hierarchyAccount();
    if (task.id <= 0 || (target != null && target <= 0)) {
      throw StateError('请先同步任务身份，再转换父子关系');
    }
    await _cache.requireTaskWriteUnreserved(task.id);
    if (target != null) await _cache.requireTaskWriteUnreserved(target);
    if (task.parentTaskId != null) await _cache.requireTaskWriteUnreserved(task.parentTaskId!);
    var queued = false;
    await _writeThroughVoid(() async {
      final current = await TaskApi.getTask(task.id, expectedAccountId: account);
      if (!current.hasHierarchyRelation || current.parentTaskId != task.parentTaskId) {
        throw StateError('父关系已变化');
      }
      final result = await TaskApi.setParentRelation(task.id,
          parentTaskId: target, expectedParentTaskId: task.parentTaskId,
          expectedAccountId: account, beforeSend: () async {});
      if (result.id != task.id || !result.hasHierarchyRelation ||
          result.parentTaskId != target) throw StateError('父关系回执未确认');
    }, () async {
      await _cache.stageParentRelation(task.id, target, task.parentTaskId);
      queued = true;
      _refreshCacheSoon();
    });
    if (queued) throw const TaskHierarchyPending();
  }

  Future<void> reorderChildren(Task parent, List<Task> expected, List<int> ordered) async {
    final account = await _hierarchyAccount();
    if (parent.id <= 0 || expected.any((t) => t.id <= 0)) {
      throw StateError('请先同步任务身份，再调整整组顺序');
    }
    await _cache.requireTaskWriteUnreserved(parent.id);
    for (final child in expected) {
      await _cache.requireTaskWriteUnreserved(child.id);
    }
    final ranks = {for (final t in expected) t.id: t.sortOrder};
    var queued = false;
    await _writeThroughVoid(() async {
      final current = await TaskApi.getTask(parent.id, expectedAccountId: account);
      if (!current.hasHierarchyRelation || current.parentTaskId != null) {
        throw StateError('父任务状态已变化');
      }
      final result = await TaskApi.reorderChildren(parent.id, expected: ranks,
          orderedIds: ordered, expectedAccountId: account, beforeSend: () async {});
      if (result.length != ordered.length ||
          !List.generate(ordered.length, (i) => result[ordered[i]] == i).every((v) => v)) {
        throw StateError('整组排序回执未确认');
      }
    }, () async {
      await _cache.reorderChildren(parent.id, ordered, expected: ranks);
      queued = true;
      _refreshCacheSoon();
    });
    if (queued) throw const TaskHierarchyPending();
  }

  // Legacy checklist API remains available for compatible clients.
  @override
  Future<List<Subtask>> getSubtasks(int taskId) => ApiService.getSubtasks(taskId);
  @override
  Future<Subtask> createSubtask(int taskId, String title) =>
      ApiService.createSubtask(taskId, title);
  @override
  Future<Subtask> toggleSubtask(int taskId, int subtaskId) =>
      ApiService.toggleSubtask(taskId, subtaskId);
  @override
  Future<void> deleteSubtask(int taskId, int subtaskId) =>
      ApiService.deleteSubtask(taskId, subtaskId);
  @override
  Future<Map<String, int>> getSubtaskProgress(int taskId) =>
      ApiService.getSubtaskProgress(taskId);

  // Tag 暂不开放离线编辑；读取在网络故障时回退到 Cloud Cache。
  @override
  Future<List<Tag>> getTags() =>
      _readThrough(ApiService.getTags, _references.getTags);
  @override
  Future<Tag> createTag({required String name, required String color}) =>
      ApiService.createTag(name: name, color: color);
  @override
  Future<Tag> updateTag({required int id, String? name, String? color}) =>
      ApiService.updateTag(id: id, name: name, color: color);
  @override
  Future<void> deleteTag(int tagId) => ApiService.deleteTag(tagId);
  @override
  Future<List<Task>> getTasksByTag(int tagId) => ApiService.getTasksByTag(tagId);

  @override
  Future<List<Map<String, dynamic>>> getHabits() async {
    await _requireHabitEditorScope();
    final result = await _readThrough(
      () => ApiService.getHabits(expectedAccountId: habitEditorScope?.account),
      () async {
        await _requireHabitEditorScope();
        return _cache.getHabits();
      },
    );
    await _requireHabitEditorScope();
    return result;
  }

  /// Cloud truth plus unsynced account-local notes, never all cached stale hits.
  /// When the server cannot answer, only confirmed cache hits are available.
  Future<({List<Map<String, dynamic>> habits, bool complete})> searchHabits(
    String keyword,
  ) async {
    try {
      final remote = await ApiService.searchHabits(keyword);
      final byId = <int, Map<String, dynamic>>{
        for (final item in remote) item['id'] as int: item,
      };
      var cacheComplete = true;
      try {
        final pending = await _cache.getHabits(
          search: keyword, pendingOnly: true,
        );
        for (final item in pending) {
          final id = item['id'] as int;
          final server = byId[id];
          byId[id] = server == null ? item : {
            ...server,
            if ((item['search_note'] as String? ?? '').isNotEmpty)
              'search_note': item['search_note'],
            if ((item['search_note'] as String? ?? '').isNotEmpty)
              'search_note_at': item['search_note_at'],
          };
        }
      } catch (_) {
        // Remote results remain usable, but pending notes are unconfirmed.
        cacheComplete = false;
      }
      return (
        habits: byId.values.toList(growable: false),
        complete: cacheComplete,
      );
    } catch (error) {
      if (error is! UnsupportedError && !_isTransientNetworkError(error)) {
        rethrow;
      }
      return (
        habits: await _cache.getHabits(search: keyword),
        complete: false,
      );
    }
  }


  @override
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
  }) {
    Future<Map<String, dynamic>> cached() async {
      await _requireHabitEditorScope();
      return _cache.createHabit(
          expectedAccountId: habitEditorScope?.account,
          expectedGeneration: habitEditorScope?.generation,
          name: name,
          icon: icon,
          color: color,
          frequency: frequency,
          scheduleRule: scheduleRule,
          recordType: recordType,
          recordUnit: recordUnit,
          recordTimeLabel: recordTimeLabel,
          allowMultiplePerDay: allowMultiplePerDay,
          goalPeriod: goalPeriod,
          goalMetric: goalMetric,
          goalValue: goalValue,
          targetDays: targetDays,
          systemTagId: systemTagId,
          preferredPeriod: preferredPeriod,
          durationMin: durationMin,
          generateTask: generateTask,
          showCheckinDialog: showCheckinDialog,
          specificTime: specificTime,
          reminderAt: reminderAt,
        );
    }
    if (systemTagId != null && systemTagId < 0) return cached();
    return _writeThrough(
      () async {
        await _requireHabitEditorScope();
        return ApiService.createHabit(
        expectedAccountId: habitEditorScope?.account,
        beforeSend: habitEditorScope == null ? null : _requireHabitEditorScope,
        name: name,
        icon: icon,
        color: color,
        frequency: frequency,
        scheduleRule: scheduleRule,
        recordType: recordType,
        recordUnit: recordUnit,
        recordTimeLabel: recordTimeLabel,
      allowMultiplePerDay: allowMultiplePerDay,
      goalPeriod: goalPeriod,
      goalMetric: goalMetric,
      goalValue: goalValue,
        targetDays: targetDays,
        systemTagId: systemTagId,
        preferredPeriod: preferredPeriod,
        durationMin: durationMin,
        generateTask: generateTask,
        showCheckinDialog: showCheckinDialog,
        specificTime: specificTime,
        reminderAt: reminderAt,
      );
      },
      cached,
    );
  }

  @override
  Future<void> updateHabit(int habitId, Map<String, dynamic> data) {
    final systemTagId = data['system_tag_id'] as int?;
    Future<void> cached() async {
      await _requireHabitEditorScope();
      await _cache.updateHabit(habitId, data,
        expectedAccountId: habitEditorScope?.account,
        expectedGeneration: habitEditorScope?.generation);
    }
    if (habitId < 0 || (systemTagId != null && systemTagId < 0)) {
      return cached();
    }
    return _writeThroughVoid(
      () async {
        await _requireHabitEditorScope();
        await ApiService.updateHabit(habitId, data,
          expectedAccountId: habitEditorScope?.account,
          beforeSend: habitEditorScope == null ? null : _requireHabitEditorScope);
      },
      cached,
    );
  }

  @override
  Future<Map<String, dynamic>> checkInHabit(
    int habitId, {
    String note = '',
    String? date,
    int? durationMin,
    int? countValue,
    String? occurredAt,
    String? period,
    String? clientKey,
    String? occurrenceKey,
    String? confirmedOffScheduleDate,
  }) async {
    await _requireHabitEditorScope();
    Future<Map<String, dynamic>> cached() async {
      await _requireHabitEditorScope();
      return _cache.checkInHabit(
          habitId,
          expectedAccountId: habitEditorScope?.account,
          expectedGeneration: habitEditorScope?.generation,
          note: note,
          date: date,
          durationMin: durationMin,
          countValue: countValue,
          occurredAt: occurredAt,
          period: period,
          clientKey: clientKey,
          occurrenceKey: occurrenceKey,
          confirmedOffScheduleDate: confirmedOffScheduleDate,
        );
    }
    if (habitId < 0) return cached();
    return _writeThrough(
      () async {
        await _requireHabitEditorScope();
        return ApiService.checkInHabit(
        habitId,
        expectedAccountId: habitEditorScope?.account,
        beforeSend: habitEditorScope == null ? null : _requireHabitEditorScope,
        note: note,
        date: date,
        durationMin: durationMin,
        countValue: countValue,
        occurredAt: occurredAt,
        period: period,
        clientKey: clientKey,
        occurrenceKey: occurrenceKey,
        confirmedOffScheduleDate: confirmedOffScheduleDate,
        );
      },
      cached,
    );
  }

  @override
  Future<void> deleteHabitLog(int habitId, int logId) async {
    await _requireHabitEditorScope();
    Future<void> cached() async {
      await _requireHabitEditorScope();
      await _cache.deleteHabitLog(habitId, logId,
          expectedAccountId: habitEditorScope?.account,
          expectedGeneration: habitEditorScope?.generation);
    }
    if (habitId < 0 || logId < 0) {
      await cached();
      return;
    }
    // 幂等 DELETE 可安全离线补交；仅已确定未到达服务器的连接失败降级。
    await _writeThroughVoid(
      () async {
        await _requireHabitEditorScope();
        await ApiService.deleteHabitLog(habitId, logId,
            expectedAccountId: habitEditorScope?.account,
            beforeSend: habitEditorScope == null ? null : _requireHabitEditorScope);
      },
      cached,
    );
  }

  /// 服务端取消打卡当前只能表达“今天”。跨日离线同步会丢失目标日期，
  /// 因此 server-backed Habit 暂不做离线降级；纯离线新建 Habit 可安全撤销本地打卡。
  @override
  Future<Map<String, dynamic>> uncheckInHabit(int habitId) {
    if (habitId < 0) return _cache.uncheckInHabit(habitId);
    return ApiService.uncheckInHabit(habitId);
  }

  // Deletion verification must never interpret an offline cached snapshot
  // as proof that the server has accepted a write. Temporary local habit IDs
  // are authoritative only for their own unsynced local log history.
  Future<Map<String, dynamic>> getHabitLogsForVerification(
    int habitId, {
    String? month,
  }) => habitId < 0
      ? _cache.getHabitLogs(habitId, month: month)
      : ApiService.getHabitLogs(habitId, month: month);

  @override
  Future<Map<String, dynamic>> getHabitLogs(int habitId, {String? month}) {
    if (habitId < 0) return _cache.getHabitLogs(habitId, month: month);
    return _readThrough(
      () => ApiService.getHabitLogs(habitId, month: month),
      () => _cache.getHabitLogs(habitId, month: month),
    );
  }

  @override
  Future<void> deleteHabit(int habitId) {
    if (habitId < 0) return _cache.deleteHabit(habitId);
    return _writeThroughVoid(
      () => ApiService.deleteHabit(habitId),
      () => _cache.deleteHabit(habitId),
    );
  }

  // ObservationTag 暂保持在线编辑；读取可回退到 Cloud Cache。
  @override
  Future<List<Map<String, dynamic>>> getSystemTags() =>
      _readThrough(ApiService.getSystemTags, _references.getSystemTagMaps);
  @override
  Future<Map<String, dynamic>> createSystemTag({
    required String name,
    required String icon,
    required String color,
  }) =>
      ApiService.createSystemTag(name: name, icon: icon, color: color);
  @override
  Future<Map<String, dynamic>> updateSystemTag(
    int id, {
    String? icon,
    String? color,
  }) =>
      ApiService.updateSystemTag(id, icon: icon, color: color);
  @override
  Future<void> deleteSystemTag(int id) => ApiService.deleteSystemTag(id);

  @override
  Future<Map<String, dynamic>> getInbox() => ApiService.getInbox();
  @override
  Future<Task> quickAddToInbox(String title, {int? systemTagId}) =>
      ApiService.quickAddToInbox(title, systemTagId: systemTagId);
  @override
  Future<Task> moveInboxTask(int taskId, int listId) =>
      ApiService.moveInboxTask(taskId, listId);
  @override
  Future<int> getInboxCount() => ApiService.getInboxCount();
}
