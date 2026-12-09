import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/models/review_core_facts.dart';
import 'package:slowlight/models/reflection_entry.dart';
import 'package:slowlight/services/api/reflection_api.dart';
import 'package:slowlight/models/review_overview.dart';
import 'package:slowlight/models/review_timeline.dart';
import 'package:slowlight/models/review_trend.dart';
import 'package:slowlight/models/review_window.dart';
import 'package:slowlight/models/tag.dart';
import 'package:slowlight/ui/fx.dart';
import 'package:slowlight/widgets/review/review_period_workspace.dart';

import '../support/fx_test_host.dart';

Future<ReviewWindow> _window(ReviewPeriod period,{
  DateTime? now,String? customStart,String? customEnd,
}) async=>ReviewWindow.resolve(period,now:DateTime(2026,12,5,12),
    customStart:customStart,customEnd:customEnd);

ReviewOverview _overview(ReviewWindow window,int tasks)=>ReviewOverview(
  window,
  ReviewCoreFacts.fromRows(window,[
    for(final kind in ReviewCoreFacts.kinds)
      {'kind':kind,'count':kind=='task_completed'?tasks:0,'duration_seconds':0},
  ]),
  const ReviewExtendedFacts(
    output:ReviewMeasure(0,ReviewCoverage.confirmed),
    summary:ReviewMeasure(0,ReviewCoverage.confirmed),
    rest:ReviewMeasure(0,ReviewCoverage.confirmed,seconds:0),
  ),
);

ReviewTrend _trend(ReviewWindow w,int tasks)=>ReviewTrend.fromRows(w,[
  for(final b in w.trendBuckets)
    {'from_day':b.firstDay,'until_day':b.untilDay,'task_count':tasks,
      'habit_count':0,'observation_count':0},
]);

Future<ReviewTimelineSelection> _selection(ReviewWindow w,{String? kind,int? tagId}) async=>
  ReviewTimelineSelection(w,kind:kind,tagId:tagId,
    extendedCoverage:ReviewCoverage.confirmed,modeGeneration:0);

Map<String,Object?> _row(ReviewTimelineSelection s,int id,String kind,{
  String title='事实',bool invalid=false,
})=>{'kind':kind,'fact_id':id,'entity_id':id,'day':s.window.lastDay,
  'source_day':s.window.lastDay,'period_end':'','occurred_at':null,'sort_at':'',
  'title':title,'duration_seconds':kind=='rest'?1:0,
  'type_name':'','source_name':'','invalid_rest':invalid};

Future<void> _pumpHost(WidgetTester tester,Widget workspace,{
  Size size=const Size(360,800),double scale=1.3,
  TargetPlatform platform=TargetPlatform.android,
}) async{
  debugDefaultTargetPlatformOverride=platform;
  tester.view.devicePixelRatio=1;
  tester.view.physicalSize=size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(buildFxTestHost(
    home:Scaffold(body:workspace),
    builder:(context,child)=>MediaQuery(
      data:MediaQuery.of(context).copyWith(textScaler:TextScaler.linear(scale),
        disableAnimations:true),child:child!),
  ));
  await tester.pump();
}

