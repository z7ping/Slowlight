import '../db/local_behavior_event_schema.dart';
import '../db/local_db.dart';
import '../db/local_product_core_schema.dart';
import '../models/today_timeline_item.dart';
import '../models/review_window.dart';
import '../models/review_core_facts.dart';
import '../models/review_trend.dart';
import '../utils/local_time_boundary.dart';

/// Local Data 直接读取行为事实和第一方观察；不读取全量任务后推测事件。
class LocalTodayTimelineService {
  /// Versioned period aggregate from the canonical persisted records.
  /// In one statement, so counts cannot disagree with each other due to
  /// interleaved writes; no LIMIT or output-level/event double count.
  Future<ReviewCoreFacts> getCoreFacts(ReviewWindow window) async {
    if(window.isCloud)throw StateError('本地回顾不能使用云端范围');
    await LocalProductCoreSchema.ensureReady();
    final db=await LocalDb().database;
    final range=window.utcRange;
    final start=LocalTimeBoundary.sqliteSecondBoundary(range.localStart);
    final end=LocalTimeBoundary.sqliteSecondBoundary(range.localEnd);
    final rows=await db.rawQuery('''
      SELECT 'task_completed' AS kind, COUNT(*) AS count, 0 AS duration_seconds
      FROM tasks
      WHERE deleted_at IS NULL AND is_completed=1
        AND completed_at>=? AND completed_at<?
      UNION ALL
      SELECT 'habit_checked', COUNT(*), 0
      FROM habit_logs hl JOIN habits h ON h.id=hl.habit_id
      WHERE h.deleted_at IS NULL AND hl.date>=? AND hl.date<?
      UNION ALL
      SELECT 'session_ended', COUNT(*), COALESCE(SUM(duration_sec),0)
      FROM work_sessions
      WHERE session_type='work' AND ended_at IS NOT NULL
        AND ended_at>=started_at AND duration_sec>0
        AND ended_at>=? AND ended_at<?
      UNION ALL
      SELECT 'observation', COUNT(*), 0
      FROM reflections
      WHERE deleted_at IS NULL AND entry_type='observation'
        AND created_at>=? AND created_at<?
      UNION ALL
      SELECT 'reflection', COUNT(*), 0
      FROM reflections
      WHERE deleted_at IS NULL AND entry_type='reflection'
        AND created_at>=? AND created_at<?
    ''',[start,end,window.firstDay,window.untilDay,start,end,start,end,start,end]);
    return ReviewCoreFacts.fromRows(window,rows);
  }

  /// One bounded statement, using exactly the same fact predicates as core counts.
  Future<ReviewTrend> getTrend(ReviewWindow window) async {
    if(window.isCloud)throw StateError('本地回顾不能使用云端范围');
    final buckets=window.trendBuckets;
    if(buckets.isEmpty)return ReviewTrend.fromRows(window,const []);
    await LocalProductCoreSchema.ensureReady();
    final db=await LocalDb().database;
    final args=<Object?>[
      for(final w in buckets)...[
        w.firstDay,w.untilDay,
        LocalTimeBoundary.sqliteSecondBoundary(w.utcRange.localStart),
        LocalTimeBoundary.sqliteSecondBoundary(w.utcRange.localEnd),
      ],
    ];
    final values=List.filled(buckets.length,'(?,?,?,?)').join(',');
    final rows=await db.rawQuery('''
      WITH buckets(from_day,until_day,start_at,end_at) AS (VALUES $values)
      SELECT b.from_day,b.until_day,
        (SELECT COUNT(*) FROM tasks
          WHERE deleted_at IS NULL AND is_completed=1
          AND completed_at>=b.start_at AND completed_at<b.end_at) AS task_count,
        (SELECT COUNT(*) FROM habit_logs hl JOIN habits h ON h.id=hl.habit_id
          WHERE h.deleted_at IS NULL AND hl.date>=b.from_day AND hl.date<b.until_day) AS habit_count,
        (SELECT COUNT(*) FROM reflections
          WHERE deleted_at IS NULL AND entry_type='observation'
          AND created_at>=b.start_at AND created_at<b.end_at) AS observation_count
      FROM buckets b ORDER BY b.from_day
    ''',args);
    return ReviewTrend.fromRows(window,rows);
  }

