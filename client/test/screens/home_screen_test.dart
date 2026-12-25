import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slowlight/screens/about_screen.dart';
import 'package:slowlight/screens/calendar_screen.dart';
import 'package:slowlight/screens/habit_tool_screen.dart';
import 'package:slowlight/screens/home_screen.dart';
import 'package:slowlight/screens/ideas_stream_screen.dart';
import 'package:slowlight/screens/list_manage_screen.dart';
import 'package:slowlight/screens/milestones_overview_screen.dart';
import 'package:slowlight/screens/plan_overview_screen.dart';
import 'package:slowlight/screens/pomodoro_screen.dart';
import 'package:slowlight/screens/quadrant_screen.dart';
import 'package:slowlight/screens/search_screen.dart';
import 'package:slowlight/screens/stats_screen.dart';
import 'package:slowlight/screens/task_tool_screen.dart';
import 'package:slowlight/screens/today_review_screen.dart';
import 'package:slowlight/services/data_mode_manager.dart';
import 'package:slowlight/services/data_service.dart';
import 'package:slowlight/ui/fx.dart'
    show FxGestureDetector, FxNotice, FxNoticePlacement, FxSegmented;
import 'package:slowlight/widgets/command_palette_dialog.dart';
import 'package:slowlight/widgets/dashboard/dashboard_body.dart';
import 'package:slowlight/widgets/review/review_period_workspace.dart';
import 'package:slowlight/widgets/task_detail_sheet.dart';

import '../helpers/isolated_test_db.dart';
import '../support/fx_test_host.dart';

