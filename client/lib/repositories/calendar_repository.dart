import 'package:intl/intl.dart';

import '../models/calendar_record.dart';
import '../models/actual_rest.dart';
import '../services/reminder_local.dart';
import '../services/cloud_rest_history.dart';
import '../services/data_mode_manager.dart';
import '../models/habit.dart';
import '../models/reflection_entry.dart';
import '../models/record_draft.dart';
import 'record_repository.dart';
import '../models/task.dart';
import '../services/api_service.dart';
import 'habit_repository.dart';
import 'reflection_repository.dart';
import 'session_repository.dart';

/// 聚合日历需要的计划与行为事实；单一来源失败时保留其他来源。
class CalendarRepository {
  final HabitRepository _habitRepository;
  final ReflectionRepository _reflectionRepository;
  final SessionRepository _sessionRepository;
  final Future<List<Task>> Function(int year, int month)? _taskLoader;
  final Future<List<Task>> Function()? _completedTaskLoader;
  final Future<RecordLookupResult> Function(String start, String end)? _recordLookup;
  final Future<ActualRestResult> Function(DateTime start, DateTime end)? _restLookup;

  CalendarRepository({
    HabitRepository? habitRepository,
    ReflectionRepository? reflectionRepository,
    SessionRepository? sessionRepository,
    Future<List<Task>> Function(int year, int month)? taskLoader,
    Future<List<Task>> Function()? completedTaskLoader,
    Future<RecordLookupResult> Function(String start, String end)? recordLookup,
    Future<ActualRestResult> Function(DateTime start, DateTime end)? restLookup,
  })  : _habitRepository = habitRepository ?? HabitRepository(),
        _reflectionRepository = reflectionRepository ?? ReflectionRepository(),
        _sessionRepository = sessionRepository ?? SessionRepository(),
        _taskLoader = taskLoader,
        _completedTaskLoader = completedTaskLoader,
        _recordLookup = recordLookup,
        _restLookup = restLookup;

  Future<CalendarMonthData> loadMonth(DateTime month) async {
    final normalized = DateTime(month.year, month.month, 1);
    final records = <CalendarRecord>[];
    final unavailable = <CalendarRecordType>{};

    await Future.wait([
      _appendTasks(normalized, records, unavailable),
      _appendHabits(normalized, records, unavailable),
      _appendFocus(normalized, records, unavailable),
      _appendReflections(normalized, records, unavailable),
      if (_recordLookup != null || RecordRepository.available)
        _appendRecords(normalized, records, unavailable),
      if (_restLookup != null || RecordRepository.available)
        _appendRests(normalized, records, unavailable),
    ]);
    records.sort((a, b) {
      final byDate = a.date.compareTo(b.date);
      if (byDate != 0) return byDate;
      if (a.kind != b.kind) return a.kind.index.compareTo(b.kind.index);
      return a.title.compareTo(b.title);
    });
    return CalendarMonthData(
      month: normalized,
      records: records,
      unavailableTypes: unavailable,
    );
  }

  Future<void> _appendTasks(
    DateTime month,
    List<CalendarRecord> target,
    Set<CalendarRecordType> unavailable,
  ) async {
    // Keep independent results until both reads settle. Response order
    // must not choose the displayed due date or completion fact.
    final plans = <int, Task>{};
    final completions = <int, Task>{};

    Future<void> loadPlans() async {
      try {
        final scheduled = await (_taskLoader?.call(month.year, month.month) ??
            ApiService.getTasksForMonth(month.year, month.month));
        for (final task in scheduled) {
          plans[task.id] = task;
        }
      } catch (_) {
        unavailable.add(CalendarRecordType.task);
      }
    }

    Future<void> loadCompletions() async {
      try {
        final completed = await (_completedTaskLoader?.call() ??
            ApiService.getCompletedTasks());
        for (final task in completed) {
          if (task.isCompleted) completions[task.id] = task;
        }
      } catch (_) {
        unavailable.add(CalendarRecordType.task);
      }
    }

    await Future.wait([
      loadPlans(),
      if (_taskLoader == null || _completedTaskLoader != null)
        loadCompletions(),
    ]);
    for (final id in {...plans.keys, ...completions.keys}) {
      final planned = plans[id];
      final completed = completions[id];
      // The scheduled endpoint owns the plan and the completed endpoint
      // owns the fact; preserve available evidence if either read fails.
      final plan = planned ?? completed!;
      final actual = completed ?? planned!;
      if (actual.isCancelled) continue;
      final due = plan.dueDate;
      final completedAt = actual.isCompleted ? actual.completedAt?.toLocal() : null;
      if (planned != null && completed != null &&
          (planned.isCompleted != completed.isCompleted ||
           planned.completedAt != completed.completedAt ||
           planned.dueDate != completed.dueDate)) {
        unavailable.add(CalendarRecordType.task);
      }
      if (actual.isCompleted && completedAt == null) {
        unavailable.add(CalendarRecordType.task);
      }
      final completionInMonth =
          completedAt != null && _inMonth(completedAt, month);
      if (due != null && _inMonth(due, month) &&
          !(completionInMonth && _sameCivilDay(due, completedAt!))) {
        target.add(_taskPlan(plan, due));
      }
      if (completionInMonth) {
        target.add(_taskActual(actual, completedAt!));
      }
    }
  }

