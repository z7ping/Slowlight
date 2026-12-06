import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/ui/fx.dart';

import '../support/fx_test_host.dart';

void main() {
  for (final width in [320.0, 360.0, 1280.0]) {
    testWidgets('所有页面骨架在 ${width}dp 下可布局并共享单一区域动画', (tester) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      for (final kind in FxSkeletonPageKind.values) {
        await tester.pumpWidget(buildFxTestHost(
          home: Scaffold(body: FxSkeletonPage(key: ValueKey(kind), kind: kind)),
        ));
        await tester.pump(const Duration(milliseconds: 160));
        expect(find.byType(FxSkeletonGroup), findsOneWidget, reason: kind.name);
        expect(find.byType(FxSkeleton), findsWidgets, reason: kind.name);
        expect(tester.takeException(), isNull, reason: kind.name);
        await disposeFxTestHost(tester);
      }
    });
  }

  testWidgets('快速返回在 150ms 内卸载，不遗留骨架动画', (tester) async {
    await tester.pumpWidget(buildFxTestHost(
      home: const Scaffold(body: FxSkeletonPage(kind: FxSkeletonPageKind.search)),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpWidget(buildFxTestHost(
      home: const Scaffold(body: Text('已读取')),
    ));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(FxSkeletonGroup), findsNothing);
    expect(find.text('已读取'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('任务骨架保持真实列表结构，并延迟 150ms 显示', (tester) async {
    await tester.pumpWidget(buildFxTestHost(
      home: const Scaffold(
        body: FxSkeletonPage(kind: FxSkeletonPageKind.tasks),
      ),
    ));

    expect(find.byKey(const ValueKey('skeleton.tasks')), findsOneWidget);
    expect(find.byType(FxSkeleton), findsWidgets);
    expect(find.byType(FxSkeletonList), findsOneWidget);
    final group = find.byType(FxSkeletonGroup);
    expect(
      tester.widget<Opacity>(
        find.descendant(of: group, matching: find.byType(Opacity)).first,
      ).opacity,
      0,
    );

    await tester.pump(const Duration(milliseconds: 160));
    expect(
      tester.widget<Opacity>(
        find.descendant(of: group, matching: find.byType(Opacity)).first,
      ).opacity,
      greaterThan(0),
    );
    await disposeFxTestHost(tester);
  });

  testWidgets('系统减少动画时骨架静止可见，卸载后无遗留定时器', (tester) async {
    await tester.pumpWidget(buildFxTestHost(
      home: const MediaQuery(
        data: MediaQueryData(disableAnimations: true),
        child: Scaffold(
          body: FxSkeletonPage(kind: FxSkeletonPageKind.review),
        ),
      ),
    ));

    await tester.pump(const Duration(milliseconds: 180));
    expect(
      tester.widget<Opacity>(
        find.descendant(
          of: find.byType(FxSkeletonGroup),
          matching: find.byType(Opacity),
        ).first,
      ).opacity,
      1,
    );
    await disposeFxTestHost(tester);
  });
}
