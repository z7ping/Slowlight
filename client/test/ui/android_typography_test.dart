import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/services/theme_settings.dart';
import 'package:slowlight/ui/fx.dart';
import 'package:slowlight/utils/platform_font.dart';

import '../support/fx_test_host.dart';

void main() {
  test('Android 字号层级清晰且不提供缩小档', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    expect(AppTheme.textXs, greaterThanOrEqualTo(12));
    expect(AppTheme.textSm, greaterThan(AppTheme.textXs));
    expect(AppTheme.textMd, greaterThan(AppTheme.textSm));
    expect(
      ThemeSettings.fontScaleOptions.keys.every((scale) => scale >= 1),
      isTrue,
    );
  });

  test('Android 使用系统默认字体且不暴露桌面字体选项', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    expect(PlatformFont.systemFontFamily, isNull);
    expect(ThemeSettings.fontFamilyOptions, {'': '默认（跟随系统）'});
    expect(ThemeSettings().resolvedFontFamily, PlatformFont.defaultFontFamily);
  });

  test('语义排版 Token 保持 Android 可读层级与约定行高', () {
    expect(SlowlightTypography.captionSize, 12);
    expect(SlowlightTypography.secondarySize, 14);
    expect(SlowlightTypography.buttonSize, 15);
    expect(SlowlightTypography.bodySize, 16);
    expect(SlowlightTypography.cardTitleSize, 16);
    expect(SlowlightTypography.pageTitleSize, 20);
    expect(SlowlightTypography.heroSize, 24);

    expect(SlowlightTypography.captionLineHeight, 16);
    expect(SlowlightTypography.secondaryLineHeight, 20);
    expect(SlowlightTypography.buttonLineHeight, 20);
    expect(SlowlightTypography.bodyLineHeight, 24);
    expect(SlowlightTypography.cardTitleLineHeight, 24);
    expect(SlowlightTypography.pageTitleLineHeight, 28);
    expect(SlowlightTypography.heroLineHeight, 32);
  });

  test('桌面高密度字号与 Android 基线分离', () {
    expect(SlowlightTypography.desktopSecondarySize, 13);
    expect(SlowlightTypography.desktopFieldLabelSize, 12);
    expect(SlowlightTypography.desktopControlSize, 13);
    expect(SlowlightTypography.desktopChipSize, 12);
    expect(SlowlightTypography.desktopBodySize, 14);
    expect(SlowlightTypography.desktopCardTitleSize, 15);
    expect(SlowlightTypography.desktopSectionTitleSize, 16);
    expect(SlowlightTypography.desktopPageTitleSize, 16);
  });

  testWidgets('Windows 语义样式不会继承 Android 放大字号', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;

    late TextStyle secondary;
    late TextStyle body;
    late TextStyle cardTitle;
    await tester.pumpWidget(
      buildFxTestHost(
        home: Builder(
          builder: (context) {
            secondary = SlowlightTypography.secondary(context);
            body = SlowlightTypography.body(context);
            cardTitle = SlowlightTypography.cardTitle(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    expect(secondary.fontSize, SlowlightTypography.desktopSecondarySize);
    expect(body.fontSize, SlowlightTypography.desktopBodySize);
    expect(cardTitle.fontSize, SlowlightTypography.desktopCardTitleSize);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 语义样式保持可读字号', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;

    late TextStyle secondary;
    late TextStyle body;
    late TextStyle cardTitle;
    await tester.pumpWidget(
      buildFxTestHost(
        home: Builder(
          builder: (context) {
            secondary = SlowlightTypography.secondary(context);
            body = SlowlightTypography.body(context);
            cardTitle = SlowlightTypography.cardTitle(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    expect(secondary.fontSize, SlowlightTypography.secondarySize);
    expect(body.fontSize, SlowlightTypography.bodySize);
    expect(cardTitle.fontSize, SlowlightTypography.cardTitleSize);
    await disposeFxTestHost(tester);
  });

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    for (final scale in [1.0, 1.3, 2.0]) {
      testWidgets('Fx 公共语义字号 ${platform.name}/$scale', (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        final android = platform == TargetPlatform.android;
        await tester.pumpWidget(buildFxTestHost(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
            child: child ?? const SizedBox.shrink(),
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: [
                  const FxSectionHeader(title: '区块标题', trailing: '区块说明'),
                  const FxListTile(title: '业务名称', subtitle: '业务说明'),
                  const FxListTile(
                    title: Text('导航名称'),
                    density: FxListTileDensity.sidebar,
                    subtitle: Text('导航说明'),
                  ),
                  const FxMenuItem<String>(child: Text('菜单文字')),
                  FxSegmented(labels: const ['筛选项'], selectedIndex: 0,
                      onChanged: (_) {}),
                  const FxStatCell(value: '12', label: '统计说明'),
                  const FxEmptyState(icon: Icons.inbox, title: '空状态标题',
                      subtitle: '空状态说明'),
                ],
              ),
            ),
          ),
        ));
        await tester.pump();
        void expectSize(String label, double expected) {
          final finder = find.text(label);
          final text = tester.widget<Text>(finder);
          final context = tester.element(finder);
          final style = DefaultTextStyle.of(context).style.merge(text.style);
          expect(style.fontSize, expected, reason: label);
          expect(MediaQuery.textScalerOf(context).scale(style.fontSize!),
              closeTo(expected * scale, 0.01), reason: label);
        }
        expectSize('区块标题', android ? 18 : 16);
        expectSize('区块说明', 12);
        expectSize('业务名称', android ? 16 : 14);
        expectSize('业务说明', android ? 14 : 13);
        expectSize('导航名称', android ? 14 : 13);
        expectSize('导航说明', android ? 14 : 13);
        expectSize('菜单文字', android ? 14 : 13);
        expectSize('筛选项', android ? 14 : 13);
        expectSize('统计说明', android ? 14 : 13);
        expectSize('空状态标题', android ? 16 : 15);
        expectSize('空状态说明', android ? 14 : 13);
        expect(tester.takeException(), isNull);
        await disposeFxTestHost(tester);
      });
    }
  }

  test('按钮排版不覆盖按钮变体提供的前景色', () {
    expect(SlowlightTypography.button.color, isNull);
    expect(SlowlightTypography.button.fontSize, 15);
    expect(SlowlightTypography.button.height, closeTo(20 / 15, 0.0001));
  });
}
