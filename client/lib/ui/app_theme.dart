import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import 'color_tokens.dart';
import 'layout_tokens.dart';
import 'typography_tokens.dart';
import '../utils/platform_font.dart';

/// Slowlight 统一主题 — Zinc 中性表面 + 可切换品牌强调色。
/// 高保真原型中 palette 只改变 primary / accent，不改变页面基础表面。
class ThemePalette {
  final String name;
  final String label;
  final String icon;
  final Color primary;
  final Color primaryDark;
  final Color primaryLight;
  final Color bg;
  final Color bgCard;
  final Color textPrimary;
  final Color textSecondary;
  final Color border;
  final Color divider;
  final Color accent;
  final Color primaryBtnBg;
  final Color primaryBtnFg;
  final Color darkBg;
  final Color darkCard;
  final Color darkBorder;
  final Color darkDivider;
  final Color darkPrimaryBtnBg;
  final Color darkPrimaryBtnFg;

  const ThemePalette({
    required this.name,
    required this.label,
    required this.icon,
    required this.primary,
    required this.primaryDark,
    required this.primaryLight,
    required this.bg,
    required this.bgCard,
    required this.textPrimary,
    required this.textSecondary,
    required this.border,
    required this.divider,
    required this.accent,
    required this.primaryBtnBg,
    required this.primaryBtnFg,
    required this.darkBg,
    required this.darkCard,
    required this.darkBorder,
    required this.darkDivider,
    required this.darkPrimaryBtnBg,
    required this.darkPrimaryBtnFg,
  });
}

const _surfaceBg = Color(0xFFFAF9F7);
const _surfaceCard = Color(0xFFFFFFFF);
const _surfaceSelected = Color(0xFFECE9E2);
const _surfaceText = Color(0xFF141416);
const _surfaceText2 = Color(0xFF3B3B40);
const _surfacePlaceholder = Color(0xFF57575F);
const _darkText = Color(0xFFF4F4F5);
const _darkText2 = Color(0xFFD4D4D8);
const _darkPlaceholder = Color(0xFF9595A0);
const _surfaceBorder = Color(0xFFE7E5E0);
const _surfaceDivider = Color(0xFFF1EFEA);
const _darkBg = Color(0xFF0C0C0E);
const _darkCard = Color(0xFF141417);
const _darkSelected = Color(0xFF23232A);
const _darkBorder = Color(0xFF26262C);
const _darkDivider = Color(0xFF1E1E24);

