import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'api_service.dart';
import 'auth_service.dart';
import 'data_change_events.dart';
import 'data_mode_manager.dart';
import 'cloud_sync_coordinator.dart';

/// One native authenticated stream. Reconnect revalidates; events are hints.
class CloudChangeStream with WidgetsBindingObserver {
  static final CloudChangeStream _instance = CloudChangeStream._();
  factory CloudChangeStream() => _instance;
  CloudChangeStream._();
  http.Client? _client;
  Timer? _retry;
  Timer? _recordsRetry;
  static const _recordsPreview = bool.fromEnvironment('SLOWLIGHT_RECORDS_PREVIEW');
  bool _started = false, _foreground = true;
  int _epoch = 0, _failures = 0;
  DateTime? _lastFallback;

  bool get _mobile => defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  void start() {
    if (_started || kIsWeb || !DataModeManager().isCloud) return;
    _started = true;
    _foreground = !_mobile || WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    DataModeManager().addListener(_modeChanged);
    if (_foreground) unawaited(_connect(++_epoch));
  }

  void _disconnect() {
    _epoch++;
    _retry?.cancel();
    _retry = null;
    _recordsRetry?.cancel();
    _recordsRetry = null;
    _client?.close();
    _client = null;
  }

  void stop() {
    if (_started) {
      WidgetsBinding.instance.removeObserver(this);
      DataModeManager().removeListener(_modeChanged);
    }
    _started = false;
    _disconnect();
    _failures = 0;
    _lastFallback = null;
  }

  void _modeChanged() {
    if (!DataModeManager().isCloud) { stop(); return; }
    if (_started) {
      _disconnect();
      _failures = 0;
      _lastFallback = null;
      if (_foreground) unawaited(_connect(++_epoch));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_mobile || !_started) return;
    final foreground = state == AppLifecycleState.resumed;
    if (_foreground == foreground) return;
    _foreground = foreground;
    _disconnect();
    if (_foreground) {
      _failures = 0;
      unawaited(_connect(++_epoch));
    }
  }

  bool _valid(int epoch, int generation) => _started && _foreground &&
      epoch == _epoch && DataModeManager().isCloud &&
      DataModeManager().generation == generation;

  void _requestRecordPull(int epoch, int generation) {
    if (!_recordsPreview || !_valid(epoch, generation) ||
        _recordsRetry?.isActive == true) return;
    _recordsRetry = Timer(const Duration(milliseconds: 350), () {
      _recordsRetry = null;
      if (!_valid(epoch, generation)) return;
      unawaited(_syncRecords());
    });
  }

  Future<void> _syncRecords() async {
    try { await CloudSyncCoordinator().syncNow(); } catch (_) {
      // Existing periodic sync and diagnostics remain the fallback.
    }
  }

  Future<void> _connect(int epoch) async {
    final generation = DataModeManager().generation;
    if (!_valid(epoch, generation)) return;
    final client = http.Client();
    _client = client;
    try {
      ApiService.validateCloudEndpoint();
      final account = (await AuthService.getUser())?.id;
      final token = await AuthService.getTokenForRequest();
      if (!_valid(epoch, generation)) return;
      if (account == null || account <= 0 || token == null ||
          AuthService.cloudAccountIdForToken(token) != account) {
        throw StateError('事件会话不可用');
      }
      final request = http.Request('GET', Uri.parse('${ApiService.baseUrl}/events'))
        ..followRedirects = false
        ..headers.addAll({
          'Accept': 'text/event-stream',
          'Authorization': 'Bearer $token',
          'X-Slowlight-Account-ID': '$account',
        });
      final response = await client.send(request).timeout(ApiService.getTimeout);
      if (!_valid(epoch, generation)) return;
      if (response.statusCode == 401) {
        await AuthService.recoverUnauthorized(token);
        throw StateError('事件会话需重连');
      }
      if (response.statusCode != 200 ||
          response.headers['x-slowlight-account-id'] != '$account' ||
          !(response.headers['content-type'] ?? '').startsWith('text/event-stream')) {
        throw StateError('事件通道不可用');
      }
      String? topic;
      bool data = false;
      await for (final line in response.stream.timeout(const Duration(seconds: 60))
          .transform(utf8.decoder).transform(const LineSplitter())) {
        if (!_valid(epoch, generation)) return;
        if (line.startsWith('event: ')) {
          topic = line.substring(7);
        } else if (line == 'data: {}') {
          data = true;
        } else if (line.isEmpty) {
          if (data) {
            switch (topic) {
              case 'ready':
              case 'resync':
                _failures = 0;
                _lastFallback = DateTime.now();
                DataChangeEvents().revalidate();
                _requestRecordPull(epoch, generation);
                break;
              case 'records.changed':
                _requestRecordPull(epoch, generation);
                break;
              case 'session.changed':
                DataChangeEvents().publish(DataChangeDomain.sessions);
                break;
              case 'workspace.changed':
                DataChangeEvents().publish(DataChangeDomain.workspace);
                break;
              case 'daily_knowledge.changed':
                DataChangeEvents().publish(DataChangeDomain.dailyKnowledge);
                break;
            }
          }
          topic = null;
          data = false;
        }
      }
    } catch (_) {
      // A transport failure is not logout or a failed write.
      if (_valid(epoch, generation)) {
        final now = DateTime.now();
        if (_lastFallback == null ||
            now.difference(_lastFallback!) >= const Duration(minutes: 5)) {
          _lastFallback = now;
          DataChangeEvents().revalidate();
          _requestRecordPull(epoch, generation);
        }
      }
    } finally {
      client.close();
      if (identical(_client, client)) _client = null;
      if (_valid(epoch, generation)) {
        final seconds = math.min(60, 1 << math.min(_failures, 6));
        _failures++;
        _retry = Timer(Duration(seconds: seconds), () {
          if (_valid(epoch, generation)) unawaited(_connect(epoch));
        });
      }
    }
  }
}
