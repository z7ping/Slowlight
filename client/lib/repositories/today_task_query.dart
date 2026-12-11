import 'package:sqflite/sqflite.dart';

import '../utils/local_time_boundary.dart';

/// 本地库与云缓存共享同一规则。无日期任务完成后仅在完成当天保留。
Future<List<Map<String, Object?>>> queryTodayTasks(
  DatabaseExecutor db,
  DateTime now,
) {
  final date = LocalTimeBoundary.dateKey(now);
  return db.query(
    'tasks',
    where: '''
      deleted_at IS NULL AND is_cancelled = 0 AND (
        due_date = ? OR (due_date < ? AND is_completed = 0)
        OR (due_date IS NULL AND (
          is_completed = 0 OR (completed_at >= ? AND completed_at < ?)
        ))
      )''',
    whereArgs: [
      date,
      date,
      LocalTimeBoundary.sqliteSecondBoundary(LocalTimeBoundary.dayStart(now)),
      LocalTimeBoundary.sqliteSecondBoundary(LocalTimeBoundary.dayEnd(now)),
    ],
    orderBy: 'CASE WHEN due_date IS NULL AND is_completed = 1 THEN 2 '
        'WHEN is_completed = 1 THEN 0 ELSE 1 END, created_at DESC',
  );
}
