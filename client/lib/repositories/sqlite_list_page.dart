import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../models/list_page.dart';

/// Shared bounded SQLite reads for Local and account-scoped Cloud cache.
/// Table/column identifiers are fixed; cursor/filter values are bound arguments.
Future<ListPage<T>> readHabitPage<T>(
  DatabaseExecutor db, int habitId, HabitPageQuery query, String scope,
  ListPageSource source, ListPageCursor? cursor,
  Future<T> Function(Map<String, Object?>) decode,
) async {
  final clauses = ['habit_id = ?', if (source == ListPageSource.cache) "sync_status != 'pending_delete'"];
  final args = <Object?>[habitId];
  if (query.month != null) {
    clauses.add('date LIKE ?');
    args.add('${query.month}%');
  }
  if (query.startDate != null) { clauses.add('date >= ?'); args.add(query.startDate); }
  if (query.endDate != null) { clauses.add('date <= ?'); args.add(query.endDate); }
  return _readPage(db, 'habit_logs', clauses, args, query.limit, scope, source,
    cursor, true, decode, includeRecordedDays: query.month != null);
}

Future<ListPage<T>> readTaskPage<T>(
  DatabaseExecutor db, TaskPageQuery query, int? listLocalId, String scope,
  ListPageSource source, ListPageCursor? cursor,
  Future<T> Function(Map<String, Object?>) decode,
) async {
  final clauses = ['deleted_at IS NULL'];
  final args = <Object?>[];
  if (listLocalId != null) { clauses.add('list_id = ?'); args.add(listLocalId); }
  if (query.isCancelled != null) {
    clauses.add('is_cancelled = ?'); args.add(query.isCancelled! ? 1 : 0);
  } else if (!query.includeCancelled || query.isCompleted == false) {
    clauses.add('is_cancelled = 0');
  }
  if (query.isCompleted != null) {
    clauses.add('is_completed = ?'); args.add(query.isCompleted! ? 1 : 0);
  }
  return _readPage(db, 'tasks', clauses, args, query.limit, scope, source,
    cursor, false, decode);
}

Future<ListPage<T>> _readPage<T>(
  DatabaseExecutor db, String table, List<String> clauses, List<Object?> args,
  int limit, String scope, ListPageSource source, ListPageCursor? cursor,
  bool habit, Future<T> Function(Map<String, Object?>) decode,
  {bool includeRecordedDays = false},
) async {
  Map<String, dynamic>? key;
  if (cursor != null) {
    cursor.requireScope(scope, source);
    final raw = jsonDecode(cursor.token);
    if (raw is! Map<String, dynamic> || raw['id'] is! int ||
        (raw['id'] as int) <= 0 || raw['created_at'] is! String ||
        (habit ? raw['date'] is! String : raw['sort_order'] is! int)) {
      throw const FormatException('本地分页游标无效');
    }
    key = raw;
  }
  final base = clauses.join(' AND ');
  final count = (await db.rawQuery(
    'SELECT COUNT(*) AS total${habit ? ", COUNT(DISTINCT date) AS distinct_days" : ""} FROM $table WHERE $base',
    args)).single;
  List<String>? recordedDays;
  if (includeRecordedDays) {
    final dates = await db.rawQuery(
      'SELECT DISTINCT date FROM $table WHERE $base ORDER BY date ASC LIMIT 32', args);
    if (dates.length > 31) throw const FormatException('月度记录日期超出范围');
    recordedDays = dates.map((row) => row['date'] as String).toList();
  }
  final pageWhere = [...clauses];
  final pageArgs = [...args];
  if (key != null) {
    final first = habit ? 'date' : 'COALESCE(sort_order, 0)';
    final comparison = habit ? '<' : '>';
    final value = key[habit ? 'date' : 'sort_order'];
    pageWhere.add('($first $comparison ? OR ($first = ? AND '
        '(created_at < ? OR (created_at = ? AND id < ?))))');
    pageArgs.addAll([value, value, key['created_at'], key['created_at'], key['id']]);
  }
  final rows = await db.query(table, where: pageWhere.join(' AND '),
    whereArgs: pageArgs,
    orderBy: habit ? 'date DESC, created_at DESC, id DESC'
        : 'COALESCE(sort_order, 0) ASC, created_at DESC, id DESC',
    limit: limit + 1);
  final visible = rows.take(limit).toList(growable: false);
  final items = <T>[];
  for (final row in visible) { items.add(await decode(row)); }
  ListPageCursor? next;
  if (rows.length > limit) {
    final last = visible.last;
    next = ListPageCursor(source, scope, jsonEncode({
      'id': last['id'], 'created_at': last['created_at'],
      if (habit) 'date': last['date'] else 'sort_order': last['sort_order'] ?? 0,
    }));
  }
  return ListPage<T>(items: items, total: count['total'] as int,
    distinctDays: habit ? count['distinct_days'] as int : null,
    recordedDays: recordedDays,
    nextCursor: next, source: source);
}