void main() {
  setUpAll(() async {
    await useIsolatedTestDb('home_screen');
    SharedPreferences.setMockInitialValues({'data_mode': 'local'});
    FlutterSecureStorage.setMockInitialValues({});
    await DataModeManager().setLocal();
    if ((await DataService().getLists()).isEmpty) {
      await DataService().createList(name: '收集箱', isInbox: true);
    }
  });

  Future<void> pumpAt(
    WidgetTester tester, {
    required Size size,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(buildFxTestHost(home: const HomeScreen()));
    await tester.pump();
  }

  group('HomeScreen 稳定契约', () {
    for (final size in [
      const Size(360, 800),
      const Size(412, 915),
      const Size(500, 844),
      const Size(1200, 800),
    ]) {
      testWidgets('${size.width.toInt()}×${size.height.toInt()} 主壳不产生布局异常',
          (tester) async {
        await pumpAt(tester, size: size);
        expect(tester.takeException(), isNull);
        await disposeFxTestHost(tester);
      });
    }

    testWidgets('Android 主壳一致顶栏不出现分隔线或阴影，并保留搜索与设置入口',
        (tester) async {
      await pumpAt(tester, size: const Size(360, 800));
      for (final tab in ['today', 'plan', 'review', 'ideas']) {
        if (tab != 'today') {
          await tester.tap(find.byKey(ValueKey('home.bottom-nav.$tab')));
          await tester.pump();
        }
        final appBar = tester.widget<AppBar>(find.byType(AppBar).first);
        expect(appBar.bottom, isNull);
        expect(appBar.scrolledUnderElevation, 0);
        expect(find.byKey(const ValueKey('home.mobile.appbar.search')),
            findsOneWidget);
        expect(find.byKey(const ValueKey('home.mobile.appbar.settings')),
            findsOneWidget);
      }
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });

    testWidgets('Android 底栏固定 56dp 贴底，5 位布局含居中记下按钮与可读标签',
        (tester) async {
      await pumpAt(tester, size: const Size(360, 800));
      final nav = find.byKey(const ValueKey('home.bottom-nav'));
      expect(nav, findsOneWidget);
      expect(tester.getSize(nav).height, 56);
      expect(tester.getBottomLeft(nav).dy, closeTo(800, 1));
      expect(tester.getTopLeft(nav).dy, greaterThan(700));

      final items = ['today', 'plan', 'add', 'review', 'ideas']
          .map((name) => find.byKey(ValueKey('home.bottom-nav.$name')))
          .toList();
      for (final item in items) {
        expect(item, findsOneWidget);
      }
      expect(tester.getSize(items[2]).width, greaterThanOrEqualTo(44));
      expect(tester.getSize(items[2]).height, greaterThanOrEqualTo(44));
      for (var i = 1; i < items.length; i++) {
        expect(tester.getTopLeft(items[i]).dx,
            greaterThan(tester.getTopLeft(items[i - 1]).dx));
      }
      expect(find.descendant(of: nav, matching: find.text('今天')), findsOneWidget);
      expect(find.descendant(of: nav, matching: find.text('计划')), findsOneWidget);
      expect(find.descendant(of: nav, matching: find.text('回顾')), findsOneWidget);
      expect(find.descendant(of: nav, matching: find.text('想法')), findsOneWidget);

      final dashboard = find.byType(DashboardBody, skipOffstage: false);
      expect(dashboard, findsOneWidget);
      expect(tester.getSize(dashboard).height, greaterThan(300));
      expect(fxTooltipFinder('菜单'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });

    testWidgets('Android 计划与回顾顶部分段切换子视图并保留底栏和状态',
        (tester) async {
      await pumpAt(tester, size: const Size(360, 800));
      await tester.tap(find.byKey(const ValueKey('home.bottom-nav.plan')));
      await tester.pumpAndSettle();
      expect(find.byType(PlanOverviewScreen), findsOneWidget);
      final planSeg = find.byKey(const ValueKey('home.mobile.plan_subnav'));
      expect(planSeg, findsOneWidget);

      await tester.tap(find.descendant(of: planSeg, matching: find.text('习惯')));
      await tester.pumpAndSettle();
      final habits = find.byType(HabitToolScreen, skipOffstage: false);
      final habitState = tester.state(habits);
      expect(find.byKey(const ValueKey('home.bottom-nav')), findsOneWidget);
      expect(fxTooltipFinder('筛选习惯'), findsOneWidget);

      await tester.tap(find.descendant(of: planSeg, matching: find.text('日历')));
      await tester.pumpAndSettle();
      final calendar = find.byType(CalendarScreen, skipOffstage: false);
      final calendarState = tester.state(calendar);
      expect(find.byType(CalendarMonthTitle), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('home.bottom-nav.review')));
      await tester.pumpAndSettle();
      final reviewSeg = find.byKey(const ValueKey('home.mobile.review_subnav'));
      expect(reviewSeg, findsOneWidget);
      await tester.tap(find.descendant(of: reviewSeg, matching: find.text('大事记')));
      await tester.pumpAndSettle();
      expect(find.byType(MilestonesOverviewScreen), findsOneWidget);

      await tester.tap(find.descendant(of: reviewSeg, matching: find.text('数一数')));
      await tester.pumpAndSettle();
      expect(find.byType(StatsScreen), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('home.bottom-nav.ideas')));
      await tester.pumpAndSettle();
      expect(find.byType(IdeasStreamScreen), findsOneWidget);

      // 切回计划下的习惯与日历，验证状态仍被保留。
      await tester.tap(find.byKey(const ValueKey('home.bottom-nav.plan')));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: planSeg, matching: find.text('习惯')));
      await tester.pump();
      expect(identical(tester.state(habits), habitState), isTrue);
      await tester.tap(find.descendant(of: planSeg, matching: find.text('日历')));
      await tester.pump();
      expect(identical(tester.state(calendar), calendarState), isTrue);

      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });

    testWidgets('Android 三段实用抽屉宽度、快捷视图、我的清单直达与整理工具返回',
        (tester) async {
      await pumpAt(tester, size: const Size(360, 800));
      await tester.pumpAndSettle();
      await tester.tap(fxTooltipFinder('菜单'));
      await tester.pumpAndSettle();

      final drawer = find.byType(Drawer);
      expect(drawer, findsOneWidget);
      expect(tester.getSize(drawer).width, closeTo(360 * .78, .01));
      expect(find.text('快捷视图'), findsOneWidget);
      expect(find.text('我的清单'), findsOneWidget);
      expect(find.text('专注与节奏'), findsOneWidget);
      expect(find.text('收集箱'), findsOneWidget);
      expect(find.byKey(const ValueKey('home.drawer.theme_toggle')),
          findsOneWidget);
      expect(fxTooltipFinder('关闭'), findsOneWidget);

      // 点击我的清单中的收集箱直达任务页并带清单筛选。
      await tester.ensureVisible(find.text('收集箱'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('收集箱'));
      await tester.pumpAndSettle();
      expect(find.byType(TaskToolScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('tasks.list_filter.chip')),
          findsOneWidget);

      // 打开整理中的清单管理（二级工具隐藏底栏，点返回回到上一次主 Tab）。
      await tester.tap(fxTooltipFinder('菜单'));
      await tester.pumpAndSettle();
      final scrollable = find
          .descendant(of: drawer, matching: find.byType(Scrollable))
          .first;
      await tester.scrollUntilVisible(
        find.text('清单管理'),
        120,
        scrollable: scrollable,
      );
      await tester.tap(find.text('清单管理'));
      await tester.pumpAndSettle();
      expect(find.byType(ListManageScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('home.bottom-nav')), findsNothing);
      await tester.tap(fxTooltipFinder('返回'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('home.bottom-nav')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });

    testWidgets('Android 412dp 130% 字号下顶栏与抽屉可达', (tester) async {
      await pumpAt(tester, size: const Size(412, 915), textScale: 1.3);
      await tester.tap(fxTooltipFinder('菜单'));
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(Drawer)).width,
          closeTo(412 * .78, .01));
      await tester.tap(fxTooltipFinder('关闭'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('home.bottom-nav')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });

    testWidgets('Android 320dp 大字号抽屉保留可达与滚动布局', (tester) async {
      await pumpAt(tester, size: const Size(320, 640), textScale: 2);
      await tester.tap(fxTooltipFinder('菜单'));
      await tester.pumpAndSettle();
      expect(find.byType(Drawer), findsOneWidget);
      final scrollable = find
          .descendant(
            of: find.byType(Drawer),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('标签管理'),
        120,
        scrollable: scrollable,
      );
      expect(find.text('标签管理'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });

    testWidgets('抽屉本地同步只读、关于与搜索二级路由可返回', (tester) async {
      await pumpAt(tester, size: const Size(360, 800));
      await tester.tap(fxTooltipFinder('菜单'));
      await tester.pumpAndSettle();
      final localStatus = find.text('本地数据');
      expect(localStatus, findsOneWidget);
      expect(
        find.ancestor(
          of: localStatus,
          matching: find.byType(FxGestureDetector),
        ),
        findsNothing,
      );
      await tester.tap(fxTooltipFinder('关于'));
      await tester.pumpAndSettle();
      expect(find.byType(AboutScreen), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('home.bottom-nav')), findsOneWidget);

      await tester.tap(fxTooltipFinder('菜单'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();
      expect(find.byType(SearchScreen), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.byKey(const ValueKey('home.bottom-nav')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });

    testWidgets('Windows 侧栏 4+1 主线、折叠组织工具与命令面板可达',
        (tester) async {
      await pumpAt(tester, size: const Size(1200, 800));
      expect(find.text('所行映我'), findsOneWidget);
      expect(find.text('SlowLight'), findsOneWidget);
      expect(find.byKey(const ValueKey('home.sidebar.quick_add')),
          findsOneWidget);
      expect(find.text('计划'), findsOneWidget);
      expect(find.text('专注'), findsOneWidget);
      expect(find.text('大事记'), findsOneWidget);
      expect(find.text('数一数'), findsOneWidget);
      expect(find.text('想法'), findsOneWidget);

      // 组织工具默认折叠
      expect(find.text('观察标签'), findsNothing);
      final sidebarScroll = find
          .descendant(
            of: find.byKey(const ValueKey('home.sidebar.scroll')),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('组织工具'),
        120,
        scrollable: sidebarScroll,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('组织工具'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('观察标签'),
        120,
        scrollable: sidebarScroll,
      );
      await tester.pumpAndSettle();
      expect(find.text('清单'), findsOneWidget);
      expect(find.text('观察标签'), findsOneWidget);

      // 点击专注在主工作区打开
      await tester.tap(find.text('专注').first);
      await tester.pump();
      expect(find.byType(PomodoroScreen), findsOneWidget);

      // 点击搜索栏打开全局命令面板并按关键词过滤直达想法页
      await tester.tap(find.byKey(const ValueKey('home.sidebar.search')));
      await tester.pumpAndSettle();
      expect(find.byType(CommandPaletteDialog), findsOneWidget);
      final cmdInput = find.descendant(
        of: find.byKey(const ValueKey('command_palette.input')),
        matching: find.byType(EditableText),
      );
      await tester.enterText(cmdInput, '想法');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('command_palette.item.openIdeas')));
      await tester.pumpAndSettle();
      expect(find.byType(IdeasStreamScreen), findsOneWidget);

      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });

    testWidgets('Android 居中＋快捷记下可创建今天任务并停留在原页', (tester) async {
      final stamp = DateTime.now().microsecondsSinceEpoch;
      final title = '快捷记下测试 $stamp';
      await pumpAt(tester, size: const Size(360, 850));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('home.bottom-nav.add')));
      await tester.pumpAndSettle();
      final input = find.descendant(
        of: find.byKey(const ValueKey('quick_capture.input')),
        matching: find.byType(EditableText),
      );
      await tester.enterText(input, title);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('quick_capture.submit')));
      await tester.pumpAndSettle();

      final tasks = await tester.runAsync(DataService().getAllTasks);
      expect(tasks!.any((t) => t.title == title), isTrue);
      expect(find.byType(DashboardBody), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });

    testWidgets('返回退出提示不清除其它业务通知，导航后单独消失', (tester) async {
      await pumpAt(tester, size: const Size(360, 800));
      FxNotice.show(
        tester.element(find.byType(HomeScreen)),
        '已有任务撤销提示',
        placement: FxNoticePlacement.undo,
        duration: const Duration(seconds: 10),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('已有任务撤销提示'), findsOneWidget);
      expect(find.text('再按一次退出 SlowLight'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('home.bottom-nav.review')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('已有任务撤销提示'), findsOneWidget);
      expect(find.text('再按一次退出 SlowLight'), findsNothing);
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });

    testWidgets('Android 切换顶层页面后，连按返回退出窗口重新计时', (tester) async {
      await pumpAt(tester, size: const Size(360, 800));
      final exitCalls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'SystemNavigator.pop') exitCalls.add(call);
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('home.bottom-nav.review')));
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pump();

      expect(exitCalls, isEmpty);
      expect(find.text('再按一次退出 SlowLight'), findsWidgets);
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });

    testWidgets('降低动态效果时工作区切换动效立即完成', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(buildFxTestHost(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: const HomeScreen(),
      ));
      await tester.pump();

      final transition = find.byKey(const ValueKey('home.workspace.transition'));
      await tester.tap(find.byKey(const ValueKey('home.bottom-nav.review')));
      await tester.pump();
      expect(tester.widget<FadeTransition>(transition).opacity.value, 1);
      await tester.tap(find.byKey(const ValueKey('home.bottom-nav.today')));
      await tester.pump();
      expect(tester.widget<FadeTransition>(transition).opacity.value, 1);
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });

    testWidgets('今天与回顾切换不销毁今天工作台状态，且保留六周期回顾工作区',
        (tester) async {
      await pumpAt(tester, size: const Size(360, 800), textScale: 1.3);
      final today = find.byType(DashboardBody, skipOffstage: false);
      expect(today, findsOneWidget);
      final dashboardState = tester.state(today);

      await tester.tap(find.byKey(const ValueKey('home.bottom-nav.review')));
      await tester.pumpAndSettle();
      final workspace = find.byType(ReviewPeriodWorkspace);
      expect(find.byType(TodayReviewScreen), findsOneWidget);
      final reviewState = tester.state(workspace);

      for (final period in ['week', 'month', 'quarter', 'year']) {
        final key = find.byKey(ValueKey('review.period.$period'));
        await tester.ensureVisible(key);
        await tester.tap(key);
        await tester.pumpAndSettle();
        final periods =
            find.descendant(of: workspace, matching: find.byType(FxSegmented)).first;
        expect(
          tester.widget<FxSegmented>(periods).selectedIndex,
          ['today', 'week', 'month', 'quarter', 'year'].indexOf(period),
        );
      }

      await tester.tap(find.byKey(const ValueKey('home.bottom-nav.today')));
      await tester.pumpAndSettle();
      expect(identical(tester.state(today), dashboardState), isTrue);
      await tester.tap(find.byKey(const ValueKey('home.bottom-nav.review')));
      await tester.pumpAndSettle();
      expect(identical(tester.state(workspace), reviewState), isTrue);
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });

    testWidgets('Windows 从任务工具切换到习惯时保护未保存详情草稿', (tester) async {
      final list = await DataService().createList(name: '草稿防丢失测试');
      final task = await DataService().createTask(
        listId: list.id,
        title: '尚待处理的工作',
        dueDate: DateTime.now(),
      );
      await pumpAt(tester, size: const Size(1200, 800));
      await tester.tap(find.text('任务').first);
      await tester.pumpAndSettle();
      expect(find.byType(TaskToolScreen), findsOneWidget);

      await tester.tap(find.byKey(ValueKey('tasks.row.${task.id}')));
      await tester.pumpAndSettle();
      final title = find
          .descendant(
            of: find.byType(TaskDetailSheet),
            matching: find.byType(EditableText),
          )
          .first;
      await tester.enterText(title, '尚未保存的工作草稿');
      await tester.pump();

      await tester.tap(find.text('习惯').first);
      await tester.pumpAndSettle();
      expect(find.text('放弃未保存的修改？'), findsOneWidget);
      await tester.tap(find.text('继续编辑'));
      await tester.pumpAndSettle();
      expect(find.byType(TaskToolScreen), findsOneWidget);
      expect(
        tester.widget<EditableText>(title).controller.text,
        '尚未保存的工作草稿',
      );

      await tester.tap(find.text('习惯').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('放弃修改'));
      await tester.pumpAndSettle();
      expect(find.byType(HabitToolScreen), findsOneWidget);
      expect(find.byType(TaskDetailSheet), findsNothing);
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });

    testWidgets('四象限入口可以进入实际功能页', (tester) async {
      await pumpAt(tester, size: const Size(1200, 800));
      await tester.tap(find.text('四象限'));
      await tester.pump();
      expect(find.byType(QuadrantScreen), findsOneWidget);
      await disposeFxTestHost(tester);
    });

    testWidgets('移动端支持左缘右滑打开并左滑关闭抽屉，以及点击遮罩关闭',
        (tester) async {
      await pumpAt(tester, size: const Size(360, 800));

      await tester.dragFrom(const Offset(40, 240), const Offset(280, 0));
      await tester.pumpAndSettle();
      expect(fxTooltipFinder('关闭'), findsOneWidget);

      await tester.dragFrom(const Offset(260, 240), const Offset(-280, 0));
      await tester.pumpAndSettle();
      expect(fxTooltipFinder('关闭'), findsNothing);

      await tester.tap(fxTooltipFinder('菜单'));
      await tester.pumpAndSettle();
      expect(fxTooltipFinder('关闭'), findsOneWidget);

      await tester.tapAt(const Offset(350, 300));
      await tester.pumpAndSettle();
      expect(fxTooltipFinder('关闭'), findsNothing);
      await disposeFxTestHost(tester);
    });

    testWidgets('Android 返回键先关闭非底栏工具页，在主 Tab 需要两次返回才退出',
        (tester) async {
      var exitCalls = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'SystemNavigator.pop') exitCalls++;
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });

      await pumpAt(tester, size: const Size(360, 800));
      await tester.tap(fxTooltipFinder('菜单'));
      await tester.pumpAndSettle();
      final scrollable = find
          .descendant(
            of: find.byType(Drawer),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('清单管理'),
        120,
        scrollable: scrollable,
      );
      await tester.tap(find.text('清单管理'));
      await tester.pumpAndSettle();
      expect(find.byType(ListManageScreen), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(ListManageScreen), findsNothing);
      expect(find.text('再按一次退出 SlowLight'), findsNothing);
      expect(exitCalls, 0);

      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.text('再按一次退出 SlowLight'), findsOneWidget);
      expect(exitCalls, 0);

      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(exitCalls, 1);
      await disposeFxTestHost(tester);
    });

    testWidgets('习惯图标在抽屉与桌面侧栏保持 Lucide Repeat 一致性',
        (tester) async {
      await pumpAt(tester, size: const Size(1200, 800));
      expect(find.byIcon(LucideIcons.repeat), findsOneWidget);
      await disposeFxTestHost(tester);
    });
  });
}
