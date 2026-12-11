import '../models/habit_log.dart';
import '../models/list_page.dart';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'http_util.dart';
import '../models/subtask.dart';
import '../models/habit_checkin_error.dart';
import '../models/todo_list.dart';
import '../models/task.dart';
import '../models/tag.dart';
import '../utils/habit_record_key.dart';
import 'auth_service.dart';
import 'data_mode_manager.dart';
import 'local_api_service.dart';
import 'review_local_service.dart';
import 'api/task_api.dart';

class DailyTodoRequestRejected implements Exception {
  final String message;
  final Map<String, dynamic>? result;
  final Map<String, dynamic>? previewSummary;
  final List<Map<String, dynamic>>? fields;
  const DailyTodoRequestRejected(this.message, this.result, {this.previewSummary, this.fields});
  @override
  String toString() => message;
}

class MigrationCommitRejected implements Exception {
  final String message;
  const MigrationCommitRejected(this.message);
  @override
  String toString() => message;
}

final _localApi = LocalApiService();

class ApiService {
  static const Duration _getTimeout = Duration(seconds: 8);
  static const Duration _postTimeout = Duration(seconds: 15);
  static const String baseUrl = String.fromEnvironment("SERVER_URL",
      defaultValue: "http://localhost:8080/api");

  // Production builds must explicitly opt into HTTPS and inject SERVER_URL.
  // Self-hosted localhost development keeps the existing HTTP workflow.
  static const bool requireCloudHttps =
      bool.fromEnvironment('SLOWLIGHT_REQUIRE_HTTPS', defaultValue: false);

  static void validateCloudEndpoint({String? url, bool? requireHttps}) {
    final target = Uri.tryParse(url ?? baseUrl);
    if (target == null || !target.hasAuthority ||
        (target.scheme != 'http' && target.scheme != 'https')) {
      throw StateError('云端服务地址无效，请检查 SERVER_URL');
    }
    if ((requireHttps ?? requireCloudHttps) && target.scheme != 'https') {
      throw StateError('正式云端连接必须使用 HTTPS，请检查 SERVER_URL');
    }
  }


  // Public accessors for sub-API modules (e.g. TaskApi)
  static Duration get getTimeout => _getTimeout;
  static Duration get postTimeout => _postTimeout;
  static Future<Map<String, String>> Function() get authHeaders => _authHeaders;

  /// 获取认证 headers
  static Future<Map<String, String>> _authHeaders() async {
    final headers = <String, String>{'Content-Type': 'application/json'};
    final token = await AuthService.getTokenForRequest();
    if (token != null) {
      headers['Authorization'] = 'Bearer $token';
    }
    return headers;
  }

