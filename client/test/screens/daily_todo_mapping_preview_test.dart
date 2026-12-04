import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slowlight/repositories/feishu_integration_repository.dart';
import 'package:slowlight/screens/daily_todo_screen.dart';
import 'package:slowlight/services/data_mode_manager.dart';
import 'package:slowlight/ui/fx.dart';

import '../helpers/isolated_test_db.dart';
import '../support/fx_test_host.dart';

class _MappingRepository implements FeishuIntegrationRepository {
  final operations = <String>[];
  final inspectedLinks = <String>[];

  @override
  Future<Map<String, dynamic>> dailyTodo(String operation, {
    Map<String, dynamic>? body, Map<String, String>? query,
  }) async {
    operations.add(operation);
    switch (operation) {
      case 'workspace':
        return {
          'targets': [],
          'habits': [],
          'templates': [
            {'Name': '测试模板', 'Builtin': true,
              'Fields': {'title': '事项', 'date': '计划日', 'status': '进展'},
              'Statuses': {'pending': '未做', 'completed': '已做', 'cancelled': '不做'}},
          ],
          'today': '2026-12-04',
        };
      case 'inspect':
        final link = body!['link'] as String;
        inspectedLinks.add(link);
        final table = Uri.parse(link).queryParameters['table'];
        if (table == null) return {
          'app_token': 'baseA', 'table_id': '',
          'tables': [
            {'table_id': 'tblA', 'name': '其他表'},
            {'table_id': 'tblB', 'name': '每日TODO'},
          ],
        };
        return {
          'app_token': 'baseA',
          'table_id': table,
          'fields': [
            {'field_id': 'fldTitle', 'field_name': '事项', 'type': 1},
            {'field_id': 'fldDate', 'field_name': '计划日', 'type': 5},
            {'field_id': 'fldStatus', 'field_name': '进展', 'type': 3,
              'property': {'options': [
                {'id': 'opt1', 'name': '未做'},
                {'id': 'opt2', 'name': '已做'},
                {'id': 'opt3', 'name': '不做'},
              ]}},
          ],
        };
      default:
        throw StateError('unexpected write or request: $operation');
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(() async {
    await useIsolatedTestDb('daily_todo_mapping_preview');
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await DataModeManager().setLocal();
    await DataModeManager().setCloud();
  });

  testWidgets('mapping preview updates locally and hides technical IDs by default',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fake = _MappingRepository();
    await tester.pumpWidget(buildFxTestHost(home: DailyTodoScreen(
      repository: fake, accountId: () async => 7,
      initialLink: 'https://feishu.cn/base/baseA?table=tblA',
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('读取数据表'));
    await tester.pumpAndSettle();
    expect(find.text('映射关系预览'), findsOneWidget);
    final save = find.widgetWithText(FxButton, '保存配置');
    final discard = find.widgetWithText(FxButton, '放弃草稿');
    final saveRect = tester.getRect(save);
    expect(saveRect.right, greaterThan(1100), reason: 'UI-03: footer primary action right anchored');
    expect(tester.getRect(discard).right, lessThan(saveRect.left));
    expect(tester.widget<FxButton>(save).onPressed, isNull);
    final statusChip = tester.widget<FxChip>(find.widgetWithText(FxChip, '未绑定'));
    expect(statusChip.variant, FxChipVariant.secondary);
    final summary = find.byKey(const ValueKey('daily-todo-mapping-summary'));
    expect(tester.widget<Text>(summary).data, contains('字段 0/6'));
    final template = find.byKey(const ValueKey('daily-todo-mapping-template'));
    tester.widget<FxSelect<String>>(template).onChanged!('0');
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(summary).data, contains('字段 3/6 · 状态 3/3'));
    expect(tester.widget<Text>(summary).data, contains('3 个可选未映射'));
    expect(tester.widget<FxButton>(save).onPressed, isNotNull);
    expect(find.text('事项'), findsOneWidget);
    expect(find.text('排期标题：fldTitle'), findsNothing);
    final category = find.byKey(const ValueKey('daily-todo-field-category'));
    tester.widget<FxSelect<String>>(category).onChanged!('fldTitle');
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(summary).data, contains('2 项待修正'));
    tester.widget<FxSelect<String>>(category).onChanged!('');
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(summary).data, isNot(contains('待修正')));
    final advanced = find.byKey(const ValueKey('daily-todo-mapping-advanced'));
    await tester.ensureVisible(advanced);
    await tester.tap(find.text('高级设置'));
    await tester.pumpAndSettle();
    expect(find.text('排期标题：fldTitle'), findsOneWidget);
    expect(find.text('导入 / 编辑 JSON'), findsOneWidget);
    expect(fake.operations, ['workspace', 'inspect']);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('base link lists tables and only inspects the explicitly selected table',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fake = _MappingRepository();
    await tester.pumpWidget(buildFxTestHost(home: DailyTodoScreen(
      repository: fake, accountId: () async => 7,
      initialLink: 'https://team.feishu.cn/base/baseA',
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('读取数据表'));
    await tester.pumpAndSettle();
    final picker = find.byKey(const ValueKey('daily-todo-target-table-picker'));
    final select = tester.widget<FxSelect<String>>(picker);
    expect(select.value, isNull);
    expect(select.options.map((o) => o.label), ['其他表', '每日TODO']);
    expect(find.text('映射关系预览'), findsNothing);
    expect(fake.operations, ['workspace', 'inspect']);
    select.onChanged!('tblB');
    await tester.pumpAndSettle();
    expect(find.text('映射关系预览'), findsOneWidget);
    expect(fake.inspectedLinks, [
      'https://team.feishu.cn/base/baseA',
      'https://feishu.cn/base/baseA?table=tblB',
    ]);
    expect(fake.operations, ['workspace', 'inspect', 'inspect']);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

}
