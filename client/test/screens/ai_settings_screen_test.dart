import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slowlight/ai/ai_config_store.dart';
import 'package:slowlight/ai/ai_models.dart';
import 'package:slowlight/screens/ai_settings_screen.dart';
import 'package:slowlight/ui/fx.dart';

import '../support/fx_test_host.dart';

class _Secrets implements AiSecretStore {
  bool failOnce = false;
  bool failWrite = false;
  Completer<void>? deleteGate;
  int deleteAttempts = 0;
  final values = <AiProviderType, String>{};

  @override
  Future<String?> read(AiProviderType provider) async {
    if (failOnce) {
      failOnce = false;
      throw StateError('secure storage unavailable');
    }
    return values[provider];
  }

  @override
  Future<void> write(AiProviderType provider, String value) async {
    if (failWrite) throw StateError('secure store write blocked');
    values[provider] = value;
  }

  @override
  Future<void> delete(AiProviderType provider) async {
    deleteAttempts++;
    if (deleteGate != null) await deleteGate!.future;
    values.remove(provider);
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('AI 服务 Windows 双栏首卡对齐且操作紧凑右对齐', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 720);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = AiConfigStore(secrets: _Secrets());
    await store.save(const AiConfig(
      provider: AiProviderType.compatible,
      endpoint: 'http://127.0.0.1:9000/v1',
      model: 'test-model',
    ));
    await tester.pumpWidget(buildFxTestHost(home: AiSettingsScreen(store: store)));
    await tester.pumpAndSettle();

    final list = tester.getRect(find.byKey(const ValueKey('ai.profile.card')));
    final editor = tester.getRect(find.byKey(const ValueKey('ai.editor.card')));
    final testButton = tester.getRect(find.widgetWithText(FxButton, '测试连接'));
    final saveButton = tester.getRect(find.widgetWithText(FxButton, '保存配置'));
    expect((list.top - editor.top).abs(), lessThan(1));
    expect(editor.left - list.right, closeTo(SlowlightSpacing.xxxl, 1));
    expect(saveButton.left, greaterThan(testButton.right));
    expect(saveButton.right, closeTo(editor.right, 1));
    expect(saveButton.width, lessThan(160));
    final delete = find.widgetWithText(FxButton, '删除');
    expect(delete, findsOneWidget);
    expect(find.descendant(of: delete, matching: find.byIcon(LucideIcons.trash2)),
        findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('AI 服务 Android 360dp 大字体单列且底部操作可达', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = AiConfigStore(secrets: _Secrets());
    await store.save(const AiConfig(
      provider: AiProviderType.compatible,
      endpoint: 'http://127.0.0.1:9000/v1',
      model: 'test-model',
    ));
    await tester.pumpWidget(buildFxTestHost(
      home: AiSettingsScreen(store: store),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: const TextScaler.linear(1.3),
        ),
        child: child!,
      ),
    ));
    await tester.pumpAndSettle();

    final list = tester.getRect(find.byKey(const ValueKey('ai.profile.card')));
    final editor = tester.getRect(find.byKey(const ValueKey('ai.editor.card')));
    expect(editor.top, greaterThan(list.bottom));
    expect(editor.left, closeTo(list.left, 1));
    expect(editor.width, closeTo(list.width, 1));
    for (final label in ['测试连接', '保存配置']) {
      final button = find.widgetWithText(FxButton, label);
      expect(tester.getSize(button).height,
          greaterThanOrEqualTo(SlowlightControlSize.minTouchTarget));
      expect(tester.getRect(button).bottom, lessThanOrEqualTo(800));
    }
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('兼容接口复用同一配置页，API 密钥允许留空', (tester) async {
    final store = AiConfigStore(secrets: _Secrets());
    await store.save(const AiConfig(
      provider: AiProviderType.compatible,
      endpoint: 'http://127.0.0.1:9000/v1',
      model: 'test-model',
    ));

    await tester.pumpWidget(buildFxTestHost(
      home: AiSettingsScreen(store: store),
    ));
    await tester.pump();
    expect(find.text('访问密钥（可选）'), findsOneWidget);
    expect(find.textContaining('当前接口地址指向本机'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('安全存储读取失败时提供重试，避免用默认配置冒充成功', (tester) async {
    final secrets = _Secrets()..failOnce = true;
    final store = AiConfigStore(secrets: secrets);

    await tester.pumpWidget(buildFxTestHost(
      home: AiSettingsScreen(store: store),
    ));
    await tester.pump();
    expect(find.textContaining('读取 AI 配置失败'), findsOneWidget);
    expect(find.text('重新加载'), findsOneWidget);

    await tester.tap(find.text('重新加载'));
    await tester.pump();
    expect(find.text('启用 AI'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });
  testWidgets('托管服务商缺密钥时阻止保存并保留错误', (tester) async {
    final store = AiConfigStore(secrets: _Secrets());
    await store.save(const AiConfig(
      enabled: true,
      provider: AiProviderType.openai,
      model: 'test-model',
    ));
    await tester.pumpWidget(buildFxTestHost(home: AiSettingsScreen(store: store)));
    await tester.pump();

    await tester.ensureVisible(find.text('保存配置'));
    await tester.tap(find.text('保存配置'));
    await tester.pump();
    expect(find.text('当前 AI 服务需要访问密钥'), findsOneWidget);
    expect((await store.load()).provider, AiProviderType.openai);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('S04 修改启用状态后清除已失效的密钥校验错误', (tester) async {
    final store = AiConfigStore(secrets: _Secrets());
    await store.save(const AiConfig(
      enabled: true,
      provider: AiProviderType.openai,
      model: 'test-model',
    ));
    await tester.pumpWidget(buildFxTestHost(
      home: AiSettingsScreen(store: store),
    ));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('保存配置'));
    await tester.tap(find.text('保存配置'));
    await tester.pump();
    expect(find.text('当前 AI 服务需要访问密钥'), findsOneWidget);

    await tester.ensureVisible(find.byType(FxSwitch));
    await tester.tap(find.byType(FxSwitch));
    await tester.pump();
    expect(tester.widget<FxSwitch>(find.byType(FxSwitch)).value, isFalse);
    expect(find.text('当前 AI 服务需要访问密钥'), findsNothing);
    expect((await store.load()).enabled, isTrue);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('安全密钥写入失败保留输入草稿且不得声称保存成功', (tester) async {
    final secrets = _Secrets()..failWrite = true;
    final store = AiConfigStore(secrets: secrets);
    await store.save(const AiConfig(
      provider: AiProviderType.deepseek,
      model: 'test-model',
    ));
    await tester.pumpWidget(buildFxTestHost(home: AiSettingsScreen(store: store)));
    await tester.pump();

    await tester.enterText(find.byType(FxInput).last, 'new-secret');
    await tester.ensureVisible(find.text('保存配置'));
    await tester.tap(find.text('保存配置'));
    await tester.pump();
    expect(find.textContaining('保存 AI 配置失败'), findsOneWidget);
    expect(find.textContaining('草稿已保留'), findsOneWidget);
    // 密钥仍留在遮蔽的编辑草稿中，不能出现在可见错误或通知里。
    expect(find.textContaining('new-secret', findRichText: true), findsOneWidget);
    final secretField = tester.widget<EditableText>(find.byType(EditableText).last);
    expect(secretField.obscureText, isTrue);
    expect(secretField.controller.text, 'new-secret');
    expect(find.textContaining('new-secret', skipOffstage: false)
        .evaluate().where((element) => element.widget is Text), isEmpty);
    expect(await secrets.read(AiProviderType.deepseek), isNull);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('测试不等于保存，必填校验失败留在当前表单', (tester) async {
    final store = AiConfigStore(secrets: _Secrets());
    await store.save(const AiConfig(
      provider: AiProviderType.openai,
      model: 'test-model',
    ));
    await tester.pumpWidget(buildFxTestHost(home: AiSettingsScreen(store: store)));
    await tester.pump();

    await tester.ensureVisible(find.text('测试连接'));
    await tester.tap(find.text('测试连接'));
    await tester.pump();
    expect(find.text('连接失败：当前 AI 服务需要访问密钥'), findsOneWidget);
    expect((await store.load()).enabled, false);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });


  testWidgets('多配置可保存同一服务商的两个端点且只激活一个', (tester) async {
    final store = AiConfigStore(secrets: _Secrets());
    await store.save(const AiConfig(
      enabled: true,
      provider: AiProviderType.ollama,
      model: 'initial-model',
    ));
    await tester.pumpWidget(buildFxTestHost(
      home: AiSettingsScreen(store: store),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Ollama · 默认'), findsOneWidget);
    expect(
      find.descendant(
        of: find.widgetWithText(FxButton, '添加配置'),
        matching: find.byIcon(LucideIcons.plus),
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('添加配置'));
    await tester.pump();
    expect(find.textContaining('编辑配置'), findsOneWidget);
    await tester.enterText(find.byType(FxInput).at(2), 'second-model');
    await tester.ensureVisible(find.text('保存配置'));
    await tester.tap(find.text('保存配置'));
    await tester.pumpAndSettle();

    final catalog = await store.loadCatalog();
    expect(catalog.profiles.length, 2);
    expect(catalog.activeId, 'legacy');
    expect((await store.load()).model, 'initial-model');
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });


  testWidgets('S04 清除密钥在确认至持久化期间锁住编辑与其他提交', (tester) async {
    final gate = Completer<void>();
    final secrets = _Secrets()
      ..values[AiProviderType.deepseek] = 'existing-key'
      ..deleteGate = gate;
    final store = AiConfigStore(secrets: secrets);
    await store.save(const AiConfig(
      enabled: true,
      provider: AiProviderType.deepseek,
      model: 'test-model',
    ));

    await tester.pumpWidget(buildFxTestHost(
      home: AiSettingsScreen(store: store),
    ));
    await tester.pumpAndSettle();

    final clear = find.widgetWithText(FxButton, '清除已保存密钥');
    await tester.ensureVisible(clear);
    await tester.tap(clear);
    await tester.pump();
    expect(tester.widget<FxButton>(clear).onPressed, isNull);

    await tester.tap(find.text('清除密钥').last);
    await tester.pump();
    expect(secrets.deleteAttempts, 1);
    expect(tester.widget<FxButton>(clear).onPressed, isNull);

    final save = find.widgetWithText(FxButton, '保存配置');
    final testConnection = find.widgetWithText(FxButton, '测试连接');
    expect(tester.widget<FxButton>(save).onPressed, isNull);
    expect(tester.widget<FxButton>(testConnection).onPressed, isNull);

    gate.complete();
    await tester.pumpAndSettle();
    expect(secrets.values[AiProviderType.deepseek], isNull);
    expect(secrets.deleteAttempts, 1);
    expect(find.text('清除已保存密钥'), findsNothing);
    expect(tester.widget<FxButton>(save).onPressed, isNotNull);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('S04 取消清除后操作锁立即释放且已保存密钥不变', (tester) async {
    final secrets = _Secrets()..values[AiProviderType.openai] = 'original-key';
    final store = AiConfigStore(secrets: secrets);
    await store.save(const AiConfig(
      enabled: true,
      provider: AiProviderType.openai,
      model: 'test-model',
    ));
    await tester.pumpWidget(buildFxTestHost(
      home: AiSettingsScreen(store: store),
    ));
    await tester.pumpAndSettle();

    final clear = find.widgetWithText(FxButton, '清除已保存密钥');
    await tester.ensureVisible(clear);
    await tester.tap(clear);
    await tester.pump();
    await tester.tap(find.text('取消').last);
    await tester.pump();

    expect(secrets.deleteAttempts, 0);
    expect(secrets.values[AiProviderType.openai], 'original-key');
    expect(tester.widget<FxButton>(clear).onPressed, isNotNull);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });
}