const _palettes = <String, ThemePalette>{
  'zinc': ThemePalette(
    name: 'zinc',
    label: '锌灰',
    icon: '⚪',
    primary: Color(0xFF18181B),
    primaryDark: Color(0xFF27272A),
    primaryLight: Color(0xFFF5F3EF),
    bg: _surfaceBg,
    bgCard: _surfaceCard,
    textPrimary: _surfaceText,
    textSecondary: _surfaceText2,
    border: _surfaceBorder,
    divider: _surfaceDivider,
    accent: SlowlightSemanticColor.amberLight,
    primaryBtnBg: Color(0xFF18181B),
    primaryBtnFg: Color(0xFFFAF9F7),
    darkBg: _darkBg,
    darkCard: _darkCard,
    darkBorder: _darkBorder,
    darkDivider: _darkDivider,
    darkPrimaryBtnBg: Color(0xFFF4F4F5),
    darkPrimaryBtnFg: Color(0xFF121215),
  ),
  'slate': ThemePalette(
    name: 'slate',
    label: '石板灰',
    icon: '🔵',
    primary: Color(0xFF0F172A),
    primaryDark: Color(0xFF1E293B),
    primaryLight: Color(0xFFF1F5F9),
    bg: _surfaceBg,
    bgCard: _surfaceCard,
    textPrimary: _surfaceText,
    textSecondary: _surfaceText2,
    border: _surfaceBorder,
    divider: _surfaceDivider,
    accent: Color(0xFF3B82F6),
    primaryBtnBg: Color(0xFF0F172A),
    primaryBtnFg: Color(0xFFFAFAFA),
    darkBg: _darkBg,
    darkCard: _darkCard,
    darkBorder: _darkBorder,
    darkDivider: _darkDivider,
    darkPrimaryBtnBg: Color(0xFFE2E8F0),
    darkPrimaryBtnFg: Color(0xFF0F172A),
  ),
  'stone': ThemePalette(
    name: 'stone',
    label: '石色',
    icon: '🟤',
    primary: Color(0xFF1C1917),
    primaryDark: Color(0xFF292524),
    primaryLight: Color(0xFFF5F5F4),
    bg: _surfaceBg,
    bgCard: _surfaceCard,
    textPrimary: _surfaceText,
    textSecondary: _surfaceText2,
    border: _surfaceBorder,
    divider: _surfaceDivider,
    accent: Color(0xFF78716C),
    primaryBtnBg: Color(0xFF1C1917),
    primaryBtnFg: Color(0xFFFAFAFA),
    darkBg: _darkBg,
    darkCard: _darkCard,
    darkBorder: _darkBorder,
    darkDivider: _darkDivider,
    darkPrimaryBtnBg: Color(0xFFE7E5E4),
    darkPrimaryBtnFg: Color(0xFF1C1917),
  ),
  'rose': ThemePalette(
    name: 'rose',
    label: '玫瑰',
    icon: '🔴',
    primary: Color(0xFF9F1239),
    primaryDark: Color(0xFF881337),
    primaryLight: Color(0xFFFFF1F2),
    bg: _surfaceBg,
    bgCard: _surfaceCard,
    textPrimary: _surfaceText,
    textSecondary: _surfaceText2,
    border: _surfaceBorder,
    divider: _surfaceDivider,
    accent: Color(0xFFE11D48),
    primaryBtnBg: Color(0xFF9F1239),
    primaryBtnFg: Color(0xFFFFFFFF),
    darkBg: _darkBg,
    darkCard: _darkCard,
    darkBorder: _darkBorder,
    darkDivider: _darkDivider,
    darkPrimaryBtnBg: Color(0xFFF43F5E),
    darkPrimaryBtnFg: Color(0xFFFFFFFF),
  ),
  'orange': ThemePalette(
    name: 'orange',
    label: '琥珀',
    icon: '🟠',
    primary: Color(0xFF9A3412),
    primaryDark: Color(0xFF7C2D12),
    primaryLight: Color(0xFFFFF7ED),
    bg: _surfaceBg,
    bgCard: _surfaceCard,
    textPrimary: _surfaceText,
    textSecondary: _surfaceText2,
    border: _surfaceBorder,
    divider: _surfaceDivider,
    accent: SlowlightSemanticColor.amberLight,
    primaryBtnBg: Color(0xFF9A3412),
    primaryBtnFg: Color(0xFFFFFFFF),
    darkBg: _darkBg,
    darkCard: _darkCard,
    darkBorder: _darkBorder,
    darkDivider: _darkDivider,
    darkPrimaryBtnBg: SlowlightSemanticColor.amberDark,
    darkPrimaryBtnFg: Color(0xFF1A140A),
  ),
};

ThemePalette getPalette(String name) =>
    _palettes[name == 'amber' ? 'orange' : name] ?? _palettes['zinc']!;
List<ThemePalette> get allPalettes => _palettes.values.toList();

ThemePalette _active = _palettes['zinc']!;
ThemePalette get activePalette => _active;
void setActivePalette(String name) {
  _active = getPalette(name);
}

class AppTheme {
  static Color get primary => _active.primary;
  static Color get primaryDark => _active.primaryDark;
  static Color get primaryLight => _active.primaryLight;

  static Color get warmWhite => _active.bg;
  static Color get warmDark => _active.darkBg;
  static Color get warmGray300 => _active.border;
  // Legacy non-contextual chart/status color; never attenuate text with alpha.
  static Color get warmGray400 => _active.textSecondary;
  static Color get warmGray500 => _active.textSecondary;
  static Color get warmBorder => _active.border;

  static Color navigationText(Brightness brightness) =>
      brightness == Brightness.dark ? _darkText : _surfaceText;

  static Color navigationGroup(Brightness brightness) =>
      brightness == Brightness.dark ? _darkText2 : _surfaceText2;

  static Color placeholderColor(Brightness brightness) =>
      brightness == Brightness.dark ? _darkPlaceholder : _surfacePlaceholder;

