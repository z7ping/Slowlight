import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:slowlight/ui/fx.dart';
import 'package:slowlight/models/actual_rest.dart';
import 'package:slowlight/models/reflection_entry.dart';
import 'package:slowlight/repositories/reflection_repository.dart';
import 'package:slowlight/models/today_timeline_item.dart';
import 'package:slowlight/widgets/dashboard/dashboard_body.dart';

import '../support/fx_test_host.dart';

class _QuestionResponses extends ReflectionRepository {
  bool fail=false;
  ReflectionEntry? saved;
  @override
  Future<ReflectionEntry?> findTodayQuestionResponse(String questionId,{String? expectedDay}) async {
    if(fail)throw StateError('回应读取未确认');
    return saved?.questionId==questionId?saved:null;
  }
}

void main() {
  testWidgets('今日任务与习惯创建入口使用统一 plus 图标', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(host(
      dimensions: () async => {'dimensions': []},
      review: () async => {'questions': [], 'facts': {}},
      onQuickAdd: () {},
      onCreateHabit: () {},
    ));
    await tester.pumpAndSettle();
    for (final label in ['添加任务', '添加习惯']) {
      final button = find.widgetWithText(FxButton, label);
      expect(button, findsOneWidget, reason: label);
      expect(find.descendant(of: button, matching: find.byIcon(LucideIcons.plus)),
          findsOneWidget, reason: label);
    }
    await disposeFxTestHost(tester);
  });

  Widget host({
    required Future<Map<String, dynamic>> Function() dimensions,
    required Future<Map<String, dynamic>> Function() review,
    VoidCallback? onQuickAdd,
    VoidCallback? onCreateHabit,
  }) => buildFxTestHost(
    home: Scaffold(
      body: DashboardBody(
        tasks: const [],
        habits: const [],
        dimensionLoader: dimensions,
        reflectionRepository: _QuestionResponses(),
        reviewLoader: review,
        timelineLoader: () async => const [],
        onQuickAdd: onQuickAdd,
        onCreateHabit: onCreateHabit,
      ),
    ),
  );

  testWidgets('附加请求仍在加载时，已加载的任务习惯与新增入口不被遮蔽', (tester) async {
    final slowDimensions = Completer<Map<String, dynamic>>();
    final slowReview = Completer<Map<String, dynamic>>();
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(host(
      dimensions: () => slowDimensions.future,
      review: () => slowReview.future,
    ));
    await tester.pump();
    expect(find.text('今日任务'), findsOneWidget);
    expect(find.text('习惯'), findsOneWidget);
    expect(find.text('正在读取今日提问…'), findsOneWidget);
    slowDimensions.complete({'dimensions': []});
    slowReview.complete({'questions': [], 'facts': {}});
    await tester.pumpAndSettle();
    await disposeFxTestHost(tester);
  });

  testWidgets('统计与提问分别失败，核心记录仍可见且能重新读取', (tester) async {
    var attempt = 0;
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(host(
      dimensions: () async => throw Exception('统计接口不可用'),
      review: () async {
        if (attempt++ == 0) throw Exception('回顾接口不可用');
        return {'questions': [], 'facts': {}};
      },
    ));
    await tester.pumpAndSettle();
    expect(find.text('今日任务'), findsOneWidget);
    expect(find.text('习惯'), findsOneWidget);
    expect(find.text('今日提问暂时无法读取'), findsOneWidget);
    await tester.tap(find.text('重试').first);
    await tester.pumpAndSettle();
    expect(find.text('今日提问暂时无法读取'), findsNothing);
    expect(find.text('今日提问'), findsNothing);
    await disposeFxTestHost(tester);
  });

  testWidgets('P02 今天刷新失败保留已确认事实、四维足迹与提问', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var dimensionReads = 0;
    var reviewReads = 0;
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: DashboardBody(
          tasks: const [],
          habits: const [],
          timelineLoader: () async => const [],
          dimensionLoader: () async {
            if (++dimensionReads > 1) {
              throw StateError('维度刷新不可用');
            }
            return {
              'dimensions': [
                {
                  'key': 'body',
                  'name': '身体',
                  'color': '#3B82F6',
                  'active_days': [
                    DateTime.now().toIso8601String().substring(0, 10),
                  ],
                },
              ],
            };
          },
          reflectionRepository: _QuestionResponses(),
          reviewLoader: () async {
            if (++reviewReads > 1) {
              throw StateError('今日回顾刷新不可用');
            }
            return {
              'questions': [
                {
                  'id': 'question-1',
                  'content': '今天想记录什么',
                  'type': 'reflection',
                },
              ],
              'facts': {
                'task_completed': 3,
                'habit_checked': 1,
                'focus_minutes': 25,
              },
            };
          },
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('身体'), findsOneWidget);
    expect(find.text('今天想记录什么'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);

    await tester.widget<FxRefresh>(find.byType(FxRefresh)).onRefresh();
    await tester.pumpAndSettle();
    expect(dimensionReads, 2);
    expect(reviewReads, 2);
    expect(find.text('四维统计刷新未确认，以下为上次数据'), findsOneWidget);
    expect(find.text('今日事实刷新未确认，显示上次数据'), findsOneWidget);
    expect(find.text('今日提问刷新未确认，以下为上次提问'), findsOneWidget);
    expect(find.text('身体'), findsOneWidget);
    expect(find.text('今天想记录什么'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    expect(find.text('点击去回应 →'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('UI-32 今天部分来源失败保留已确认记录与重试', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var reads = 0;
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: DashboardBody(
        tasks: const [],
        habits: const [],
        dimensionLoader: () async => {'dimensions': []},
        reviewLoader: () async => {'questions': [], 'facts': {}},
        timelineLoader: () async => [
          TodayTimelineItem(id: 'reflection:1', kind: 'observation',
            title: '已有观察', durationMinutes: 0, occurredAt: DateTime.now()),
        ],
        restLoader: (start, end) async {
          if (++reads > 1) throw StateError('rest unavailable');
          expect(end, DateTime(start.year, start.month, start.day + 1));
          return (rows: [
            ActualRest(id: 9, startedAt: start,
              endedAt: start.add(const Duration(seconds: 20)), seconds: 20),
          ], complete: true);
        },
      )),
    ));
    await tester.pumpAndSettle();
    expect(find.text('休息 20 秒'), findsOneWidget);
    expect(find.text('已有观察'), findsOneWidget);
    await tester.widget<FxRefresh>(find.byType(FxRefresh)).onRefresh();
    await tester.pumpAndSettle();
    expect(find.text('轨迹刷新未确认'), findsOneWidget);
    expect(find.text('重新加载'), findsWidgets);
    expect(find.textContaining('新协议确认'), findsNothing);
    expect(find.textContaining('仅展示最多 100 条'), findsNothing);
    expect(find.text('休息 20 秒'), findsOneWidget);
    expect(find.text('已有观察'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('只有统计失败时，问题仍正常呈现', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(host(
      dimensions: () async => throw Exception('统计超时'),
      review: () async => {'questions': [], 'facts': {}},
    ));
    await tester.pumpAndSettle();
    expect(find.text('今日任务'), findsOneWidget);
    expect(find.text('今日提问'), findsNothing);
    await disposeFxTestHost(tester);
  });
  testWidgets('Today refresh reconciles a response saved in Review', (tester) async {
    tester.view.physicalSize=const Size(1280,900);
    tester.view.devicePixelRatio=1;
    addTearDown(tester.view.reset);
    final repo=_QuestionResponses();
    await tester.pumpWidget(buildFxTestHost(home:Scaffold(body:DashboardBody(
      tasks:const[],habits:const[],reflectionRepository:repo,
      timelineLoader:()async=>const[],dimensionLoader:()async=>{'dimensions':[]},
      reviewLoader:()async=>{'facts':{},'questions':[{'id':'q1','content':'今日问题','type':'quiet_day'}]},
    ))));
    await tester.pumpAndSettle();
    expect(find.text('今日问题'),findsOneWidget);
    expect(find.text('点击去回应 →'),findsOneWidget);
    repo.saved=ReflectionEntry(id:20,entryType:'reflection',questionId:'q1',content:'已回应',createdAt:DateTime.now());
    await tester.widget<FxRefresh>(find.byType(FxRefresh)).onRefresh();
    await tester.pumpAndSettle();
    expect(find.text('今日问题'),findsNothing);
    repo.fail=true;
    await tester.widget<FxRefresh>(find.byType(FxRefresh)).onRefresh();
    await tester.pumpAndSettle();
    expect(find.text('点击去回应 →'),findsNothing);
    await disposeFxTestHost(tester);
  });

}
