import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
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
  Future<bool>? _inFlight;
  bool _reconciling = false;
  final confirmedRevision = ValueNotifier<int>(0);
  static const _pendingWhere = "rest_account_id = ? AND rest_client_key IS NOT NULL "
      "AND synced = 0 AND type = 'rest' AND ended_at IS NOT NULL "
      "AND skipped = 0 AND duration_seconds > 0";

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
        seconds is! int || seconds <= 0 || seconds > 86400 ||
        b.difference(a) > const Duration(hours:24) ||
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

  static Future<int> pendingCount(int accountId) async {
    if (!_preview || accountId <= 0) return 0;
    final db = await LocalDb().database;
    final rows = await db.rawQuery('SELECT COUNT(*) AS cnt FROM reminder_sessions WHERE $_pendingWhere',[accountId]);
    return rows.single['cnt'] as int;
  }

  static Future<int> _ack(Database db, Map<String,Object?> row, int accountId,
      Map<String,Object?> wire, int id) => db.update('reminder_sessions', {
        'synced': 1, 'server_id': id, 'rest_sync_error': null,
      }, where: 'id = ? AND rest_account_id = ? AND rest_client_key = ? '
          'AND rest_device_id = ? AND rest_started_utc = ? AND rest_ended_utc = ? '
          "AND type = 'rest' AND skipped = 0 AND duration_seconds = ? AND synced = 0",
        whereArgs: [row['id'], accountId, wire['client_key'], wire['device_id'],
          row['rest_started_utc'], row['rest_ended_utc'], wire['duration_seconds']]);

  static Future<void> _block(Database db, Map<String,Object?> row, int accountId, String reason) async {
    await db.update('reminder_sessions', {'rest_sync_error':reason},
      where: 'id = ? AND rest_account_id = ? AND rest_client_key = ? AND synced = 0',
      whereArgs: [row['id'],accountId,row['rest_client_key']]);
  }

  static Future<bool> uploadBatch(Database db, int accountId, {
    required Future<bool> Function() valid,
    required Future<http.Response> Function(Map<String,Object?> wire) post,
    VoidCallback? onAck,
  }) async {
    if (accountId <= 0 || !await valid()) return false;
    final rows = await db.query('reminder_sessions',
      where: '$_pendingWhere AND rest_sync_error IS NULL',
      whereArgs: [accountId], orderBy: 'id ASC', limit: 50);
    for (final row in rows) {
      if (!await valid()) return false;
      late Map<String,Object?> wire;
      try { wire = wireFor(row, accountId); }
      on FormatException {
        if (!await valid()) return false;
        await _block(db,row,accountId,'invalid_local');
        continue;
      }
      final response = await post(wire);
      if (!await valid()) return false;
      if ((response.statusCode == 400 || response.statusCode == 409) &&
          response.bodyBytes.length <= 16*1024) {
        final body = jsonDecode(response.body);
        final code = body is Map ? body['code'] : null;
        if ((response.statusCode == 400 && code == 'invalid_rest_fact') ||
            (response.statusCode == 409 && code == 'rest_fact_conflict')) {
          await _block(db,row,accountId,code as String);
          continue;
        }
      }
      final id = receiptId(response, wire);
      if (!await valid()) return false;
      final changed = await _ack(db,row,accountId,wire,id);
      if (changed != 1) return false;
      onAck?.call();
    }
    if (!await valid()) return false;
    final remaining = await db.query('reminder_sessions', columns: ['id'],
      where: _pendingWhere, whereArgs: [accountId], limit: 1);
    return remaining.isEmpty && await valid();
  }

  /// Read-only remote verification. A matching GET receipt can acknowledge
  /// a lost response; an exact 404 can release a rejected row for safe
  /// same-key replay, but never counts as a successful write.
  static Future<SyncReconciliationReport> reconcileBatch(Database db, int accountId, {
    required Future<bool> Function() valid,
    required Future<http.Response> Function(String key) get,
    VoidCallback? onAck,
  }) async {
    if (accountId <= 0 || !await valid()) throw StateError('云端账号已变化');
    final all = await db.rawQuery('SELECT COUNT(*) AS cnt FROM reminder_sessions WHERE $_pendingWhere',[accountId]);
    final rows = await db.query('reminder_sessions', where: _pendingWhere,
        whereArgs:[accountId], orderBy: 'id ASC', limit: 50);
    var verified=0, conflicts=0, unknown=(all.single['cnt'] as int)-rows.length;
    if (unknown < 0) unknown=0;
    for (final row in rows) {
      if (!await valid()) throw StateError('云端账号已变化');
      late Map<String,Object?> wire;
      try { wire=wireFor(row,accountId); }
      on FormatException { conflicts++; continue; }
      try {
        final response=await get(wire['client_key'] as String);
        if (!await valid()) throw StateError('云端账号已变化');
        if (response.bodyBytes.length > 16*1024) { unknown++; continue; }
        if (response.statusCode == 404) {
          final body=jsonDecode(response.body);
          if (body is Map && body['version']==1 && body['account_id']==accountId &&
              body['client_key']==wire['client_key'] && body['code']=='rest_fact_not_found') {
            // Explicit verification permits a retry of the exact same key.
            // Do not clear invalid local payloads or pretend 404 is an ACK.
            await db.update('reminder_sessions', {'rest_sync_error':null},
              where:'id = ? AND rest_account_id = ? AND rest_client_key = ? AND synced = 0',
              whereArgs:[row['id'],accountId,wire['client_key']]);
          }
          unknown++;
          continue;
        }
        if (response.statusCode != 200) { unknown++; continue; }
        int id;
        try { id=receiptId(response,wire); }
        on FormatException {
          // A server-owned immutable key with different payload is a
          // conflict, not authority to overwrite or create another key.
          final body=jsonDecode(response.body);
          final fact=body is Map ? body['rest_fact'] : null;
          if (fact is Map && fact['account_id']==accountId &&
              fact['client_key']==wire['client_key'] && fact['id'] is int &&
              (fact['id'] as int)>0) {
            await _block(db,row,accountId,'rest_fact_conflict');
            conflicts++;
          } else { unknown++; }
          continue;
        }
        if (!await valid()) throw StateError('云端账号已变化');
        if (await _ack(db,row,accountId,wire,id)==1) {
          verified++; onAck?.call();
        } else { unknown++; }
      } catch (_) {
        if (!await valid()) rethrow;
        unknown++;
      }
    }
    if (!await valid()) throw StateError('云端账号已变化');
    return SyncReconciliationReport(verified:verified,conflicts:conflicts,unknown:unknown);
  }

  Future<SyncReconciliationReport> reconcile({
    int? expectedAccountId, int? expectedGeneration,
  }) async {
    if (!_preview) return const SyncReconciliationReport(verified:0,conflicts:0,unknown:0);
    if (_inFlight != null || _reconciling || !DataModeManager().isCloud) {
      throw StateError('休息同步正在执行或账号已变化');
    }
    _reconciling=true;
    final generation=expectedGeneration ?? DataModeManager().generation;
    try {
      final account=await AuthService.captureCloudAccountId();
      if (account==null || (expectedAccountId != null && account != expectedAccountId) ||
          generation != DataModeManager().generation) {
        throw StateError('云端账号未确认或已变化');
      }
      Future<bool> valid() async => DataModeManager().isCloud &&
          DataModeManager().generation==generation &&
          await AuthService.captureCloudAccountId()==account &&
          DataModeManager().generation==generation;
      final db=await LocalDb().database;
      if (!await valid()) throw StateError('云端账号已变化');
      if (await pendingCount(account)==0) {
        if (!await valid()) throw StateError('云端账号已变化');
        return const SyncReconciliationReport(verified:0,conflicts:0,unknown:0);
      }
      final caps=await CloudRecordCapability.requirePreview(account,valid:valid);
      if (caps.restHistoryVersion!=1) throw StateError('休息核对协议未确认');
      var changed=false;
      try {
        return await reconcileBatch(db,account,valid:valid,onAck:()=>changed=true,
          get:(key) async {
            final headers=await ApiService.authHeaders();
            if (!await valid() || headers['Authorization']==null) throw StateError('云端账号已变化');
            return HttpUtil.get(Uri.parse('${ApiService.baseUrl}/reminder/rest-facts').replace(
              queryParameters:{'account_id':account.toString(),'client_key':key}),
              headers:headers,expectedAccountId:account,timeout:ApiService.getTimeout);
          });
      } finally {
        if (changed && await valid()) confirmedRevision.value++;
      }
    } finally { _reconciling=false; }
  }

  /// Single-flight, bounded preview upload. Unknown outcomes remain pending;
  /// exact replay is safe because the server commits by account/client key.
  Future<bool> syncNow({
    int? expectedAccountId, int? expectedGeneration,
  }) {
    if (!_preview || !DataModeManager().isCloud || _reconciling ||
        (expectedGeneration != null &&
            expectedGeneration != DataModeManager().generation)) {
      return Future.value(false);
    }
    return _inFlight ??= _sync(
        expectedAccountId: expectedAccountId,
        expectedGeneration: expectedGeneration).whenComplete(() => _inFlight = null);
  }

  Future<bool> _sync({
    int? expectedAccountId, int? expectedGeneration,
  }) async {
    final generation = expectedGeneration ?? DataModeManager().generation;
    try {
      final account = await AuthService.captureCloudAccountId();
      if (account == null || (expectedAccountId != null && account != expectedAccountId) ||
          generation != DataModeManager().generation) return false;
      Future<bool> valid() async => DataModeManager().isCloud &&
          DataModeManager().generation == generation &&
          await AuthService.captureCloudAccountId() == account &&
          DataModeManager().generation == generation;
      final db = await LocalDb().database;
      if (!await valid()) return false;
      final pending = await db.query('reminder_sessions', columns: ['id'],
        where: _pendingWhere, whereArgs: [account], limit: 1);
      if (pending.isEmpty) return true;
      final capability = await CloudRecordCapability.requirePreview(account, valid: valid);
      if (capability.restFactsVersion != 1) return false;
      var changed = false;
      try {
        return await uploadBatch(db, account, valid: valid, onAck: () => changed = true, post: (wire) async {
        final headers = await ApiService.authHeaders();
        if (!await valid() || headers['Authorization'] == null) {
          throw StateError('云端账号或凭据已变化');
        }
        return HttpUtil.post(Uri.parse('${ApiService.baseUrl}/reminder/rest-facts'),
          headers: headers, body: jsonEncode(wire), expectedAccountId: account,
          beforeSend: () async {
            if (!await valid()) throw StateError('云端账号已变化');
          }, timeout: ApiService.postTimeout);
        });
      } finally {
        if (changed && await valid()) confirmedRevision.value++;
      }
    } catch (_) {
      return false;
    }
  }
}