  static Color navigationSelectedBackground(Brightness brightness) =>
      brightness == Brightness.dark ? _darkSelected : _surfaceSelected;

  static Color cardSubtle(Brightness brightness) =>
      SlowlightSemanticColor.cardSubtle(brightness);

  static Color amberAccent(Brightness brightness) =>
      SlowlightSemanticColor.amber(brightness);

  static Color textColor(BuildContext context) {
    return Theme.of(context).brightness == Brightness.dark
        ? _darkText
        : _active.textPrimary;
  }

  static Color textSecondary(BuildContext context) {
    return Theme.of(context).brightness == Brightness.dark
        ? _darkText2
        : _active.textSecondary;
  }

  static const Color priorityUrgentImportant = Color(0xFFef4444);
  static const Color priorityImportant = Color(0xFF3b82f6);
  static const Color priorityUrgent = Color(0xFFf97316);
  static const Color priorityHigh = priorityUrgentImportant;
  static const Color priorityMedium = priorityImportant;
  static const Color priorityLow = priorityUrgent;

  static const Color success = Color(0xFF22c55e);
  static const Color warning = Color(0xFFf97316);
  static const Color error = priorityUrgentImportant;
  static const Color info = Color(0xFF3b82f6);

  static const Color white = Colors.white;
  static const Color onPrimary = Colors.white;
  static const Color white70 = Colors.white70;
  static const Color white54 = Colors.white54;
  static const Color white38 = Colors.white38;
  static const Color white60 = Colors.white60;

  static const Color chartGreen = Color(0xFF52C41A);
  static const Color chartBlue = Color(0xFF1890FF);
  static const Color chartYellow = Color(0xFFFAAD14);
  static const Color chartRed = Color(0xFFFF6B6B);
  static const Color chartPurple = Color(0xFF722ED1);
  static const Color chartCyan = Color(0xFF13C2C2);

  /// 兼容旧调用。业务 UI 不再直接使用本组名称；数值由语义 Typography Token 单向提供。
  static const double textXs = SlowlightTypography.captionSize;
  static const double textSm = SlowlightTypography.secondarySize;
  static const double textMd = SlowlightTypography.buttonSize;
  static const double textLg = SlowlightTypography.bodySize;
  static const double textXl = SlowlightTypography.sectionTitleSize;
  static const double text2Xl = SlowlightTypography.pageTitleSize;
  static const double text3Xl = SlowlightTypography.heroSize;

  static TextTheme _materialTextTheme({
    required Brightness brightness,
    required Color primary,
    required Color secondary,
    String? fontFamily,
  }) {
    final family = fontFamily ?? PlatformFont.defaultFontFamily;
    final fallback = PlatformFont.fallbackFor(family);
    final base = ThemeData(brightness: brightness).textTheme;
    final pageTitleSize = SlowlightTypography.resolvedPageTitleSize;
    final sectionTitleSize = SlowlightTypography.resolvedSectionTitleSize;
    final cardTitleSize = SlowlightTypography.resolvedCardTitleSize;
    final bodySize = SlowlightTypography.resolvedBodySize;
    final buttonSize = SlowlightTypography.resolvedButtonSize;
    final secondarySize = SlowlightTypography.resolvedSecondarySize;
    final captionSize = SlowlightTypography.resolvedCaptionSize;
    TextStyle style(
      double size,
      Color color, {
      FontWeight? weight,
      double? height,
    }) => TextStyle(
      fontFamily: fontFamily,
      fontSize: size,
      color: color,
      fontWeight: weight,
      height: height,
    );

    return base.copyWith(
      displaySmall: style(
        SlowlightTypography.heroSize,
        primary,
        weight: FontWeight.w700,
      ),
      headlineSmall: style(
        pageTitleSize,
        primary,
        weight: FontWeight.w700,
        height: SlowlightTypography.useAndroidComponentTypography ? 1.4 : 1.375,
      ),
      titleLarge: style(
        pageTitleSize,
        primary,
        weight: FontWeight.w700,
        height: SlowlightTypography.useAndroidComponentTypography ? 1.4 : 1.375,
      ),
      titleMedium: style(
        sectionTitleSize,
        primary,
        weight: FontWeight.w600,
        height: SlowlightTypography.useAndroidComponentTypography ? 4 / 3 : 1.375,
      ),
      titleSmall: style(
        cardTitleSize,
        primary,
        weight: FontWeight.w600,
        height: SlowlightTypography.useAndroidComponentTypography ? 1.5 : 1.4,
      ),
      bodyLarge: style(
        bodySize,
        primary,
        height: SlowlightTypography.useAndroidComponentTypography ? 1.5 : 1.5,
      ),
      bodyMedium: style(
        buttonSize,
        primary,
        height: SlowlightTypography.useAndroidComponentTypography
            ? SlowlightTypography.buttonLineHeight / SlowlightTypography.buttonSize
            : 20 / SlowlightTypography.desktopButtonSize,
      ),
      bodySmall: style(
        secondarySize,
        secondary,
        height: SlowlightTypography.useAndroidComponentTypography
            ? SlowlightTypography.secondaryLineHeight /
                SlowlightTypography.secondarySize
            : 19.5 / SlowlightTypography.desktopSecondarySize,
      ),
      labelLarge: style(
        buttonSize,
        primary,
        weight: FontWeight.w600,
      ),
      labelMedium: style(
        SlowlightTypography.resolvedControlSize,
        primary,
        weight: FontWeight.w600,
      ),
      labelSmall: style(
        captionSize,
        secondary,
        weight: FontWeight.w500,
      ),
    ).apply(fontFamily: family, fontFamilyFallback: fallback);
  }

