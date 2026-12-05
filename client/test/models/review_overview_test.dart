import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/models/review_overview.dart';
import 'package:slowlight/models/review_window.dart';

void main() {
  final window=ReviewWindow.resolve(ReviewPeriod.month,
    now:DateTime.utc(2026,2,28,12),accountId:7,accountTimezone:'Asia/Shanghai');
  final payload=<String,dynamic>{
    'window_version':1,'projection':'extended_counts','account_id':7,
    'timezone':window.accountTimezone,'from_day':window.firstDay,
    'until_day':window.untilDay,'from_utc':window.utcRange.startUtc,
    'until_utc':window.utcRange.endUtc,
    'rest_coverage':'verified_protocol_only','rest_invalid_count':0,
    'extended_counts':[
      {'kind':'output','count':10,'duration_seconds':0},
      {'kind':'summary','count':2,'duration_seconds':0},
      {'kind':'rest','count':3,'duration_seconds':85},
    ],
  };
  test('all sources retain coverage; cloud rest is never a certified historical comparison', () {
    final facts=ReviewExtendedFacts.fromJson(window,payload);
    final overview=ReviewOverview(window,null,facts);
    expect(overview.measure('output').count,10);
    expect(overview.measure('summary').count,2);
    expect(overview.measure('rest').seconds,85);
    expect(overview.measure('rest').coverage,ReviewCoverage.protocolOnly);
    expect(overview.measure('rest').comparable,isFalse);
    expect(overview.measure('task_completed').count,isNull);
    expect(overview.measure('task_completed').coverage,ReviewCoverage.unavailable);
    final partial=ReviewExtendedFacts.fromJson(window,{...payload,'rest_invalid_count':1});
    expect(partial.rest.coverage,ReviewCoverage.partial);
    expect(partial.rest.count,3);
    expect(partial.output.comparable,isTrue);
  });

  test('missing or wrong extended contract is not a confirmed zero', () {
    for(final bad in [
      {...payload,'account_id':8},
      {...payload,'until_day':'2026-03-02'},
      {...payload,'rest_coverage':null},
      {...payload,'rest_invalid_count':-1},
      {...payload,'extended_counts':[]},
      {...payload,'extended_counts':[
        {'kind':'output','count':1,'duration_seconds':0},
        {'kind':'output','count':1,'duration_seconds':0},
        {'kind':'rest','count':0,'duration_seconds':2},
      ]},
    ]) {
      expect(()=>ReviewExtendedFacts.fromJson(window,bad),throwsFormatException);
    }
    expect(ReviewExtendedFacts.notEnabled.rest.count,isNull);
    expect(ReviewExtendedFacts.unavailable.summary.count,isNull);
  });
}
