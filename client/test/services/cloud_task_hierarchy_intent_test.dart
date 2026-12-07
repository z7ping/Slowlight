import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:slowlight/models/task.dart';
import 'package:slowlight/services/cloud_task_hierarchy_intent.dart';

import '../helpers/isolated_test_db.dart';

void main() {
  late String path;
  late Database db;
  late bool accountValid;
  late int? remoteParent;
  late int writes;
  late bool supportsHierarchy;

  Task remote(int id) => Task.fromJson({
    'id': id, 'list_id': 40, 'title': '任务',
    if (supportsHierarchy) 'parent_task_id': remoteParent,
  });

  CloudTaskHierarchyIntent runner({
    Future<Task> Function(int, int?, int?, Future<void> Function())? write,
  }) => CloudTaskHierarchyIntent(db, 1, () async => accountValid,
    read: (id) async => remote(id),
    write: write ?? (id, target, expected, beforeSend) async {
      await beforeSend();
      writes++;
      expect(expected, remoteParent);
      remoteParent = target;
      return remote(id);
    });

  Future<Object?> parent() async =>
      (await db.query('tasks', where: 'id = 7')).single['parent_task_id'];

  Future<void> stage(int? target) =>
      db.transaction((txn) => CloudTaskHierarchyIntent.stage(txn, 7, target));

  setUpAll(() async {
    final root = await useIsolatedTestDb('hierarchy_intent');
    path = p.join(root, 'intent.db');
  });
  setUp(() async {
    db = await openDatabase(path, version: 1, onCreate: (db, _) async {
      await db.execute('''
        CREATE TABLE tasks (
          id INTEGER PRIMARY KEY, server_id INTEGER UNIQUE, list_id INTEGER,
          parent_task_id INTEGER, repeat_type TEXT DEFAULT 'none',
          sort_order INTEGER DEFAULT 0, sync_status TEXT DEFAULT 'synced', deleted_at TEXT
        )
      ''');
      await db.execute('''
        CREATE TABLE sync_queue (
          id INTEGER PRIMARY KEY, entity_type TEXT, entity_local_id INTEGER,
          payload TEXT
        )
      ''');
      await db.execute('''
        CREATE TABLE sync_intents (
          entity_type TEXT, entity_local_id INTEGER, intent TEXT, value TEXT,
          created_at TEXT, updated_at TEXT,
          PRIMARY KEY(entity_type, entity_local_id, intent)
        )
      ''');
    });
    await db.insert('tasks', {'id': 7, 'server_id': 101, 'list_id': 3});
    await db.insert('tasks', {'id': 9, 'server_id': 202, 'list_id': 3});
    await db.insert('tasks', {'id': 11, 'server_id': 303, 'list_id': 4});
    await db.insert('tasks', {'id': 12, 'list_id': 3, 'sync_status': 'pending'});
    accountValid = true;
    supportsHierarchy = true;
    remoteParent = null;
    writes = 0;
  });
  tearDown(() async {
    await db.close();
    await databaseFactory.deleteDatabase(path);
  });

  test('转换与解绑只在确认回执后写本地外键，使用远端 ID 发请求', () async {
    await stage(9);
    expect(await parent(), isNull);
    final first = await runner().run();
    expect(first.failed, 0);
    expect(writes, 1);
    expect(remoteParent, 202);
    expect(await parent(), 9);
    expect(await db.query('sync_intents'), isEmpty);
    await stage(null);
    expect(await parent(), 9);
    expect((await runner().run()).failed, 0);
    expect(writes, 2);
    expect(await parent(), isNull);
  });

  test('超时回执未知，仅查询确认，不自动重发', () async {
    await stage(9);
    final lost = runner(write: (id, target, expected, beforeSend) async {
      await beforeSend();
      writes++;
      remoteParent = target;
      throw TimeoutException('lost receipt');
    });
    expect((await lost.run()).unknown, 1);
    expect(await parent(), isNull);
    expect((await runner().run()).failed, 0);
    expect(writes, 1);
    expect(await parent(), 9);
    expect(await db.query('sync_intents'), isEmpty);
  });

  test('远端并发变化与未支持协议均保留意图，不发写请求', () async {
    await stage(9);
    supportsHierarchy = false;
    expect((await runner().run()).failed, 1);
    supportsHierarchy = true;
    remoteParent = 303;
    expect((await runner().run()).failed, 1);
    expect(writes, 0);
    expect(await parent(), isNull);
    expect(await db.query('sync_intents'), hasLength(1));
  });

  test('只读核对跳过未发送层级意图，确认已发送意图且不重放', () async {
    await stage(9);
    expect((await runner().run(readOnly: true)).attempted, 0);
    expect(writes, 0);
    final lost = runner(write: (id, target, expected, beforeSend) async {
      await beforeSend();
      writes++;
      remoteParent = target;
      throw TimeoutException('lost receipt');
    });
    expect((await lost.run()).unknown, 1);
    final report = await runner().run(readOnly: true);
    expect(report.attempted, 1);
    expect(report.failed, 0);
    expect(report.unknown, 0);
    expect(writes, 1);
    expect(await parent(), 9);
    expect(await db.query('sync_intents'), isEmpty);
  });

  test('损坏层级意图保留并报告未知，不中止其他意图核对', () async {
    await stage(9);
    await db.insert('sync_intents', {
      'entity_type': 'tasks', 'entity_local_id': 11, 'intent': 'hierarchy',
      'value': '{invalid', 'created_at': 'old', 'updated_at': 'old',
    });
    final report = await runner().run();
    expect(report.attempted, 2);
    expect(report.failed, 1);
    expect(report.unknown, 1);
    expect(writes, 1);
    expect((await db.query('sync_intents')).single['value'], '{invalid');
  });

  test('已发送但远端不同，不重放，也不伪造成功', () async {
    await stage(9);
    final lost = runner(write: (id, target, expected, beforeSend) async {
      await beforeSend();
      writes++;
      throw TimeoutException('unknown result');
    });
    expect((await lost.run()).unknown, 1);
    expect((await runner().run()).unknown, 1);
    expect(writes, 1);
    expect(await parent(), isNull);
    final intent = (await db.query('sync_intents')).single;
    expect(jsonDecode(intent['value'] as String)['state'], 'sent');
  });

  test('不同清单、自关联、未同步父任务及账号切换阻断写入', () async {
    for (final target in [7, 11, 12]) {
      await expectLater(stage(target), throwsStateError);
    }
    expect(await db.query('sync_intents'), isEmpty);
    await stage(9);
    final stale = runner(write: (id, target, expected, beforeSend) async {
      await beforeSend();
      writes++;
      accountValid = false;
      remoteParent = target;
      return remote(id);
    });
    expect((await stale.run()).failed, 1);
    expect(await parent(), isNull);
    expect(await db.query('sync_intents'), hasLength(1));
  });

  Future<void> reorderFixture() async {
    await db.update('tasks', {'parent_task_id': 7, 'sort_order': 4},
        where: 'id = 9');
    await db.insert('tasks', {
      'id': 13, 'server_id': 404, 'list_id': 3, 'parent_task_id': 7,
      'sort_order': 8,
    });
  }

  test('整组排序未知回执只读核对，确认前不修改任何本地排序', () async {
    await reorderFixture();
    await db.transaction((txn) =>
        CloudTaskHierarchyIntent.stageReorder(txn, 7, [13, 9]));
    await expectLater(CloudTaskHierarchyIntent.requireUnreserved(db, 13),
        throwsStateError);
    var ranks = {202: 4, 404: 8};
    Future<Task> read(int id) async => Task.fromJson({
      'id': id, 'list_id': 40, 'title': 'parent', 'parent_task_id': null,
    });
    Future<List<Task>> siblings(int id) async => [
      for (final e in ranks.entries) Task.fromJson({
        'id': e.key, 'list_id': 40, 'title': 'child',
        'parent_task_id': 101, 'sort_order': e.value,
      }),
    ];
    final lost = CloudTaskHierarchyIntent(db, 1, () async => true,
        read: read, readSiblings: siblings,
        writeOrder: (id, expected, ordered, beforeSend) async {
          expect(id, 101);
          expect(expected, {202: 4, 404: 8});
          expect(ordered, [404, 202]);
          await beforeSend();
          writes++;
          ranks = {404: 0, 202: 1};
          throw TimeoutException('lost rank receipt');
        });
    expect((await lost.run()).unknown, 1);
    expect((await db.query('tasks', where: 'id = 13')).single['sort_order'], 8);
    expect((await lost.run()).failed, 0);
    expect(writes, 1);
    expect((await db.query('tasks', where: 'id = 13')).single['sort_order'], 0);
    expect((await db.query('tasks', where: 'id = 9')).single['sort_order'], 1);
    expect(await db.query('sync_intents'), isEmpty);
  });

  test('整组排序成员变更或重复 ID 阻断发送', () async {
    await reorderFixture();
    await expectLater(db.transaction((txn) =>
        CloudTaskHierarchyIntent.stageReorder(txn, 7, [9, 9])), throwsStateError);
    await db.transaction((txn) =>
        CloudTaskHierarchyIntent.stageReorder(txn, 7, [13, 9]));
    final conflict = CloudTaskHierarchyIntent(db, 1, () async => true,
        read: (id) async => Task.fromJson({
          'id': id, 'title': 'parent', 'list_id': 40, 'parent_task_id': null,
        }),
        readSiblings: (_) async => [Task.fromJson({
          'id': 202, 'title': 'child', 'list_id': 40,
          'parent_task_id': 101, 'sort_order': 4,
        })],
        writeOrder: (id, expected, ordered, beforeSend) async {
          writes++;
          return {};
        });
    expect((await conflict.run()).failed, 1);
    expect(writes, 0);
    expect(await db.query('sync_intents'), hasLength(1));
  });
}
