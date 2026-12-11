import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slowlight/services/data_mode_manager.dart';
import 'package:slowlight/models/habit.dart';
import 'package:slowlight/models/habit_checkin_error.dart';
import 'package:slowlight/widgets/habit_editor_dialog.dart';
import 'package:slowlight/ui/fx.dart';

import '../support/fx_test_host.dart';
import '../helpers/isolated_test_db.dart';

void main() {
  setUpAll(() async {
    await useIsolatedTestDb('habit_editor_v3_recovery');
    SharedPreferences.setMockInitialValues({'data_mode': 'local'});
    FlutterSecureStorage.setMockInitialValues({});
    await DataModeManager().setLocal();
  });
  testWidgets('UI-32 习惯编辑规则按需展示且明确拒绝后保留草稿', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1100, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var attempts = 0;
    var unknown = 0;
    await tester.pumpWidget(buildFxTestHost(home: Scaffold(
      body: HabitEditorDialog(
        habit: Habit(id: 510, userId: 1, name: '保留历史',
          scheduleRule: const {'kind':'interval','unit':'day','every':1,
            'anchor_date':'2026-01-01','anchor_time':'08:00'},
          createdAt: DateTime(2026, 1, 1)),
        onSubmit: (_) async {
          attempts++;
          throw const HabitCheckinRejected('已有记录，不能修改记录类型或单位');
        },
        onUnconfirmed: (_) => unknown++,
      ),
    )));
    await tester.pumpAndSettle();
    expect(find.text('预览不等于实际提醒；漏记不顺延周期。'), findsNothing);
    final help = find.byKey(const ValueKey('habit.schedule.help'));
    await tester.ensureVisible(help);
    await tester.tap(help);
    await tester.pumpAndSettle();
    expect(find.text('预览不等于实际提醒；漏记不顺延周期。'), findsOneWidget);
    Navigator.of(tester.element(find.text('预览不等于实际提醒；漏记不顺延周期。'))).pop();
    await tester.pumpAndSettle();
    expect(find.text('预览不等于实际提醒；漏记不顺延周期。'), findsNothing);
    final save = find.text('保存');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('已有记录，不能修改记录类型或单位'), findsOneWidget);
    expect(find.text('已核对，允许重新保存'), findsNothing);
    expect(unknown, 0);
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(unknown, 0);
    await disposeFxTestHost(tester);
  });

  testWidgets('X05 未确认草稿重新打开时完整回填 V3 频率规则', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1100, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final draft = HabitEditorValue(
      name: '间隔阅读',
      icon: '📚',
      color: '#1890ff',
      frequency: 'custom',
      targetDays: 0,
      systemTagId: null,
      preferredPeriod: 'evening',
      durationMin: 0,
      generateTask: false,
      showCheckinDialog: true,
      specificTime: '',
      reminderAt: const {'enabled': false},
      scheduleRule: const {
        'kind': 'specific',
        'unit': 'month',
        'every': 2,
        'anchor_date': '2026-07-15',
        'anchor_time': '17:30',
        'month_days': [7, 21],
        'weekdays': [1, 3],
        'last_day': true,
        'target_count': 3,
        'reminder_mode': 'daily',
        'reminder_time': '18:45',
      },
    );
    HabitEditorValue? saved;
    var reviewed = 0;
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
          body: HabitEditorDialog(
        initialValue: draft,
        onReceiptReviewed: () => reviewed++,
        onSubmit: (value) async {
          saved = value;
        },
      )),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('已恢复上次未确认的草稿'), findsOneWidget);
    await tester.ensureVisible(find.text('已核对，允许重新保存'));
    await tester.tap(find.text('已核对，允许重新保存'));
    await tester.pumpAndSettle();
    expect(reviewed, 1);
    await tester.ensureVisible(find.text('创建习惯'));
    await tester.tap(find.text('创建习惯'));
    await tester.pump();
    final rule = saved?.scheduleRule;
    expect(rule, isNotNull);
    expect(rule?['kind'], 'specific');
    expect(rule?['unit'], 'month');
    expect(rule?['every'], 2);
    expect(rule?['month_days'], [7, 21]);
    expect(rule?['last_day'], isTrue);
    expect(rule?['anchor_date'], '2026-07-15');
    expect(rule?['anchor_time'], '17:30');
    expect(rule?['reminder_mode'], 'daily');
    expect(rule?['reminder_time'], '18:45');
    await disposeFxTestHost(tester);
  });

  testWidgets('X05 旧习惯无计划时间时不覆盖原 V3 起算时刻和提醒时刻', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1100, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final habit = Habit(
      id: 505,
      userId: 1,
      name: '旧 V3 习惯',
      specificTime: '',
      reminderAt: const {'enabled': false},
      scheduleRule: const {
        'kind': 'interval',
        'unit': 'day',
        'every': 3,
        'anchor_date': '2026-06-01',
        'anchor_time': '06:35',
        'reminder_mode': 'off',
        'reminder_time': '20:10',
      },
      createdAt: DateTime(2026, 1, 1),
    );
    HabitEditorValue? saved;
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
          body: HabitEditorDialog(
        habit: habit,
        onSubmit: (value) async {
          saved = value;
        },
      )),
    ));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    await tester.pump();
    expect(saved?.scheduleRule['anchor_time'], '06:35');
    expect(saved?.scheduleRule['reminder_time'], '20:10');
    expect(saved?.scheduleRule['every'], 3);
    await disposeFxTestHost(tester);
  });

  testWidgets('P1-8 V3 起算时刻优先于旧字段，普通保存保留旧投影', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1100, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final habit = Habit(
      id: 509, userId: 1, name: '起算时刻',
      specificTime: '19:30',
      scheduleRule: const {
        'kind': 'interval', 'unit': 'day', 'every': 1,
        'anchor_date': '2026-01-01', 'anchor_time': '06:35',
        'reminder_mode': 'off', 'reminder_time': '20:10',
      },
      createdAt: DateTime(2026, 1, 1),
    );
    HabitEditorValue? saved;
    await tester.pumpWidget(buildFxTestHost(home: Scaffold(
      body: HabitEditorDialog(habit: habit, onSubmit: (v) async { saved = v; }),
    )));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    await tester.pump();
    expect(saved?.scheduleRule['anchor_time'], '06:35');
    expect(saved?.specificTime, '19:30');
    await disposeFxTestHost(tester);
  });

  testWidgets('X05 旧习惯改名时保留空排程与原频率', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1100, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final habit = Habit(
      id: 506,
      userId: 1,
      name: '旧习惯',
      frequency: 'custom',
      specificTime: '19:30',
      reminderAt: const {'enabled': true, 'hour': 19, 'minute': 20},
      createdAt: DateTime(2026, 1, 1),
    );
    HabitEditorValue? saved;
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: HabitEditorDialog(habit: habit, onSubmit: (value) async {
          saved = value;
        }),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(FxInput).first, '新名称');
    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    await tester.pump();

    expect(saved?.name, '新名称');
    expect(saved?.frequency, 'custom');
    expect(saved?.scheduleRule, isEmpty);
    expect(saved?.specificTime, '19:30');
    expect(saved?.reminderAt, habit.reminderAt);
    await disposeFxTestHost(tester);
  });

  testWidgets('X05 主动修改旧习惯的排程时提交 V3 规则', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1100, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final habit = Habit(
      id: 507,
      userId: 1,
      name: '旧周计划',
      frequency: 'weekly',
      createdAt: DateTime(2026, 1, 1),
    );
    HabitEditorValue? saved;
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: HabitEditorDialog(habit: habit, loadEarliestLogDate: () async => '2026-01-01', onSubmit: (value) async {
          saved = value;
        }),
      ),
    ));
    await tester.pumpAndSettle();
    final every = find.byWidgetPredicate(
      (widget) => widget is FxInput && widget.key == const ValueKey('habit-editor-interval'),
    );
    await tester.ensureVisible(every);
    await tester.enterText(every, '2');
    final anchor = find.byWidgetPredicate(
      (widget) => widget is FxInput && widget.placeholder == 'YYYY-MM-DD',
    );
    await tester.ensureVisible(anchor);
    await tester.enterText(anchor, '2026-01-01');
    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    await tester.pump();

    expect(saved?.frequency, 'custom');
    expect(saved?.scheduleRule['unit'], 'week');
    expect(saved?.scheduleRule['every'], 2);
    expect(saved?.scheduleRule['anchor_date'], '2026-01-01');
    await disposeFxTestHost(tester);
  });


  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets('#559 ${platform.name} 补全默认排期使用历史首日', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = platform == TargetPlatform.android
          ? const Size(360, 850) : const Size(1100, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final habit = Habit(id: 559, userId: 1, name: '旧习惯',
          frequency: 'daily', createdAt: DateTime(2026, 1, 1));
      HabitEditorValue? saved;
      await tester.pumpWidget(buildFxTestHost(home: Scaffold(
        body: HabitEditorDialog(habit: habit,
          loadEarliestLogDate: () async => '2026-11-04',
          onSubmit: (value) async { saved = value; }),
      )));
      await tester.pumpAndSettle();
      final anchor = find.byWidgetPredicate((w) => w is FxInput && w.placeholder == 'YYYY-MM-DD');
      expect(tester.widget<FxInput>(anchor).controller!.text, '2026-11-04');
      final upgrade = find.byKey(const ValueKey('legacy-schedule-upgrade'));
      await tester.ensureVisible(upgrade);
      await tester.tap(find.text('补全排期'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('保存'));
      await tester.tap(find.text('保存'));
      await tester.pump();
      expect(saved?.scheduleRule['anchor_date'], '2026-11-04');
      expect(saved?.scheduleRule['kind'], 'interval');
      await disposeFxTestHost(tester);
    });
  }

  testWidgets('#559 历史读取失败只阻止排期转换，普通编辑仍保留旧规则', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1100, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final habit = Habit(id: 560, userId: 1, name: '旧习惯',
        frequency: 'daily', createdAt: DateTime(2026, 1, 1));
    HabitEditorValue? saved;
    await tester.pumpWidget(buildFxTestHost(home: Scaffold(
      body: HabitEditorDialog(habit: habit,
        loadEarliestLogDate: () async => throw StateError('offline'),
        onSubmit: (value) async { saved = value; }),
    )));
    await tester.pumpAndSettle();
    final upgrade = find.byKey(const ValueKey('legacy-schedule-upgrade'));
    await tester.ensureVisible(upgrade);
    await tester.tap(find.text('补全排期'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(saved, isNull);
    expect(find.text('历史记录未确认，不能补全排期；请重新读取'), findsOneWidget);
    await tester.ensureVisible(upgrade);
    await tester.tap(find.text('补全排期'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    await tester.pump();
    expect(saved?.scheduleRule, isEmpty);
    await disposeFxTestHost(tester);
  });

  testWidgets('X05 Windows 取消编辑必须先确认未保存的草稿', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1100, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
          body: Builder(
        builder: (context) => FxButton(
          label: '打开编辑器',
          onPressed: () => unawaited(HabitEditorDialog.show(context)),
        ),
      )),
    ));
    await tester.tap(find.text('打开编辑器'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(FxInput).first, '未保存的习惯名称');
    await tester.pump();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的习惯？'), findsOneWidget);
    expect(find.byType(HabitEditorDialog), findsOneWidget);
    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();
    expect(find.byType(HabitEditorDialog), findsNothing);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets('P1-8 ${platform.name} 周期目标单一多次开关与 V3 提醒一致',
        (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = platform == TargetPlatform.windows
          ? const Size(1100, 850) : const Size(390, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final habit = Habit(
        id: 508, userId: 1, name: '每周目标', recordType: 'legacy',
        allowMultiplePerDay: true,
        reminderAt: const {'enabled': true, 'hour': 6, 'minute': 10},
        scheduleRule: const {
          'kind': 'goal', 'unit': 'week', 'every': 1,
          'anchor_date': '2026-01-01', 'same_day_multiple': false,
          'reminder_mode': 'daily', 'reminder_time': '20:45',
        },
        createdAt: DateTime(2026, 1, 1),
      );
      HabitEditorValue? saved;
      await tester.pumpWidget(buildFxTestHost(home: Scaffold(
        body: HabitEditorDialog(habit: habit, onSubmit: (v) async { saved = v; }),
      )));
      await tester.pumpAndSettle();
      FxSegmented segment(String label) => tester.widgetList<FxSegmented>(
        find.byType(FxSegmented),
      ).firstWhere((item) => item.labels.contains(label));
      final recordGroup = find.byKey(const ValueKey('habit-editor-settings-record'));
      await tester.ensureVisible(recordGroup);
      await tester.tap(find.text('记录与目标'));
      await tester.pumpAndSettle();
      expect(segment('原有方式').selectedIndex, 0);
      segment('原有方式').onChanged(1);
      await tester.pump();
      expect(segment('原有方式').labels, contains('原有方式'));
      segment('原有方式').onChanged(0);
      await tester.pump();
      final multiple = tester.widget<FxSwitch>(find.byWidgetPredicate(
        (w) => w is FxSwitch && w.label == '允许同一天计入多次',
      ));
      expect(multiple.value, isFalse);
      multiple.onChanged!(true);
      await tester.pump();
      segment('每天定时').onChanged(0);
      await tester.pump();
      expect(find.text('允许一天多次记录'), findsNothing);
      await tester.ensureVisible(find.text('保存'));
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(saved?.recordType, 'legacy');
      expect(saved?.allowMultiplePerDay, isTrue);
      expect(saved?.scheduleRule['same_day_multiple'], isTrue);
      expect(saved?.scheduleRule['reminder_mode'], 'off');
      expect(saved?.scheduleRule['reminder_time'], '20:45');
      expect(saved?.reminderAt, {'enabled': false});
      await disposeFxTestHost(tester);
    });
  }

  testWidgets('P1-8 喝水模板提交每日目标与独立多次记录', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1100, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    HabitEditorValue? saved;
    await tester.pumpWidget(buildFxTestHost(home: Scaffold(
      body: HabitEditorDialog(onSubmit: (v) async { saved = v; }),
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('从模板创建'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('💧 喝水'));
    await tester.tap(find.text('💧 喝水'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('从模板创建'));
    await tester.tap(find.text('从模板创建'));
    await tester.pump();
    expect(find.text('每天累计8杯'), findsOneWidget);
    await tester.ensureVisible(find.text('创建习惯'));
    await tester.tap(find.text('创建习惯'));
    await tester.pumpAndSettle();
    expect(saved?.scheduleRule['kind'], 'goal');
    expect(saved?.scheduleRule['unit'], 'day');
    expect(saved?.scheduleRule['every'], 1);
    expect(saved?.scheduleRule['same_day_multiple'], isTrue);
    expect(saved?.recordType, 'count');
    expect(saved?.recordUnit, '杯');
    expect(saved?.goalPeriod, 'day');
    expect(saved?.goalMetric, 'count');
    expect(saved?.goalValue, 8);
    expect(saved?.allowMultiplePerDay, isTrue);
    await disposeFxTestHost(tester);
  });

  testWidgets('X05 V4 工作日快捷设置与五次排期不修改习惯名称', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    HabitEditorValue? saved;
    await tester.pumpWidget(buildFxTestHost(home: Scaffold(
      body: HabitEditorDialog(onSubmit: (value) async { saved = value; }),
    )));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(FxInput).first, '工作日阅读');
    await tester.ensureVisible(find.text('工作日'));
    await tester.tap(find.text('工作日'));
    await tester.pumpAndSettle();
    expect(find.textContaining('每周一至周五'), findsOneWidget);
    expect(find.text('记录类型'), findsNothing);
    final monday = find.byKey(const ValueKey('habit-editor-date-week-1'));
    final saturday = find.byKey(const ValueKey('habit-editor-date-week-6'));
    final selected = tester.widget<FxChip>(
      find.descendant(of: monday, matching: find.byType(FxChip)));
    final unselected = tester.widget<FxChoiceChip>(saturday);
    final scheme = Theme.of(tester.element(monday)).colorScheme;
    expect(selected.backgroundColor, scheme.primary);
    expect(selected.foregroundColor, scheme.onPrimary);
    expect(unselected.selected, isFalse);
    final preview = find.byKey(const ValueKey('habit-editor-preview-toggle'));
    await tester.ensureVisible(preview);
    await tester.tap(preview);
    await tester.pumpAndSettle();
    expect(find.text('收起排期'), findsOneWidget);
    final rows = find.byWidgetPredicate((widget) => widget is Padding &&
      widget.key is ValueKey<String> &&
      (widget.key as ValueKey<String>).value.startsWith('habit-editor-preview-row-'));
    expect(rows, findsNWidgets(5));
    for (var i = 0; i < 5; i++) {
      final row = find.byKey(ValueKey('habit-editor-preview-row-$i'));
      final text = tester.widget<Text>(find.descendant(of: row, matching: find.byType(Text)));
      expect(text.data, matches(RegExp(r'周[一二三四五]')));
    }
    await tester.ensureVisible(preview);
    await tester.tap(preview);
    await tester.pumpAndSettle();
    expect(rows, findsNothing);
    final footer = find.byKey(const ValueKey('habit-editor-desktop-footer'));
    final save = find.descendant(of: footer, matching: find.widgetWithText(FxButton, '创建习惯'));
    expect(tester.getRect(save).right, closeTo(tester.getRect(footer).right, 1));
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(saved?.name, '工作日阅读');
    expect(saved?.scheduleRule['kind'], 'specific');
    expect(saved?.scheduleRule['weekdays'], [1, 2, 3, 4, 5]);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('X05 V4 Windows 工作日普通编辑首屏无需滚动', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final habit = Habit(id: 511, userId: 1, name: '起床洗漱', recordType: 'check',
      scheduleRule: const {'kind': 'specific', 'unit': 'week', 'every': 1,
        'weekdays': [1, 2, 3, 4, 5], 'anchor_date': '2026-01-01',
        'anchor_time': '06:30'}, createdAt: DateTime(2026, 1, 1));
    await tester.pumpWidget(buildFxTestHost(home: Scaffold(
      body: HabitEditorDialog(habit: habit),
    )));
    await tester.pumpAndSettle();
    final body = find.byKey(const ValueKey('habit-editor-body'));
    final scrollable = find.descendant(of: body, matching: find.byType(Scrollable)).first;
    final position = tester.state<ScrollableState>(scrollable).position;
    expect(position.maxScrollExtent, lessThanOrEqualTo(1));
    final more = find.byKey(const ValueKey('habit-editor-settings-more'));
    expect(tester.getRect(more).bottom, lessThanOrEqualTo(tester.getRect(body).bottom + 1));
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('X05 V4 小时窗口隐藏无效起算时间且恢复原值', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final habit = Habit(id: 512, userId: 1, name: '喝水', recordType: 'check',
      scheduleRule: const {'kind': 'interval', 'unit': 'hour', 'every': 2,
        'anchor_date': '2026-01-01', 'anchor_time': '07:15',
        'hour_mode': 'window', 'window_start': '08:00', 'window_end': '22:00'},
      createdAt: DateTime(2026, 1, 1));
    await tester.pumpWidget(buildFxTestHost(home: Scaffold(
      body: HabitEditorDialog(habit: habit),
    )));
    await tester.pumpAndSettle();
    final anchor = find.byKey(const ValueKey('habit-editor-anchor-time'));
    expect(anchor, findsNothing);
    final hourMode = tester.widgetList<FxSegmented>(find.byType(FxSegmented))
      .firstWhere((item) => item.labels.contains('连续跨日'));
    hourMode.onChanged(0);
    await tester.pumpAndSettle();
    expect(anchor, findsOneWidget);
    expect(find.descendant(of: anchor, matching: find.text('07:15')), findsOneWidget);
    await disposeFxTestHost(tester);
  });

  testWidgets('P1-8 切到周期目标再返回固定间隔保留原按计划提醒草稿', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1100, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildFxTestHost(
      home: const Scaffold(body: HabitEditorDialog()),
    ));
    await tester.pumpAndSettle();

    FxSegmented segment(String label) => tester
        .widgetList<FxSegmented>(
          find.byType(FxSegmented),
        )
        .firstWhere((item) => item.labels.contains(label));

    segment('按计划').onChanged(1);
    await tester.pump();
    expect(segment('按计划').selectedIndex, 1);

    segment('周期目标').onChanged(2);
    await tester.pump();
    // A goal has no fixed planned instant. Do not persist an invalid mode.
    final goalReminder = segment('每天定时');
    expect(goalReminder.labels, ['不提醒', '每天定时']);
    expect(goalReminder.selectedIndex, 1);

    segment('周期目标').onChanged(0);
    await tester.pump();
    // Returning to the original mode restores the user's unsaved choice.
    expect(segment('按计划').selectedIndex, 1);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });
}
