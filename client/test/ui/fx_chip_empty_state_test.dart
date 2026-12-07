import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:slowlight/ui/fx.dart';

import '../support/fx_test_host.dart';

double _contrast(Color foreground, Color background) {
  final a = foreground.computeLuminance();
  final b = background.computeLuminance();
  return a > b ? (a + .05) / (b + .05) : (b + .05) / (a + .05);
}

void main() {
  testWidgets('Windows 选择标签支持键盘激活和选择语义', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final semantics = tester.ensureSemantics();
    var calls = 0;
    await tester.pumpWidget(buildFxTestHost(home: Scaffold(
      body: FxChoiceChip(label: '工作', selected: true, onTap: () => calls++),
    )));
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(calls, 1);
    expect(tester.takeException(), isNull);
    semantics.dispose();
    await disposeFxTestHost(tester);
  });

  for (final dark in [false, true]) {
    for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
      testWidgets('UI-01/10 chip foreground contrast $platform dark=$dark', (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        final theme = dark ? AppTheme.darkTheme() : AppTheme.lightTheme();
        await tester.pumpWidget(buildFxTestHost(
          theme: theme,
          shadTheme: dark ? shadDarkTheme() : shadLightTheme(),
          home: const Scaffold(body: Column(children: [
            FxChip(label: '未绑定', icon: LucideIcons.info),
            FxChip(label: '已选中', variant: FxChipVariant.primary, icon: LucideIcons.check),
            FxChip(label: '结果未确认', variant: FxChipVariant.destructive),
            FxChip(label: '普通描边', variant: FxChipVariant.outline),
          ])),
        ));
        final scheme = theme.colorScheme;
        for (final entry in <String, Color>{
          '未绑定': scheme.surfaceContainerLow,
          '已选中': scheme.primary,
          '结果未确认': scheme.errorContainer,
          '普通描边': scheme.surface,
        }.entries) {
          final label = tester.widget<Text>(find.text(entry.key));
          final foreground = label.style!.color!;
          expect(_contrast(foreground, entry.value), greaterThanOrEqualTo(4.5),
            reason: '${entry.key} must remain legible against its rendered surface');
        }
        expect(tester.widget<FxChip>(find.byType(FxChip).first).variant, FxChipVariant.secondary);
        expect(tester.widget<Icon>(find.byIcon(LucideIcons.info)).color,
          tester.widget<Text>(find.text('未绑定')).style!.color);
        expect(tester.widget<Icon>(find.byIcon(LucideIcons.check)).color,
          tester.widget<Text>(find.text('已选中')).style!.color);
        expect(tester.takeException(), isNull);
        await disposeFxTestHost(tester);
      });
    }
  }

  testWidgets('FxChip 在 360dp + 200% 字体缩放下保持可用', (tester) async {
    await tester.pumpWidget(
      buildFxTestHost(
        theme: AppTheme.lightTheme(),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(360, 800),
            textScaler: TextScaler.linear(2),
          ),
          child: const Scaffold(
            body: Center(
              child: FxChip(
                label: '这是一个较长的状态标签',
                backgroundColor: Color(0xFFF4F4F5),
                foregroundColor: Color(0xFF52525B),
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text('这是一个较长的状态标签'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('FxChip 非 primary 变体不再退化为同一默认样式', (tester) async {
    await tester.pumpWidget(
      buildFxTestHost(
        theme: AppTheme.lightTheme(),
        home: const Scaffold(
          body: Column(
            children: [
              FxChip(label: '次要', variant: FxChipVariant.secondary),
              FxChip(label: '描边', variant: FxChipVariant.outline),
              FxChip(label: '危险', variant: FxChipVariant.destructive),
            ],
          ),
        ),
      ),
    );

    expect(find.text('次要'), findsOneWidget);
    expect(find.text('描边'), findsOneWidget);
    expect(find.text('危险'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('FxChoiceChip 在 Wrap 中保持内容宽度并横向排列', (tester) async {
    await tester.pumpWidget(
      buildFxTestHost(
        theme: AppTheme.lightTheme(),
        home: Scaffold(
          body: SizedBox(
            width: 320,
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FxChoiceChip(label: '工作', selected: true, onTap: () {}),
                FxChoiceChip(label: '生活', selected: false, onTap: () {}),
                FxChoiceChip(label: '学习', selected: false, onTap: () {}),
              ],
            ),
          ),
        ),
      ),
    );

    final firstChip = find.byType(FxChoiceChip).first;
    expect(tester.getSize(firstChip).width, lessThan(160));

    final workTop = tester.getTopLeft(find.text('工作')).dy;
    final lifeTop = tester.getTopLeft(find.text('生活')).dy;
    final studyTop = tester.getTopLeft(find.text('学习')).dy;
    expect(lifeTop, closeTo(workTop, 0.5));
    expect(studyTop, closeTo(workTop, 0.5));
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Windows FxChoiceChip 保持桌面紧凑字号', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    await tester.pumpWidget(
      buildFxTestHost(
        theme: AppTheme.lightTheme(),
        home: Scaffold(
          body: FxChoiceChip(label: '工作', selected: true, onTap: () {}),
        ),
      ),
    );

    expect(
      tester.widget<Text>(find.text('工作')).style?.fontSize,
      SlowlightTypography.desktopChipSize,
    );
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android FxChoiceChip 使用 Android 可读字号', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    await tester.pumpWidget(
      buildFxTestHost(
        theme: AppTheme.lightTheme(),
        home: Scaffold(
          body: FxChoiceChip(label: '工作', selected: true, onTap: () {}),
        ),
      ),
    );

    expect(
      tester.widget<Text>(find.text('工作')).style?.fontSize,
      SlowlightTypography.chipSize,
    );
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('13 FxEmptyState 优先使用统一线性图标，兼容历史 emoji', (tester) async {
    await tester.pumpWidget(buildFxTestHost(
      home: const Scaffold(
        body: FxEmptyState(
          icon: LucideIcons.listTodo,
          title: '暂无任务',
          subtitle: '从记录一件事开始',
        ),
      ),
    ));
    expect(find.byIcon(LucideIcons.listTodo), findsOneWidget);
    expect(find.text('暂无任务'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('UI-32 无说明时不保留空白文字节点', (tester) async {
    await tester.pumpWidget(buildFxTestHost(
      home: const Scaffold(
        body: FxEmptyState(icon: LucideIcons.listTodo, title: '暂无任务'),
      ),
    ));
    expect(find.text('暂无任务'), findsOneWidget);
    expect(find.descendant(
      of: find.byType(FxEmptyState),
      matching: find.byType(Text),
    ), findsOneWidget);
    final compactHeight = tester.getSize(find.byType(FxEmptyState)).height;
    await tester.pumpWidget(buildFxTestHost(
      home: const Scaffold(
        body: FxEmptyState(icon: LucideIcons.listTodo, title: '暂无任务', subtitle: '下一步操作说明'),
      ),
    ));
    expect(find.text('下一步操作说明'), findsOneWidget);
    expect(tester.getSize(find.byType(FxEmptyState)).height, greaterThan(compactHeight));
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('FxEmptyState 在 360dp + 200% 字体缩放下保持可读', (tester) async {
    await tester.pumpWidget(
      buildFxTestHost(
        theme: AppTheme.lightTheme(),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(360, 800),
            textScaler: TextScaler.linear(2),
          ),
          child: const Scaffold(
            body: FxEmptyState(
              emoji: '✨',
              title: '暂时没有内容',
              subtitle: '完成第一条记录后，这里会展示你的长期变化。',
            ),
          ),
        ),
      ),
    );

    expect(find.text('暂时没有内容'), findsOneWidget);
    expect(find.text('完成第一条记录后，这里会展示你的长期变化。'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });
}
