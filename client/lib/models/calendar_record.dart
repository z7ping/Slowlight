import 'task.dart';
import 'actual_rest.dart';

enum CalendarRecordType { task, habit, focus, reflection, output, summary, rest }

enum CalendarRecordKind { plan, actual }

/// 某一来源不可用的原因。
///
/// [readFailed] 表示这次没有读到结果，数据处于未知状态；
/// [inconsistent] 表示读到了数据，但计划与事实互相矛盾，需按待核对处理。
/// 两者不得互相冒充：读取失败不能说成待核对，数据冲突也不能说成不可用。
enum CalendarUnavailableReason { readFailed, inconsistent }

enum CalendarDisplayMode { all, plan, actual }

/// 日历月视图统一展示记录。
///
/// Task 表示计划或完成事实，HabitLog / WorkSession / Reflection 均表示实际记录。
class CalendarRecord {
  final String id;
  final CalendarRecordType type;
  final CalendarRecordKind kind;
  final DateTime date;
  final String title;
  final String timeLabel;
  final String description;
  final String colorHex;
  final String dimensionLabel;
  final int durationMin;
  final int? durationSeconds;
  double get layoutMinutes => durationSeconds != null ? durationSeconds! / 60 : durationMin.toDouble();
  String get durationLabel => durationSeconds != null
      ? ActualRest.formatDuration(durationSeconds!)
      : durationMin > 0 ? '$durationMin 分钟' : '';
  /// Recorded quantity only, never the habit's configured target.
  final String amountLabel;
  final bool completed;
  final String priority;
  final Task? task;
  final int? localRecordId;
  final String? recordScope;

  const CalendarRecord({
    required this.id,
    required this.type,
    required this.kind,
    required this.date,
    required this.title,
    this.timeLabel = '',
    this.description = '',
    this.colorHex = '',
    this.dimensionLabel = '',
    this.durationMin = 0,
    this.durationSeconds,
    this.amountLabel = '',
    this.completed = false,
    this.priority = 'none',
    this.task,
    this.localRecordId,
    this.recordScope,
  });

  String get typeLabel => switch (type) {
        CalendarRecordType.task => '任务',
        CalendarRecordType.habit => '习惯',
        CalendarRecordType.focus => '专注',
        CalendarRecordType.reflection => '观察',
        CalendarRecordType.output => '成果',
        CalendarRecordType.summary => '总结',
        CalendarRecordType.rest => '休息',
      };

  String get kindLabel => kind == CalendarRecordKind.plan ? '计划' : '实际';
}

class CalendarMonthData {
  final DateTime month;
  final List<CalendarRecord> records;

  /// 不可用来源及其原因，键集合即不可用类型。
  final Map<CalendarRecordType, Set<CalendarUnavailableReason>>
      unavailableReasons;
  final Set<CalendarRecordType> _declaredUnavailableTypes;

  const CalendarMonthData({
    required this.month,
    required this.records,
    Set<CalendarRecordType> unavailableTypes = const {},
    this.unavailableReasons = const {},
  }) : _declaredUnavailableTypes = unavailableTypes;

  Set<CalendarRecordType> get unavailableTypes => <CalendarRecordType>{
        ..._declaredUnavailableTypes,
        ...unavailableReasons.keys,
      };

  /// 未被标记为不可用的类型没有原因；仅声明类型而未给出原因（旧数据或测试
  /// 构造）时，按读取失败保守处理。
  Set<CalendarUnavailableReason> reasonsFor(CalendarRecordType type) {
    if (!unavailableTypes.contains(type)) return const {};
    return unavailableReasons[type] ??
        const {CalendarUnavailableReason.readFailed};
  }
}

typedef CalendarMonthLoader = Future<CalendarMonthData> Function(
    DateTime month);