  static MaterialTapTargetSize get _materialTapTargetSize =>
      SlowlightTypography.useAndroidComponentTypography
          ? MaterialTapTargetSize.padded
          : MaterialTapTargetSize.shrinkWrap;

  static double get _materialIconButtonSize =>
      SlowlightTypography.useAndroidComponentTypography
          ? SlowlightControlSize.minTouchTarget
          : 30;

  /// 兼容旧布局调用，数值由统一布局 Token 提供。
  static const double spaceXs = SlowlightSpacing.xs;
  static const double spaceSm = SlowlightSpacing.md;
  static const double spaceMd = SlowlightSpacing.xl;
  static const double spaceLg = SlowlightSpacing.xxxl;
  static const double spaceXl = SlowlightSpacing.page;

  static const double radiusSm = SlowlightRadius.sm;
  static const double radiusMd = SlowlightRadius.md;
  static const double radiusLg = SlowlightRadius.lg;
  static const double radiusXl = SlowlightRadius.xl;

  static Color priorityColor(String priority) {
    switch (priority) {
      case 'urgent_important':
        return priorityUrgentImportant;
      case 'important':
        return priorityImportant;
      case 'urgent':
        return priorityUrgent;
      default:
        return _active.textSecondary;
    }
  }

  static String priorityLabel(String priority) {
    switch (priority) {
      case 'urgent_important':
        return '重要且紧急';
      case 'important':
        return '重要不紧急';
      case 'urgent':
        return '紧急不重要';
      default:
        return '不重要不紧急';
    }
  }

  static List<BoxShadow> get cardShadow => [
    BoxShadow(
      color: Colors.black.withValues(alpha: 0.04),
      blurRadius: 18,
      offset: const Offset(0, 4),
    ),
    BoxShadow(
      color: Colors.black.withValues(alpha: 0.027),
      blurRadius: 7.85,
      offset: const Offset(0, 2),
    ),
    BoxShadow(
      color: Colors.black.withValues(alpha: 0.02),
      blurRadius: 2.93,
      offset: const Offset(0, 0.8),
    ),
    BoxShadow(
      color: Colors.black.withValues(alpha: 0.01),
      blurRadius: 1.04,
      offset: const Offset(0, 0.2),
    ),
  ];

