import '../models/list_page.dart';
import '../models/habit.dart';
import '../models/habit_log.dart';
import 'local_habit_repository.dart';
import '../utils/habit_record_key.dart';
import '../services/cloud_api_service.dart';
import '../services/api_service.dart';
import '../services/data_mode_manager.dart';
import '../services/data_change_events.dart';
import '../services/data_source.dart';
import '../services/local_api_service.dart';

/// Habit 的统一数据边界。
///
/// 数据源内部仍可使用 JSON/SQLite row，但 UI 与领域层从这里开始使用强类型
/// Habit / HabitLog。
class HabitRepository {
  final ApiDataSource? _fixedDataSource;

  HabitRepository({ApiDataSource? dataSource}) : _fixedDataSource = dataSource;

  ApiDataSource get _dataSource => _fixedDataSource ??
      (DataModeManager().isLocal ? LocalApiService() : CloudApiService());

  Future<Map<String,dynamic>> getOccurrences(int habitId, {String? date}) =>
      DataModeManager().isLocal
          ? LocalHabitRepository().getOccurrences(habitId, date: date)
          : ApiService.getHabitOccurrences(habitId, date: date);

  Future<Map<String,dynamic>> setOccurrenceCancellation(int habitId,
      {required String date, required String key, required bool cancelled, required int revision}) =>
      DataModeManager().isLocal
          ? DataChangeEvents().afterLocalWrite(() => LocalHabitRepository().setOccurrenceCancellation(habitId, date:date,
            key:key,cancelled:cancelled,revision:revision))
          : ApiService.setHabitOccurrenceCancellation(habitId, date:date,
            key:key,cancelled:cancelled,revision:revision);

  Future<List<Habit>> getAll() async {
    final values = await _dataSource.getHabits();
    return values.map(Habit.fromJson).toList();
  }

  /// Server-first / Local SQLite search of names and recorded notes.
  /// A fallback cache is explicitly marked incomplete for the search UI.
  Future<({List<Habit> habits, bool complete})> searchContent(
    String keyword,
  ) async {
    final term = keyword.trim();
    if (term.isEmpty || term.runes.length > 200) {
      throw ArgumentError.value(keyword, 'keyword', '关键词应为 1–200 字');
    }
    if (_fixedDataSource != null) {
      // Custom data sources in tests have no note-index contract.
      final values = await getAll();
      return (
        habits: values.where((habit) =>
          habit.name.toLowerCase().contains(term.toLowerCase()))
          .toList(growable: false),
        complete: true,
      );
    }
    if (DataModeManager().isLocal) {
      final values = await LocalHabitRepository().getAll(search: term);
      return (
        habits: values.map(Habit.fromJson).toList(growable: false),
        complete: true,
      );
    }
    final result = await CloudApiService().searchHabits(term);
    return (
      habits: result.habits.map(Habit.fromJson).toList(growable: false),
      complete: result.complete,
    );
  }

  Future<Habit> create({
    required String name,
    String icon = '✅',
    String color = '#52c41a',
    String frequency = 'daily',
    Map<String, dynamic>? scheduleRule,
    String recordType = 'check',
    String recordUnit = '次',
    String recordTimeLabel = '',
    bool allowMultiplePerDay = false,
    String goalPeriod = 'none',
    String goalMetric = 'events',
    int goalValue = 0,
    int targetDays = 0,
    int? systemTagId,
    String preferredPeriod = '',
    int durationMin = 0,
    bool generateTask = false,
    bool showCheckinDialog = false,
    String specificTime = '',
    Map<String, dynamic>? reminderAt,
  }) async {
    final value = await _dataSource.createHabit(
      name: name,
      icon: icon,
      color: color,
      frequency: frequency,
      scheduleRule: scheduleRule,
      recordType: recordType,
      recordUnit: recordUnit,
      recordTimeLabel: recordTimeLabel,
      allowMultiplePerDay: allowMultiplePerDay,
      goalPeriod: goalPeriod,
      goalMetric: goalMetric,
      goalValue: goalValue,
      targetDays: targetDays,
      systemTagId: systemTagId,
      preferredPeriod: preferredPeriod,
      durationMin: durationMin,
      generateTask: generateTask,
      showCheckinDialog: showCheckinDialog,
      specificTime: specificTime,
      reminderAt: reminderAt,
    );
    return Habit.fromJson(value);
  }

  Future<Habit> update(
    Habit habit, {
    String? name,
    String? icon,
    String? color,
    String? frequency,
    Map<String, dynamic>? scheduleRule,
    String? recordType,
    String? recordUnit,
    String? recordTimeLabel,
    bool? allowMultiplePerDay,
    String? goalPeriod,
    String? goalMetric,
    int? goalValue,
    int? targetDays,
    int? systemTagId,
    bool updateSystemTag = false,
    String? preferredPeriod,
    int? durationMin,
    bool? generateTask,
    bool? showCheckinDialog,
    String? specificTime,
    Map<String, dynamic>? reminderAt,
  }) async {
    final rule = scheduleRule ?? habit.scheduleRule;
    final preserveLegacySchedule = habit.scheduleRule.isEmpty && rule.isEmpty;
    await _dataSource.updateHabit(habit.id, {
      'name': name ?? habit.name,
      'icon': icon ?? habit.icon,
      'color': color ?? habit.color,
      if (!preserveLegacySchedule ||
          (frequency != null && frequency != habit.frequency))
        'frequency': frequency ?? habit.frequency,
      if (!preserveLegacySchedule) 'schedule_rule': rule,
      'record_type': recordType ?? habit.recordType,
      'record_unit': recordUnit ?? habit.recordUnit,
      'record_time_label': recordTimeLabel ?? habit.recordTimeLabel,
      'allow_multiple_per_day': allowMultiplePerDay ?? habit.allowMultiplePerDay,
      'goal_period': goalPeriod ?? habit.goalPeriod,
      'goal_metric': goalMetric ?? habit.goalMetric,
      'goal_value': goalValue ?? habit.goalValue,
      'target_days': targetDays ?? habit.targetDays,
      'system_tag_id': updateSystemTag ? systemTagId : habit.systemTagId,
      'preferred_period': preferredPeriod ?? habit.preferredPeriod,
      'duration_min': durationMin ?? habit.durationMin,
      'generate_task': generateTask ?? habit.generateTask,
      'show_checkin_dialog': showCheckinDialog ?? habit.showCheckinDialog,
      'specific_time': specificTime ?? habit.specificTime,
      'reminder_at': reminderAt ?? habit.reminderAt,
    });

    // A failed read after an accepted write is not a pre-write rejection.
    // Preserve the editor's verification guard rather than allow replay.
    final List<Habit> values;
    try {
      values = await getAll();
    } catch (_) {
      throw StateError('习惯更新已提交，但读取结果失败，请核对原账号记录');
    }
    for (final value in values) {
      if (value.id == habit.id) return value;
    }
    throw StateError('更新后未找到习惯: ${habit.id}');
  }

