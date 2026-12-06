import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/models/calendar_record.dart';
import 'package:slowlight/models/actual_rest.dart';
import 'package:slowlight/models/record_draft.dart';
import 'package:slowlight/repositories/record_repository.dart';
import 'package:slowlight/models/habit.dart';
import 'package:slowlight/models/habit_log.dart';
import 'package:slowlight/models/reflection_entry.dart';
import 'package:slowlight/models/task.dart';
import 'package:slowlight/repositories/calendar_repository.dart';
import 'package:slowlight/repositories/habit_repository.dart';
import 'package:slowlight/repositories/reflection_repository.dart';
import 'package:slowlight/repositories/session_repository.dart';

class _TwoHabits extends HabitRepository {
  @override
  Future<List<Habit>> getAll() async => [
    for (final id in [1, 2])
      Habit(
        id: id,
        userId: 1,
        name: id == 1 ? '阅读' : '运动',
        icon: '📚',
        color: '#1890ff',
        frequency: 'daily',
        checkedToday: false,
        createdAt: DateTime(2026, 8, 1),
      ),
  ];

  @override
  Future<List<HabitLog>> logs(int habitId, {String? month}) async {
    if (habitId == 2) throw StateError('运动日志暂时不可用');
    return [
      HabitLog(
        id: 101,
        habitId: 1,
        date: '2026-08-21',
        period: 'morning',
        durationMin: 20,
        note: '真实已读取',
        createdAt: DateTime(2026, 8, 21),
      ),
    ];
  }
}

class _NoReflections extends ReflectionRepository {
  @override
  Future<({List<ReflectionEntry> entries, bool complete})> month(
          DateTime month) async =>
      (entries: const <ReflectionEntry>[], complete: true);
}

class _NoHabits extends HabitRepository {
  @override
  Future<List<Habit>> getAll() async => const [];
}

class _SampleHabit extends HabitRepository {
  @override
  Future<List<Habit>> getAll() async => [
        Habit(
          id: 5, userId: 1, name: '阅读', specificTime: '08:00',
          durationMin: 45, recordUnit: '页',
          createdAt: DateTime(2026, 8, 1),
        ),
      ];

  @override
  Future<List<HabitLog>> logs(int habitId, {String? month}) async => [
        HabitLog(
          id: 6, habitId: habitId, date: '2026-08-21',
          period: 'morning', durationMin: 0,
          countValue: 2, occurredAt: DateTime(2026, 8, 21, 9, 35),
          note: '真实记录', createdAt: DateTime(2026, 8, 21, 10),
        ),
      ];
}

class _BadFocus extends SessionRepository {
  @override
  Future<Map<String, dynamic>> getSessionStats({String period = 'week'}) async =>
      {'total_work_seconds': 2700, 'work_count': 1};
}

class _MonthReflections extends ReflectionRepository {
  @override
  Future<({List<ReflectionEntry> entries, bool complete})> month(
          DateTime month) async => (
        complete: false,
        entries: [
          for (var id = 1; id <= 120; id++)
            ReflectionEntry(
              id: id, entryType: 'observation', content: '观察 #$id',
              createdAt: DateTime(2026, 8, 21, 14),
            ),
        ],
      );
}

class _NoSessions extends SessionRepository {
  @override
  Future<Map<String, dynamic>> getSessionStats({String period = 'week'}) async =>
      {'daily': <Map<String, dynamic>>[]};
}

