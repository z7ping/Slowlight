import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/ui/fx.dart';
import 'package:slowlight/ui/layout_tokens.dart';
import 'package:slowlight/ui/theme_manager.dart';

import '../support/fx_test_host.dart';

void main() {
  test('语义圆角区分 Sheet 与胶囊标签', () {
    expect(SlowlightRadius.sheet, 18);
    expect(SlowlightRadius.pill, greaterThan(100));
    expect(SlowlightRadius.lg, 12);
  });

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    for (final dark in [false, true]) {
      testWidgets('${platform.name} ${dark ? '暗色' : '亮色'} 视觉几何约束',
          (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        await tester.pumpWidget(buildFxTestHost(
          theme: dark ? ThemeManager.darkTheme : ThemeManager.lightTheme,
          shadTheme: dark ? ThemeManager.shadDark : ThemeManager.shadLight,
          home: Scaffold(
            body: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const FxChip(
                  label: '紧凑状态',
                  variant: FxChipVariant.secondary,
                  borderRadius: SlowlightRadius.pill,
                  padding: EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                ),
                const FxChip(
                  label: '标准状态',
                  variant: FxChipVariant.secondary,
                  padding: EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                ),
                const FxSegmented(
                  labels: ['今天', '回顾'],
                  selectedIndex: 0,
                  onChanged: _ignoreSelection,
                ),
                const FxCard(child: Text('标准卡片')),
                const FxCard(
                  padding: EdgeInsets.all(14),
                  child: Text('紧凑卡片'),
                ),
              ],
            ),
          ),
        ));
        await tester.pump();

        final chips = tester.widgetList<FxChip>(find.byType(FxChip)).toList();
        expect(chips, hasLength(2));
        expect(chips[0].padding, const EdgeInsets.symmetric(horizontal: 9, vertical: 3));
        expect(chips[0].borderRadius, SlowlightRadius.pill);
        expect(chips[1].padding, const EdgeInsets.symmetric(horizontal: 9, vertical: 4));
        final segment = find.byType(FxSegmented);
        final segmentHeight = tester.getSize(segment).height;
        final minimum = platform == TargetPlatform.android ? 48.0 : 36.0;
        expect(segmentHeight, greaterThanOrEqualTo(minimum));
        expect(tester.takeException(), isNull);
        await disposeFxTestHost(tester);
      });
    }
  }
  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    for (final dark in [false, true]) {
      for (final scale in [1.0, 1.3, 2.0]) {
        testWidgets('separator geometry ${platform.name} dark=$dark scale=$scale',
            (tester) async {
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          const compact = ValueKey('separator.compact');
          const normal = ValueKey('separator.normal');
          const structural = ValueKey('separator.structural');
          const constrained = ValueKey('separator.constrained');
          const vertical = ValueKey('separator.vertical');
          final theme = dark ? ThemeManager.darkTheme : ThemeManager.lightTheme;
          await tester.pumpWidget(buildFxTestHost(
            theme: theme,
            shadTheme: dark ? ThemeManager.shadDark : ThemeManager.shadLight,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(scale),
              ),
              child: child!,
            ),
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 320,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('分组上方文字', key: ValueKey('separator.before')),
                      const FxSeparator.horizontal(key: compact),
                      const Text('分组下方文字', key: ValueKey('separator.after')),
                      const FxSeparator.horizontal(
                        key: normal, height: 1 + 2 * SlowlightSpacing.md,
                      ),
                      const FxSeparator.horizontal(key: structural, height: 1),
                      const FxSeparator.horizontal(
                        key: constrained, height: 1,
                        margin: EdgeInsets.symmetric(vertical: SlowlightSpacing.xs),
                      ),
                      SizedBox(
                        height: 32,
                        child: Row(
                          children: const [
                            Text('A'),
                            FxSeparator.vertical(
                              key: vertical, width: 1,
                              margin: EdgeInsets.symmetric(horizontal: SlowlightSpacing.xs),
                            ),
                            Text('B'),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ));
          await tester.pump();
          Rect line(Key key, {bool isVertical = false}) {
            final finder = find.descendant(
              of: find.byKey(key),
              matching: find.byWidgetPredicate((widget) {
                if (widget is! DecoratedBox) return false;
                final decoration = widget.decoration;
                if (decoration is! BoxDecoration || decoration.border is! Border) {
                  return false;
                }
                final border = decoration.border! as Border;
                final side = isVertical ? border.left : border.bottom;
                return side.width == 1 &&
                    side.color == theme.colorScheme.outlineVariant;
              }),
            );
            expect(finder, findsOneWidget);
            return tester.getRect(finder);
          }

          final compactLine = line(compact);
          expect(compactLine.height, 1);
          expect(tester.getSize(find.byKey(compact)).height, 9);
          expect(compactLine.top -
              tester.getRect(find.byKey(const ValueKey('separator.before'))).bottom,
              greaterThanOrEqualTo(SlowlightSpacing.xs));
          expect(tester.getRect(find.byKey(const ValueKey('separator.after'))).top -
              compactLine.bottom, greaterThanOrEqualTo(SlowlightSpacing.xs));
          final normalBox = tester.getRect(find.byKey(normal));
          final normalLine = line(normal);
          expect(normalLine.top - normalBox.top, SlowlightSpacing.md);
          expect(normalBox.bottom - normalLine.bottom, SlowlightSpacing.md);
          expect(tester.getSize(find.byKey(structural)).height, 1);
          expect(line(structural).height, 1);
          expect(tester.getSize(find.byKey(constrained)).height, 9);
          expect(line(constrained).height, 1);
          expect(tester.getSize(find.byKey(vertical)).width, 9);
          expect(line(vertical, isVertical: true).width, 1);
          expect(tester.takeException(), isNull);
          await disposeFxTestHost(tester);
        });
      }
    }
  }

  for (final reducedMotion in [false, true]) {
    testWidgets('modal action text has no fallback underline, reducedMotion=$reducedMotion',
        (tester) async {
      await tester.pumpWidget(buildFxTestHost(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reducedMotion),
          child: child!,
        ),
        home: Scaffold(body: Builder(builder: (context) => Column(children: [
          FxButton(label: '打开 Dialog', onPressed: () async {
            await FxDialog.show<void>(
              context: context, title: '标题',
              child: const Text('正文'),
              footerBuilder: (_) => const Text('操作区普通文字',
                key: ValueKey('dialog.plain')),
            );
          }),
          FxButton(label: '打开 Sheet', onPressed: () async {
            await FxSheet.show<void>(
              context: context,
              builder: (_) => const Text('正文', style: TextStyle(
                decoration: TextDecoration.lineThrough)),
              actions: const [Text('操作区普通文字',
                key: ValueKey('sheet.plain'))],
            );
          }),
        ]))),
      ));
      TextDecoration? decoration(Key key) => tester.widget<RichText>(
        find.descendant(of: find.byKey(key), matching: find.byType(RichText)),
      ).text.style?.decoration;
      await tester.tap(find.text('打开 Dialog'));
      await tester.pumpAndSettle();
      expect(decoration(const ValueKey('dialog.plain')), TextDecoration.none);
      Navigator.of(tester.element(find.byKey(const ValueKey('dialog.plain')))).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开 Sheet'));
      await tester.pumpAndSettle();
      expect(decoration(const ValueKey('sheet.plain')), TextDecoration.none);
      expect(tester.widget<RichText>(
        find.descendant(of: find.text('正文'), matching: find.byType(RichText)),
      ).text.style?.decoration, TextDecoration.lineThrough);
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });
  }

}

void _ignoreSelection(int _) {}
