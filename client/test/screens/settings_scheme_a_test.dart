import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:slowlight/screens/settings_screen.dart';
import 'package:slowlight/services/data_mode_manager.dart';

import '../support/fx_test_host.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await DataModeManager().setLocal();
  });

  testWidgets('Windows 设置方案 A：3 组 11 项、账号置顶与通知提醒开关持久化', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      buildFxTestHost(home: const SettingsScreen()),
    );
    await tester.pumpAndSettle();

    // 3 组标题存在
    expect(find.text('账号与数据'), findsOneWidget);
    expect(find.text('常规偏好'), findsOneWidget);
    expect(find.text('系统'), findsOneWidget);

    // 11 项入口全部存在且账号置顶
    for (final id in const [
      'account',
      'data',
      'sync',
      'appearance',
      'rest',
      'notifications',
      'categories',
      'ai',
      'privacy',
      'diagnostics',
      'about',
    ]) {
      expect(find.byKey(ValueKey('settings.category.$id')), findsOneWidget);
    }

    // 桌面右侧顶部大衬线标题存在
    expect(find.byKey(const ValueKey('settings.desktop.heading.account')), findsOneWidget);

    // 切换到外观验证单层白卡与纯色圆点主色选择器
    await tester.tap(find.byKey(const ValueKey('settings.category.appearance')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings.appearance.card')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings.palette.zinc')), findsOneWidget);

    // 切换到通知提醒并关闭夜间安静
    await tester.tap(find.byKey(const ValueKey('settings.category.notifications')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings.notifications.panel')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('settings.notify.quiet')));
    await tester.pumpAndSettle();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('notify_quiet_hours'), isFalse);

    // 切换到清单与分类
    await tester.tap(find.byKey(const ValueKey('settings.category.categories')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings.categories.panel')), findsOneWidget);

    await disposeFxTestHost(tester);
  });

  testWidgets('Android 设置方案 A：隐藏桌面护眼守护并保留 3 组首页', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      buildFxTestHost(home: const SettingsScreen()),
    );
    await tester.pumpAndSettle();

    expect(find.text('账号与数据'), findsOneWidget);
    expect(find.text('常规偏好'), findsOneWidget);
    expect(find.text('系统'), findsOneWidget);
    expect(find.byKey(const ValueKey('settings.category.rest')), findsNothing);
    expect(find.byKey(const ValueKey('settings.category.notifications')), findsOneWidget);

    await disposeFxTestHost(tester);
  });
}
