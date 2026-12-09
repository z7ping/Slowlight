import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:slowlight/db/cloud_cache_db.dart';
import 'package:slowlight/db/local_db.dart';
import 'package:slowlight/services/data_mode_manager.dart';

import '../helpers/isolated_test_db.dart';

void main() {
  const userId = 42;
  late String databasePath;

  setUpAll(() async {
    final root = await useIsolatedTestDb('cloud_cache_db_schema');
    databasePath = p.join(root, 'slowlight_cloud_cache_user_$userId.db');
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'user_data': jsonEncode({
        'id': userId,
        'username': 'cloud_schema_test',
        'email': 'cloud@example.com',
        'created_at': '2026-08-21T00:00:00.000Z',
      }),
    });
    await CloudCacheDb().close();
    await LocalDb().close();
    await databaseFactory.deleteDatabase(databasePath);
    await databaseFactory.deleteDatabase(LocalDb.debugDatabasePathOverride!);
    await DataModeManager().setCloud();
  });

  tearDown(() async {
    await CloudCacheDb().close();
    await LocalDb().close();
    await databaseFactory.deleteDatabase(databasePath);
    await databaseFactory.deleteDatabase(LocalDb.debugDatabasePathOverride!);
    await DataModeManager().setLocal();
  });

  test('并发首次访问复用同一个已发布的账号数据库', () async {
    final cache = CloudCacheDb();
    final databases = await Future.wait([cache.database, cache.database]);
    expect(identical(databases[0], databases[1]), isTrue);
    expect(cache.currentAccountId, userId);
    expect(p.basename(databases[0].path), 'slowlight_cloud_cache_user_$userId.db');
  });

  test('打开期间切换账号拒绝旧句柄，后续访问恢复到新账号', () async {
    final cache = CloudCacheDb();
    const nextUserId = 43;
    final nextPath = p.join(p.dirname(databasePath),
        'slowlight_cloud_cache_user_$nextUserId.db');
    await databaseFactory.deleteDatabase(nextPath);
    final opening = Completer<void>();
    final release = Completer<void>();
    CloudCacheDb.debugBeforeOpen = (accountId) async {
      if (accountId == userId) {
        opening.complete();
        await release.future;
      }
    };
    try {
      final oldRequest = cache.database;
      final rejected = expectLater(oldRequest, throwsStateError);
      await opening.future;
      expect(cache.currentAccountId, isNull);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('user_data', jsonEncode({
        'id': nextUserId,
        'username': 'next_cloud_user',
        'email': 'next@example.com',
        'created_at': '2026-08-21T00:00:00.000Z',
      }));
      final newRequest = cache.database;
      release.complete();
      await rejected;
      final newDb = await newRequest;
      expect(cache.currentAccountId, nextUserId);
      expect(newDb.path, nextPath);
      expect(await newDb.query('sync_queue'), isEmpty);
      expect(identical(await cache.database, newDb), isTrue);
    } finally {
      if (!release.isCompleted) release.complete();
      CloudCacheDb.debugBeforeOpen = null;
      await cache.close();
      await databaseFactory.deleteDatabase(nextPath);
    }
  });

  Future<Set<String>> columns(Database db, String table) async {
    final rows = await db.rawQuery('PRAGMA table_info($table)');
    return rows.map((row) => row['name'].toString()).toSet();
  }

  Future<void> expectRecordColumns(Database db) async {
    expect(await columns(db, 'habits'), containsAll([
      'record_type',
      'record_unit',
      'record_time_label',
      'allow_multiple_per_day', 'goal_period', 'goal_metric', 'goal_value',
    ]));
    expect(await columns(db, 'habit_logs'), containsAll([
      'count_value',
      'occurred_at', 'client_key',
    ]));
  }

  test('Cloud Cache 习惯与打卡字段覆盖 LocalDb 同名字段，防止再次漂移', () async {
    final cloudDb = await CloudCacheDb().database;
    final localDb = await LocalDb().database;
    for (final table in ['habits', 'habit_logs']) {
      final localColumns = await columns(localDb, table);
      final cloudColumns = await columns(cloudDb, table);
      expect(
        cloudColumns.containsAll(localColumns),
        isTrue,
        reason: table + ' 的 Cloud Cache 缺少本地记录字段：' +
            localColumns.difference(cloudColumns).toString(),
      );
    }
  });

  test('新 Cloud Cache 具备习惯记录类型及打卡计数/发生时间列', () async {
    final db = await CloudCacheDb().database;
    await expectRecordColumns(db);

    const now = '2026-10-23T02:43:18.835056Z';
    final habitId = await db.insert('habits', {
      'name': '喝水',
      'frequency': 'daily',
      'record_type': 'count',
      'record_unit': '杯',
      'record_time_label': '喝水时间',
      'created_at': now,
      'updated_at': now,
      'sync_status': 'synced',
    });
    await db.insert('habit_logs', {
      'habit_id': habitId,
      'date': '2026-10-23',
      'count_value': 2,
      'occurred_at': now,
      'created_at': now,
    });

    expect((await db.query('habits', where: 'id = ?', whereArgs: [habitId]))
        .single['record_type'], 'count');
    expect((await db.query('habit_logs')).single['count_value'], 2);
  });

  test('v4 Cloud Cache 原地升级 v17，保留旧习惯、打卡与待同步队列', () async {
    const now = '2026-10-23T02:43:18.835056Z';
    final oldDb = await openDatabase(
      databasePath,
      version: 4,
      onCreate: (db, _) async {
        await db.execute('''
          CREATE TABLE tasks (id INTEGER PRIMARY KEY)
        ''');
        await db.execute('''
          CREATE TABLE habits (
            id INTEGER PRIMARY KEY,
            server_id INTEGER,
            name TEXT NOT NULL,
            frequency TEXT DEFAULT 'daily',
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            sync_status TEXT DEFAULT 'synced'
          )
        ''');
        await db.execute('''
          CREATE TABLE habit_logs (
            id INTEGER PRIMARY KEY,
            habit_id INTEGER NOT NULL,
            date TEXT NOT NULL,
            created_at TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE sync_queue (
            id INTEGER PRIMARY KEY,
            entity_type TEXT NOT NULL,
            entity_local_id INTEGER NOT NULL,
            operation TEXT NOT NULL
          )
        ''');
        await db.insert('habits', {
          'id': 7, 'server_id': 27,
          'name': '喝水', 'created_at': now, 'updated_at': now,
        });
        await db.insert('habit_logs', {
          'id': 8, 'habit_id': 7, 'date': '2026-10-23',
          'created_at': now,
        });
        await db.insert('sync_queue', {
          'id': 9, 'entity_type': 'habits',
          'entity_local_id': 7, 'operation': 'update',
        });
      },
    );
    await oldDb.close();

    final upgraded = await CloudCacheDb().database;
    await expectRecordColumns(upgraded);
    expect(await columns(upgraded, 'record_sync_state'), containsAll(['cursor','last_full_at']));
    expect(await columns(upgraded, 'cloud_record_links'), containsAll(['record_id','target_server_id','available']));
    expect((await upgraded.rawQuery('PRAGMA user_version')).single.values.single, 17);
    final oldHabit = (await upgraded.query('habits', where: 'id = 7')).single;
    expect(oldHabit['server_id'], 27);
    expect(oldHabit['name'], '喝水');
    expect(oldHabit['record_type'], 'legacy');
    expect(oldHabit['record_unit'], '次');
    expect(oldHabit['record_time_label'], '');
    expect((await upgraded.query('habit_logs')).single['habit_id'], 7);
    expect((await upgraded.query('sync_queue')).single['entity_local_id'], 7);

    // 重现用户提供的 SQL 写入字段组合，原地升级后不再报缺失列。
    await upgraded.insert('habits', {
      'name': '散步', 'frequency': 'daily',
      'record_type': 'legacy', 'record_unit': '次',
      'record_time_label': '',
      'created_at': now, 'updated_at': now,
    });
    await upgraded.insert('habit_logs', {
      'habit_id': 7, 'date': '2026-10-23',
      'count_value': 1, 'occurred_at': now,
      'created_at': now,
    });

    await CloudCacheDb().close();
    final reopened = await CloudCacheDb().database;
    await expectRecordColumns(reopened);
    expect(await reopened.query('sync_queue'), hasLength(1));
  });

  test('v4 部分已存在记录字段时仅补缺列，不重复添加', () async {
    final oldDb = await openDatabase(
      databasePath,
      version: 4,
      onCreate: (db, _) async {
        await db.execute('''
          CREATE TABLE tasks (id INTEGER PRIMARY KEY)
        ''');
        await db.execute('''
          CREATE TABLE habits (
            id INTEGER PRIMARY KEY,
            record_type TEXT NOT NULL DEFAULT 'legacy'
          )
        ''');
        await db.execute('''
          CREATE TABLE habit_logs (
            id INTEGER PRIMARY KEY,
            habit_id INTEGER NOT NULL,
            count_value INTEGER
          )
        ''');
      },
    );
    await oldDb.close();
    final upgraded = await CloudCacheDb().database;
    await expectRecordColumns(upgraded);
    expect((await upgraded.rawQuery('PRAGMA user_version')).single.values.single, 17);
  });

  test('Local/Cloud 新库保留空层级字段及唯一迁移身份', () async {
    const now = '2026-10-23T02:43:18.835056Z';
    final local = await LocalDb().database;
    final cloud = await CloudCacheDb().database;
    for (final db in [local, cloud]) {
      expect(await columns(db, 'tasks'),
          containsAll(['parent_task_id', 'legacy_subtask_id']));
      final list = await db.insert('lists', {
        'name': '任务测试', 'created_at': now, 'updated_at': now,
      });
      final task = await db.insert('tasks', {
        'list_id': list, 'title': '已有任务', 'created_at': now, 'updated_at': now,
      });
      final row = (await db.query('tasks', where: 'id = ?', whereArgs: [task])).single;
      expect(row['parent_task_id'], isNull);
      expect(row['legacy_subtask_id'], isNull);
      await db.update('tasks', {'legacy_subtask_id': 99}, where: 'id = ?', whereArgs: [task]);
      await expectLater(db.insert('tasks', {
        'list_id': list, 'title': '重复迁移', 'created_at': now, 'updated_at': now,
        'legacy_subtask_id': 99,
      }), throwsA(isA<DatabaseException>()));
    }
  });

  test('v26 Local 原地升级保留旧子任务及未确认的队列', () async {
    final path = LocalDb.debugDatabasePathOverride!;
    final oldDb = await openDatabase(path, version: 26, onCreate: (db, _) async {
      await db.execute('CREATE TABLE tasks (id INTEGER PRIMARY KEY, title TEXT)');
      await db.execute('CREATE TABLE subtasks (id INTEGER PRIMARY KEY, task_id INTEGER, is_completed INTEGER)');
      await db.execute('CREATE TABLE sync_queue (id INTEGER PRIMARY KEY, payload TEXT)');
      await db.insert('tasks', {'id': 8, 'title': '父任务'});
      await db.insert('subtasks', {'id': 9, 'task_id': 8, 'is_completed': 1});
      await db.insert('sync_queue', {'id': 10, 'payload': 'pending'});
    });
    await oldDb.close();
    final db = await LocalDb().database;
    expect(await columns(db, 'tasks'), containsAll(['parent_task_id', 'legacy_subtask_id']));
    expect((await db.query('tasks')).single['title'], '父任务');
    expect((await db.query('subtasks')).single['is_completed'], 1);
    expect((await db.query('sync_queue')).single['payload'], 'pending');
    expect(await db.getVersion(), 29);
    await LocalDb().close();
    final reopened = await LocalDb().database;
    expect(await reopened.query('subtasks'), hasLength(1));
  });
}
