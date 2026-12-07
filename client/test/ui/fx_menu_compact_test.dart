import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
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

  testWidgets('FxMenuItem 使用统一 Lucide 图标尺寸与图文间距', (tester) async {
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: FxMenu<int>(
          itemBuilder: (_) => const [
            FxMenuItem<int>(
              value: 0,
              icon: LucideIcons.pencil,
              child: Text('编辑'),
            ),
          ],
          child: const SizedBox(
            width: 44, height: 44, child: Icon(LucideIcons.menu),
          ),
        ),
      ),
    ));
    await tester.tap(find.byIcon(LucideIcons.menu));
    await tester.pumpAndSettle();

    final icon = tester.widget<Icon>(find.byIcon(LucideIcons.pencil));
    expect(icon.size, SlowlightIconSize.sm);
    expect(
      tester.getLeft(find.text('编辑')),
      greaterThan(tester.getRight(find.byIcon(LucideIcons.pencil))),
    );
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });
}
