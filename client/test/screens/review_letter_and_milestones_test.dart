import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slowlight/models/plan_models.dart';
import 'package:slowlight/models/review_archive_models.dart';
import 'package:slowlight/models/task.dart';
import 'package:slowlight/repositories/plan_repository.dart';
import 'package:slowlight/repositories/review_archive_repository.dart';
import 'package:slowlight/screens/milestones_overview_screen.dart';
import 'package:slowlight/screens/stats/stats_snapshot.dart';
import 'package:slowlight/screens/stats_screen.dart';
import 'package:slowlight/widgets/review/review_letter_panel.dart';

import '../support/fx_test_host.dart';

class _FakePlanRepository extends PlanRepository {
  final List<SeasonFocus> focuses;
  final List<TrialItem> trials;
  int _nextId = 10;

  _FakePlanRepository({List<SeasonFocus>? focuses, List<TrialItem>? trials})
      : focuses = List.of(focuses ?? const []),
        trials = List.of(trials ?? const []);

  @override
  Future<List<SeasonFocus>> listFocuses({String? seasonKey}) async =>
      List.unmodifiable(focuses);

  @override
  Future<List<TrialItem>> listTrials() async => List.unmodifiable(trials);

  @override
  Future<TrialItem> createTrial({
    required String title,
    String hypothesis = '',
    String reality = '',
    int? focusId,
  }) async {
    final now = DateTime.now();
    final item = TrialItem(
      id: _nextId++,
      title: title,
      hypothesis: hypothesis,
      reality: reality,
      status: 'active',
      startedAt: now,
      createdAt: now,
      updatedAt: now,
    );
    trials.insert(0, item);
    return item;
  }
}

class _FakeReviewArchiveRepository extends ReviewArchiveRepository {
  final List<SavedQuote> quotes = [];
  final List<MilestoneRecord> milestones = [];
  int _nextId = 1;

  @override
  Future<List<SavedQuote>> listSavedQuotes() async => List.unmodifiable(quotes);

  @override
  Future<SavedQuote> saveQuote({
    required String quoteText,
    String sourceLabel = '',
    String periodKey = '',
  }) async {
    final item = SavedQuote(
      id: _nextId++,
      quoteText: quoteText,
      sourceLabel: sourceLabel,
      periodKey: periodKey,
      createdAt: DateTime.now(),
    );
    quotes.insert(0, item);
    return item;
  }

  @override
  Future<void> deleteSavedQuote(int id) async {
    quotes.removeWhere((q) => q.id == id);
  }

  @override
  Future<List<MilestoneRecord>> listMilestones({String? kind}) async =>
      List.unmodifiable(milestones);