void main(){
  testWidgets('wrong overview period and timeline selection cannot publish facts', (tester) async {
    await _pumpHost(tester,ReviewPeriodWorkspace(
      loadTodayQuestions:()async=>{'questions':[]},
      onOpenRelated:(_){},resolveWindow:_window,
      loadOverview:(w)async=>_overview(await _window(ReviewPeriod.week),99),
      openTimeline:(w,{String? kind,int? tagId})async=>
          _selection(await _window(ReviewPeriod.week),kind:kind,tagId:tagId),
      loadTags:(_)async=>const <Tag>[],
      loadTrend:(w)async=>_trend(w,0),
      loadResponse:(_)async=>null,
      loadPage:(s,{int limit=40,ReviewTimelineCursor? before})async=>
        ReviewTimelinePage.fromRows(s,[_row(s,1,'task_completed',title:'错期事实')],
            limit:limit,hasMore:false,before:before),
    ));
    await tester.pumpAndSettle();
    expect(find.text('99'),findsNothing);
    expect(find.text('错期事实'),findsNothing);
    expect(find.text('回看事实，留下自己的理解'),findsNothing);
    expect(find.byKey(const ValueKey('review.period.refresh')),findsOneWidget);
    expect(tester.takeException(),isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('period switch rejects late overview; custom date controls and confirmed zero stay distinct',
    (tester) async {
    final pending=Completer<ReviewOverview>();
    ReviewWindow? oldWindow;
    await _pumpHost(tester,ReviewPeriodWorkspace(
      loadTodayQuestions:()async=>{'questions':[]},
      onOpenRelated:(_){},resolveWindow:_window,openTimeline:_selection,
      loadTags:(_)async=>const <Tag>[],loadTrend:(w)async=>_trend(w,0),loadResponse:(_)async=>null,
      loadOverview:(w){
        if(w.period==ReviewPeriod.today){oldWindow=w;return pending.future;}
        return Future.value(_overview(w,7));
      },
      loadPage:(s,{int limit=40,ReviewTimelineCursor? before})async=>
        ReviewTimelinePage.fromRows(s,const [],limit:limit,hasMore:false,before:before),
    ));
    await tester.pump(const Duration(milliseconds:200));
    expect(oldWindow,isNotNull);
    final week=find.byKey(const ValueKey('review.period.week'));
    await tester.tap(week);
    await tester.pumpAndSettle();
    final taskMetric=find.byKey(const ValueKey('review.period.metric.task_completed'));
    expect(find.descendant(of:taskMetric,matching:find.text('7')),findsOneWidget);
    pending.complete(_overview(oldWindow!,99));
    await tester.pumpAndSettle();
    expect(find.descendant(of:taskMetric,matching:find.text('7')),findsOneWidget);
    expect(find.text('99'),findsNothing);
    final custom=find.byKey(const ValueKey('review.period.custom'));
    await tester.ensureVisible(custom);
    await tester.tap(custom);
    await tester.pumpAndSettle();
    expect(find.text('日期范围'),findsOneWidget);
    final range=find.byKey(const ValueKey('review.custom.range'));
    expect(range,findsOneWidget);
    await tester.ensureVisible(range);
    await tester.tap(range);
    await tester.pumpAndSettle();
    expect(find.text('选择日期范围'),findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('选择日期范围'),findsNothing);
    expect(tester.takeException(),isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('invalid empty first page remains partial and can load its next raw cursor',
    (tester) async{
    var calls=0;
    await _pumpHost(tester,ReviewPeriodWorkspace(
      loadTodayQuestions:()async=>{'questions':[]},
      onOpenRelated:(_){},resolveWindow:_window,openTimeline:_selection,
      loadTags:(_)async=>const <Tag>[],loadTrend:(w)async=>_trend(w,0),loadResponse:(_)async=>null,
      loadOverview:(w)async=>_overview(w,0),
      loadPage:(s,{int limit=40,ReviewTimelineCursor? before})async{
        calls++;
        if(before==null)return ReviewTimelinePage.fromRows(s,[
          for(var i=limit;i>0;i--)_row(s,i,'rest',invalid:true),
        ],limit:limit,hasMore:true,allowInvalidLocalRest:true);
        expect(before.kind,'rest');
        return ReviewTimelinePage.fromRows(s,[_row(s,1,'output',title:'下一页成果')],
          limit:limit,hasMore:false,before:before);
      },
    ));
    await tester.pumpAndSettle();
    final more=find.byKey(const ValueKey('review.period.more'));
    await tester.scrollUntilVisible(more,250,scrollable:find.byType(Scrollable).first);
    expect(find.text('没有符合条件的记录'),findsNothing);
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(calls,2);
    expect(find.text('下一页成果'),findsOneWidget);
    expect(more,findsNothing);
    expect(tester.takeException(),isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('UI-32 回顾复盘说明按需查看且未知指标及工具保留',
    (tester) async{
    String? opened;
    await _pumpHost(tester,ReviewPeriodWorkspace(
      loadTodayQuestions:()async=>{'questions':[]},
      onOpenRelated:(tool)=>opened=tool,resolveWindow:_window,openTimeline:_selection,
      loadTags:(_)async=>const <Tag>[],loadTrend:(w)async=>_trend(w,0),loadResponse:(_)async=>null,
      loadOverview:(w)async=>ReviewOverview(w,null,ReviewExtendedFacts.unavailable),
      loadPage:(s,{int limit=40,ReviewTimelineCursor? before})async=>
        ReviewTimelinePage.fromRows(s,const [],limit:limit,hasMore:false,before:before),
    ),size:const Size(1100,720),scale:1,platform:TargetPlatform.windows);
    await tester.pumpAndSettle();
    final metric=find.byKey(const ValueKey('review.period.metric.task_completed'));
    expect(find.descendant(of:metric,matching:find.text('—')),findsOneWidget);
    expect(find.descendant(of:metric,matching:find.text('0')),findsNothing);
    expect(find.textContaining('AI 内容不计作事实'),findsNothing);
    final help=find.byKey(const ValueKey('review.period.reflection.help'));
    await tester.ensureVisible(help);
    await tester.tap(help);
    await tester.pumpAndSettle();
    expect(find.textContaining('AI 内容不计作事实'),findsOneWidget);
    Navigator.of(tester.element(find.textContaining('AI 内容不计作事实'))).pop();
    await tester.pumpAndSettle();
    expect(find.textContaining('AI 内容不计作事实'),findsNothing);
    final legacy=find.widgetWithText(FxButton,'近 30 天任务');
    await tester.ensureVisible(legacy);
    await tester.tap(legacy);
    await tester.pumpAndSettle();
    expect(opened,'rolling');
    expect(tester.takeException(),isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('equal-day comparison uses authoritative counts and does not compare unknown coverage',
    (tester) async{
    final calls=<ReviewWindow>[];
    await _pumpHost(tester,ReviewPeriodWorkspace(
      loadTodayQuestions:()async=>{'questions':[]},
      onOpenRelated:(_){},resolveWindow:_window,openTimeline:_selection,
      loadTags:(_)async=>const <Tag>[],loadTrend:(w)async=>_trend(w,0),loadResponse:(_)async=>null,
      loadOverview:(w)async{
        calls.add(w);
        final prior=w.firstDay=='2026-11-23';
        final value=_overview(w,prior?2:5);
        return ReviewOverview(w,value.core,const ReviewExtendedFacts(
          output:ReviewMeasure.unavailable(),
          summary:ReviewMeasure(0,ReviewCoverage.confirmed),
          rest:ReviewMeasure(0,ReviewCoverage.protocolOnly,seconds:0),
        ));
      },
      loadPage:(s,{int limit=40,ReviewTimelineCursor? before})async=>
        ReviewTimelinePage.fromRows(s,const [],limit:limit,hasMore:false,before:before),
    ),size:const Size(1100,800),scale:1,platform:TargetPlatform.windows);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('review.period.week')));
    await tester.pumpAndSettle();
    final task=find.byKey(const ValueKey('review.period.comparison.task_completed'));
    await tester.ensureVisible(task);
    expect(find.descendant(of:task,matching:find.text('+3')),findsOneWidget);
    final overview=find.byKey(const ValueKey('review.period.overview'));
    expect(find.descendant(of:overview,matching:task),findsOneWidget);
    expect(find.text('同期对照'),findsNothing);
    expect(find.textContaining('不代表 0'),findsNothing);
    expect(find.textContaining('等长'),findsNothing);
    expect(find.textContaining('新协议'),findsNothing);
    expect(find.descendant(of:overview,matching:find.byKey(const ValueKey('review.period.comparison'))),findsNothing);
    final help=find.byKey(const ValueKey('review.period.comparison.help'));
    expect(help,findsOneWidget);
    expect(find.text('对照说明'),findsNothing);
    await tester.ensureVisible(help);
    await tester.tap(help);
    await tester.pumpAndSettle();
    expect(find.text('对照说明'),findsOneWidget);
    Navigator.of(tester.element(find.text('对照说明'))).pop();
    await tester.pumpAndSettle();
    expect(find.text('对照说明'),findsNothing);
    final output=find.byKey(const ValueKey('review.period.comparison.output'));
    final rest=find.byKey(const ValueKey('review.period.comparison.rest'));
    expect(find.descendant(of:output,matching:find.text('—')),findsOneWidget);
    expect(find.descendant(of:rest,matching:find.text('—')),findsOneWidget);
    expect(calls.where((w)=>w.period==ReviewPeriod.week).map((w)=>w.firstDay).toList(),
      ['2026-11-30','2026-11-23']);
    expect(calls.where((w)=>w.period==ReviewPeriod.week).map((w)=>w.days).toList(),[6,6]);
    expect(tester.takeException(),isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('a late comparison cannot replace the newly selected period',
    (tester) async{
    final prior=Completer<ReviewOverview>();
    ReviewWindow? priorWindow;
    await _pumpHost(tester,ReviewPeriodWorkspace(
      loadTodayQuestions:()async=>{'questions':[]},
      onOpenRelated:(_){},resolveWindow:_window,openTimeline:_selection,
      loadTags:(_)async=>const <Tag>[],loadTrend:(w)async=>_trend(w,0),loadResponse:(_)async=>null,
      loadOverview:(w){
        if(w.firstDay=='2026-12-04'){priorWindow=w;return prior.future;}
        return Future.value(_overview(w,w.firstDay=='2026-11-23'?1:4));
      },
      loadPage:(s,{int limit=40,ReviewTimelineCursor? before})async=>
        ReviewTimelinePage.fromRows(s,const [],limit:limit,hasMore:false,before:before),
    ),size:const Size(1100,800),scale:1,platform:TargetPlatform.windows);
    await tester.pump();
    expect(priorWindow,isNotNull);
    await tester.tap(find.byKey(const ValueKey('review.period.week')));
    await tester.pumpAndSettle();
    final task=find.byKey(const ValueKey('review.period.comparison.task_completed'));
    expect(find.descendant(of:task,matching:find.text('+3')),findsOneWidget);
    prior.complete(_overview(priorWindow!,99));
    await tester.pumpAndSettle();
    expect(find.descendant(of:task,matching:find.text('+3')),findsOneWidget);
    expect(find.text('−95'),findsNothing);
    expect(tester.takeException(),isNull);
    await disposeFxTestHost(tester);
  });


  test('period response key uses natural period identity and existing weekly idempotency',(){
    ReviewWindow resolve(ReviewPeriod p,int day)=>ReviewWindow.resolve(p,now:DateTime(2026,12,day,12));
    final week=resolve(ReviewPeriod.week,1);
    expect(week.responseQuestionId,'review-week:2026-11-30:2026-12-06');
    expect(resolve(ReviewPeriod.week,5).responseQuestionId,week.responseQuestionId);
    for(final p in [ReviewPeriod.month,ReviewPeriod.quarter,ReviewPeriod.year]){
      final early=resolve(p,1),late=resolve(p,5);
      expect(early.responseQuestionId,late.responseQuestionId);
      expect(ReflectionApi.periodClientRequestId(early.responseQuestionId),'period:${early.responseQuestionId}');
    }
    expect(resolve(ReviewPeriod.today,1).responseQuestionId,
      isNot(resolve(ReviewPeriod.today,5).responseQuestionId));
    final custom=ReviewWindow.resolve(ReviewPeriod.custom,now:DateTime(2026,12,5),
      customStart:'2026-12-01',customEnd:'2026-12-03');
    expect(custom.responseQuestionId,'review-custom:2026-12-01:2026-12-03');
  });

  testWidgets('period draft survives switching and unknown save requires exact lookup',
    (tester) async{
    var writes=0;
    ReflectionEntry? persisted;
    await _pumpHost(tester,ReviewPeriodWorkspace(
      loadTodayQuestions:()async=>{'questions':[]},
      onOpenRelated:(_){},resolveWindow:_window,openTimeline:_selection,
      loadTags:(_)async=>const <Tag>[],loadTrend:(w)async=>_trend(w,0),
      loadOverview:(w)async=>_overview(w,0),
      loadResponse:(w)async=>w.period==ReviewPeriod.today?persisted:null,
      saveResponse:(w,content)async{
        writes++;
        persisted=ReflectionEntry(id:7,entryType:'reflection',questionId:w.responseQuestionId,
          content:content,createdAt:DateTime(2026,12,5));
        throw StateError('lost receipt');
      },
      loadPage:(s,{int limit=40,ReviewTimelineCursor? before})async=>
        ReviewTimelinePage.fromRows(s,const [],limit:limit,hasMore:false,before:before),
    ),size:const Size(1100,800),scale:1,platform:TargetPlatform.windows);
    await tester.pumpAndSettle();
    final input=find.byWidgetPredicate((w)=>w is FxInput&&w.label=='本期最值得记住的一件事是什么？');
    final editor=find.descendant(of:input,matching:find.byType(EditableText));
    await tester.ensureVisible(editor);
    expect(tester.widget<FxInput>(input).minLines,2);
    await tester.enterText(editor,'今天的草稿');
    await tester.pumpAndSettle();
    expect(tester.widget<FxInput>(input).minLines,3);
    await tester.tap(find.byKey(const ValueKey('review.period.week')));
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(editor).controller.text,isEmpty);
    await tester.enterText(editor,'本周的草稿');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('review.period.today')));
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(editor).controller.text,'今天的草稿');
    final save=find.byKey(const ValueKey('review.response.save'));
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(writes,1);
    expect(save,findsNothing);
    expect(find.text('保存结果未确认，草稿已保留，请先核对。'),findsOneWidget);
    expect(tester.widget<EditableText>(editor).controller.text,'今天的草稿');
    final check=find.byKey(const ValueKey('review.response.check'));
    await tester.ensureVisible(check);
    await tester.tap(check);
    await tester.pumpAndSettle();
    expect(find.text('已保存'),findsOneWidget);
    expect(find.text('今天的草稿'),findsOneWidget);
    expect(writes,1);
    expect(tester.takeException(),isNull);
    await disposeFxTestHost(tester);
  });


  testWidgets('editing a confirmed response uses update, not create, and keeps its identity',(tester) async{
    var creates=0,updates=0;
    final window=await _window(ReviewPeriod.today);
    var saved=ReflectionEntry(id:17,entryType:'reflection',questionId:window.responseQuestionId,
      content:'原回应',createdAt:DateTime(2026,12,5),revision:'2026-12-05T00:00:00Z');
    await _pumpHost(tester,ReviewPeriodWorkspace(
      loadTodayQuestions:()async=>{'questions':[]},
      onOpenRelated:(_){},resolveWindow:_window,openTimeline:_selection,
      loadTags:(_)async=>const <Tag>[],loadTrend:(w)async=>_trend(w,0),
      loadOverview:(w)async=>_overview(w,0),loadResponse:(_)async=>saved,
      saveResponse:(w,text)async{creates++;return saved;},
      updateResponse:(w,base,text,{String? questionId})async{
        updates++;expect(base.id,17);expect(base.revision,'2026-12-05T00:00:00Z');
        saved=ReflectionEntry(id:base.id,entryType:base.entryType,questionId:base.questionId,
          content:text,createdAt:base.createdAt,revision:'2026-12-05T00:01:00Z');
        return saved;
      },
      loadPage:(s,{int limit=40,ReviewTimelineCursor? before})async=>
        ReviewTimelinePage.fromRows(s,const [],limit:limit,hasMore:false,before:before),
    ),size:const Size(1100,800),scale:1,platform:TargetPlatform.windows);
    await tester.pumpAndSettle();
    final edit=find.byKey(ValueKey(('review.edit.start',window.responseQuestionId)));
    await tester.ensureVisible(edit);await tester.tap(edit);await tester.pumpAndSettle();
    final draft=find.descendant(of:find.byKey(ValueKey(('review.edit.draft',window.responseQuestionId))),
      matching:find.byType(EditableText));
    await tester.enterText(draft,'修改后回应');await tester.pumpAndSettle();
    final save=find.byKey(ValueKey(('review.edit.save',window.responseQuestionId)));
    await tester.ensureVisible(save);await tester.tap(save);await tester.pumpAndSettle();
    expect(creates,0);expect(updates,1);expect(find.text('修改后回应'),findsOneWidget);
    expect(find.text('原回应'),findsNothing);expect(tester.takeException(),isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('lost edit receipt is checked by exact question identity without a second write',(tester) async{
    var writes=0;
    var saved=ReflectionEntry(id:81,entryType:'reflection',questionId:'q1',
      content:'原问题回应',createdAt:DateTime(2026,12,5),
      revision:'2026-12-05T00:00:00Z',context:const {'question_day':'2026-12-05'});
    await _pumpHost(tester,ReviewPeriodWorkspace(
      onOpenRelated:(_){},resolveWindow:_window,openTimeline:_selection,
      loadTags:(_)async=>const <Tag>[],loadTrend:(w)async=>_trend(w,0),loadResponse:(_)async=>null,
      loadOverview:(w)async=>_overview(w,2),
      loadPage:(s,{int limit=40,ReviewTimelineCursor? before})async=>
        ReviewTimelinePage.fromRows(s,const [],limit:limit,hasMore:false,before:before),
      loadTodayQuestions:()async=>{'questions':[{'id':'q1','content':'今天想记住什么？','day':'2026-12-05'}]},
      loadQuestionResponse:(id,{expectedDay})async=>saved,
      updateResponse:(w,base,content,{String? questionId})async{
        writes++;expect(questionId,'q1');
        saved=ReflectionEntry(id:base.id,entryType:base.entryType,questionId:base.questionId,
          content:content,createdAt:base.createdAt,context:base.context,revision:'2026-12-05T00:01:00Z');
        throw StateError('lost receipt');
      },
    ),size:const Size(1100,800),scale:1,platform:TargetPlatform.windows);
    await tester.pumpAndSettle();
    final start=find.byKey(const ValueKey(('review.edit.start','q1')));
    await tester.ensureVisible(start);await tester.tap(start);await tester.pumpAndSettle();
    final draft=find.descendant(of:find.byKey(const ValueKey(('review.edit.draft','q1'))),
      matching:find.byType(EditableText));
    await tester.enterText(draft,'修改后问题回应');await tester.pumpAndSettle();
    final save=find.byKey(const ValueKey(('review.edit.save','q1')));
    await tester.ensureVisible(save);await tester.tap(save);await tester.pumpAndSettle();
    expect(writes,1);expect(save,findsNothing);
    expect(tester.widget<EditableText>(draft).controller.text,'修改后问题回应');
    final check=find.widgetWithText(FxButton,'核对回应');
    await tester.ensureVisible(check);await tester.tap(check);await tester.pumpAndSettle();
    expect(writes,1);expect(draft,findsNothing);expect(find.text('修改后问题回应'),findsOneWidget);
    expect(tester.takeException(),isNull);await disposeFxTestHost(tester);
  });

  testWidgets('trend is independent of timeline and rejects late period results',
    (tester) async{
    final late=Completer<ReviewTrend>();
    ReviewWindow? old;
    await _pumpHost(tester,ReviewPeriodWorkspace(
      loadTodayQuestions:()async=>{'questions':[]},
      onOpenRelated:(_){},resolveWindow:_window,openTimeline:_selection,
      loadTags:(_)async=>const <Tag>[],loadResponse:(_)async=>null,
      loadOverview:(w)async=>_overview(w,0),
      loadTrend:(w){
        if(w.period==ReviewPeriod.week){old=w;return late.future;}
        return Future.value(_trend(w,13));
      },
      loadPage:(s,{int limit=40,ReviewTimelineCursor? before})async=>
        ReviewTimelinePage.fromRows(s,const [],limit:limit,hasMore:false,before:before),
    ),size:const Size(1100,800),scale:1,platform:TargetPlatform.windows);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('review.period.week')));
    await tester.pump(const Duration(milliseconds:200));
    expect(old,isNotNull);
    await tester.tap(find.byKey(const ValueKey('review.period.month')));
    await tester.pumpAndSettle();
    final panel=find.byKey(const ValueKey('review.period.trend'));
    await tester.ensureVisible(panel);
    expect(find.descendant(of:panel,matching:find.text('13')),findsOneWidget);
    late.complete(_trend(old!,99));
    await tester.pumpAndSettle();
    expect(find.descendant(of:panel,matching:find.text('99')),findsNothing);
    expect(tester.takeException(),isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('main daily workspace shows persisted reply and never duplicates a known question', (tester) async {
    ReflectionEntry? saved;
    var writes=0;
    await _pumpHost(tester,ReviewPeriodWorkspace(
      onOpenRelated:(_){},resolveWindow:_window,openTimeline:_selection,
      loadTags:(_)async=>const <Tag>[],loadTrend:(w)async=>_trend(w,0),loadResponse:(_)async=>null,
      loadOverview:(w)async=>_overview(w,2),
      loadPage:(s,{int limit=40,ReviewTimelineCursor? before})async=>
        ReviewTimelinePage.fromRows(s,const [],limit:limit,hasMore:false,before:before),
      loadTodayQuestions:()async=>{'questions':[{'id':'q1','content':'今天想记住什么？','day':'2026-12-05'}]},
      loadQuestionResponse:(id,{expectedDay})async=>saved,
      saveQuestionResponse:(id,day,prompt,content)async{
        writes++;
        return saved=ReflectionEntry(id:81,entryType:'reflection',questionId:id,content:content,
          createdAt:DateTime(2026,12,5),context:{'question_day':day,'question_prompt':prompt});
      },
    ),size:const Size(1100,800),scale:1,platform:TargetPlatform.windows);
    await tester.pumpAndSettle();
    expect(find.text('今天想记住什么？'),findsOneWidget);
    final draft=find.byKey(const ValueKey(('review.daily.draft','q1')));
    await tester.enterText(draft,'保留的回应');
    final save=find.byKey(const ValueKey(('review.daily.save','q1')));
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(writes,1);
    expect(find.text('保留的回应'),findsOneWidget);
    expect(save,findsNothing);
    await tester.tap(find.byKey(const ValueKey('review.period.refresh')));
    await tester.pumpAndSettle();
    expect(find.text('保留的回应'),findsOneWidget);
    expect(save,findsNothing);
    expect(tester.takeException(),isNull);
    await disposeFxTestHost(tester);
  });

}