  bool _sameCivilDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  CalendarRecord _taskPlan(Task task, DateTime due) => CalendarRecord(
        id: 'task-${task.id}-plan',
        type: CalendarRecordType.task,
        kind: CalendarRecordKind.plan,
        date: DateTime(due.year, due.month, due.day),
        title: task.title,
        timeLabel: task.dueTime ?? '',
        description: task.description ?? '',
        colorHex: task.list?.color ?? '',
        priority: task.priority,
        completed: false,
        task: task,
      );

  CalendarRecord _taskActual(Task task, DateTime completedAt) => CalendarRecord(
        id: 'task-${task.id}-actual',
        type: CalendarRecordType.task,
        kind: CalendarRecordKind.actual,
        date: DateTime(completedAt.year, completedAt.month, completedAt.day),
        title: task.title,
        timeLabel: '${DateFormat('HH:mm').format(completedAt)} 完成',
        description: task.description ?? '',
        colorHex: task.list?.color ?? '',
        priority: task.priority,
        completed: true,
        task: task,
      );

  Future<void> _appendHabits(
    DateTime month,
    List<CalendarRecord> target,
    Set<CalendarRecordType> unavailable,
  ) async {
    try {
      final habits = await _habitRepository.getAll();
      final monthKey = DateFormat('yyyy-MM').format(month);
      // One unavailable habit must not erase records from all the other
      // habits. Mark the category partial and keep every confirmed log.
      await Future.wait(habits.map((habit) async {
        try {
          final logs = await _habitRepository.logs(
            habit.id,
            month: monthKey,
          );
          for (final log in logs) {
            final date = DateTime.tryParse(log.date);
            if (date == null || !_inMonth(date, month)) continue;
            target.add(CalendarRecord(
              id: 'habit-${habit.id}-${log.id}-${log.date}',
              type: CalendarRecordType.habit,
              kind: CalendarRecordKind.actual,
              date: DateTime(date.year, date.month, date.day),
              title: '${habit.icon} ${habit.name}',
              // The scheduled clock is a plan, not when a check-in
              // actually occurred. Never present it as observed time.
              timeLabel: log.occurredAt != null
                  ? DateFormat('HH:mm').format(log.occurredAt!.toLocal())
                  : _periodLabel(log.period),
              description: log.note,
              colorHex: habit.color,
              durationMin: log.durationMin,
              amountLabel: log.countValue == null
                  ? ''
                  : '${log.countValue} ${habit.recordUnit}',
              completed: true,
            ));
          }
        } catch (_) {
          unavailable.add(CalendarRecordType.habit);
        }
      }));
    } catch (_) {
      unavailable.add(CalendarRecordType.habit);
    }
  }

  Future<void> _appendFocus(
    DateTime month,
    List<CalendarRecord> target,
    Set<CalendarRecordType> unavailable,
  ) async {
    try {
      final stats = await _sessionRepository.getSessionStats(period: 'all');
      final daily = stats['daily'];
      if (daily == null &&
          stats['total_work_seconds'] == 0 &&
          stats['work_count'] == 0) {
        return; // Confirmed no work sessions; Go omits empty daily.
      }
      if (daily is! List) {
        unavailable.add(CalendarRecordType.focus);
        return;
      }
      for (final raw in daily) {
        if (raw is! Map) {
          unavailable.add(CalendarRecordType.focus);
          continue;
        }
        final row = Map<String, dynamic>.from(raw);
        final date = DateTime.tryParse(row['date']?.toString() ?? '');
        final rawSeconds = row['work_seconds'];
        final rawCount = row['work_count'];
        if (date == null || rawSeconds is! num || rawCount is! num ||
            rawSeconds < 0 || rawCount < 0) {
          unavailable.add(CalendarRecordType.focus);
          continue;
        }
        final seconds = rawSeconds.toInt();
        final count = rawCount.toInt();
        if (seconds <= 0 || !_inMonth(date, month)) continue;
        target.add(CalendarRecord(
          id: 'focus-${DateFormat('yyyy-MM-dd').format(date)}',
          type: CalendarRecordType.focus,
          kind: CalendarRecordKind.actual,
          date: DateTime(date.year, date.month, date.day),
          title: count > 1 ? '深度专注 $count 次' : '深度专注',
          timeLabel: '实际记录',
          description: '来自专注计时的当日汇总。',
          colorHex: '#8B5CF6',
          durationMin: (seconds / 60).round(),
          completed: true,
        ));
      }
    } catch (_) {
      unavailable.add(CalendarRecordType.focus);
    }
  }