void main() {
  test('actual rest calendar keeps second precision and start-day attribution', () async {
    final repo = CalendarRepository(
      habitRepository: _NoHabits(),
      reflectionRepository: _NoReflections(),
      sessionRepository: _NoSessions(),
      taskLoader: (_, __) async => <Task>[],
      restLookup: (start, end) async {
        expect(start, DateTime(2026, 8));
        expect(end, DateTime(2026, 9));
        return (rows: [
          ActualRest(id: 1, startedAt: DateTime(2026, 8, 31, 23, 59, 55),
            endedAt: DateTime(2026, 9, 1, 0, 0, 15), seconds: 20),
        ], complete: true);
      },
    );
    final month = await repo.loadMonth(DateTime(2026, 8));
    final record = month.records.singleWhere((r) => r.type == CalendarRecordType.rest);
    expect(record.date, DateTime(2026, 8, 31));
    expect(record.kind, CalendarRecordKind.actual);
    expect(record.timeLabel, '23:59');
    expect(record.durationLabel, '20 秒');
    expect(record.layoutMinutes, closeTo(1 / 3, .001));
    expect(record.title, '休息 20 秒');
  });

  test('rest source failure retains other actual facts', () async {
    final repo = CalendarRepository(
      habitRepository: _SampleHabit(),
      reflectionRepository: _NoReflections(),
      sessionRepository: _NoSessions(),
      taskLoader: (_, __) async => <Task>[],
      restLookup: (_, __) async => throw StateError('rest unavailable'),
    );
    final month = await repo.loadMonth(DateTime(2026, 8));
    expect(month.unavailableTypes, contains(CalendarRecordType.rest));
    expect(month.records.any((r) => r.type == CalendarRecordType.habit), isTrue);
  });

  test('P3.3 records appear on occurrence day or summary period start only', () async {
    final repository = CalendarRepository(
      habitRepository: _NoHabits(),
      reflectionRepository: _NoReflections(),
      sessionRepository: _NoSessions(),
      taskLoader: (_, __) async => <Task>[],
      recordLookup: (start, end) async {
        expect(start, '2026-08-01');
        expect(end, '2026-08-31');
        return (rows: <RecordListItem>[
          (kind: RecordKind.output, id: 7, scope: 'local', title: '成果',
            day: '2026-08-21', instant: '', typeName: '文章',
            sourceName: '', syncStatus: 'synced'),
          (kind: RecordKind.summary, id: 7, scope: 'local', title: '总结',
            day: '2026-08-21', instant: '2026-09-02T12:00:00Z',
            typeName: '月总结', sourceName: '', syncStatus: 'synced'),
        ], incomplete: <RecordKind>{});
      },
    );
    final month = await repository.loadMonth(DateTime(2026, 8));
    final records = month.records.where((r) => r.localRecordId == 7).toList();
    expect(records.length, 2);
    expect(records.map((r) => r.type).toSet(),
        {CalendarRecordType.output, CalendarRecordType.summary});
    expect(records.map((r) => r.id).toSet().length, 2);
    expect(records.every((r) => r.recordScope == 'local'), isTrue);
    expect(records.every((r) => r.date.day == 21), isTrue);
    expect(records.every((r) => r.kind == CalendarRecordKind.actual), isTrue);
    expect(records.every((r) => r.timeLabel.isEmpty), isTrue);
  });

  test('F-001 云端纯日期在月初跨 UTC 日界仍归属选中日及正确月份', () async {
    final task = Task.fromJson({
      'id': 275, 'list_id': 1, 'title': '月初计划',
      'priority': 'none', 'is_completed': false,
      'due_date': '2026-10-31T16:00:00Z',
      'created_at': '2026-10-31T12:00:00Z',
    });
    final repo = CalendarRepository(
      habitRepository: _NoHabits(),
      reflectionRepository: _NoReflections(),
      sessionRepository: _NoSessions(),
      taskLoader: (_, __) async => [task],
    );
    final november = await repo.loadMonth(DateTime(2026, 11));
    final plan = november.records.singleWhere((r) => r.id == 'task-275-plan');
    expect(plan.kind, CalendarRecordKind.plan);
    expect(plan.date, DateTime(2026, 11, 1));
    final october = await repo.loadMonth(DateTime(2026, 10));
    expect(october.records.where((r) => r.id == 'task-275-plan'), isEmpty);
  });

  test('P08 截止日期不当成真实完成日期；跨月和无截止完成仍可见', () async {
    final completed = [
      Task(
        id: 31, listId: 1, title: '先计划后完成',
        priority: 'high', dueDate: DateTime(2026, 8, 4),
        isCompleted: true, completedAt: DateTime(2026, 8, 7, 18, 20),
        createdAt: DateTime(2026, 7),
      ),
      Task(
        id: 32, listId: 1, title: '无截止但已完成',
        priority: 'none', isCompleted: true,
        completedAt: DateTime(2026, 8, 9, 7),
        createdAt: DateTime(2026, 8),
      ),
      Task(
        id: 33, listId: 1, title: '当天计划与完成',
        priority: 'none', dueDate: DateTime(2026, 8, 10),
        isCompleted: true, completedAt: DateTime(2026, 8, 10, 16),
        createdAt: DateTime(2026, 8),
      ),
    ];
    final repo = CalendarRepository(
      habitRepository: _NoHabits(), reflectionRepository: _NoReflections(),
      sessionRepository: _NoSessions(),
      taskLoader: (_, __) async => [completed[0], completed[2]],
      completedTaskLoader: () async => completed,
    );
    final data = await repo.loadMonth(DateTime(2026, 8));
    final tasks = data.records.where((r) => r.type == CalendarRecordType.task);
    expect(tasks, hasLength(4));
    final planned = tasks.singleWhere((r) => r.id == 'task-31-plan');
    expect(planned.kind, CalendarRecordKind.plan);
    expect(planned.date.day, 4);
    expect(planned.completed, false);
    final actual = tasks.singleWhere((r) => r.id == 'task-31-actual');
    expect(actual.kind, CalendarRecordKind.actual);
    expect(actual.date.day, 7);
    expect(actual.completed, true);
    expect(actual.timeLabel, '18:20 完成');
    expect(tasks.singleWhere((r) => r.id == 'task-32-actual').date.day, 9);
    expect(tasks.where((r) => r.id.startsWith('task-33-')),
        hasLength(1));
    expect(data.unavailableTypes, isEmpty);
  });

  test('日历计划与完成事实并行读取不受返回顺序影响', () async {
    final plan = Task(id: 91, listId: 1, title: '计划版本',
        priority: 'none', isCompleted: true,
        dueDate: DateTime(2026, 8, 4), completedAt: DateTime(2026, 8, 4),
        createdAt: DateTime(2026, 8, 1));
    final completed = Task(id: 91, listId: 1, title: '完成版本',
        priority: 'none', isCompleted: true,
        dueDate: DateTime(2026, 8, 3), completedAt: DateTime(2026, 8, 7, 18),
        createdAt: DateTime(2026, 8, 1));
    for (final planFirst in [true, false]) {
      final repo = CalendarRepository(
        habitRepository: _NoHabits(), reflectionRepository: _NoReflections(),
        sessionRepository: _NoSessions(),
        taskLoader: (_, __) async {
          if (!planFirst) await Future<void>.delayed(const Duration(milliseconds: 10));
          return [plan];
        },
        completedTaskLoader: () async {
          if (planFirst) await Future<void>.delayed(const Duration(milliseconds: 10));
          return [completed];
        },
      );
      final data = await repo.loadMonth(DateTime(2026, 8));
      final tasks = data.records.where((r) => r.type == CalendarRecordType.task);
      expect(tasks, hasLength(2));
      expect(tasks.singleWhere((r) => r.kind == CalendarRecordKind.plan).date.day, 4);
      expect(tasks.singleWhere((r) => r.kind == CalendarRecordKind.actual).date.day, 7);
      expect(data.unavailableTypes, contains(CalendarRecordType.task));
      expect(data.reasonsFor(CalendarRecordType.task),
          contains(CalendarUnavailableReason.inconsistent));
      expect(data.reasonsFor(CalendarRecordType.task),
          isNot(contains(CalendarUnavailableReason.readFailed)));
    }
  });

  test('P08 习惯事实不借用计划时刻、目标时长或数量', () async {
    final repo = CalendarRepository(
      habitRepository: _SampleHabit(),
      reflectionRepository: _NoReflections(),
      sessionRepository: _NoSessions(),
      taskLoader: (_, __) async => [],
    );
    final data = await repo.loadMonth(DateTime(2026, 8));
    final record = data.records.single;
    expect(record.type, CalendarRecordType.habit);
    expect(record.timeLabel, '09:35');
    expect(record.durationMin, 0);
    expect(record.amountLabel, '2 页');
    expect(record.description, '真实记录');
  });

  test('P08 专注汇总缺日记录不能当作确认无活动', () async {
    final repo = CalendarRepository(
      habitRepository: _NoHabits(), reflectionRepository: _NoReflections(),
      sessionRepository: _BadFocus(),
      taskLoader: (_, __) async => [],
    );
    final data = await repo.loadMonth(DateTime(2026, 8));
    expect(data.unavailableTypes, contains(CalendarRecordType.focus));
    expect(data.unavailableTypes, isNot(contains(CalendarRecordType.task)));
  });

  test('P08 观察缓存有 120 条时保留事实并标记未完整', () async {
    final repo = CalendarRepository(
      habitRepository: _NoHabits(),
      reflectionRepository: _MonthReflections(),
      sessionRepository: _NoSessions(),
      taskLoader: (_, __) async => [],
    );
    final data = await repo.loadMonth(DateTime(2026, 8));
    expect(data.records.where(
        (r) => r.type == CalendarRecordType.reflection), hasLength(120));
    expect(data.unavailableTypes, contains(CalendarRecordType.reflection));
  });


  test('P08 某一习惯的月日志失败不清空其他已确认日历记录', () async {
    final repository = CalendarRepository(
      habitRepository: _TwoHabits(),
      reflectionRepository: _NoReflections(),
      sessionRepository: _NoSessions(),
      taskLoader: (year, month) async => <Task>[],
    );
    final month = await repository.loadMonth(DateTime(2026, 8));
    final habitRecords = month.records.where(
      (record) => record.type == CalendarRecordType.habit,
    );
    expect(habitRecords, hasLength(1));
    expect(habitRecords.single.title, '📚 阅读');
    expect(habitRecords.single.description, '真实已读取');
    expect(month.unavailableTypes, contains(CalendarRecordType.habit));
    expect(month.unavailableTypes, isNot(contains(CalendarRecordType.task)));
  });

  test('任务读取失败记为 readFailed，诊断只记异常类型且保留其他来源', () async {
    final diagnostics = <String>[];
    final repo = CalendarRepository(
      habitRepository: _SampleHabit(),
      reflectionRepository: _NoReflections(),
      sessionRepository: _NoSessions(),
      taskLoader: (_, __) async => throw StateError('getTasksForMonth 失败'),
      completedTaskLoader: () async => throw StateError('getCompletedTasks 失败'),
      onDiagnostic: (type, reason, detail) =>
          diagnostics.add('${type.name}.${reason.name}:$detail'),
    );
    final data = await repo.loadMonth(DateTime(2026, 8));
    expect(data.unavailableTypes, contains(CalendarRecordType.task));
    expect(data.reasonsFor(CalendarRecordType.task),
        contains(CalendarUnavailableReason.readFailed));
    expect(data.reasonsFor(CalendarRecordType.task),
        isNot(contains(CalendarUnavailableReason.inconsistent)));
    expect(data.records.where((r) => r.type == CalendarRecordType.habit),
        isNotEmpty);
    expect(diagnostics, hasLength(2));
    expect(diagnostics.every((entry) => entry.contains('StateError')), isTrue);
    expect(diagnostics.join('\n'), isNot(contains('getTasksForMonth')));
    expect(diagnostics.join('\n'), isNot(contains('getCompletedTasks')));
  });

  test('已完成但缺完成时间的历史任务不再误标为数据不一致', () async {
    // 服务端允许迁移的历史任务只有 is_completed 而无 completed_at；这是合法的
    // 「完成时间未知」，不是两次读取结果矛盾。日历无法定位其完成事实，跳过即可，
    // 不能把整个任务类别标为不可用（否则每个月都常驻提示且重试无效）。
    final diagnostics = <String>[];
    final task = Task(
      id: 77, listId: 1, title: '缺时间', priority: 'none',
      isCompleted: true, dueDate: DateTime(2026, 8, 10),
      createdAt: DateTime(2026, 8, 1),
    );
    final repo = CalendarRepository(
      habitRepository: _NoHabits(),
      reflectionRepository: _NoReflections(),
      sessionRepository: _NoSessions(),
      taskLoader: (_, __) async => [task],
      completedTaskLoader: () async => [task],
      onDiagnostic: (type, reason, detail) => diagnostics.add(detail),
    );
    final data = await repo.loadMonth(DateTime(2026, 8));
    expect(data.unavailableTypes, isNot(contains(CalendarRecordType.task)));
    expect(data.reasonsFor(CalendarRecordType.task), isEmpty);
    expect(diagnostics, isEmpty);
    // 计划记录仍可显示；完成时间未知只影响无法定位的完成事实。
    expect(
      data.records.where((r) =>
          r.type == CalendarRecordType.task &&
          r.kind == CalendarRecordKind.plan),
      hasLength(1),
    );
    expect(
      data.records.where((r) =>
          r.type == CalendarRecordType.task &&
          r.kind == CalendarRecordKind.actual),
      isEmpty,
    );
  });

  test('全量已完成列表中的往月历史任务不污染当月', () async {
    final legacy = Task(
      id: 90, listId: 1, title: '去年迁移任务', priority: 'none',
      isCompleted: true, dueDate: DateTime(2025, 3, 4),
      createdAt: DateTime(2025, 3, 1),
    );
    final thisMonth = Task(
      id: 91, listId: 1, title: '本月完成', priority: 'none',
      isCompleted: true, dueDate: DateTime(2026, 8, 9),
      completedAt: DateTime(2026, 8, 11, 18),
      createdAt: DateTime(2026, 8, 1),
    );
    final repo = CalendarRepository(
      habitRepository: _NoHabits(),
      reflectionRepository: _NoReflections(),
      sessionRepository: _NoSessions(),
      // getTasksForMonth 只返回当月排期；getCompletedTasks 是全量。
      taskLoader: (_, __) async => [thisMonth],
      completedTaskLoader: () async => [legacy, thisMonth],
    );
    final data = await repo.loadMonth(DateTime(2026, 8));
    expect(data.unavailableTypes, isNot(contains(CalendarRecordType.task)));
    final tasks = data.records.where((r) => r.type == CalendarRecordType.task);
    expect(tasks, hasLength(2));
    expect(tasks.where((r) => r.kind == CalendarRecordKind.actual).single.title,
        '本月完成');
  });
}