  static ThemeData lightTheme({String? fontFamily}) {
    fontFamily ??= PlatformFont.defaultFontFamily;
    final p = _active;
    final colorScheme = ColorScheme.fromSeed(
      seedColor: p.primary,
      brightness: Brightness.light,
      primary: p.primary,
      onPrimary: p.primaryBtnFg,
      primaryContainer: p.primaryLight,
      surface: p.bg,
      surfaceContainerLowest: p.bgCard,
      surfaceContainerLow: p.divider,
      surfaceContainer: p.border,
    ).copyWith(
      onSurface: p.textPrimary,
      onSurfaceVariant: p.textSecondary,
      outline: p.border,
      outlineVariant: p.divider,
    );
    return ThemeData(
      colorScheme: colorScheme,
      useMaterial3: true,
      fontFamily: fontFamily,
      fontFamilyFallback: PlatformFont.fallbackFor(fontFamily),
      textTheme: _materialTextTheme(
        brightness: Brightness.light,
        primary: p.textPrimary,
        secondary: p.textSecondary,
        fontFamily: fontFamily,
      ),
      materialTapTargetSize: _materialTapTargetSize,
      appBarTheme: AppBarTheme(
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0.5,
        backgroundColor: p.bgCard,
        foregroundColor: p.textPrimary,
        titleTextStyle: TextStyle(
          fontFamily: fontFamily,
          fontFamilyFallback: PlatformFont.fallbackFor(fontFamily),
          fontSize: SlowlightTypography.resolvedSectionTitleSize,
          height: SlowlightTypography.useAndroidComponentTypography ? 4 / 3 : 1.375,
          fontWeight: FontWeight.w600,
          color: p.textPrimary,
        ),
        surfaceTintColor: Colors.transparent,
      ),
      scaffoldBackgroundColor: p.bg,
      dividerTheme: DividerThemeData(color: p.divider, thickness: 1, space: 1),
      cardTheme: CardThemeData(
        elevation: 0,
        color: p.bgCard,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SlowlightRadius.lg),
          side: BorderSide(color: p.border, width: 1),
        ),
        shadowColor: Colors.transparent,
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      ),
      inputDecorationTheme: InputDecorationTheme(
        hintStyle: const TextStyle(color: _surfacePlaceholder),
        labelStyle: TextStyle(color: p.textPrimary),
        filled: true,
        fillColor: p.bg,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(SlowlightRadius.md),
          borderSide: BorderSide(color: p.border, width: 1),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(SlowlightRadius.md),
          borderSide: BorderSide(color: p.border, width: 1),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(SlowlightRadius.md),
          borderSide: BorderSide(color: p.accent, width: 1),
        ),
        hoverColor: p.divider,
        contentPadding: EdgeInsets.symmetric(
          horizontal: SlowlightTypography.useAndroidComponentTypography ? 14 : 12,
          vertical: SlowlightTypography.useAndroidComponentTypography ? 12 : 8,
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: p.bgCard,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SlowlightRadius.xl),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        showDragHandle: true,
        modalBackgroundColor: p.bgCard,
        modalBarrierColor: const Color(0x73000000),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(SlowlightRadius.sheet),
          ),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: ButtonStyle(
          minimumSize: WidgetStatePropertyAll(
            Size.square(_materialIconButtonSize),
          ),
        ),
      ),
      splashColor: p.primary.withValues(alpha: 0.10),
      highlightColor: p.primary.withValues(alpha: 0.08),
      hoverColor: p.primary.withValues(alpha: 0.06),
      focusColor: p.accent.withValues(alpha: 0.12),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  static ThemeData darkTheme({String? fontFamily}) {
    fontFamily ??= PlatformFont.defaultFontFamily;
    final p = _active;
    const foreground = _darkText;
    const secondary = _darkText2;
    final colorScheme = ColorScheme.fromSeed(
      seedColor: p.accent,
      brightness: Brightness.dark,
      primary: p.darkPrimaryBtnBg,
      onPrimary: p.darkPrimaryBtnFg,
      primaryContainer: p.darkCard,
      surface: p.darkBg,
      surfaceContainerLowest: p.darkCard,
      surfaceContainerLow: p.darkDivider,
      surfaceContainer: p.darkBorder,
    ).copyWith(
      onSurface: foreground,
      onSurfaceVariant: secondary,
      outline: p.darkBorder,
      outlineVariant: p.darkDivider,
    );
    return ThemeData(
      colorScheme: colorScheme,
      useMaterial3: true,
      fontFamily: fontFamily,
      fontFamilyFallback: PlatformFont.fallbackFor(fontFamily),
      textTheme: _materialTextTheme(
        brightness: Brightness.dark,
        primary: foreground,
        secondary: secondary,
        fontFamily: fontFamily,
      ),
      materialTapTargetSize: _materialTapTargetSize,
      scaffoldBackgroundColor: p.darkBg,
      appBarTheme: AppBarTheme(
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0.5,
        backgroundColor: p.darkCard,
        foregroundColor: foreground,
        titleTextStyle: TextStyle(
          fontFamily: fontFamily,
          fontFamilyFallback: PlatformFont.fallbackFor(fontFamily),
          fontSize: SlowlightTypography.resolvedSectionTitleSize,
          height: SlowlightTypography.useAndroidComponentTypography ? 4 / 3 : 1.375,
          fontWeight: FontWeight.w600,
          color: foreground,
        ),
        surfaceTintColor: Colors.transparent,
      ),
      dividerTheme: DividerThemeData(
        color: p.darkDivider,
        thickness: 1,
        space: 1,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: p.darkCard,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SlowlightRadius.lg),
          side: BorderSide(color: p.darkBorder, width: 1),
        ),
        shadowColor: Colors.transparent,
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      ),
      inputDecorationTheme: InputDecorationTheme(
        hintStyle: const TextStyle(color: _darkPlaceholder),
        labelStyle: const TextStyle(color: _darkText),
        filled: true,
        fillColor: p.darkBg,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(SlowlightRadius.md),
          borderSide: BorderSide(color: p.darkBorder, width: 1),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(SlowlightRadius.md),
          borderSide: BorderSide(color: p.darkBorder, width: 1),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(SlowlightRadius.md),
          borderSide: BorderSide(color: p.accent, width: 1),
        ),
        hoverColor: p.darkDivider,
        contentPadding: EdgeInsets.symmetric(
          horizontal: SlowlightTypography.useAndroidComponentTypography ? 14 : 12,
          vertical: SlowlightTypography.useAndroidComponentTypography ? 12 : 8,
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: p.darkCard,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SlowlightRadius.xl),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        showDragHandle: true,
        modalBackgroundColor: p.darkCard,
        modalBarrierColor: const Color(0x73000000),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(SlowlightRadius.sheet),
          ),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: ButtonStyle(
          minimumSize: WidgetStatePropertyAll(
            Size.square(_materialIconButtonSize),
          ),
        ),
      ),
      splashColor: p.accent.withValues(alpha: 0.10),
      highlightColor: p.accent.withValues(alpha: 0.08),
      hoverColor: p.accent.withValues(alpha: 0.06),
      focusColor: p.accent.withValues(alpha: 0.12),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }
}

