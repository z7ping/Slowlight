import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/models/list_page.dart';
import 'package:slowlight/repositories/sqlite_list_page.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  test('SQLite keyset traversal is bounded for ten thousand records per domain', () async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await db.execute('CREATE TABLE habit_logs (id INTEGER PRIMARY KEY, habit_id INTEGER, date TEXT, created_at TEXT, sync_status TEXT)');
    await db.execute('CREATE TABLE tasks (id INTEGER PRIMARY KEY, list_id INTEGER, sort_order INTEGER, created_at TEXT, deleted_at TEXT, is_completed INTEGER, is_cancelled INTEGER)');
    final batch = db.batch();
    const stamp = '2026-12-01T12:00:00Z';
    for (var id = 1; id <= 10000; id++) {
      batch.insert('habit_logs', {'id': id, 'habit_id': 1,
        'date': '2026-12-${(id % 28 + 1).toString().padLeft(2, '0')}',
        'created_at': stamp, 'sync_status': 'synced'});
      batch.insert('tasks', {'id': id, 'list_id': 1, 'sort_order': id % 17,
        'created_at': stamp, 'is_completed': 0, 'is_cancelled': 0});
    }
    batch.insert('habit_logs', {'id': 10001, 'habit_id': 2, 'date': '2026-12-01',
      'created_at': stamp, 'sync_status': 'synced'});
    await batch.commit(noResult: true);
    final habitQuery = HabitPageQuery(month: '2026-12');
    final taskQuery = TaskPageQuery();
    Future<void> traverse(Future<ListPage<int>> Function(ListPageCursor?) read,
        String table, String where, String order, int limit, {int? days}) async {
      final expected = (await db.query(table, columns: ['id'], where: where,
        orderBy: order)).map((row) => row['id'] as int).toList();
      final found = <int>[];
      ListPageCursor? cursor;
      do {
        final page = await read(cursor);
        expect(page.total, 10000);
        expect(page.distinctDays, days);
        expect(page.items.length, lessThanOrEqualTo(limit));
        found.addAll(page.items);
        cursor = page.nextCursor;
      } while (cursor != null);
      expect(found, expected);
      expect(found.toSet().length, 10000);
    }
    await traverse((cursor) => readHabitPage<int>(db, 1, habitQuery,
      'habit', ListPageSource.local, cursor, (row) async => row['id'] as int),
      'habit_logs', 'habit_id = 1', 'date DESC, created_at DESC, id DESC', 20, days: 28);
    await traverse((cursor) => readTaskPage<int>(db, taskQuery, null,
      'task', ListPageSource.cache, cursor, (row) async => row['id'] as int),
      'tasks', 'deleted_at IS NULL', 'COALESCE(sort_order, 0) ASC, created_at DESC, id DESC', 30);
  });


  test('bounded query validation and scope isolation', () {
    expect(() => HabitPageQuery(limit: 21), throwsFormatException);
    expect(() => HabitPageQuery(startDate: '2026-02-30'), throwsFormatException);
    expect(() => HabitPageQuery(month: '2026-12', endDate: '2026-12-12'), throwsFormatException);
    expect(() => TaskPageQuery(limit: 31), throwsFormatException);
    final query = HabitPageQuery(month: '2026-12');
    final scope = query.scope('habit:1', 1, 2);
    final cursor = ListPageCursor(ListPageSource.cloud, scope, 'token');
    cursor.requireScope(scope, ListPageSource.cloud);
    expect(() => cursor.requireScope(scope, ListPageSource.cache), throwsStateError);
    expect(() => cursor.requireScope(query.scope('habit:1', 1, 3), ListPageSource.cloud), throwsStateError);
    expect(() => cursor.requireScope(query.scope('habit:1', 2, 2), ListPageSource.cloud), throwsStateError);
  });

  test('unpaged old response, overflow and duplicate records are not confirmed pages', () {
    ListPage<int> parse(Map<String, dynamic> json) => ListPage.decode<int>(
      json, 'items', 2, 'scope', (item) => item['id'] as int);
    expect(() => parse({'items': []}), throwsFormatException);
    expect(() => parse({'items': [{'id': 1}, {'id': 1}], 'total': 2, 'next_cursor': null}),
      throwsFormatException);
    expect(() => parse({'items': [{'id': 1}, {'id': 2}, {'id': 3}], 'total': 3, 'next_cursor': null}),
      throwsFormatException);
    final page = parse({'items': [{'id': 1}, {'id': 2}], 'total': 42, 'next_cursor': 'next'});
    expect(page.items, [1, 2]);
    expect(page.total, 42);
    expect(page.nextCursor?.source, ListPageSource.cloud);
    expect(page.nextCursor?.scope, 'scope');
    expect(page.nextCursor?.token, 'next');
  });
}
