import '../models/habit.dart';
import '../models/habit_schedule_rule.dart';

/// Scope the Today workspace without changing the standalone habit list.
/// Existing logs and compatible legacy/unknown rules remain visible.
/// A valid fixed schedule with no occurrence in the civil day is excluded.
List<Habit> habitsForToday(Iterable<Habit> habits, DateTime day) {
  final start = DateTime(day.year, day.month, day.day);
  final end = DateTime(day.year, day.month, day.day + 1);
  return habits.where((habit) {
    if (habit.checkedToday) return true;
    final raw = habit.scheduleRule;
    // Legacy habits have no authoritative occurrence schedule.
    if (raw.isEmpty) return true;
    if (raw['kind'] is! String || raw['unit'] is! String ||
        raw['every'] is! int || raw['anchor_date'] is! String) {
      return true;
    }
    try {
      final rule = HabitScheduleRule.fromJson(raw,
          legacyFrequency: habit.frequency);
      if (rule.validationError != null) return true;
      if (start.isBefore(rule.anchor!)) return false;
      // Period targets permit recording throughout the current period.
      if (rule.kind == 'goal') return true;
      // Use recurrence, not canCheckIn: a later slot may still be due today.
      final slots = rule.nextAfter(
        start.subtract(const Duration(microseconds: 1)), count: 1,
      );
      return slots.isNotEmpty && slots.first.isBefore(end);
    } on TypeError {
      return true;
    } on FormatException {
      return true;
    }
  }).toList(growable: false);
}

/// List presentation only: use the earliest planned occurrence on the current
/// civil day, never the reminder or actual check-in time. Untimed habits and
/// habits without a plan today share a stable tail.
List<Habit> sortHabitsByPlanTime(Iterable<Habit> habits, DateTime day) {
  final start = DateTime(day.year, day.month, day.day);
  final end = DateTime(day.year, day.month, day.day + 1);
  // Compute once per habit, not on every comparator invocation.
  final rows = [
    for (final habit in habits)
      (habit: habit, minute: _planMinute(habit, start, end)),
  ];
  rows.sort((a, b) {
    final time = a.minute.compareTo(b.minute);
    if (time != 0) return time;
    final created = a.habit.createdAt.compareTo(b.habit.createdAt);
    if (created != 0) return created;
    return a.habit.id.compareTo(b.habit.id);
  });
  return rows.map((row) => row.habit).toList(growable: false);
}

const _noTime = 24 * 60;

int _planMinute(Habit habit, DateTime start, DateTime end) {
  final raw = habit.scheduleRule;
  final legacyTime = habit.specificTime;
  if (raw.isEmpty) {
    return HabitScheduleRule.clock(legacyTime)
        ? HabitScheduleRule.minute(legacyTime)
        : _noTime;
  }

  // Do not turn defaults for incomplete imported rules into a plan.
  if (raw['kind'] is! String ||
      raw['unit'] is! String ||
      raw['every'] is! int ||
      raw['anchor_date'] is! String) {
    return _noTime;
  }
  if (raw['kind'] == 'goal') return _noTime;
  final window = raw['kind'] == 'interval' &&
      raw['unit'] == 'hour' &&
      raw['hour_mode'] == 'window';
  if (raw['unit'] == 'hour' && raw['hour_mode'] is! String) return _noTime;
  final time = raw['anchor_time'] ?? legacyTime;
  if (window) {
    final from = raw['window_start'];
    final to = raw['window_end'];
    if (from is! String || to is! String ||
        !HabitScheduleRule.clock(from) || !HabitScheduleRule.clock(to)) {
      return _noTime;
    }
  } else if (time is! String || !HabitScheduleRule.clock(time)) {
    return _noTime;
  }

  try {
    final rule = HabitScheduleRule.fromJson(
      {...raw, if (raw['anchor_time'] == null && !window) 'anchor_time': time},
      legacyFrequency: habit.frequency,
    );
    if (rule.validationError != null || start.isBefore(rule.anchor!)) {
      return _noTime;
    }
    final slots = rule.nextAfter(
      start.subtract(const Duration(microseconds: 1)), count: 1,
    );
    if (slots.isEmpty || !slots.first.isBefore(end)) return _noTime;
    final first = slots.first;
    return first.hour * 60 + first.minute;
  } on TypeError {
    return _noTime;
  } on FormatException {
    return _noTime;
  }
}
