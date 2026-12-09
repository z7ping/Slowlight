import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/ui/fx.dart';

import '../support/fx_test_host.dart';

void main() {
  testWidgets('FxTimePicker 中文界面使用时分秒标签', (tester) async {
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

    expect(find.text('时'), findsOneWidget);
    expect(find.text('分'), findsOneWidget);
    expect(find.text('秒'), findsOneWidget);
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

}
