import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/models/review_overview.dart';
import 'package:slowlight/models/review_timeline.dart';
import 'package:slowlight/models/review_window.dart';

void main() {
  final window=ReviewWindow.resolve(ReviewPeriod.custom,accountId:7,
      accountTimezone:'Asia/Shanghai',customStart:'2026-02-01',customEnd:'2026-02-28');
  final selection=ReviewTimelineSelection(window,extendedCoverage:ReviewCoverage.protocolOnly,
      modeGeneration:1);
  Map<String,Object?> output(int id)=>{'kind':'output','fact_id':id,'entity_id':id,
    'day':'2026-02-01','source_day':'2026-02-01','period_end':'',
    'occurred_at':null,'sort_at':'','title':'result','duration_seconds':0,
    'type_name':'type','source_name':'manual'};
  Map<String,dynamic> payload(List<Map<String,Object?>> rows,{bool more=false})=>{
    'window_version':1,'projection':'timeline','account_id':7,'timezone':window.accountTimezone,
    'from_day':window.firstDay,'until_day':window.untilDay,
    'from_utc':window.utcRange.startUtc,'until_utc':window.utcRange.endUtc,
    'include_extended':true,'kind':'','tag_id':0,'rows':rows,'has_more':more,
  };

  test('cursor binds scope and enforces strict descending numeric identity',(){
    final first=ReviewTimelinePage.fromJson(selection,payload([output(10)],more:true),limit:1);
    expect(first.items.single.identity,'cloud:7:output:10');
    expect(first.items.single.serverIdentity,isTrue);
    expect(first.items.single.occurredAt,isNull);
    final next=ReviewTimelinePage.fromJson(selection,payload([output(9)]),limit:1,before:first.next);
    expect(next.items.single.id,9);
    expect(next.hasMore,isFalse);
    expect(()=>ReviewTimelinePage.fromJson(selection,payload([output(10)]),limit:1,before:first.next),
      throwsFormatException);
    final other=ReviewTimelineSelection(window,kind:'output',
      extendedCoverage:ReviewCoverage.protocolOnly,modeGeneration:1);
    expect(()=>other.query(1,first.next),throwsArgumentError);
  });
  test('mismatched scope or filter, fabricated time and missing page evidence fail closed',(){
    for(final bad in [
      {...payload([output(1)]),'account_id':8},
      {...payload([output(1)]),'tag_id':5},
      payload([{...output(1),'sort_at':'2026-01-31T16:00:00Z'}]),
      payload([{...output(1),'occurred_at':'2026-02-28T16:00:00Z',
        'sort_at':'2026-02-28T16:00:00Z'}]),
      payload([output(1),output(1)]),
      payload([],more:true),
    ]){
      expect(()=>ReviewTimelinePage.fromJson(selection,bad,limit:2),throwsFormatException);
    }
    expect(selection.coverageFor('rest'),ReviewCoverage.protocolOnly);
    final closed=ReviewTimelineSelection(window,kind:'output',
        extendedCoverage:ReviewCoverage.notEnabled,modeGeneration:1);
    expect(closed.includesNative,isFalse);
    expect(closed.includesExtended,isFalse);
    expect(closed.coverageFor('output'),ReviewCoverage.notEnabled);
  });
}
