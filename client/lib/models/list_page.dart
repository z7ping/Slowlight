import 'dart:convert';

import 'habit_log.dart';

enum ListPageSource { local, cloud, cache }

/// Cursors belong to the original account, data mode, filter and source.
/// The server token remains opaque; SQLite tokens use the exact stored keys.
class ListPageCursor {
  final ListPageSource source;
  final String scope;
  final String token;
  const ListPageCursor(this.source, this.scope, this.token);

  void requireScope(String expected, ListPageSource expectedSource) {
    if (scope != expected || source != expectedSource || token.isEmpty) {
      throw StateError('分页查询已变化，请重新加载第一页');
    }
  }
}

class ListPage<T> {
  final List<T> items;
  final int total;
  final int? distinctDays;
  /// Distinct civil dates for an explicitly bounded calendar month.
  final List<String>? recordedDays;
  final ListPageCursor? nextCursor;
  final ListPageSource source;

  ListPage({required List<T> items, required this.total, this.distinctDays,
    List<String>? recordedDays, required this.nextCursor, required this.source})
      : items = List.unmodifiable(items),
        recordedDays = recordedDays == null ? null : List.unmodifiable(recordedDays);

  bool get isCached => source == ListPageSource.cache;

  static ListPage<R> decode<R>(
    Map<String, dynamic> json, String itemsKey, int limit, String scope,
    R Function(Map<String, dynamic>) decodeItem, {
    bool requireDistinctDays = false,
  }) {
    final raw = json[itemsKey], total = json['total'],
        days = json['distinct_days'], next = json['next_cursor'];
    if (raw is! List || raw.length > limit || total is! int || total < raw.length ||
        !json.containsKey('next_cursor') ||
        (requireDistinctDays && (days is! int || days < 0 || days > total)) ||
        (next != null && (next is! String || next.isEmpty || raw.length != limit))) {
      throw const FormatException('分页响应无效或服务端尚未支持分页');
    }
    final items = <R>[];
    final ids = <int>{};
    for (final item in raw) {
      if (item is! Map || item['id'] is! int || (item['id'] as int) <= 0 ||
          !ids.add(item['id'] as int)) {
        throw const FormatException('分页响应包含无效或重复记录');
      }
      items.add(decodeItem(Map<String, dynamic>.from(item)));
    }
    List<String>? dates;
    if (json.containsKey('recorded_days')) {
      final values = json['recorded_days'];
      if (values is! List || values.length > 31 || values.any((v) => v is! String)) {
        throw const FormatException('月度记录日期响应无效');
      }
      dates = values.cast<String>().toList();
      for (final date in dates) { HabitLog.validateDate(date); }
      if (dates.toSet().length != dates.length) {
        throw const FormatException('月度记录日期重复');
      }
    }
    return ListPage<R>(items: items, total: total,
      recordedDays: dates,
      distinctDays: requireDistinctDays ? days as int : null,
      nextCursor: next == null ? null : ListPageCursor(ListPageSource.cloud, scope, next as String),
      source: ListPageSource.cloud);
  }
}

abstract class ListPageQuery {
  int get limit;
  Map<String, String> get parameters;

  String scope(String resource, int generation, int? account) =>
      jsonEncode([resource, generation, account, parameters]);
}

class HabitPageQuery extends ListPageQuery {
  @override
  final int limit;
  final String? month, startDate, endDate;
  HabitPageQuery({this.limit = 20, this.month, this.startDate, this.endDate}) {
    HabitLog.validateMonth(month);
    HabitLog.validateDate(startDate);
    HabitLog.validateDate(endDate);
    if (limit < 1 || limit > 20 ||
        (month != null && (startDate != null || endDate != null)) ||
        (startDate != null && endDate != null && startDate!.compareTo(endDate!) > 0)) {
      throw const FormatException('习惯分页参数或日期区间无效');
    }
  }
  @override
  Map<String, String> get parameters => {
    'limit': '$limit',
    if (month != null) 'month': month!,
    if (startDate != null) 'start_date': startDate!,
    if (endDate != null) 'end_date': endDate!,
  };
}

class TaskPageQuery extends ListPageQuery {
  @override
  final int limit;
  final int? listId;
  final bool? isCompleted, isCancelled;
  final bool includeCancelled;

  TaskPageQuery({this.limit = 30, this.listId, this.isCompleted,
    this.isCancelled, this.includeCancelled = true}) {
    if (limit < 1 || limit > 30 || listId == 0 ||
        (isCancelled == true && isCompleted == true)) {
      throw const FormatException('任务分页参数或状态无效');
    }
  }
  @override
  Map<String, String> get parameters => {
    'limit': '$limit',
    'include_cancelled': '$includeCancelled',
    if (listId != null) 'list_id': '$listId',
    if (isCompleted != null) 'is_completed': '$isCompleted',
    if (isCancelled != null) 'is_cancelled': '$isCancelled',
  };
}
