import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slowlight/repositories/cloud_reflection_cache_repository.dart';
import 'package:slowlight/repositories/cloud_cache_repository.dart';
import 'package:slowlight/services/cloud_task_completion_cache.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:slowlight/db/cloud_cache_db.dart';
import 'package:slowlight/db/local_db.dart';
import 'package:slowlight/services/data_mode_manager.dart';
import 'package:slowlight/services/cloud_sync_coordinator.dart';
import 'package:slowlight/services/sync_service.dart';
import 'package:slowlight/services/api_service.dart';
import 'package:slowlight/services/migration_service.dart';
import 'package:slowlight/services/cloud_record_capability.dart';

import '../helpers/isolated_test_db.dart';

void main() {
  late String dbPath;
  late String cloudDbPath;
  String? persistedDeviceId;

  const cloudUserId = 42;
  final cloudUserJson = jsonEncode({
    'id': cloudUserId,
    'username': 'cloud_test',
    'email': 'cloud@example.com',
    'nickname': 'Cloud Test',
    'avatar': null,
    'created_at': '2026-08-21T00:00:00.000Z',
  });

  setUpAll(() async {
    final root = await useIsolatedTestDb('sync_service');
    dbPath = p.join(root, 'slowlight_offline.db');
    cloudDbPath = p.join(root, 'slowlight_cloud_cache_user_$cloudUserId.db');
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      if (persistedDeviceId != null)
        'slowlight_sync_device_id': persistedDeviceId!,
    });
    FlutterSecureStorage.setMockInitialValues({});
    await CloudCacheDb().close();
    await LocalDb().close();
    await databaseFactory.deleteDatabase(dbPath);
    await databaseFactory.deleteDatabase(cloudDbPath);
    await DataModeManager().setLocal();
  });

  tearDown(() async {
    CloudSyncCoordinator().stop();
    SyncService().debugRemoteRead = null;
    SyncService().debugQueuePush = null;
    SyncService().dispose2();
    await CloudCacheDb().close();
    await LocalDb().close();
    await databaseFactory.deleteDatabase(dbPath);
    await databaseFactory.deleteDatabase(cloudDbPath);
  });

  void setCloudToken(int accountId) {
    final payload = base64Url.encode(utf8.encode(jsonEncode({
      'user_id': accountId,
      'exp': DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/ 1000,
    }))).replaceAll('=', '');
    FlutterSecureStorage.setMockInitialValues({'auth_token': 'e30.$payload.mock'});
  }

  Future<void> signInCloudUser() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('user_data', cloudUserJson);
    setCloudToken(cloudUserId);
  }

  Future<void> prepareCloud() async {
    await signInCloudUser();
    await DataModeManager().setCloud();
    await SyncService().init(startPeriodic: false);
  }

  test('云端标准集成拒绝错误账号的 GET POST PUT DELETE', () async {
    await signInCloudUser();
    await DataModeManager().setCloud();
    setCloudToken(cloudUserId + 1);
    var requests = 0;
    await http.runWithClient(() async {
      for (final action in <Future<dynamic> Function()>[
        ApiService.getCalDAVConfig,
        ApiService.getFeishuConfig,
        ApiService.syncToFeishu,
        ApiService.getWebhooks,
        () => ApiService.updateWebhook(1,
            url: 'https://example.com/hook', event: 'task.created'),
        () => ApiService.deleteWebhook(1),
      ]) {
        await expectLater(action(), throwsStateError);
      }
    }, () => MockClient((_) async {
      requests++;
      return http.Response('{}', 200);
    }));
    expect(requests, 0);
  });

  test('每日 TODO 拒绝非原账号查询和写入，不发送请求', () async {
    await signInCloudUser();
    await DataModeManager().setCloud();
    setCloudToken(cloudUserId + 1);
    var requests = 0;
    await http.runWithClient(() async {
      await expectLater(ApiService.dailyTodoRequest('workspace',
          query: {'account_id': '$cloudUserId'}), throwsA(anything));
      await expectLater(ApiService.dailyTodoRequest('execute',
          query: {'account_id': '$cloudUserId'}, body: {'target_id': 1}),
          throwsA(anything));
    }, () => MockClient((_) async {
      requests++;
      return http.Response('{}', 200);
    }));
    expect(requests, 0);
  });

  test('Cloud Sync deviceId 会持久化到本地设置', () async {
    await signInCloudUser();
    await DataModeManager().setCloud();
    final sync = SyncService();
    await sync.init(startPeriodic: false);

    expect(sync.deviceId, isNotEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('slowlight_sync_device_id'), sync.deviceId);
    persistedDeviceId = sync.deviceId;
  });

  test('Local Data Mode 禁止把普通 CRUD 放入 sync_queue', () async {
    final sync = SyncService();

    expect(
      () => sync.enqueue(
        entityType: 'tasks',
        entityLocalId: 1,
        operation: 'create',
      ),
      throwsA(isA<StateError>()),
    );

    final db = await LocalDb().database;
    final queue = await db.query('sync_queue');
    expect(queue, isEmpty);
  });

  test('独立同步意图计数读取失败保持未知，恢复读取才可标已确认', () async {
    await DataModeManager().setCloud();
    final coordinator = CloudSyncCoordinator();
    coordinator.standalonePendingCount.value = 5;
    coordinator.standalonePendingUnknown.value = false;

    // No authenticated cloud user => CloudCacheDb cannot identify a source.
    await coordinator.refreshStandalonePendingCount();
    expect(coordinator.standalonePendingCount.value, 0);
    expect(coordinator.standalonePendingUnknown.value, isTrue);

    await signInCloudUser();
    await coordinator.refreshStandalonePendingCount();
    expect(coordinator.standalonePendingCount.value, 0);
    expect(coordinator.standalonePendingUnknown.value, isFalse);

    coordinator.stop();
    expect(coordinator.standalonePendingUnknown.value, isFalse);
  });

  http.Response jsonResponse(Object value, [int code = 200]) =>
      http.Response(jsonEncode(value), code,
          headers: {'content-type': 'application/json; charset=utf-8'});

  const collections = [
    'lists', 'tags', 'system_tags', 'habits', 'tasks', 'habit_logs',
  ];
  const remoteTime = '2026-08-21T00:00:00Z';
  http.Response emptyCloudPull(http.Request request) {
    expect(request.method, 'GET');
    if (request.url.path.endsWith('/sync/changes')) {
      return jsonResponse({
        'server_time': remoteTime,
        for (final name in collections) name: [],
        'deleted': {for (final name in collections) name: []},
      });
    }
    expect(request.url.path, isIn(const [
      '/api/lists', '/api/system-tags', '/api/tags', '/api/habits',
    ]));
    return jsonResponse([]);
  }

  test('迁移预览拒绝与当前用户不一致的凭据', () async {
    await signInCloudUser();
    setCloudToken(cloudUserId + 1);
    var requests = 0;
    await http.runWithClient(() async {
      await expectLater(MigrationService().prepare(), throwsStateError);
    }, () => MockClient((request) async {
      requests++;
      return jsonResponse({});
    }));
    expect(requests, 0);
  });

  test('迁移报告确认失败时回滚已应用的本机 ID 映射', () async {
    await signInCloudUser();
    final db = await LocalDb().database;
    final id = await db.insert('lists', {
      'name': '迁移事务测试', 'created_at': remoteTime, 'updated_at': remoteTime,
    });
    final service = MigrationService();
    await http.runWithClient(() async {
      final plan = await service.prepare();
      await expectLater(service.executePlan(plan, const {}),
          throwsA(isA<MigrationExecutionException>()));
      expect((await db.query('lists', where: 'id = ?', whereArgs: [id]))
          .single['server_id'], isNull);
      final reports = await db.query('migration_reports');
      expect(reports.single['status'], 'failed');
      expect(reports.single['snapshot'], isNot('{}'));
    }, () => MockClient((request) async {
      final snapshot = jsonDecode(request.body) as Map<String, dynamic>;
      const tables = ['lists', 'tags', 'system_tags', 'habits', 'tasks',
        'subtasks', 'habit_logs', 'sessions'];
      final counts = {for (final table in tables) table: (snapshot[table] as List).length};
      if (request.url.path.endsWith('/preview')) {
        return jsonResponse({'summary': counts, 'conflicts': [],
            'preview_version': 'version-1'});
      }
      expect(request.url.path, endsWith('/migration/execute'));
      await db.execute("""
        CREATE TRIGGER reject_migration_ack BEFORE UPDATE ON migration_reports
        WHEN NEW.status = 'succeeded'
        BEGIN SELECT RAISE(ABORT, 'test acknowledgement failure'); END
      """);
      return jsonResponse({
        'report': {'id': 700, 'user_id': cloudUserId},
        'created': counts,
        'id_map': {for (final table in tables) table: {
          for (final row in snapshot[table] as List)
            row['id'].toString(): (row['id'] as int) + 1000,
        }},
      });
    }));
  });

  test('记录能力探测拒绝与原账号不一致的 bearer', () async {
    await prepareCloud();
    setCloudToken(cloudUserId + 1);
    var requests = 0;
    await http.runWithClient(() async {
      await expectLater(CloudRecordCapability.requirePreview(cloudUserId,
          valid: () async => true), throwsStateError);
    }, () => MockClient((request) async {
      requests++;
      return jsonResponse({});
    }));
    expect(requests, 0);
  });

  test('Pull 拒绝与缓存账号不一致的请求凭据', () async {
    await signInCloudUser();
    await DataModeManager().setCloud();
    final db = await CloudCacheDb().database;
    setCloudToken(cloudUserId + 1);
    var requests = 0;
    await http.runWithClient(() async {
      await expectLater(SyncService().pullFromServer(), throwsStateError);
    }, () => MockClient((request) async {
      requests++;
      return emptyCloudPull(request);
    }));
    expect(requests, 0);
    expect(await db.query('lists'), isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('slowlight_sync_pull_cursor_user_$cloudUserId'), isNull);
  });

  test('Pull 响应到达前切换账号，不应用旧响应或推进任一账号游标', () async {
    await signInCloudUser();
    await DataModeManager().setCloud();
    final db = await CloudCacheDb().database;
    final prefs = await SharedPreferences.getInstance();
    final nextId = cloudUserId + 1;
    final requests = <String>[];
    await http.runWithClient(() async {
      await expectLater(SyncService().pullFromServer(), throwsStateError);
    }, () => MockClient((request) async {
      requests.add(request.url.path);
      await prefs.setString('user_data', jsonEncode({
        'id': nextId, 'username': 'next', 'email': 'next@example.com',
        'created_at': remoteTime,
      }));
      setCloudToken(nextId);
      return jsonResponse([
        {'id': 900, 'name': '旧账号清单', 'created_at': remoteTime},
      ]);
    }));
    expect(requests, ['/api/lists']);
    expect(await db.query('lists'), isEmpty);
    expect(prefs.getString('slowlight_sync_pull_cursor_user_$cloudUserId'), isNull);
    expect(prefs.getString('slowlight_sync_pull_cursor_user_$nextId'), isNull);
  });

  test('Pull 切换本地模式后不将本地实体混入云端缓存', () async {
    await signInCloudUser();
    await DataModeManager().setCloud();
    final db = await CloudCacheDb().database;
    var requests = 0;
    await http.runWithClient(() async {
      await expectLater(SyncService().pullFromServer(), throwsStateError);
    }, () => MockClient((request) async {
      requests++;
      await DataModeManager().setLocal();
      return jsonResponse([]);
    }));
    expect(requests, 1);
    expect(await db.query('lists'), isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('slowlight_sync_pull_cursor_user_$cloudUserId'), isNull);
  });

  test('P1-11 独立观察部分成功，恢复后只补交保留的同一请求', () async {
    await signInCloudUser();
    final payload=base64Url.encode(utf8.encode(jsonEncode({
      'user_id':cloudUserId,'exp':DateTime.now().add(const Duration(hours:1)).millisecondsSinceEpoch~/1000,
    }))).replaceAll('=','');
    FlutterSecureStorage.setMockInitialValues({'auth_token':'e30.$payload.mock'});
    await DataModeManager().setCloud();
    final repo = CloudReflectionCacheRepository();
    for (final key in ['acknowledged', 'pending']) {
      await repo.createPending(
        content: key, entryType: 'observation', context: const {},
        clientRequestId: 'request-$key',
      );
    }
    final coordinator = CloudSyncCoordinator();
    var rejectPending = true;
    final submitted = <String>[];
    await http.runWithClient(() async {
      expect(await coordinator.syncNow(), isFalse);
      expect(coordinator.status, SyncStatusEnum.error);
      expect(coordinator.lastRunEvidence?.partiallyProcessed, isTrue);
      expect(coordinator.lastRunEvidence?.processed, 1);
      expect(coordinator.lastRunEvidence?.failed, 1);
      expect(coordinator.networkUnreachable, isTrue);
      expect(coordinator.standalonePendingCount.value, 1);

      rejectPending = false;
      expect(await coordinator.syncNow(), isTrue, reason: SyncService().lastError);
      expect(coordinator.status, SyncStatusEnum.idle);
      expect(coordinator.standalonePendingCount.value, 0);
      expect(coordinator.networkUnreachable, isFalse);
      expect(submitted, ['request-acknowledged', 'request-pending', 'request-pending']);
    }, () => MockClient((request) async {
      if (!request.url.path.endsWith('/reflections')) return emptyCloudPull(request);
      expect(request.method, 'POST');
      expect(coordinator.status, SyncStatusEnum.syncing);
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      submitted.add(body['client_request_id'] as String);
      final pending = body['content'] == 'pending';
      if (pending && rejectPending) throw const SocketException('network is unreachable');
      return jsonResponse({
        'id': pending ? 802 : 801,
        'content': body['content'],
        'entry_type': 'observation',
        'created_at': remoteTime,
      }, 201);
    }));
  });

  test('P0-4 完成回执丢失后先读远端，且不补发普通任务更新', () async {
    await signInCloudUser();
    await DataModeManager().setCloud();
    final db = await CloudCacheDb().database;
    final list = await db.insert('lists', {
      'server_id': 500, 'name': '清单',
      'created_at': remoteTime, 'updated_at': remoteTime,
    });
    final task = await db.insert('tasks', {
      'server_id': 901, 'list_id': list, 'title': '缓存标题',
      'created_at': remoteTime, 'updated_at': remoteTime,
    });
    await CloudTaskCompletionCache().toggle(901);
    expect(await db.query('sync_queue'), isEmpty);
    final coordinator = CloudSyncCoordinator();
    expect(coordinator.standalonePendingCount.value, 1);
    var requestNotSent = true;
    var completed = false;
    final taskRequests = <String>[];
    final taskJson = <String, dynamic>{
      'id': 901, 'list_id': 500, 'title': '云端新标题', 'created_at': remoteTime,
    };

    await http.runWithClient(() async {
      expect(await coordinator.syncNow(), isFalse);
      expect((await db.query('sync_intents')).single['value'], '1');
      expect(taskRequests, ['GET', 'PATCH']);
      requestNotSent = false;
      taskRequests.clear();
      expect(await coordinator.syncNow(), isFalse);
      expect(coordinator.status, SyncStatusEnum.error);
      expect(coordinator.lastRunEvidence?.unknown, 1);
      expect(await db.query('sync_intents'), hasLength(1));
      expect(await db.query('sync_queue'), isEmpty);

      // A different device may have reversed completion after the lost ACK.
      // The second read does not authorize a second PATCH.
      completed = false;
      final readOnly = await coordinator.reconcileSentCompletions();
      expect(readOnly.verified, 0);
      expect(readOnly.unknown, 1);
      expect(taskRequests, ['GET', 'PATCH', 'GET']);
      expect(await db.query('sync_intents'), hasLength(1));

      completed = true;
      expect(await coordinator.syncNow(), isTrue, reason: SyncService().lastError);
      expect(taskRequests, ['GET', 'PATCH', 'GET', 'GET']);
      expect(await db.query('sync_intents'), isEmpty);
      final row = (await db.query('tasks', where: 'id = ?', whereArgs: [task])).single;
      expect(row['title'], '云端新标题');
      expect(row['is_completed'], 1);
      expect(row['sync_status'], 'synced');
      expect(DateTime.parse(row['completed_at'] as String), DateTime.parse(remoteTime));
    }, () => MockClient((request) async {
      final path = request.url.path;
      if (path.endsWith('/tasks/901') || path.endsWith('/tasks/901/complete')) {
        taskRequests.add(request.method);
        if (request.method == 'PATCH') {
          expect(jsonDecode(request.body), {
            'is_completed': true, 'expected_completed': false,
          });
          if (requestNotSent) {
            throw const SocketException('Connection refused');
          }
          completed = true;
          throw TimeoutException('receipt lost');
        }
        expect(request.method, 'GET');
        return jsonResponse({
          ...taskJson, 'is_completed': completed,
          if (completed) 'completed_at': remoteTime,
        });
      }
      if (path.endsWith('/lists')) {
        return jsonResponse([{'id': 500, 'name': '清单', 'created_at': remoteTime}]);
      }
      if (path.endsWith('/lists/500/tasks')) {
        return jsonResponse([{
          ...taskJson, 'is_completed': true, 'completed_at': remoteTime,
        }]);
      }
      return emptyCloudPull(request);
    }));
  });

  test('旧同步弹层的账号或模式作用域不得启动新一轮同步和核对', () async {
    await prepareCloud();
    final generation = DataModeManager().generation;
    final coordinator = CloudSyncCoordinator();
    var requests = 0;
    await http.runWithClient(() async {
      for (final scope in [
        (account: cloudUserId + 1, generation: generation),
        (account: cloudUserId, generation: generation - 1),
      ]) {
        expect(await coordinator.syncNow(expectedAccountId: scope.account,
            expectedGeneration: scope.generation), isFalse);
        await expectLater(coordinator.reconcileSentCompletions(
            expectedAccountId: scope.account,
            expectedGeneration: scope.generation), throwsStateError);
        await expectLater(SyncService().getPendingFailures(
            expectedAccountId: scope.account,
            expectedGeneration: scope.generation), throwsStateError);
      }
    }, () => MockClient((_) async {
      requests++;
      return jsonResponse({'error': 'unexpected'}, 500);
    }));
    expect(requests, 0);
    expect(coordinator.isSyncing.value, isFalse);
  });

  test('缺失本地观察的补交意图仍报告未知，不丢弃原请求身份', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    await db.insert('sync_intents', {
      'entity_type': 'reflections', 'entity_local_id': 999999,
      'intent': 'create', 'value': '{"client_request_id":"original-request"}',
      'created_at': remoteTime, 'updated_at': remoteTime,
    });
    await http.runWithClient(() async {
      expect(await CloudSyncCoordinator().syncNow(), isFalse);
      expect(CloudSyncCoordinator().lastRunEvidence?.unknown, 1);
      final row = (await db.query('sync_intents')).single;
      expect(row['value'], '{"client_request_id":"original-request"}');
      final report = await CloudSyncCoordinator().reconcileSentCompletions();
      expect(report.unknown, 1);
      expect(report.verified, 0);
    }, () => MockClient((request) async {
      expect(request.method, 'GET');
      return emptyCloudPull(request);
    }));
  });

  test('已发送的任务完成意图缺失本地任务时保留未知回执', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    await db.insert('sync_intents', {
      'entity_type': 'tasks', 'entity_local_id': 999999,
      'intent': 'completion', 'value': '1:sent',
      'created_at': remoteTime, 'updated_at': remoteTime,
    });
    var requests = 0;
    await http.runWithClient(() async {
      final report = await CloudSyncCoordinator().reconcileSentCompletions();
      expect(report.verified, 0);
      expect(report.unknown, 1);
      expect((await db.query('sync_intents')).single['value'], '1:sent');
    }, () => MockClient((_) async {
      requests++;
      return jsonResponse({'error': 'unexpected'}, 500);
    }));
    expect(requests, 0);
  });

  test('P1-11 任一清单的任务读取失败不推进 Cloud Pull 游标', () async {
    await signInCloudUser();
    await DataModeManager().setCloud();
    final calls = <String>[];
    await http.runWithClient(() async {
      expect(await CloudSyncCoordinator().syncNow(), isFalse);
      expect(CloudSyncCoordinator().status, SyncStatusEnum.error);
      expect(calls, contains('/api/lists/501/tasks'));
      expect(calls, isNot(contains('/api/sync/changes')));
    }, () => MockClient((request) async {
      final path = request.url.path;
      calls.add(path);
      if (path == '/api/lists') {
        return jsonResponse([{'id': 501, 'name': '清单', 'created_at': remoteTime}]);
      }
      if (path == '/api/lists/501/tasks') return jsonResponse({}, 503);
      return emptyCloudPull(request);
    }));
  });


  test('Cloud Sync cache 与 Local Data 数据库物理隔离', () async {
    await signInCloudUser();
    await DataModeManager().setCloud();

    final cloudDb = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    await cloudDb.insert('lists', {
      'server_id': 1001,
      'name': '云端缓存清单',
      'created_at': now,
      'updated_at': now,
    });

    final localDb = await LocalDb().database;
    expect(await cloudDb.query('lists'), hasLength(1));
    expect(await localDb.query('lists'), isEmpty);
  });

  test('ConflictScreen 的“用服务端”明确解析为 remoteWins', () {
    expect(
      SyncConflictPolicy.requestedStrategy(keepLocal: false),
      ConflictStrategy.remoteWins,
    );
    expect(
      SyncConflictPolicy.requestedStrategy(keepLocal: true),
      ConflictStrategy.localWins,
    );
    expect(
      SyncConflictPolicy.requestedStrategy(
        strategy: ConflictStrategy.merge,
      ),
      ConflictStrategy.merge,
    );
  });


  Future<int> addQueuedUnsupportedOperation(Database db, {int retries = 0}) {
    final now = DateTime.now().toUtc().toIso8601String();
    return db.insert('sync_queue', {
      'entity_type': 'unsupported_entity',
      'entity_local_id': 999,
      'operation': 'update',
      'retry_count': retries,
      'last_error': 'previous error',
      'created_at': now,
      'updated_at': now,
    });
  }

  test('仅权威任务不存在回执可确认普通删除，代理 404 保留队列', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final listId = await db.insert('lists', {
      'server_id': 500, 'name': '清单',
      'created_at': remoteTime, 'updated_at': remoteTime,
    });
    final id = await db.insert('tasks', {
      'server_id': 901, 'list_id': listId, 'title': '已请求删除',
      'created_at': remoteTime, 'updated_at': remoteTime,
      'deleted_at': remoteTime, 'sync_status': 'conflict',
    });
    await db.insert('sync_queue', {
      'entity_type': 'tasks', 'entity_local_id': id,
      'entity_server_id': 901, 'operation': 'delete',
      'retry_count': 1, 'last_error': 'TimeoutException: no receipt',
      'created_at': remoteTime, 'updated_at': remoteTime,
    });
    var authoritative = false;
    await http.runWithClient(() async {
      final unknown = await SyncService().reconcileFailedWrites();
      expect(unknown.unknown, 1);
      expect(await db.query('sync_queue'), hasLength(1));
      authoritative = true;
      final confirmed = await SyncService().reconcileFailedWrites();
      expect(confirmed.verified, 1);
      expect(await db.query('sync_queue'), isEmpty);
      final row = (await db.query('tasks')).single;
      expect(row['deleted_at'], remoteTime);
      expect(row['sync_status'], 'synced');
    }, () => MockClient((request) async {
      expect(request.method, 'GET');
      expect(request.url.path, endsWith('/tasks/901'));
      return authoritative
          ? jsonResponse({'error': '任务不存在'}, 404)
          : http.Response('route not found', 404);
    }));
  });

  test('回执核对拒绝错误账号凭据，不以其他账号的空列表确认删除', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final id = await db.insert('lists', {
      'name': '待确认删除', 'server_id': 901, 'sync_status': 'conflict',
      'created_at': now, 'updated_at': now, 'deleted_at': now,
    });
    await db.insert('sync_queue', {
      'entity_type': 'lists', 'entity_local_id': id,
      'entity_server_id': 901, 'operation': 'delete',
      'retry_count': 1, 'last_error': 'timeout',
      'created_at': now, 'updated_at': now,
    });
    setCloudToken(cloudUserId + 1);
    var requests = 0;
    await http.runWithClient(() async {
      final result = await SyncService().reconcileFailedWrites();
      expect(result.verified, 0);
      expect(result.unknown, 1);
    }, () => MockClient((request) async {
      requests++;
      return jsonResponse([]);
    }));
    expect(requests, 0);
    expect(await db.query('sync_queue'), hasLength(1));
    expect((await db.query('lists')).single['sync_status'], 'conflict');
  });

  test('核对期间队列 payload 改变，即使时间与操作不变也保留新队列', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final id = await db.insert('lists', {
      'name': '待核对', 'server_id': 902, 'sync_status': 'conflict',
      'created_at': now, 'updated_at': now, 'deleted_at': now,
    });
    final qid = await db.insert('sync_queue', {
      'entity_type': 'lists', 'entity_local_id': id,
      'entity_server_id': 902, 'operation': 'delete',
      'retry_count': 1, 'last_error': 'timeout',
      'created_at': now, 'updated_at': now,
    });
    SyncService().debugRemoteRead = (database, table, sid, local) async {
      await database.update('sync_queue', {'payload': '{"new":true}'},
          where: 'id = ?', whereArgs: [qid]);
      return null;
    };
    final result = await SyncService().reconcileFailedWrites();
    expect(result.verified, 0);
    expect(result.unknown, 1);
    expect((await db.query('sync_queue')).single['payload'], '{"new":true}');
  });

  test('创建过程中离线修改未重新入队，确认创建后只补交新版本', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final id = await db.insert('lists', {
      'name': '初始草稿', 'sync_status': 'pending',
      'created_at': now, 'updated_at': now, 'last_modified': now,
    });
    await SyncService().enqueue(entityType: 'lists', entityLocalId: id,
        operation: 'create');
    final methods = <String>[];
    await http.runWithClient(() async {
      await SyncService().syncBatch();
      final queued = (await db.query('sync_queue')).single;
      expect(queued['operation'], 'update');
      expect(queued['entity_server_id'], 903);
      expect((await db.query('lists')).single['sync_status'], 'pending');
      await SyncService().syncBatch();
      expect(await db.query('sync_queue'), isEmpty);
      expect((await db.query('lists')).single['sync_status'], 'synced');
    }, () => MockClient((request) async {
      methods.add(request.method);
      final body = jsonDecode(request.body) as Map;
      if (request.method == 'POST') {
        expect(body['name'], '初始草稿');
        await db.update('lists', {
          'name': '新版草稿',
          'last_modified': 'new-revision',
        }, where: 'id = ?', whereArgs: [id]);
        return jsonResponse({'id': 903, 'name': '初始草稿',
          'created_at': now}, 201);
      }
      expect(request.method, 'PUT');
      expect(request.url.path, endsWith('/lists/903'));
      expect(body['name'], '新版草稿');
      return jsonResponse({'id': 903, 'name': '新版草稿', 'created_at': now});
    }));
    expect(methods, ['POST', 'PUT']);
  });

  test('创建请求发送前已落盘未知回执，缓存关闭重开后禁止盲重发', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final id = await db.insert('lists', {
      'name': '请求可能已提交', 'sync_status': 'pending',
      'created_at': now, 'updated_at': now,
    });
    await SyncService().enqueue(entityType: 'lists', entityLocalId: id,
        operation: 'create');
    var requests = 0;
    await http.runWithClient(() async {
      await SyncService().syncBatch();
      final reopened = await CloudCacheDb().database;
      final row = (await reopened.query('sync_queue')).single;
      expect(row['last_error'], contains('结果尚未确认'));
      expect(row['retry_count'], 0);
      await SyncService().syncBatch();
      expect(await reopened.query('sync_queue'), hasLength(1));
      expect((await reopened.query('lists')).single['sync_status'], 'conflict');
    }, () => MockClient((request) async {
      requests++;
      expect(request.method, 'POST');
      expect((await db.query('sync_queue')).single['last_error'],
          contains('结果尚未确认'));
      await CloudCacheDb().close();
      return jsonResponse({'id': 801, 'name': '请求可能已提交', 'created_at': now}, 201);
    }));
    expect(requests, 1);
  });

  test('未知创建回执在后续编辑入队时保持，重试不发送新操作', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final id = await db.insert('lists', {
      'name': '旧草稿', 'sync_status': 'pending',
      'created_at': now, 'updated_at': now,
    });
    await SyncService().enqueue(entityType: 'lists', entityLocalId: id,
        operation: 'create');
    var requests = 0;
    await http.runWithClient(() async {
      await SyncService().syncBatch();
      final queued = (await db.query('sync_queue')).single;
      expect(queued['operation'], 'delete');
      expect(queued['last_error'], contains('结果尚未确认'));
      expect((await db.query('lists')).single['sync_status'], 'conflict');
      await SyncService().syncBatch();
      expect(await db.query('sync_queue'), hasLength(1));
    }, () => MockClient((request) async {
      requests++;
      await SyncService().enqueue(entityType: 'lists', entityLocalId: id,
          operation: 'delete');
      throw TimeoutException('提交结果未知');
    }));
    expect(requests, 1);
  });

  test('普通创建收到不明确的 500 后保留未知回执，不自动重新创建', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final id = await db.insert('lists', {
      'name': '可能已创建', 'sync_status': 'pending',
      'created_at': now, 'updated_at': now,
    });
    await SyncService().enqueue(entityType: 'lists', entityLocalId: id,
        operation: 'create');
    var requests = 0;
    await http.runWithClient(() async {
      await SyncService().syncBatch();
      expect(SyncService().lastQueueRun?.attempted, 1);
      expect(SyncService().lastQueueRun?.failed, 1);
      expect(SyncService().lastQueueRun?.unknown, 1);
      expect(SyncService().lastQueueRun?.processed, 0);
      final queued = (await db.query('sync_queue')).single;
      expect(queued['last_error'], contains('结果尚未确认'));
      expect((await db.query('lists')).single['sync_status'], 'conflict');
      await SyncService().syncBatch();
      expect(SyncService().lastQueueRun?.unknown, 1);
      expect(await db.query('sync_queue'), hasLength(1));
    }, () => MockClient((request) async {
      requests++;
      return jsonResponse({'error': 'unknown result'}, 500);
    }));
    expect(requests, 1);
  });

  test('Push 拒绝其他账号凭据，POST PUT DELETE 均保留原队列', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    for (final operation in ['create', 'update', 'delete']) {
      final serverId = operation == 'create' ? null : operation == 'update' ? 501 : 502;
      final id = await db.insert('lists', {
        'name': operation, 'server_id': serverId,
        'sync_status': 'pending', 'created_at': now, 'updated_at': now,
      });
      await db.insert('sync_queue', {
        'entity_type': 'lists', 'entity_local_id': id,
        'entity_server_id': serverId, 'operation': operation,
        'created_at': now, 'updated_at': now,
      });
    }
    setCloudToken(cloudUserId + 1);
    var requests = 0;
    await http.runWithClient(() async {
      await SyncService().syncBatch(batchSize: 50);
    }, () => MockClient((request) async {
      requests++;
      return jsonResponse({}, 500);
    }));
    expect(requests, 0);
    expect(await db.query('sync_queue'), hasLength(3));
    expect(SyncService().lastQueueRun?.failed, 3);
  });

  test('Push 账号切换后停止发送原队列的剩余操作', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    for (var i = 0; i < 2; i++) {
      final id = await db.insert('lists', {
        'name': '待创建 $i', 'sync_status': 'pending',
        'created_at': now, 'updated_at': now,
      });
      await db.insert('sync_queue', {
        'entity_type': 'lists', 'entity_local_id': id, 'operation': 'create',
        'created_at': now, 'updated_at': now,
      });
    }
    final prefs = await SharedPreferences.getInstance();
    var requests = 0;
    await http.runWithClient(() async {
      await SyncService().syncBatch(batchSize: 50);
    }, () => MockClient((request) async {
      requests++;
      await prefs.setString('user_data', jsonEncode({
        'id': cloudUserId + 1, 'username': 'next', 'email': 'next@example.com',
        'created_at': now,
      }));
      setCloudToken(cloudUserId + 1);
      return jsonResponse({'id': 701, 'name': '原账号清单', 'created_at': now}, 201);
    }));
    expect(requests, 1);
    expect(await db.query('sync_queue'), hasLength(1));
    expect(SyncService().status, SyncStatusEnum.idle);
    expect(SyncService().lastQueueRun, isNull);
    expect(SyncService().lastError, isNull);
  });

  test('在途打卡禁止撤销，原回执确认后可按精确远端 ID 撤销', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final habit = await db.insert('habits', {
      'name': '阅读', 'server_id': 41, 'created_at': now, 'updated_at': now,
    });
    final log = await db.insert('habit_logs', {
      'habit_id': habit, 'date': '2026-08-21',
      'client_key': '0123456789abcdef0123456789abcdef',
      'created_at': now, 'sync_status': 'pending',
    });
    await SyncService().enqueue(entityType: 'habit_logs',
        entityLocalId: log, operation: 'create');
    final requests = <String>[];
    final repo = CloudCacheRepository();
    await http.runWithClient(() async {
      await SyncService().syncBatch();
      expect(await db.query('sync_queue'), isEmpty);
      expect((await db.query('habit_logs')).single['server_id'], 601);
      await repo.deleteHabitLog(41, 601);
      await SyncService().syncBatch();
      expect(await db.query('sync_queue'), isEmpty);
      expect(await db.query('habit_logs'), isEmpty);
    }, () => MockClient((request) async {
      requests.add(request.method);
      if (request.method == 'POST') {
        expect((await db.query('sync_queue')).single['last_error'],
            contains('结果尚未确认'));
        await expectLater(repo.deleteHabitLog(41, -log), throwsStateError);
        expect(await db.query('habit_logs'), hasLength(1));
        expect(await db.query('sync_queue'), hasLength(1));
        return jsonResponse({'log': {'id': 601}});
      }
      expect(request.method, 'DELETE');
      expect(request.url.path, endsWith('/habits/41/logs/601'));
      return jsonResponse({});
    }));
    expect(requests, ['POST', 'DELETE']);
  });

  test('丢失打卡回执后重开缓存仍阻止撤销，保留稳定键用于原请求恢复', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final habit = await db.insert('habits', {
      'name': '阅读', 'server_id': 41, 'created_at': now, 'updated_at': now,
    });
    const key = '0123456789abcdef0123456789abcdef';
    final log = await db.insert('habit_logs', {
      'habit_id': habit, 'date': '2026-08-21', 'client_key': key,
      'created_at': now, 'sync_status': 'pending',
    });
    await SyncService().enqueue(entityType: 'habit_logs',
        entityLocalId: log, operation: 'create');
    var requests = 0;
    await http.runWithClient(() async {
      await SyncService().syncBatch();
      await CloudCacheDb().close();
      final reopened = await CloudCacheDb().database;
      await expectLater(CloudCacheRepository().deleteHabitLog(41, -log),
          throwsStateError);
      expect((await reopened.query('habit_logs')).single['client_key'], key);
      expect((await reopened.query('sync_queue')).single['last_error'],
          contains('结果尚未确认'));
      await SyncService().syncBatch();
      expect(await reopened.query('sync_queue'), isEmpty);
      expect((await reopened.query('habit_logs')).single['server_id'], 602);
    }, () => MockClient((request) async {
      requests++;
      expect(jsonDecode(request.body)['client_key'], key);
      if (requests == 1) throw TimeoutException('回执丢失');
      return jsonResponse({'log': {'id': 602}});
    }));
    expect(requests, 2);
  });

  test('未发送的打卡可撤销；没有远端 ID 的历史删除队列不能假报成功', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final habit = await db.insert('habits', {
      'name': '阅读', 'server_id': 41, 'created_at': now, 'updated_at': now,
    });
    Future<int> insertLog() => db.insert('habit_logs', {
      'habit_id': habit, 'date': '2026-08-21',
      'created_at': now, 'sync_status': 'pending',
    });
    final log = await insertLog();
    await SyncService().enqueue(entityType: 'habit_logs',
        entityLocalId: log, operation: 'create');
    await CloudCacheRepository().deleteHabitLog(41, -log);
    expect(await db.query('habit_logs'), isEmpty);
    expect(await db.query('sync_queue'), isEmpty);
    final oldLog = await insertLog();
    await SyncService().enqueue(entityType: 'habit_logs',
        entityLocalId: oldLog, operation: 'delete');
    await SyncService().syncBatch();
    expect(await db.query('sync_queue'), hasLength(1));
    expect(await db.query('habit_logs'), hasLength(1));
    expect(SyncService().lastQueueRun?.failed, 1);
  });

  test('无稳定请求标识的旧打卡不自动重放，缺失回执 ID 的打卡不清队列', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final habit = await db.insert('habits', {
      'name': '阅读', 'server_id': 41, 'created_at': now, 'updated_at': now,
    });
    for (final key in [null, '0123456789abcdef0123456789abcdef']) {
      final id = await db.insert('habit_logs', {
        'habit_id': habit, 'date': '2026-08-21', 'client_key': key,
        'created_at': now, 'sync_status': 'pending',
      });
      await db.insert('sync_queue', {
        'entity_type': 'habit_logs', 'entity_local_id': id, 'operation': 'create',
        'created_at': now, 'updated_at': now,
      });
    }
    var requests = 0;
    await http.runWithClient(() async {
      await SyncService().syncBatch(batchSize: 50);
    }, () => MockClient((request) async {
      requests++;
      expect(jsonDecode(request.body)['client_key'],
          '0123456789abcdef0123456789abcdef');
      return jsonResponse({'log': {}});
    }));
    expect(requests, 1);
    expect(await db.query('sync_queue'), hasLength(2));
    expect(SyncService().lastQueueRun?.failed, 2);
    expect((await db.query('habit_logs')).every((row) => row['sync_status'] == 'pending'), isTrue);
  });

  test('失败重试与清理均不删除未同步记录', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    await addQueuedUnsupportedOperation(db, retries: 3);

    await SyncService().cleanupFailedItems();
    expect(await db.query('sync_queue'), hasLength(1));

    await SyncService().retryFailed();
    final queued = (await db.query('sync_queue')).single;
    expect(queued['retry_count'], 3);
    expect(queued['last_error'], 'previous error');
    expect(SyncService().status, SyncStatusEnum.error);
    expect(SyncService().pendingCount, 1);
  });

  test('P1-4 旧失败重试入口不得清空超时回执、重放未知创建', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final id = await db.insert('sync_queue', {
      'entity_type': 'habits', 'entity_local_id': 994,
      'operation': 'create', 'entity_server_id': null,
      'retry_count': 3, 'last_error': 'TimeoutException: 创建回执未知',
      'created_at': now, 'updated_at': now,
    });
    await SyncService().retryFailed();
    final row = (await db.query('sync_queue',
        where: 'id = ?', whereArgs: [id])).single;
    expect(row['retry_count'], 3);
    expect(row['last_error'], 'TimeoutException: 创建回执未知');
    expect(row['operation'], 'create');
    expect(SyncService().status, SyncStatusEnum.error);
    expect(SyncService().lastError, contains('不自动重发'));
    expect(SyncService().pendingCount, 1);
  });

  test('X09 失败范围读取保留完整原错误，不重播、不丢已入队记录', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final longError = '完整原始异常：' + List.filled(80, 'network-reset').join('|');
    await db.insert('sync_queue', {
      'entity_type': 'tasks', 'entity_local_id': 701,
      'operation': 'update', 'retry_count': 2,
      'last_error': longError,
      'created_at': now, 'updated_at': now,
    });
    await db.insert('sync_queue', {
      'entity_type': 'habits', 'entity_local_id': 702,
      'operation': 'create', 'retry_count': 1,
      'last_error': 'timeout: 尚待核对远端是否已提交',
      'created_at': now, 'updated_at': now,
    });
    await db.insert('sync_queue', {
      'entity_type': 'lists', 'entity_local_id': 703,
      'operation': 'update', 'retry_count': 0,
      'last_error': '',
      'created_at': now, 'updated_at': now,
    });
    final before = await db.query('sync_queue');
    final failures = await SyncService().getPendingFailures();
    expect(failures, hasLength(2));
    expect(failures.map((item) => item.entityLocalId),
        containsAll(<int>[701, 702]));
    final error = failures.singleWhere((item) => item.entityLocalId == 701);
    expect(error.entityType, 'tasks');
    expect(error.operation, 'update');
    expect(error.retryCount, 2);
    expect(error.error, longError);
    expect(await db.query('sync_queue'), before);
    expect(SyncService().status, isNot(SyncStatusEnum.syncing));
  });

  test('X09 部分同步失败返回准确的本轮尝试/失败数量', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    await addQueuedUnsupportedOperation(db);
    await db.insert('sync_queue', {
      'entity_type': 'another_unsupported_entity',
      'entity_local_id': 998,
      'operation': 'update',
      'retry_count': 0,
      'last_error': '',
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    });
    expect(await SyncService().manualSync(), isFalse);
    expect(SyncService().lastError, contains('本轮处理 2 项，其中 2 项未完成'));
    final evidence = SyncService().lastQueueRun;
    expect(evidence?.attempted, 2);
    expect(evidence?.failed, 2);
    expect(evidence?.unknown, 0);
    expect(evidence?.processed, 0);
    expect(evidence?.partiallyProcessed, isFalse);
    expect((await SyncService().getPendingFailures()).length, 2);
    expect((await db.query('sync_queue')).length, 2);
  });

  test('P0-4 旧推送成功不能删除请求期间更新的同 ID 队列', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final listId = await db.insert('lists', {
      'name': '最新草稿', 'sync_status': 'pending',
      'created_at': now, 'updated_at': now,
    });
    final queueId = await db.insert('sync_queue', {
      'entity_type': 'lists', 'entity_local_id': listId,
      'operation': 'update', 'retry_count': 0, 'last_error': '',
      'created_at': now, 'updated_at': now,
    });
    SyncService().debugQueuePush = (database, item) async {
      expect(item['id'], queueId);
      // A user action replaces the same queue row while HTTP is in flight.
      await database.update('sync_queue', {
        'operation': 'delete',
        'updated_at': DateTime.now().add(const Duration(seconds: 1))
            .toUtc().toIso8601String(),
      }, where: 'id = ?', whereArgs: [queueId]);
    };

    await SyncService().syncBatch(batchSize: 50);
    final queued = (await db.query('sync_queue')).single;
    expect(queued['id'], queueId);
    expect(queued['operation'], 'delete');
    expect(queued['retry_count'], 0);
    expect((await db.query('lists', where: 'id = ?', whereArgs: [listId]))
        .single['sync_status'], 'pending');
    expect(SyncService().status, SyncStatusEnum.error);
    expect(SyncService().lastError, contains('旧回执未清除新队列'));
    expect(SyncService().lastQueueRun?.failed, 1);
  });

  test('P0-4 迟到的旧超时不能覆盖新操作回执或盲重试', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final listId = await db.insert('lists', {
      'name': '新操作待核对', 'sync_status': 'pending',
      'created_at': now, 'updated_at': now,
    });
    final queueId = await db.insert('sync_queue', {
      'entity_type': 'lists', 'entity_local_id': listId,
      'operation': 'update', 'retry_count': 0, 'last_error': '',
      'created_at': now, 'updated_at': now,
    });
    SyncService().debugQueuePush = (database, _) async {
      await database.update('sync_queue', {
        'operation': 'delete',
        'updated_at': DateTime.now().add(const Duration(seconds: 1))
            .toUtc().toIso8601String(),
      }, where: 'id = ?', whereArgs: [queueId]);
      throw TimeoutException('旧请求可能已经写入');
    };

    await SyncService().syncBatch(batchSize: 50);
    final queued = (await db.query('sync_queue')).single;
    expect(queued['operation'], 'delete');
    expect(queued['retry_count'], 0);
    expect(queued['last_error'], '');
    expect((await db.query('lists', where: 'id = ?', whereArgs: [listId]))
        .single['sync_status'], 'conflict');
    expect(SyncService().status, SyncStatusEnum.error);
    expect(SyncService().lastError, contains('旧操作回执已过期'));
    expect(await SyncService().getConflicts('lists'), hasLength(1));
    // The next automatic batch is blocked by the conflict gate.
    var retried = 0;
    SyncService().debugQueuePush = (database, _) async { retried++; };
    await SyncService().syncBatch(batchSize: 50);
    expect(retried, 0);
    expect(await db.query('sync_queue'), hasLength(1));
  });

  test('P0-4 无并发修改时 ACK 原子清队列并标记已同步', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final listId = await db.insert('lists', {
      'name': '已确认的清单', 'sync_status': 'pending',
      'created_at': now, 'updated_at': now,
    });
    await db.insert('sync_queue', {
      'entity_type': 'lists', 'entity_local_id': listId,
      'operation': 'update', 'retry_count': 0, 'last_error': '',
      'created_at': now, 'updated_at': now,
    });
    SyncService().debugQueuePush = (database, _) async {};
    await SyncService().syncBatch(batchSize: 50);
    expect(await db.query('sync_queue'), isEmpty);
    expect((await db.query('lists', where: 'id = ?', whereArgs: [listId]))
        .single['sync_status'], 'synced');
    expect(SyncService().status, SyncStatusEnum.idle);
    expect(SyncService().lastQueueRun?.processed, 1);
  });

  test('P1-11 不支持的习惯日志操作不能冒充成功后被清队列', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.insert('sync_queue', {
      'entity_type': 'habit_logs', 'entity_local_id': 991,
      'operation': 'update', 'retry_count': 0, 'last_error': '',
      'created_at': now, 'updated_at': now,
    });
    expect(await SyncService().manualSync(), isFalse);
    final rows = await db.query('sync_queue');
    expect(rows, hasLength(1));
    expect(rows.single['operation'], 'update');
    expect(SyncService().lastError, contains('Unsupported habit_log sync operation'));
    expect(SyncService().lastQueueRun?.attempted, 1);
    expect(SyncService().lastQueueRun?.failed, 1);
    expect(SyncService().lastQueueRun?.partiallyProcessed, isFalse);
  });

  test('X09 远端已写入的旧失败队列被确认后精确清理', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final listId = await db.insert('lists', {
      'name': '云端已写入', 'icon': '📋', 'color': '#112233',
      'server_id': 120, 'is_inbox': 0, 'sync_status': 'conflict',
      'last_modified': 'revision-1',
      'created_at': now, 'updated_at': now,
    });
    await db.insert('sync_queue', {
      'entity_type': 'lists', 'entity_local_id': listId,
      'entity_server_id': 120, 'operation': 'update',
      'retry_count': 1, 'last_error': 'TimeoutException: no receipt',
      'created_at': now, 'updated_at': now,
    });
    var reads = 0;
    SyncService().debugRemoteRead = (database, table, id, local) async {
      reads++;
      expect(table, 'lists');
      expect(id, 120);
      return {
        'name': '云端已写入', 'icon': '📋',
        'color': '#112233', 'is_inbox': false,
      };
    };
    final result = await SyncService().reconcileFailedWrites();
    expect(result.verified, 1);
    expect(result.conflicts, 0);
    expect(result.unknown, 0);
    expect(reads, 1);
    expect(await db.query('sync_queue'), isEmpty);
    expect((await db.query('lists', where: 'id = ?',
      whereArgs: [listId])).single['sync_status'], 'synced');
  });

  test('X09 远端不一致时保留原始失败请求交给冲突界面', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final listId = await db.insert('lists', {
      'name': '本地计划', 'icon': '📋',
      'color': '#112233', 'server_id': 121, 'is_inbox': 0,
      'sync_status': 'pending',
      'last_modified': 'revision-2',
      'created_at': now, 'updated_at': now,
    });
    await db.insert('sync_queue', {
      'entity_type': 'lists', 'entity_local_id': listId,
      'entity_server_id': 121, 'operation': 'update',
      'retry_count': 1, 'last_error': 'connection reset',
      'created_at': now, 'updated_at': now,
    });
    SyncService().debugRemoteRead = (_, __, ___, ____) async => {
      'name': '另一设备的版本', 'icon': '📋',
      'color': '#112233', 'is_inbox': false,
    };
    final result = await SyncService().reconcileFailedWrites();
    expect(result.conflicts, 1);
    expect(result.verified, 0);
    expect(await db.query('sync_queue'), hasLength(1));
    expect((await db.query('lists', where: 'id = ?',
      whereArgs: [listId])).single['sync_status'], 'conflict');
  });

  test('X09 远端读取期间本地再次更改不会丢掉新决定', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final listId = await db.insert('lists', {
      'name': '原本地名', 'icon': '📋',
      'color': '#112233', 'server_id': 122, 'is_inbox': 0,
      'sync_status': 'pending',
      'last_modified': 'before',
      'created_at': now, 'updated_at': now,
    });
    await db.insert('sync_queue', {
      'entity_type': 'lists', 'entity_local_id': listId,
      'entity_server_id': 122, 'operation': 'update',
      'retry_count': 1, 'last_error': 'timeout',
      'created_at': now, 'updated_at': now,
    });
    SyncService().debugRemoteRead = (database, _, __, ___) async {
      await database.update('lists',
        {'name': '新本地草稿', 'last_modified': 'after'},
        where: 'id = ?', whereArgs: [listId]);
      return {'name': '原本地名', 'icon': '📋',
        'color': '#112233', 'is_inbox': false};
    };
    final result = await SyncService().reconcileFailedWrites();
    expect(result.verified, 0);
    expect(result.unknown, 1);
    expect(await db.query('sync_queue'), hasLength(1));
    expect((await db.query('lists', where: 'id = ?',
      whereArgs: [listId])).single['name'], '新本地草稿');
  });

  test('X09 核对中切换账号不得更新原账户队列', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final listId = await db.insert('lists', {
      'name': '原账号', 'icon': '📋',
      'color': '#112233', 'server_id': 144,
      'sync_status': 'pending', 'is_inbox': 0,
      'created_at': now, 'updated_at': now,
      'last_modified': 'original',
    });
    await db.insert('sync_queue', {
      'entity_type': 'lists', 'entity_local_id': listId,
      'entity_server_id': 144, 'operation': 'update',
      'retry_count': 1, 'last_error': 'timeout',
      'created_at': now, 'updated_at': now,
    });
    SyncService().debugRemoteRead = (_, __, ___, ____) async {
      final prefs = await SharedPreferences.getInstance();
      final user = Map<String, dynamic>.from(
        jsonDecode(cloudUserJson) as Map,
      )..['id'] = 77;
      await prefs.setString('user_data', jsonEncode(user));
      return {'name': '原账号', 'icon': '📋',
        'color': '#112233', 'is_inbox': false};
    };
    await expectLater(
      SyncService().reconcileFailedWrites(), throwsStateError,
    );
    expect(await db.query('sync_queue'), hasLength(1));
    expect((await db.query('lists', where: 'id = ?',
      whereArgs: [listId])).single['sync_status'], 'pending');
  });

  test('旧账号冲突快照不能查询或修改当前账号同 ID 记录', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final id = await db.insert('lists', {
      'name': '当前账号', 'server_id': 991, 'sync_status': 'conflict',
      'created_at': remoteTime, 'updated_at': remoteTime,
    });
    final generation = DataModeManager().generation;
    final row = Map<String, dynamic>.from((await db.query('lists')).single);
    var requests = 0;
    await http.runWithClient(() async {
      await expectLater(SyncService().getAllConflicts(
          expectedAccountId: cloudUserId + 1,
          expectedGeneration: generation), throwsStateError);
      await expectLater(SyncService().fetchConflictRemote('lists', row,
          expectedAccountId: cloudUserId + 1,
          expectedGeneration: generation), throwsStateError);
      expect(await SyncService().resolveConflict(id, entityType: 'lists',
          keepLocal: true, expectedAccountId: cloudUserId + 1,
          expectedGeneration: generation, expectedServerId: 991), isFalse);
      expect(await SyncService().resolveConflict(id, entityType: 'lists',
          keepLocal: true, expectedAccountId: cloudUserId,
          expectedGeneration: generation, expectedServerId: 992), isFalse);
    }, () => MockClient((_) async {
      requests++;
      return jsonResponse({'error': 'unexpected'}, 500);
    }));
    expect(requests, 0);
    expect(await db.query('sync_queue'), isEmpty);
    expect((await db.query('lists')).single['sync_status'], 'conflict');
  });

  test('X09 远端核对期间不允许后台/手动同步重放同一队列', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final listId = await db.insert('lists', {
      'name': '等待核对', 'server_id': 199,
      'icon': '📋', 'color': '#112233', 'is_inbox': 0,
      'sync_status': 'conflict', 'last_modified': 'v1',
      'created_at': now, 'updated_at': now,
    });
    await db.insert('sync_queue', {
      'entity_type': 'lists', 'entity_local_id': listId,
      'entity_server_id': 199, 'operation': 'update',
      'retry_count': 1, 'last_error': 'timeout',
      'created_at': now, 'updated_at': now,
    });
    final remoteRead = Completer<Map<String, dynamic>?>();
    final entered = Completer<void>();
    SyncService().debugRemoteRead = (_, __, ___, ____) async {
      entered.complete();
      return remoteRead.future;
    };
    final pending = SyncService().reconcileFailedWrites();
    await entered.future;
    expect(await SyncService().manualSync(), isFalse);
    await SyncService().syncBatch();
    await SyncService().retryFailed();
    expect(await db.query('sync_queue'), hasLength(1));
    remoteRead.complete({
      'name': '等待核对', 'icon': '📋',
      'color': '#112233', 'is_inbox': false,
    });
    final result = await pending;
    expect(result.verified, 1);
    expect(await db.query('sync_queue'), isEmpty);
  });

  test('X09 历史 SocketException 回执未知不能被后台盲重发', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final id = await db.insert('lists', {
      'name': '已提交与否未知', 'server_id': 204,
      'sync_status': 'pending', 'created_at': now, 'updated_at': now,
    });
    await db.insert('sync_queue', {
      'entity_type': 'lists', 'entity_local_id': id,
      'entity_server_id': 204, 'operation': 'update',
      'retry_count': 1,
      'last_error': 'SocketException: Connection refused',
      'created_at': now, 'updated_at': now,
    });
    expect(await SyncService().manualSync(), isFalse);
    expect(await db.query('sync_queue'), hasLength(1));
    expect((await db.query('lists', where: 'id = ?',
      whereArgs: [id])).single['sync_status'], 'conflict');
  });

  test('X09 历史 timeout 回执先隔离，不因后台周期重放', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final listId = await db.insert('lists', {
      'name': '禁止盲重发', 'server_id': 123,
      'sync_status': 'pending',
      'created_at': now, 'updated_at': now,
    });
    await db.insert('sync_queue', {
      'entity_type': 'lists', 'entity_local_id': listId,
      'entity_server_id': 123, 'operation': 'update',
      'retry_count': 1, 'last_error': 'TimeoutException: response unknown',
      'created_at': now, 'updated_at': now,
    });
    expect(await SyncService().manualSync(), isFalse);
    expect(SyncService().lastQueueRun?.unknown, 1);
    expect((await db.query('lists', where: 'id = ?',
      whereArgs: [listId])).single['sync_status'], 'conflict');
    expect(await db.query('sync_queue'), hasLength(1));
  });

  test('旧超时回执在后续编辑时仍保留，禁止后台重发', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final id = await db.insert('lists', {
      'name': '本地清单', 'server_id': 701, 'sync_status': 'pending',
      'created_at': remoteTime, 'updated_at': remoteTime,
    });
    await db.insert('sync_queue', {
      'entity_type': 'lists', 'entity_local_id': id,
      'entity_server_id': 701, 'operation': 'update',
      'retry_count': 1, 'last_error': 'TimeoutException: no receipt',
      'created_at': remoteTime, 'updated_at': remoteTime,
    });
    await SyncService().enqueue(entityType: 'lists', entityLocalId: id,
        entityServerId: 701, operation: 'update');
    final queued = (await db.query('sync_queue')).single;
    expect(queued['last_error'], 'TimeoutException: no receipt');
    expect(queued['retry_count'], 1);
    var writes = 0;
    SyncService().debugQueuePush = (_, __) async { writes++; };
    await SyncService().syncBatch();
    expect(writes, 0);
    expect(SyncService().lastQueueRun?.unknown, 1);
    expect((await db.query('lists')).single['sync_status'], 'conflict');
  });

  test('未知回执的冲突选择必须重新读取同账号远端版本', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final id = await db.insert('lists', {
      'name': '本地清单', 'server_id': 702, 'sync_status': 'conflict',
      'created_at': remoteTime, 'updated_at': remoteTime,
    });
    await db.insert('sync_queue', {
      'entity_type': 'lists', 'entity_local_id': id,
      'entity_server_id': 702, 'operation': 'update',
      'retry_count': 1, 'last_error': 'TimeoutException: no receipt',
      'created_at': remoteTime, 'updated_at': remoteTime,
    });
    final before = (await db.query('sync_queue')).single;
    var reads = 0;
    var available = false;
    await http.runWithClient(() async {
      expect(await SyncService().resolveConflict(id, entityType: 'lists',
          keepLocal: true), isFalse);
      expect(await SyncService().resolveConflict(id, entityType: 'lists',
          keepLocal: false, serverVersion: {
            'id': 702, 'name': '过期预览',
          }), isFalse);
      expect((await db.query('sync_queue')).single, before);
      expect((await db.query('lists')).single['sync_status'], 'conflict');
      available = true;
      expect(await SyncService().resolveConflict(id, entityType: 'lists',
          keepLocal: true), isTrue);
      expect((await db.query('sync_queue')).single['retry_count'], 0);
      expect((await db.query('lists')).single['sync_status'], 'pending');
    }, () => MockClient((request) async {
      reads++;
      expect(request.method, 'GET');
      expect(request.url.path, endsWith('/lists'));
      if (!available) return jsonResponse({'error': 'unavailable'}, 500);
      return jsonResponse([{
        'id': 702, 'name': '远端清单', 'created_at': remoteTime,
      }]);
    }));
    expect(reads, 3);
  });

  test('X09 未分配远端 ID 的 create 保留未知，不通过普通读取假确认', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.insert('sync_queue', {
      'entity_type': 'lists', 'entity_local_id': 300,
      'operation': 'create', 'retry_count': 1,
      'last_error': 'timeout',
      'created_at': now, 'updated_at': now,
    });
    final result = await SyncService().reconcileFailedWrites();
    expect(result.unknown, 1);
    expect(result.verified, 0);
    expect(await db.query('sync_queue'), hasLength(1));
  });

  test('单条上传失败时 manualSync 返回 false 且保留队列', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    await addQueuedUnsupportedOperation(db);

    final result = await SyncService().manualSync();
    expect(result, isFalse);
    expect(SyncService().status, SyncStatusEnum.error);
    expect(SyncService().lastError, contains('unsupported_entity'));
    expect(SyncService().pendingCount, 1);
    expect(await db.query('sync_queue'), hasLength(1));
  });

  test('非任务冲突可查询且后台同步不覆盖冲突记录', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final listId = await db.insert('lists', {
      'name': '冲突清单',
      'server_id': 301,
      'sync_status': 'conflict',
      'created_at': now,
      'updated_at': now,
    });
    await db.insert('sync_queue', {
      'entity_type': 'lists',
      'entity_local_id': listId,
      'entity_server_id': 301,
      'operation': 'update',
      'created_at': now,
      'updated_at': now,
    });
    await db.insert('habits', {
      'name': '冲突习惯',
      'server_id': 401,
      'sync_status': 'conflict',
      'created_at': now,
      'updated_at': now,
    });
    final conflicts = await SyncService().getAllConflicts();
    expect(conflicts.map((c) => c['_entity_type']),
        containsAll(<String>['lists', 'habits']));

    expect(await SyncService().manualSync(), isFalse);
    expect(SyncService().lastError, contains('待处理的冲突'));
    expect(await db.query('sync_queue'), hasLength(1));
    expect(
      (await db.query('lists', where: 'id = ?', whereArgs: [listId]))
          .single['sync_status'],
      'conflict',
    );
  });


  test('保留本地删除冲突时，重入队列仍然是 delete 而不是 update', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final listId = await db.insert('lists', {
      'name': '测试清单', 'server_id': 22,
      'created_at': now, 'updated_at': now,
    });
    final taskId = await db.insert('tasks', {
      'list_id': listId,
      'server_id': 99,
      'title': '待删除',
      'created_at': now,
      'updated_at': now,
      'deleted_at': now,
      'sync_status': 'conflict',
    });
    await db.insert('sync_queue', {
      'entity_type': 'tasks',
      'entity_local_id': taskId,
      'entity_server_id': 99,
      'operation': 'delete',
      'created_at': now,
      'updated_at': now,
    });

    final resolved = await SyncService().resolveConflict(
      taskId, entityType: 'tasks', keepLocal: true,
    );
    expect(resolved, isTrue);
    final queue = await db.query('sync_queue');
    expect(queue, hasLength(1));
    expect(queue.single['operation'], 'delete');
    expect((await db.query('tasks', where: 'id = ?', whereArgs: [taskId]))
        .single['sync_status'], 'pending');
  });

  test('不支持 HabitLog 合并时保持原冲突内容不变', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final habitId = await db.insert('habits', {
      'server_id': 41,
      'name': '阅读',
      'created_at': now,
      'updated_at': now,
    });
    final logId = await db.insert('habit_logs', {
      'server_id': 42,
      'habit_id': habitId,
      'date': '2026-10-18',
      'note': '本地记录',
      'created_at': now,
      'sync_status': 'conflict',
    });

    final resolved = await SyncService().resolveConflict(
      logId,
      entityType: 'habit_logs',
      strategy: ConflictStrategy.merge,
      serverVersion: {
        'id': 42,
        'habit_id': 41,
        'date': '2026-10-18',
        'note': '云端记录',
      },
    );
    expect(resolved, isFalse);
    final row = (await db.query('habit_logs',
        where: 'id = ?', whereArgs: [logId])).single;
    expect(row['sync_status'], 'conflict');
    expect(row['note'], '本地记录');
  });

  test('普通批量同步与手动同步共用一把执行锁', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    await db.insert('sync_queue', {
      'entity_type': 'lists', 'entity_local_id': 123,
      'operation': 'update', 'created_at': remoteTime, 'updated_at': remoteTime,
    });
    final entered = Completer<void>();
    final release = Completer<void>();
    var writes = 0;
    SyncService().debugQueuePush = (_, __) async {
      writes++;
      entered.complete();
      await release.future;
    };
    final pending = SyncService().syncBatch();
    await entered.future;
    try {
      expect(await SyncService().manualSync(), isFalse);
      await SyncService().syncBatch();
      expect(writes, 1);
    } finally {
      release.complete();
      await pending;
    }
    expect(await db.query('sync_queue'), isEmpty);
  });

  test('普通待同步队列未清空时不能 Pull 或报告全部完成', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    for (var i = 0; i < 51; i++) {
      await db.insert('sync_queue', {
        'entity_type': 'lists', 'entity_local_id': i + 100,
        'operation': 'update', 'created_at': remoteTime, 'updated_at': remoteTime,
      });
    }
    var pushes = 0;
    var reads = 0;
    SyncService().debugQueuePush = (_, __) async { pushes++; };
    await http.runWithClient(() async {
      expect(await SyncService().manualSync(), isFalse);
      expect(SyncService().pendingCount, 1);
      expect(await db.query('sync_queue'), hasLength(1));
      expect(pushes, 50);
      expect(reads, 0);
      expect(await SyncService().manualSync(), isTrue);
      expect(SyncService().pendingCount, 0);
    }, () => MockClient((request) async {
      reads++;
      return emptyCloudPull(request);
    }));
    expect(pushes, 51);
    expect(reads, greaterThan(0));
  });

  test('远端冲突选择与队列清理同事务，清理失败时保留原记录', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final id = await db.insert('lists', {
      'server_id': 501, 'name': '本地内容', 'sync_status': 'conflict',
      'created_at': remoteTime, 'updated_at': remoteTime,
    });
    await SyncService().enqueue(entityType: 'lists', entityLocalId: id,
        entityServerId: 501, operation: 'update');
    await db.update('lists', {'sync_status': 'conflict'},
        where: 'id = ?', whereArgs: [id]);
    await db.execute("""
      CREATE TRIGGER reject_conflict_ack BEFORE DELETE ON sync_queue
      BEGIN SELECT RAISE(ABORT, 'test rollback'); END
    """);
    expect(await SyncService().resolveConflict(id, entityType: 'lists',
        keepLocal: false, serverVersion: {
          'id': 501, 'name': '远端内容', 'icon': '📋',
          'color': '#1890ff', 'is_inbox': false,
        }), isFalse);
    expect((await db.query('lists')).single['name'], '本地内容');
    expect((await db.query('lists')).single['sync_status'], 'conflict');
    expect(await db.query('sync_queue'), hasLength(1));
  });

  test('选择远端存在的清单清除本地删除墓碑并原子清队列', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final id = await db.insert('lists', {
      'server_id': 501, 'name': '待删除', 'sync_status': 'conflict',
      'deleted_at': remoteTime, 'created_at': remoteTime, 'updated_at': remoteTime,
    });
    await SyncService().enqueue(entityType: 'lists', entityLocalId: id,
        entityServerId: 501, operation: 'delete');
    expect(await SyncService().resolveConflict(id, entityType: 'lists',
        keepLocal: false, serverVersion: {
          'id': 501, 'name': '远端清单', 'icon': '📋',
          'color': '#1890ff', 'is_inbox': false,
        }), isTrue);
    final row = (await db.query('lists')).single;
    expect(row['deleted_at'], isNull);
    expect(row['name'], '远端清单');
    expect(await db.query('sync_queue'), isEmpty);
    expect(SyncService().pendingCount, 0);
  });

  test('完成请求已发送但未确认时，不允许新切换覆盖原意图', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final list = await db.insert('lists', {
      'server_id': 501, 'name': '清单',
      'created_at': remoteTime, 'updated_at': remoteTime,
    });
    await db.insert('tasks', {
      'server_id': 901, 'list_id': list, 'title': '任务',
      'created_at': remoteTime, 'updated_at': remoteTime,
    });
    await CloudTaskCompletionCache().toggle(901);
    await db.update('sync_intents', {'value': '1:sent'});
    await expectLater(CloudTaskCompletionCache().toggle(901), throwsStateError);
    expect((await db.query('sync_intents')).single['value'], '1:sent');
    expect((await db.query('tasks')).single['is_completed'], 1);
  });

  test('任务完成 PATCH 发送前凭据变化时不使用其他账号写入', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    final list = await db.insert('lists', {
      'server_id': 501, 'name': '清单',
      'created_at': remoteTime, 'updated_at': remoteTime,
    });
    await db.insert('tasks', {
      'server_id': 901, 'list_id': list, 'title': '任务',
      'created_at': remoteTime, 'updated_at': remoteTime,
    });
    await CloudTaskCompletionCache().toggle(901);
    var patchCount = 0;
    await http.runWithClient(() async {
      expect(await CloudSyncCoordinator().syncNow(), isFalse);
      expect((await db.query('sync_intents')).single['value'], '1');
    }, () => MockClient((request) async {
      if (request.method == 'PATCH') {
        patchCount++;
        return jsonResponse({});
      }
      expect(request.url.path, endsWith('/tasks/901'));
      setCloudToken(cloudUserId + 1);
      return jsonResponse({
        'id': 901, 'list_id': 501, 'title': '任务',
        'is_completed': false, 'created_at': remoteTime,
      });
    }));
    expect(patchCount, 0);
  });

  test('观察补交期间意图变化时旧 ACK 不清除新意图', () async {
    await prepareCloud();
    final db = await CloudCacheDb().database;
    await CloudReflectionCacheRepository().createPending(
        content: '观察', entryType: 'observation', context: const {},
        clientRequestId: 'old-request');
    await http.runWithClient(() async {
      expect(await CloudSyncCoordinator().syncNow(), isFalse);
      expect((await db.query('sync_intents')).single['value'],
          contains('new-request'));
      expect((await db.query('reflections')).single['sync_status'], 'pending');
    }, () => MockClient((request) async {
      if (!request.url.path.endsWith('/reflections')) return emptyCloudPull(request);
      await db.update('sync_intents', {
        'value': '{"client_request_id":"new-request","tag_ids":[]}',
      });
      return jsonResponse({
        'id': 701, 'content': '观察', 'entry_type': 'observation',
        'created_at': remoteTime,
      }, 201);
    }));
  });

  test('保留既有 SyncService 公开能力', () {
    final sync = SyncService();
    expect(sync.detectConflict, isA<Function>());
    expect(sync.resolveConflict, isA<Function>());
    expect(sync.enqueue, isA<Function>());
    expect(sync.syncBatch, isA<Function>());
    expect(sync.retryFailed, isA<Function>());

    final op = SyncOperation(
      table: 'tasks',
      recordId: 1,
      action: 'update',
    );
    expect(op.table, 'tasks');
    expect(op.recordId, 1);
    expect(op.action, 'update');
  });

  test('新安装默认云端且写入选择，已有本地数据库保持本地', () async {
    final prefs = await SharedPreferences.getInstance();
    await LocalDb().close();
    await databaseFactory.deleteDatabase(dbPath);
    await prefs.remove('data_mode');
    DataModeManager().resetForTesting();

    await DataModeManager().load();
    expect(DataModeManager().isCloud, isTrue);
    expect(prefs.getString('data_mode'), 'cloud');

    // Simulate upgrading an old build which did not store the mode.
    await LocalDb().database;
    await DataModeManager().setLocal();
    await prefs.remove('data_mode');
    DataModeManager().resetForTesting();
    await DataModeManager().load();
    expect(DataModeManager().isLocal, isTrue);
    expect(prefs.getString('data_mode'), 'local');
  });

}
