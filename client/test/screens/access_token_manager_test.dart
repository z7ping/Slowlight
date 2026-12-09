import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:slowlight/screens/access_token_settings.dart';
import 'package:slowlight/services/api/access_token_api.dart';
import 'package:slowlight/ui/fx.dart';

import '../support/fx_test_host.dart';

class _TokenApi extends AccessTokenApi {
  _TokenApi() : super(42);
  final rows = <AccessTokenMetadata>[
    AccessTokenMetadata(id: 1, name: 'Hermes', scopes: const ['tasks:read'],
      createdAt: DateTime(2026, 12, 7, 9, 30), expiresAt: null, revokedAt: null,
      lastUsedAt: null, sourceId: null),
    AccessTokenMetadata(id: 2, name: '旧令牌', scopes: const ['tasks:read','mcp:knowledge:write','legacy:unknown'],
      issueRequestId: '12345678-1234-4234-8234-123456789abc',
      createdAt: DateTime(2026, 12, 5, 9, 30), expiresAt: null,
      revokedAt: DateTime(2026, 12, 6, 10, 30), lastUsedAt: null, sourceId: null),
  ];
  @override
  bool get modeValid => true;
  @override
  Future<void> verify() async {}
  @override
  Future<List<AccessTokenMetadata>> list() async => [...rows];
  @override
  Future<List<({int id, String name})>> sources() async => [(id: 1, name: 'content-archive')];
  @override
  Future<({AccessTokenMetadata metadata, String secret})> create({
    required String name, required int days, required Set<String> scopes,
    required bool inbox, required String issueRequestId, int? sourceId,
  }) async {
    final row = AccessTokenMetadata(id: 3, name: name, scopes: [...scopes, if (inbox) 'inbox:write'],
      createdAt: DateTime(2026, 12, 7, 11, 30),
      expiresAt: days == 0 ? null : DateTime(2026, 12, 7).add(Duration(days: days)),
      revokedAt: null, lastUsedAt: null, sourceId: sourceId, issueRequestId: issueRequestId);
    rows.insert(0, row);
    return (metadata: row, secret: 'sl_int_DEMO_ONLY_NOT_A_REAL_TOKEN');
  }
}

