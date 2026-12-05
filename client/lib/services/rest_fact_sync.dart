import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite/sqflite.dart';

import '../db/local_db.dart';
import '../repositories/cloud_record_intent_store.dart';
import 'api_service.dart';
import 'auth_service.dart';
import 'cloud_record_capability.dart';
import 'data_mode_manager.dart';
import 'http_util.dart';
import 'sync_service.dart';

/// Immutable completed facts use the existing device reminder row as outbox.
/// Legacy rows, device-only rows and unconfirmed identity are never queued.
class RestFactSync {
  static final RestFactSync _instance = RestFactSync._();
  factory RestFactSync() => _instance;
  RestFactSync._();

  static const _preview = bool.fromEnvironment('SLOWLIGHT_RECORDS_PREVIEW');
  static final _keyPattern = RegExp(r'^rest-[0-9a-f]{32}$');
  static final _devicePattern = RegExp(r'^[0-9a-f]{64}$');
  bool _running = false;

  /// Snapshot mode/account at the start event, not the eventual upload.
  /// 0 = Local, -1 = Cloud with unconfirmed identity; null is legacy only.
  static Future<Map<String,Object?>> captureStart() async {
    final mode = DataModeManager();
    final generation = mode.generation;
    if (mode.isLocal) return {'rest_account_id': 0};
    final accountId = await AuthService.captureCloudAccountId();
    if (accountId == null || !mode.isCloud || generation != mode.generation) {
      return {'rest_account_id': -1};
    }
    try {
      final device = await SyncService().ensureDeviceId();
      if (device.isEmpty) return {'rest_account_id': -1};
      if (!mode.isCloud || generation != mode.generation ||
          await AuthService.captureCloudAccountId() != accountId ||
          generation != mode.generation) {
        return {'rest_account_id': -1};
      }
      return {
        'rest_account_id': accountId,
        'rest_client_key': CloudRecordIntentStore.newRequestId().replaceFirst('record-', 'rest-'),
        // Stable device identity, without transmitting the device hostname.
        'rest_device_id': sha256.convert(utf8.encode(device)).toString(),
      };
    } catch (_) {
      return {'rest_account_id': -1};
    }
  }

  static Map<String,Object?> wireFor(Map<String,Object?> row, int accountId) {
    final key = row['rest_client_key'], device = row['rest_device_id'];
    final start = row['rest_started_utc'], end = row['rest_ended_utc'];
    final seconds = row['duration_seconds'];
    final a = start is String ? DateTime.tryParse(start) : null;
    final b = end is String ? DateTime.tryParse(end) : null;
    if (accountId <= 0 || row['rest_account_id'] != accountId ||
        row['type'] != 'rest' || row['skipped'] != 0 || row['synced'] != 0 ||
        row['ended_at'] == null ||
        key is! String || !_keyPattern.hasMatch(key) ||
        device is! String || !_devicePattern.hasMatch(device) ||
        a == null || b == null || !a.isUtc || !b.isUtc ||
        seconds is! int || seconds <= 0 ||
        a.microsecondsSinceEpoch % 1000 != 0 ||
        b.microsecondsSinceEpoch % 1000 != 0 ||
        b.difference(a).inSeconds != seconds) {
      throw const FormatException('休息事实未确认或账号不符');
    }
    return {
      'account_id': accountId, 'client_key': key, 'device_id': device,
      'started_at': a.toIso8601String(), 'ended_at': b.toIso8601String(),
      'duration_seconds': seconds,
    };
  }

  static int receiptId(http.Response response, Map<String,Object?> wire) {
    if (response.statusCode != 200 || response.bodyBytes.length > 16 * 1024) {
      throw StateError('休息同步结果未确认');
    }
    final body = jsonDecode(response.body);
    final fact = body is Map ? body['rest_fact'] : null;
    if (body is! Map || body['version'] != 1 || fact is! Map ||
        fact['id'] is! int || (fact['id'] as int) <= 0 ||
        fact['account_id'] is! int || fact['account_id'] != wire['account_id'] ||
        fact['client_key'] != wire['client_key'] ||
        fact['device_id'] != wire['device_id'] ||
        fact['duration_seconds'] is! int ||
        fact['duration_seconds'] != wire['duration_seconds']) {
      throw const FormatException('休息回执身份不符');
    }
    for (final field in ['started_at', 'ended_at']) {
      final value = fact[field];
      final actual = value is String ? DateTime.tryParse(value) : null;
      final expected = DateTime.parse(wire[field] as String);
      if (actual == null || !actual.isUtc || !actual.isAtSameMomentAs(expected)) {
        throw const FormatException('休息回执时间不符');
      }
    }
    return fact['id'] as int;
  }