  @override
  Future<MilestoneRecord> createMilestone({
    required String kind,
    required String title,
    String note = '',
    required String occurredOn,
  }) async {
    final now = DateTime.now();
    final item = MilestoneRecord(
      id: _nextId++,
      kind: kind,
      title: title,
      note: note,
      occurredOn: occurredOn,
      createdAt: now,
      updatedAt: now,
    );
    milestones.insert(0, item);
    return item;
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('ReviewLetterPanel 支持金句收藏、试一试建实验与排入明天 08:00', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final now = DateTime.now();
    final repo = _FakePlanRepository(
      focuses: [
        SeasonFocus(
          id: 1,
          seasonKey: '2026-Q4',
          title: '写完短篇小说',
          why: '把故事真正写完',
          status: 'active',
          createdAt: now,
          updatedAt: now,
        ),
      ],
    );
    String? scheduledTitle;
    DateTime? scheduledAt;

    final archiveRepo = _FakeReviewArchiveRepository();
    await tester.pumpWidget(
      buildFxTestHost(
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ReviewLetterPanel(
              planRepository: repo,
              archiveRepository: archiveRepo,
              scheduleTomorrowHandler: (title, at) async {
                scheduledTitle = title;
                scheduledAt = at;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 摘录并收藏证据金句
    await tester.tap(find.byKey(const ValueKey('review.letter.save_quote')));
    await tester.pumpAndSettle();
    expect(find.textContaining('收藏的金句（1）'), findsOneWidget);

    // 试一试 -> 写入 trials -> 顺手排入明天 08:00
    await tester.tap(find.byKey(const ValueKey('review.letter.try')));
    await tester.pumpAndSettle();
    expect(repo.trials, hasLength(1));

    await tester.tap(
      find.byKey(const ValueKey('review.letter.schedule_tomorrow')),
    );
    await tester.pumpAndSettle();
    expect(scheduledTitle, isNotNull);
    expect(scheduledAt?.hour, 8);
    expect(scheduledAt?.minute, 0);
    expect(find.text('已同步排入明天 08:00 时间线'), findsWidgets);
    await disposeFxTestHost(tester);
  });

  testWidgets('MilestonesOverviewScreen 聚合高光与放下节点、支持筛选与年度回看', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final now = DateTime.now();
    final repo = _FakePlanRepository(
      focuses: [
        SeasonFocus(
          id: 2,
          seasonKey: '2026-Q4',
          title: '停掉碎片副业',
          status: 'dropped',
          dropReason: '分散了主线精力',
          createdAt: now,
          updatedAt: now,
        ),
      ],
    );

    final archiveRepo = _FakeReviewArchiveRepository();
    await tester.pumpWidget(
      buildFxTestHost(
        home: Scaffold(
          body: MilestonesOverviewScreen(
            refreshTick: 0,
            onChanged: () {},
            planRepository: repo,
            archiveRepository: archiveRepo,
            tasksLoader: () async => [
              Task(
                id: 11,
                listId: 1,
                title: '完成第一版发版',
                priority: 'medium',
                isCompleted: true,
                isMilestone: true,
                completedAt: now,
                createdAt: now,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('完成第一版发版'), findsWidgets);
    expect(find.text('停掉碎片副业'), findsOneWidget);
    expect(find.byKey(const ValueKey('milestones.positive_proposal')), findsOneWidget);

    // 切换到「放下」筛选
    await tester.tap(find.byKey(const ValueKey('milestones.filter.dropped')));
    await tester.pumpAndSettle();
    expect(find.text('停掉碎片副业'), findsOneWidget);

    // 打开年度回看
    await tester.tap(find.byKey(const ValueKey('milestones.annual_review')));
    await tester.pumpAndSettle();
    expect(find.textContaining('翻看 ${now.year} 这一年'), findsOneWidget);
    await tester.tap(find.text('合上这一年'));
    await tester.pumpAndSettle();
    await disposeFxTestHost(tester);
  });

  testWidgets('StatsScreen 呈现 3+3 克制层级并保留未知数据为 —', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final today = DateTime.now();
    final key =
        '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
    final snapshot = StatsSnapshot(
      taskStats: const {'total': 10, 'completed': 6},
      dailyTrend: [
        {
          'date': key,
          'task_completed': 3,
          'habit_checked': 2,
          'reflection_count': 1,
        },
      ],
      listStats: const [],
      tagStats: const [],
      habits: const [],
      sessionStats: {
        'daily': [
          {'date': key, 'work_seconds': 3600},
        ],
      },
      todaySessionStats: const {'total_work_seconds': 3600},
      reminderStats: const {'total_rest_seconds': 900},
      timeDistribution: const {'tags': [], 'total_min': 0},
      outputStats: const {'total': 2},
      unavailableSources: const {'daily_trend'},
    );

    await tester.pumpWidget(
      buildFxTestHost(
        home: Scaffold(
          body: StatsScreen(
            embedded: true,
            snapshotLoader: () async => snapshot,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('stats.summary.sentence')), findsOneWidget);
    expect(find.byKey(const ValueKey('stats.primary.grid')), findsOneWidget);
    expect(find.byKey(const ValueKey('stats.secondary.strip')), findsOneWidget);
    expect(find.text('1 小时'), findsOneWidget);
    expect(find.text('15 分'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('—'), findsWidgets);
    await disposeFxTestHost(tester);
  });
}