void main() {
  testWidgets('Windows 访问令牌返回与整层关闭、草稿及明文保护分离', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = _TokenApi();
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: Builder(builder: (context) => FxButton(
        label: '打开令牌管理',
        onPressed: () => AccessTokenPanel.show(context, api),
      ))),
    ));
    final open = find.text('打开令牌管理');
    final close = find.byKey(const ValueKey('fx.dialog.close'));
    final back = find.byKey(const ValueKey('access_token.back'));
    final footer = find.byKey(const ValueKey('fx.dialog.footer'));
    Future<void> tap(Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }
    await tap(open);
    expect(close, findsOneWidget);
    expect(footer, findsOneWidget);
    await tap(find.byKey(const ValueKey('access_token.detail.1')));
    expect(back, findsOneWidget);
    await tap(back);
    expect(find.text('访问令牌'), findsOneWidget);
    await tap(find.byKey(const ValueKey('access_token.detail.1')));
    await tap(close);
    expect(find.byType(AccessTokenPanel), findsNothing);

    await tap(open);
    await tap(find.byKey(const ValueKey('access_token.new')));
    final name = find.byKey(const ValueKey('access_token.name'));
    await tester.enterText(find.descendant(of: name, matching: find.byType(EditableText)), '未保存令牌');
    await tap(close);
    expect(find.text('放弃未保存的令牌？'), findsOneWidget);
    await tap(find.text('继续编辑'));
    expect(find.text('未保存令牌'), findsWidgets);
    await tap(close);
    await tap(find.text('放弃修改'));
    expect(find.byType(AccessTokenPanel), findsNothing);

    await tap(open);
    await tap(find.byKey(const ValueKey('access_token.new')));
    await tester.enterText(find.descendant(of: name, matching: find.byType(EditableText)), '新令牌');
    await tap(find.byKey(const ValueKey('access_token.create')));
    expect(find.byKey(const ValueKey('access_token.secret')), findsOneWidget);
    await tap(close);
    expect(find.text('确认已保存令牌？'), findsOneWidget);
    await tap(find.text('继续查看'));
    expect(find.byKey(const ValueKey('access_token.secret')), findsOneWidget);
    await tap(close);
    await tap(find.text('关闭'));
    expect(find.byType(AccessTokenPanel), findsNothing);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets('${platform.name} timestamps, history and aligned permission matrix', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final mobile = platform == TargetPlatform.android;
      tester.view.physicalSize = mobile ? const Size(320, 780) : const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final api = _TokenApi();
      await tester.pumpWidget(buildFxTestHost(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(mobile ? 1.3 : 1)),
          child: child!),
        home: Scaffold(body: Center(child: SizedBox(width: mobile ? 288 : 632,
          child: AccessTokenPanel(api: api)))),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Hermes'), findsOneWidget);
      expect(find.text('旧令牌'), findsNothing);
      expect(find.textContaining(mobile ? '2026-12-07 09:30' : '2026-12-07\n09:30'), findsOneWidget);
      if (!mobile) {
        final detail = find.byKey(const ValueKey('access_token.detail.1'));
        final revoke = find.byKey(const ValueKey('access_token.revoke.1'));
        expect(tester.getCenter(detail).dy, closeTo(tester.getCenter(revoke).dy, .1));
        final table = tester.getSize(find.byKey(const ValueKey('access_token.table'))).height;
        final header = tester.getSize(find.byKey(const ValueKey('access_token.table.header'))).height;
        expect(table - header, inInclusiveRange(48, 56));
      }
      await tester.tap(find.text('历史 1'));
      await tester.pumpAndSettle();
      expect(find.text('旧令牌'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('access_token.detail.2')));
      await tester.pumpAndSettle();
      expect(find.text('令牌详情'), findsOneWidget);
      expect(find.text('撤销时间'), findsOneWidget);
      expect(find.text('2026-12-06 10:30'), findsOneWidget);
      expect(find.byType(FxCheckbox), findsNothing);
      final detailRead = find.byKey(const ValueKey('access_token.grant.mcp:tasks:read'));
      final detailReadX = tester.getCenter(detailRead).dx;
      final granted = find.byKey(const ValueKey('access_token.grant.mcp:knowledge:write'));
      final denied = find.byKey(const ValueKey('access_token.grant.mcp:tasks:write'));
      expect(tester.widget<Semantics>(granted).properties.label, contains('已授权'));
      expect(tester.widget<Semantics>(denied).properties.label, contains('未授权'));
      expect(find.text('legacy:unknown'), findsOneWidget);
      expect(find.text('12345678-1234-4234-8234-123456789abc'), findsNothing);
      final advanced = find.text('高级信息');
      await tester.ensureVisible(advanced);
      await tester.tap(advanced);
      await tester.pumpAndSettle();
      expect(find.text('12345678-1234-4234-8234-123456789abc'), findsOneWidget);
      await tester.tap(find.text('返回'));
      await tester.pumpAndSettle();
      final create = find.byKey(const ValueKey('access_token.new'));
      expect(find.descendant(of: create, matching: find.byIcon(LucideIcons.plus)),
          findsOneWidget);
      await tester.tap(create);
      await tester.pumpAndSettle();
      expect(find.text('创建令牌'), findsNWidgets(2));
      expect(find.text('访问令牌'), findsNothing);
      expect(find.byKey(const ValueKey('access_token.scope.mcp:knowledge:write')), findsOneWidget);
      final taskRead = find.byKey(const ValueKey('access_token.scope.mcp:tasks:read'));
      final habitRead = find.byKey(const ValueKey('access_token.scope.mcp:habits:read'));
      expect(tester.getCenter(taskRead).dx, closeTo(tester.getCenter(habitRead).dx, .1));
      expect(tester.getCenter(taskRead).dx, closeTo(detailReadX, .1));
      await tester.tap(find.text('全选读取'));
      await tester.pumpAndSettle();
      expect(tester.widget<FxCheckbox>(taskRead).value, isTrue);
      expect(tester.widget<FxCheckbox>(find.byKey(const ValueKey('access_token.scope.mcp:tasks:write'))).value, isFalse);
      await tester.tap(find.text('清空'));
      await tester.pumpAndSettle();
      expect(tester.widget<FxCheckbox>(taskRead).value, isFalse);
      expect(find.text('授权范围 · 已选 0 项'), findsOneWidget);
      await tester.ensureVisible(taskRead);
      await tester.tap(taskRead);
      await tester.pumpAndSettle();
      final name = find.byKey(const ValueKey('access_token.name'));
      await tester.ensureVisible(name);
      await tester.enterText(find.descendant(of: name, matching: find.byType(EditableText)), '新令牌');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('access_token.create')));
      await tester.pumpAndSettle();
      expect(find.text('令牌已创建'), findsOneWidget);
      expect(find.byKey(const ValueKey('access_token.secret')), findsOneWidget);
      expect(find.textContaining('2026-12-07 11:30'), findsOneWidget);
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(find.text('确认已保存令牌？'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('access_token.secret')), findsNothing);
      expect(find.text('新令牌'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });
  }
}
