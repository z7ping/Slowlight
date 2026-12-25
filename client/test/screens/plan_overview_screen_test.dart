import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slowlight/screens/plan_overview_screen.dart';
import 'package:slowlight/services/data_mode_manager.dart';

import '../helpers/isolated_test_db.dart';
import '../support/fx_test_host.dart';

void main() {
  setUpAll(() async {
    await useIsolatedTestDb('plan_overview_screen');
    SharedPreferences.setMockInitialValues({'data_mode': 'local'});
    await DataModeManager().setLocal();
  });

  testWidgets('本季重心最多 2 件，支持放下沉淀原因与实验对照记录', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      buildFxTestHost(
        home: Scaffold(
          body: PlanOverviewScreen(
            tasks: const [],
            habits: const [],
            loading: false,
            hasError: false,
            onRetry: () {},
            onOpenTasks: () {},
            onOpenQuadrant: () {},
            onOpenHabits: () {},
            onOpenCalendar: () {},
            onCreateTask: () {},
            onCreateHabit: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 添加第 1 个重心
    await tester.tap(find.byKey(const ValueKey('plan.focus.add')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('plan.focus.title_input')),
        matching: find.byType(EditableText),
      ),
      '写完年度长文',
    );
    await tester.tap(find.byKey(const ValueKey('plan.focus.submit')));
    await tester.pumpAndSettle();
    expect(find.text('写完年度长文'), findsOneWidget);
    expect(find.text('1/2'), findsOneWidget);

    // 添加第 2 个重心后达到上限（不再显示新建按钮）
    await tester.tap(find.byKey(const ValueKey('plan.focus.add')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('plan.focus.title_input')),
        matching: find.byType(EditableText),
      ),
      '恢复每周跑步',
    );
    await tester.tap(find.byKey(const ValueKey('plan.focus.submit')));
    await tester.pumpAndSettle();
    expect(find.text('2/2'), findsOneWidget);
    expect(find.text('本季已满 2 项'), findsOneWidget);

    // 放下第 1 个重心并记录原因 -> 收入底部「曾经放下的（1 件）」
    await tester.tap(find.text('放下').first);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('plan.drop.reason_input')),
        matching: find.byType(EditableText),
      ),
      '先专注体能恢复',
    );
    await tester.tap(find.byKey(const ValueKey('plan.drop.confirm')));
    await tester.pumpAndSettle();
    expect(find.text('1/2'), findsOneWidget);
    expect(find.text('曾经放下的（1 件）'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('plan.dropped.toggle')));
    await tester.tap(find.byKey(const ValueKey('plan.dropped.toggle')));
    await tester.pumpAndSettle();
    expect(find.text('原因：先专注体能恢复'), findsOneWidget);

    // 新建实验并补充真实观察
    await tester.ensureVisible(find.byKey(const ValueKey('plan.trial.add')));
    await tester.tap(find.byKey(const ValueKey('plan.trial.add')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('plan.trial.title_input')),
        matching: find.byType(EditableText),
      ),
      '晨间 30 分钟阅读',
    );
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('plan.trial.hypothesis_input')),
        matching: find.byType(EditableText),
      ),
      '比晚上更清醒',
    );
    await tester.tap(find.byKey(const ValueKey('plan.trial.submit')));
    await tester.pumpAndSettle();
    expect(find.text('晨间 30 分钟阅读'), findsOneWidget);
    expect(find.text('比晚上更清醒'), findsOneWidget);

    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });
}
