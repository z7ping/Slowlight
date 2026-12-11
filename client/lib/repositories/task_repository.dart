import '../models/list_page.dart';
import 'dart:async';

import '../models/task.dart';
import '../services/notification_service.dart';
import '../services/api/task_api.dart';
import '../services/cloud_sync_coordinator.dart';
import 'local_task_repository.dart';
import '../models/subtask.dart';
import '../services/cloud_api_service.dart';
import '../services/data_mode_manager.dart';
import '../services/data_change_events.dart';
import '../services/data_source.dart';
import '../services/local_api_service.dart';

/// 任务 Repository，封装任务相关数据源切换逻辑
///
/// 通过 [ApiDataSource] 抽象层访问数据，自动适配本地模式（SQLite）
/// 和云端模式（Go 后端）。调用者无需关心底层数据源的实现细节。
class TaskRepository {
  final ApiDataSource? _fixedDataSource;

  final ({int generation, int? account})? creationScope;

  TaskRepository({ApiDataSource? dataSource, this.creationScope}) : _fixedDataSource = dataSource;

  void _requireCreationScope() {
    final scope = creationScope;
    if (scope == null) return;
    final mode = DataModeManager();
    if (mode.generation != scope.generation || mode.isCloud != (scope.account != null)) {
      throw const TaskCreateException(message: '账号或数据模式已变化，请重新打开编辑器', confirmedNotCreated: true);
    }
  }

  ApiDataSource get _dataSource {
    _requireCreationScope();
    return _fixedDataSource ?? (DataModeManager().isLocal
        ? LocalApiService() : CloudApiService(taskCreationScope: creationScope));
  }

  // The editor only enables these operations for a Task that advertises
  // the relation protocol. Never bypass an injected test data source.
  void _requireHierarchy(Task task) {
    if (_fixedDataSource != null || !task.hasHierarchyRelation) {
      throw StateError('当前数据源尚未启用父子任务');
    }
  }

  Future<List<Task>> getChildren(Task parent) {
    _requireHierarchy(parent);
    return DataModeManager().isLocal
        ? LocalTaskRepository().getChildren(parent.id)
        : CloudApiService().getChildren(parent);
  }
  Future<Task> createChild(Task parent, String title) {
    _requireCreationScope();
    _requireHierarchy(parent);
    return DataModeManager().isLocal
        ? DataChangeEvents().afterLocalWrite(() => LocalTaskRepository().create(listId: parent.listId, title: title,
            parentTaskId: parent.id))
        : CloudApiService(taskCreationScope: creationScope).createChild(parent, title);
  }
  Future<void> setParent(Task task, int? target) {
    _requireHierarchy(task);
    return DataModeManager().isLocal
        ? DataChangeEvents().afterLocalWrite(() => LocalTaskRepository().setParent(task.id, target, task.parentTaskId))
        : CloudApiService().setParent(task, target);
  }
  Future<void> reorderChildren(Task parent, List<Task> expected, List<int> ordered) {
    _requireHierarchy(parent);
    return DataModeManager().isLocal
        ? DataChangeEvents().afterLocalWrite(() => LocalTaskRepository().reorderChildren(parent.id, expected, ordered))
        : CloudApiService().reorderChildren(parent, expected, ordered);
  }

  // Notifications are derived from the confirmed task receipt. Scheduling
  // failure must never change the outcome of the original Task write.
  Future<Task> _withReminder(Future<Task> Function() write) async {
    final generation = DataModeManager().generation;
    final task = await write();
    if (_fixedDataSource == null && generation == DataModeManager().generation) {
      unawaited(NotificationService().refreshTaskReminder(task, generation: generation));
    }
    return task;
  }

  Future<ListPage<Task>> page(TaskPageQuery query, {ListPageCursor? cursor}) =>
      _dataSource.getTaskPage(query, cursor: cursor);

  Future<List<Task>> getAll() => _dataSource.getAllTasks();
  Future<List<Task>> getTasksByListId(int listId) => _dataSource.getTasks(listId);
  Future<List<Task>> getTodayTasks() => _dataSource.getTodayTasks();
  Future<List<Task>> getCompletedTasks() => _dataSource.getCompletedTasks();
  Future<List<Task>> getTasksForMonth(int year, int month) =>
      _dataSource.getTasksForMonth(year, month);
  Future<List<Task>> search(String query) => _dataSource.searchTasks(query);

  Future<Task> create({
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
  }) =>
      _withReminder(() => _dataSource.createTask(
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
      ));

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
  }) =>
      _withReminder(() => _dataSource.updateTask(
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
      ));

  Future<Task> setCancellation(Task task) => _withReminder(() async {
    if (DataModeManager().isLocal) {
      return DataChangeEvents().afterLocalWrite(() => LocalTaskRepository().setCancellation(task));
    }
    if (task.id <= 0 || task.updatedAt == null) {
      throw const TaskCancellationUnavailable();
    }
    final updated = await TaskApi.setCancellation(task);
    unawaited(CloudSyncCoordinator().syncNow());
    return updated;
  });

  Future<Task> completeTask(int taskId) => _withReminder(() => _dataSource.completeTask(taskId));
  Future<Task> setTaskCompletion(int taskId, {
    required bool completed,
    required bool expectedCompleted,
    DateTime? expectedCompletedAt,
  }) => _withReminder(() => _dataSource.setTaskCompletion(
    taskId,
    completed: completed,
    expectedCompleted: expectedCompleted,
    expectedCompletedAt: expectedCompletedAt,
  ));
  Future<Task> postponeTask(int taskId) => _withReminder(() => _dataSource.postponeTask(taskId));
  Future<Task> restorePostponedDueDate(int taskId, {
    required DateTime expectedDueDate,
    DateTime? originalDueDate,
  }) => _withReminder(() => _dataSource.restorePostponedDueDate(
    taskId,
    expectedDueDate: expectedDueDate,
    originalDueDate: originalDueDate,
  ));
  Future<void> deleteTask(int taskId) async {
    final generation = DataModeManager().generation;
    await _dataSource.deleteTask(taskId);
    if (_fixedDataSource == null && generation == DataModeManager().generation) {
      unawaited(NotificationService().cancelTaskReminder(taskId, generation: generation));
    }
  }

  Future<List<Subtask>> getSubtasks(int taskId) => _dataSource.getSubtasks(taskId);
  Future<Subtask> createSubtask(int taskId, String title) =>
      _dataSource.createSubtask(taskId, title);
  Future<Subtask> toggleSubtask(int taskId, int subtaskId) =>
      _dataSource.toggleSubtask(taskId, subtaskId);
  Future<void> deleteSubtask(int taskId, int subtaskId) =>
      _dataSource.deleteSubtask(taskId, subtaskId);
  Future<Map<String, int>> getSubtaskProgress(int taskId) =>
      _dataSource.getSubtaskProgress(taskId);
}
