import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/ui/fx.dart';
import 'package:slowlight/ui/layout_tokens.dart';

import '../support/fx_test_host.dart';

void main() {
  testWidgets('下拉选项移除不抛异常或隐式修改业务值', (tester) async {
    var calls = 0;
    final available = ValueNotifier<bool>(true);
    addTearDown(available.dispose);
    await tester.pumpWidget(buildFxTestHost(home: Scaffold(
      body: ValueListenableBuilder<bool>(
        valueListenable: available,
        builder: (_, exists, child) => FxSelect<String>(
          value: 'old',
          options: [
            if (exists) const FxSelectOption(value: 'old', label: '旧选项'),
            const FxSelectOption(value: 'new', label: '新选项'),
          ],
          onChanged: (_) => calls++,
        ),
      ),
    )));
    expect(find.text('旧选项'), findsOneWidget);
    available.value = false;
    await tester.pump();
    expect(find.text('原选项已不可用'), findsOneWidget);
    expect(calls, 0);
    expect(tester.takeException(), isNull);
    available.value = true;
    await tester.pump();
    expect(find.text('旧选项'), findsOneWidget);
    expect(calls, 0);
    await disposeFxTestHost(tester);
  });

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets('UI-32 $platform 空白字段说明无额外占位且真实错误可见', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await tester.pumpWidget(buildFxTestHost(
        home: const Scaffold(body: Center(child: SizedBox(width: 300,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            FxInput(key: ValueKey('plain'), label: '名称'),
            FxInput(key: ValueKey('blank'), label: '名称',
              placeholder: '   ', errorText: '   '),
            FxInput(key: ValueKey('invalid'), label: '名称',
              errorText: '名称不能重复'),
          ]),
        ))),
      ));
      final plain = tester.getSize(find.byKey(const ValueKey('plain'))).height;
      final blank = tester.getSize(find.byKey(const ValueKey('blank'))).height;
      final invalid = tester.getSize(find.byKey(const ValueKey('invalid'))).height;
      expect(blank, closeTo(plain, .1));
      expect(invalid, greaterThan(plain));
      expect(find.text('   '), findsNothing);
      expect(find.text('名称不能重复'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });
  }

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    group('Fx 表单尺寸契约 $platform', () {
      testWidgets('普通输入、带尾部控件输入及下拉框最低高度统一', (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        await tester.pumpWidget(buildFxTestHost(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 320,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const FxInput(placeholder: '普通字段'),
                    const FxInput(
                      placeholder: '密码',
                      trailing: Icon(Icons.visibility, size: 18),
                    ),
                    FxSelect<String>(
                      value: 'a',
                      options: const [
                        FxSelectOption(value: 'a', label: '选项一'),
                        FxSelectOption(value: 'b', label: '选项二'),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ));
        await tester.pump();

        final normal = tester.getSize(find.byType(FxInput).at(0)).height;
        final decorated = tester.getSize(find.byType(FxInput).at(1)).height;
        final selected = tester.getSize(find.byType(FxSelect<String>)).height;
        final minimum = SlowlightPlatformDensity.inputMinHeight;

        expect(normal, greaterThanOrEqualTo(minimum));
        expect(decorated, greaterThanOrEqualTo(minimum));
        expect(selected, greaterThanOrEqualTo(minimum));
        expect(decorated, closeTo(normal, 0.1));
        expect(selected, closeTo(normal, 0.1));
        expect(tester.takeException(), isNull);
        await disposeFxTestHost(tester);
      });
    });
  }

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    for (final scale in [1.0, 1.3, 2.0]) {
      testWidgets('字体缩放 $scale / $platform 不裁切表单与尾部按钮', (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        tester.view.physicalSize = const Size(420, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(buildFxTestHost(
          home: MediaQuery(
            data: MediaQueryData(
              size: const Size(420, 800),
              textScaler: TextScaler.linear(scale),
            ),
            child: const Scaffold(
              body: Center(
                child: SizedBox(
                  width: 320,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FxInput(placeholder: '普通输入'),
                      FxInput(
                        placeholder: '带操作的输入',
                        trailing: FxIconButton(icon: Icons.visibility, tooltip: '显示密码'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ));
        await tester.pump();
        final fields = find.byType(FxInput);
        final first = tester.getSize(fields.at(0)).height;
        final second = tester.getSize(fields.at(1)).height;
        expect(first, greaterThanOrEqualTo(SlowlightPlatformDensity.inputMinHeight));
        expect(second, greaterThanOrEqualTo(SlowlightPlatformDensity.inputMinHeight));
        expect(tester.takeException(), isNull);
        await disposeFxTestHost(tester);
      });
    }
  }

}