  Future<List<TodayTimelineItem>> getTodayTimeline() async =>
      (await getPeriodTimeline()).items;

  Future<ReviewPeriodTimeline> getPeriodTimeline({
    String period = 'today',
    int offset = 0,
    int limit = 40,
  }) async {
    if (period != 'today' && period != 'week' && period != 'month') {
      throw ArgumentError.value(period, 'period', 'Unsupported review period');
    }
    if (offset < 0 || offset > 1000000 || limit < 1 || limit > 40) {
      throw RangeError('Invalid review timeline page');
    }
    final sourceLimit = offset + limit + 1;
    await LocalProductCoreSchema.ensureReady();
    await LocalBehaviorEventSchema.ensureReady();
    final db = await LocalDb().database;
    final now = DateTime.now();
    final start = switch (period) {
      'week' => LocalTimeBoundary.weekStart(now),
      'month' => LocalTimeBoundary.addCalendarDays(
          LocalTimeBoundary.dayStart(now), -29),
      _ => LocalTimeBoundary.dayStart(now),
    };
    final range = LocalTimeBoundary.range(
      start, LocalTimeBoundary.dayEnd(now),
    );
    final todayDate = LocalTimeBoundary.dateKey(now);
    // The original today-only metadata guard is retained for today's path.
    final habitDateFilter = period == 'today' ? 'AND be.metadata = ?' : '';
    final eventArgs = <Object?>[
      range.startUtc,
      range.endUtc,
      if (period == 'today') '{"date":"$todayDate"}',
    ];

    final events = await db.rawQuery('''
      SELECT 'event:' || be.id AS id,
        be.event_type AS kind,
        COALESCE(t.title, h.name, '') AS title,
        be.duration_min AS duration_min,
        be.occurred_at AS occurred_at
      FROM behavior_events be
      LEFT JOIN tasks t
        ON be.entity_type = 'task' AND t.id = be.entity_id
        AND t.deleted_at IS NULL AND t.is_completed = 1
      LEFT JOIN habits h
        ON be.entity_type = 'habit' AND h.id = be.entity_id
        AND h.deleted_at IS NULL
      WHERE be.is_deleted = 0
        AND be.occurred_at >= ? AND be.occurred_at < ?
        AND (
          (be.event_type = 'task_completed' AND t.id IS NOT NULL)
          OR (be.event_type = 'habit_checked' AND h.id IS NOT NULL
              $habitDateFilter)
          OR be.event_type = 'session_ended'
        )
      ORDER BY be.occurred_at DESC, be.id DESC
      LIMIT ?
    ''', [...eventArgs, sourceLimit]);

    final reflections = await db.rawQuery('''
      SELECT 'reflection:' || id AS id, entry_type AS kind,
        content AS title, 0 AS duration_min, created_at AS occurred_at
      FROM reflections
      WHERE deleted_at IS NULL
        AND entry_type IN ('observation', 'reflection')
        AND created_at >= ? AND created_at < ?
      ORDER BY created_at DESC, id DESC
      LIMIT ?
    ''', [range.startUtc, range.endUtc, sourceLimit]);

    final totals = await db.rawQuery('''
      SELECT COUNT(*) AS observation_count
      FROM reflections
      WHERE deleted_at IS NULL AND entry_type = 'observation'
        AND created_at >= ? AND created_at < ?
    ''', [range.startUtc, range.endUtc]);
    final count = totals.first['observation_count'];
    if (count is! int) {
      throw StateError('Invalid observation count');
    }
    final items = TodayTimelineItem.sorted([...events, ...reflections]
        .map((row) => TodayTimelineItem.fromJson(Map<String, dynamic>.from(row)))
        .whereType<TodayTimelineItem>());
    return ReviewPeriodTimeline(
      items: items.skip(offset).take(limit).toList(growable: false),
      observationCount: count,
      hasMore: items.length > offset + limit,
    );
  }
}
