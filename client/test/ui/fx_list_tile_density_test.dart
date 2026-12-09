import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/ui/fx.dart';

import '../support/fx_test_host.dart';

void main() {
  testWidgets('UI-32 空白副标题不占据行空间', (tester) async {
    await tester.pumpWidget(buildFxTestHost(
      home: const Scaffold(body: Column(children: [
        FxListTile(key: ValueKey('none'), title: '清单'),
        FxListTile(key: ValueKey('blank'), title: '清单', subtitle: '   '),
      ])),
    ));
    expect(find.text('   '), findsNothing);
    expect(tester.getSize(find.byKey(const ValueKey('blank'))).height,
        tester.getSize(find.byKey(const ValueKey('none'))).height);
    await disposeFxTestHost(tester);
  });

  testWidgets('带分隔线的列表行在大字号与零调用方 padding 下仍留净空',
      (tester) async {
    await tester.pumpWidget(buildFxTestHost(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(2)),
        child: child!,
      ),
      home: const Scaffold(body: Column(children: [
        FxListTile(key: ValueKey('lined'), title: '长标题文字',
          subtitle: '副标题', showDivider: true, padding: EdgeInsets.zero),
      ])),
    ));
    final row = tester.getRect(find.byKey(const ValueKey('lined')));
    final title = tester.getRect(find.text('长标题文字'));
    final subtitle = tester.getRect(find.text('副标题'));
    expect(title.top - row.top, greaterThanOrEqualTo(4));
    expect(row.bottom - 1 - subtitle.bottom, greaterThanOrEqualTo(4));
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('FxListTile 语义密度保持既定行高层级', (tester) async {
    await tester.pumpWidget(
      buildFxTestHost(
        home: const Scaffold(
          body: Column(
            children: [
              FxListTile(
                key: ValueKey('sidebar'),
                title: '侧栏',
                density: FxListTileDensity.sidebar,
                padding: EdgeInsets.zero,
              ),
              FxListTile(
                key: ValueKey('compact'),
                title: '紧凑',
                density: FxListTileDensity.compact,
                padding: EdgeInsets.zero,
              ),
              FxListTile(
                key: ValueKey('standard'),
                title: '标准',
                density: FxListTileDensity.standard,
                padding: EdgeInsets.zero,
              ),
              FxListTile(
                key: ValueKey('detailed'),
                title: '详细',
                subtitle: '带副标题',
                density: FxListTileDensity.detailed,
                padding: EdgeInsets.zero,
              ),
            ],
          ),
        ),
      ),
    );

    expect(tester.getSize(find.byKey(const ValueKey('sidebar'))).height, 44);
    expect(tester.getSize(find.byKey(const ValueKey('compact'))).height, 44);
    expect(tester.getSize(find.byKey(const ValueKey('standard'))).height, 52);
    expect(tester.getSize(find.byKey(const ValueKey('detailed'))).height, 58);
    expect(tester.takeException(), isNull);

    await disposeFxTestHost(tester);
  });
}
