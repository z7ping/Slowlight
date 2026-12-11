import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:slowlight/db/cloud_cache_db.dart';
import 'package:slowlight/db/local_db.dart';
import 'package:slowlight/repositories/cloud_cache_repository.dart';
import 'package:slowlight/models/habit_timezone_policy.dart';
import 'package:slowlight/services/cloud_task_completion_cache.dart';
import 'package:slowlight/services/data_mode_manager.dart';
import 'package:slowlight/services/sync_service.dart';

import '../helpers/isolated_test_db.dart';

void main() {
  late String localDbPath;
  late String cloudDbPath;

  const userId = 42;
  final userJson = jsonEncode({
    'id': userId,
    'username': 'cloud_test',
    'email': 'cloud@example.com',
    'nickname': 'Cloud Test',
    'avatar': null,
    'created_at': '2026-08-21T00:00:00.000Z',
  });

  setUpAll(() async {
    final root = await useIsolatedTestDb('cloud_cache_repository');
    localDbPath = p.join(root, 'slowlight_offline.db');
    cloudDbPath = p.join(root, 'slowlight_cloud_cache_user_$userId.db');
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({'user_data': userJson});
    await CloudCacheDb().close();
    await LocalDb().close();
    await databaseFactory.deleteDatabase(localDbPath);
    await databaseFactory.deleteDatabase(cloudDbPath);
    await DataModeManager().setCloud();
  });

  tearDown(() async {
    SyncService().dispose2();
    await CloudCacheDb().close();
    await LocalDb().close();
    await databaseFactory.deleteDatabase(localDbPath);
    await databaseFactory.deleteDatabase(cloudDbPath);
  });

  test('离线入队失败时清单创建和删除均回滚', () async {
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.insert('lists', {
      'server_id': 501, 'name': '原清单',
      'created_at': now, 'updated_at': now,
    });
    await db.execute("""
      CREATE TRIGGER reject_queue_insert BEFORE INSERT ON sync_queue
      BEGIN SELECT RAISE(ABORT, 'test queue failure'); END
    """);
    final repo = CloudCacheRepository();
    await expectLater(repo.createList(name: '新清单'), throwsA(isA<DatabaseException>()));
    await expectLater(repo.deleteList(501), throwsA(isA<DatabaseException>()));
    final rows = await db.query('lists');
    expect(rows, hasLength(1));
    expect(rows.single['deleted_at'], isNull);
    expect(await db.query('sync_queue'), isEmpty);
  });

  test('任务标签关联失败回滚任务字段、原标签和队列', () async {
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final listId = await db.insert('lists', {
      'server_id': 501, 'name': '清单', 'created_at': now, 'updated_at': now,
    });
    final taskId = await db.insert('tasks', {
      'server_id': 901, 'list_id': listId, 'title': '原任务',
      'created_at': now, 'updated_at': now,
    });
    final tagId = await db.insert('tags', {
      'server_id': 701, 'name': '原标签',
      'created_at': now, 'updated_at': now,
    });
    await db.insert('task_tags', {'task_id': taskId, 'tag_id': tagId});
    final repo = CloudCacheRepository();
    await expectLater(repo.updateTask(
      taskId: 901, listId: 501, title: '新标题', tagIds: [999999],
    ), throwsStateError);
    expect((await db.query('tasks')).single['title'], '原任务');
    expect((await db.query('task_tags')).single['tag_id'], tagId);
    expect(await db.query('sync_queue'), isEmpty);
  });

  test('事务中切换账号时原账号的记录与队列一起回滚', () async {
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    await expectLater(
      SyncService().writeCache<void>((txn, deviceId) async {
        final id = await txn.insert('lists', {
          'name': '不应提交', 'created_at': now, 'updated_at': now,
        });
        await SyncService().enqueueInTransaction(txn, deviceId: deviceId,
            entityType: 'lists', entityLocalId: id, operation: 'create');
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('user_data', jsonEncode({
          'id': userId + 1, 'username': 'other',
          'email': 'other@example.com', 'created_at': now,
        }));
      }), throwsStateError,
    );
    expect(await db.query('lists'), isEmpty);
    expect(await db.query('sync_queue'), isEmpty);
  });

  test('撤销已同步打卡时墓碑和删除队列一起落盘且不再显示日志', () async {
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final habitId = await db.insert('habits', {
      'server_id': 501, 'name': '阅读', 'created_at': now, 'updated_at': now,
    });
    await db.insert('habit_logs', {
      'server_id': 601, 'habit_id': habitId,
      'date': '2026-08-21', 'created_at': now,
    });
    final repo = CloudCacheRepository();
    await repo.deleteHabitLog(501, 601);
    expect((await db.query('habit_logs')).single['sync_status'], 'pending_delete');
    final queued = (await db.query('sync_queue')).single;
    expect(queued['entity_server_id'], 601);
    expect(queued['operation'], 'delete');
    expect((await repo.getHabitLogs(501))['logs'], isEmpty);
  });

  test('已同步 Cloud row 对 UI 暴露 server id 而不是 cache local id', () async {
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final listLocalId = await db.insert('lists', {
      'server_id': 501,
      'name': 'Remote List',
      'created_at': now,
      'updated_at': now,
    });
    await db.insert('tasks', {
      'server_id': 901,
      'list_id': listLocalId,
      'title': 'Remote Task',
      'created_at': now,
      'updated_at': now,
    });

    final task = (await CloudCacheRepository().getAllTasks()).single;
    expect(task.id, 901);
    expect(task.listId, 501);
    expect(task.list?.id, 501);
  });

  test('Cloud Today 包含今日、无日期、逾期未完成，并排除逾期已完成', () async {
    final db = await CloudCacheDb().database;
    final now = DateTime.now();
    final nowUtc = now.toUtc().toIso8601String();
    String dateKey(DateTime value) =>
        '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
    final today = dateKey(now);
    final yesterday = dateKey(now.subtract(const Duration(days: 1)));
    final listLocalId = await db.insert('lists', {
      'server_id': 501,
      'name': 'Remote List',
      'created_at': nowUtc,
      'updated_at': nowUtc,
    });

    Future<void> insertTask({
      required int serverId,
      required String title,
      String? dueDate,
      bool completed = false,
      DateTime? completedAt,
    }) async {
      await db.insert('tasks', {
        'server_id': serverId,
        'list_id': listLocalId,
        'title': title,
        'due_date': dueDate,
        'is_completed': completed ? 1 : 0,
        'completed_at': completedAt?.toUtc().toIso8601String(),
        'created_at': nowUtc,
        'updated_at': nowUtc,
      });
    }

    await insertTask(serverId: 901, title: 'Due today', dueDate: today);
    await insertTask(serverId: 902, title: 'No due date');
    await insertTask(serverId: 903, title: 'Overdue open', dueDate: yesterday);
    await insertTask(
      serverId: 904,
      title: 'Overdue completed',
      dueDate: yesterday,
      completed: true,
    );

    final start = DateTime(now.year, now.month, now.day);
    final end = DateTime(now.year, now.month, now.day + 1);
    const tick = Duration(microseconds: 1);
    for (final (id, at) in [
      (905, start.subtract(tick)),
      (906, start),
      (907, end.subtract(tick)),
      (908, end),
      (909, null),
    ]) {
      await insertTask(
        serverId: id,
        title: '无日期 $id',
        completed: true,
        completedAt: at,
      );
    }
    final tasks = await CloudCacheRepository().getTodayTasks();
    expect(tasks.map((task) => task.id), unorderedEquals([901, 902, 903, 906, 907]));
    expect(tasks.skip(3).every((task) => task.isCompleted), isTrue);
  });

  test('P05 云缓存读取服务端目标历史，断网拒绝改写目标', () async {
    final db = await CloudCacheDb().database;
    final columns = await db.rawQuery('PRAGMA table_info(habits)');
    expect(columns.map((row) => row['name']), contains('goal_history'));
    final now = DateTime.now().toUtc().toIso8601String();
    await db.insert('habits', {
      'server_id': 701, 'name': '周期目标', 'goal_period': 'week',
      'goal_value': 3, 'goal_metric': 'events',
      'goal_history': jsonEncode([
        {
          'id': 4, 'habit_id': 701, 'revision': 1,
          'goal_period': 'week', 'goal_metric': 'events', 'goal_value': 3,
          'record_type': 'check', 'schedule_rule': '{}',
          'effective_at': now,
        },
      ]),
      'created_at': now, 'updated_at': now,
    });
    final loaded = (await CloudCacheRepository().getHabits()).single;
    expect((loaded['goal_history'] as List), hasLength(1));
    await expectLater(
      CloudCacheRepository().updateHabit(701, {'goal_value': 5}),
      throwsA(isA<HabitGoalVersionRequiresOnline>()),
    );
    final rows = await db.query('habits', where: 'server_id = ?',
        whereArgs: [701]);
    expect(rows.single['goal_value'], 3);
  });

  test('HabitLog 对外暴露 server id 及公开 Habit/Task 外键', () async {
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final listLocalId = await db.insert('lists', {
      'server_id': 501,
      'name': 'Remote List',
      'created_at': now,
      'updated_at': now,
    });
    final taskLocalId = await db.insert('tasks', {
      'server_id': 901,
      'list_id': listLocalId,
      'title': 'Generated Task',
      'created_at': now,
      'updated_at': now,
    });
    final habitLocalId = await db.insert('habits', {
      'server_id': 701,
      'name': 'Remote Habit',
      'created_at': now,
      'updated_at': now,
    });
    await db.insert('habit_logs', {
      'server_id': 801,
      'habit_id': habitLocalId,
      'task_id': taskLocalId,
      'date': '2026-08-21',
      'created_at': now,
    });

    final logs = await CloudCacheRepository().getHabitLogs(701);
    final log = (logs['logs'] as List<dynamic>).single as Map<String, dynamic>;
    expect(log['id'], 801);
    expect(log['habit_id'], 701);
    expect(log['task_id'], 901);
  });

  test('离线新建 Task 使用负临时 id 并只进入 Cloud sync_queue', () async {
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.insert('lists', {
      'server_id': 501,
      'name': 'Remote List',
      'created_at': now,
      'updated_at': now,
    });

    final task = await CloudCacheRepository().createTask(
      listId: 501,
      title: 'Offline Task',
    );

    expect(task.id, lessThan(0));
    expect(task.listId, 501);

    final queue = await db.query('sync_queue');
    expect(queue, hasLength(1));
    expect(queue.single['entity_type'], 'tasks');
    expect(queue.single['operation'], 'create');

    final localDb = await LocalDb().database;
    expect(await localDb.query('tasks'), isEmpty);
  });

  test('离线更新可使用负临时 id 定位同一 cache row', () async {
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.insert('lists', {
      'server_id': 501,
      'name': 'Remote List',
      'created_at': now,
      'updated_at': now,
    });

    final repo = CloudCacheRepository();
    final created = await repo.createTask(listId: 501, title: 'Before');
    final updated = await repo.updateTask(
      taskId: created.id,
      listId: 501,
      title: 'After',
    );

    expect(updated.id, created.id);
    expect(updated.title, 'After');
    final queue = await db.query('sync_queue');
    expect(queue, hasLength(1));
    expect(queue.single['operation'], 'create');
  });

  test('server-backed Task 离线完成只保存 completion intent', () async {
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final listLocalId = await db.insert('lists', {
      'server_id': 501,
      'name': 'Remote List',
      'created_at': now,
      'updated_at': now,
    });
    await db.insert('tasks', {
      'server_id': 901,
      'list_id': listLocalId,
      'title': 'Remote Task',
      'created_at': now,
      'updated_at': now,
    });

    final completion = CloudTaskCompletionCache();
    final completed = await completion.toggle(901);
    expect(completed.isCompleted, isTrue);

    final queue = await db.query('sync_queue');
    expect(queue, isEmpty);

    var intents = await db.query('sync_intents');
    expect(intents, hasLength(1));
    expect(intents.single['intent'], 'completion');
    expect(intents.single['value'], '1');

    final reopened = await completion.toggle(901);
    expect(reopened.isCompleted, isFalse);
    intents = await db.query('sync_intents');
    expect(intents, hasLength(1));
    expect(intents.single['value'], '0');
    expect(await db.query('sync_queue'), isEmpty);
  });

  test('离线新建 Task 再完成仍保留 create queue，并单独记录完成意图', () async {
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.insert('lists', {
      'server_id': 501,
      'name': 'Remote List',
      'created_at': now,
      'updated_at': now,
    });

    final created = await CloudCacheRepository().createTask(
      listId: 501,
      title: 'Offline Task',
    );
    final completed = await CloudTaskCompletionCache().toggle(created.id);

    expect(completed.id, created.id);
    expect(completed.isCompleted, isTrue);
    final queue = await db.query('sync_queue');
    expect(queue, hasLength(1));
    expect(queue.single['operation'], 'create');
    final intents = await db.query('sync_intents');
    expect(intents, hasLength(1));
    expect(intents.single['value'], '1');
  });
  test('P14 云端离线批量删除有任务的清单必须阻止，无写入副作用', () async {
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.insert('lists', {
      'server_id': 501,
      'name': '待删除',
      'created_at': now,
      'updated_at': now,
    });
    final repo = CloudCacheRepository();
    final task = await repo.createTask(listId: 501, title: '未同步任务');
    await CloudTaskCompletionCache().toggle(task.id);
    expect(await db.query('sync_queue'), hasLength(1));
    expect(await db.query('sync_intents'), hasLength(1));

    await expectLater(
        repo.deleteList(501, deleteTasks: true), throwsStateError);
    expect(await repo.getLists(), hasLength(1));
    expect(await repo.getAllTasks(), hasLength(1));
    expect((await db.query('tasks')).single['deleted_at'], isNull);
    expect(await db.query('sync_intents'), hasLength(1));
    final queue = await db.query('sync_queue');
    expect(queue, hasLength(1));
    expect(queue.single['entity_type'], 'tasks');
    expect(queue.single['operation'], 'create');
  });

  test('P14 离线空清单可登记普通删除，队列不允许自动级联', () async {
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.insert('lists', {
      'server_id': 501, 'name': '空清单',
      'created_at': now, 'updated_at': now,
    });
    await CloudCacheRepository().deleteList(501);
    expect(await CloudCacheRepository().getLists(), isEmpty);
    final queue = await db.query('sync_queue');
    expect(queue, hasLength(1));
    expect(queue.single['entity_type'], 'lists');
    expect(queue.single['operation'], 'delete');
  });

  test('P14 缓存不允许删除默认收集箱', () async {
    final db = await CloudCacheDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.insert('lists', {
      'server_id': 502, 'is_inbox': 1, 'name': '收集箱',
      'created_at': now, 'updated_at': now,
    });
    await expectLater(CloudCacheRepository().deleteList(502),
        throwsStateError);
    expect((await CloudCacheRepository().getLists()).single.isInbox, isTrue);
    expect(await db.query('sync_queue'), isEmpty);
  });

}