  Future<void> _appendReflections(
    DateTime month,
    List<CalendarRecord> target,
    Set<CalendarRecordType> unavailable,
  ) async {
    try {
      final result = await _reflectionRepository.month(month);
      if (!result.complete) {
        unavailable.add(CalendarRecordType.reflection);
      }
      for (final entry in result.entries) {
        final local = entry.createdAt.toLocal();
        if (!_inMonth(local, month)) continue;
        target.add(_reflectionRecord(entry, local));
      }
    } catch (_) {
      unavailable.add(CalendarRecordType.reflection);
    }
  }

  CalendarRecord _reflectionRecord(ReflectionEntry entry, DateTime local) {
    final firstLine = entry.content.split(RegExp(r'\r?\n')).first.trim();
    return CalendarRecord(
      id: 'reflection-${entry.id}',
      type: CalendarRecordType.reflection,
      kind: CalendarRecordKind.actual,
      date: DateTime(local.year, local.month, local.day),
      title: firstLine.isEmpty ? '一条回顾记录' : firstLine,
      timeLabel: DateFormat('HH:mm').format(local),
      description: entry.content,
      colorHex: '#F97316',
      dimensionLabel: entry.dimensionKey ?? '',
      completed: true,
    );
  }

  Future<void> _appendRecords(DateTime month, List<CalendarRecord> target,
      Set<CalendarRecordType> unavailable) async {
    CalendarRecordType type(RecordKind kind) => kind == RecordKind.output
        ? CalendarRecordType.output : CalendarRecordType.summary;
    try {
      final start = recordDay(month);
      final end = recordDay(DateTime(month.year, month.month + 1, 0));
      final result = await (_recordLookup?.call(start, end) ??
          (await RecordRepository.open()).lookup(startDay: start, endDay: end, limit: null));
      unavailable.addAll(result.incomplete.map(type));
      for (final row in result.rows) {
        final date = DateTime.parse(row.day);
        if (!_inMonth(date, month)) { unavailable.add(type(row.kind)); continue; }
        final instant = DateTime.tryParse(row.instant)?.toLocal();
        final knownTime = instant != null && _sameCivilDay(date, instant);
        target.add(CalendarRecord(
          id: '${row.kind.name}-${row.id}',
          type: type(row.kind),
          kind: CalendarRecordKind.actual,
          date: date,
          title: row.title,
          timeLabel: knownTime ? DateFormat('HH:mm').format(instant!) : '',
          description: [row.typeName, row.sourceName,
            if (row.syncStatus == 'pending') '待同步',
            if (row.syncStatus == 'conflict') '待核对',
          ].join(' · '),
          completed: true,
          localRecordId: row.id,
          recordScope: row.scope,
        ));
      }
    } catch (_) {
      unavailable.addAll([CalendarRecordType.output, CalendarRecordType.summary]);
    }
  }

  Future<void> _appendRests(DateTime month, List<CalendarRecord> target,
      Set<CalendarRecordType> unavailable) async {
    try {
      final end = DateTime(month.year, month.month + 1);
      final generation = DataModeManager().generation;
      final result = await (_restLookup?.call(month, end) ??
          (DataModeManager().isLocal ? ReminderLocal().actualRests(month, end) :
            CloudRestHistory.load(month, end)));
      if (_restLookup == null && DataModeManager().generation != generation) {
        unavailable.add(CalendarRecordType.rest);
        return;
      }
      if (!result.complete) unavailable.add(CalendarRecordType.rest);
      for (final row in result.rows) {
        if (!_inMonth(row.startedAt, month)) {
          unavailable.add(CalendarRecordType.rest);
          continue;
        }
        target.add(CalendarRecord(
          id: 'rest-${row.id}',
          type: CalendarRecordType.rest,
          kind: CalendarRecordKind.actual,
          date: DateTime(row.startedAt.year, row.startedAt.month, row.startedAt.day),
          title: '休息 ${row.durationLabel}',
          timeLabel: DateFormat('HH:mm').format(row.startedAt),
          description: '本机休息提醒 · ${DateFormat('MM-dd HH:mm:ss').format(row.startedAt)} 至 ${DateFormat('MM-dd HH:mm:ss').format(row.endedAt)}',
          durationSeconds: row.seconds,
          completed: true,
        ));
      }
    } catch (_) {
      unavailable.add(CalendarRecordType.rest);
    }
  }

  bool _inMonth(DateTime date, DateTime month) =>
      date.year == month.year && date.month == month.month;

  String _periodLabel(String period) => switch (period) {
        'morning' => '上午',
        'afternoon' => '下午',
        'evening' => '晚间',
        'night' => '夜间',
        _ => '',
      };
}
