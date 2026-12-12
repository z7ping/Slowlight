import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/models/habit.dart';
import 'package:slowlight/models/habit_schedule_rule.dart';
import 'package:slowlight/utils/habit_plan_order.dart';

void main() {
  final day = DateTime(2026, 12, 3);
  Habit h(int id, {String time = '', Map<String, dynamic> rule = const {},
      String period = '', bool checked = false, DateTime? created}) => Habit(
    id: id, userId: 1, name: 'habit $id', specificTime: time,
    scheduleRule: rule, preferredPeriod: period, checkedToday: checked,
    reminderAt: const {'hour': 5, 'minute': 0},
    createdAt: created ?? DateTime(2026, 11, 1),
  );
  List<int> ids(Iterable<Habit> input) =>
      sortHabitsByPlanTime(input, day).map((h) => h.id).toList();

  test('按计划时间而非创建、打卡或数据源顺序；相同时间稳定', () {
    final source = [
      h(1, time: '21:00'),
      h(2, time: '08:00', checked: true),
      h(4, time: '08:00'),
      h(3, time: '08:00', created: DateTime(2026, 10, 1)),
      h(5, period: 'morning'),
      h(6, time: '25:00'),
    ];
    expect(ids(source), [3, 2, 4, 1, 5, 6]);
    expect(ids(source.reversed), [3, 2, 4, 1, 5, 6]);
    expect(source.map((h) => h.id), [1, 2, 4, 3, 5, 6]);
    expect(ids([h(1, time: '06:00'), ...source.skip(1)]), [1, 3, 2, 4, 5, 6]);
  });

  test('今日范围不结转昨日漏卡，保留当日记录、排期和兼容目标', () {
    final yesterday = HabitScheduleRule.dayKey(
        DateTime(day.year, day.month, day.day - 1));
    Map<String, dynamic> rule({
      String kind = 'interval', String unit = 'day', int every = 2,
      String? anchor, String hourMode = 'window', String time = '21:00',
      List<int> weekdays = const [3],
    }) => HabitScheduleRule(
      anchorDate: anchor ?? yesterday, kind: kind, unit: unit,
      every: every, anchorTime: time, hourMode: hourMode,
      weekdays: weekdays, windowStart: '22:00', windowEnd: '06:00',
    ).toJson();
    final source = [
      h(1, rule: rule()), // Yesterday's two-day interval; no slot today.
      h(2, rule: rule(anchor: '2026-12-01')), // Later today.
      h(3, rule: rule(), checked: true), // Explicit off-schedule record.
      h(4, rule: rule(kind: 'goal', unit: 'week')),
      h(5), // Legacy daily logging.
      h(6, rule: rule(kind: 'specific', unit: 'week', every: 1)),
      h(7, rule: rule(kind: 'specific', unit: 'week', every: 1, weekdays: [4])),
      h(8, rule: rule(unit: 'hour', every: 48, hourMode: 'rolling')),
      h(9, rule: rule(unit: 'hour', every: 2)),
      h(10, rule: rule(anchor: '2026-12-04')),
      h(11, rule: {'kind': 'interval'}),
      h(12, rule: rule(unit: 'hour', every: 48, hourMode: 'rolling',
          anchor: '2026-12-01')),
    ];
    expect(habitsForToday(source, day).map((habit) => habit.id),
        [2, 3, 4, 5, 7, 9, 11, 12]);
    expect(source.length, 12);
    final tomorrow = DateTime(day.year, day.month, day.day + 1);
    expect(habitsForToday([source.first], tomorrow).single.id, 1);
  });

  test('V3 使用当天最早时点，非计划日及周期目标放末尾', () {
    Map<String, dynamic> rule({String kind = 'interval',
        String unit = 'day', String time = '08:00', int every = 1,
        String hourMode = 'window', String from = '08:00',
        String to = '22:00', List<int> weekdays = const [1, 3, 5]}) =>
      HabitScheduleRule(anchorDate: '2026-12-01', kind: kind, unit: unit,
        anchorTime: time, every: every, hourMode: hourMode,
        windowStart: from, windowEnd: to, weekdays: weekdays).toJson();

    expect(ids([
      h(1, rule: rule(time: '21:00')),
      h(2, rule: rule(time: '07:00')),
      h(3, rule: rule(unit: 'hour', every: 3, from: '06:00', to: '18:00')),
      h(4, rule: rule(kind: 'specific', unit: 'week', weekdays: [1])),
      h(5, rule: rule(kind: 'goal', unit: 'week')),
      h(6, rule: rule(unit: 'hour', every: 2, from: '22:00', to: '06:00')),
      h(7, rule: rule(unit: 'hour', hourMode: 'rolling', every: 7, time: '08:00')),
      h(8, rule: {...rule(), 'anchor_time': 'invalid'}),
      h(9, rule: {'kind': 'interval'}),
      h(10, rule: rule(kind: 'specific', unit: 'week', weekdays: [4], time: '09:00')),
    ]), [6, 7, 3, 2, 10, 1, 4, 5, 8, 9]);
  });
}
