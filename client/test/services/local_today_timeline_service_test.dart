import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slowlight/db/local_behavior_event_schema.dart';
import 'package:slowlight/db/local_db.dart';
import 'package:slowlight/db/local_product_core_schema.dart';
import 'package:slowlight/services/local_today_timeline_service.dart';
import 'package:slowlight/models/review_window.dart';
import 'package:slowlight/models/review_timeline.dart';
import 'package:slowlight/models/review_overview.dart';
import 'package:slowlight/services/local_review_timeline.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../helpers/isolated_test_db.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late String dbPath;

  setUpAll(() async {
    dbPath = p.join(
      await useIsolatedTestDb('today_timeline'),
      'slowlight_offline.db',
    );
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    LocalBehaviorEventSchema.resetForTest();
    await LocalDb().close();
    await databaseFactory.deleteDatabase(dbPath);
    await LocalProductCoreSchema.ensureReady();
    await LocalBehaviorEventSchema.ensureReady();
  });

  tearDown(() async {
    await LocalDb().close();
    LocalBehaviorEventSchema.resetForTest();
    await databaseFactory.deleteDatabase(dbPath);
  });

  test('真实时间点混排任务、习惯、专注、观察；撤销后事实立即消失', () async {
    final db = await LocalDb().database;
    final now = DateTime.now();
    final date = '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final iso = now.toUtc().toIso8601String();

    final listId = await db.insert('lists', {
      'name': '今日', 'created_at': iso, 'updated_at': iso,
    });
    final taskId = await db.insert('tasks', {
      'list_id': listId, 'title': '整理笔记',
      'is_completed': 0, 'created_at': iso, 'updated_at': iso,
    });
    await db.update('tasks',
      {'is_completed': 1, 'completed_at': iso},
      where: 'id = ?', whereArgs: [taskId]);

    final habitId = await db.insert('habits', {
      'name': '阅读', 'created_at': iso, 'updated_at': iso,
    });
    await db.insert('habit_logs', {
      'habit_id': habitId, 'date': date, 'created_at': iso,
    });
    // 补记昨天的习惯，实际归属昨天，不能算成今天的行为。
    final previous = now.subtract(const Duration(days: 1));
    final previousDate =
        '${previous.year.toString().padLeft(4, '0')}-'
        '${previous.month.toString().padLeft(2, '0')}-'
        '${previous.day.toString().padLeft(2, '0')}';
    await db.insert('habit_logs', {
      'habit_id': habitId, 'date': previousDate, 'created_at': iso,
    });
    final sessionId = await db.insert('work_sessions', {
      'session_type': 'work',
      'started_at': now.subtract(const Duration(minutes: 25)).toUtc().toIso8601String(),
      'ended_at': null, 'duration_sec': 1500,
      'created_at': iso,
    });
    await db.update('work_sessions', {'ended_at': iso},
      where: 'id = ?', whereArgs: [sessionId]);
    await db.insert('reflections', {
      'entry_type': 'observation',
      'content': '今天想记录一点变化',
      'created_at': iso, 'updated_at': iso,
    });

    final service = LocalTodayTimelineService();
    final rows = await service.getTodayTimeline();
    expect(rows.map((e) => e.kind).toSet(), {
      'task_completed', 'habit_checked', 'session_ended', 'observation',
    });
    expect(rows.length, 4);

    await db.update('tasks',
      {'is_completed': 0, 'completed_at': null},
      where: 'id = ?', whereArgs: [taskId]);
    await db.delete('habit_logs',
      where: 'habit_id = ?', whereArgs: [habitId]);
    final corrected = await service.getTodayTimeline();
    expect(corrected.map((e) => e.kind).toSet(), {
      'session_ended', 'observation',
    });
  });
  test('周期观察总量不受40条可见事件截断，按本地日历跨期统计', () async {
    final db = await LocalDb().database;
    final now = DateTime.now();
    final today = now.toUtc().toIso8601String();
    for (var i = 0; i < 45; i++) {
      await db.insert('reflections', {
        'entry_type': 'observation',
        'content': '今日观察$i',
        'created_at': today,
        'updated_at': today,
      });
    }
    final older = DateTime(now.year, now.month, now.day - 10, 12)
        .toUtc().toIso8601String();
    await db.insert('reflections', {
      'entry_type': 'observation',
      'content': '十天前的观察',
      'created_at': older,
      'updated_at': older,
    });
    await db.insert('reflections', {
      'entry_type': 'observation',
      'content': '已删除',
      'created_at': today,
      'updated_at': today,
      'deleted_at': today,
    });
    await db.insert('reflections', {
      'entry_type': 'reflection',
      'content': '反思不是观察',
      'created_at': today,
      'updated_at': today,
    });

    final service = LocalTodayTimelineService();
    final daily = await service.getPeriodTimeline();
    final weekly = await service.getPeriodTimeline(period: 'week');
    final rolling = await service.getPeriodTimeline(period: 'month');
    expect(daily.observationCount, 45);
    expect(weekly.observationCount, 45);
    expect(rolling.observationCount, 46);
    expect(daily.items.length, 40);
    expect(daily.hasMore, isTrue);
    expect(rolling.items.length, 40);
    expect(rolling.hasMore, isTrue);
    expect(rolling.items.first.kind, 'observation');
    final next = await service.getPeriodTimeline(period: 'month', offset: 40);
    expect(next.items.length, 7);
    expect(next.observationCount, 46);
    expect(next.hasMore, isFalse);
    expect({...rolling.items.map((e) => e.id), ...next.items.map((e) => e.id)}.length, 47);
    final beyond = await service.getPeriodTimeline(period: 'month', offset: 80);
    expect(beyond.items, isEmpty);
    expect(beyond.hasMore, isFalse);
    await expectLater(
      service.getPeriodTimeline(period: 'year'), throwsArgumentError,
    );
    await expectLater(
      service.getPeriodTimeline(period: 'month', limit: 41), throwsRangeError,
    );
  });

  test('versioned core counts use actual records, civil habit date and full totals', () async {
    final db=await LocalDb().database;
    final day=DateTime(2026,8,21);
    final from=day.toUtc().toIso8601String();
    final until=DateTime(2026,8,22).toUtc().toIso8601String();
    final later=DateTime(2026,8,24,12).toUtc().toIso8601String();
    final list=await db.insert('lists',{'name':'review','created_at':from,'updated_at':from});
    Future<int> task(String stamp,{int complete=1,String? deleted})=>db.insert('tasks',{
      'list_id':list,'title':'task','is_completed':complete,'completed_at':stamp,
      'output_level':'S','created_at':from,'updated_at':from,'deleted_at':deleted,
    });
    await task(day.add(const Duration(microseconds:1)).toUtc().toIso8601String());
    await task(DateTime(2026,8,22).add(const Duration(microseconds:1)).toUtc().toIso8601String());
    await task(from,complete:0);await task(from,deleted:from);
    final habit=await db.insert('habits',{'name':'read','created_at':from,'updated_at':from});
    for(final key in ['a','b']){
      await db.insert('habit_logs',{'habit_id':habit,'date':'2026-08-21',
        'occurrence_key':key,'created_at':later});
    }
    await db.insert('habit_logs',{'habit_id':habit,'date':'2026-08-22',
      'occurrence_key':'c','created_at':from});
    Future<void> session(String type,int seconds,String? ended) async {
      await db.insert('work_sessions',{'session_type':type,'started_at':from,
        'ended_at':ended,'duration_sec':seconds,'created_at':from});
    }
    final finish=day.add(const Duration(minutes:2)).toUtc().toIso8601String();
    await session('work',81,finish);
    await session('work',0,finish);
    await session('work',30,null);
    await session('work',30,until);
    await session('break',60,finish);
    for(var i=0;i<45;i++){
      await db.insert('reflections',{'entry_type':'observation','content':'o',
        'created_at':from,'updated_at':from});
    }
    await db.insert('reflections',{'entry_type':'observation','content':'deleted',
      'created_at':from,'updated_at':from,'deleted_at':from});
    await db.insert('reflections',{'entry_type':'reflection','content':'r',
      'created_at':from,'updated_at':from});
    final window=ReviewWindow.resolve(ReviewPeriod.custom,now:day,
      customStart:'2026-08-21',customEnd:'2026-08-21');
    final facts=await LocalTodayTimelineService().getCoreFacts(window);
    expect(facts.taskCount,1);
    expect(facts.habitCount,2);
    expect(facts.focusCount,1);
    expect(facts.focusSeconds,81);
    expect(facts.observationCount,45);
    expect(facts.reflectionCount,1);
    expect(facts.counts.containsKey('output'),isFalse);
    final trend=await LocalTodayTimelineService().getTrend(window);
    expect(trend.buckets.single.taskCount,facts.taskCount);
    expect(trend.buckets.single.habitCount,facts.habitCount);
    expect(trend.buckets.single.observationCount,facts.observationCount);
    expect(trend.buckets.single.total,48);
    final twoDays=ReviewWindow.resolve(ReviewPeriod.custom,now:day,
      customStart:'2026-08-20',customEnd:'2026-08-21');
    final two=await LocalTodayTimelineService().getTrend(twoDays);
    expect(two.buckets.map((b)=>b.total),[0,48]);
    final selection=ReviewTimelineSelection(window,extendedCoverage:ReviewCoverage.confirmed,modeGeneration:0);
    final all=<ReviewFact>[];
    ReviewTimelineCursor? before;
    do {
      final page=await LocalReviewTimeline.load(selection,limit:7,before:before);
      all.addAll(page.items);
      expect(page.partial,isFalse);
      before=page.next;
    } while(before!=null&&all.length<=100);
    expect(all.length,50);
    expect(all.map((r)=>r.identity).toSet().length,50);
    for(final entry in facts.counts.entries){
      expect(all.where((r)=>r.kind==entry.key).length,entry.value);
    }
    expect(all.where((r)=>r.kind=='habit_checked').every((r)=>r.occurredAt==null&&r.entityId==habit),isTrue);
    expect(all.singleWhere((r)=>r.kind=='session_ended').durationSeconds,81);
    final tag=await db.insert('tags',{'name':'review tag','created_at':from,'updated_at':from});
    await db.insert('habit_tags',{'habit_id':habit,'tag_id':tag});
    final filtered=ReviewTimelineSelection(window,kind:'habit_checked',tagId:tag,
      extendedCoverage:ReviewCoverage.confirmed,modeGeneration:0);
    final p=await LocalReviewTimeline.load(filtered);
    expect(p.items.length,2);
    expect(p.items.every((r)=>r.entityId==habit),isTrue);
    final first=await LocalReviewTimeline.load(selection,limit:1);
    await expectLater(LocalReviewTimeline.load(filtered,before:first.next),throwsArgumentError);
    final missing=ReviewTimelineSelection(window,tagId:tag+999,
      extendedCoverage:ReviewCoverage.confirmed,modeGeneration:0);
    await expectLater(LocalReviewTimeline.load(missing),throwsStateError);
  });

}
