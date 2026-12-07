import 'dart:convert';

import 'package:http/http.dart' as http;

import '../api_service.dart';
import '../auth_service.dart';
import '../data_mode_manager.dart';
import '../http_util.dart';

/// Online account-bound token management; never cache or log a secret.
class AccessTokenApi {
  AccessTokenApi(this.accountId) : generation = DataModeManager().generation;
  final int accountId;
  final int generation;

  bool get modeValid => DataModeManager().isCloud &&
      DataModeManager().generation == generation;

  Future<void> verify() async {
    if (!modeValid || (await AuthService.getUser())?.id != accountId || !modeValid) {
      throw const AccessTokenRejected('账号或数据模式已变化，请重新进入。');
    }
  }

  Future<http.Response> _request(String method, String path, {Map<String, Object?>? body}) async {
    ApiService.validateCloudEndpoint();
    final uri = Uri.parse(ApiService.baseUrl + path);
    if (uri.scheme != 'https' &&
        !(uri.scheme == 'http' && ['localhost', '127.0.0.1', '::1'].contains(uri.host))) {
      throw const AccessTokenRejected('访问令牌管理需要 HTTPS 连接。');
    }
    await verify();
    final headers = await ApiService.authHeaders();
    await verify();
    final auth = headers['Authorization'];
    if (auth == null || !auth.startsWith('Bearer ') ||
        AuthService.cloudAccountIdForToken(auth.substring(7)) != accountId) {
      throw const AccessTokenRejected('云端登录已失效，请重新登录。');
    }
    final timeout = method == 'GET' ? ApiService.getTimeout : ApiService.postTimeout;
    late http.Response response;
    try {
      response = switch (method) {
        'GET' => await HttpUtil.get(uri, headers: headers, expectedAccountId: accountId, timeout: timeout),
        'POST' => await HttpUtil.post(uri, headers: headers, body: jsonEncode(body),
          expectedAccountId: accountId, beforeSend: verify, timeout: timeout),
        'DELETE' => await HttpUtil.delete(uri, headers: headers,
          expectedAccountId: accountId, beforeSend: verify, timeout: timeout),
        _ => throw StateError('invalid method'),
      };
      await verify();
    } catch (_) {
      if (method != 'GET') throw const AccessTokenUnconfirmed();
      throw const AccessTokenRejected('读取未确认，请重新读取。');
    }
    final expected = method == 'GET' ? 200 : method == 'POST' ? 201 : 204;
    if (response.statusCode == expected) return response;
    if (response.statusCode == 400 || response.statusCode == 401 ||
        response.statusCode == 403 || response.statusCode == 404) {
      throw AccessTokenRejected(switch (response.statusCode) {
        400 => '参数无效，请核对名称、来源及权限。',
        401 => '云端登录已失效，请重新登录。',
        403 => '权限不足。',
        _ => '目标不存在或当前服务端尚未支持该接口。',
      });
    }
    if (method != 'GET') throw const AccessTokenUnconfirmed();
    throw const AccessTokenRejected('读取未确认，请重新读取。');
  }

  Future<List<AccessTokenMetadata>> list() async {
    final response = await _request('GET', '/auth/integration-tokens');
    final raw = jsonDecode(response.body);
    if (raw is! List) throw const FormatException('令牌列表格式无效');
    final rows = raw.map((row) => AccessTokenMetadata.fromJson(row)).toList();
    if (rows.map((r) => r.id).toSet().length != rows.length) {
      throw const FormatException('令牌列表身份无效');
    }
    return rows;
  }

  Future<List<({int id, String name})>> sources() async {
    final response = await _request('GET', '/record-sources');
    final raw = jsonDecode(response.body);
    if (raw is! List) throw const FormatException('来源列表格式无效');
    final rows = <({int id, String name})>[];
    final ids = <int>{};
    for (final row in raw) {
      if (row is! Map || row['id'] is! int || row['name'] is! String ||
          (row['id'] as int) <= 0 || !ids.add(row['id'] as int)) {
        throw const FormatException('来源列表身份无效');
      }
      if (row['disabled_at'] == null) rows.add((id: row['id'] as int, name: row['name'] as String));
    }
    return rows;
  }