ShadTextTheme _systemTextTheme([String? family]) {
  family ??= PlatformFont.defaultFontFamily;
  final fallback = PlatformFont.fallbackFor(family);
  final pageTitleSize = SlowlightTypography.resolvedPageTitleSize;
  final sectionTitleSize = SlowlightTypography.resolvedSectionTitleSize;
  final bodySize = SlowlightTypography.resolvedBodySize;
  final buttonSize = SlowlightTypography.resolvedButtonSize;
  return ShadTextTheme.custom(
    h1Large: TextStyle(
      fontFamily: family,
      fontFamilyFallback: fallback,
      fontSize: pageTitleSize,
      fontWeight: FontWeight.w800,
      height: SlowlightTypography.useAndroidComponentTypography ? 1.4 : 1.375,
      letterSpacing: -0.4,
    ),
    h1: TextStyle(
      fontFamily: family,
      fontFamilyFallback: fallback,
      fontSize: pageTitleSize,
      fontWeight: FontWeight.w800,
      height: SlowlightTypography.useAndroidComponentTypography ? 1.4 : 1.375,
      letterSpacing: -0.4,
    ),
    h2: TextStyle(
      fontFamily: family,
      fontFamilyFallback: fallback,
      fontSize: sectionTitleSize,
      fontWeight: FontWeight.w600,
      height: SlowlightTypography.useAndroidComponentTypography ? 4 / 3 : 1.375,
      letterSpacing: -0.4,
    ),
    h3: TextStyle(
      fontFamily: family,
      fontFamilyFallback: fallback,
      fontSize: sectionTitleSize,
      fontWeight: FontWeight.w600,
      height: SlowlightTypography.useAndroidComponentTypography ? 4 / 3 : 1.375,
      letterSpacing: -0.4,
    ),
    h4: TextStyle(
      fontFamily: family,
      fontFamilyFallback: fallback,
      fontSize: SlowlightTypography.resolvedCardTitleSize,
      fontWeight: FontWeight.w600,
      height: SlowlightTypography.useAndroidComponentTypography ? 1.5 : 1.4,
      letterSpacing: -0.2,
    ),
    p: TextStyle(
      fontFamily: family,
      fontFamilyFallback: fallback,
      fontSize: bodySize,
      fontWeight: FontWeight.w400,
      height: 1.5,
    ),
    blockquote: TextStyle(
      fontFamily: family,
      fontFamilyFallback: fallback,
      fontSize: bodySize,
      fontWeight: FontWeight.w400,
      fontStyle: FontStyle.italic,
      height: 1.5,
    ),
    table: TextStyle(
      fontFamily: family,
      fontFamilyFallback: fallback,
      fontSize: bodySize,
      fontWeight: FontWeight.w700,
      height: 1.5,
    ),
    list: TextStyle(
      fontFamily: family,
      fontFamilyFallback: fallback,
      fontSize: bodySize,
      fontWeight: FontWeight.w400,
      height: 1.5,
    ),
    lead: TextStyle(
      fontFamily: family,
      fontFamilyFallback: fallback,
      fontSize: sectionTitleSize,
      fontWeight: FontWeight.w400,
      height: SlowlightTypography.useAndroidComponentTypography ? 4 / 3 : 1.375,
    ),
    large: TextStyle(
      fontFamily: family,
      fontFamilyFallback: fallback,
      fontSize: sectionTitleSize,
      fontWeight: FontWeight.w600,
      height: SlowlightTypography.useAndroidComponentTypography ? 4 / 3 : 1.375,
    ),
    small: TextStyle(
      fontFamily: family,
      fontFamilyFallback: fallback,
      fontSize: buttonSize,
      fontWeight: FontWeight.w500,
      height: SlowlightTypography.useAndroidComponentTypography
          ? SlowlightTypography.buttonLineHeight / SlowlightTypography.buttonSize
          : 20 / SlowlightTypography.desktopButtonSize,
    ),
    muted: TextStyle(
      fontFamily: family,
      fontFamilyFallback: fallback,
      fontSize: SlowlightTypography.resolvedSecondarySize,
      fontWeight: FontWeight.w400,
      height: SlowlightTypography.useAndroidComponentTypography
          ? SlowlightTypography.secondaryLineHeight /
              SlowlightTypography.secondarySize
          : 19.5 / SlowlightTypography.desktopSecondarySize,
    ),
    family: family ?? '',
  );
}

