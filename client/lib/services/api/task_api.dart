import '../../models/list_page.dart';
import 'dart:convert';
import 'package:http/http.dart' as http;
import '../http_util.dart';
import '../../models/task.dart';
import '../../utils/local_time_boundary.dart';
import '../../repositories/local_task_repository.dart';
import '../api_service.dart';
import '../data_mode_manager.dart';
import '../local_api_service.dart';

/// 创建任务的结构化 HTTP 失败，不回显原始数据库响应。
class TaskCreateException implements Exception {
  const TaskCreateException({
    required this.message,
    required this.confirmedNotCreated,
  });

  final String message;
  final bool confirmedNotCreated;

  factory TaskCreateException.fromResponse(http.Response response) {
    String? code;
    try {
      final body = json.decode(response.body);
      if (body is Map<String, dynamic>) code = body['code'] as String?;
    } catch (_) {
      // 代理可能返回 HTML；不显示不可信的响应体。
    }
    final status = response.statusCode;
    final confirmed = status == 400 || status == 401 || status == 403 ||
        status == 404 || status == 409 || status == 422 ||
        (status == 500 && code == 'task_create_db_error');
    final message = switch (status) {
      400 || 422 => '任务信息无效，请检查后重试',
      401 => '登录已失效，请重新登录',
      403 => '无权创建任务',
      404 => '目标清单不存在，请刷新后重试',
      409 => '任务数据冲突，请刷新后重试',
      500 when code == 'task_create_db_error' => '任务保存失败，请稍后重试',
      _ => '服务暂时无法完成创建请求',
    };
    return TaskCreateException(
      message: message,
      confirmedNotCreated: confirmed,
    );
  }

  @override
  String toString() => message;
}

/// A rejected update is different from a request with an unknown result.
/// Only an explicit 4xx rejection proves the server did not apply the edit.
class TaskUpdateException implements Exception {
  const TaskUpdateException({
    required this.message,
    required this.confirmedNotUpdated,
  });

  final String message;
  final bool confirmedNotUpdated;

  factory TaskUpdateException.fromResponse(http.Response response) {
    final status = response.statusCode;
    final rejected = status == 400 || status == 401 || status == 403 ||
        status == 404 || status == 409 || status == 422;
    final message = switch (status) {
      400 || 422 => '任务信息无效，请检查后重试',
      401 => '登录已失效，请重新登录',
      403 => '无权修改任务',
      404 => '任务或清单已不存在，请刷新后核对',
      409 => '任务数据冲突，请刷新后核对',
      _ => '任务修改结果未确认，请核对后再操作',
    };
    return TaskUpdateException(
      message: message,
      confirmedNotUpdated: rejected,
    );
  }

  @override
  String toString() => message;
}

class TaskMissingException implements Exception {
  const TaskMissingException();
  @override
  String toString() => '任务已不存在';
}

/// 任务相关 API。
///
/// Data Mode 只决定数据来源：Local 直接落 SQLite，Cloud 调 Slowlight Server。
class TaskApi {
  static final _localApi = LocalApiService();
  static final _localTaskRepo = LocalTaskRepository();

