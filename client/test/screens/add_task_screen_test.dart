import 'package:slowlight/models/tag.dart';
import 'package:slowlight/repositories/tag_repository.dart';
import 'package:slowlight/services/data_source.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/models/todo_list.dart';
import 'package:slowlight/screens/add_task_screen.dart';
import 'package:slowlight/screens/task_create_sheet.dart';
import 'package:slowlight/ui/fx.dart';
import 'package:slowlight/widgets/tag_choice_field.dart';

import '../support/fx_test_host.dart';


class _CanonicalTagSource implements ApiDataSource {
  @override
  Future<List<Tag>> getTags() async => [
    Tag(id: 101, name: '学习', color: '#1890ff', createdAt: DateTime(2026)),
    Tag(id: 102, name: '复盘', color: '#52c41a', createdAt: DateTime(2026)),
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final testLists = [
    TodoList(id: 1, name: '工作', color: '#ff0000', createdAt: DateTime(2026)),
  ];

  AddTaskScreen buildScreen({bool embedded = false}) => AddTaskScreen(
    lists: testLists,
    selectedListId: 1,
    embedded: embedded,
  );

  group('AddTaskScreen 稳定契约', () {
    testWidgets('空标题提交会被校验拦截', (tester) async {
      await tester.pumpWidget(buildFxTestHost(home: buildScreen()));
      await tester.pump();

      await tester.tap(find.text('保存'));
      await tester.pump();

      expect(find.text('请输入任务标题'), findsOneWidget);
      expect(find.byType(AddTaskScreen), findsOneWidget);
      await disposeFxTestHost(tester);
    });

    testWidgets('窄屏表单不产生布局异常', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(buildFxTestHost(home: buildScreen()));
      await tester.pump();

      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });

    testWidgets('桌面嵌入表单只保留弹窗壳关闭入口且操作区靠右', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;

      await tester.pumpWidget(
        buildFxTestHost(
          home: Scaffold(
            body: SizedBox(
              width: 600,
              height: 560,
              child: buildScreen(embedded: true),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('新建任务'), findsOneWidget);
      expect(find.byTooltip('关闭'), findsNothing);
      expect(tester.getCenter(find.text('保存')).dx, greaterThan(450));
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });

    testWidgets('桌面完整表单宽布局使用双列字段并展示整行标签', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await tester.pumpWidget(
        buildFxTestHost(
          home: Scaffold(
            body: SizedBox(
              width: 680,
              height: 520,
              child: buildScreen(embedded: true),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(
        tester.getTopLeft(find.text('清单')).dy,
        closeTo(tester.getTopLeft(find.text('优先级')).dy, 1),
      );
      expect(find.text('标签（可多选）'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });

    testWidgets('Windows 新建任务保持桌面高密度排版', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;

      await tester.pumpWidget(
        buildFxTestHost(
          home: Scaffold(
            body: SizedBox(
              width: 600,
              height: 560,
              child: buildScreen(embedded: true),
            ),
          ),
        ),
      );
      await tester.pump();

      final titleInput =
          tester.widget<EditableText>(find.byType(EditableText).first);
      expect(
        titleInput.style.fontSize,
        SlowlightTypography.desktopEmphasizedInputSize,
      );
      expect(
        tester.widget<Text>(find.text('清单')).style?.fontSize,
        SlowlightTypography.desktopFieldLabelSize,
      );
      final workChip = tester.widget<FxChoiceChip>(
        find.byType(FxChoiceChip).first,
      );
      expect(
        tester.widget<Text>(find.text(workChip.label)).style?.fontSize,
        SlowlightTypography.desktopChipSize,
      );
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });

    testWidgets('完整新建任务不显示四维归属并保留历史预设兼容', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await tester.pumpWidget(
        buildFxTestHost(
          home: AddTaskScreen(
            lists: testLists,
            selectedListId: 1,
            initialTitle: '会议记录',
            initialDimensionKey: 'body',
            dimensionChanged: true,
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(TagChoiceField), findsOneWidget);
      final field = tester.widget<TagChoiceField>(find.byType(TagChoiceField));
      expect(field.onMultipleChanged, isNotNull);
      expect(field.selectedTagIds, isEmpty);
      expect(find.text('标签（可多选）'), findsOneWidget);
      expect(find.text('归属维度（可选）'), findsNothing);
      expect(find.text('🧠 认知'), findsNothing);
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });

    testWidgets('Android 新建任务使用 Android 可读排版', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;

      await tester.pumpWidget(
        buildFxTestHost(
          home: Scaffold(
            body: SizedBox(
              width: 360,
              height: 740,
              child: buildScreen(),
            ),
          ),
        ),
      );
      await tester.pump();

      final titleInput =
          tester.widget<EditableText>(find.byType(EditableText).first);
      expect(titleInput.style.fontSize, SlowlightTypography.bodySize);
      expect(
        tester.widget<Text>(find.text('清单')).style?.fontSize,
        SlowlightTypography.fieldLabelSize,
      );
      final workChip = tester.widget<FxChoiceChip>(
        find.byType(FxChoiceChip).first,
      );
      expect(
        tester.widget<Text>(find.text(workChip.label)).style?.fontSize,
        SlowlightTypography.chipSize,
      );
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });

    testWidgets('完整创建表单从 canonical 标签仓储读取并允许多选', (tester) async {
      await tester.pumpWidget(buildFxTestHost(
        home: AddTaskScreen(
          lists: testLists,
          selectedListId: 1,
          systemTagId: 101,
          tagRepository: TagRepository(dataSource: _CanonicalTagSource()),
        ),
      ));
      await tester.pump();
      final initial = tester.widget<TagChoiceField>(find.byType(TagChoiceField));
      expect(initial.selectedTagIds, isEmpty);
      await tester.ensureVisible(find.text('#学习'));
      await tester.pump();
      await tester.tap(find.text('#学习'));
      await tester.pump();
      await tester.ensureVisible(find.text('#复盘'));
      await tester.pump();
      await tester.tap(find.text('#复盘'));
      await tester.pump();

      final field = tester.widget<TagChoiceField>(find.byType(TagChoiceField));
      expect(field.selectedTagIds, {101, 102});
      // 数值相同也不允许直接把旧 system_tag_id 当成新选中标签。
      expect(field.onMultipleChanged, isNotNull);
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });

  });
  testWidgets('P04 Windows 完整新建的遮罩/取消/返回不丢失草稿', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    tester.view.physicalSize = const Size(1050, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: Builder(
        builder: (context) => FxButton(
          label: '打开完整新建',
          onPressed: () => TaskCreateSheet.showFullCreate(
            context,
            lists: testLists,
          ),
        ),
      )),
    ));
    await tester.tap(find.text('打开完整新建'));
    await tester.pumpAndSettle();
    expect(find.byType(AddTaskScreen), findsOneWidget);
    await tester.enterText(find.byType(EditableText).first, '需要保留的草稿');
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('fx.dialog.close')), findsOneWidget);
    expect(find.byKey(const ValueKey('fx.dialog.footer')), findsOneWidget);
    // Backdrop is not a dismissal path for the desktop full editor.
    await tester.tapAt(const Offset(3, 3));
    await tester.pumpAndSettle();
    expect(find.byType(AddTaskScreen), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('fx.dialog.close')));
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的修改？'), findsOneWidget);
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(find.byType(AddTaskScreen), findsOneWidget);
    expect(tester.widget<EditableText>(find.byType(EditableText).first)
        .controller.text, '需要保留的草稿');

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的修改？'), findsOneWidget);
    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();
    expect(find.byType(AddTaskScreen), findsNothing);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

}