  /// 只读认证端点，沿用统一 HTTP、JWT 和超时入口。
  static Future<Map<String, dynamic>> get(String path) async {
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl$path'),
      headers: await _authHeaders(),
    ).timeout(_getTimeout);
    if (response.statusCode != 200) {
      throw StateError('读取账号信息失败（HTTP ${response.statusCode}）');
    }
    final data = json.decode(response.body);
    if (data is! Map<String, dynamic>) {
      throw const FormatException('账号响应格式无效');
    }
    return data;
  }

  /// OAuth 结果先经受保护接口核验，再允许覆盖设备上的现有 JWT。
  /// 只检查新 JWT，不读取或修改当前登录态；失败时可靠轮询仍可再次领取结果。
  static Future<void> verifyOAuthCredential(
    String candidateToken,
    int expectedUserId,
  ) async {
    validateCloudEndpoint();
    if (candidateToken.isEmpty || expectedUserId <= 0) {
      throw StateError('GitHub 登录凭据或账号无效');
    }
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/auth/profile'),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $candidateToken',
      },
    ).timeout(_getTimeout);
    if (response.statusCode != 200) {
      if (response.statusCode == 401) {
        throw StateError('GitHub 已授权，但云端拒绝新登录凭据（HTTP 401）；原登录状态未被覆盖，请重新检查授权');
      }
      throw StateError('核验 GitHub 登录凭据失败（HTTP ${response.statusCode}），请重试检查授权');
    }
    final data = json.decode(response.body);
    if (data is! Map<String, dynamic> || data['id'] != expectedUserId) {
      throw StateError('GitHub 登录账号校验失败，原登录状态未被覆盖');
    }
  }

  /// 认证资料更新（PATCH）；沿用统一网络日志脱敏与超时。
  static Future<Map<String, dynamic>> patchAccountProfile(
    Map<String, dynamic> body,
  ) async {
    final response = await HttpUtil.patch(
      Uri.parse('$baseUrl/auth/profile'),
      headers: await _authHeaders(),
      body: json.encode(body),
    ).timeout(_postTimeout);
    final data = json.decode(response.body);
    if (data is! Map<String, dynamic>) {
      throw const FormatException('账号更新响应无效');
    }
    if (response.statusCode != 200) {
      throw StateError(data['error']?.toString() ?? '修改个人信息失败');
    }
    return data;
  }

  /// 通用 POST 请求（用于登录/注册）
  static Future<Map<String, dynamic>> post(
    String path, {
    required Map<String, dynamic> body,
    bool authenticated = false,
  }) async {
    final response = await HttpUtil.post(
      Uri.parse('$baseUrl$path'),
      headers: authenticated
          ? await _authHeaders()
          : {'Content-Type': 'application/json'},
      body: json.encode(body),
    ).timeout(_postTimeout);
    final data = json.decode(response.body);
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return data;
    }
    throw Exception(data['error'] ?? '请求失败');
  }

  /// Daily TODO uses its own target and longer bounded remote I/O window.
  /// A transport failure during execute is not a confirmed remote failure.
  static Future<Map<String, dynamic>> dailyTodoRequest(
    String operation, {
    Map<String, dynamic>? body,
    Map<String, String>? query,
  }) async {
    validateCloudEndpoint();
    final generation = DataModeManager().generation;
    final owner = (await AuthService.getUser())?.id;
    final requested = query?['account_id'];
    if (owner == null || owner <= 0 ||
        (requested != null && requested != '$owner')) {
      throw StateError('每日 TODO 原账号未确认');
    }
    Future<void> verify() async {
      final user = await AuthService.getUser();
      if (!DataModeManager().isCloud ||
          DataModeManager().generation != generation || user?.id != owner) {
        throw StateError('每日 TODO 账号或数据模式已变化');
      }
    }
    await verify();
    const reads = {'workspace', 'records'};
    const writes = {
      'inspect', 'config', 'preview', 'execute', 'auto', 'reconcile',
      'recover', 'templates',
    };
    if (!reads.contains(operation) && !writes.contains(operation)) {
      throw ArgumentError('不支持的每日 TODO 操作');
    }
    final uri = Uri.parse('$baseUrl/feishu/daily-todo/$operation')
        .replace(queryParameters: {...?query, 'account_id': '$owner'});
    final headers = await _authHeaders();
    await verify();
    final timeout = Duration(seconds: operation == 'execute' ? 250 : 100);
    final response = reads.contains(operation)
        ? await HttpUtil.get(uri, headers: headers, expectedAccountId: owner, timeout: timeout)
        : await HttpUtil.post(uri, headers: headers,
            body: jsonEncode(body ?? const <String, dynamic>{}),
            expectedAccountId: owner, beforeSend: verify,
            timeout: timeout);
    await verify();
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('每日 TODO 响应格式无效');
    }
    if (response.statusCode == 200) return decoded;
    throw DailyTodoRequestRejected(
      decoded['error']?.toString() ?? '每日 TODO 请求未完成',
      decoded['result'] is Map
          ? Map<String, dynamic>.from(decoded['result'] as Map)
          : null,
      previewSummary: decoded['preview_summary'] is Map
          ? Map<String, dynamic>.from(decoded['preview_summary'] as Map) : null,
      fields: decoded['fields'] is List
          ? (decoded['fields'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : null,
    );
  }

  /// 迁移预览只进行云端比对，不会写入任何记录。
  static Future<Map<String, dynamic>> previewMigration(
    Map<String, dynamic> snapshot, {
    int? expectedAccountId,
    Future<void> Function()? beforeSend,
  }) async {
    final response = await HttpUtil.post(
      Uri.parse('$baseUrl/migration/preview'),
      headers: await _authHeaders(),
      expectedAccountId: expectedAccountId,
      beforeSend: beforeSend,
      body: json.encode(snapshot),
    ).timeout(_postTimeout);
    final data = json.decode(response.body) as Map<String, dynamic>;
    if (response.statusCode == 200) return data;
    throw Exception(data['error'] ?? '迁移预览失败');
  }

  static Future<Map<String, dynamic>> executeMigration(
    Map<String, dynamic> snapshot, {
    int? expectedAccountId,
    Future<void> Function()? beforeSend,
  }) async {
    final response = await HttpUtil.post(
      Uri.parse('$baseUrl/migration/execute'),
      headers: await _authHeaders(),
      expectedAccountId: expectedAccountId,
      beforeSend: beforeSend,
      body: json.encode(snapshot),
    ).timeout(_postTimeout);
    final data = json.decode(response.body) as Map<String, dynamic>;
    if (response.statusCode == 200) return data;
    if (response.statusCode == 409) {
      throw MigrationCommitRejected(
        data['error']?.toString() ?? '迁移预览已过期，请重新检查',
      );
    }
    throw Exception(data['error'] ?? '迁移执行失败');
  }

  /// Read-only recovery lookup by the exact submitted snapshot fingerprint.
  static Future<Map<String, dynamic>> recoverMigration(
    Map<String, dynamic> snapshot, {
    int? expectedAccountId,
    Future<void> Function()? beforeSend,
  }) async {
    final response = await HttpUtil.post(
      Uri.parse('$baseUrl/migration/recover'),
      headers: await _authHeaders(),
      expectedAccountId: expectedAccountId,
      beforeSend: beforeSend,
      body: json.encode(snapshot),
    ).timeout(_postTimeout);
    final data = json.decode(response.body) as Map<String, dynamic>;
    if (response.statusCode == 200) return data;
    throw Exception(data['error'] ?? '尚未确认迁移结果');
  }

  static Future<Map<String, dynamic>?> getLatestMigrationReport() async {
    final response = await HttpUtil.get(
            Uri.parse('$baseUrl/migration/reports/latest'),
            headers: await _authHeaders())
        .timeout(_getTimeout);
    if (response.statusCode == 404) return null;
    if (response.statusCode == 200)
      return json.decode(response.body) as Map<String, dynamic>;
    throw Exception('获取迁移报告失败');
  }

  static Future<List<Map<String, dynamic>>> getMigrationReports() async {
    final response = await HttpUtil.get(Uri.parse('$baseUrl/migration/reports'),
            headers: await _authHeaders())
        .timeout(_getTimeout);
    if (response.statusCode != 200) throw Exception('获取迁移历史失败');
    final body = json.decode(response.body) as Map<String, dynamic>;
    return (body['reports'] as List? ?? const [])
        .map((item) => Map<String, dynamic>.from(item as Map))
        .toList();
  }

  // ==================== CalDAV 接口 ====================

  // The shared integration transport binds each request to the account and
  // mode captured before asynchronous credential acquisition.
  static Future<http.Response> _integrationRequest(String method, Uri uri,
      {String? body, required Duration timeout}) async {
    final generation = DataModeManager().generation;
    final account = (await AuthService.getUser())?.id;
    if (account == null || account <= 0) {
      throw StateError('云端集成账号未确认');
    }
    Future<void> verify() async {
      final user = await AuthService.getUser();
      if (!DataModeManager().isCloud ||
          DataModeManager().generation != generation || user?.id != account) {
        throw StateError('云端集成账号或数据模式已变化');
      }
    }
    await verify();
    final headers = await _authHeaders();
    await verify();
    final response = switch (method) {
      'GET' => await HttpUtil.get(uri, headers: headers,
          expectedAccountId: account, timeout: timeout),
      'POST' => await HttpUtil.post(uri, headers: headers, body: body,
          expectedAccountId: account, beforeSend: verify, timeout: timeout),
      'PUT' => await HttpUtil.put(uri, headers: headers, body: body,
          expectedAccountId: account, beforeSend: verify, timeout: timeout),
      'DELETE' => await HttpUtil.delete(uri, headers: headers,
          expectedAccountId: account, beforeSend: verify, timeout: timeout),
      _ => throw ArgumentError.value(method),
    };
    await verify();
    return response;
  }

  /// 获取 CalDAV 配置
  static Future<Map<String, dynamic>> getCalDAVConfig() async {
    final response = await _integrationRequest('GET',
      Uri.parse('$baseUrl/caldav/config'), timeout: _getTimeout);
    if (response.statusCode == 200) {
      return json.decode(response.body);
    }
    throw Exception('获取 CalDAV 配置失败');
  }

  /// 保存 CalDAV 配置
  static Future<Map<String, dynamic>> saveCalDAVConfig({
    required String baseUrl,
    required String username,
    required String password,
    List<String> paths = const [],
  }) async {
    final response = await _integrationRequest('POST',
      Uri.parse('${ApiService.baseUrl}/caldav/config'),
      body: json.encode({
        'base_url': baseUrl,
        'username': username,
        'password': password,
        'paths': paths,
      }), timeout: _postTimeout);
    if (response.statusCode == 200) {
      return json.decode(response.body);
    }
    throw Exception('保存 CalDAV 配置失败');
  }

  /// 测试 CalDAV 连接
  static Future<Map<String, dynamic>> testCalDAVConnection({
    required String baseUrl,
    required String username,
    required String password,
    List<String> paths = const [],
  }) async {
    final response = await _integrationRequest('POST',
      Uri.parse('${ApiService.baseUrl}/caldav/test'),
      body: json.encode({
        'base_url': baseUrl,
        'username': username,
        'password': password,
        'paths': paths,
      }), timeout: _postTimeout);
    if (response.statusCode == 200) {
      return json.decode(response.body);
    }
    throw Exception('测试 CalDAV 连接失败');
  }

  /// 获取 CalDAV 同步状态
  static Future<Map<String, dynamic>> getCalDAVStatus() async {
    final response = await _integrationRequest('GET',
      Uri.parse('$baseUrl/caldav/status'), timeout: _getTimeout);
    if (response.statusCode == 200) {
      return json.decode(response.body);
    }
    throw Exception('获取 CalDAV 状态失败');
  }

  /// 手动触发 CalDAV 同步
  static Future<Map<String, dynamic>> syncCalDAV() async {
    final response = await _integrationRequest('POST',
      Uri.parse('$baseUrl/caldav/sync'), timeout: _postTimeout);
    if (response.statusCode == 200) {
      return json.decode(response.body);
    }
    throw Exception('CalDAV 同步失败');
  }

  // ==================== 项目管理 ====================

  // 获取所有清单
  static Future<List<TodoList>> getLists({int? expectedAccountId}) async {
    if (DataModeManager().isOffline) {
      if (expectedAccountId != null) throw StateError('云端同步已取消');
      return _localApi.getLists();
    }
    final headers = await _authHeaders();
    final response =
        await HttpUtil.get(Uri.parse('$baseUrl/lists'), headers: headers, expectedAccountId: expectedAccountId)
            .timeout(_getTimeout);
    if (response.statusCode == 200) {
      final List<dynamic> data = json.decode(response.body);
      return data.map((json) => TodoList.fromJson(json)).toList();
    }
    throw Exception('获取清单失败');
  }

  // 创建清单
  static Future<TodoList> createList({
    required String name,
    String icon = '📁',
    String color = '#1890ff',
    bool isInbox = false,
    int? expectedAccountId, Future<void> Function()? beforeSend,
  }) async {
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    if (DataModeManager().isOffline)
      return _localApi.createList(
          name: name, icon: icon, color: color, isInbox: isInbox);
    final headers = await _authHeaders();
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    final response = await HttpUtil.post(
      Uri.parse('$baseUrl/lists'),
      headers: headers, expectedAccountId: expectedAccountId, beforeSend: beforeSend,
      body: json.encode({
        'name': name,
        'icon': icon,
        'color': color,
        'is_inbox': isInbox,
      }),
    ).timeout(_postTimeout);
    if (response.statusCode == 201) {
      return TodoList.fromJson(json.decode(response.body));
    }
    throw Exception('创建清单失败');
  }

  // 更新清单
  static Future<TodoList> updateList({
    required int id,
    String? name,
    String? icon,
    String? color,
    int? expectedAccountId, Future<void> Function()? beforeSend,
  }) async {
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    if (DataModeManager().isOffline)
      return _localApi.updateList(id: id, name: name, icon: icon, color: color);
    final headers = await _authHeaders();
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    final body = <String, dynamic>{};
    if (name != null) body['name'] = name;
    if (icon != null) body['icon'] = icon;
    if (color != null) body['color'] = color;
    final response = await HttpUtil.put(
      Uri.parse('$baseUrl/lists/$id'),
      headers: headers, expectedAccountId: expectedAccountId, beforeSend: beforeSend,
      body: json.encode(body),
    ).timeout(_postTimeout);
    if (response.statusCode == 200) {
      return TodoList.fromJson(json.decode(response.body));
    }
    throw Exception('更新清单失败');
  }

  // 删除清单
  static Future<void> deleteList(int id, {
    bool deleteTasks = false,
    int? expectedTaskCount,
    int? expectedAccountId, Future<void> Function()? beforeSend,
  }) async {
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    if (DataModeManager().isOffline) {
      return _localApi.deleteList(
        id, deleteTasks: deleteTasks,
        expectedTaskCount: expectedTaskCount,
      );
    }
    final headers = await _authHeaders();
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    final uri = Uri.parse('$baseUrl/lists/$id').replace(queryParameters: {
      if (deleteTasks) 'delete_tasks': 'true',
      if (expectedTaskCount != null)
        'expected_tasks': expectedTaskCount.toString(),
    });
    final response = await HttpUtil.delete(
      uri, headers: headers, expectedAccountId: expectedAccountId, beforeSend: beforeSend,
    ).timeout(_getTimeout);
    if (response.statusCode == 409) {
      throw StateError('清单任务范围已变化，请重新核对删除范围');
    }
    if (response.statusCode != 200) {
      throw Exception('删除清单失败');
    }
  }

  // 获取单个任务
  static Future<Task> getTask(int taskId) => TaskApi.getTask(taskId);

  // 获取清单下的任务
  static Future<List<Task>> getTasks(int listId) => TaskApi.getTasks(listId);

  // 创建任务
  static Future<Task> createTask({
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
  }) =>
      TaskApi.createTask(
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
      );

  // 更新任务
  static Future<Task> updateTask({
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
  }) =>
      TaskApi.updateTask(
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
      );

  // 完成任务
  static Future<Task> completeTask(int taskId) => TaskApi.completeTask(taskId);

  // 删除任务
  static Future<void> deleteTask(int taskId) => TaskApi.deleteTask(taskId);

  // 获取今日任务
  static Future<List<Task>> getTodayTasks() => TaskApi.getTodayTasks();

  // 全局搜索任务
  static Future<List<Task>> searchTasks(String query) =>
      TaskApi.searchTasks(query);

  /// 顺延任务到今天
  static Future<Task> postponeTask(int taskId) => TaskApi.postponeTask(taskId);

  // 获取指定月份所有有 due_date 的任务（前端筛选）
  static Future<List<Task>> getTasksForMonth(int year, int month) =>
      TaskApi.getTasksForMonth(year, month);

  // 获取已完成任务
  static Future<List<Task>> getCompletedTasks() => TaskApi.getCompletedTasks();

  // 获取所有清单的所有任务（用于统计）
  static Future<List<Task>> getAllTasks() => TaskApi.getAllTasks();

  // ===== 习惯打卡 API =====

  // 获取习惯列表
  static Future<List<Map<String, dynamic>>> getHabits({int? expectedAccountId}) async {
    if (DataModeManager().isOffline) {
      if (expectedAccountId != null) throw StateError('云端同步已取消');
      return _localApi.getHabits();
    }
    final headers = await _authHeaders();
    final response =
        await HttpUtil.get(Uri.parse('$baseUrl/habits'), headers: headers, expectedAccountId: expectedAccountId)
            .timeout(_getTimeout);
    if (response.statusCode == 200) {
      final List<dynamic> data = json.decode(response.body);
      return data.cast<Map<String, dynamic>>().toList();
    }
    throw Exception('获取习惯列表失败');
  }

  /// Dedicated capability path: legacy servers return 404 instead of silently
  /// ignoring a search parameter and returning all unrelated habits.
  static Future<List<Map<String, dynamic>>> searchHabits(String keyword) async {
    final uri = Uri.parse('$baseUrl/habits/search')
        .replace(queryParameters: {'search': keyword});
    final response = await HttpUtil.get(
      uri,
      headers: await _authHeaders(),
    ).timeout(_getTimeout);
    if (response.statusCode == 404) {
      throw UnsupportedError('当前云端版本尚不支持习惯备注搜索');
    }
    if (response.statusCode != 200) {
      throw StateError('读取习惯搜索结果失败（HTTP ${response.statusCode}）');
    }
    final payload = json.decode(response.body);
    if (payload is! List || payload.any((item) => item is! Map)) {
      throw const FormatException('习惯搜索响应格式不正确');
    }
    return payload.map((item) =>
        Map<String, dynamic>.from(item as Map)).toList(growable: false);
  }

  // 创建习惯
  static Future<Map<String, dynamic>> createHabit({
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
    int? expectedAccountId, Future<void> Function()? beforeSend,
  }) async {
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    if (DataModeManager().isOffline)
      return _localApi.createHabit(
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
        specificTime: specificTime,
        showCheckinDialog: showCheckinDialog,
        reminderAt: reminderAt,
      );
    final headers = await _authHeaders();
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    final body = <String, dynamic>{
      'name': name,
      'icon': icon,
      'color': color,
      'frequency': frequency,
      'schedule_rule': scheduleRule ?? const <String, dynamic>{},
      'record_type': recordType,
      'record_unit': recordUnit,
      'record_time_label': recordTimeLabel,
      'allow_multiple_per_day': allowMultiplePerDay,
      'goal_period': goalPeriod,
      'goal_metric': goalMetric,
      'goal_value': goalValue,
      'target_days': targetDays,
      'preferred_period': preferredPeriod,
      'duration_min': durationMin,
      'generate_task': generateTask,
      'show_checkin_dialog': showCheckinDialog,
      'specific_time': specificTime,
      'reminder_at': reminderAt ?? {},
    };
    if (systemTagId != null) body['system_tag_id'] = systemTagId;
    final response = await HttpUtil.post(
      Uri.parse('$baseUrl/habits'),
      headers: headers, expectedAccountId: expectedAccountId, beforeSend: beforeSend,
      body: json.encode(body),
    ).timeout(_postTimeout);
    if (response.statusCode == 201) {
      return json.decode(response.body);
    }
    if (response.statusCode == 400) {
      throw const HabitCheckinRejected('习惯创建未通过，请检查设置后重试');
    }
    throw Exception('创建习惯失败（HTTP ${response.statusCode}）');
  }

  // 获取系统标签
  static Future<List<Map<String, dynamic>>> getSystemTags({int? expectedAccountId}) async {
    if (DataModeManager().isOffline) {
      if (expectedAccountId != null) throw StateError('云端同步已取消');
      return _localApi.getSystemTags();
    }
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/system-tags'),
      headers: headers, expectedAccountId: expectedAccountId,
    ).timeout(const Duration(seconds: 10));
    if (response.statusCode == 200) {
      final List<dynamic> data = json.decode(response.body);
      return data.cast<Map<String, dynamic>>();
    }
    throw Exception('获取系统标签失败: ${response.statusCode}');
  }

  // 创建系统标签
  static Future<Map<String, dynamic>> createSystemTag({
    required String name,
    required String icon,
    required String color,
  }) async {
    if (DataModeManager().isOffline)
      return _localApi.createSystemTag(name: name, icon: icon, color: color);
    final headers = await _authHeaders();
    final response = await HttpUtil.post(
      Uri.parse('$baseUrl/system-tags'),
      headers: headers,
      body: json.encode({'name': name, 'icon': icon, 'color': color}),
    ).timeout(_postTimeout);
    if (response.statusCode == 201) {
      return json.decode(response.body);
    }
    throw Exception('创建系统标签失败');
  }

  // 删除系统标签
  static Future<void> deleteSystemTag(int id, {int? expectedAccountId, Future<void> Function()? beforeSend}) async {
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    if (DataModeManager().isOffline) return _localApi.deleteSystemTag(id);
    final headers = await _authHeaders();
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    final response = await HttpUtil.delete(
      Uri.parse('$baseUrl/system-tags/$id'),
      headers: headers, expectedAccountId: expectedAccountId, beforeSend: beforeSend,
    ).timeout(_getTimeout);
    if (response.statusCode != 200) {
      throw Exception('删除系统标签失败');
    }
  }

  // 打卡（可指定日期补卡）
  static Future<Map<String, dynamic>> checkInHabit(int habitId,
      {String note = '',
      String? date,
      int? durationMin,
      String? period,
      String? occurrenceKey,
      String? confirmedOffScheduleDate,
      int? countValue,
      String? occurredAt,
      String? clientKey, int? expectedAccountId,
      Future<void> Function()? beforeSend}) async {
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    final effectiveKey = clientKey ?? createHabitRecordKey();
    if (DataModeManager().isOffline)
      return _localApi.checkInHabit(habitId,
          note: note, date: date, durationMin: durationMin, countValue: countValue, occurredAt: occurredAt, period: period, clientKey: effectiveKey, occurrenceKey: occurrenceKey,
          confirmedOffScheduleDate: confirmedOffScheduleDate);
    final headers = await _authHeaders();
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    final body = <String, dynamic>{
      'note': note,
      'duration_min': durationMin ?? 0,
      if (countValue != null) 'count_value': countValue,
      if (occurredAt != null) 'occurred_at': occurredAt,
      'client_key': effectiveKey,
      'period': period ?? ''
    };
    if (date != null) body['date'] = date; // YYYY-MM-DD
    if (occurrenceKey != null) body['occurrence_key'] = occurrenceKey;
    if (confirmedOffScheduleDate != null) {
      body['confirmed_off_schedule_date'] = confirmedOffScheduleDate;
    }
    if (countValue != null) body['count_value'] = countValue;
    if (occurredAt != null) body['occurred_at'] = occurredAt;
    final response = await HttpUtil.post(
      Uri.parse('$baseUrl/habits/$habitId/checkin'),
      headers: headers, expectedAccountId: expectedAccountId,
      beforeSend: beforeSend,
      body: json.encode(body),
    ).timeout(_postTimeout);
    if (response.statusCode == 200) {
      return json.decode(response.body);
    }
    if (response.statusCode == 400 || response.statusCode == 404) {
      Object? error;
      try {
        error = json.decode(utf8.decode(response.bodyBytes));
      } on FormatException {
        // Proxies may return a non-JSON rejection.
      }
      final message = error is Map && error['error'] is String
          ? error['error'] as String
          : '打卡请求未通过（HTTP ${response.statusCode}）';
      if (error is Map && error['code'] == HabitOffScheduleConfirmation.code &&
          error['date'] is String && DateTime.tryParse(error['date'] as String) != null) {
        throw HabitOffScheduleConfirmation(error['date'] as String, message);
      }
      throw HabitCheckinRejected(message);
    }
    throw StateError('打卡失败（HTTP ${response.statusCode}）');
  }

  static Future<void> deleteHabitLog(int habitId, int logId, {int? expectedAccountId, Future<void> Function()? beforeSend}) async {
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    if (DataModeManager().isOffline) {
      return _localApi.deleteHabitLog(habitId, logId);
    }
    final headers = await _authHeaders();
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    final response = await HttpUtil.delete(
      Uri.parse('$baseUrl/habits/$habitId/logs/$logId'),
      headers: headers, expectedAccountId: expectedAccountId, beforeSend: beforeSend,
    ).timeout(_postTimeout);
    if (response.statusCode != 200 && response.statusCode != 404) {
      throw Exception('撤销记录失败（${response.statusCode}）');
    }
  }

  // 取消打卡
  static Future<Map<String, dynamic>> uncheckInHabit(int habitId) async {
    if (DataModeManager().isOffline) return _localApi.uncheckInHabit(habitId);
    final headers = await _authHeaders();
    final response = await HttpUtil.delete(
      Uri.parse('$baseUrl/habits/$habitId/checkin'),
      headers: headers,
    ).timeout(_postTimeout);
    if (response.statusCode == 200) {
      return json.decode(response.body);
    }
    try {
      final err = json.decode(response.body);
      throw Exception(err['error'] ?? '取消打卡失败(${response.statusCode})');
    } catch (e) {
      if (e is Exception && e.toString().contains('取消打卡失败')) rethrow;
      throw Exception('取消打卡失败(${response.statusCode})');
    }
  }

  static Future<Map<String, dynamic>> getHabitOccurrences(int habitId, {String? date}) async {
    final headers = await _authHeaders();
    final uri = Uri.parse('$baseUrl/habits/$habitId/occurrences')
      .replace(queryParameters: date == null ? null : {'date':date});
    final response = await HttpUtil.get(uri, headers: headers).timeout(_getTimeout);
    if (response.statusCode == 200) return jsonDecode(response.body) as Map<String, dynamic>;
    if (response.statusCode == 409) throw StateError('当前习惯没有可确认的具体排期');
    throw StateError('排期读取失败，请联网后重试');
  }

  static Future<Map<String, dynamic>> setHabitOccurrenceCancellation(int habitId,
      {required String date, required String key, required bool cancelled, required int revision}) async {
    final headers = await _authHeaders();
    final response = await HttpUtil.put(Uri.parse('$baseUrl/habits/$habitId/occurrences'),
      headers: headers, body: jsonEncode({'date':date,'occurrence_key':key,
        'cancelled':cancelled,'expected_revision':revision})).timeout(_postTimeout);
    if (response.statusCode == 200) return jsonDecode(response.body) as Map<String,dynamic>;
    if (response.statusCode == 409) throw StateError('排期已变化或已有打卡，请刷新');
    throw StateError('排期状态保存未确认');
  }

  // 获取打卡记录
  static Future<Map<String, dynamic>> getHabitLogs(int habitId,
      {String? month, int? expectedAccountId}) async {
    if (DataModeManager().isOffline) {
      if (expectedAccountId != null) throw StateError('云端同步已取消');
      return _localApi.getHabitLogs(habitId, month: month);
    }
    final headers = await _authHeaders();
    final url = month != null
        ? '$baseUrl/habits/$habitId/logs?month=$month'
        : '$baseUrl/habits/$habitId/logs';
    final response = await HttpUtil.get(Uri.parse(url), headers: headers, expectedAccountId: expectedAccountId)
        .timeout(_getTimeout);
    if (response.statusCode == 200) {
      return json.decode(response.body);
    }
    throw Exception('获取打卡记录失败');
  }

  /// Explicit bounded read; legacy getHabitLogs remains a complete read.
  static Future<ListPage<HabitLog>> getHabitLogPage(int habitId,
      HabitPageQuery query, String scope, int account,
      {ListPageCursor? cursor}) async {
    if (!DataModeManager().isCloud || habitId <= 0) throw StateError('云端分页查询无效');
    cursor?.requireScope(scope, ListPageSource.cloud);
    final uri = Uri.parse('$baseUrl/habits/$habitId/logs').replace(
      queryParameters: {...query.parameters, if (cursor != null) 'cursor': cursor.token});
    final response = await HttpUtil.get(uri, headers: await _authHeaders(),
      expectedAccountId: account).timeout(_getTimeout);
    if (response.statusCode != 200) throw StateError('读取习惯分页失败（HTTP ${response.statusCode}）');
    final page = ListPage.decode<HabitLog>(Map<String, dynamic>.from(jsonDecode(response.body)),
      'logs', query.limit, scope, (row) => HabitLog.parseHistory([row]).single,
      requireDistinctDays: true);
    if (page.items.any((log) => log.habitId != habitId)) {
      throw const FormatException('习惯分页返回其他习惯的记录');
    }
    return page;
  }

  // 更新已有打卡记录
  static Future<Map<String, dynamic>> updateHabitLog(
    int habitId,
    int logId,
    Map<String, dynamic> data,
  ) async {
    if (DataModeManager().isOffline) {
      return _localApi.updateHabitLog(habitId, logId, data);
    }
    final headers = await _authHeaders();
    final response = await HttpUtil.put(
      Uri.parse('$baseUrl/habits/$habitId/logs/$logId'),
      headers: headers,
      body: jsonEncode(data),
    ).timeout(_postTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    try {
      final err = json.decode(response.body);
      throw Exception(err['error'] ?? '更新打卡记录失败');
    } catch (e) {
      if (e is Exception && e.toString().contains('更新打卡记录失败')) rethrow;
      throw Exception('更新打卡记录失败');
    }
  }

  // 删除习惯
  static Future<void> deleteHabit(int habitId, {int? expectedAccountId, Future<void> Function()? beforeSend}) async {
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    if (DataModeManager().isOffline) return _localApi.deleteHabit(habitId);
    final headers = await _authHeaders();
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    final response = await HttpUtil.delete(
      Uri.parse('$baseUrl/habits/$habitId'),
      headers: headers, expectedAccountId: expectedAccountId, beforeSend: beforeSend,
    ).timeout(_getTimeout);
    if (response.statusCode != 200) {
      throw Exception('删除失败');
    }
  }

  // 更新习惯
  static Future<void> updateHabit(
      int habitId, Map<String, dynamic> data, {int? expectedAccountId, Future<void> Function()? beforeSend}) async {
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    final headers = await _authHeaders();
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    final response = await HttpUtil.put(
      Uri.parse('$baseUrl/habits/$habitId'),
      headers: headers, expectedAccountId: expectedAccountId, beforeSend: beforeSend,
      body: jsonEncode(data),
    ).timeout(_postTimeout);
    if (response.statusCode == 200) return;
    if (const {400, 404, 409}.contains(response.statusCode)) {
      String? message;
      try {
        final payload = jsonDecode(utf8.decode(response.bodyBytes));
        if (payload is Map && payload['error'] is String) {
          final value = payload['error'] as String;
          if (const {
            '已有记录，不能修改记录类型或单位',
            '起算日不能晚于已有最早记录',
            '习惯不存在', '习惯名称不能为空', '无效的记录类型',
            '观察标签不存在', '目标周期无效', '累计口径无效',
            '目标值应为 0～100000', '设置目标值时必须选择目标周期',
          }.contains(value)) message = value;
        }
      } on FormatException {
        // Only known business messages are exposed to the editor.
      }
      throw HabitCheckinRejected(message ??
          '习惯更新未通过（HTTP ${response.statusCode}），请检查设置后重试');
    }
    // A 5xx or missing response is not proof that the write failed.
    throw Exception('更新习惯失败（HTTP ${response.statusCode}）');
  }

  // 获取习惯连续打卡天数
  static Future<Map<String, dynamic>> getHabitStreak(int habitId) async {
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/habits/$habitId/streak'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode == 200) {
      return jsonDecode(response.body);
    }
    throw Exception('获取连续打卡失败');
  }

  // ===== 子任务 API =====

  // 获取任务的子任务列表
  static Future<List<Subtask>> getSubtasks(int taskId) async {
    if (DataModeManager().isOffline) return _localApi.getSubtasks(taskId);
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/tasks/$taskId/subtasks'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode == 200) {
      final List<dynamic> data = json.decode(response.body);
      return data.map((json) => Subtask.fromJson(json)).toList();
    }
    throw Exception('获取子任务失败');
  }

  // 创建子任务
  static Future<Subtask> createSubtask(int taskId, String title) async {
    if (DataModeManager().isOffline)
      return _localApi.createSubtask(taskId, title);
    final headers = await _authHeaders();
    final response = await HttpUtil.post(
      Uri.parse('$baseUrl/tasks/$taskId/subtasks'),
      headers: headers,
      body: json.encode({'title': title}),
    ).timeout(_postTimeout);
    if (response.statusCode == 201) {
      return Subtask.fromJson(json.decode(response.body));
    }
    throw Exception('创建子任务失败');
  }

  // 更新子任务
  static Future<Subtask> updateSubtask(
      int taskId, int subtaskId, Map<String, dynamic> data) async {
    final headers = await _authHeaders();
    final response = await HttpUtil.put(
      Uri.parse('$baseUrl/tasks/$taskId/subtasks/$subtaskId'),
      headers: headers,
      body: json.encode(data),
    ).timeout(_postTimeout);
    if (response.statusCode == 200) {
      return Subtask.fromJson(json.decode(response.body));
    }
    throw Exception('更新子任务失败');
  }

  // 切换子任务完成状态
  static Future<Subtask> toggleSubtask(int taskId, int subtaskId) async {
    if (DataModeManager().isOffline)
      return _localApi.toggleSubtask(taskId, subtaskId);
    final headers = await _authHeaders();
    final response = await HttpUtil.patch(
      Uri.parse('$baseUrl/tasks/$taskId/subtasks/$subtaskId/toggle'),
      headers: headers,
    );
    if (response.statusCode == 200) {
      return Subtask.fromJson(json.decode(response.body));
    }
    throw Exception('切换子任务状态失败');
  }

  // 删除子任务
  static Future<void> deleteSubtask(int taskId, int subtaskId) async {
    if (DataModeManager().isOffline)
      return _localApi.deleteSubtask(taskId, subtaskId);
    final headers = await _authHeaders();
    final response = await HttpUtil.delete(
      Uri.parse('$baseUrl/tasks/$taskId/subtasks/$subtaskId'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode != 200) {
      throw Exception('删除子任务失败');
    }
  }

  // 获取子任务进度
  static Future<Map<String, int>> getSubtaskProgress(int taskId) async {
    if (DataModeManager().isOffline)
      return _localApi.getSubtaskProgress(taskId);
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/tasks/$taskId/subtasks/progress'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode == 200) {
      final data = json.decode(response.body);
      return {'total': data['total'], 'completed': data['completed']};
    }
    throw Exception('获取子任务进度失败');
  }

  // ===== 飞书集成 API =====

  // ========== 外部平台集成（飞书/Notion/...） ==========

  // 获取支持的平台列表
  static Future<List<dynamic>> getIntegrationPlatforms() async {
    final response = await _integrationRequest('GET',
            Uri.parse('$baseUrl/integration/platforms'), timeout: _getTimeout);
    if (response.statusCode == 200) {
      final data = json.decode(response.body);
      return data['platforms'] ?? [];
    }
    throw Exception('获取平台列表失败');
  }

  // 获取集成配置
  static Future<Map<String, dynamic>> getIntegrationConfig(
      String platform) async {
    final response = await _integrationRequest('GET',
            Uri.parse('$baseUrl/integration/$platform/config'), timeout: _getTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('获取配置失败');
  }

  // 保存集成配置（tableUrl 可选）
  static Future<Map<String, dynamic>> saveIntegrationConfig({
    required String platform,
    required String appId,
    required String appSecret,
    String? tableUrl,
  }) async {
    final body = <String, dynamic>{
      'app_id': appId,
      'app_secret': appSecret,
    };
    if (tableUrl != null && tableUrl.isNotEmpty) {
      body['table_url'] = tableUrl;
    }
    final response = await _integrationRequest('POST',
      Uri.parse('$baseUrl/integration/$platform/config'),
      body: json.encode(body), timeout: _postTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    final error = json.decode(response.body);
    throw Exception(error['error'] ?? '保存配置失败');
  }

  // 创建集成数据模板
  static Future<Map<String, dynamic>> createIntegrationTemplate(
      String platform) async {
    final response = await _integrationRequest('POST',
      Uri.parse('$baseUrl/integration/$platform/create-template'), timeout: _postTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    final err = json.decode(response.body);
    throw Exception(err['error'] ?? '创建模板失败');
  }

  // 绑定已有表格
  static Future<Map<String, dynamic>> connectExistingIntegration(
      String platform, String tableUrl) async {
    final response = await _integrationRequest('POST',
      Uri.parse('$baseUrl/integration/$platform/connect-existing'),
      body: json.encode({'table_url': tableUrl}), timeout: _postTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    final err = json.decode(response.body);
    throw Exception(err['error'] ?? '绑定失败');
  }

  // 一键同步所有
  static Future<Map<String, dynamic>> syncAllIntegration(
      String platform) async {
    final response = await _integrationRequest('POST',
      Uri.parse('$baseUrl/integration/$platform/sync-all'), timeout: _postTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    final err = json.decode(response.body);
    throw Exception(err['error'] ?? '同步全部失败');
  }

  // 同步单个类型
  static Future<Map<String, dynamic>> syncIntegrationTasks(
      String platform) async {
    final response = await _integrationRequest('POST',
      Uri.parse('$baseUrl/integration/$platform/sync-tasks'), timeout: _postTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('同步任务失败');
  }

  static Future<Map<String, dynamic>> syncIntegrationSessions(
      String platform) async {
    final response = await _integrationRequest('POST',
      Uri.parse('$baseUrl/integration/$platform/sync-sessions'), timeout: _postTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('同步番茄钟失败');
  }

  static Future<Map<String, dynamic>> syncIntegrationReminders(
      String platform) async {
    final response = await _integrationRequest('POST',
      Uri.parse('$baseUrl/integration/$platform/sync-reminders'), timeout: _postTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('同步休息提醒失败');
  }

  static Future<Map<String, dynamic>> syncIntegrationTags(
      String platform) async {
    final response = await _integrationRequest('POST',
      Uri.parse('$baseUrl/integration/$platform/sync-tags'), timeout: _postTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('同步标签失败');
  }

  static Future<Map<String, dynamic>> importIntegration(String platform) async {
    final response = await _integrationRequest('POST',
      Uri.parse('$baseUrl/integration/$platform/import'), timeout: _postTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('导入失败');
  }

  // 获取平台日历列表
  static Future<List<dynamic>> getIntegrationCalendars(String platform) async {
    final response = await _integrationRequest('GET',
      Uri.parse('$baseUrl/integration/$platform/calendars'), timeout: _getTimeout);
    if (response.statusCode == 200) {
      final data = json.decode(response.body);
      return data['calendars'] ?? [];
    }
    String message = '获取日历列表失败（HTTP ${response.statusCode}）';
    try {
      final data = json.decode(response.body);
      if (data is Map && data['error'] is String) message = data['error'];
    } on FormatException {
      // Non-JSON proxy response: keep the safe fallback.
    }
    throw Exception(message);
  }

  // 同步任务到日历
  static Future<Map<String, dynamic>> syncToCalendar(
      String platform, String calendarId) async {
    final response = await _integrationRequest('POST',
      Uri.parse('$baseUrl/integration/$platform/sync-calendar'),
      body: json.encode({'calendar_id': calendarId}), timeout: _postTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    final err = json.decode(response.body);
    throw Exception(err['error'] ?? '同步日历失败');
  }

  // ========== Webhook 管理 ==========

  static Future<List<dynamic>> getWebhooks() async {
    final response =
        await _integrationRequest('GET', Uri.parse('$baseUrl/webhooks'), timeout: _getTimeout);
    if (response.statusCode == 200) {
      final data = json.decode(response.body);
      return data['webhooks'] ?? [];
    }
    throw Exception('获取 Webhook 列表失败');
  }

  static Future<Map<String, dynamic>> createWebhook({
    required String url,
    required String event,
    String name = '',
  }) async {
    final response = await _integrationRequest('POST',
      Uri.parse('$baseUrl/webhooks'),
      body: json.encode({'url': url, 'event': event, 'name': name}), timeout: _postTimeout);
    if (response.statusCode == 201) return json.decode(response.body);
    final err = json.decode(response.body);
    throw Exception(err['error'] ?? '创建失败');
  }

  static Future<Map<String, dynamic>> updateWebhook(int id,
      {required String url, required String event, String name = ''}) async {
    final response = await _integrationRequest('PUT',
      Uri.parse('$baseUrl/webhooks/$id'),
      body: json.encode({'url': url, 'event': event, 'name': name}), timeout: _postTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    final err = json.decode(response.body);
    throw Exception(err['error'] ?? '更新失败');
  }

  static Future<void> deleteWebhook(int id) async {
    final response = await _integrationRequest('DELETE', Uri.parse('$baseUrl/webhooks/$id'), timeout: _getTimeout);
    if (response.statusCode != 200 && response.statusCode != 204) {
      throw StateError('删除回调结果未确认（HTTP ${response.statusCode}）');
    }
  }

  static Future<Map<String, dynamic>> testWebhook(int id) async {
    final response = await _integrationRequest('POST',
      Uri.parse('$baseUrl/webhooks/$id/test'), timeout: _postTimeout);
    return json.decode(response.body);
  }

  // ========== 旧飞书 API 兼容层（转发到新接口） ==========
  static const String _feishuPlatform = 'feishu';

  static Future<Map<String, dynamic>> getFeishuConfig() =>
      getIntegrationConfig(_feishuPlatform);

  static Future<Map<String, dynamic>> saveFeishuConfig({
    required String appId,
    required String appSecret,
    required String tableUrl,
  }) =>
      saveIntegrationConfig(
        platform: _feishuPlatform,
        appId: appId,
        appSecret: appSecret,
        tableUrl: tableUrl,
      );

  static Future<Map<String, dynamic>> syncToFeishu() =>
      syncIntegrationTasks(_feishuPlatform);

  static Future<Map<String, dynamic>> importFromFeishu() =>
      importIntegration(_feishuPlatform);

  static Future<Map<String, dynamic>> createFeishuTemplate() =>
      createIntegrationTemplate(_feishuPlatform);

  static Future<Map<String, dynamic>> connectExistingFeishu(String tableUrl) =>
      connectExistingIntegration(_feishuPlatform, tableUrl);

  static Future<Map<String, dynamic>> syncSessionsToFeishu() =>
      syncIntegrationSessions(_feishuPlatform);

  static Future<Map<String, dynamic>> syncRemindersToFeishu() =>
      syncIntegrationReminders(_feishuPlatform);

  static Future<Map<String, dynamic>> syncTagsToFeishu() =>
      syncIntegrationTags(_feishuPlatform);

  // ========== 番茄钟 / 工作会话 ==========

  static Future<Map<String, dynamic>> startSession(String sessionType,
      {int? taskId, String device = 'web'}) async {
    final headers = await _authHeaders();
    final body = <String, dynamic>{
      'session_type': sessionType,
      'device': device
    };
    if (taskId != null) body['task_id'] = taskId;
    final response = await HttpUtil.post(
      Uri.parse('$baseUrl/sessions/start'),
      headers: headers,
      body: json.encode(body),
    ).timeout(_postTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('开始会话失败');
  }

  static Future<Map<String, dynamic>> endSession({int? systemTagId}) async {
    final headers = await _authHeaders();
    final body = <String, dynamic>{};
    if (systemTagId != null) body['system_tag_id'] = systemTagId;
    final response = await HttpUtil.post(
      Uri.parse('$baseUrl/sessions/end'),
      headers: headers,
      body: body.isNotEmpty ? json.encode(body) : null,
    ).timeout(_postTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('结束会话失败');
  }

  static Future<Map<String, dynamic>> getActiveSession() async {
    if (DataModeManager().isOffline) return {'active': false, 'session': null};
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/sessions/active'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('获取活跃会话失败');
  }

  static Future<Map<String, dynamic>> getSessionStats(
      {String period = 'week'}) async {
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/sessions/stats?period=$period'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('获取统计数据失败');
  }

  static Future<Map<String, dynamic>> getTodaySessionStats() async {
    if (DataModeManager().isOffline)
      return {
        'total_work_seconds': 0,
        'total_break_seconds': 0,
        'work_count': 0
      };
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/sessions/today'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('获取今日统计失败');
  }

  // ===== 休息提醒 API =====

  static Future<Map<String, dynamic>> getReminderConfig() async {
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/reminder/config'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('获取休息提醒配置失败');
  }

  static Future<void> saveReminderConfig(Map<String, dynamic> config) async {
    final headers = await _authHeaders();
    headers['Content-Type'] = 'application/json';
    await HttpUtil.put(
      Uri.parse('$baseUrl/reminder/config'),
      headers: headers,
      body: json.encode(config),
    ).timeout(_postTimeout);
  }

  static Future<Map<String, dynamic>> startWorkSession() async {
    final headers = await _authHeaders();
    headers['Content-Type'] = 'application/json';
    final response = await HttpUtil.post(
      Uri.parse('$baseUrl/reminder/start-work'),
      headers: headers,
      body: json.encode({'device': 'web'}),
    ).timeout(_postTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('开始工作会话失败');
  }

  static Future<Map<String, dynamic>> startRestSession() async {
    final headers = await _authHeaders();
    headers['Content-Type'] = 'application/json';
    final response = await HttpUtil.post(
      Uri.parse('$baseUrl/reminder/start-rest'),
      headers: headers,
      body: json.encode({}),
    ).timeout(_postTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('开始休息失败');
  }

  static Future<Map<String, dynamic>> endRestSession() async {
    final headers = await _authHeaders();
    final response = await HttpUtil.post(
      Uri.parse('$baseUrl/reminder/end-rest'),
      headers: headers,
    ).timeout(_postTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('结束休息失败');
  }

  static Future<Map<String, dynamic>> skipRestSession() async {
    final headers = await _authHeaders();
    final response = await HttpUtil.post(
      Uri.parse('$baseUrl/reminder/skip-rest'),
      headers: headers,
    ).timeout(_postTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('跳过休息失败');
  }

  static Future<Map<String, dynamic>> getReminderTodayStats() async {
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/reminder/today'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    return {
      'total_work_seconds': 0,
      'total_break_seconds': 0,
      'work_count': 0,
      'skip_count': 0
    };
  }

  // ===== 标签 API =====

  // 获取所有标签
  static Future<List<Tag>> getTags({int? expectedAccountId}) async {
    if (DataModeManager().isOffline) {
      if (expectedAccountId != null) throw StateError('云端同步已取消');
      return _localApi.getTags();
    }
    final headers = await _authHeaders();
    final response =
        await HttpUtil.get(Uri.parse('$baseUrl/tags'), headers: headers, expectedAccountId: expectedAccountId)
            .timeout(_getTimeout);
    if (response.statusCode == 200) {
      final List<dynamic> data = json.decode(response.body);
      return data.map((json) => Tag.fromJson(json)).toList();
    }
    throw Exception('获取标签失败');
  }

  // 创建标签
  static Future<Tag> createTag(
      {required String name, required String color, int? expectedAccountId, Future<void> Function()? beforeSend}) async {
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    if (DataModeManager().isOffline)
      return _localApi.createTag(name: name, color: color);
    final headers = await _authHeaders();
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    final response = await HttpUtil.post(
      Uri.parse('$baseUrl/tags'),
      headers: headers, expectedAccountId: expectedAccountId, beforeSend: beforeSend,
      body: json.encode({'name': name, 'color': color}),
    ).timeout(_postTimeout);
    if (response.statusCode == 201) {
      return Tag.fromJson(json.decode(response.body));
    }
    throw Exception('创建标签失败');
  }

  // 更新标签
  static Future<Tag> updateTag(
      {required int id, String? name, String? color, int? expectedAccountId, Future<void> Function()? beforeSend}) async {
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    if (DataModeManager().isOffline)
      return _localApi.updateTag(id: id, name: name, color: color);
    final headers = await _authHeaders();
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    final body = <String, dynamic>{};
    if (name != null) body['name'] = name;
    if (color != null) body['color'] = color;

    final response = await HttpUtil.put(
      Uri.parse('$baseUrl/tags/$id'),
      headers: headers, expectedAccountId: expectedAccountId, beforeSend: beforeSend,
      body: json.encode(body),
    ).timeout(_postTimeout);
    if (response.statusCode == 200) {
      return Tag.fromJson(json.decode(response.body));
    }
    throw Exception('更新标签失败');
  }

  // 删除标签
  static Future<void> deleteTag(int tagId, {int? expectedAccountId, Future<void> Function()? beforeSend}) async {
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    if (DataModeManager().isOffline) return _localApi.deleteTag(tagId);
    final headers = await _authHeaders();
    if (expectedAccountId != null && !DataModeManager().isCloud) {
      throw StateError('云端同步已取消');
    }
    final response = await HttpUtil.delete(
      Uri.parse('$baseUrl/tags/$tagId'),
      headers: headers, expectedAccountId: expectedAccountId, beforeSend: beforeSend,
    ).timeout(_getTimeout);
    if (response.statusCode != 200) {
      throw Exception('删除标签失败');
    }
  }

  // 获取指定标签下的任务
  static Future<List<Task>> getTasksByTag(int tagId) async {
    if (DataModeManager().isOffline) return _localApi.getTasksByTag(tagId);
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/tags/$tagId/tasks'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode == 200) {
      final List<dynamic> data = json.decode(response.body);
      return data.map((json) => Task.fromJson(json)).toList();
    }
    throw Exception('获取任务失败');
  }

  // ===== 统计接口 =====

  // 任务统计
  static Future<Map<String, dynamic>> getTaskStats() async {
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/tasks/stats'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('获取任务统计失败');
  }

  // 清单统计
  static Future<List<dynamic>> getListStats() async {
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/lists/stats'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('获取清单统计失败');
  }

  // 标签统计
  static Future<List<dynamic>> getTagStats() async {
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/tags/stats'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('获取标签统计失败');
  }

  // 休息提醒统计
  static Future<Map<String, dynamic>> getReminderStats(
      {String period = 'week'}) async {
    if (DataModeManager().isOffline) {
      // 本地模式：返回简化数据
      return {
        'total_work_seconds': 0,
        'total_break_seconds': 0,
        'work_count': 0,
        'rest_count': 0,
        'skipped_count': 0,
        'is_active': false
      };
    }
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/reminder/stats?period=$period'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('获取休息提醒统计失败');
  }

  // ── 收集箱 ──

  // 获取收集箱任务
  static Future<Map<String, dynamic>> getInbox() async {
    if (DataModeManager().isOffline) return _localApi.getInbox();
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/inbox'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('获取收集箱失败');
  }

  // 快速添加到收集箱
  static Future<Task> quickAddToInbox(String title, {int? systemTagId}) async {
    if (DataModeManager().isOffline)
      return _localApi.quickAddToInbox(title, systemTagId: systemTagId);
    final headers = await _authHeaders();
    final response = await HttpUtil.post(
      Uri.parse('$baseUrl/inbox'),
      headers: headers,
      body: json.encode({
        'title': title,
        if (systemTagId != null) 'system_tag_id': systemTagId,
      }),
    ).timeout(_postTimeout);
    if (response.statusCode == 201)
      return Task.fromJson(json.decode(response.body));
    throw Exception('快速添加失败');
  }

  // 移动收集箱任务到其他清单
  static Future<Task> moveInboxTask(int taskId, int listId) async {
    if (DataModeManager().isOffline)
      return _localApi.moveInboxTask(taskId, listId);
    final headers = await _authHeaders();
    final response = await HttpUtil.post(
      Uri.parse('$baseUrl/inbox/$taskId/move'),
      headers: headers,
      body: json.encode({'list_id': listId}),
    ).timeout(_postTimeout);
    if (response.statusCode == 200)
      return Task.fromJson(json.decode(response.body));
    throw Exception('移动任务失败');
  }

  // 获取收集箱任务数量
  static Future<int> getInboxCount() async {
    if (DataModeManager().isOffline) return _localApi.getInboxCount();
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/inbox/count'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode == 200) {
      return json.decode(response.body)['count'] ?? 0;
    }
    return 0;
  }

  // ========== 今日回顾 ==========

  // 获取今日回顾
  static Future<Map<String, dynamic>> getTodayReview() async {
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/review/today'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode == 200) {
      return json.decode(response.body);
    }
    throw Exception('获取今日回顾失败');
  }

  // 获取每日趋势（折线图数据）

  // 获取指定天数的任务回顾
  static Future<Map<String, dynamic>> getTasksReview({int days = 7}) async {
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/review/tasks?days=$days'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode == 200) {
      return json.decode(response.body);
    }
    throw Exception('获取任务回顾失败');
  }

  static Future<List<Map<String, dynamic>>> getDailyTrend(
      {int days = 7}) async {
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/analytics/daily-trend?days=$days'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode == 200) {
      final data = json.decode(response.body);
      return (data['days'] as List).cast<Map<String, dynamic>>();
    }
    throw Exception('获取每日趋势失败');
  }

  // 获取时间分配（按系统标签聚合）
  static Future<Map<String, dynamic>> getTimeDistribution() async {
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/analytics/time-distribution'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode == 200) {
      return json.decode(response.body);
    }
    throw Exception('获取时间分配失败');
  }

  // 获取每周回顾
  static Future<Map<String, dynamic>> getWeeklyReview() async {
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/analytics/weekly-review'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode == 200) {
      return json.decode(response.body);
    }
    throw Exception('获取每周回顾失败');
  }

  // ========== Output 统计 ==========

  // 获取 Output 统计
  static Future<Map<String, dynamic>> getOutputStats(
      {String period = 'all'}) async {
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/analytics/output?period=$period'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode == 200) {
      return json.decode(response.body);
    }
    throw Exception('获取 Output 统计失败');
  }

  // 更新系统标签
  static Future<Map<String, dynamic>> updateSystemTag(
    int id, {
    String? name,
    String? icon,
    String? color,
  }) async {
    if (DataModeManager().isOffline)
      return _localApi.updateSystemTag(id, icon: icon, color: color);
    final headers = await _authHeaders();
    final body = <String, dynamic>{};
    if (name != null) body['name'] = name;
    if (icon != null) body['icon'] = icon;
    if (color != null) body['color'] = color;
    final response = await HttpUtil.put(
      Uri.parse('$baseUrl/system-tags/$id'),
      headers: headers,
      body: json.encode(body),
    ).timeout(_postTimeout);
    if (response.statusCode == 200) {
      return json.decode(response.body);
    }
    throw Exception('更新系统标签失败');
  }

  // 获取四维度状态摘要
  static Future<Map<String, dynamic>> getDimensionSummary() async {
    if (DataModeManager().isOffline) {
      return ReviewLocalService().computeDimensionSummary();
    }
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/analytics/dimension-summary'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode == 200) {
      return json.decode(response.body);
    }
    throw Exception('获取维度摘要失败');
  }

  // 获取今日番茄钟会话
  static Future<Map<String, dynamic>> getTodaySessions() async {
    if (DataModeManager().isOffline) {
      // 本地模式：返回简化数据
      return {'count': 0, 'total_minutes': 0};
    }
    final headers = await _authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('$baseUrl/sessions/today'),
      headers: headers,
    ).timeout(_getTimeout);
    if (response.statusCode == 200) {
      return json.decode(response.body);
    }
    throw Exception('获取今日会话失败');
  }
}
