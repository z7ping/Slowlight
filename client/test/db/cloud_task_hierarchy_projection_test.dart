import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/services/cloud_task_hierarchy_intent.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:slowlight/db/cloud_task_hierarchy_projection.dart';
import 'package:slowlight/models/task.dart';

import '../helpers/isolated_test_db.dart';

void main() {
  late String path;
  late Database db;
  setUpAll(() async {
    final root = await useIsolatedTestDb('cloud_task_hierarchy');
    path = p.join(root, 'projection.db');
  });
  setUp(() async {
    db = await openDatabase(path, version: 1, onCreate: (db, _) async {
      await db.execute('''
        CREATE TABLE tasks (
          id INTEGER PRIMARY KEY, server_id INTEGER UNIQUE, list_id INTEGER,
          parent_task_id INTEGER, sync_status TEXT DEFAULT 'synced',
          repeat_type TEXT DEFAULT 'none', deleted_at TEXT
        )
      ''');
      await db.execute('''
        CREATE TABLE lists (
          id INTEGER PRIMARY KEY, server_id INTEGER, sync_status TEXT DEFAULT 'synced', deleted_at TEXT
        )
      ''');
      await db.execute('''
        CREATE TABLE sync_intents (
          entity_type TEXT, entity_local_id INTEGER, intent TEXT, value TEXT
        )
      ''');
      await db.execute('''
        CREATE TABLE sync_queue (
          id INTEGER PRIMARY KEY, entity_type TEXT, entity_local_id INTEGER,
          operation TEXT, payload TEXT, last_error TEXT DEFAULT ''
        )
      ''');
    });
    await db.insert('lists', {'id': 3, 'server_id': 41});
    await db.insert('lists', {'id': 4, 'server_id': 42});
    await db.insert('tasks', {'id': 7, 'server_id': 101, 'list_id': 3});
    await db.insert('tasks', {'id': 9, 'server_id': 202, 'list_id': 3});
    // Deliberately collide a local ID with a different task's remote ID.
    await db.insert('tasks', {'id': 101, 'list_id': 3, 'sync_status': 'pending'});
  });
  tearDown(() async {
    await db.close();
    await databaseFactory.deleteDatabase(path);
  });

  Task wire(int id, int? parent, {int list = 41, bool explicit = true}) =>
      Task.fromJson({
        'id': id, 'list_id': list, 'title': '任务$id',
        if (explicit) 'parent_task_id': parent,
        'sort_order': 5,
      });

  final ids = {101: 7, 202: 9};

  test('旧协议缺字段与显式 null 不混淆；拒绝不完整或非法快照', () {
    expect(CloudTaskHierarchyProjection.validateSnapshot([
      wire(101, null, explicit: false),
    ]), isFalse);
    expect(CloudTaskHierarchyProjection.validateSnapshot([
      wire(101, null), wire(202, 101),
    ]), isTrue);
    expect(wire(101, null).sortOrder, 5);
    expect(() => CloudTaskHierarchyProjection.validateSnapshot([
      wire(101, null, explicit: false), wire(202, 101),
    ]), throwsFormatException);
    expect(() => CloudTaskHierarchyProjection.validateSnapshot([
      wire(202, 101),
    ]), throwsFormatException);
    expect(() => CloudTaskHierarchyProjection.validateSnapshot([
      wire(101, 202), wire(202, 101),
    ]), throwsFormatException);
    expect(() => CloudTaskHierarchyProjection.validateSnapshot([
      wire(101, null), wire(202, 101, list: 42),
    ]), throwsFormatException);
  });

  test('前向引用映射到本地 ID，重复拉取稳定，显式解绑才清空', () async {
    final snapshot = [wire(202, 101), wire(101, null)];
    for (var i = 0; i < 2; i++) {
      await db.transaction((txn) =>
          CloudTaskHierarchyProjection.applySnapshot(txn, snapshot, ids));
    }
    final child = (await db.query('tasks', where: 'id = 9')).single;
    expect(child['parent_task_id'], 7);
    expect((await db.query('tasks', where: 'id = 101')).single['server_id'], isNull);
    await expectLater(
        CloudTaskHierarchyProjection.requireLegacySnapshotSafe(db),
        throwsStateError);
    await expectLater(
        CloudTaskHierarchyProjection.requireLegacyWriteSafe(db, 7),
        throwsStateError);
    await expectLater(
        CloudTaskHierarchyProjection.requireLegacyWriteSafe(db, 9),
        throwsStateError);
    await CloudTaskHierarchyProjection.requireLegacyWriteSafe(db, 101);
    await db.transaction((txn) => CloudTaskHierarchyProjection.applySnapshot(
        txn, [wire(202, null), wire(101, null)], ids));
    expect((await db.query('tasks', where: 'id = 9')).single['parent_task_id'], isNull);
  });

  test('缺失或错误身份、待确认写入不覆盖现有关系，事务失败回滚', () async {
    final snapshot = [wire(202, 101), wire(101, null)];
    await expectLater(db.transaction((txn) =>
        CloudTaskHierarchyProjection.applySnapshot(
            txn, snapshot, {101: 101, 202: 9})), throwsStateError);
    await db.insert('sync_intents', {
      'entity_type': 'tasks', 'entity_local_id': 9, 'intent': 'completion',
    });
    await expectLater(db.transaction((txn) async {
      await txn.update('tasks', {'list_id': 4}, where: 'id IN (7, 9)');
      await CloudTaskHierarchyProjection.applySnapshot(txn, snapshot, ids);
    }), throwsStateError);
    final row = (await db.query('tasks', where: 'id = 9')).single;
    expect(row['list_id'], 3);
    expect(row['parent_task_id'], isNull);
    expect(await db.query('sync_intents'), hasLength(1));
  });

  test('离线父子创建：本地身份保持稳定，父任务确认后才允许子任务上传', () async {
    await db.insert('sync_queue', {
      'entity_type': 'tasks', 'entity_local_id': 101, 'operation': 'create',
    });
    await CloudTaskHierarchyProjection.validateNewChild(db, 101, 3, 'none');
    await db.insert('tasks', {
      'id': 102, 'list_id': 3, 'parent_task_id': 101, 'sync_status': 'pending',
    });
    await db.insert('sync_queue', {
      'entity_type': 'tasks', 'entity_local_id': 102, 'operation': 'create',
    });
    await CloudTaskHierarchyProjection.requireRootCreateSafe(db, 101);
    await expectLater(
        CloudTaskHierarchyProjection.resolveParentForCreate(db, 102),
        throwsStateError);
    await db.transaction((txn) async {
      await txn.update('tasks', {'server_id': 901, 'sync_status': 'synced'},
          where: 'id = 101');
      await txn.delete('sync_queue', where: 'entity_local_id = 101');
    });
    expect(await CloudTaskHierarchyProjection.resolveParentForCreate(db, 102), 901);
    expect((await db.query('tasks', where: 'id = 102')).single['parent_task_id'], 101);
    await expectLater(
        CloudTaskHierarchyProjection.requireLegacyWriteSafe(db, 101),
        throwsStateError);
  });

  test('父任务回执未知、跨清单、重复与多级子任务均不可继续创建', () async {
    await db.insert('sync_queue', {
      'entity_type': 'tasks', 'entity_local_id': 101, 'operation': 'create',
      'last_error': '写入已发起，结果尚未确认',
    });
    await expectLater(
        CloudTaskHierarchyProjection.validateNewChild(db, 101, 3, 'none'),
        throwsStateError);
    await expectLater(
        CloudTaskHierarchyProjection.validateNewChild(db, 7, 4, 'none'),
        throwsStateError);
    await expectLater(
        CloudTaskHierarchyProjection.validateNewChild(db, 7, 3, 'daily'),
        throwsStateError);
    await db.update('tasks', {'parent_task_id': 7}, where: 'id = 9');
    await expectLater(
        CloudTaskHierarchyProjection.validateNewChild(db, 9, 3, 'none'),
        throwsStateError);
  });

  test('已有子任务属性与排序同步使用父任务远端身份，禁止跨清单和重复', () async {
    await db.update('tasks', {'parent_task_id': 7}, where: 'id = 9');
    await CloudTaskHierarchyProjection.requireChildMetadataSafe(
        db, 9, 3, 'none', forEdit: true);
    await db.insert('sync_queue', {
      'entity_type': 'tasks', 'entity_local_id': 9, 'operation': 'update',
    });
    expect(await CloudTaskHierarchyProjection.resolveParentForMetadata(db, 9), 101);
    for (final target in [(4, 'none'), (3, 'daily')]) {
      await expectLater(CloudTaskHierarchyProjection.requireChildMetadataSafe(
          db, 9, target.$1, target.$2, forEdit: true), throwsStateError);
    }
    await db.update('sync_queue', {'last_error': '写入已发起，结果尚未确认'},
        where: 'entity_local_id = 9');
    await expectLater(CloudTaskHierarchyProjection.requireChildMetadataSafe(
        db, 9, 3, 'none', forEdit: true), throwsStateError);
    // The in-flight same-account retry still uses the existing queue CAS.
    expect(await CloudTaskHierarchyProjection.resolveParentForMetadata(db, 9), 101);
    await db.update('tasks', {'sync_status': 'conflict'}, where: 'id = 9');
    await expectLater(
        CloudTaskHierarchyProjection.resolveParentForMetadata(db, 9),
        throwsStateError);
  });

  test('未发出的子任务创建允许修改属性，发送后保留原始回执证据', () async {
    await db.update('tasks', {'parent_task_id': 7}, where: 'id = 101');
    await db.insert('sync_queue', {
      'entity_type': 'tasks', 'entity_local_id': 101, 'operation': 'create',
    });
    await CloudTaskHierarchyProjection.requireChildMetadataSafe(
        db, 101, 3, 'none', forEdit: true);
    await db.update('sync_queue', {'last_error': '写入已发起，结果尚未确认'},
        where: 'entity_local_id = 101');
    await expectLater(CloudTaskHierarchyProjection.requireChildMetadataSafe(
        db, 101, 3, 'none', forEdit: true), throwsStateError);
  });

  test('排序意图保留首次原值，普通属性编辑不引入排序写入', () async {
    expect(await CloudTaskHierarchyProjection.rankPayloadForEdit(
        db, 9, 4, null), isNull);
    final first = await CloudTaskHierarchyProjection.rankPayloadForEdit(db, 9, 4, 0);
    expect(first, {'hierarchy_rank': {'expected': 4, 'target': 0}});
    await db.insert('sync_queue', {
      'entity_type': 'tasks', 'entity_local_id': 9, 'operation': 'update',
      'payload': '{"hierarchy_rank":{"expected":4,"target":0}}',
    });
    expect(await CloudTaskHierarchyProjection.rankPayloadForEdit(
        db, 9, 0, null), first);
    expect(await CloudTaskHierarchyProjection.rankPayloadForEdit(
        db, 9, 0, 8), {'hierarchy_rank': {'expected': 4, 'target': 8}});
    expect(await CloudTaskHierarchyProjection.rankPayloadForEdit(
        db, 9, 0, 4), isNull);
    await expectLater(CloudTaskHierarchyProjection.rankPayloadForEdit(
        db, 9, 9, 5), throwsStateError);
  });

  test('整组移动同时保留子身份、原清单快照和队列预留', () async {
    await db.update('tasks', {'parent_task_id': 7}, where: 'id = 9');
    final group = (await CloudTaskHierarchyProjection.captureRootGroup(db, 7, 4))!;
    expect(group['source_list_id'], 41);
    expect(group['target_list_id'], 42);
    expect(CloudTaskHierarchyProjection.groupServerIds(group), [202]);
    await db.update('tasks', {'list_id': 4}, where: 'id IN (7, 9)');
    await db.insert('sync_queue', {'entity_type': 'tasks', 'entity_local_id': 7,
      'operation': 'update', 'payload': jsonEncode({'hierarchy_group': group})});
    await CloudTaskHierarchyProjection.verifyRootGroup(db, 7, group, deleting: false);
    await expectLater(CloudTaskHierarchyIntent.requireUnreserved(db, 9), throwsStateError);
    await db.update('tasks', {'list_id': 3}, where: 'id = 9');
    await expectLater(CloudTaskHierarchyProjection.verifyRootGroup(db, 7, group, deleting: false),
        throwsStateError);
  });

  test('整组删除仅将父任务设为墓碑，保留子任务且阻止未确认的后续操作', () async {
    await db.update('tasks', {'parent_task_id': 7}, where: 'id = 9');
    final group = (await CloudTaskHierarchyProjection.captureRootGroup(db, 7, null))!;
    await db.update('tasks', {'deleted_at': '2026-12-06'}, where: 'id = 7');
    await db.update('tasks', {'parent_task_id': null}, where: 'id = 9');
    await db.insert('sync_queue', {'entity_type': 'tasks', 'entity_local_id': 7,
      'operation': 'delete', 'payload': jsonEncode({'hierarchy_group': group})});
    await CloudTaskHierarchyProjection.verifyRootGroup(db, 7, group, deleting: true);
    expect((await db.query('tasks', where: 'id = 9')).single['deleted_at'], isNull);
    await expectLater(CloudTaskHierarchyIntent.requireUnreserved(db, 9), throwsStateError);
  });
}