ShadButtonTheme _buttonTheme({
  Color? foregroundColor,
  Color? hoverBackgroundColor,
}) {
  final android = SlowlightTypography.useAndroidComponentTypography;
  final regularHeight = android
      ? SlowlightControlSize.minTouchTarget
      : SlowlightControlSize.button;
  final smallHeight = android
      ? SlowlightControlSize.minTouchTarget
      : SlowlightControlSize.buttonSm;
  final largeHeight = android ? 48.0 : SlowlightControlSize.buttonLg;
  return ShadButtonTheme(
    height: regularHeight,
    foregroundColor: foregroundColor,
    hoverForegroundColor: foregroundColor,
    pressedForegroundColor: foregroundColor,
    hoverBackgroundColor: hoverBackgroundColor,
    sizesTheme: ShadButtonSizesTheme(
      regular: ShadButtonSizeTheme(
        height: regularHeight,
        padding: EdgeInsets.symmetric(horizontal: android ? 16 : 14),
      ),
      sm: ShadButtonSizeTheme(
        height: smallHeight,
        padding: EdgeInsets.symmetric(horizontal: android ? 14 : 10),
      ),
      lg: ShadButtonSizeTheme(
        height: largeHeight,
        padding: EdgeInsets.symmetric(horizontal: android ? 20 : 18),
      ),
    ),
  );
}

