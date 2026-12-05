import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/models/review_window.dart';
import 'package:slowlight/models/review_core_facts.dart';
import 'package:slowlight/models/review_trend.dart';

void main() {
  ReviewWindow window(ReviewPeriod period,{DateTime? now,String? start,String? end}) =>
    ReviewWindow.resolve(period,now:now??DateTime.utc(2026,12,5,12),
      accountTimezone:'America/Los_Angeles',accountId:7,
      customStart:start,customEnd:end);

  test('six periods end at today except explicit custom civil dates', () {
    final expected={
      ReviewPeriod.today:'2026-12-05',ReviewPeriod.week:'2026-11-30',
      ReviewPeriod.month:'2026-12-01',ReviewPeriod.quarter:'2026-10-01',
      ReviewPeriod.year:'2026-01-01',
    };
    for(final entry in expected.entries){
      final w=window(entry.key);
      expect(w.firstDay,entry.value);
      expect(w.lastDay,'2026-12-05');
      expect(w.untilDay,'2026-12-06');
    }
    final custom=window(ReviewPeriod.custom,start:'2024-02-29',end:'2024-03-01');
    expect(custom.days,2);
    expect(custom.untilDay,'2024-03-02');
    expect(()=>window(ReviewPeriod.custom,start:'2026-02-30',end:'2026-03-01'),throwsFormatException);
    expect(()=>window(ReviewPeriod.custom,start:'2026-03-02',end:'2026-03-01'),throwsFormatException);
    expect(()=>window(ReviewPeriod.custom,start:'2024-01-01',end:'2025-01-01'),throwsFormatException);
  });

  test('account civil days cross DST in 23 or 25 hours, not fixed elapsed days', () {
    final spring=window(ReviewPeriod.custom,start:'2026-03-08',end:'2026-03-08');
    final fall=window(ReviewPeriod.custom,start:'2026-11-01',end:'2026-11-01');
    expect(spring.days,1);
    expect(spring.utcRange.startUtc,'2026-03-08T08:00:00.000Z');
    expect(spring.utcRange.endUtc,'2026-03-09T07:00:00.000Z');
    expect(fall.utcRange.startUtc,'2026-11-01T07:00:00.000Z');
    expect(fall.utcRange.endUtc,'2026-11-02T08:00:00.000Z');
    final zoneToday=window(ReviewPeriod.today,now:DateTime.utc(2026,1,1,2));
    expect(zoneToday.firstDay,'2025-12-31');
    expect(zoneToday.comparison!.previous.firstDay,'2025-12-30');
  });

  test('comparison uses equal civil-day coverage including short previous period', () {
    final march=window(ReviewPeriod.month,now:DateTime.utc(2026,3,31,12));
    expect(march.days,31);
    final pair=march.comparison!;
    expect(pair.current.lastDay,'2026-03-28');
    expect(pair.previous.firstDay,'2026-02-01');
    expect(pair.previous.lastDay,'2026-02-28');
    expect(pair.current.days,pair.previous.days);
    final quarter=window(ReviewPeriod.quarter,now:DateTime.utc(2026,1,12,12));
    expect(quarter.comparison!.previous.firstDay,'2025-10-01');
    expect(quarter.comparison!.previous.lastDay,'2025-10-12');
    final future=window(ReviewPeriod.custom,start:'2026-12-01',end:'2026-12-31');
    expect(future.includesFuture,isTrue);
    expect(future.comparison,isNull);
  });

  test('native totals reject missing kinds, duplicate kinds, mismatched account/window', () {
    final w=window(ReviewPeriod.today);
    final rows=[for(final kind in ReviewCoreFacts.kinds)
      {'kind':kind,'count':kind=='session_ended'?2:0,
        'duration_seconds':kind=='session_ended'?81:0}];
    final data=<String,dynamic>{'window_version':1,'projection':'core_counts',
      'account_id':7,'timezone':w.accountTimezone,'from_day':w.firstDay,
      'until_day':w.untilDay,'from_utc':w.utcRange.startUtc,
      'until_utc':w.utcRange.endUtc,'core_counts':rows};
    expect(ReviewCoreFacts.fromJson(w,data).focusSeconds,81);
    expect(()=>ReviewCoreFacts.fromJson(w,{...data,'account_id':8}),throwsFormatException);
    expect(()=>ReviewCoreFacts.fromJson(w,{...data,'until_day':'2026-12-07'}),throwsFormatException);
    expect(()=>ReviewCoreFacts.fromRows(w,rows.take(4).toList()),throwsFormatException);
    expect(()=>ReviewCoreFacts.fromRows(w,[...rows.take(4),rows.first]),throwsFormatException);
  });

  test('trend buckets are bounded, contiguous, civil and exclude future dates',(){
    final week=window(ReviewPeriod.week);
    expect(week.trendBuckets.length,6);
    expect(week.trendBuckets.first.firstDay,'2026-11-30');
    expect(week.trendBuckets.last.lastDay,'2026-12-05');
    for(final p in [ReviewPeriod.month,ReviewPeriod.quarter,ReviewPeriod.year]){
      final w=window(p),b=window(p).trendBuckets;
      expect(b.length,lessThanOrEqualTo(12));
      expect(b.first.firstDay,w.firstDay);
      expect(b.last.untilDay,w.untilDay);
      for(var i=1;i<b.length;i++){expect(b[i-1].untilDay,b[i].firstDay);}
    }
    final leap=window(ReviewPeriod.custom,start:'2024-01-01',end:'2024-12-31');
    expect(leap.trendBuckets.length,12);
    final future=window(ReviewPeriod.custom,start:'2026-12-01',end:'2026-12-31');
    expect(future.trendBuckets.last.lastDay,'2026-12-05');
    expect(window(ReviewPeriod.custom,start:'2026-12-06',end:'2026-12-31').trendBuckets,isEmpty);
    final spring=window(ReviewPeriod.custom,start:'2026-03-08',end:'2026-03-09');
    expect(spring.trendBuckets.first.utcRange.startUtc,'2026-03-08T08:00:00.000Z');
    expect(spring.trendBuckets.first.utcRange.endUtc,'2026-03-09T07:00:00.000Z');
  });

  test('trend rows reject missing, duplicate, out of order and malformed data',(){
    final w=window(ReviewPeriod.week);
    final rows=[for(final b in w.trendBuckets)
      {'from_day':b.firstDay,'until_day':b.untilDay,'task_count':2,'habit_count':3,'observation_count':4}];
    expect(ReviewTrend.fromRows(w,rows).buckets.first.total,9);
    expect(()=>ReviewTrend.fromRows(w,rows.skip(1).toList()),throwsFormatException);
    expect(()=>ReviewTrend.fromRows(w,rows.reversed.toList()),throwsFormatException);
    expect(()=>ReviewTrend.fromRows(w,[{...rows.first,'task_count':-1},...rows.skip(1)]),throwsFormatException);
    expect(()=>ReviewTrend.fromRows(w,[{...rows.first,'habit_count':null},...rows.skip(1)]),throwsFormatException);
    final data={'window_version':1,'projection':'core_trend','account_id':7,
      'timezone':w.accountTimezone,'from_day':w.firstDay,'until_day':w.untilDay,
      'from_utc':w.utcRange.startUtc,'until_utc':w.utcRange.endUtc,
      'bucket_days':1,'buckets':rows};
    expect(ReviewTrend.fromJson(w,data).buckets.length,6);
    expect(()=>ReviewTrend.fromJson(w,{...data,'account_id':8}),throwsFormatException);
  });

}
