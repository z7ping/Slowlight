import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/ui/fx.dart';

import '../support/fx_test_host.dart';

void main() {
  testWidgets('UI-32 Android 紧凑帮助折叠项保留 44dp 点击区', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await tester.pumpWidget(buildFxTestHost(
      home: const Scaffold(body: FxExpansionTile(
        title: Text('配置帮助'), dense: true, tilePadding: EdgeInsets.zero,
        children: [Text('配置规则')],
      )),
    ));
    expect(find.text('配置规则'), findsNothing);
    final target = find.descendant(
      of: find.byType(FxExpansionTile), matching: find.byType(FxInkWell),
    );
    final rect = tester.getRect(target);
    expect(rect.height, greaterThanOrEqualTo(44));
    await tester.tapAt(Offset(rect.center.dx, rect.bottom - 2));
    await tester.pumpAndSettle();
    expect(find.text('配置规则'), findsOneWidget);
    await tester.tap(find.text('配置帮助'));
    await tester.pumpAndSettle();
    expect(find.text('配置规则'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets('UI-32 $platform 按需帮助默认关闭、可访问、可开启并返回',
        (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      final semantics = tester.ensureSemantics();
      addTearDown(semantics.dispose);
      await tester.pumpWidget(buildFxTestHost(
        home: Scaffold(
          body: Center(
            child: Builder(builder: (context) => FxIconButton(
              icon: Icons.info_outline,
              tooltip: '记录帮助',
              onPressed: () async {
                await FxDialog.show<void>(
                  context: context,
                  title: '记录规则',
                  showCloseButton:
                      platform == TargetPlatform.android ? false : true,
                  child: FxButton(
                    label: '关闭帮助',
                    onPressed: () =>
                        Navigator.of(context, rootNavigator: true).pop(),
                  ),
                );
              },
            )),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('记录规则'), findsNothing);
      expect(find.bySemanticsLabel('记录帮助'), findsOneWidget);
      final surface = fxIconButtonSurfaceFinder();
      if (platform == TargetPlatform.android) {
        final rect = tester.getRect(surface);
        expect(rect.width, greaterThanOrEqualTo(44));
        expect(rect.height, greaterThanOrEqualTo(44));
        await tester.tapAt(Offset(rect.center.dx, rect.bottom - 2));
      } else {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      }
      await tester.pumpAndSettle();
      expect(find.text('记录规则'), findsOneWidget);
      await tester.tap(find.text('关闭帮助'));
      await tester.pumpAndSettle();
      expect(find.text('记录规则'), findsNothing);
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    for (final variant in FxIconButtonVariant.values) {
      testWidgets('FxIconButton $platform / $variant 使用对应平台的真实按钮尺寸',
          (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        var taps = 0;
        await tester.pumpWidget(buildFxTestHost(
          home: Scaffold(
            body: Center(
              child: FxIconButton(
                icon: Icons.close,
                variant: variant,
                onPressed: () => taps++,
              ),
            ),
          ),
        ));
        await tester.pump();

        final surface = fxIconButtonSurfaceFinder();
        expect(surface, findsOneWidget);
        final button = fxIconButtonSurface(tester);
        if (platform == TargetPlatform.android) {
          expect(button.width, 44);
          expect(button.height, 44);
          final rect = tester.getRect(surface);
          expect(rect.width, greaterThanOrEqualTo(44));
          expect(rect.height, greaterThanOrEqualTo(44));
          await tester.tapAt(Offset(rect.center.dx, rect.bottom - 2));
        } else {
          // Windows 仍使用原有 28dp 内容尺寸，不反向扩大桌面控件。
          expect(button.width, 28);
          expect(button.height, 28);
          await tester.tap(surface);
        }
        await tester.pump();
        expect(taps, 1);
        expect(tester.takeException(), isNull);
        await disposeFxTestHost(tester);
      });
    }
  }

  for (final destructive in [false, true]) {
    for (final confirm in [false, true]) {
      testWidgets('Android 统一确认弹窗 destructive=$destructive confirm=$confirm',
          (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        Future<bool?>? result;
        await tester.pumpWidget(buildFxTestHost(
          home: Scaffold(
            body: Builder(
              builder: (context) => FxButton(
                label: '打开确认',
                onPressed: () {
                  result = FxDialog.confirm(
                    context: context,
                    title: '确认操作',
                    content: '这是一项需要确认的操作。',
                    destructive: destructive,
                    confirmText: '确定',
                    cancelText: '取消',
                  );
                },
              ),
            ),
          ),
        ));
        await tester.tap(find.text('打开确认'));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('fx.dialog.close')), findsNothing);
        final buttons = find.descendant(
          of: fxDialogSurfaceFinder(),
          matching: find.byType(FxButton),
        );
        expect(buttons, findsNWidgets(2));
        for (final button in tester.widgetList<FxButton>(buttons)) {
          expect(
            button.variant,
            button.label == '取消'
                ? FxButtonVariant.outline
                : destructive
                    ? FxButtonVariant.destructive
                    : FxButtonVariant.primary,
          );
        }
        final shadButtons = find.descendant(
          of: fxDialogSurfaceFinder(),
          matching: fxButtonSurfaceFinder(),
        );
        expect(shadButtons, findsNWidgets(2));
        for (final button in shadButtons.evaluate()) {
          final rect = tester.getRect(find.byElementPredicate(
            (element) => identical(element, button),
          ));
          expect(rect.height, greaterThanOrEqualTo(44));
        }

        await tester.tap(find.text(confirm ? '确定' : '取消'));
        await tester.pumpAndSettle();
        expect(await result, confirm);
        expect(tester.takeException(), isNull);
        await disposeFxTestHost(tester);
      });
    }
  }
}