  static Future<bool> uploadBatch(Database db, int accountId, {
    required Future<bool> Function() valid,
    required Future<http.Response> Function(Map<String,Object?> wire) post,
  }) async {
    if (accountId <= 0 || !await valid()) return false;
    final rows = await db.query('reminder_sessions',
      where: "rest_account_id = ? AND rest_client_key IS NOT NULL "
          "AND synced = 0 AND type = 'rest' AND ended_at IS NOT NULL "
          "AND skipped = 0 AND duration_seconds > 0",
      whereArgs: [accountId], orderBy: 'id ASC', limit: 50);
    for (final row in rows) {
      if (!await valid()) return false;
      final wire = wireFor(row, accountId);
      final id = receiptId(await post(wire), wire);
      if (!await valid()) return false;
      // Ack only the exact original row and frozen payload, never a newer
      // interval or legacy ID=0 receipt. Failure leaves the same key replayable.
      final changed = await db.update('reminder_sessions', {
        'synced': 1, 'server_id': id,
      }, where: 'id = ? AND rest_account_id = ? AND rest_client_key = ? '
          'AND rest_device_id = ? AND rest_started_utc = ? AND rest_ended_utc = ? '
          "AND type = 'rest' AND skipped = 0 AND duration_seconds = ? AND synced = 0",
        whereArgs: [row['id'], accountId, wire['client_key'], wire['device_id'],
          row['rest_started_utc'], row['rest_ended_utc'], wire['duration_seconds']]);
      if (changed != 1) return false;
    }
    if (!await valid()) return false;
    final remaining = await db.query('reminder_sessions', columns: ['id'],
      where: "rest_account_id = ? AND rest_client_key IS NOT NULL "
          "AND synced = 0 AND type = 'rest' AND ended_at IS NOT NULL "
          "AND skipped = 0 AND duration_seconds > 0", whereArgs: [accountId], limit: 1);
    return remaining.isEmpty && await valid();
  }

  /// Single-flight, bounded preview upload. Unknown outcomes remain pending;
  /// exact replay is safe because the server commits by account/client key.
  Future<bool> syncNow() async {
    if (!_preview || !DataModeManager().isCloud || _running) return false;
    _running = true;
    final generation = DataModeManager().generation;
    try {
      final account = await AuthService.captureCloudAccountId();
      if (account == null) return false;
      Future<bool> valid() async => DataModeManager().isCloud &&
          DataModeManager().generation == generation &&
          await AuthService.captureCloudAccountId() == account &&
          DataModeManager().generation == generation;
      final db = await LocalDb().database;
      if (!await valid()) return false;
      final pending = await db.query('reminder_sessions', columns: ['id'],
        where: "rest_account_id = ? AND rest_client_key IS NOT NULL "
            "AND synced = 0 AND type = 'rest' AND ended_at IS NOT NULL "
            "AND skipped = 0 AND duration_seconds > 0", whereArgs: [account], limit: 1);
      if (pending.isEmpty) return true;
      final capability = await CloudRecordCapability.requirePreview(account, valid: valid);
      if (capability.restFactsVersion != 1) return false;
      return await uploadBatch(db, account, valid: valid, post: (wire) async {
        final headers = await ApiService.authHeaders();
        if (!await valid() || headers['Authorization'] == null) {
          throw StateError('云端账号或凭据已变化');
        }
        return HttpUtil.post(Uri.parse('${ApiService.baseUrl}/reminder/rest-facts'),
          headers: headers, body: jsonEncode(wire), timeout: ApiService.postTimeout);
      });
    } catch (_) {
      return false;
    } finally {
      _running = false;
    }
  }
}
