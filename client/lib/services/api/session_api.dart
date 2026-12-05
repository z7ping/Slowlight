import 'dart:convert';
import 'package:http/http.dart' as http;

import '../../repositories/local_session_repository.dart';
import '../api_service.dart';
import '../auth_service.dart';
import '../data_mode_manager.dart';
import '../http_util.dart';

/// 番茄钟 / WorkSession 数据入口。
///
/// Data Mode 只决定数据来源：
/// - Local → SQLite
/// - Cloud → Slowlight Server
class SessionApi {
  static final LocalSessionRepository _local = LocalSessionRepository();

  // All cloud session operations use the identity captured before acquiring
  // credentials, including a possible unauthorized-response retry.
  static Future<http.Response> _request(String path, {String? body,
      bool write = false}) async {
    final generation = DataModeManager().generation;
    final accountId = (await AuthService.getUser())?.id;
    Future<void> verify() async {
      final user = await AuthService.getUser();
      if (accountId == null || user?.id != accountId ||
          !DataModeManager().isCloud ||
          DataModeManager().generation != generation) {
        throw StateError('专注账号或数据模式已变化');
      }
    }
    await verify();
    final headers = await ApiService.authHeaders();
    await verify();
    final uri = Uri.parse('${ApiService.baseUrl}$path');
    final response = write
        ? await HttpUtil.post(uri, headers: headers, body: body,
            expectedAccountId: accountId, beforeSend: verify,
            timeout: ApiService.postTimeout)
        : await HttpUtil.get(uri, headers: headers,
            expectedAccountId: accountId, timeout: ApiService.getTimeout);
    await verify();
    return response;
  }

  static Future<Map<String, dynamic>> startSession(
    String sessionType, {
    int? taskId,
    int? targetMinutes,
    String device = 'desktop',
    bool requireInactive = false,
  }) async {
    if (DataModeManager().isLocal) {
      return _local.startSession(
        sessionType,
        taskId: taskId,
        targetMinutes: targetMinutes,
        device: device,
        requireInactive: requireInactive,
      );
    }

    final body = <String, dynamic>{
      'session_type': sessionType,
      'device': device,
      if (requireInactive) 'require_inactive': true,
    };
    if (taskId != null) body['task_id'] = taskId;
    if (targetMinutes != null) body['target_minutes'] = targetMinutes;
    final response = await _request('/sessions/start', write: true, body: json.encode(body));
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('开始会话失败');
  }

  static Future<Map<String, dynamic>> endSession({
    int? systemTagId,
    int? sessionId,
    int? expectedRevision,
    bool naturallyCompleted = false,
  }) async {
    if (DataModeManager().isLocal) {
      return _local.endSession(
        systemTagId: systemTagId,
        sessionId: sessionId,
        expectedRevision: expectedRevision,
        naturallyCompleted: naturallyCompleted,
      );
    }

    final body = <String, dynamic>{};
    if (systemTagId != null) body['system_tag_id'] = systemTagId;
    if (sessionId != null) body['session_id'] = sessionId;
    if (expectedRevision != null) body['expected_revision'] = expectedRevision;
    if (naturallyCompleted) body['naturally_completed'] = true;
    final response = await _request('/sessions/end', write: true,
        body: body.isEmpty ? null : json.encode(body));
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('结束会话失败');
  }

  static Future<Map<String, dynamic>> pauseSession(int sessionId, int revision) =>
      _transitionSession(sessionId, revision, pause: true);

  static Future<Map<String, dynamic>> resumeSession(int sessionId, int revision) =>
      _transitionSession(sessionId, revision, pause: false);

  static Future<Map<String, dynamic>> _transitionSession(int sessionId, int revision, {required bool pause}) async {
    if (DataModeManager().isLocal) {
      return pause ? _local.pauseSession(sessionId, revision) : _local.resumeSession(sessionId, revision);
    }
    final action = pause ? 'pause' : 'resume';
    final response = await _request('/sessions/$action', write: true,
        body: json.encode({'session_id': sessionId, 'expected_revision': revision}));
    if (response.statusCode == 200) return json.decode(response.body);
    throw StateError('切换专注状态失败（${response.statusCode}），请刷新会话状态');
  }

  static Future<Map<String, dynamic>> getActiveSession() async {
    if (DataModeManager().isLocal) return _local.getActiveSession();

    final response = await _request('/sessions/active');
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('获取活跃会话失败');
  }

  static Future<Map<String, dynamic>> getSessionStats({
    String period = 'week',
  }) async {
    if (DataModeManager().isLocal) {
      return _local.getSessionStats(period: period);
    }

    final response = await _request('/sessions/stats?period=$period');
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('获取统计数据失败');
  }

  static Future<Map<String, dynamic>> getTodaySessionStats() async {
    if (DataModeManager().isLocal) return _local.getTodaySessionStats();

    final response = await _request('/sessions/today');
    if (response.statusCode == 200) return json.decode(response.body);
    throw Exception('获取今日统计失败');
  }
}