  Future<Map<String, dynamic>> checkIn(
    int habitId, {
    String note = '',
    String? date,
    int? durationMin,
    int? countValue,
    String? occurredAt,
    String? period,
    String? clientKey,
    String? occurrenceKey,
    String? confirmedOffScheduleDate,
  }) =>
      _dataSource.checkInHabit(
        habitId,
        note: note,
        date: date,
        durationMin: durationMin,
        countValue: countValue,
        occurredAt: occurredAt,
        period: period,
        clientKey: clientKey ?? createHabitRecordKey(),
        occurrenceKey: occurrenceKey,
        confirmedOffScheduleDate: confirmedOffScheduleDate,
      );

  Future<void> deleteLog(int habitId, int logId) =>
      _dataSource.deleteHabitLog(habitId, logId);

  Future<Map<String, dynamic>> uncheckIn(int habitId) =>
      _dataSource.uncheckInHabit(habitId);

  Future<ListPage<HabitLog>> logPage(int habitId, HabitPageQuery query,
      {ListPageCursor? cursor}) => _dataSource.getHabitLogPage(habitId, query, cursor: cursor);

  Future<List<HabitLog>> logs(int habitId, {String? month}) async {
    HabitLog.validateMonth(month);
    final value = await _dataSource.getHabitLogs(habitId, month: month);
    return HabitLog.parseHistory(value['logs']);
  }

  /// Readback after destructive writes must not silently fall back to an
  /// offline cache for a server-backed habit. Ordinary history can still use
  /// the existing cache fallback to stay available while offline.
  Future<List<HabitLog>> logsForVerification(int habitId) async {
    final source = _dataSource;
    final value = source is CloudApiService
        ? await source.getHabitLogsForVerification(habitId)
        : await source.getHabitLogs(habitId);
    return HabitLog.parseHistory(value['logs']);
  }

  Future<void> delete(int habitId) => _dataSource.deleteHabit(habitId);

  /// 旧调用方兼容；新 UI 禁止继续使用动态 Map。
  @Deprecated('Use getAll() which returns List<Habit>.')
  Future<List<Map<String, dynamic>>> getHabits() => _dataSource.getHabits();

  @Deprecated('Use create() which returns Habit.')
  Future<Map<String, dynamic>> createHabit({
    required String name,
    String icon = '✅',
    String color = '#52c41a',
    String frequency = 'daily',
    String recordType = 'check',
    String recordUnit = '次',
    String recordTimeLabel = '',
    bool allowMultiplePerDay = false,
    String goalPeriod = 'none',
    String goalMetric = 'events',
    int goalValue = 0,
    int targetDays = 0,
    int? systemTagId,
    String preferredPeriod = '',
    int durationMin = 0,
    bool generateTask = false,
    bool showCheckinDialog = false,
  }) =>
      _dataSource.createHabit(
        name: name,
        icon: icon,
        color: color,
        frequency: frequency,
      recordType: recordType,
      recordUnit: recordUnit,
      recordTimeLabel: recordTimeLabel,
      allowMultiplePerDay: allowMultiplePerDay,
      goalPeriod: goalPeriod,
      goalMetric: goalMetric,
      goalValue: goalValue,
        targetDays: targetDays,
        systemTagId: systemTagId,
        preferredPeriod: preferredPeriod,
        durationMin: durationMin,
        generateTask: generateTask,
        showCheckinDialog: showCheckinDialog,
        specificTime: '',
        reminderAt: null,
      );

  @Deprecated('Use checkIn().')
  Future<Map<String, dynamic>> checkInHabit(
    int habitId, {
    String note = '',
    String? date,
    int? durationMin,
    int? countValue,
    String? occurredAt,
    String? period,
    String? clientKey,
  }) =>
      checkIn(
        habitId,
        note: note,
        date: date,
        durationMin: durationMin,
        countValue: countValue,
        occurredAt: occurredAt,
        period: period,
        clientKey: clientKey,
      );

  @Deprecated('Use uncheckIn().')
  Future<Map<String, dynamic>> uncheckInHabit(int habitId) => uncheckIn(habitId);

  @Deprecated('Use logs() which returns List<HabitLog>.')
  Future<Map<String, dynamic>> getHabitLogs(int habitId, {String? month}) =>
      _dataSource.getHabitLogs(habitId, month: month);

  @Deprecated('Use delete().')
  Future<void> deleteHabit(int habitId) => delete(habitId);
}
