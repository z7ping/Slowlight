import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slowlight/services/theme_settings.dart';
import 'package:slowlight/ui/fx.dart';
import 'package:slowlight/utils/platform_font.dart';

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('Windows uses system Microsoft YaHei UI and fallback in both themes', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    const fallback = ['Microsoft YaHei'];
    for (final theme in [AppTheme.lightTheme(), AppTheme.darkTheme()]) {
      for (final style in [theme.textTheme.bodyLarge, theme.textTheme.titleLarge,
          theme.textTheme.displayLarge, theme.textTheme.labelSmall,
          theme.appBarTheme.titleTextStyle]) {
        expect(style?.fontFamily, 'Microsoft YaHei UI');
        expect(style?.fontFamilyFallback, fallback);
      }
    }
    for (final theme in [shadLightTheme(), shadDarkTheme()]) {
      expect(theme.textTheme.p.fontFamily, 'Microsoft YaHei UI');
      expect(theme.textTheme.p.fontFamilyFallback, fallback);
    }
    final custom = AppTheme.lightTheme(fontFamily: 'Microsoft YaHei');
    expect(custom.textTheme.bodyLarge?.fontFamily, 'Microsoft YaHei');
    expect(custom.textTheme.bodyLarge?.fontFamilyFallback,
        ['Microsoft YaHei UI']);
  });

  test('Windows 旧 Segoe UI 偏好回归默认字体', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    SharedPreferences.setMockInitialValues({'theme_font_family': 'Segoe UI'});
    final settings = ThemeSettings();
    await settings.load();

    expect(ThemeSettings.fontFamilyOptions.containsKey('Segoe UI'), isFalse);
    expect(settings.fontFamily, isEmpty);
    expect(settings.resolvedFontFamily, 'Microsoft YaHei UI');
  });

  test('Android leaves font selection to the platform', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(PlatformFont.defaultFontFamily, isNull);
    expect(PlatformFont.fallbackFor(null), isEmpty);
    for (final theme in [AppTheme.lightTheme(), AppTheme.darkTheme()]) {
      expect(theme.textTheme.bodyLarge?.fontFamily, anyOf(isNull, 'Roboto'));
      expect(theme.textTheme.bodyLarge?.fontFamilyFallback, anyOf(isNull, isEmpty));
    }
    for (final theme in [shadLightTheme(), shadDarkTheme()]) {
      expect(theme.textTheme.p.fontFamily, isNull);
      expect(theme.textTheme.p.fontFamilyFallback, isEmpty);
    }
  });

  test('Windows Material 与 Shad Theme 使用桌面高密度字号', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;

    final material = AppTheme.lightTheme();
    final shad = shadLightTheme();

    expect(
      material.textTheme.titleLarge?.fontSize,
      SlowlightTypography.desktopPageTitleSize,
    );
    expect(
      material.textTheme.bodyLarge?.fontSize,
      SlowlightTypography.desktopBodySize,
    );
    expect(
      material.textTheme.labelLarge?.fontSize,
      SlowlightTypography.desktopButtonSize,
    );
    expect(
      shad.textTheme.p.fontSize,
      SlowlightTypography.desktopBodySize,
    );
    expect(
      shad.textTheme.small.fontSize,
      SlowlightTypography.desktopButtonSize,
    );
  });

  test('ShadInput 两套主题仅保留单层焦点描边', () {
    expect(
      shadLightTheme().inputTheme.decoration?.disableSecondaryBorder,
      isTrue,
    );
    expect(
      shadDarkTheme().inputTheme.decoration?.disableSecondaryBorder,
      isTrue,
    );
  });

  test('ShadSelect 与 ShadInput 共用边框及单层焦点视觉', () {
    for (final theme in [shadLightTheme(), shadDarkTheme()]) {
      final inputDecoration = theme.inputTheme.decoration;
      final selectDecoration = theme.selectTheme.decoration;
      expect(selectDecoration?.disableSecondaryBorder, isTrue);
      expect(selectDecoration?.border?.radius, inputDecoration?.border?.radius);
      expect(selectDecoration?.border?.top, inputDecoration?.border?.top);
      expect(selectDecoration?.focusedBorder?.radius,
          inputDecoration?.focusedBorder?.radius);
      expect(selectDecoration?.focusedBorder?.top,
          inputDecoration?.focusedBorder?.top);
    }
  });

  test('Android Material 与 Shad Theme 使用移动端可读字号', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;

    final material = AppTheme.lightTheme();
    final shad = shadLightTheme();

    expect(
      material.textTheme.titleLarge?.fontSize,
      SlowlightTypography.pageTitleSize,
    );
    expect(
      material.textTheme.bodyLarge?.fontSize,
      SlowlightTypography.bodySize,
    );
    expect(
      material.textTheme.labelLarge?.fontSize,
      SlowlightTypography.buttonSize,
    );
    expect(shad.textTheme.p.fontSize, SlowlightTypography.bodySize);
    expect(shad.textTheme.small.fontSize, SlowlightTypography.buttonSize);
  });
}
