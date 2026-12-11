import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/models/habit_log.dart';

void main() {
  test('undo only targets the log acknowledged for this exact check-in', () {
    const row = {'id': 42, 'habit_id': 7, 'client_key': 'request-a'};
    int? target(Map<String, dynamic> receipt) =>
        HabitLog.undoLogId(receipt, habitId: 7, clientKey: 'request-a');

    expect(target({'log': row}), 42);
    expect(target({'log': row, 'already_checked': true}), 42);
    expect(target({'log': {...row, 'id': -42}}), -42);
    expect(target({'log': {...row, 'client_key': 'request-b'},
      'already_checked': true}), isNull);
    expect(target({'log': {...row, 'habit_id': 8}}), isNull);
    expect(target({'log': {...row, 'id': 0}}), isNull);
    expect(target({'log': {...row, 'id': '42'}}), isNull);
    expect(target({'log': {'id': 42, 'habit_id': 7}}), isNull);
    expect(target({'log': null}), isNull);
    expect(target({}), isNull);
    expect(HabitLog.undoLogId({'log': {...row, 'client_key': ''}},
        habitId: 7, clientKey: ''), isNull);
  });

  test('P05 history must distinguish confirmed empty from missing payload', () {
    expect(HabitLog.parseHistory(const []), isEmpty);
    expect(() => HabitLog.parseHistory(null), throwsFormatException);
    expect(() => HabitLog.parseHistory(''), throwsFormatException);
    expect(() => HabitLog.parseHistory(const {'logs': []}),
        throwsFormatException);
    expect(() => HabitLog.parseHistory([null]), throwsFormatException);
    expect(() => HabitLog.parseHistory([{'id': 5}]),
        throwsFormatException);
  });

  test('P05 malformed history items are not silently discarded', () {
    const valid = {
      'id': -5, 'habit_id': -9, 'date': '2026-11-07',
      'duration_min': 10, 'note': '待云端同步',
    };
    final records = HabitLog.parseHistory([valid]);
    expect(records.single.id, -5);
    expect(records.single.habitId, -9);
    expect(records.single.durationMin, 10);
    expect(() => HabitLog.parseHistory([valid, 'not a log']),
        throwsFormatException);
    expect(() => HabitLog.parseHistory([
      {'id': 6, 'habit_id': 9, 'date': '2026-02-30'},
    ]), throwsFormatException);
    expect(() => HabitLog.parseHistory([
      {'id': 0, 'habit_id': 9, 'date': '2026-11-07'},
    ]), throwsFormatException);
  });

  test('P05 invalid civil dates fail before offline writes', () {
    expect(() => HabitLog.validateDate('2026-02-28'), returnsNormally);
    expect(() => HabitLog.validateDate(null), returnsNormally);
    for (final date in ['2026-02-30', '2026-11-31', '2026-1-2',
      '2026-13-01', '2026-02-29', '']) {
      expect(() => HabitLog.validateDate(date), throwsFormatException);
    }
  });

  test('P05 calendar month filtering agrees with server', () {
    for (final month in ['2026-01', '2026-11', '2026-12']) {
      expect(() => HabitLog.validateMonth(month), returnsNormally);
    }
    expect(() => HabitLog.validateMonth(null), returnsNormally);
    for (final month in ['2026-1', '2026-13', '2026', '2026-11%',
      '2026-00', '', '2026-11-07']) {
      expect(() => HabitLog.validateMonth(month), throwsFormatException);
    }
  });

  test('保存时间可用性不能由缺失 created_at 猜测', () {
    const base = {
      'id': 1, 'habit_id': 2, 'date': '2026-11-10',
      'duration_min': 0,
    };
    final legacy = HabitLog.fromJson(base);
    expect(legacy.hasCreatedAt, isFalse);
    expect(legacy.occurredAt, isNull);

    final saved = HabitLog.fromJson({
      ...base,
      'created_at': '2026-11-11T02:56:00Z',
    });
    expect(saved.hasCreatedAt, isTrue);
    expect(saved.occurredAt, isNull);
  });
}
