import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:slowlight/db/local_db.dart';
import 'package:slowlight/db/local_product_core_schema.dart';
import 'package:slowlight/repositories/local_task_repository.dart';

import '../helpers/isolated_test_db.dart';

void main() {
  late String dbPath;

  setUpAll(() async {
    dbPath = p.join(
      await useIsolatedTestDb('task_completion_cas'),
      'slowlight_offline.db',
    );
  });
  setUp(() async {
    await LocalDb().close();
    await databaseFactory.deleteDatabase(dbPath);
  });
  tearDown(() async {
    await LocalDb().close();
    await databaseFactory.deleteDatabase(dbPath);
  });

  test('无日期任务昨天完成后只留在历史，撤销后回到今天', () async {
    await LocalProductCoreSchema.ensureReady();
    final db = await LocalDb().database;
    final now = DateTime.now();
    final yesterday = DateTime(now.year, now.month, now.day - 1, 12).toUtc();
    final stamp = yesterday.toIso8601String();
    final listId = await db.insert('lists', {
      'name': '任务',
      'created_at': stamp,
      'updated_at': stamp,
    });
    final repo = LocalTaskRepository();
    final task = await repo.create(listId: listId, title: '无日期任务');
    await db.update('tasks', {
      'is_completed': 1,
      'completed_at': stamp,
    }, where: 'id = ?', whereArgs: [task.id]);
    expect(await repo.getTodayTasks(), isEmpty);
    expect((await repo.getCompleted()).single.id, task.id);
    await repo.setTaskCompletion(
      task.id,
      completed: false,
      expectedCompleted: true,
      expectedCompletedAt: yesterday,
    );
    expect((await repo.getTodayTasks()).single.id, task.id);
  });

  test('X03 Local 完成/撤销遵守原状态及 completed_at 条件', () async {
    await LocalProductCoreSchema.ensureReady();
    final db = await LocalDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final listId = await db.insert('lists', {
      'name': '任务',
      'created_at': now,
      'updated_at': now,
    });
    final repo = LocalTaskRepository();
    final created = await repo.create(
      listId: listId,
      title: 'CAS 完成任务',
    );
    final first = await repo.setTaskCompletion(
      created.id,
      completed: true,
      expectedCompleted: false,
    );
    expect(first.isCompleted, isTrue);
    expect(first.completedAt, isNotNull);
    expect((await repo.getTodayTasks()).single.isCompleted, isTrue);
    await expectLater(
      repo.setTaskCompletion(
        created.id,
        completed: true,
        expectedCompleted: false,
      ),
      throwsStateError,
    );
    final undone = await repo.setTaskCompletion(
      created.id,
      completed: false,
      expectedCompleted: true,
      expectedCompletedAt: first.completedAt,
    );
    expect(undone.isCompleted, isFalse);
    expect(undone.completedAt, isNull);
    await expectLater(
      repo.setTaskCompletion(
        created.id,
        completed: false,
        expectedCompleted: true,
        expectedCompletedAt: first.completedAt,
      ),
      throwsStateError,
    );
    final next = await repo.setTaskCompletion(
      created.id,
      completed: true,
      expectedCompleted: false,
    );
    expect(next.isCompleted, isTrue);
    // The previous undo cannot apply to a new completion cycle even
    // if the two status values are both "completed".
    if (next.completedAt != null &&
        !next.completedAt!.isAtSameMomentAs(first.completedAt!)) {
      await expectLater(
        repo.setTaskCompletion(
          created.id,
          completed: false,
          expectedCompleted: true,
          expectedCompletedAt: first.completedAt,
        ),
        throwsStateError,
      );
    }
  });

  test('已取消任务保留身份、退出待办并支持恢复', () async {
    await LocalProductCoreSchema.ensureReady();
    final db = await LocalDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final listId = await db.insert('lists', {
      'name': '任务',
      'created_at': now,
      'updated_at': now,
    });
    final repo = LocalTaskRepository();
    final task = await repo.create(listId: listId, title: '可取消任务');
    final cancelled = await repo.setCancellation(task);
    expect(cancelled.id, task.id);
    expect(cancelled.isCancelled, isTrue);
    expect(cancelled.isCompleted, isFalse);
    expect(cancelled.completedAt, isNull);
    expect(await repo.getTodayTasks(), isEmpty);
    expect(await repo.getAllActive(), isEmpty);
    expect((await repo.getAll()).single.id, task.id);
    await expectLater(repo.complete(task.id), throwsStateError);
    final restored = await repo.setCancellation(cancelled);
    expect(restored.id, task.id);
    expect(restored.isPending, isTrue);
    expect((await repo.getTodayTasks()).single.id, task.id);
    await expectLater(repo.setCancellation(task), throwsStateError);
  });
}