  Future<String> create({required String name, required int days,
      required Set<String> scopes, required bool inbox, required String issueRequestId, int? sourceId}) async {
    final response = await _request('POST', '/auth/integration-tokens', body: {
      'name': name, 'expires_in_days': days, 'inbox_write': inbox,
      'scopes': scopes.toList(), 'include_default_reads': false, 'issue_request_id': issueRequestId, if (sourceId != null) 'record_source_id': sourceId,
    });
    try {
      final raw = jsonDecode(response.body);
      final metadata = AccessTokenMetadata.fromJson(raw);
      final expectedScopes = sourceId == null
        ? {if (inbox) 'inbox:write', ...scopes}
        : scopes;
      final secret = (raw as Map)['token'];
      if (metadata.name != name || metadata.sourceId != sourceId || metadata.issueRequestId != issueRequestId ||
          metadata.revokedAt != null || (days == 0) != (metadata.expiresAt == null) ||
          !metadata.scopes.toSet().containsAll(expectedScopes) ||
          !expectedScopes.containsAll(metadata.scopes) ||
          secret is! String || !RegExp(r'^sl_int_[A-Za-z0-9_-]{43}$').hasMatch(secret)) {
        throw const AccessTokenUnconfirmed();
      }
      await verify();
      return secret;
    } catch (_) {
      throw const AccessTokenUnconfirmed();
    }
  }

  Future<void> revoke(int id) async {
    if (id <= 0) throw const AccessTokenRejected('无效令牌 ID。');
    await _request('DELETE', '/auth/integration-tokens/$id');
  }
}

class AccessTokenRejected implements Exception {
  const AccessTokenRejected(this.message);
  final String message;
}

class AccessTokenUnconfirmed implements Exception {
  const AccessTokenUnconfirmed();
}

/// Metadata deliberately excludes token and token hash.
class AccessTokenMetadata {
  const AccessTokenMetadata({required this.id, required this.name,
    required this.scopes, required this.expiresAt, required this.revokedAt,
    required this.lastUsedAt, required this.sourceId, this.issueRequestId});
  final int id;
  final String name;
  final List<String> scopes;
  final DateTime? expiresAt, revokedAt, lastUsedAt;
  final int? sourceId;
  final String? issueRequestId;

  factory AccessTokenMetadata.fromJson(Object? raw) {
    if (raw is! Map || raw['id'] is! int || (raw['id'] as int) <= 0 ||
        raw['name'] is! String || raw['scopes'] is! List ||
        (raw['scopes'] as List).any((s) => s is! String) ||
        (raw['issue_request_id'] != null && (raw['issue_request_id'] is! String ||
          !RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}
        !raw.containsKey('expires_at') || !raw.containsKey('revoked_at') ||
        (raw['record_source_id'] != null &&
            (raw['record_source_id'] is! int || (raw['record_source_id'] as int) <= 0))) {
      throw const FormatException('令牌元数据格式无效');
    }
    DateTime? date(String key) {
      final value = raw[key];
      if (value == null) return null;
      if (value is! String) throw const FormatException('令牌时间格式无效');
      final parsed = DateTime.tryParse(value);
      if (parsed == null) throw const FormatException('令牌时间格式无效');
      return parsed;
    }
    return AccessTokenMetadata(id: raw['id'] as int, name: raw['name'] as String,
      scopes: List<String>.unmodifiable(raw['scopes'] as List), expiresAt: date('expires_at'),
      revokedAt: date('revoked_at'), lastUsedAt: date('last_used_at'),
      sourceId: raw['record_source_id'] as int?, issueRequestId: raw['issue_request_id'] as String?);
  }

  String get status => revokedAt != null ? '已撤销' :
    expiresAt != null && !expiresAt!.isAfter(DateTime.now()) ? '已到期' : '有效';
}
).hasMatch(raw['issue_request_id'] as String))) ||
        !raw.containsKey('expires_at') || !raw.containsKey('revoked_at') ||
        (raw['record_source_id'] != null &&
            (raw['record_source_id'] is! int || (raw['record_source_id'] as int) <= 0))) {
      throw const FormatException('令牌元数据格式无效');
    }
    DateTime? date(String key) {
      final value = raw[key];
      if (value == null) return null;
      if (value is! String) throw const FormatException('令牌时间格式无效');
      final parsed = DateTime.tryParse(value);
      if (parsed == null) throw const FormatException('令牌时间格式无效');
      return parsed;
    }
    return AccessTokenMetadata(id: raw['id'] as int, name: raw['name'] as String,
      scopes: List<String>.unmodifiable(raw['scopes'] as List), expiresAt: date('expires_at'),
      revokedAt: date('revoked_at'), lastUsedAt: date('last_used_at'),
      sourceId: raw['record_source_id'] as int?, issueRequestId: raw['issue_request_id'] as String?);
  }

  String get status => revokedAt != null ? '已撤销' :
    expiresAt != null && !expiresAt!.isAfter(DateTime.now()) ? '已到期' : '有效';
}
