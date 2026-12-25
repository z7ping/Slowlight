import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:slowlight/models/today_timeline_item.dart';
import 'package:slowlight/models/task.dart';
import 'package:slowlight/models/habit.dart';
import 'package:slowlight/models/habit_schedule_rule.dart';
import 'package:slowlight/ui/fx.dart';
import 'package:slowlight/widgets/dashboard/dashboard_body.dart';
import 'package:slowlight/widgets/timeline_type_label.dart';

import '../support/fx_test_host.dart';

void main() {
  final now = DateTime.now();
  final items = [
    TodayTimelineItem(
      id: 'reflection:5', kind: 'observation',
      title: '今天值得留意的一件小事',
      durationMinutes: 0, occurredAt: now,
    ),
    TodayTimelineItem(
      id: 'event:2', kind: 'session_ended',
      title: '', durationMinutes: 25,
      occurredAt: now.subtract(const Duration(minutes: 20)),
    ),
  ];

  Widget host({
    required double width,
    Future<List<TodayTimelineItem>> Function()? timeline,
    VoidCallback? onReview,
    List<Task> tasks = const [],
    List<Habit> habits = const [],
    ValueChanged<Task>? onTaskTap,
    ValueChanged<Task>? onTaskToggle,
    ValueChanged<Habit>? onHabitToggle,
    VoidCallback? onViewAllTasks,
    VoidCallback? onViewAllHabits,
    VoidCallback? onCreateHabit,
    VoidCallback? onQuickAdd,
    VoidCallback? onWriteObservation,
    VoidCallback? onStartFocus,
    double textScale = 1,
  }) => buildFxTestHost(
    home: Scaffold(body: MediaQuery(
      data: MediaQueryData(
        size: Size(width, 800),
        textScaler: TextScaler.linear(textScale),
      ),
      child: DashboardBody(
        tasks: tasks,
        habits: habits,
        onTaskTap: onTaskTap,
        onTaskToggle: onTaskToggle,
        onHabitToggle: onHabitToggle,
        onViewAllTasks: onViewAllTasks,
        onViewAllHabits: onViewAllHabits,
        onCreateHabit: onCreateHabit,
        onQuickAdd: onQuickAdd,
        onWriteObservation: onWriteObservation,
        onStartFocus: onStartFocus,
        reviewLoader: () async => {
          'questions': [],
          'facts': {
            'task_completed': 1,
            'habit_checked': 1,
            'focus_minutes': 25,
          },
        },
        dimensionLoader: () async => {
          'dimensions': [
            {
              'key': 'body', 'name': '身体', 'color': '#3B82F6',
              'active_days': [DateTime.now().toIso8601String().substring(0, 10)],
            },
          ],
        },
        timelineLoader: timeline ?? () async => items,
        onViewReview: onReview,
      ),
    )),
  );

  for (final width in [1280.0, 620.0]) {
    for (final scale in [1.0, 1.3]) {
      testWidgets('Windows Today ${width.toInt()} / $scale: action and review layout',
          (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.physicalSize = Size(width, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        var adds = 0;
        final records = <int>[];
        await tester.pumpWidget(host(
          width: width,
          textScale: scale,
          onQuickAdd: () => adds++,
          onViewAllTasks: () {},
          onViewAllHabits: () {},
          onReview: () {},
          onWriteObservation: () {},
          onHabitToggle: (habit) => records.add(habit.id),
          tasks: [
            for (var id = 1; id <= 5; id++)
              Task(id: id, listId: 1, title: '需要认真核对的较长任务标题 $id',
                  isCompleted: id <= 2, priority: 'none', createdAt: now),
          ],
          habits: [
            Habit(id: 76, userId: 1, name: '通勤听播客并整理学习笔记',
                icon: '📖', frequency: 'daily', checkedToday: false,
                checkedDays: [now.subtract(const Duration(days: 1))
                    .toIso8601String().substring(0, 10)], createdAt: now),
          ],
        ));
        await tester.pumpAndSettle();
        final action = find.byKey(const ValueKey('today.desktop.action'));
        final review = find.byKey(const ValueKey('today.desktop.review'));
        final facts = find.text('今日事实');
        expect(facts, findsOneWidget);
        expect(find.text('今天，发生了什么'), findsNothing);
        expect(find.text('添加任务'), findsOneWidget);
        expect(find.text('2/5 完成'), findsOneWidget);
        expect(find.byKey(const ValueKey('today-task-3')), findsOneWidget);
        final a = tester.getRect(action);
        final r = tester.getRect(review);
        if (width > 660) {
          expect(a.right + 15, lessThanOrEqualTo(r.left));
          expect(a.top, closeTo(r.top, 1));
        } else {
          expect(a.bottom + 15, lessThanOrEqualTo(r.top));
        }
        await tester.ensureVisible(find.text('添加任务'));
        await tester.tap(find.text('添加任务'));
        expect(adds, 1);
        final record = find.byKey(const ValueKey('today.desktop.habit.record.76'));
        await tester.ensureVisible(record);
        expect(find.byKey(const ValueKey('today.desktop.habit.days.76')), findsOneWidget);
        await tester.tap(record);
        await tester.pumpAndSettle();
        expect(records, [76]);
        expect(tester.takeException(), isNull);
        await disposeFxTestHost(tester);
      });
    }
  }


  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    for (final scale in [1.0, 1.3]) {
      testWidgets('Today habits show explicit plan time and neutral marks on $platform / $scale',
          (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final mobile = platform == TargetPlatform.android;
        final width = mobile ? 360.0 : 1280.0;
        tester.view.physicalSize = Size(width, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final tapped = <int>[];
        await tester.pumpWidget(host(
          width: width,
          textScale: scale,
          onHabitToggle: (habit) => tapped.add(habit.id),
          habits: [
            Habit(id: 91, userId: 1, name: '通勤听播客',
                frequency: 'daily', specificTime: '08:10',
                checkedDays: [now.subtract(const Duration(days: 1))
                    .toIso8601String().substring(0, 10)], createdAt: now),
            Habit(id: 92, userId: 1, name: '汇总资料',
                frequency: 'daily', specificTime: '12:30', createdAt: now),
            Habit(id: 93, userId: 1, name: '没有计划时间',
                frequency: 'daily', createdAt: now),
          ],
        ));
        await tester.pumpAndSettle();
        final first = find.byKey(const ValueKey('today.habit.plan_time.91'));
        final second = find.byKey(const ValueKey('today.habit.plan_time.92'));
        final missing = find.byKey(const ValueKey('today.habit.plan_time.93'));
        final row = find.byKey(ValueKey(mobile ? 'today.habit.91' : 'today.desktop.habit.91'));
        final action = find.byKey(ValueKey(mobile ? 'today.habit.record.91' : 'today.desktop.habit.record.91'));
        await tester.ensureVisible(row);
        expect(tester.widget<Text>(first).data, '08:10');
        expect(tester.widget<Text>(second).data, '12:30');
        if (mobile) {
          expect(missing, findsNothing);
          expect(tester.getSize(action).height, greaterThanOrEqualTo(44));
        } else {
          expect(tester.widget<Text>(missing).data, '—');
          if (scale == 1.0) {
            expect(tester.getTopLeft(first).dx, closeTo(tester.getTopLeft(second).dx, 1));
            expect(tester.getTopLeft(first).dx, lessThan(tester.getTopLeft(find.text('通勤听播客')).dx));
          }
        }
        expect(tester.widget<Container>(row).decoration, isNull);
        final dot = find.byKey(const ValueKey('today.desktop.habit.day.91.5'));
        final scheme = Theme.of(tester.element(dot)).colorScheme;
        expect((tester.widget<Container>(dot).decoration as BoxDecoration).color, scheme.onSurface);
        expect(tester.widget<FxProgress>(find.byKey(const ValueKey('today.habit.progress'))).color, scheme.onSurface);
        await tester.tap(action);
        await tester.pumpAndSettle();
        expect(tapped, [91]);
        expect(tester.takeException(), isNull);
        await disposeFxTestHost(tester);
      });
    }
  }

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets('Today excludes missed prior-day habits and counts only current scope on $platform',
        (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final mobile = platform == TargetPlatform.android;
      final width = mobile ? 360.0 : 1280.0;
      tester.view.physicalSize = Size(width, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final day = DateTime(now.year, now.month, now.day);
      final yesterday = DateTime(day.year, day.month, day.day - 1);
      Habit habit(int id, DateTime anchor, {bool recorded = false,
          bool cancelled = false}) => Habit(
        id: id, userId: 1, name: '排期习惯 $id',
        frequency: 'custom', createdAt: yesterday,
        scheduleRule: HabitScheduleRule(
          anchorDate: HabitScheduleRule.dayKey(anchor), every: 2,
          anchorTime: '21:00',
        ).toJson(),
        checkedToday: recorded, canCheckIn: false,
        currentSlotCancelled: cancelled,
      );
      Finder row(int id) => find.byKey(ValueKey(
          mobile ? 'today.habit.$id' : 'today.desktop.habit.$id'));
      final missed = habit(100, yesterday);
      await tester.pumpWidget(host(width: width, onViewAllHabits: () {}, habits: [
        missed, habit(101, day), habit(102, yesterday, recorded: true),
        habit(103, day, cancelled: true),
      ]));
      await tester.pumpAndSettle();
      expect(row(100), findsNothing);
      expect(row(101), findsOneWidget);
      expect(row(103), findsOneWidget);
      final progress = tester.widget<FxProgress>(
          find.byKey(const ValueKey('today.habit.progress')));
      expect(progress.value, closeTo(1 / 3, 0.0001));
      final recorded = find.byKey(const ValueKey('today.habits.recorded'));
      await tester.ensureVisible(recorded);
      await tester.tap(recorded);
      await tester.pumpAndSettle();
      expect(row(102), findsOneWidget);
      expect(row(100), findsNothing);
      await tester.pumpWidget(host(width: width, onViewAllHabits: () {},
          onCreateHabit: () {}, habits: [missed]));
      await tester.pumpAndSettle();
      expect(find.text('今天没有习惯排期'), findsOneWidget);
      expect(find.text('还没有创建习惯'), findsNothing);
      expect(find.text('添加习惯'), findsNothing);
      expect(find.byKey(const ValueKey('today.habit.progress')), findsNothing);
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });
  }

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets('Today groups habits by availability and sorts each group by plan time on $platform',
        (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final mobile = platform == TargetPlatform.android;
      final width = mobile ? 360.0 : 1280.0;
      tester.view.physicalSize = Size(width, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Habit habit(int id, String time, bool? available, {
        bool recorded = false, bool cancelled = false, int age = 0,
      }) => Habit(id: id, userId: 1, name: '排序习惯 $id',
          frequency: 'daily', specificTime: time,
          canCheckIn: available, checkedToday: recorded,
          currentSlotCancelled: cancelled,
          createdAt: now.subtract(Duration(days: age)));
      await tester.pumpWidget(host(width: width, habits: [
        habit(10, '01:00', false),
        habit(4, '', true),
        habit(3, '08:00', true),
        habit(7, '06:00', null),
        habit(12, '22:00', true, recorded: true),
        habit(2, '08:00', true, age: 1),
        habit(11, '07:00', true, recorded: true),
        habit(1, '07:00', true),
        habit(8, '00:30', true, cancelled: true),
        habit(6, '05:00', null),
      ]));
      await tester.pumpAndSettle();
      Finder row(int id) => find.byKey(ValueKey(
          mobile ? 'today.habit.$id' : 'today.desktop.habit.$id'));
      final initial = [1, 2, 3, 4, 6];
      for (final id in initial) {
        expect(row(id), findsOneWidget);
      }
      for (var i = 1; i < initial.length; i++) {
        expect(tester.getTopLeft(row(initial[i - 1])).dy,
            lessThan(tester.getTopLeft(row(initial[i])).dy));
      }
      expect(row(7), findsNothing);
      expect(row(11), findsNothing);
      final more = find.text('展开剩余 3 项');
      await tester.ensureVisible(more);
      await tester.tap(more);
      await tester.pumpAndSettle();
      final recorded = find.byKey(const ValueKey('today.habits.recorded'));
      await tester.ensureVisible(recorded);
      await tester.tap(recorded);
      await tester.pumpAndSettle();
      final expected = [1, 2, 3, 4, 6, 7, 8, 10, 11, 12];
      for (var i = 1; i < expected.length; i++) {
        expect(tester.getTopLeft(row(expected[i - 1])).dy,
            lessThan(tester.getTopLeft(row(expected[i])).dy));
      }
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });
  }

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets('Today expands pending tasks and habits in place on $platform',
        (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final width = platform == TargetPlatform.windows ? 1184.0 : 390.0;
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final tapped = <int>[];
      await tester.pumpWidget(host(
        width: width,
        tasks: [
          for (var id = 1; id <= 7; id++)
            Task(id: id, listId: 1, title: '待办 $id', priority: 'none',
                isCompleted: false, createdAt: now),
        ],
        habits: [
          for (var id = 11; id <= 18; id++)
            Habit(id: id, userId: 1, name: '习惯 $id',
                checkedToday: id == 18, allowMultiplePerDay: id == 18,
                createdAt: now),
        ],
        onHabitToggle: (habit) => tapped.add(habit.id),
      ));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('today-task-7')), findsNothing);
      final tasks = find.byKey(const ValueKey('today.tasks.pending'));
      await tester.ensureVisible(tasks);
      await tester.tap(tasks);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('today-task-7')), findsOneWidget);
      await tester.ensureVisible(tasks);
      await tester.tap(tasks);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('today-task-7')), findsNothing);
      final habits = find.byKey(const ValueKey('today.habits.pending'));
      await tester.ensureVisible(habits);
      await tester.tap(habits);
      await tester.pumpAndSettle();
      final prefix = platform == TargetPlatform.windows
          ? 'today.desktop.habit.record.' : 'today.habit.record.';
      expect(find.byKey(ValueKey('${prefix}17')), findsOneWidget);
      expect(find.byKey(ValueKey('${prefix}18')), findsNothing);
      final recorded = find.byKey(const ValueKey('today.habits.recorded'));
      await tester.ensureVisible(recorded);
      await tester.tap(recorded);
      await tester.pumpAndSettle();
      final append = find.byKey(ValueKey('${prefix}18'));
      await tester.ensureVisible(append);
      expect(tester.widget<FxIconButton>(append).icon, LucideIcons.circlePlus);
      await tester.tap(append);
      await tester.pumpAndSettle();
      expect(tapped, [18]);
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });
  }

  testWidgets('P02 Android 今日任务详情、打卡、查看全部和专注入口可达', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final actions = <String>[];
    await tester.pumpWidget(host(
      width: 390,
      tasks: [
        Task(
          id: 57,
          listId: 1,
          title: '今天要做的任务',
          priority: 'none',
          isCompleted: false,
          createdAt: now,
        ),
      ],
      habits: [
        Habit(
          id: 76,
          userId: 1,
          name: '今天要记录的习惯',
          icon: '📖',
          color: '#1890ff',
          frequency: 'daily',
          checkedToday: false,
          createdAt: now,
        ),
      ],
      onTaskTap: (_) => actions.add('task-detail'),
      onTaskToggle: (_) => actions.add('task-toggle'),
      onHabitToggle: (_) => actions.add('habit-record'),
      onViewAllTasks: () => actions.add('tasks'),
      onViewAllHabits: () => actions.add('habits'),
      onStartFocus: () => actions.add('focus'),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('开始专注'));
    await tester.ensureVisible(find.text('今天要做的任务'));
    await tester.tap(find.text('今天要做的任务'));
    await tester.ensureVisible(find.byKey(const ValueKey('today.habit.record.76')));
    await tester.tap(find.byKey(const ValueKey('today.habit.record.76')));
    await tester.pump();
    final viewAll = find.text('查看全部 →');
    expect(viewAll, findsNWidgets(2));
    await tester.ensureVisible(viewAll.first);
    await tester.tap(viewAll.first);
    await tester.ensureVisible(viewAll.last);
    await tester.tap(viewAll.last);
    await tester.pump();

    expect(actions, ['focus', 'task-detail', 'habit-record', 'tasks', 'habits']);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('P02 Android 空习惯/空轨迹保持原位创建和记录观察入口', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final actions = <String>[];
    await tester.pumpWidget(host(
      width: 390,
      timeline: () async => const [],
      onCreateHabit: () => actions.add('create-habit'),
      onWriteObservation: () => actions.add('observation'),
    ));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('添加习惯'));
    await tester.tap(find.text('添加习惯'));
    await tester.ensureVisible(find.text('记录观察'));
    await tester.tap(find.text('记录观察'));
    await tester.pump();
    expect(actions, ['create-habit', 'observation']);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 待办优先且已完成可原地展开，完成数仍包含全部记录',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // The repository can return completed tasks ahead of pending ones.
    // Only the preview is reordered; its total/count must remain unchanged.
    final tasks = [
      for (var id = 1; id <= 5; id++)
        Task(
          id: id,
          listId: 1,
          title: '任务 $id',
          priority: 'none',
          isCompleted: id <= 3,
          createdAt: now,
        ),
    ];
    await tester.pumpWidget(host(
      width: 390,
      tasks: tasks,
      onTaskToggle: (_) {},
    ));
    await tester.pumpAndSettle();

    final section = find.byKey(const ValueKey('today.section.tasks'));
    for (final id in [4, 5]) {
      expect(
        find.descendant(
          of: section,
          matching: find.byKey(ValueKey('today-task-$id')),
        ),
        findsOneWidget,
      );
    }
    for (final id in [1, 2, 3]) {
      expect(
        find.descendant(
          of: section,
          matching: find.byKey(ValueKey('today-task-$id')),
        ),
        findsNothing,
      );
    }
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('today-task-4'))).dy,
      lessThan(tester.getTopLeft(find.byKey(const ValueKey('today-task-5'))).dy),
    );
    final completed = find.byKey(const ValueKey('today.tasks.completed'));
    await tester.ensureVisible(completed);
    await tester.tap(completed);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('today-task-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('today-task-2')), findsOneWidget);
    expect(find.byKey(const ValueKey('today-task-3')), findsOneWidget);
    expect(tester.getTopLeft(find.byKey(const ValueKey('today-task-5'))).dy,
        lessThan(tester.getTopLeft(find.byKey(const ValueKey('today-task-1'))).dy));
    expect(find.text('3/5 完成'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  for (final width in [390.0, 1200.0]) {
    testWidgets('${width.toInt()} 今日轨迹与四维足迹共存，不阻断任务习惯', (tester) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(host(width: width));
      await tester.pumpAndSettle();
      expect(find.text('今日任务'), findsOneWidget);
      expect(find.text('习惯'), findsOneWidget);
      expect(find.text('今天值得留意的一件小事'), findsOneWidget);
      expect(find.text('专注 25 分钟'), findsOneWidget);
      if (width < 600) {
        // Mobile Today is action-first, while review owns the statistics.
        expect(find.text('今日事实'), findsNothing);
        expect(find.text('最近 7 天 · 四维足迹'), findsOneWidget);
        expect(find.byKey(const ValueKey('today.section.tasks')), findsOneWidget);
        expect(find.byKey(const ValueKey('today.section.habits')), findsOneWidget);
        expect(find.byKey(const ValueKey('today.section.timeline')), findsOneWidget);
      } else {
        expect(find.text('今日事实'), findsOneWidget);
        expect(find.text('最近 7 天 · 四维足迹'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });
  }

  testWidgets('移动端严格按照原型呈现任务→习惯→轨迹，标题不再放进卡片',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(host(
      width: 390,
      tasks: [
        Task(
          id: 11,
          listId: 1,
          title: '整理今天的计划',
          priority: 'none',
          isCompleted: false,
          createdAt: now,
        ),
      ],
      onTaskToggle: (_) {},
      onStartFocus: () {},
    ));
    await tester.pumpAndSettle();

    final tasks = find.byKey(const ValueKey('today.section.tasks'));
    final habits = find.byKey(const ValueKey('today.section.habits'));
    final timeline = find.byKey(const ValueKey('today.section.timeline'));
    expect(tester.getTopLeft(tasks).dy, lessThan(tester.getTopLeft(habits).dy));
    expect(tester.getTopLeft(habits).dy, lessThan(tester.getTopLeft(timeline).dy));
    expect(find.text('开始专注'), findsOneWidget);
    expect(find.text('记录行动，也记录生活。'), findsNothing);
    expect(find.byKey(const ValueKey('today.mobile.date')), findsOneWidget);

    final title = find.text('今日任务');
    final panel = find.descendant(of: tasks, matching: find.byType(FxCard)).first;
    final row = find.byKey(const ValueKey('today-task-11'));
    // The heading is above the card, not hidden below a large card inset.
    expect(tester.getBottomLeft(title).dy,
        lessThan(tester.getTopLeft(panel).dy));
    expect(tester.getTopLeft(panel).dy - tester.getBottomLeft(title).dy,
        lessThan(20));
    expect(tester.getTopLeft(row).dy - tester.getTopLeft(panel).dy,
        lessThan(18));
    expect(tester.getSize(row).height, greaterThanOrEqualTo(44));
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 今天任务圆形完成控件、习惯不挤入额外连胜信息', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(host(
      width: 390,
      tasks: [
        Task(id: 51, listId: 1, title: '先完成一件事',
            priority: 'none', isCompleted: true, createdAt: now),
        Task(id: 52, listId: 1, title: '继续推进',
            priority: 'none', isCompleted: false, createdAt: now),
      ],
      habits: [
        Habit(id: 61, userId: 1, name: '每天读书', icon: '📚',
            streakCount: 99, checkedToday: true, createdAt: now),
      ],
      onTaskToggle: (_) {},
      onHabitToggle: (_) {},
    ));
    await tester.pumpAndSettle();

    final completedFold = find.byKey(const ValueKey('today.tasks.completed'));
    await tester.ensureVisible(completedFold);
    await tester.tap(completedFold);
    await tester.pumpAndSettle();
    final completed = find.byKey(const ValueKey('today-task-51'));
    expect(completed, findsOneWidget);
    final circularBoxes = tester.widgetList<Container>(
      find.descendant(of: completed, matching: find.byType(Container)),
    ).where((widget) =>
        widget.decoration is BoxDecoration &&
        (widget.decoration! as BoxDecoration).shape == BoxShape.circle);
    expect(circularBoxes, isNotEmpty);
    final recordedFold = find.byKey(const ValueKey('today.habits.recorded'));
    await tester.ensureVisible(recordedFold);
    await tester.tap(recordedFold);
    await tester.pumpAndSettle();
    final habit = find.byKey(const ValueKey('today.habit.61'));
    expect(habit, findsOneWidget);
    expect(find.descendant(of: habit, matching: find.text('🔥 99')),
        findsNothing);
    expect(tester.getSize(find.byKey(
        const ValueKey('today.habit.record.61'))).width,
        greaterThanOrEqualTo(44));
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 今天轨迹按时间→事件→类别排版，而非图标在前', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(host(width: 390));
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('today.timeline.row.reflection:5'));
    await tester.ensureVisible(row);
    await tester.pump();
    expect(row, findsOneWidget);
    final time = find.descendant(
      of: row, matching: find.text(items.first.timeLabel),
    );
    final event = find.descendant(
      of: row, matching: find.text('今天值得留意的一件小事'),
    );
    final category = find.descendant(
      of: row, matching: find.text('观察'),
    );
    expect(time, findsOneWidget);
    expect(event, findsOneWidget);
    expect(category, findsOneWidget);
    expect(tester.getTopLeft(event).dx,
        greaterThan(tester.getTopLeft(time).dx + 42));
    expect(tester.getTopLeft(category).dy,
        greaterThan(tester.getTopLeft(event).dy));
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 今天轨迹收紧行高，并与回顾共用彩色类型标识', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final timeline = [
      TodayTimelineItem(
        id: 'task:1', kind: 'task_completed', title: '整理书桌',
        durationMinutes: 0, occurredAt: now,
      ),
      TodayTimelineItem(
        id: 'habit:1', kind: 'habit_checked', title: '早起',
        durationMinutes: 0, occurredAt: now,
      ),
      TodayTimelineItem(
        id: 'observation:1', kind: 'observation', title: '今天的观察',
        durationMinutes: 0, occurredAt: now,
      ),
    ];
    await tester.pumpWidget(host(width: 390, timeline: () async => timeline));
    await tester.pumpAndSettle();

    final section = find.byKey(const ValueKey('today.section.timeline'));
    expect(find.descendant(
      of: section, matching: find.byType(FxSeparator),
    ), findsNothing);
    for (final item in timeline) {
      final row = find.byKey(ValueKey('today.timeline.row.${item.id}'));
      await tester.ensureVisible(row);
      await tester.pump();
      expect(tester.getSize(row).height, lessThan(56));
      final marker = find.descendant(
        of: row, matching: find.byType(TimelineTypeLabel),
      );
      expect(marker, findsOneWidget);
      expect(tester.widget<TimelineTypeLabel>(marker).kind, item.kind);
      final dot = tester.widget<Container>(find.descendant(
        of: marker, matching: find.byType(Container),
      ).first);
      expect(
        (dot.decoration! as BoxDecoration).color,
        TimelineTypeLabel.resolvedColor(tester.element(marker), item.kind),
      );
      expect(find.descendant(
        of: row, matching: find.text(TimelineTypeLabel.labelFor(item.kind)),
      ), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 今天轨迹 200% 大字号自然换行不溢出', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(host(
      width: 360,
      textScale: 2,
      timeline: () async => [
        TodayTimelineItem(
          id: 'habit:long', kind: 'habit_checked',
          title: '很长的一段习惯名称用于验证字体放大后轨迹可以自然换行',
          durationMinutes: 0, occurredAt: now,
        ),
      ],
    ));
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('today.timeline.row.habit:long'));
    await tester.ensureVisible(row);
    expect(find.descendant(
      of: row, matching: find.byType(TimelineTypeLabel),
    ), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 今日习惯图标动作保留 44dp 热区及三种语义',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final tapped = <int>[];
    final all = [
      Habit(
        id: 31,
        userId: 1,
        name: '今天阅读',
        icon: '📚',
        color: '#1890ff',
        frequency: 'daily',
        checkedToday: false,
        createdAt: now,
      ),
      Habit(
        id: 32,
        userId: 1,
        name: '今天散步',
        icon: '🚶',
        color: '#52c41a',
        frequency: 'daily',
        checkedToday: true,
        createdAt: now,
      ),
      Habit(
        id: 33,
        userId: 1,
        name: '喝水',
        icon: '💧',
        color: '#1890ff',
        frequency: 'daily',
        checkedToday: true,
        allowMultiplePerDay: true,
        createdAt: now,
      ),
    ];
    await tester.pumpWidget(host(
      width: 360,
      habits: all,
      onHabitToggle: (habit) => tapped.add(habit.id),
    ));
    await tester.pumpAndSettle();

    final recordedFold = find.byKey(const ValueKey('today.habits.recorded'));
    await tester.ensureVisible(recordedFold);
    await tester.tap(recordedFold);
    await tester.pumpAndSettle();
    for (final (id, icon, hint) in [
      (31, LucideIcons.circle, '记录「今天阅读」今天的打卡'),
      (32, LucideIcons.circleCheck, '已记录「今天散步」，点击可取消今天的打卡'),
      (33, LucideIcons.circlePlus, '为「喝水」新增一次记录'),
    ]) {
      final control = find.byKey(ValueKey('today.habit.record.$id'));
      expect(control, findsOneWidget);
      final button = tester.widget<FxIconButton>(control);
      expect(button.icon, icon);
      expect(button.tooltip, hint);
      expect(tester.getSize(control).width, greaterThanOrEqualTo(44));
      expect(tester.getSize(control).height, greaterThanOrEqualTo(44));
      await tester.ensureVisible(control);
      await tester.tap(control);
      await tester.pump();
    }
    expect(tapped, [31, 32, 33]);
    // These are icon-only actions; status words must not form three buttons.
    expect(find.text('新增'), findsNothing);
    expect(find.text('已记录'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 今日习惯按钮显式可见，标题与打卡分离',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var recordCount = 0;
    await tester.pumpWidget(host(
      width: 390,
      habits: [
        Habit(
          id: 24,
          userId: 1,
          name: '每日阅读',
          icon: '📚',
          color: '#1890ff',
          frequency: 'daily',
          checkedToday: false,
          createdAt: now,
        ),
      ],
      onHabitToggle: (_) => recordCount++,
    ));
    await tester.pumpAndSettle();
    final section = find.byKey(const ValueKey('today.section.habits'));
    final record = find.byKey(const ValueKey('today.habit.record.24'));
    expect(section, findsOneWidget);
    expect(record, findsOneWidget);
    expect(find.text('每天'), findsOneWidget);
    expect(tester.getSize(record).height, greaterThanOrEqualTo(44));
    await tester.ensureVisible(record);
    await tester.tap(record);
    await tester.pump();
    expect(recordCount, 1);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  for (final scale in [1.3, 2.0]) {
    testWidgets('Android 360dp 图标操作适应文字放大 $scale',
        (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(host(
        width: 360,
        textScale: scale,
        habits: [
          Habit(
            id: 34,
            userId: 1,
            name: '一个标题特别长、仍应保留右侧打卡入口的习惯',
            icon: '📚',
            color: '#52c41a',
            frequency: 'daily',
            createdAt: now,
          ),
        ],
        onHabitToggle: (_) {},
      ));
      await tester.pumpAndSettle();

      final row = find.byKey(const ValueKey('today.habit.34'));
      final action = find.byKey(const ValueKey('today.habit.record.34'));
      expect(row, findsOneWidget);
      expect(action, findsOneWidget);
      final rowRect = tester.getRect(row);
      final actionRect = tester.getRect(action);
      expect(actionRect.left, greaterThan(rowRect.left));
      expect(actionRect.right, lessThanOrEqualTo(rowRect.right + 1));
      expect(actionRect.height, greaterThanOrEqualTo(44));
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });
  }

  testWidgets('Android 今日卡片收紧内边距，任务热区保持不小于 44dp',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(host(
      width: 390,
      tasks: [
        Task(
          id: 11,
          listId: 1,
          title: '整理今天的计划',
          priority: 'none',
          isCompleted: false,
          createdAt: now,
        ),
      ],
      habits: [
        Habit(
          id: 22,
          userId: 1,
          name: '每日阅读',
          icon: '📚',
          color: '#1890ff',
          frequency: 'daily',
          checkedToday: false,
          createdAt: now,
        ),
      ],
      onTaskToggle: (_) {},
    ));
    await tester.pumpAndSettle();

    final cards = tester.widgetList<FxCard>(find.byType(FxCard)).toList();
    expect(cards, isNotEmpty);
    for (final card in cards) {
      final padding = card.padding!.resolve(TextDirection.ltr);
      expect(padding.top, lessThanOrEqualTo(12));
      expect(padding.bottom, lessThanOrEqualTo(12));
    }
    final task = find.byKey(const ValueKey('today-task-11'));
    expect(task, findsOneWidget);
    expect(tester.getSize(task).height, inInclusiveRange(44, 56));
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('今天下拉刷新仅发起一轮辅助数据请求，独立组件仍可刷新', (tester) async {
    var coreRefreshes = 0;
    var dimensionLoads = 0;
    var reviewLoads = 0;
    var timelineLoads = 0;
    var tick = 0;

    await tester.pumpWidget(buildFxTestHost(
      home: StatefulBuilder(builder: (context, rebuild) {
        return Scaffold(
          body: DashboardBody(
            tasks: const [],
            habits: const [],
            refreshTick: tick,
            onRefresh: () async {
              coreRefreshes++;
              rebuild(() => tick++);
            },
            dimensionLoader: () async {
              dimensionLoads++;
              return <String, dynamic>{'dimensions': <dynamic>[]};
            },
            reviewLoader: () async {
              reviewLoads++;
              return <String, dynamic>{'questions': <dynamic>[], 'facts': <String, dynamic>{}};
            },
            timelineLoader: () async {
              timelineLoads++;
              return <TodayTimelineItem>[];
            },
          ),
        );
      }),
    ));
    await tester.pumpAndSettle();
    expect([dimensionLoads, reviewLoads, timelineLoads], [1, 1, 1]);

    await tester.widget<FxRefresh>(find.byType(FxRefresh)).onRefresh();
    await tester.pumpAndSettle();
    expect(coreRefreshes, 1);
    expect([dimensionLoads, reviewLoads, timelineLoads], [2, 2, 2]);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 空习惯保留原型 0/0 状态与添加习惯入口', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var opens = 0;
    var listNavigations = 0;

    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: DashboardBody(
          tasks: const [],
          habits: const [],
          onViewAllHabits: () => listNavigations++,
          onCreateHabit: () => opens++,
          dimensionLoader: () async => <String, dynamic>{'dimensions': []},
          reviewLoader: () async => <String, dynamic>{
            'questions': [],
            'facts': <String, dynamic>{},
          },
          timelineLoader: () async => <TodayTimelineItem>[],
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final habitSection = find.byKey(const ValueKey('today.section.habits'));
    expect(find.descendant(of: habitSection, matching: find.text('0/0 已打卡')),
        findsOneWidget);
    expect(find.text('还没有习惯记录'), findsOneWidget);
    expect(find.text('想开始时，再添加一个习惯。'), findsNothing);
    await tester.ensureVisible(find.text('添加习惯'));
    await tester.tap(find.text('添加习惯'));
    await tester.pump();
    expect(opens, 1);
    expect(listNavigations, 0);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 空轨迹无重复说明且保留记录观察入口', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var opens = 0;
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: DashboardBody(
        tasks: const [],
        habits: const [],
        onWriteObservation: () => opens++,
        dimensionLoader: () async => {'dimensions': []},
        reviewLoader: () async => {'questions': [], 'facts': {}},
        timelineLoader: () async => <TodayTimelineItem>[],
      )),
    ));
    await tester.pumpAndSettle();
    expect(find.text('今天还没有留下记录'), findsOneWidget);
    expect(find.text('先记住一件真实发生的事就好。'), findsNothing);
    expect(find.textContaining('新协议确认'), findsNothing);
    expect(find.textContaining('仅展示最多 100 条'), findsNothing);
    await tester.ensureVisible(find.text('记录观察'));
    await tester.tap(find.text('记录观察'));
    await tester.pump();
    expect(opens, 1);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('轨迹独立读取失败时提供重新加载，不阻断任务区', (tester) async {
    var retries = 0;
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: DashboardBody(
        tasks: const [],
        habits: const [],
        onRefresh: () { retries++; },
        dimensionLoader: () async => {'dimensions': []},
        reviewLoader: () async => {'questions': [], 'facts': {}},
        timelineLoader: () async => throw StateError('test-only timeline failure'),
      )),
    ));
    await tester.pumpAndSettle();
    expect(find.text('轨迹暂时没有读到'), findsOneWidget);
    expect(find.text('已有任务和习惯仍可使用，记录没有被清空。'), findsOneWidget);
    expect(find.text('今日任务'), findsOneWidget);
    await tester.ensureVisible(find.text('重新加载'));
    await tester.tap(find.text('重新加载'));
    await tester.pump();
    expect(retries, 1);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('今天后台刷新时旧轨迹保留且不闪回读取中', (tester) async {
    final waiting = Completer<List<TodayTimelineItem>>();
    var refreshTick = 0;
    var timelineCalls = 0;
    await tester.pumpWidget(buildFxTestHost(
      home: StatefulBuilder(builder: (context, rebuild) {
        return Scaffold(
          body: DashboardBody(
            tasks: const [],
            habits: const [],
            refreshTick: refreshTick,
            onRefresh: () async {
              rebuild(() => refreshTick++);
            },
            timelineLoader: () {
              timelineCalls++;
              return timelineCalls == 1 ? Future.value(items) : waiting.future;
            },
            dimensionLoader: () async => {'dimensions': []},
            reviewLoader: () async => {'questions': [], 'facts': {}},
          ),
        );
      }),
    ));
    await tester.pumpAndSettle();
    expect(find.text('专注 25 分钟'), findsOneWidget);
    expect(find.text('2 条记录'), findsOneWidget);

    await tester.widget<FxRefresh>(find.byType(FxRefresh)).onRefresh();
    await tester.pump();
    expect(timelineCalls, 2);
    expect(find.text('专注 25 分钟'), findsOneWidget);
    expect(find.text('2 条记录'), findsOneWidget);
    expect(find.text('正在读取今天的轨迹…'), findsNothing);

    waiting.complete(items);
    await tester.pumpAndSettle();
    expect(find.text('2 条记录'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('轨迹刷新失败保留上次成功条目和重新加载入口', (tester) async {
    var tick = 0;
    var calls = 0;
    await tester.pumpWidget(buildFxTestHost(
      home: StatefulBuilder(builder: (context, rebuild) {
        return Scaffold(
          body: DashboardBody(
            tasks: const [],
            habits: const [],
            refreshTick: tick,
            onRefresh: () async {
              rebuild(() => tick++);
            },
            timelineLoader: () {
              calls++;
              return calls == 1
                  ? Future.value(items)
                  : Future<List<TodayTimelineItem>>.error(
                      StateError('network temporarily unavailable'));
            },
            dimensionLoader: () async => {'dimensions': []},
            reviewLoader: () async => {'questions': [], 'facts': {}},
          ),
        );
      }),
    ));
    await tester.pumpAndSettle();
    expect(find.text('专注 25 分钟'), findsOneWidget);

    await tester.widget<FxRefresh>(find.byType(FxRefresh)).onRefresh();
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.text('轨迹刷新未确认'), findsOneWidget);
    expect(find.text('以下为上次成功读取的记录，请重新加载核对。'),
        findsOneWidget);
    expect(find.text('上次数据'), findsOneWidget);
    expect(find.text('专注 25 分钟'), findsOneWidget);
    expect(find.text('重新加载'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('首次轨迹读取失败后重试要显示进度，成功后恢复事实', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final waiting = Completer<List<TodayTimelineItem>>();
    var calls = 0;
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: DashboardBody(
        tasks: const [],
        habits: const [],
        timelineLoader: () {
          calls++;
          return calls == 1
              ? Future<List<TodayTimelineItem>>.error(StateError('offline'))
              : waiting.future;
        },
        dimensionLoader: () async => {'dimensions': []},
        reviewLoader: () async => {'questions': [], 'facts': {}},
      )),
    ));
    await tester.pumpAndSettle();
    expect(find.text('轨迹暂时没有读到'), findsOneWidget);

    await tester.ensureVisible(find.text('重新加载'));
    await tester.tap(find.text('重新加载'));
    await tester.pump();
    expect(calls, 2);
    expect(find.text('正在读取今天的轨迹…'), findsOneWidget);

    waiting.complete(items);
    await tester.pumpAndSettle();
    expect(find.text('专注 25 分钟'), findsOneWidget);
    expect(find.text('2 条记录'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('时间轨迹请求卡住时，今日任务仍可使用', (tester) async {
    final pending = Completer<List<TodayTimelineItem>>();
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(host(width: 1200, timeline: () => pending.future));
    await tester.pump();
    expect(find.text('今日任务'), findsOneWidget);
    expect(find.text('正在读取今天的轨迹…'), findsOneWidget);
    pending.complete(items);
    await tester.pumpAndSettle();
    expect(find.text('专注 25 分钟'), findsOneWidget);
    await disposeFxTestHost(tester);
  });

  testWidgets('今天页主线自动去重、余量轻提醒与桌面旁注收起可用', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final tasks = [
      Task(
        id: 101,
        listId: 1,
        title: '完成季度评审稿',
        priority: 'urgent_important',
        isCompleted: false,
        createdAt: now,
      ),
      Task(
        id: 102,
        listId: 1,
        title: '下午三点同步设计',
        priority: 'none',
        dueTime: '15:00',
        isCompleted: false,
        createdAt: now,
      ),
      for (var id = 103; id <= 107; id++)
        Task(
          id: id,
          listId: 1,
          title: '普通待办 $id',
          priority: 'none',
          isCompleted: false,
          createdAt: now,
        ),
    ];

    await tester.pumpWidget(host(width: 1280, tasks: tasks));
    await tester.pumpAndSettle();

    // 衬线事实句、今日主线（最多 2 项且与下方待办去重）、今日余量提醒
    expect(find.byKey(const ValueKey('today.editorial.sentence')), findsOneWidget);
    expect(find.byKey(const ValueKey('today.mainline.card')), findsOneWidget);
    expect(find.byKey(const ValueKey('today-task-101')), findsOneWidget);
    expect(find.byKey(const ValueKey('today-task-102')), findsOneWidget);
    expect(find.byKey(const ValueKey('today.capacity.banner')), findsOneWidget);

    // 桌面右侧旁注栏可一键收起与重新展开
    expect(find.byKey(const ValueKey('today.desktop.review')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('today.desktop.aside_toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('today.desktop.review')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('today.desktop.aside_toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('today.desktop.review')), findsOneWidget);

    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });
}
