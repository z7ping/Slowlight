import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_service.dart';
import 'http_util.dart';

/// Only the authenticated server's explicit, account-bound contract can
/// authorize a new-domain transport. A legacy 200 response is insufficient.
class CloudRecordCapability {
  final int restFactsVersion;
  final int restHistoryVersion;
  final bool releaseReady;

  const CloudRecordCapability._(this.restFactsVersion, this.restHistoryVersion, this.releaseReady);

  static CloudRecordCapability parse(http.Response response, int accountId) {
    if (response.statusCode != 200 || accountId <= 0 ||
        response.bodyBytes.length > 16 * 1024) {
      throw const FormatException('云端记录能力未确认');
    }
    final raw = jsonDecode(response.body);
    final caps = raw is Map<String, dynamic> ? raw['record_capabilities'] : null;
    if (caps is! Map<String, dynamic> ||
        caps['version'] is! int || caps['version'] != 1 ||
        caps['account_id'] is! int || caps['account_id'] != accountId ||
        caps['record_domain_version'] is! int || caps['record_domain_version'] != 1 ||
        caps['record_intents_version'] is! int || caps['record_intents_version'] != 1 ||
        caps['rest_facts_version'] is! int ||
        !const [0, 1].contains(caps['rest_facts_version']) ||
        (caps.containsKey('rest_history_version') &&
          (caps['rest_history_version'] is! int || !const [0, 1].contains(caps['rest_history_version']))) ||
        caps['release_ready'] is! bool ||
        (caps['release_ready'] == true && (caps['rest_facts_version'] != 1 ||
          caps['rest_history_version'] != 1))) {
      throw const FormatException('云端记录协议不兼容或账号不符');
    }
    return CloudRecordCapability._(
      caps['rest_facts_version'] as int, (caps['rest_history_version'] as int?) ?? 0,
      caps['release_ready'] as bool);
  }

  /// No cached approval across sessions or servers. Recheck before each
  /// preview synchronization / explicit config mutation / cache reset.
  static Future<CloudRecordCapability> requirePreview(int accountId, {
    required Future<bool> Function() valid,
    Future<http.Response> Function(Uri, Map<String,String>)? get,
    Future<Map<String,String>> Function()? headers,
  }) async {
    if (accountId <= 0 || !await valid()) {
      throw StateError('云端账号已变化');
    }
    if (headers == null) ApiService.validateCloudEndpoint();
    final auth = await (headers?.call() ?? ApiService.authHeaders());
    if (!await valid() || auth['Authorization'] == null) {
      throw StateError('云端账号或凭据未确认');
    }
    final uri = Uri.parse('${ApiService.baseUrl}/sync/changes').replace(
      queryParameters: {
        'record_capabilities': '1',
        'record_account_id': accountId.toString(),
        // Older servers ignore the new query parameters; a bounded recent
        // window avoids requesting their entire ordinary data projection.
        'since': DateTime.now().toUtc().toIso8601String(),
      });
    final response = await (get?.call(uri, auth) ??
        HttpUtil.get(uri, headers: auth, expectedAccountId: accountId,
            timeout: ApiService.getTimeout));
    if (!await valid()) throw StateError('云端账号已变化');
    return parse(response, accountId);
  }
}
