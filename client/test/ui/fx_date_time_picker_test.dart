import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/ui/fx.dart';

import '../support/fx_test_host.dart';

void main() {
  testWidgets('FxTimePicker 中文界面仅使用时分标签', (tester) async {
    await tester.pumpWidget(
      buildFxTestHost(
        home: Builder(
          builder: (context) => Scaffold(
            body: FxButton(
              label: '选择时间',
              onPressed: () => unawaited(showFxTimePicker(
                context: context,
                initialTime: const TimeOfDay(hour: 9, minute: 30),
              )),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('选择时间'));
    await tester.pumpAndSettle();

    expect(find.text('小时'), findsOneWidget);
    expect(find.text('分钟'), findsOneWidget);
    expect(find.text('秒'), findsNothing);
    expect(find.text('Hours'), findsNothing);
    expect(find.text('Minutes'), findsNothing);
    expect(find.text('Seconds'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await disposeFxTestHost(tester);
  });

  testWidgets('UI-32 Windows 时间选择说明默认隐藏且可打开关闭', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    await tester.pumpWidget(buildFxTestHost(
      home: Builder(
        builder: (context) => Scaffold(
          body: FxButton(
            label: '打开时间选择',
            onPressed: () => unawaited(showFxTimePicker(
              context: context,
              initialTime: const TimeOfDay(hour: 9, minute: 30),
            )),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('打开时间选择'));
    await tester.pumpAndSettle();

    final dialog = fxDialogSurface(tester);
    expect(dialog.titleTextAlign, TextAlign.start);
    expect(find.text('点击数字可直接输入'), findsNothing);
    final help = find.byKey(const ValueKey('fx.time.input.help'));
    await tester.tap(help);
    await tester.pumpAndSettle();
    expect(find.text('点击数字可直接输入'), findsOneWidget);
    Navigator.of(tester.element(find.text('点击数字可直接输入'))).pop();
    await tester.pumpAndSettle();
    expect(find.text('点击数字可直接输入'), findsNothing);
    expect(find.byKey(const ValueKey('fx.dialog.footer')), findsOneWidget);
    expect(find.byKey(const ValueKey('fx.dialog.close')), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 补记日期仅允许范围内日期，且使用统一 Sheet', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final today = DateUtils.dateOnly(DateTime.now());
    final last = today.subtract(const Duration(days: 1));
    final first = today.subtract(const Duration(days: 2));
    DateTime? selected;
    await tester.pumpWidget(buildFxTestHost(
      home: Builder(
        builder: (context) => Scaffold(
          body: FxButton(
            label: '打开补记日期',
            onPressed: () {
              unawaited(showFxDatePicker(
                context: context,
                initialDate: last,
                firstDate: first,
                lastDate: last,
                title: '选择补卡日期',
              ).then((value) => selected = value));
            },
          ),
        ),
      ),
    ));

    await tester.tap(find.text('打开补记日期'));
    await tester.pumpAndSettle();
    expect(find.text('选择补卡日期'), findsOneWidget);
    expect(find.byKey(const ValueKey('fx.sheet.body.scroll')), findsOneWidget);
    expect(find.byKey(const ValueKey('fx.sheet.footer')), findsOneWidget);
    expect(find.textContaining('可选日期：'), findsOneWidget);
    expect(find.text('昨天'), findsOneWidget);
    expect(find.text('今天'), findsNothing);

    String key(DateTime date) =>
        'fx.date.day.${date.year}-${date.month}-${date.day}';
    // 不可选日期没有交互，也不会修改初始选中日。
    if (first.day > 1) {
      final before = first.subtract(const Duration(days: 1));
      await tester.tap(find.byKey(ValueKey(key(before))));
      await tester.pumpAndSettle();
    }
    final yesterdayButton = find.text('昨天');
    await tester.ensureVisible(yesterdayButton);
    await tester.tap(yesterdayButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(selected, last);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Windows 日期月历固定六周，取消不提交草稿', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    DateTime? result;
    final initial = DateTime(2026, 2, 1);
    await tester.pumpWidget(buildFxTestHost(
      home: Builder(builder: (context) => Scaffold(
        body: FxButton(label: '打开日期', onPressed: () async {
          result = await showFxDatePicker(
            context: context,
            initialDate: initial,
            firstDate: DateTime(2025),
            lastDate: DateTime(2027, 12, 31),
          );
        }),
      )),
    ));
    await tester.tap(find.text('打开日期'));
    await tester.pumpAndSettle();
    final feb = tester.getSize(find.byKey(const ValueKey('fx.date.month.2026-2')));
    await tester.tap(find.byKey(const ValueKey('fx.date.next')));
    await tester.pumpAndSettle();
    final march = tester.getSize(find.byKey(const ValueKey('fx.date.month.2026-3')));
    expect(march.height, feb.height);
    await tester.tap(find.byKey(const ValueKey('fx.date.day.2026-3-12')));
    await tester.pumpAndSettle();
    expect(find.text('2026-03-12'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 320dp 日期整格保留44dp命中', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(320, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildFxTestHost(
      home: Builder(builder: (context) => Scaffold(
        body: FxButton(label: '打开日期', onPressed: () async {
          await showFxDatePicker(
            context: context,
            initialDate: DateTime(2026, 12, 9),
          );
        }),
      )),
    ));
    await tester.tap(find.text('打开日期'));
    await tester.pumpAndSettle();
    final cell = find.byKey(const ValueKey('fx.date.day.2026-12-9'));
    expect(tester.getSize(cell).width, greaterThanOrEqualTo(44));
    expect(tester.getSize(cell).height, greaterThanOrEqualTo(44));
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });


  testWidgets('时间非法值禁止确定，分钟快捷项及步进正确回填', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    TimeOfDay? result;
    await tester.pumpWidget(buildFxTestHost(
      home: Builder(builder: (context) => Scaffold(
        body: FxButton(label: '打开时分', onPressed: () async {
          result = await showFxTimePicker(context: context,
            initialTime: const TimeOfDay(hour: 23, minute: 59));
        }),
      )),
    ));
    await tester.tap(find.text('打开时分'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('fx.time.hour.up')));
    await tester.pumpAndSettle();
    expect(find.text('00:59'), findsOneWidget);
    final minute = find.descendant(
      of: find.byKey(const ValueKey('fx.time.minute.input')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(minute, '60');
    await tester.pumpAndSettle();
    final confirm = find.widgetWithText(FxButton, '确定');
    expect(tester.widget<FxButton>(confirm).onPressed, isNull);
    await tester.enterText(minute, '');
    await tester.pumpAndSettle();
    expect(tester.widget<FxButton>(confirm).onPressed, isNull);
    await tester.tap(find.byKey(const ValueKey('fx.time.minute.15')));
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(result, const TimeOfDay(hour: 0, minute: 15));
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 时分使用 Sheet 且取消不提交', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    TimeOfDay? result;
    await tester.pumpWidget(buildFxTestHost(
      home: Builder(builder: (context) => Scaffold(
        body: FxButton(label: '打开时分', onPressed: () async {
          result = await showFxTimePicker(context: context,
            initialTime: const TimeOfDay(hour: 9, minute: 30));
        }),
      )),
    ));
    await tester.tap(find.text('打开时分'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('fx.sheet.footer')), findsOneWidget);
    final shortcut = find.byKey(const ValueKey('fx.time.minute.45'));
    await tester.ensureVisible(shortcut);
    await tester.tap(shortcut);
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('组合选择器同时选择日期与时分，一次确定', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    DateTime? result;
    await tester.pumpWidget(buildFxTestHost(
      home: Builder(builder: (context) => Scaffold(
        body: FxButton(label: '打开组合', onPressed: () async {
          result = await showFxDateTimePicker(context: context,
            initialDateTime: DateTime(2026, 2, 1, 9, 30),
            firstDate: DateTime(2026), lastDate: DateTime(2026, 12, 31));
        }),
      )),
    ));
    await tester.tap(find.text('打开组合'));
    await tester.pumpAndSettle();
    expect(find.text('选择日期与时间'), findsOneWidget);
    expect(find.byKey(const ValueKey('fx.time.hour.input')), findsOneWidget);
    final day = find.byKey(const ValueKey('fx.date.day.2026-2-12'));
    await tester.ensureVisible(day);
    await tester.tap(day);
    await tester.pumpAndSettle();
    final shortcut = find.byKey(const ValueKey('fx.time.minute.45'));
    await tester.ensureVisible(shortcut);
    await tester.tap(shortcut);
    await tester.pumpAndSettle();
    expect(find.text('2026-02-12 09:45'), findsOneWidget);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(result, DateTime(2026, 2, 12, 9, 45));
    expect(find.text('选择日期与时间'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });


  testWidgets('Windows 范围双月历支持反向跨月并限制包含首尾天数', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    DateTimeRange? result;
    await tester.pumpWidget(buildFxTestHost(
      home: Builder(builder: (context) => Scaffold(
        body: FxButton(label: '打开范围', onPressed: () async {
          result = await showFxDateRangePicker(
            context: context,
            initialStart: DateTime(2026, 12, 9),
            initialEnd: DateTime(2026, 12, 9),
            firstDate: DateTime(2026), lastDate: DateTime(2027, 12, 31),
            maxDays: 4,
          );
        }),
      )),
    ));
    await tester.tap(find.text('打开范围'));
    await tester.pumpAndSettle();
    Future<void> pick(String date) async {
      final day = find.byKey(ValueKey('fx.date.day.$date'));
      await tester.ensureVisible(day);
      await tester.tap(day);
      await tester.pumpAndSettle();
    }
    final confirm = find.widgetWithText(FxButton, '确定');
    await pick('2027-1-10');
    await pick('2026-12-30');
    expect(tester.widget<FxButton>(confirm).onPressed, isNull);
    await pick('2027-1-2');
    await pick('2026-12-30');
    expect(find.text('共 4 天'), findsOneWidget);
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(result?.start, DateTime(2026, 12, 30));
    expect(result?.end, DateTime(2027, 1, 2));
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 范围选择器单月历，取消不回填', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(320, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    DateTimeRange? result;
    await tester.pumpWidget(buildFxTestHost(
      home: Builder(builder: (context) => Scaffold(
        body: FxButton(label: '打开范围', onPressed: () async {
          result = await showFxDateRangePicker(
            context: context,
            initialStart: DateTime(2026, 12, 9),
            initialEnd: DateTime(2026, 12, 11),
            firstDate: DateTime(2026), lastDate: DateTime(2027, 12, 31),
          );
        }),
      )),
    ));
    await tester.tap(find.text('打开范围'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('fx.sheet.footer')), findsOneWidget);
    expect(find.byKey(const ValueKey('fx.date.day.2027-1-2')), findsNothing);
    final day = find.byKey(const ValueKey('fx.date.day.2026-12-12'));
    await tester.ensureVisible(day);
    await tester.tap(day);
    await tester.pumpAndSettle();
    expect(find.text('共 1 天'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

}
