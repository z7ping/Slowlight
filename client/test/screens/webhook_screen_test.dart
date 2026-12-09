import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:slowlight/ui/fx.dart';
import 'package:slowlight/screens/webhook_screen.dart';

import '../support/fx_test_host.dart';

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets('UI-32 Webhook $platform 实际帮助入口默认隐藏且可打开关闭', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await tester.pumpWidget(buildFxTestHost(
        home: WebhookScreen(loadWebhooks: () async => <dynamic>[]),
      ));
      await tester.pumpAndSettle();
      expect(find.text('还没有事件回调'), findsOneWidget);
      final create = find.widgetWithText(FxButton, '添加事件回调');
      expect(create, findsOneWidget);
      expect(find.descendant(of: create, matching: find.byIcon(LucideIcons.plus)),
          findsOneWidget);
      expect(find.text('任务完成'), findsNothing);
      expect(find.textContaining('到 n8n、Zapier'), findsNothing);
      final help = find.byKey(const ValueKey('webhook.events.help'));
      final surface = find.descendant(of: help, matching: fxIconButtonSurfaceFinder());
      expect(surface, findsOneWidget);
      if (platform == TargetPlatform.android) {
        final rect = tester.getRect(surface);
        expect(rect.width, greaterThanOrEqualTo(44));
        expect(rect.height, greaterThanOrEqualTo(44));
        await tester.tapAt(Offset(rect.center.dx, rect.bottom - 2));
      } else {
        for (var i = 0; i < 5; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          final focused = FocusManager.instance.primaryFocus?.context;
          final element = help.evaluate().single;
          var insideHelp = focused == element;
          focused?.visitAncestorElements((ancestor) {
            if (ancestor == element) {
              insideHelp = true;
              return false;
            }
            return true;
          });
          if (insideHelp) break;
        }
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      }
      await tester.pumpAndSettle();
      expect(fxDialogSurfaceFinder(), findsOneWidget);
      expect(find.text('任务完成'), findsOneWidget);
      Navigator.of(tester.element(find.text('任务完成')), rootNavigator: true).pop();
      await tester.pumpAndSettle();
      expect(fxDialogSurfaceFinder(), findsNothing);
      expect(find.text('任务完成'), findsNothing);
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });
  }

  testWidgets('Windows Webhook 公共 X 与 Escape 保护地址草稿', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildFxTestHost(
      home: WebhookScreen(loadWebhooks: () async => <dynamic>[]),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FxButton, '添加事件回调'));
    await tester.pumpAndSettle();
    final close = find.byKey(const ValueKey('fx.dialog.close'));
    expect(close, findsOneWidget);
    expect(find.byKey(const ValueKey('fx.dialog.footer')), findsOneWidget);
    await tester.enterText(find.byType(EditableText).last, 'https://example.org/hook');
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的事件回调？'), findsOneWidget);
    await tester.tap(find.text('继续编辑'));
    await tester.pumpAndSettle();
    expect(find.text('https://example.org/hook'), findsWidgets);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的事件回调？'), findsOneWidget);
    await tester.tap(find.text('放弃'));
    await tester.pumpAndSettle();
    expect(close, findsNothing);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  test('Webhook URL 必须是 HTTP(S)，支持自托管内网服务器', () {
    expect(validateWebhookUrl(''), isNotNull);
    expect(validateWebhookUrl('ftp://example.org/callback'), isNotNull);
    expect(validateWebhookUrl('not a url'), isNotNull);
    expect(validateWebhookUrl('https://example.org/hook'), isNull);
    expect(validateWebhookUrl('http://127.0.0.1:5678/webhook'), isNull);
    expect(validateWebhookUrl('http://localhost:5678/webhook'), isNull);
  });

  test('批量回调按照地址与事件去重，不跨地址误判', () {
    final records = [
      {'url': 'https://example.org/hook', 'event': 'task.completed'},
      {'url': 'https://example.org/hook', 'event': 'habit.checked'},
    ];
    expect(existingWebhookEvents(records, 'https://example.org/hook'),
        containsAll(['task.completed', 'habit.checked']));
    expect(existingWebhookEvents(records, 'https://other.example.org/hook'),
        isEmpty);
  });

  test('Webhook 正式事件列表保留六个已发布键', () {
    expect(webhookEvents.map((event) => event.key).toSet(), {
      'task.completed', 'task.created', 'task.updated', 'task.deleted',
      'habit.checked', 'session.ended',
    });
  });
}
