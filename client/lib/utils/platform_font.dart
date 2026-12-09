import 'package:flutter/foundation.dart';

/// Platform UI fonts. Never depend on an application-bundled font.
class PlatformFont {
  static const windowsLatinFamily = 'Segoe UI';
  static const windowsCjkFamily = 'Microsoft YaHei UI';

  static bool get isWindows =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  static String? get defaultFontFamily => systemFontFamily;

  static List<String> fallbackFor(String? family) => [
    if (isWindows && family != windowsLatinFamily) windowsLatinFamily,
    if (isWindows && family != windowsCjkFamily) windowsCjkFamily,
    if (isWindows && family != 'Microsoft YaHei') 'Microsoft YaHei',
  ];

  /// Null leaves font selection to the Flutter platform and glyph fallback.
  static String? get systemFontFamily {
    if (kIsWeb) return null;
    switch (defaultTargetPlatform) {
      case TargetPlatform.windows:
        return windowsLatinFamily;
      case TargetPlatform.macOS:
      case TargetPlatform.iOS:
        return '.AppleSystemUIFont';
      default:
        return null;
    }
  }

  /// Optional Windows system-installed families; never redistributed.
  static const List<String> windowsFontOptions = [
    windowsLatinFamily,
    windowsCjkFamily,
    'Microsoft YaHei',
    'SimHei',
    'SimSun',
  ];

  /// 是否是桌面平台
  static bool get isDesktop {
    if (kIsWeb) return false;
    return {
      TargetPlatform.windows,
      TargetPlatform.linux,
      TargetPlatform.macOS,
    }.contains(defaultTargetPlatform);
  }

  /// 是否使用 Android 的移动端交互与无障碍基线。
  static bool get isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
}
