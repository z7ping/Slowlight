import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/models/list_page.dart';

void main() {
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