  /// 获取单个任务
  static Future<Task> getTask(int taskId, {int? expectedAccountId}) async {
    if (DataModeManager().isLocal) {
      if (expectedAccountId != null) throw StateError('云端同步已取消');
      return _localApi.getTask(taskId);
    }
    final headers = await ApiService.authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('${ApiService.baseUrl}/tasks/$taskId'),
      headers: headers,
      expectedAccountId: expectedAccountId,
    ).timeout(ApiService.getTimeout);
    if (response.statusCode == 200) {
      return Task.fromJson(json.decode(response.body));
    }
    if (response.statusCode == 404) {
      // Only the authenticated task handler's structured absence is evidence
      // of deletion; a proxy/unsupported route's 404 is inconclusive.
      try {
        final body = jsonDecode(response.body);
        if (body is Map && body['error'] == '任务不存在') {
          throw const TaskMissingException();
        }
      } on FormatException {
        // Unstructured error is not authoritative.
      }
    }
    throw Exception('获取任务失败');
  }

  /// 获取任务列表
  static Future<List<Task>> getTasks(int listId, {int? expectedAccountId}) async {
    if (DataModeManager().isLocal) {
      if (expectedAccountId != null) throw StateError('云端同步已取消');
      return _localApi.getTasks(listId);
    }
    final headers = await ApiService.authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('${ApiService.baseUrl}/lists/$listId/tasks?include_cancelled=true'),
      headers: headers, expectedAccountId: expectedAccountId,
    ).timeout(ApiService.getTimeout);
    if (response.statusCode == 200) {
      final List<dynamic> data = json.decode(response.body);
      return data.map((json) => Task.fromJson(json)).toList();
    }
    throw Exception('获取任务失败');
  }

  /// 创建任务
  static Future<Task> createTask({
    required int listId,
    required String title,
    int? parentTaskId,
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
    int? expectedAccountId, Future<void> Function()? beforeSend,
  }) async {
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    if (parentTaskId != null &&
        (parentTaskId <= 0 || expectedAccountId == null ||
          !DataModeManager().isCloud)) {
      throw StateError('父任务云端身份尚未确认');
    }
    if (DataModeManager().isLocal) {
      return _localTaskRepo.create(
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
    }

    final headers = await ApiService.authHeaders();
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    final body = <String, dynamic>{
      'list_id': listId,
      if (parentTaskId != null) 'parent_task_id': parentTaskId,
      if (sortOrder != null) 'sort_order': sortOrder,
      'title': title,
      'description': description,
      'priority': priority,
      'due_date': dueDate == null ? null : LocalTimeBoundary.dateKey(dueDate),
      'due_time': dueTime,
      'repeat_type': repeatType,
      'repeat_interval': repeatInterval,
      'repeat_days': repeatDays,
      'reminder_at': reminderAt?.toUtc().toIso8601String(),
      'reminder_advance_minutes': reminderAdvanceMinutes,
      'task_type': taskType,
      'mood_before': moodBefore,
      'mood_after': moodAfter,
      'is_milestone': isMilestone,
      'related_quest_id': relatedQuestId,
      'obsidian_link': obsidianLink,
      'output_level': outputLevel,
    };
    if (tagIds != null && tagIds.isNotEmpty) body['tag_ids'] = tagIds;
    if (systemTagId != null) body['system_tag_id'] = systemTagId;

    final response = await HttpUtil.post(
      Uri.parse('${ApiService.baseUrl}/tasks'),
      headers: headers, expectedAccountId: expectedAccountId, beforeSend: beforeSend,
      body: json.encode(body),
    ).timeout(const Duration(seconds: 15));
    if (response.statusCode == 201) {
      final created = Task.fromJson(json.decode(response.body));
      if (parentTaskId != null &&
          (created.id <= 0 || !created.hasHierarchyRelation ||
           created.parentTaskId != parentTaskId ||
           created.listId != listId)) {
        // A 201 from a legacy/downgraded server is not proof of hierarchy.
        // The ordinary queue must retain its sent/unknown checkpoint.
        throw const FormatException('子任务创建回执关系未确认');
      }
      return created;
    }
    throw TaskCreateException.fromResponse(response);
  }

  /// 更新任务
  static Future<Task> updateTask({
    required int taskId,
    required int listId,
    required String title,
    int? preserveParentTaskId,
    bool preserveRoot = false,
    int? expectedGroupListId,
    List<int>? expectedChildIds,
    int? sortOrder,
    int? expectedSortOrder,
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
    int? expectedAccountId, Future<void> Function()? beforeSend,
  }) async {
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    if ((preserveRoot || preserveParentTaskId != null) &&
        ((preserveParentTaskId != null && preserveParentTaskId <= 0) ||
            (preserveRoot && preserveParentTaskId != null) ||
            expectedAccountId == null || !DataModeManager().isCloud)) {
      throw StateError('子任务云端身份尚未确认');
    }
    if ((expectedGroupListId == null) != (expectedChildIds == null) ||
        (expectedChildIds != null && (!preserveRoot || expectedChildIds.isEmpty ||
            expectedChildIds.any((id) => id <= 0) ||
            expectedChildIds.toSet().length != expectedChildIds.length))) {
      throw StateError('整组操作缺少原清单或子任务范围');
    }
    if ((sortOrder == null) != (expectedSortOrder == null) ||
        (sortOrder != null && preserveParentTaskId == null)) {
      throw StateError('子任务排序缺少原父任务或原排序值');
    }
    if (DataModeManager().isLocal) {
      return _localTaskRepo.update(
        id: taskId,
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
    }

    final headers = await ApiService.authHeaders();
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    final body = <String, dynamic>{
      'list_id': listId,
      if (preserveRoot || preserveParentTaskId != null) ...{
        'parent_task_id': preserveParentTaskId,
        'expected_parent_task_id': preserveParentTaskId,
      },
      if (sortOrder != null) ...{
        'sort_order': sortOrder,
        'expected_sort_order': expectedSortOrder,
      },
      if (expectedGroupListId != null) ...{
        'expected_group_list_id': expectedGroupListId,
        'expected_child_ids': expectedChildIds,
      },
      'title': title,
      'description': description,
      'priority': priority,
      'due_date': dueDate == null ? null : LocalTimeBoundary.dateKey(dueDate),
      'due_time': dueTime,
      'repeat_type': repeatType,
      'repeat_interval': repeatInterval,
      'repeat_days': repeatDays,
      'reminder_at': reminderAt?.toUtc().toIso8601String(),
      'reminder_advance_minutes': reminderAdvanceMinutes,
      'task_type': taskType,
      'mood_before': moodBefore,
      'mood_after': moodAfter,
      'is_milestone': isMilestone,
      'related_quest_id': relatedQuestId,
      'obsidian_link': obsidianLink,
      'output_level': outputLevel,
    };
    if (tagIds != null) body['tag_ids'] = tagIds;
    if (systemTagId != null) body['system_tag_id'] = systemTagId;

    final response = await HttpUtil.put(
      Uri.parse('${ApiService.baseUrl}/tasks/$taskId'),
      headers: headers, expectedAccountId: expectedAccountId, beforeSend: beforeSend,
      body: json.encode(body),
    ).timeout(ApiService.postTimeout);
    if (response.statusCode == 200) {
      final updated = Task.fromJson(json.decode(response.body));
      if ((preserveRoot || preserveParentTaskId != null) &&
          (updated.id != taskId || !updated.hasHierarchyRelation ||
           updated.parentTaskId != preserveParentTaskId ||
           updated.listId != listId ||
           (sortOrder != null && updated.sortOrder != sortOrder))) {
        throw const FormatException('子任务修改回执未确认');
      }
      return updated;
    }
    throw TaskUpdateException.fromResponse(response);
  }

  /// Complete sibling rank CAS; one Task PUT commits the entire group.
  static Future<Map<int, int>> reorderChildren(int parentId, {
    required Map<int, int> expected,
    required List<int> orderedIds,
    required int expectedAccountId,
    required Future<void> Function() beforeSend,
  }) async {
    if (!DataModeManager().isCloud || parentId <= 0) {
      throw StateError('父任务云端身份尚未确认');
    }
    final headers = await ApiService.authHeaders();
    final response = await HttpUtil.put(
      Uri.parse('${ApiService.baseUrl}/tasks/$parentId'),
      headers: headers, expectedAccountId: expectedAccountId,
      beforeSend: beforeSend,
      body: json.encode({'children_order': {
        'expected': expected.entries.map((e) =>
            {'id': e.key, 'sort_order': e.value}).toList(),
        'ordered_ids': orderedIds,
      }}),
    ).timeout(ApiService.postTimeout);
    if (response.statusCode != 200) {
      throw TaskUpdateException.fromResponse(response);
    }
    final body = jsonDecode(response.body);
    if (body is! Map || body['parent_task_id'] != parentId ||
        body['children_order'] is! List) {
      throw const FormatException('整组排序回执未确认');
    }
    final ranks = <int, int>{};
    for (final row in body['children_order'] as List) {
      if (row is! Map || row['id'] is! int || row['sort_order'] is! int ||
          ranks.containsKey(row['id'])) {
        throw const FormatException('整组排序回执无效');
      }
      ranks[row['id'] as int] = row['sort_order'] as int;
    }
    return ranks;
  }

  /// Relation-only CAS. The caller must confirm hierarchy capability with a
  /// Task read before sending, and retain the exact intent on a lost receipt.
  static Future<Task> setParentRelation(int taskId, {
    required int? parentTaskId,
    required int? expectedParentTaskId,
    required int expectedAccountId,
    required Future<void> Function() beforeSend,
  }) async {
    if (!DataModeManager().isCloud || taskId <= 0 ||
        (parentTaskId != null && parentTaskId <= 0) ||
        (expectedParentTaskId != null && expectedParentTaskId <= 0)) {
      throw StateError('云端父子任务身份尚未确认');
    }
    final headers = await ApiService.authHeaders();
    final response = await HttpUtil.put(
      Uri.parse('${ApiService.baseUrl}/tasks/$taskId'),
      headers: headers,
      expectedAccountId: expectedAccountId,
      beforeSend: beforeSend,
      body: json.encode({
        'parent_task_id': parentTaskId,
        'expected_parent_task_id': expectedParentTaskId,
      }),
    ).timeout(ApiService.postTimeout);
    if (response.statusCode == 200) {
      return Task.fromJson(json.decode(response.body));
    }
    throw TaskUpdateException.fromResponse(response);
  }

  /// 删除任务
  static Future<void> deleteTask(int taskId, {int? expectedAccountId,
      int? expectedParentTaskId, int? expectedGroupListId,
      List<int>? expectedChildIds, Future<void> Function()? beforeSend}) async {
    if ((expectedGroupListId == null) != (expectedChildIds == null) ||
        (expectedChildIds != null && (expectedParentTaskId != null ||
            expectedAccountId == null || expectedChildIds.isEmpty ||
            expectedChildIds.any((id) => id <= 0)))) {
      throw StateError('整组删除缺少确认范围');
    }
    if (expectedParentTaskId != null &&
        (expectedParentTaskId <= 0 || expectedAccountId == null || !DataModeManager().isCloud)) {
      throw StateError('子任务删除缺少确认身份');
    }
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    if (DataModeManager().isLocal) {
      return _localApi.deleteTask(taskId);
    }
    final headers = await ApiService.authHeaders();
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    final uri = Uri.parse('${ApiService.baseUrl}/tasks/$taskId');
    final response = await HttpUtil.delete(
      uri.replace(queryParameters: {
        if (expectedParentTaskId != null) 'expected_parent_task_id': expectedParentTaskId.toString(),
        if (expectedGroupListId != null) 'expected_group_list_id': expectedGroupListId.toString(),
      }),
      body: expectedChildIds == null ? null : jsonEncode({'expected_child_ids': expectedChildIds}),
      headers: headers, expectedAccountId: expectedAccountId, beforeSend: beforeSend,
    ).timeout(ApiService.getTimeout);
    if (response.statusCode != 200) throw TaskUpdateException.fromResponse(response);
  }

  /// 获取今日任务
  static Future<List<Task>> getTodayTasks() async {
    if (DataModeManager().isLocal) return _localApi.getTodayTasks();
    final headers = await ApiService.authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('${ApiService.baseUrl}/tasks/today'),
      headers: headers,
    ).timeout(ApiService.getTimeout);
    if (response.statusCode == 200) {
      final List<dynamic> data = json.decode(response.body);
      return data.map((json) => Task.fromJson(json)).toList();
    }
    throw Exception('获取今日任务失败');
  }

  /// 完成/取消完成任务。云端端点当前是 toggle；本地只用于完成。
  static Future<Task> completeTask(int taskId, {int? expectedAccountId}) async {
    if (DataModeManager().isLocal) {
      if (expectedAccountId != null) throw StateError('云端同步已取消');
      return _localApi.completeTask(taskId);
    }
    final headers = await ApiService.authHeaders();
    final response = await HttpUtil.patch(
      Uri.parse('${ApiService.baseUrl}/tasks/$taskId/complete'),
      headers: headers, expectedAccountId: expectedAccountId,
    );
    if (response.statusCode == 200) {
      return Task.fromJson(json.decode(response.body));
    }
    throw Exception('完成任务失败');
  }

  /// Atomic conditional completion through the existing /complete endpoint.
  /// No-body PATCH is legacy toggle; these explicit requests cannot invert
  /// an already-changed task.
  static Future<Task> setTaskCompletion(int taskId, {
    required bool completed,
    required bool expectedCompleted,
    DateTime? expectedCompletedAt,
    int? expectedAccountId,
    Future<void> Function()? beforeSend,
  }) async {
    if (DataModeManager().isLocal) {
      if (expectedAccountId != null) throw StateError('云端同步已取消');
      return _localApi.setTaskCompletion(
        taskId,
        completed: completed,
        expectedCompleted: expectedCompleted,
        expectedCompletedAt: expectedCompletedAt,
      );
    }
    final headers = await ApiService.authHeaders();
    final response = await HttpUtil.patch(
      Uri.parse('${ApiService.baseUrl}/tasks/$taskId/complete'),
      headers: headers,
      expectedAccountId: expectedAccountId,
      beforeSend: beforeSend,
      body: json.encode({
        'is_completed': completed,
        'expected_completed': expectedCompleted,
        if (expectedCompleted)
          'expected_completed_at': expectedCompletedAt?.toUtc().toIso8601String(),
      }),
    ).timeout(ApiService.postTimeout);
    if (response.statusCode == 200) {
      return Task.fromJson(json.decode(response.body));
    }
    if (response.statusCode == 409) {
      throw StateError('任务状态已变化，请刷新后重试');
    }
    throw Exception('任务完成状态更新失败：${response.statusCode}');
  }

  static Future<Task> setCancellation(Task task) async {
    final headers = await ApiService.authHeaders();
    final response = await HttpUtil.patch(
      Uri.parse('${ApiService.baseUrl}/tasks/${task.id}/cancellation'),
      headers: headers,
      body: json.encode({
        'is_cancelled': !task.isCancelled,
        'expected_updated_at': task.updatedAt?.toUtc().toIso8601String(),
      }),
    ).timeout(ApiService.postTimeout);
    if (response.statusCode != 200) {
      throw TaskUpdateException.fromResponse(response);
    }
    final updated = Task.fromJson(json.decode(response.body));
    if (updated.id != task.id || updated.isCompleted ||
        updated.isCancelled == task.isCancelled || updated.updatedAt == null) {
      throw StateError('任务状态回执无法确认');
    }
    return updated;
  }

  /// 顺延任务
  static Future<Task> postponeTask(int taskId, {int? expectedAccountId}) async {
    if (DataModeManager().isLocal) {
      if (expectedAccountId != null) throw StateError('云端同步已取消');
      return _localApi.postponeTask(taskId);
    }
    final headers = await ApiService.authHeaders();
    final response = await HttpUtil.patch(
      Uri.parse('${ApiService.baseUrl}/tasks/$taskId/postpone'),
      headers: headers, expectedAccountId: expectedAccountId,
    );
    if (response.statusCode == 200) {
      return Task.fromJson(json.decode(response.body));
    }
    throw Exception('顺延任务失败');
  }

  /// Conditional due-date-only undo, reusing the existing partial PUT endpoint.
  /// The server performs compare-and-set so a newer date edit wins.
  static Future<Task> restorePostponedDueDate(
    int taskId, {
    required DateTime expectedDueDate,
    DateTime? originalDueDate,
  }) async {
    if (DataModeManager().isLocal) {
      return _localApi.restorePostponedDueDate(
        taskId,
        expectedDueDate: expectedDueDate,
        originalDueDate: originalDueDate,
      );
    }
    final headers = await ApiService.authHeaders();
    final response = await HttpUtil.put(
      Uri.parse('${ApiService.baseUrl}/tasks/$taskId'),
      headers: headers,
      body: json.encode({
        // Conditional compare-and-set uses the same civil-date wire format
        // as create/update; converting to the device's UTC offset breaks it.
        'expected_due_date': LocalTimeBoundary.dateKey(expectedDueDate),
        'due_date': originalDueDate == null
            ? null
            : LocalTimeBoundary.dateKey(originalDueDate),
      }),
    ).timeout(ApiService.postTimeout);
    if (response.statusCode == 200) {
      return Task.fromJson(json.decode(response.body));
    }
    if (response.statusCode == 409) {
      throw StateError('任务日期已变化，无法撤销顺延');
    }
    throw TaskUpdateException.fromResponse(response);
  }

  /// 搜索任务
  static Future<List<Task>> searchTasks(String query) async {
    if (DataModeManager().isLocal) return _localApi.searchTasks(query);
    if (query.trim().isEmpty) return [];
    final headers = await ApiService.authHeaders();
    final uri = Uri.parse('${ApiService.baseUrl}/tasks/search')
        .replace(queryParameters: {'q': query, 'include_cancelled': 'true'});
    final response =
        await HttpUtil.get(uri, headers: headers).timeout(ApiService.getTimeout);
    if (response.statusCode == 200) {
      final List<dynamic> data = json.decode(response.body);
      return data.map((json) => Task.fromJson(json)).toList();
    }
    throw Exception('搜索失败');
  }

  /// 获取某月任务
  static Future<List<Task>> getTasksForMonth(int year, int month) async {
    if (DataModeManager().isLocal) {
      return _localApi.getTasksForMonth(year, month);
    }
    final headers = await ApiService.authHeaders();
    final listsResponse = await HttpUtil.get(
      Uri.parse('${ApiService.baseUrl}/lists'),
      headers: headers,
    ).timeout(ApiService.getTimeout);
    if (listsResponse.statusCode != 200) throw Exception('获取清单失败');
    final List<dynamic> lists = json.decode(listsResponse.body);
    final allTasks = <Task>[];
    for (final list in lists) {
      final tasksResponse = await HttpUtil.get(
        Uri.parse('${ApiService.baseUrl}/lists/${list['id']}/tasks'),
        headers: headers,
      ).timeout(ApiService.getTimeout);
      if (tasksResponse.statusCode == 200) {
        final List<dynamic> data = json.decode(tasksResponse.body);
        allTasks.addAll(data.map((j) => Task.fromJson(j)));
      }
    }
    return allTasks.where((t) {
      final d = t.dueDate;
      if (d == null) return false;
      // due_date is already normalized to a civil date by Task.fromJson.
      return d.year == year && d.month == month;
    }).toList();
  }

  /// 获取已完成任务
  static Future<List<Task>> getCompletedTasks() async {
    if (DataModeManager().isLocal) return _localApi.getCompletedTasks();
    final headers = await ApiService.authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('${ApiService.baseUrl}/tasks/completed'),
      headers: headers,
    ).timeout(ApiService.getTimeout);
    if (response.statusCode == 200) {
      final List<dynamic> data = json.decode(response.body);
      return data.map((json) => Task.fromJson(json)).toList();
    }
    throw Exception('获取已完成任务失败');
  }

  /// Explicit bounded endpoint; do not enumerate lists or fall back to getAllTasks.
  static Future<ListPage<Task>> getTaskPage(TaskPageQuery query, String scope,
      int account, {ListPageCursor? cursor}) async {
    if (!DataModeManager().isCloud || (query.listId != null && query.listId! < 0)) {
      throw StateError('云端分页查询无效');
    }
    cursor?.requireScope(scope, ListPageSource.cloud);
    final uri = Uri.parse('${ApiService.baseUrl}/tasks').replace(
      queryParameters: {...query.parameters, if (cursor != null) 'cursor': cursor.token});
    final response = await HttpUtil.get(uri, headers: await ApiService.authHeaders(),
      expectedAccountId: account).timeout(ApiService.getTimeout);
    if (response.statusCode != 200) throw StateError('读取任务分页失败（HTTP ${response.statusCode}）');
    return ListPage.decode<Task>(Map<String, dynamic>.from(jsonDecode(response.body)),
      'items', query.limit, scope, Task.fromJson);
  }

  /// 获取所有任务
  static Future<List<Task>> getAllTasks({bool requireComplete = false, int? expectedAccountId}) async {
    if (DataModeManager().isLocal) {
      if (expectedAccountId != null) throw StateError('云端同步已取消');
      return _localApi.getAllTasks();
    }
    final headers = await ApiService.authHeaders();
    final listsResponse = await HttpUtil.get(
      Uri.parse('${ApiService.baseUrl}/lists'),
      headers: headers,
      expectedAccountId: expectedAccountId,
    ).timeout(ApiService.getTimeout);
    if (listsResponse.statusCode != 200) throw Exception('获取清单失败');
    final List<dynamic> lists = json.decode(listsResponse.body);
    final allTasks = <Task>[];
    for (final list in lists) {
      try {
        final tasksResponse = await HttpUtil.get(
          Uri.parse('${ApiService.baseUrl}/lists/${list['id']}/tasks?include_cancelled=true'),
          headers: headers,
          expectedAccountId: expectedAccountId,
        ).timeout(ApiService.getTimeout);
        if (tasksResponse.statusCode == 200) {
          final List<dynamic> data = json.decode(tasksResponse.body);
          allTasks.addAll(data.map((j) => Task.fromJson(j)));
        } else if (requireComplete) {
          throw StateError('清单任务读取失败（HTTP ${tasksResponse.statusCode}）');
        }
      } catch (_) {
        if (requireComplete) rethrow;
        // 普通浏览仍保留其他清单的结果。
      }
    }
    return allTasks;
  }
}
