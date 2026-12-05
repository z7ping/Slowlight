import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:slowlight/db/local_db.dart';
import 'package:slowlight/services/reminder_local.dart';

import '../helpers/isolated_test_db.dart';

void main() {
  late ReminderLocal reminderLocal;
  late String dbPath;

  setUpAll(() async {
    dbPath = p.join(
      await useIsolatedTestDb('reminder_local_stats'),
      'slowlight_offline.db',
    );
  });

  setUp(() async {
    await LocalDb().close();
    await deleteDatabase(dbPath);
    reminderLocal = ReminderLocal();
  });

  tearDown(() async {
    await LocalDb().close();
  });

  Future<void> insertReminderSession({
    required String type,
    required int durationSeconds,
    bool skipped = false,
  }) async {
    final db = await LocalDb().database;
    final now = DateTime.now();
    // 测试统计按 started_at 的本地日历日期归属。固定在当天中午附近，
    // 避免 CI 恰好在午夜后运行时，“向前减 30 分钟”跨到前一天。
    final startedAt = DateTime(now.year, now.month, now.day, 12);
    final endedAt = startedAt.add(Duration(seconds: durationSeconds));
    await db.insert('reminder_sessions', {
      'type': type,
      'started_at': startedAt.toIso8601String(),
      'ended_at': endedAt.toIso8601String(),
      'duration_seconds': durationSeconds,
      'skipped': skipped ? 1 : 0,
      'synced': 0,
      'created_at': startedAt.toIso8601String(),
    });
  }

  test('actual rest facts exclude plans, skips, work, zero duration and incomplete sessions', () async {
    final db = await LocalDb().database;
    final day = DateTime(2026, 8, 21);
    final next = DateTime(2026, 8, 22);
    Future<void> add(DateTime start, int seconds, {String type = 'rest',
        bool skipped = false, bool active = false, bool corrupt = false}) async {
      await db.insert('reminder_sessions', {
        'type': type, 'started_at': start.toIso8601String(),
        'ended_at': active ? null : corrupt ? 'invalid' :
            start.add(Duration(seconds: seconds)).toIso8601String(),
        'duration_seconds': seconds, 'skipped': skipped ? 1 : 0,
        'synced': 0, 'created_at': start.toIso8601String(),
      });
    }
    await add(day.add(const Duration(hours: 8)), 20);
    await add(next.subtract(const Duration(seconds: 10)), 75);
    await add(day, 60, type: 'work');
    await add(day, 30, skipped: true);
    await add(day, 0);
    await add(day, 60, active: true);
    await add(next, 60);
    await add(day, 60, corrupt: true);
    final result = await reminderLocal.actualRests(day, next);
    expect(result.complete, isFalse);
    expect(result.rows.map((r) => r.seconds), [75, 20]);
    expect(result.rows.first.durationLabel, '1 分钟 15 秒');
    expect(result.rows.last.durationLabel, '20 秒');
    final following = await reminderLocal.actualRests(next, DateTime(2026, 8, 23));
    expect(following.complete, isTrue);
    expect(following.rows.single.seconds, 60);
  });

  test('actual-rest refresh revision changes only after a completed rest write', () async {
    final db = await LocalDb().database;
    final before = reminderLocal.actualRestRevision.value;
    Future<void> start() async {
      final started = DateTime.now().subtract(const Duration(seconds: 10));
      await db.insert('reminder_sessions', {
        'type': 'rest', 'started_at': started.toIso8601String(),
        'created_at': started.toIso8601String(), 'synced': 0,
      });
    }
    await start();
    await reminderLocal.skipRest();
    await start();
    await reminderLocal.cancelActiveRest();
    expect(reminderLocal.actualRestRevision.value, before);
    await start();
    await reminderLocal.endRest();
    await reminderLocal.endRest();
    expect(reminderLocal.actualRestRevision.value, before + 1);
  });

  test('新安装的提醒模式默认全屏，已有窗口偏好仍可保留', () async {
    final db = await LocalDb().database;
    final columns = await db.rawQuery('PRAGMA table_info(reminder_config)');
    final modeColumn = columns.firstWhere((row) => row['name'] == 'lock_screen_mode');
    expect(modeColumn['dflt_value'], "'fullscreen'");

    await reminderLocal.saveConfig(
      workMinutes: 25,
      microRestSeconds: 20,
      longRestMinutes: 5,
      microRestsBeforeLong: 2,
      lockScreenMode: 'window',
    );
    final saved = await reminderLocal.getConfig();
    expect(saved?['lock_screen_mode'], 'window');
  });

  test('今日统计只把实际完成的休息计入休息时长和完成轮次', () async {
    await insertReminderSession(type: 'work', durationSeconds: 1800);
    await insertReminderSession(type: 'rest', durationSeconds: 60);
    await insertReminderSession(type: 'rest', durationSeconds: 20, skipped: true);

    final stats = await reminderLocal.getTodayStats();

    expect(stats['total_work_seconds'], 1800);
    expect(stats['total_break_seconds'], 60);
    expect(stats['work_count'], 1);
    expect(stats['skip_count'], 1);
  });

  test('取消当前休息不会留下会被今日统计计算的休息记录', () async {
    await reminderLocal.startRest();

    await reminderLocal.cancelActiveRest();

    final stats = await reminderLocal.getTodayStats();
    expect(stats['total_break_seconds'], 0);
    expect(stats['work_count'], 0);
    expect(stats['skip_count'], 0);
  });
  test('P16 系统挂起后工作只计算最后一次确认的时间，不把睡眠计入统计', () async {
    final db = await LocalDb().database;
    final now = DateTime.now();
    final started = DateTime(now.year, now.month, now.day, 12);
    final observed = started.add(const Duration(minutes: 4));
    final rowId = await db.insert('reminder_sessions', {
      'type': 'work',
      'started_at': started.toIso8601String(),
      'synced': 0,
      'created_at': started.toIso8601String(),
    });

    await reminderLocal.endWork(lastObservedAt: observed);

    final rows = await db.query('reminder_sessions',
        where: 'id = ?', whereArgs: [rowId]);
    expect(rows.single['ended_at'], observed.toIso8601String());
    expect(rows.single['duration_seconds'], 240);
    final stats = await reminderLocal.getTodayStats();
    expect(stats['total_work_seconds'], 240);
  });

  test('P16 如果本地开始写入迟到，工作截止时间不会早于开始时间', () async {
    final db = await LocalDb().database;
    final started = DateTime.now();
    final rowId = await db.insert('reminder_sessions', {
      'type': 'work',
      'started_at': started.toIso8601String(),
      'synced': 0,
      'created_at': started.toIso8601String(),
    });
    await reminderLocal.endWork(
      lastObservedAt: started.subtract(const Duration(minutes: 2)),
    );
    final rows = await db.query('reminder_sessions',
        where: 'id = ?', whereArgs: [rowId]);
    expect(rows.single['duration_seconds'], 0);
    expect(rows.single['ended_at'], started.toIso8601String());
  });

}
