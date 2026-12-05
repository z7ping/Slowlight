import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'secure_storage_config.dart';

/// Local Data 模式的飞书配置。Secret 只存系统安全存储。
class LocalFeishuConfigStore {
  static const _metadataKey = 'local_feishu_config';
  static const _secretKey = 'local_feishu_app_secret';
  static Future<void> _tail = Future.value();
  static int _revision = 0;
  int get revision => _revision;

  static Future<T> _serialize<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  final FlutterSecureStorage _secrets = slowlightSecureStorage;

  Future<Map<String, dynamic>> load() => _serialize(_load);

  Future<Map<String, dynamic>> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_metadataKey);
    if (raw == null) return {'configured': false};
    final data = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    final secret = await _secrets.read(key: _secretKey);
    final hasSecret = secret != null && secret.isNotEmpty;
    return {
      ...data,
      'configured':
          hasSecret && (data['app_id']?.toString().isNotEmpty ?? false)
    };
  }

  Future<void> save(
      {required String appId,
      required String appSecret,
      String? tableUrl}) => _serialize(() async {
    final prefs = await SharedPreferences.getInstance();
    final existing = await _load();
    final oldSecret = await _secrets.read(key: _secretKey);
    final nextUrl = tableUrl ?? '';
    final sameTarget = existing['app_id'] == appId &&
        existing['table_url'] == nextUrl;
    try {
      await _secrets.write(key: _secretKey, value: appSecret);
      if (!await prefs.setString(_metadataKey, jsonEncode({
        'app_id': appId,
        'table_url': nextUrl,
        'tables': sameTarget ? existing['tables'] ?? {} : {},
      }))) throw StateError('飞书配置持久化失败');
      _revision++;
    } catch (_) {
      try {
        if (oldSecret == null) {
          await _secrets.delete(key: _secretKey);
        } else {
          await _secrets.write(key: _secretKey, value: oldSecret);
        }
        await prefs.reload();
      } catch (_) {
        _revision++;
        throw StateError('飞书配置保存失败，原凭据恢复未确认');
      }
      rethrow;
    }
  });

  Future<({Map<String, dynamic> config, String? secret, int revision})>
      snapshot() => _serialize(() async => (
        config: await _load(),
        secret: await _secrets.read(key: _secretKey),
        revision: _revision,
      ));

  Future<String?> readSecret() => _secrets.read(key: _secretKey);

  Future<void> saveTables(Map<String, String> tables,
      {String? tableUrl, int? expectedRevision}) => _serialize(() async {
    if (expectedRevision != null && expectedRevision != _revision) {
      throw StateError('飞书配置已变化，请重新核对绑定');
    }
    final prefs = await SharedPreferences.getInstance();
    final existing = await _load();
    if (!await prefs.setString(
        _metadataKey,
        jsonEncode({
          'app_id': existing['app_id'] ?? '',
          'table_url': tableUrl ?? existing['table_url'] ?? '',
          'tables': tables
        }))) {
      await prefs.reload();
      throw StateError('飞书绑定持久化失败');
    }
    _revision++;
  });
}
