import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:slowlight/db/local_db.dart';
import 'package:slowlight/db/task_hierarchy_schema.dart';

import '../helpers/isolated_test_db.dart';

void main() {
  setUpAll(() async {
    await useIsolatedTestDb('task_hierarchy_migration');
  });
  setUp(() async {
    await LocalDb().close();
    await databaseFactory.deleteDatabase(LocalDb.debugDatabasePathOverride!);
  });
  tearDown(() async {
    await LocalDb().close();
    await databaseFactory.deleteDatabase(LocalDb.debugDatabasePathOverride!);
  });

  const created = '2026-01-01T01:00:00Z';
  const updated = '2026-01-02T01:00:00Z';

  Future<int> fixture(Database db) async {
    final list = await db.insert('lists', {
      'name': '任务', 'created_at': created, 'updated_at': created,
    });
    final parent = await db.insert('tasks', {
      'title': '父任务', 'list_id': list,
      'created_at': created, 'updated_at': created,
    });
    for (var i = 1; i <= 2; i++) {
      await db.insert('subtasks', {
        'task_id': parent, 'title': '子任务$i',
        'is_completed': i == 1 ? 1 : 0,
        'sort_order': i, 'created_at': created, 'updated_at': updated,
        'server_id': 100 + i,
      });
    }
    return parent;
  }

  test('事务转换保留旧身份、顺序、已知时间，重复执行不新增', () async {
    final db = await LocalDb().database;
    final parent = await fixture(db);
    final source = await db.query('subtasks', orderBy: 'id');
    expect(await TaskHierarchySchema.inspectLocal(db), {'ready': 2});
    await db.transaction((txn) async {
      expect(await TaskHierarchySchema.stageLocalMigration(txn), 2);
      expect(await TaskHierarchySchema.stageLocalMigration(txn), 0);
      final children = await txn.query('tasks',
          where: 'parent_task_id = ?', whereArgs: [parent],
          orderBy: 'sort_order');
      expect(children, hasLength(2));
      for (var i = 0; i < children.length; i++) {
        final row = children[i];
        expect(row['legacy_subtask_id'], source[i]['id']);
        expect(row['title'], source[i]['title']);
        expect(row['sort_order'], source[i]['sort_order']);
        expect(row['is_completed'], source[i]['is_completed']);
        expect(row['created_at'], created);
        expect(row['updated_at'], updated);
        expect(row['completed_at'], isNull);
        expect(row['server_id'], isNull);
      }
      expect(await txn.query('subtasks', orderBy: 'id'), source);
      expect(await txn.query('sync_queue'), isEmpty);
    });
  });

  test('异常父任务和旧队列阻止整批迁移', () async {
    final db = await LocalDb().database;
    final parent = await fixture(db);
    await db.update('tasks', {'repeat_type': 'daily'},
        where: 'id = ?', whereArgs: [parent]);
    await expectLater(
        db.transaction(TaskHierarchySchema.stageLocalMigration),
        throwsStateError);
    expect(await db.query('tasks'), hasLength(1));
    await db.update('tasks', {'repeat_type': 'none'},
        where: 'id = ?', whereArgs: [parent]);
    await db.insert('sync_queue', {
      'entity_type': 'subtasks', 'entity_local_id': 1,
      'operation': 'update', 'created_at': created, 'updated_at': updated,
    });
    await expectLater(
        db.transaction(TaskHierarchySchema.stageLocalMigration),
        throwsStateError);
    expect(await db.query('tasks'), hasLength(1));
    expect(await db.query('sync_queue'), hasLength(1));
  });

  test('后续切换失败回滚整批，已删除映射不能被重建', () async {
    final db = await LocalDb().database;
    await fixture(db);
    await expectLater(db.transaction((txn) async {
      await TaskHierarchySchema.stageLocalMigration(txn);
      throw StateError('模拟切换失败');
    }), throwsStateError);
    expect(await db.query('tasks'), hasLength(1));
    expect(await db.query('subtasks'), hasLength(2));
    // Commit only in this isolated test database.
    await db.transaction(TaskHierarchySchema.stageLocalMigration);
    await db.update('tasks', {'deleted_at': updated},
        where: 'legacy_subtask_id IS NOT NULL');
    await expectLater(
        db.transaction(TaskHierarchySchema.stageLocalMigration),
        throwsStateError);
    expect(await db.query('tasks'), hasLength(3));
    expect(await db.query('subtasks'), hasLength(2));
  });
}