ShadInputTheme _inputTheme({bool dark = false}) {
  final p = _active;
  final borderColor = dark ? p.darkBorder : p.border;
  return ShadInputTheme(
    // 单行输入依靠 minHeight，不用上下 padding 叠加尾部图标高度。
    // 多行输入在 FxInput 中使用同一密度层的多行 padding。
    padding: EdgeInsets.symmetric(
      horizontal: SlowlightPlatformDensity.inputHorizontalPadding,
    ),
    decoration: ShadDecoration(
      // 保留单层主焦点描边，避免 ShadDecorator 再绘制外层强调环。
      disableSecondaryBorder: true,
      border: ShadBorder.all(
        color: borderColor,
        width: 1,
        radius: BorderRadius.circular(SlowlightRadius.md),
      ),
      focusedBorder: ShadBorder.all(
        color: p.accent,
        width: 1,
        radius: BorderRadius.circular(SlowlightRadius.md),
      ),
    ),
  );
}

ShadThemeData shadLightTheme([String? fontFamily]) {
  final p = _active;
  return ShadThemeData(
    colorScheme: ShadZincColorScheme.light(
      background: p.bg,
      foreground: p.textPrimary,
      card: p.bgCard,
      cardForeground: p.textPrimary,
      popover: p.bgCard,
      popoverForeground: p.textPrimary,
      primary: p.primary,
      primaryForeground: p.primaryBtnFg,
      secondary: p.primaryLight,
      secondaryForeground: p.textPrimary,
      muted: p.divider,
      mutedForeground: p.textSecondary,
      accent: p.accent,
      accentForeground: Colors.white,
      border: p.border,
      input: p.border,
      ring: p.accent,
    ),
    brightness: Brightness.light,
    radius: BorderRadius.circular(SlowlightRadius.md),
    textTheme: _systemTextTheme(fontFamily),
    primaryButtonTheme: _buttonTheme(),
    secondaryButtonTheme: _buttonTheme(),
    outlineButtonTheme: _buttonTheme(
      foregroundColor: p.textPrimary,
      hoverBackgroundColor: p.divider,
    ),
    ghostButtonTheme: _buttonTheme(
      foregroundColor: p.textPrimary,
      hoverBackgroundColor: p.divider,
    ),
    destructiveButtonTheme: _buttonTheme(),
    linkButtonTheme: _buttonTheme(),
    cardTheme: ShadCardTheme(
      backgroundColor: p.bgCard,
      radius: BorderRadius.circular(SlowlightRadius.lg),
    ),
    inputTheme: _inputTheme(),
    // Select 与 Input 共用单层边框、圆角与 Focus 视觉规范。
    selectTheme: ShadSelectTheme(decoration: _inputTheme().decoration),
  );
}

ShadThemeData shadDarkTheme([String? fontFamily]) {
  final p = _active;
  const foreground = _darkText;
  const secondary = _darkText2;
  return ShadThemeData(
    colorScheme: ShadZincColorScheme.dark(
      background: p.darkBg,
      foreground: foreground,
      card: p.darkCard,
      cardForeground: foreground,
      popover: p.darkCard,
      popoverForeground: foreground,
      primary: p.darkPrimaryBtnBg,
      primaryForeground: p.darkPrimaryBtnFg,
      secondary: p.darkCard,
      secondaryForeground: foreground,
      muted: p.darkDivider,
      mutedForeground: secondary,
      accent: p.accent,
      accentForeground: Colors.white,
      border: p.darkBorder,
      input: p.darkBorder,
      ring: p.accent,
    ),
    brightness: Brightness.dark,
    radius: BorderRadius.circular(SlowlightRadius.md),
    textTheme: _systemTextTheme(fontFamily),
    primaryButtonTheme: _buttonTheme(),
    secondaryButtonTheme: _buttonTheme(),
    outlineButtonTheme: _buttonTheme(
      foregroundColor: foreground,
      hoverBackgroundColor: p.darkDivider,
    ),
    ghostButtonTheme: _buttonTheme(
      foregroundColor: foreground,
      hoverBackgroundColor: p.darkDivider,
    ),
    destructiveButtonTheme: _buttonTheme(),
    linkButtonTheme: _buttonTheme(),
    cardTheme: ShadCardTheme(
      backgroundColor: p.darkCard,
      radius: BorderRadius.circular(SlowlightRadius.lg),
    ),
    inputTheme: _inputTheme(dark: true),
    // Select 与 Input 共用单层边框、圆角与 Focus 视觉规范。
    selectTheme: ShadSelectTheme(
      decoration: _inputTheme(dark: true).decoration,
    ),
  );
}
