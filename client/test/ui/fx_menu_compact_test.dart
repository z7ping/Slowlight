import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:slowlight/ui/fx.dart';

import '../support/fx_test_host.dart';

void main() {
  testWidgets('Android FxMenu 统一右侧选中勾、紧凑行与单选自动关闭',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    int? selected;
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topRight,
          child: FxMenu<int>(
            initialValue: 0,
            constraints: const BoxConstraints(minWidth: 190, maxWidth: 190),
            onSelected: (value) => selected = value,
            itemBuilder: (_) => const [
              FxMenuItem<int>(
                value: 0,
                child: Row(children: [
                  Expanded(child: Text('全部')),
                  Icon(LucideIcons.check, size: 17),
                ]),
              ),
              FxMenuItem<int>(value: 1, child: Text('今日未记录')),
              FxMenuItem<int>(value: 2, child: Text('今日有记录')),
            ],
            child: const SizedBox(
              width: 44, height: 44, child: Icon(LucideIcons.listFilter),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.byIcon(LucideIcons.listFilter));
    await tester.pumpAndSettle();

    final first = find.text('全部');
    final second = find.text('今日未记录');
    final third = find.text('今日有记录');
    expect(first, findsOneWidget);
    expect(second, findsOneWidget);
    expect(third, findsOneWidget);
    // ShadPopover defaults inherited text alignment to center. FxMenu
    // must restore start alignment for both selected and ordinary rows.
    for (final option in [first, second, third]) {
      expect(
        DefaultTextStyle.of(tester.element(option)).textAlign,
        TextAlign.start,
      );
    }
    expect(
      (tester.getTopLeft(second).dx - tester.getTopLeft(third).dx).abs(),
      lessThan(2),
    );
    final rows = find.byType(FxMenuItem<int>);
    expect(rows, findsNWidgets(3));
    for (var index = 0; index < 3; index++) {
      final row = find.ancestor(of: rows.at(index), matching: find.byType(FxInkWell)).first;
      expect(tester.getSize(row).height, greaterThanOrEqualTo(44));
    }
    expect(tester.getTopLeft(first).dx,
        lessThan(tester.getTopLeft(find.byIcon(LucideIcons.check)).dx));

    await tester.tap(second);
    await tester.pumpAndSettle();
    expect(selected, 1);
    expect(find.text('今日未记录'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Windows FxMenu 方向键选择、取消回执与触发器焦点恢复',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    var opened = 0;
    var canceled = 0;
    int? selected;
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: Center(
        child: FxMenu<int>(
          initialValue: 1,
          onOpened: () => opened++,
          onCanceled: () => canceled++,
          onSelected: (value) => selected = value,
          itemBuilder: (_) => const [
            FxMenuItem<int>(value: 1, child: Text('第一项')),
            FxMenuItem<int>(value: 2, enabled: false, child: Text('禁用项')),
            FxMenuItem<int>(value: 3, child: Text('第三项')),
          ],
          child: const Text('打开菜单'),
        ),
      )),
    ));
    final trigger = find.text('打开菜单');
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    final surface = find.byKey(const ValueKey('fx.menu.surface'));
    expect(surface, findsOneWidget);
    expect(ModalRoute.of(tester.element(surface)), isA<PopupRoute>());
    expect(opened, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(selected, 3);
    expect(canceled, 0);
    expect(surface, findsNothing);
    final ink = find.ancestor(of: trigger, matching: find.byType(FxInkWell)).first;
    expect(tester.widget<FxInkWell>(ink).focusNode?.hasFocus, isTrue);

    await tester.tap(trigger);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
    expect(opened, 2);
    expect(canceled, 1);
    expect(tester.widget<FxInkWell>(ink).focusNode?.hasFocus, isTrue);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 多选完成不是取消，系统返回仅关闭顶层菜单',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var canceled = 0;
    var selected = false;
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: Builder(
        builder: (context) => FxButton(
          label: '打开父弹窗',
          onPressed: () async {
            await FxDialog.show<void>(
              context: context,
              title: '父编辑器',
              child: FxMenu<int>(
                onCanceled: () => canceled++,
                contentBuilder: (context, done) => StatefulBuilder(
                  builder: (context, update) => Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FxButton(
                        label: selected ? '已选标签' : '选择标签',
                        onPressed: () => update(() => selected = !selected),
                      ),
                      FxButton(label: '完成', onPressed: done),
                    ],
                  ),
                ),
                child: const Text('打开标签'),
              ),
            );
          },
        ),
      )),
    ));
    await tester.tap(find.text('打开父弹窗'));
    await tester.pumpAndSettle();
    final trigger = find.text('打开标签');
    final surface = find.byKey(const ValueKey('fx.menu.surface'));
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    await tester.tap(find.text('选择标签'));
    await tester.pumpAndSettle();
    expect(surface, findsOneWidget);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(selected, isTrue);
    expect(canceled, 0);
    expect(surface, findsNothing);
    expect(find.text('父编辑器'), findsOneWidget);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
    expect(canceled, 1);
    expect(selected, isTrue);
    expect(find.text('父编辑器'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('FxMenu 锚点卸载后只清除该菜单，不误退页面', (tester) async {
    StateSetter? updateHost;
    var showAnchor = true;
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: StatefulBuilder(
        builder: (context, update) {
          updateHost = update;
          return Column(children: [
            const Text('保留背景页面'),
            if (showAnchor)
              FxMenu<int>(
                itemBuilder: (_) => const [
                  FxMenuItem<int>(value: 1, child: Text('菜单选项')),
                ],
                child: const Text('可移除锚点'),
              ),
          ]);
        },
      )),
    ));
    await tester.tap(find.text('可移除锚点'));
    await tester.pumpAndSettle();
    final surface = find.byKey(const ValueKey('fx.menu.surface'));
    expect(surface, findsOneWidget);
    updateHost!(() => showAnchor = false);
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
    expect(find.text('保留背景页面'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });
}
