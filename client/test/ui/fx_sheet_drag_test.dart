import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slowlight/models/task.dart';
import 'package:slowlight/models/habit.dart';
import 'package:slowlight/models/todo_list.dart';
import 'package:slowlight/ui/fx.dart';
import 'package:slowlight/services/data_mode_manager.dart';
import 'package:slowlight/widgets/habit_editor_dialog.dart';
import 'package:slowlight/widgets/habit_checkin_dialog.dart';
import 'package:slowlight/widgets/reflection_composer.dart';
import 'package:slowlight/widgets/task_detail_sheet.dart';

import '../support/fx_test_host.dart';
import '../helpers/isolated_test_db.dart';

void main() {
  setUpAll(() async {
    await useIsolatedTestDb('fx_sheet_drag');
    SharedPreferences.setMockInitialValues({'data_mode': 'local'});
    FlutterSecureStorage.setMockInitialValues({});
    await DataModeManager().setLocal();
  });
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.android);
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  testWidgets('Android FxSheet 标题与说明统一左对齐', (tester) async {
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: Builder(
          builder: (context) => FxButton(
            label: '打开设置',
            onPressed: () => unawaited(FxSheet.show<void>(
              context: context,
              title: const Text('设置标题'),
              description: const Text('这是一段说明文字'),
              builder: (_) => const SizedBox(
                height: 120,
                child: Text('设置内容'),
              ),
            )),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('打开设置'));
    await tester.pumpAndSettle();

    final sheet = fxSheetSurface(tester);
    expect(sheet.titleTextAlign, TextAlign.start);
    expect(sheet.descriptionTextAlign, TextAlign.start);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('X15 Android 减少动态效果时 Sheet 回弹及键盘避让使用 0ms',
      (tester) async {
    tester.view.physicalSize = const Size(390, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildFxTestHost(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: child!,
      ),
      home: Scaffold(body: Builder(
        builder: (context) => FxButton(
          label: '打开可编辑表单',
          onPressed: () => unawaited(FxSheet.show<void>(
            context: context,
            isDismissible: false,
            onDismissRequested: () async {},
            builder: (_) => const SizedBox(
              height: 180,
              child: Center(child: Text('原型表单')),
            ),
          )),
        ),
      )),
    ));
    await tester.tap(find.text('打开可编辑表单'));
    await tester.pumpAndSettle();
    final surface = fxSheetSurfaceFinder();
    expect(surface, findsOneWidget);
    final keyboard = find.ancestor(
      of: surface,
      matching: find.byType(AnimatedPadding),
    );
    expect(keyboard, findsNothing);
    final drag = find.ancestor(
      of: find.byKey(const ValueKey('fx.sheet.dragHandle')),
      matching: find.byType(AnimatedContainer),
    );
    expect(tester.widget<AnimatedContainer>(drag.first).duration,
        Duration.zero);
    final content = find.text('原型表单');
    final original = tester.getRect(content);
    tester.view.viewInsets = const FakeViewPadding(bottom: 240);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    expect(tester.getRect(content).bottom, closeTo(original.bottom - 240, 1));
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('普通移动 Sheet 的显式引导线和 16dp 顶角与原型一致',
      (tester) async {
    tester.view.physicalSize = const Size(390, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: Builder(
        builder: (context) => FxButton(
          label: '打开选项',
          onPressed: () => unawaited(FxSheet.show<void>(
            context: context,
            showDragHandle: true,
            builder: (_) => const SizedBox(
              height: 180,
              child: Center(child: Text('可安全关闭的选项')),
            ),
          )),
        ),
      )),
    ));
    await tester.tap(find.text('打开选项'));
    await tester.pumpAndSettle();
    final grip = find.byKey(const ValueKey('fx.sheet.visualHandle'));
    expect(grip, findsOneWidget);
    expect(tester.getSize(grip).height, 24);
    final sheet = fxSheetSurface(tester);
    expect(
      sheet.radius,
      const BorderRadius.vertical(top: Radius.circular(SlowlightRadius.xl)),
    );
    expect(sheet.removeBorderRadiusWhenTiny, isFalse);
    expect(sheet.gap, 0);
    // Inspect the final ShadDialog painted surface, not only Sheet.radius.
    final roundedSurface = find.descendant(
      of: fxDialogSurfaceFinder(),
      matching: find.byWidgetPredicate((widget) =>
          widget is DecoratedBox &&
          widget.decoration is BoxDecoration &&
          (widget.decoration as BoxDecoration).borderRadius ==
              const BorderRadius.vertical(
                top: Radius.circular(SlowlightRadius.xl),
              )),
    );
    expect(roundedSurface, findsOneWidget);
    expect(sheet.draggable, isFalse);
    expect(tester.widgetList<ModalBarrier>(find.byType(ModalBarrier))
        .any((barrier) => barrier.color == SlowlightSemanticColor.sheetBarrier), isTrue);
    await tester.drag(find.text('可安全关闭的选项'), const Offset(0, 170));
    await tester.pumpAndSettle();
    expect(grip, findsOneWidget);
    await tester.drag(grip, const Offset(0, 170));
    await tester.pumpAndSettle();
    expect(grip, findsNothing);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('UI-16/17 固定 Sheet 页尾在长正文滚动与 IME 后仍可操作',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: Builder(
        builder: (context) => FxButton(
          label: '打开长表单',
          onPressed: () => unawaited(FxSheet.show<void>(
            context: context,
            title: const Text('编辑内容'),
            showCloseButton: false,
            showDragHandle: true,
            builder: (_) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < 50; i++)
                  SizedBox(height: 44, child: Text('正文项目 $i')),
              ],
            ),
            footerBuilder: (ctx) => FxButton(
              label: '完成',
              expanded: true,
              onPressed: () => Navigator.of(ctx).pop(),
            ),
          )),
        ),
      )),
    ));
    await tester.tap(find.text('打开长表单'));
    await tester.pumpAndSettle();
    final body = find.byKey(const ValueKey('fx.sheet.body.scroll'));
    final footer = find.byKey(const ValueKey('fx.sheet.footer'));
    final title = find.text('编辑内容');
    final headerRect = tester.getRect(title);
    final footerRect = tester.getRect(footer);
    await tester.drag(body, const Offset(0, -220));
    await tester.pumpAndSettle();
    expect(tester.getRect(title), headerRect);
    expect(tester.getRect(footer), footerRect);
    tester.view.viewInsets = const FakeViewPadding(bottom: 250);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(tester.getBottomRight(footer).dy, lessThanOrEqualTo(551));
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(footer, findsNothing);
    await disposeFxTestHost(tester);
  });

  testWidgets('受保护 Sheet：24dp 可见手柄，44dp 下拉起始区，不吞点击',
      (tester) async {
    tester.view.physicalSize = const Size(390, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    var dismissCount = 0;
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: Builder(
        builder: (context) => FxButton(
          label: '打开紧凑手柄',
          onPressed: () => unawaited(FxSheet.show<void>(
            context: context,
            isDismissible: false,
            onDismissRequested: () async {
              dismissCount++;
              Navigator.of(context, rootNavigator: true).pop();
            },
            builder: (_) => const SizedBox(
              height: 180,
              child: Center(child: Text('不会因轻触关闭')),
            ),
          )),
        ),
      )),
    ));
    await tester.tap(find.text('打开紧凑手柄'));
    await tester.pumpAndSettle();

    final grip = find.byKey(const ValueKey('fx.sheet.dragHandle'));
    expect(grip, findsOneWidget);
    expect(tester.getSize(grip).height, 24);

    // 24dp painted strip + 20dp invisible extension below it.
    final extended = tester.getTopLeft(grip) +
        Offset(tester.getSize(grip).width / 2, 36);
    await tester.tapAt(extended);
    await tester.pumpAndSettle();
    expect(dismissCount, 0);
    expect(grip, findsOneWidget);

    final drag = await tester.startGesture(extended);
    await drag.moveBy(const Offset(0, 170));
    await drag.up();
    await tester.pumpAndSettle();
    expect(dismissCount, 1);
    expect(grip, findsNothing);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('明确隐藏引导线的受保护表单仍禁止整面拖拽', (tester) async {
    tester.view.physicalSize = const Size(390, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: Builder(
        builder: (context) => FxButton(
          label: '打开无引导线表单',
          onPressed: () => unawaited(FxSheet.show<void>(
            context: context,
            showDragHandle: false,
            draggable: true,
            isDismissible: false,
            onDismissRequested: () async {},
            builder: (_) => const SizedBox(
              height: 180,
              child: Center(child: Text('含未保存内容')),
            ),
          )),
        ),
      )),
    ));
    await tester.tap(find.text('打开无引导线表单'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('fx.sheet.dragHandle')), findsNothing);
    expect(find.byKey(const ValueKey('fx.sheet.visualHandle')), findsNothing);
    final sheet = fxSheetSurface(tester);
    expect(sheet.draggable, isFalse);
    expect(sheet.removeBorderRadiusWhenTiny, isFalse);
    expect(
      sheet.radius,
      const BorderRadius.vertical(top: Radius.circular(SlowlightRadius.xl)),
    );
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('统一引导线：轻拖回弹，长拖请求退出；内容滑动不能关闭',
      (tester) async {
    tester.view.physicalSize = const Size(390, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var closeRequests = 0;
    BuildContext? activeContext;
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: Builder(
        builder: (context) => FxButton(
          label: '打开表单',
          onPressed: () => unawaited(FxSheet.show<void>(
            context: context,
            isDismissible: false,
            draggable: false,
            showCloseButton: false,
            onDismissRequested: () async {
              closeRequests++;
              if (activeContext?.mounted ?? false) {
                Navigator.of(activeContext!).pop();
              }
            },
            builder: (sheetContext) {
              activeContext = sheetContext;
              return SizedBox(
                height: 260,
                child: SingleChildScrollView(
                  child: Column(children: [
                    for (var i = 0; i < 12; i++)
                      SizedBox(height: 44, child: Text('内容 $i')),
                  ]),
                ),
              );
            },
          )),
        ),
      )),
    ));
    await tester.tap(find.text('打开表单'));
    await tester.pumpAndSettle();
    final handle = find.byKey(const ValueKey('fx.sheet.dragHandle'));
    expect(handle, findsOneWidget);
    await tester.drag(find.text('内容 0'), const Offset(0, -90));
    await tester.pumpAndSettle();
    expect(closeRequests, 0);

    await tester.drag(handle, const Offset(0, 26));
    await tester.pumpAndSettle();
    expect(closeRequests, 0);
    expect(handle, findsOneWidget);

    await tester.drag(handle, const Offset(0, 175));
    await tester.pumpAndSettle();
    expect(closeRequests, 1);
    expect(handle, findsNothing);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('观察 Sheet 下拉后走现有未保存草稿确认', (tester) async {
    tester.view.physicalSize = const Size(390, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: Builder(
        builder: (context) => FxButton(
          label: '记录观察',
          onPressed: () => unawaited(ReflectionComposer.show(
            context,
            entryType: 'observation',
          )),
        ),
      )),
    ));
    await tester.tap(find.text('记录观察'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).first, '保留观察草稿');
    await tester.drag(
      find.byKey(const ValueKey('fx.sheet.dragHandle')),
      const Offset(0, 170),
    );
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的观察？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('保留观察草稿'), findsOneWidget);
    expect(find.text('保存观察'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('任务 Sheet 下拉复用已有草稿确认，不直接提交或丢稿', (tester) async {
    tester.view.physicalSize = const Size(390, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final now = DateTime.now();
    final lists = [
      TodoList(id: 1, name: '收集箱', color: '#1890ff', createdAt: now),
    ];
    final task = Task(
      id: 0, listId: 1, title: '', priority: 'none',
      isCompleted: false, createdAt: now,
    );
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: Builder(
        builder: (context) => FxButton(
          label: '打开任务',
          onPressed: () => unawaited(TaskDetailSheet.show(
            context,
            task: task,
            lists: lists,
            isCreating: true,
            onChanged: () {},
          )),
        ),
      )),
    ));
    await tester.tap(find.text('打开任务'));
    await tester.pumpAndSettle();
    final grip = find.byKey(const ValueKey('fx.sheet.dragHandle'));
    final heading = find.descendant(
      of: find.byType(TaskDetailSheet),
      matching: find.text('添加任务'),
    ).first;
    expect(tester.getTopLeft(heading).dy - tester.getBottomLeft(grip).dy,
        lessThanOrEqualTo(24));
    final input = find.descendant(
      of: find.byKey(const ValueKey('task.detail.title')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(input, '未保存的新任务');
    await tester.drag(
      find.byKey(const ValueKey('fx.sheet.dragHandle')),
      const Offset(0, 170),
    );
    await tester.pumpAndSettle();
    expect(find.text('放弃新建任务？'), findsOneWidget);
    await tester.tap(find.text('继续编辑'));
    await tester.pumpAndSettle();
    expect(find.text('未保存的新任务'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('习惯 Sheet 模板改变后，拖动关闭必须确认', (tester) async {
    tester.view.physicalSize = const Size(390, 880);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: Builder(
        builder: (context) => FxButton(
          label: '打开习惯',
          onPressed: () => unawaited(HabitEditorDialog.show(context)),
        ),
      )),
    ));
    await tester.tap(find.text('打开习惯'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).first, '调整中的习惯');
    await tester.drag(
      find.byKey(const ValueKey('fx.sheet.dragHandle')),
      const Offset(0, 170),
    );
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的习惯？'), findsOneWidget);
    await tester.tap(find.text('继续编辑'));
    await tester.pumpAndSettle();
    expect(find.text('调整中的习惯'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('习惯打卡 Sheet 下拉保留未保存的备注', (tester) async {
    tester.view.physicalSize = const Size(390, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final habit = Habit(
      id: 1,
      userId: 1,
      name: '每日阅读',
      icon: '📚',
      color: '#1890ff',
      frequency: 'daily',
      checkedToday: false,
      createdAt: DateTime.now(),
    );
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: Builder(
        builder: (context) => FxButton(
          label: '记录习惯',
          onPressed: () => unawaited(HabitCheckinDialog.show(context, habit: habit)),
        ),
      )),
    ));
    await tester.tap(find.text('记录习惯'));
    await tester.pumpAndSettle();
    // The check-in footer stays compact like the canonical V3 editor;
    // avoid wrapping Cancel above a full-width primary button.
    final footer = find.byKey(const ValueKey('habit-checkin-mobile-footer'));
    final cancel = find.descendant(
      of: footer, matching: find.widgetWithText(FxButton, '取消'));
    final submit = find.byKey(const ValueKey('habit-checkin-primary-action'));
    expect(footer, findsOneWidget);
    expect(cancel, findsOneWidget);
    expect(submit, findsOneWidget);
    expect(
      tester.getSize(submit).width / tester.getSize(cancel).width,
      closeTo(1.5, 0.02),
    );
    expect(tester.getSize(cancel).height, greaterThanOrEqualTo(44));
    expect(tester.getSize(cancel).height, tester.getSize(submit).height);
    await tester.enterText(find.byType(EditableText).first, '未保存的打卡说明');
    await tester.drag(
      find.byKey(const ValueKey('fx.sheet.dragHandle')),
      const Offset(0, 170),
    );
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的记录？'), findsOneWidget);
    await tester.tap(find.text('继续编辑'));
    await tester.pumpAndSettle();
    expect(find.text('未保存的打卡说明'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 320dp/200% 字号习惯打卡按钮有空间时同行且键盘可达',
      (tester) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final habit = Habit(
      id: 5,
      userId: 1,
      name: '每天写一点阅读笔记',
      icon: '📚',
      color: '#1890ff',
      frequency: 'daily',
      checkedToday: false,
      createdAt: DateTime(2026, 11, 7),
    );
    await tester.pumpWidget(buildFxTestHost(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: const TextScaler.linear(2),
        ),
        child: child!,
      ),
      home: Scaffold(body: Builder(
        builder: (context) => FxButton(
          label: '打开大字打卡',
          onPressed: () => unawaited(HabitCheckinDialog.show(context, habit: habit)),
        ),
      )),
    ));
    await tester.tap(find.text('打开大字打卡'));
    await tester.pumpAndSettle();
    final footer = find.byKey(const ValueKey('habit-checkin-mobile-footer'));
    final cancel = find.descendant(
      of: footer, matching: find.widgetWithText(FxButton, '取消'),
    );
    final submit = find.byKey(const ValueKey('habit-checkin-primary-action'));
    expect(footer, findsOneWidget);
    expect(cancel, findsOneWidget);
    expect(submit, findsOneWidget);
    expect(tester.getSize(submit).width / tester.getSize(cancel).width,
        closeTo(1.5, 0.02));
    expect(tester.getCenter(submit).dy, closeTo(tester.getCenter(cancel).dy, 1));
    expect(tester.getTopLeft(submit).dx, greaterThan(tester.getTopRight(cancel).dx));
    expect(tester.getRect(submit).right, lessThanOrEqualTo(320));
    expect(tester.getSize(submit).height, greaterThanOrEqualTo(44));

    tester.view.viewInsets = const FakeViewPadding(bottom: 250);
    await tester.pumpAndSettle();
    expect(tester.getBottomRight(submit).dy, lessThanOrEqualTo(800 - 250 + 1));
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('短确认沿用紧凑对话框，不存在可拖动引导线', (tester) async {
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: Builder(
        builder: (context) => FxButton(
          label: '删除确认',
          onPressed: () => unawaited(FxDialog.confirm(
            context: context,
            title: '确认删除？',
            content: '这项操作不可撤销。',
            destructive: true,
          )),
        ),
      )),
    ));
    await tester.tap(find.text('删除确认'));
    await tester.pumpAndSettle();
    expect(find.text('确认删除？'), findsOneWidget);
    expect(find.byKey(const ValueKey('fx.sheet.dragHandle')), findsNothing);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });
}
