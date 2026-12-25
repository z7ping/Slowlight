import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/models/user.dart';
import 'package:slowlight/screens/account_profile_editor.dart';
import 'package:slowlight/ui/fx.dart';

import '../support/fx_test_host.dart';

void main() {
  testWidgets('昵称编辑使用统一 Fx 弹窗且取消不修改资料', (tester) async {
    final user = User(
      id: 7,
      username: 'clouduser',
      email: 'user@example.com',
      nickname: '原昵称',
      createdAt: DateTime(2026),
    );
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: Builder(builder: (context) => FxButton(
          onPressed: () => editCloudNickname(context, user),
          label: '编辑资料',
        )),
      ),
    ));
    await tester.tap(find.text('编辑资料'));
    await tester.pumpAndSettle();
    expect(find.text('修改昵称'), findsOneWidget);
    expect(find.byKey(const ValueKey('account.nickname.input')), findsOneWidget);
    expect(find.text('原昵称'), findsWidgets);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('account.nickname.input')), findsNothing);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });


  testWidgets('Windows 昵称编辑公共 X、固定页尾与草稿确认', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final user = User(
      id: 10,
      username: 'clouduser',
      email: 'user@example.com',
      nickname: '原昵称',
      createdAt: DateTime(2026),
    );
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: Builder(builder: (context) => FxButton(
          onPressed: () => editCloudNickname(context, user),
          label: '编辑昵称',
        )),
      ),
    ));
    await tester.tap(find.text('编辑昵称'));
    await tester.pumpAndSettle();
    final close = find.byKey(const ValueKey('fx.dialog.close'));
    expect(close, findsOneWidget);
    expect(find.byKey(const ValueKey('fx.dialog.footer')), findsOneWidget);
    final input = find.byKey(const ValueKey('account.nickname.input'));
    await tester.enterText(
      find.descendant(of: input, matching: find.byType(EditableText)),
      '未保存昵称',
    );
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的昵称？'), findsOneWidget);
    await tester.tap(find.text('继续编辑'));
    await tester.pumpAndSettle();
    expect(find.text('未保存昵称'), findsWidgets);
    await tester.tap(close);
    await tester.pumpAndSettle();
    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();
    expect(input, findsNothing);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('S09 已修改昵称点击取消必须确认，保留未保存输入', (tester) async {
    final user = User(
      id: 8,
      username: 'clouduser',
      email: 'user@example.com',
      nickname: '旧昵称',
      createdAt: DateTime(2026),
    );
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: Builder(builder: (context) => FxButton(
          onPressed: () => editCloudNickname(context, user),
          label: '编辑资料',
        )),
      ),
    ));
    await tester.tap(find.text('编辑资料'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('account.nickname.input')),
        matching: find.byType(EditableText),
      ),
      '未保存的新昵称',
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的昵称？'), findsOneWidget);
    await tester.tap(find.text('继续编辑'));
    await tester.pumpAndSettle();
    expect(find.text('未保存的新昵称'), findsWidgets);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('account.nickname.input')), findsNothing);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('设置密码校验留在原表单字段，修改输入后恢复', (tester) async {
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: Builder(builder: (context) => FxButton(
          label: '设置密码',
          onPressed: () => manageAccountPassword(
            context,
            alreadySet: false,
            username: '',
          ),
        )),
      ),
    ));
    await tester.tap(find.text('设置密码'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('account.password.save')));
    await tester.pumpAndSettle();

    expect(find.textContaining('账号须为 3–30 位'), findsOneWidget);
    expect(find.text('密码须为 10–72 字节'), findsOneWidget);
    expect(find.text('账号密码操作失败'), findsNothing);

    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('account.password.username')),
        matching: find.byType(EditableText),
      ),
      'available_name',
    );
    await tester.pump();
    expect(find.textContaining('账号须为 3–30 位'), findsNothing);
    expect(find.text('密码须为 10–72 字节'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的密码修改？'), findsOneWidget);
    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('account.password.new')), findsNothing);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  for (final existing in [false, true]) {
    testWidgets('${existing ? "密码已设置" : "GitHub 首次设置"} 表单正确区分入口',
        (tester) async {
      await tester.pumpWidget(buildFxTestHost(
        home: Scaffold(
          body: Builder(builder: (context) => FxButton(
            onPressed: () => manageAccountPassword(
              context,
              alreadySet: existing,
              username: 'clouduser',
            ),
            label: '管理账号',
          )),
        ),
      ));
      await tester.tap(find.text('管理账号'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('account.password.new')), findsOneWidget);
      expect(find.byKey(const ValueKey('account.password.username')),
          existing ? findsNothing : findsOneWidget);
      expect(find.text(existing ? '当前密码' : '确认密码'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });
  }
  testWidgets('Android 昵称编辑使用带拖拽手柄的 FxSheet，草稿取消仍需确认', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final user = User(
      id: 9,
      username: 'clouduser',
      email: 'user@example.com',
      nickname: '原昵称',
      createdAt: DateTime(2026),
    );
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: Builder(builder: (context) => FxButton(
          onPressed: () => editCloudNickname(context, user),
          label: '编辑昵称',
        )),
      ),
    ));
    await tester.tap(find.text('编辑昵称'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('fx.sheet.dragHandle')), findsOneWidget);
    expect(find.byKey(const ValueKey('account.nickname.input')), findsOneWidget);
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('account.nickname.input')),
        matching: find.byType(EditableText),
      ),
      '未保存草稿',
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的昵称？'), findsOneWidget);
    await tester.tap(find.text('继续编辑'));
    await tester.pumpAndSettle();
    expect(find.text('未保存草稿'), findsWidgets);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('account.nickname.input')), findsNothing);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

}
