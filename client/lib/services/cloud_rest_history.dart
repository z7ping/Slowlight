import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:sqflite/sqflite.dart';

import '../db/cloud_cache_db.dart';
import '../models/actual_rest.dart';
import 'api_service.dart';
import 'auth_service.dart';
import 'cloud_record_capability.dart';
import 'data_mode_manager.dart';
import 'http_util.dart';

/// Server-confirmed, immutable facts only. Cache exact device calendar
/// windows in the existing account-scoped Cloud Cache.
class CloudRestHistory {
  static const _preview = bool.fromEnvironment('SLOWLIGHT_RECORDS_PREVIEW');
  static const _maxBytes = 2 * 1024 * 1024;
  static final _key = RegExp(r'^rest-[0-9a-f]{32}$');
  static final _device = RegExp(r'^[0-9a-f]{64}$');

  static DateTime? _instant(Object? raw) {
    final value = raw is String ? DateTime.tryParse(raw) : null;
    return value != null && value.isUtc ? value : null;
  }

  static List<ActualRest> decode(String payload, int account,
      DateTime start, DateTime end) {
    if (account <= 0 || !end.isAfter(start) || utf8.encode(payload).length > _maxBytes) {
      throw const FormatException('休息历史范围无效');
    }
    final body = jsonDecode(payload);
    if (body is! Map || body['version'] != 1 ||
        body['account_id'] is! int || body['account_id'] != account ||
        body['complete'] != true || _instant(body['from']) != start.toUtc() ||
        _instant(body['until']) != end.toUtc() ||
        body['rows'] is! List || (body['rows'] as List).length > 2000) {
      throw const FormatException('休息历史响应未确认');
    }
    final ids = <int>{};
    final keys = <String>{};
    final rows = <ActualRest>[];
    for (final item in body['rows'] as List) {
      if (item is! Map) throw const FormatException('休息事实无效');
      final id = item['id'], owner = item['account_id'];
      final key = item['client_key'], device = item['device_id'];
      final a = _instant(item['started_at']), b = _instant(item['ended_at']);
      final seconds = item['duration_seconds'];
      if (id is! int || id <= 0 || !ids.add(id) ||
          owner is! int || owner != account ||
          key is! String || !_key.hasMatch(key) || !keys.add(key) ||
          device is! String || !_device.hasMatch(device) ||
          a == null || b == null || a.isBefore(start) || !a.isBefore(end) ||
          a.microsecondsSinceEpoch % 1000 != 0 || b.microsecondsSinceEpoch % 1000 != 0 ||
          seconds is! int || seconds <= 0 || seconds > 86400 ||
          b.difference(a).inSeconds != seconds ||
          b.difference(a) > const Duration(hours: 24)) {
        throw const FormatException('休息事实归属、时间或身份无效');
      }
      rows.add(ActualRest(id: id, startedAt: a.toLocal(),
          endedAt: b.toLocal(), seconds: seconds));
    }
    rows.sort((a,b) {
      final time = a.startedAt.compareTo(b.startedAt);
      return time != 0 ? time : a.id.compareTo(b.id);
    });
    return rows;
  }

  static Future<ActualRestResult> load(DateTime start, DateTime end) async {
    if (!_preview || !DataModeManager().isCloud) {
      throw StateError('云端休息历史尚未开放');
    }
    final generation = DataModeManager().generation;
    final account = await AuthService.captureCloudAccountId();
    if (account == null) throw StateError('云端身份未确认');
    final db = await CloudCacheDb().database;
    Future<bool> valid() async => db.isOpen &&
        DataModeManager().isCloud && DataModeManager().generation == generation &&
        CloudCacheDb().currentAccountId == account &&
        await AuthService.captureCloudAccountId() == account &&
        DataModeManager().generation == generation &&
        CloudCacheDb().currentAccountId == account && db.isOpen;
    return loadWindow(db, account, start, end, valid: valid, fetch: () async {
      final capability = await CloudRecordCapability.requirePreview(account, valid: valid);
      if (capability.restHistoryVersion != 1) throw StateError('云端休息历史能力未确认');
      final headers = await ApiService.authHeaders();
      if (!await valid() || headers['Authorization'] == null) {
        throw StateError('云端身份已变化');
      }
      return HttpUtil.get(Uri.parse('${ApiService.baseUrl}/reminder/rest-facts').replace(
        queryParameters: {'account_id': account.toString(),
          'from': start.toUtc().toIso8601String(), 'until': end.toUtc().toIso8601String()}),
        headers: headers, timeout: ApiService.getTimeout);
    });
  }

  static Future<ActualRestResult> loadWindow(Database db, int account,
      DateTime start, DateTime end, {
    required Future<bool> Function() valid,
    required Future<http.Response> Function() fetch,
  }) async {
    if (!end.isAfter(start) || end.difference(start) > const Duration(days: 33) ||
        !await valid()) throw StateError('休息历史范围或账号已变化');
    final from = start.toUtc().toIso8601String(), until = end.toUtc().toIso8601String();
    final requestedAt = DateTime.now().toUtc().toIso8601String();
    Future<List<Map<String,Object?>>> cached(DatabaseExecutor executor) =>
        executor.query('cloud_rest_history', where: 'range_start = ? AND range_end = ?',
            whereArgs: [from, until], limit: 1);
    try {
      final response = await fetch();
      if (response.statusCode != 200 || response.bodyBytes.length > _maxBytes) {
        throw StateError('休息历史读取未确认');
      }
      final payload = utf8.decode(response.bodyBytes);
      final rows = decode(payload, account, start, end);
      if (!await valid()) throw StateError('云端身份已变化');
      final selected = await db.transaction((txn) async {
        if (!await valid()) throw StateError('云端身份已变化');
        final previous = await cached(txn);
        if (previous.isNotEmpty &&
            (previous.single['fetched_at'] as String).compareTo(requestedAt) > 0) {
          return decode(previous.single['payload'] as String, account, start, end);
        }
        await txn.insert('cloud_rest_history', {
          'range_start':from, 'range_end':until, 'payload':payload, 'fetched_at':requestedAt,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        // Bound storage; a missing cached window is unknown, not an empty day.
        await txn.execute('DELETE FROM cloud_rest_history WHERE rowid NOT IN '
            '(SELECT rowid FROM cloud_rest_history ORDER BY fetched_at DESC, rowid DESC LIMIT 12)');
        if (!await valid()) throw StateError('云端身份已变化');
        return rows;
      });
      if (!await valid()) throw StateError('云端身份已变化');
      return (rows:selected, complete:true);
    } catch (_) {
      if (!await valid()) rethrow;
      final previous = await cached(db);
      if (previous.isEmpty || !await valid()) rethrow;
      final rows = decode(previous.single['payload'] as String, account, start, end);
      if (!await valid()) rethrow;
      return (rows:rows, complete:false);
    }
  }
}
