import 'dart:async';
import 'package:slowlight/models/task.dart';
import 'package:slowlight/services/data_service.dart';
import 'package:slowlight/models/tag.dart';
import 'package:slowlight/repositories/tag_repository.dart';
import 'package:slowlight/services/data_source.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:slowlight/models/todo_list.dart';
import 'package:slowlight/screens/add_task_screen.dart';
import 'package:slowlight/screens/task_create_sheet.dart';
import 'package:slowlight/ui/fx.dart';
import 'package:slowlight/widgets/tag_choice_field.dart';
import 'package:slowlight/widgets/task_schedule_fields.dart';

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

class _ManyTagSource extends _CanonicalTagSource {
  @override
  Future<List<Tag>> getTags() async => [
    for (var i = 0; i < 18; i++)
      Tag(
        id: 200 + i,
        name: '标签$i',
        color: '#1890ff',
        createdAt: DateTime(2026),
      ),
  ];
}

class _FailingTagSource extends _CanonicalTagSource {
  @override
  Future<List<Tag>> getTags() async => throw StateError('tag source unavailable');
}

class _PendingTaskData implements DataService {
  final result = Completer<Task>();
  int creates = 0;

  @override
  Future<List<TodoList>> getLists() async => [];

  @override
  Future<Task> quickAddToInbox(String title, {int? systemTagId}) {
    creates++;
    return result.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TwoListData implements DataService {
  @override
  Future<List<TodoList>> getLists() async => [
    TodoList(
      id: 11,
      name: '收集箱',
      color: '#777777',
      isInbox: true,
      createdAt: DateTime(2026, 10, 1),
    ),
    TodoList(
      id: 22,
      name: '项目清单',
      color: '#3B82F6',
      createdAt: DateTime(2026, 10, 1),
    ),
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ReminderCaptureData extends _TwoListData {
  DateTime? savedDueDate;
  DateTime? savedReminderAt;
  int? savedAdvanceMinutes;
  int creates = 0;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #createTask) {
      creates++;
      savedDueDate = invocation.namedArguments[#dueDate] as DateTime?;
      savedReminderAt = invocation.namedArguments[#reminderAt] as DateTime?;
      savedAdvanceMinutes =
          invocation.namedArguments[#reminderAdvanceMinutes] as int?;
      return Future<Task>.value(Task(
        id: 42,
        listId: 11,
        title: '独立提醒任务',
        priority: 'none',
        isCompleted: false,
        createdAt: DateTime(2026, 11, 8),
      ));
    }
    return super.noSuchMethod(invocation);
  }
}

void main() {
  setUpAll(() async { await initializeDateFormatting('zh_CN'); });

  test('快捷日期按自然日计算，周一与跨年边界正确', () {
    final sunday = taskQuickDates(DateTime(2026, 12, 27));
    expect(sunday.map((v) => v.label), ['今天', '明天', '后天', '下周一']);
    expect(sunday.last.date, DateTime(2026, 12, 28));
    expect(taskQuickDates(DateTime(2026, 12, 28)).last.date, DateTime(2027, 1, 4));
    expect(taskQuickDates(DateTime(2026, 12, 31))[2].date, DateTime(2027, 1, 2));
    expect(taskQuickTimes.map((v) => formatTaskDueTime(v.$1)), ['09:00', '12:00', '14:00', '18:00', '21:00']);
  });

  testWidgets('日程快捷时间单击回填，取消其他日期保留草稿', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    DateTime? date = DateTime(2026, 12, 9);
    TimeOfDay? time = const TimeOfDay(hour: 14, minute: 20);
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: StatefulBuilder(builder: (context, refresh) => TaskScheduleFields(
        enabled: true, dueDate: date, onDateChanged: (v) => refresh(() => date = v),
        dueTime: time, onTimeChanged: (v) => refresh(() => time = v),
        repeatType: 'none', onRepeatChanged: (_) {}, selectedWeekdays: const <int>{},
        onWeekdayToggled: (_) {}, reminderAdvanceMinutes: -1, onReminderChanged: (_) {},
      ))),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('14:20'));
    await tester.pumpAndSettle();
    expect(find.text('其他时间…'), findsOneWidget);
    await tester.tap(find.text('21:00'));
    await tester.pumpAndSettle();
    expect(time, const TimeOfDay(hour: 21, minute: 0));
    final dateMenu = find.byWidgetPredicate((w) => w is FxMenu<String> &&
        w.initialValue != null && w.initialValue != '21:00');
    await tester.tap(dateMenu.first);
    await tester.pumpAndSettle();
    final previous = date;
    await tester.tap(find.text('其他日期…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(date, previous);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('P04 统一日程字段可清除已回填的日期与时间', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    DateTime? clearedDate = DateTime(2026, 11, 7);
    TimeOfDay? clearedTime = const TimeOfDay(hour: 14, minute: 20);
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: TaskScheduleFields(
        enabled: true,
        dueDate: clearedDate,
        onDateChanged: (value) => clearedDate = value,
        dueTime: clearedTime,
        onTimeChanged: (value) => clearedTime = value,
        repeatType: 'none',
        onRepeatChanged: (_) {},
        selectedWeekdays: const <int>{},
        onWeekdayToggled: (_) {},
        reminderAdvanceMinutes: 10,
        onReminderChanged: (_) {},
      )),
    ));
    await tester.pumpAndSettle();
    final clearDate = find.byWidgetPredicate(
      (widget) => widget is FxIconButton &&
          widget.tooltip == '清除到期日期',
    );
    final clearTime = find.byWidgetPredicate(
      (widget) => widget is FxIconButton &&
          widget.tooltip == '清除时间',
    );
    expect(clearDate, findsOneWidget);
    expect(clearTime, findsOneWidget);
    tester.widget<FxIconButton>(clearDate).onPressed?.call();
    tester.widget<FxIconButton>(clearTime).onPressed?.call();
    expect(clearedDate, isNull);
    expect(clearedTime, isNull);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('X02 日程提醒只有选择到期日期后才可设置，包含提前10分钟',
      (tester) async {
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: TaskScheduleFields(
        enabled: true,
        compact: true,
        dueDate: null,
        onDateChanged: (_) {},
        dueTime: null,
        onTimeChanged: (_) {},
        repeatType: 'none',
        onRepeatChanged: (_) {},
        selectedWeekdays: const <int>{},
        onWeekdayToggled: (_) {},
        reminderAdvanceMinutes: 10,
        onReminderChanged: (_) {},
      )),
    ));
    await tester.pump();
    final reminder = tester.widget<FxSelect<int>>(find.byType(FxSelect<int>));
    expect(reminder.enabled, isFalse);
    expect(reminder.value, -1);
    expect(reminder.options.map((option) => option.label),
        contains('提前 10 分钟'));
    expect(find.text('相对提醒（需到期日期）'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('X02 无到期日期仍可独立指定提醒，提交传递原始指定时间',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final data = _ReminderCaptureData();
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: Builder(
        builder: (context) => FxButton(
          label: '打开独立提醒任务',
          onPressed: () => FxSheet.show<void>(
            context: context,
            showCloseButton: false,
            padding: EdgeInsets.zero,
            builder: (_) => TaskCreateSheet(
              quickMode: true,
              defaultDueToday: false,
              dataService: data,
              tagRepository: TagRepository(dataSource: _CanonicalTagSource()),
            ),
          ),
        ),
      )),
    ));
    await tester.tap(find.text('打开独立提醒任务'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).first, '独立提醒任务');
    await tester.tap(find.text('更多设置'));
    await tester.pump(const Duration(milliseconds: 300));

    final initial = tester.widget<TaskScheduleFields>(
      find.byType(TaskScheduleFields),
    );
    expect(initial.dueDate, isNull);
    expect(initial.onCustomReminderChanged, isNotNull);
    expect(find.byKey(const ValueKey('task-reminder-custom-picker')),
        findsOneWidget);
    final expected = DateTime(2026, 12, 20, 15, 35);
    initial.onCustomReminderChanged!(expected);
    await tester.pump();
    final updated = tester.widget<TaskScheduleFields>(
      find.byType(TaskScheduleFields),
    );
    expect(updated.customReminderAt, expected);
    expect(updated.dueDate, isNull);
    final relative = tester.widget<FxSelect<int>>(
      find.byType(FxSelect<int>),
    );
    expect(relative.value, -2);
    expect(relative.enabled, isFalse);

    await tester.tap(find.byKey(const ValueKey('task-submit-mobile')));
    await tester.pumpAndSettle();
    expect(data.creates, 1);
    expect(data.savedDueDate, isNull);
    expect(data.savedReminderAt, expected);
    expect(data.savedAdvanceMinutes, 0);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('X02 指定提醒显示选中值并可独立清除',
      (tester) async {
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: TaskScheduleFields(
        enabled: true,
        dueDate: null,
        onDateChanged: (_) {},
        dueTime: null,
        onTimeChanged: (_) {},
        repeatType: 'none',
        onRepeatChanged: (_) {},
        selectedWeekdays: const <int>{},
        onWeekdayToggled: (_) {},
        reminderAdvanceMinutes: -1,
        onReminderChanged: (_) {},
        customReminderAt: DateTime(2026, 12, 20, 15, 35),
        onCustomReminderChanged: (value) {
          expect(value, isNull);
        },
      )),
    ));
    await tester.pumpAndSettle();
    expect(tester.widget<FxSelect<int>>(
      find.byType(FxSelect<int>),
    ).value, -2);
    final clear = find.byWidgetPredicate((widget) =>
        widget is FxIconButton && widget.tooltip == '清除指定提醒');
    expect(clear, findsOneWidget);
    tester.widget<FxIconButton>(clear).onPressed?.call();
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('X02 快捷任务取消到期日期，同时解除已经选中的相对提醒',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildFxTestHost(
      home: const Scaffold(body: TaskCreateSheet(quickMode: true)),
    ));
    await tester.pump();
    await tester.tap(find.text('更多设置'));
    await tester.pump(const Duration(milliseconds: 250));

    final reminder = tester.widget<FxSelect<int>>(find.byType(FxSelect<int>));
    expect(reminder.enabled, isTrue);
    reminder.onChanged!(10);
    await tester.pump();
    expect(tester.widget<FxSelect<int>>(find.byType(FxSelect<int>)).value, 10);

    await tester.ensureVisible(find.byKey(const ValueKey('task-property-date')));
    await tester.tap(find.byKey(const ValueKey('task-property-date')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('不安排日期'));
    await tester.pumpAndSettle();

    if (find.byType(TaskScheduleFields).evaluate().isEmpty) {
      await tester.tap(find.text('更多设置'));
      await tester.pump(const Duration(milliseconds: 250));
    }
    final after = tester.widget<FxSelect<int>>(find.byType(FxSelect<int>));
    expect(after.enabled, isFalse);
    expect(after.value, -1);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('X02 快捷清单选中后返回保留实际列表ID的回填',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: TaskCreateSheet(
        quickMode: true,
        dataService: _TwoListData(),
        tagRepository: TagRepository(dataSource: _CanonicalTagSource()),
      )),
    ));
    await tester.pumpAndSettle();

    const listKey = ValueKey('task-property-list');
    await tester.tap(find.byKey(listKey));
    await tester.pumpAndSettle();
    expect(find.text('选择清单'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('task-picker-option-list-22')));
    await tester.pumpAndSettle();
    expect(tester.widget<FxChip>(find.byKey(listKey)).label, '项目清单');

    await tester.tap(find.byKey(listKey));
    await tester.pumpAndSettle();
    final item = tester.widget<FxListTile>(
      find.byKey(const ValueKey('task-picker-option-list-22')),
    );
    expect(item.selected, isTrue);
    await tester.tap(find.byKey(const ValueKey('task-picker-back')));
    await tester.pumpAndSettle();
    expect(tester.widget<FxChip>(find.byKey(listKey)).label, '项目清单');
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('任务提交中返回、遮罩和关闭操作都不能丢失待确认结果', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final data = _PendingTaskData();
    await tester.pumpWidget(buildFxTestHost(home: Scaffold(body: Builder(
      builder: (context) => FxButton(label: '打开表单', onPressed: () => FxSheet.show<void>(
        context: context, showCloseButton: false, padding: EdgeInsets.zero,
        builder: (_) => TaskCreateSheet(
          quickMode: true, defaultDueToday: false, dataService: data,
          tagRepository: TagRepository(dataSource: _CanonicalTagSource()),
        ),
      )),
    ))));
    await tester.tap(find.text('打开表单'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).first, '待确认的任务');
    await tester.tap(find.byKey(const ValueKey('task-submit-mobile')));
    await tester.pump();
    expect(data.creates, 1);
    final close = tester.widget<FxIconButton>(find.ancestor(
      of: fxTooltipFinder('取消添加任务'), matching: find.byType(FxIconButton),
    ));
    expect(close.onPressed, isNull);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byType(TaskCreateSheet), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pump();
    expect(find.byType(TaskCreateSheet), findsOneWidget);
    expect(data.creates, 1);
    data.result.complete(Task(
      id: 1, listId: 1, title: '待确认的任务', priority: 'none',
      isCompleted: false, createdAt: DateTime(2026, 10, 24),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(TaskCreateSheet), findsNothing);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });
  testWidgets('Android 平板宽度超过 600dp 仍进入完整任务页面而非桌面弹窗', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(840, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final lists = [
      TodoList(id: 1, name: '工作', color: '#3B82F6', createdAt: DateTime(2026)),
    ];
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: Builder(
          builder: (context) => FxButton(
            onPressed: () {
              TaskCreateSheet.showFullCreate(context, lists: lists);
            },
            label: '打开完整表单',
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开完整表单'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(AddTaskScreen), findsOneWidget);
    expect(tester.widget<AddTaskScreen>(find.byType(AddTaskScreen)).embedded, isFalse);
    expect(find.text('新建任务'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('X01 Windows 快捷新建的系统返回与取消均保护草稿',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1000, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: Builder(
          builder: (context) => FxButton(
            label: '打开桌面快捷任务',
            onPressed: () => TaskCreateSheet.showQuickCreate(context),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开桌面快捷任务'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).first, '尚未保存的任务');
    await tester.pump();

    expect(find.byKey(const ValueKey('fx.dialog.close')), findsOneWidget);
    expect(find.byKey(const ValueKey('fx.dialog.footer')), findsOneWidget);
    // Outside taps cannot silently dispose a Windows draft.
    await tester.tapAt(const Offset(3, 3));
    await tester.pump();
    expect(find.byType(TaskCreateSheet), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的任务？'), findsOneWidget);
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(find.byType(TaskCreateSheet), findsOneWidget);
    expect(
      tester.widget<EditableText>(find.byType(EditableText).first)
          .controller.text,
      '尚未保存的任务',
    );

    await tester.tap(find.byKey(const ValueKey('fx.dialog.close')));
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的任务？'), findsOneWidget);
    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();
    expect(find.byType(TaskCreateSheet), findsNothing);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('快捷任务在原弹窗展开高级设置并保持已输入标题', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: SizedBox(
          width: 520,
          height: 640,
          child: const TaskCreateSheet(quickMode: true, desktopDialog: true),
        ),
      ),
    ));
    await tester.pump();

    await tester.enterText(find.byType(EditableText).first, '季度复盘');
    await tester.tap(find.text('更多设置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('更多设置'), findsOneWidget);
    expect(find.byType(AddTaskScreen), findsNothing);
    expect(find.byType(TaskScheduleFields), findsOneWidget);
    expect(find.text('到期日期'), findsOneWidget);
    expect(find.text('重复'), findsOneWidget);
    expect(find.text('提醒'), findsOneWidget);
    expect(find.text('季度复盘'), findsOneWidget);
    expect(find.text('添加任务'), findsOneWidget);

    await tester.tap(find.text('更多设置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(TaskScheduleFields), findsNothing);
    expect(find.text('季度复盘'), findsOneWidget);

    await tester.tap(find.text('更多设置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(TaskScheduleFields), findsOneWidget);
    expect(find.text('季度复盘'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('快捷添加任务标签默认展开且可以收起再打开', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: SizedBox(
          width: 520,
          height: 640,
          child: const TaskCreateSheet(quickMode: true, desktopDialog: true),
        ),
      ),
    ));
    await tester.pump();

    expect(find.byType(TagChoiceField), findsOneWidget);
    expect(tester.widget<TagChoiceField>(find.byType(TagChoiceField)).onMultipleChanged, isNotNull);
    expect(find.text('无标签'), findsOneWidget);
    expect(find.text('标签'), findsOneWidget);

    await tester.enterText(find.byType(EditableText).first, '整理资料');
    await tester.tap(find.text('标签'));
    await tester.pump();
    expect(find.byType(TagChoiceField), findsNothing);
    expect(find.text('标签'), findsOneWidget);

    await tester.tap(find.text('标签'));
    await tester.pump();
    expect(find.byType(TagChoiceField), findsOneWidget);
    expect(find.text('整理资料'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 四项属性为同排图标且提交按钮位于多行输入框内', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildFxTestHost(
      home: const Scaffold(
        body: TaskCreateSheet(quickMode: true),
      ),
    ));
    await tester.pump();

    for (final key in [
      'task-property-list',
      'task-property-date',
      'task-property-priority',
      'task-property-tag',
    ]) {
      expect(find.byKey(ValueKey(key)), findsOneWidget);
    }
    expect(find.byType(TagChoiceField), findsNothing);
    expect(find.text('无标签'), findsNothing);
    expect(find.text('更多设置'), findsOneWidget);
    expect(find.text('添加任务'), findsWidgets);
    final input = tester.widget<FxInput>(find.byType(FxInput).first);
    expect(input.minLines, 2);
    expect(input.maxLines, 6);
    expect(input.textInputAction, TextInputAction.newline);

    final list = tester.getTopLeft(find.byKey(const ValueKey('task-property-list')));
    final date = tester.getTopLeft(find.byKey(const ValueKey('task-property-date')));
    final priority = tester.getTopLeft(find.byKey(const ValueKey('task-property-priority')));
    final tag = tester.getTopLeft(find.byKey(const ValueKey('task-property-tag')));
    expect(list.dy, closeTo(date.dy, 1));
    expect(priority.dy, closeTo(tag.dy, 1));
    expect(priority.dy, closeTo(date.dy, 1));

    final inputRect = tester.getRect(find.byType(FxInput).first);
    final actionRect = tester.getRect(find.byKey(const ValueKey('task-submit-mobile')));
    expect(actionRect.right, lessThan(inputRect.right));
    expect(actionRect.bottom, lessThan(inputRect.bottom));
    expect(actionRect.top, greaterThan(inputRect.top));
    expect(actionRect.center.dy, closeTo(tag.dy + 22, 2));
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 空标题禁用发送，输入后启用', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildFxTestHost(
      home: const Scaffold(body: TaskCreateSheet(quickMode: true)),
    ));
    await tester.pump();
    final submit = find.byKey(const ValueKey('task-submit-mobile'));
    expect(tester.widget<FxIconButton>(submit).onPressed, isNull);
    await tester.enterText(find.byType(EditableText).first, '填写任务');
    await tester.pump();
    expect(tester.widget<FxIconButton>(submit).onPressed, isNotNull);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 320dp 窄屏操作与发送按钮保持同排对齐', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildFxTestHost(
      home: const Scaffold(body: TaskCreateSheet(quickMode: true)),
    ));
    await tester.pump();
    final iconRect = tester.getRect(find.byKey(const ValueKey('task-property-tag')));
    final actionRect = tester.getRect(find.byKey(const ValueKey('task-submit-mobile')));
    final inputRect = tester.getRect(find.byType(FxInput).first);
    expect(actionRect.center.dy, closeTo(iconRect.center.dy, 1));
    expect(actionRect.bottom, lessThan(inputRect.bottom));
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 四项属性使用原业务状态，选择后立即回填', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildFxTestHost(
      home: const Scaffold(body: TaskCreateSheet(quickMode: true)),
    ));
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('task-property-priority')));
    await tester.pumpAndSettle();
    expect(find.text('设置优先级'), findsOneWidget);
    await tester.tap(find.text('重要 · 紧急'));
    await tester.pumpAndSettle();
    final priority = tester.widget<FxChip>(
      find.byKey(const ValueKey('task-property-priority')),
    );
    expect(priority.label, '高');
    expect(priority.foregroundColor, AppTheme.priorityUrgentImportant);

    await tester.tap(find.byKey(const ValueKey('task-property-date')));
    await tester.pumpAndSettle();
    expect(find.text('安排日期'), findsOneWidget);
    await tester.tap(find.text('不安排日期'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<FxIconButton>(find.byKey(const ValueKey('task-property-date'))).tooltip,
      '日期：未安排',
    );

    await tester.tap(find.text('更多设置'));
    await tester.pump(const Duration(milliseconds: 250));
    final schedule = tester.widget<TaskScheduleFields>(find.byType(TaskScheduleFields));
    expect(schedule.compact, isTrue);
    expect(schedule.dueDate, isNull);
    expect(find.text('更多设置'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 标签优先双列、多选回填并保留任务草稿', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: TaskCreateSheet(
        quickMode: true,
        tagRepository: TagRepository(dataSource: _CanonicalTagSource()),
      )),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).first, '网格标签测试');
    final submit = find.byKey(const ValueKey('task-submit-mobile'));
    expect(tester.widget<FxIconButton>(submit).onPressed, isNotNull);

    await tester.tap(find.byKey(const ValueKey('task-property-tag')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('task-picker-grid')), findsOneWidget);
    expect(find.byKey(const ValueKey('task-picker-list')), findsNothing);

    const first = ValueKey('task-picker-option-tag-101');
    const second = ValueKey('task-picker-option-tag-102');
    final firstPos = tester.getTopLeft(find.byKey(first));
    final secondPos = tester.getTopLeft(find.byKey(second));
    expect(firstPos.dy, closeTo(secondPos.dy, 1));
    expect(firstPos.dx, lessThan(secondPos.dx));

    await tester.tap(find.byKey(first));
    await tester.pump();
    await tester.tap(find.byKey(second));
    await tester.pump();
    expect(tester.widget<FxListTile>(find.byKey(first)).selected, isTrue);
    expect(tester.widget<FxListTile>(find.byKey(second)).selected, isTrue);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(tester.widget<FxChip>(
      find.byKey(const ValueKey('task-property-tag')),
    ).label, '2 个标签');
    expect(tester.widget<EditableText>(find.byType(EditableText).first)
        .controller.text, '网格标签测试');
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 标签超过八项仍使用双列滚动，不撑大弹层', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(393, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: TaskCreateSheet(
        quickMode: true,
        tagRepository: TagRepository(dataSource: _ManyTagSource()),
      )),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('task-property-tag')));
    await tester.pumpAndSettle();
    const gridKey = ValueKey('task-picker-grid');
    expect(find.byKey(gridKey), findsOneWidget);
    expect(find.byKey(const ValueKey('task-picker-list')), findsNothing);
    final scroll = find.descendant(
      of: find.byKey(gridKey),
      matching: find.byType(Scrollable),
    ).first;
    await tester.drag(find.byKey(gridKey), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(tester.state<ScrollableState>(scroll).position.pixels, greaterThan(0));
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 日期短选项采用双列网格，点击后即时回填', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildFxTestHost(
      home: const Scaffold(body: TaskCreateSheet(quickMode: true)),
    ));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('task-property-date')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('task-picker-grid')), findsOneWidget);
    expect(find.byKey(const ValueKey('task-picker-list')), findsNothing);
    final today = tester.getTopLeft(
      find.byKey(const ValueKey('task-picker-option-date-1')),
    );
    final tomorrow = tester.getTopLeft(
      find.byKey(const ValueKey('task-picker-option-date-3')),
    );
    expect(today.dy, closeTo(tomorrow.dy, 1));
    expect(today.dx, lessThan(tomorrow.dx));

    await tester.tap(find.byKey(const ValueKey('task-picker-option-date-3')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<FxChip>(
        find.byKey(const ValueKey('task-property-date')),
      ).label,
      '明天',
    );
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 大字体选择器退回单列并保持可选', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildFxTestHost(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(2),
        ),
        child: child!,
      ),
      home: const Scaffold(body: TaskCreateSheet(quickMode: true)),
    ));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('task-property-priority')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('task-picker-grid')), findsNothing);
    expect(find.byKey(const ValueKey('task-picker-list')), findsOneWidget);
    for (final label in const [
      '重要 · 紧急',
      '重要 · 不紧急',
      '不重要 · 紧急',
      '不重要 · 不紧急',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('完整新建任务默认选择真正的收集箱', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final lists = [
      TodoList(id: 1, name: '工作', color: '#3B82F6', createdAt: DateTime(2026)),
      TodoList(id: 2, name: '收集箱', color: '#909399',
          isInbox: true, createdAt: DateTime(2026)),
    ];
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: Builder(
          builder: (context) => FxButton(
            label: '完整添加',
            onPressed: () => TaskCreateSheet.showFullCreate(
              context, lists: lists,
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('完整添加'));
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate((widget) =>
        widget is FxChoiceChip &&
        widget.label.contains('收集箱') && widget.selected,
      ),
      findsOneWidget,
    );
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 日期弹层新增明天并能选择、关闭不改变选择', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildFxTestHost(
      home: const Scaffold(body: TaskCreateSheet(quickMode: true)),
    ));
    await tester.pump();
    const dateKey = ValueKey('task-property-date');
    await tester.tap(find.byKey(dateKey));
    await tester.pumpAndSettle();
    expect(find.text('今天'), findsOneWidget);
    expect(find.text('明天'), findsOneWidget);
    expect(find.text('选择其他日期'), findsOneWidget);

    await tester.tap(find.text('明天'));
    await tester.pumpAndSettle();
    expect(tester.widget<FxChip>(find.byKey(dateKey)).label, '明天');

    await tester.tap(find.byKey(dateKey));
    await tester.pumpAndSettle();
    final tomorrow = tester.widget<FxListTile>(
      find.ancestor(
        of: find.text('明天'),
        matching: find.byType(FxListTile),
      ).first,
    );
    expect(tomorrow.selected, isTrue);
    expect(find.byType(TaskCreateSheet), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('task-picker-back')));
    await tester.pumpAndSettle();
    expect(find.text('安排日期'), findsNothing);
    expect(tester.widget<FxChip>(find.byKey(dateKey)).label, '明天');
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 选择器与日历均在同一个弹层内切换', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: Builder(
          builder: (context) => FxButton(
            label: '打开快捷添加',
            onPressed: () => TaskCreateSheet.showQuickCreate(context),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开快捷添加'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('task-property-date')));
    await tester.pumpAndSettle();
    expect(find.byType(TaskCreateSheet), findsOneWidget);
    expect(fxSheetSurfaceFinder(), findsOneWidget);
    expect(find.text('安排日期'), findsOneWidget);
    expect(find.byKey(const ValueKey('task-picker-back')), findsOneWidget);
    await tester.tap(find.text('选择其他日期'));
    await tester.pumpAndSettle();
    expect(find.text('选择日期'), findsOneWidget);
    expect(find.byType(FxCalendar<Object>), findsOneWidget);
    expect(find.byType(TaskCreateSheet), findsOneWidget);
    expect(fxSheetSurfaceFinder(), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('安排日期'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('添加任务'), findsWidgets);
    expect(find.byKey(const ValueKey('task-property-date')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 优先级选择使用项目统一颜色而不是新建独立颜色', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildFxTestHost(
      home: const Scaffold(body: TaskCreateSheet(quickMode: true)),
    ));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('task-property-priority')));
    await tester.pumpAndSettle();

    FxListTile row(String label) => tester.widget<FxListTile>(
      find.ancestor(
        of: find.text(label),
        matching: find.byType(FxListTile),
      ).first,
    );
    expect(find.byKey(const ValueKey('task-picker-list')), findsOneWidget);
    expect(find.byKey(const ValueKey('task-picker-grid')), findsNothing);
    expect(row('重要 · 紧急').iconColor, AppTheme.priorityUrgentImportant);
    expect(row('重要 · 不紧急').iconColor, AppTheme.priorityImportant);
    expect(row('不重要 · 紧急').iconColor, AppTheme.priorityUrgent);
    expect(row('不重要 · 不紧急').iconColor, isNull);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 快捷添加任务自动聚焦，点击选项能收起键盘且保留标题', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildFxTestHost(
      home: const Scaffold(
        body: TaskCreateSheet(quickMode: true),
      ),
    ));
    await tester.pump();

    final input = tester.widget<FxInput>(find.byType(FxInput).first);
    expect(input.autofocus, isTrue);
    expect(input.onPressedOutside, isNotNull);

    final editable = find.byType(EditableText).first;
    expect(tester.widget<EditableText>(editable).focusNode.hasFocus, isTrue);

    await tester.tap(editable);
    await tester.pump();
    expect(tester.widget<EditableText>(editable).focusNode.hasFocus, isTrue);
    await tester.enterText(editable, '买一本书\n记录原因');
    final originalController = tester.widget<EditableText>(editable).controller;

    await tester.tap(find.byKey(const ValueKey('task-property-tag')));
    await tester.pump();
    expect(find.text('选择标签'), findsOneWidget);
    expect(originalController.text, '买一本书\n记录原因');
    await tester.tap(find.text('无标签').last);
    await tester.pump();
    // 多选页保持打开，用户明确点击「完成」才返回编辑器。
    expect(find.text('选择标签'), findsOneWidget);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(find.byType(EditableText).first)
        .controller, same(originalController));
    expect(originalController.text, '买一本书\n记录原因');

    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 拖动表单时保留输入焦点', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildFxTestHost(
      home: const Scaffold(
        body: TaskCreateSheet(quickMode: true),
      ),
    ));
    await tester.pump();

    final scroller = find.byType(SingleChildScrollView).first;
    final scrollWidget = tester.widget<SingleChildScrollView>(scroller);
    expect(scrollWidget.physics, isA<AlwaysScrollableScrollPhysics>());
    expect(
      scrollWidget.keyboardDismissBehavior,
      ScrollViewKeyboardDismissBehavior.manual,
    );

    final editable = find.byType(EditableText).first;
    await tester.tap(editable);
    await tester.pump();
    expect(tester.widget<EditableText>(editable).focusNode.hasFocus, isTrue);

    await tester.drag(scroller, const Offset(0, -100));
    await tester.pump();
    expect(tester.widget<EditableText>(editable).focusNode.hasFocus, isTrue);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('实际 Android 底部弹层在键盘开合和滚动时保留输入状态', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: Builder(
          builder: (context) => FxButton(
            label: '打开快捷添加',
            onPressed: () => TaskCreateSheet.showQuickCreate(context),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开快捷添加'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.byType(TaskCreateSheet), findsOneWidget);

    // 弹层及输入区共用 20dp 栅格，四项工具和提交均在单一输入框内。
    final sheetRect = tester.getRect(find.byType(TaskCreateSheet));
    final titleRect = tester.getRect(find.text('添加任务').first);
    final inputRect = tester.getRect(find.byType(FxInput).first);
    final listRect = tester.getRect(
      find.byKey(const ValueKey('task-property-list')),
    );
    final actionsRect = tester.getRect(find.byKey(const ValueKey('task-submit-mobile')));
    expect(titleRect.left - sheetRect.left, closeTo(20, 1));
    final closeRect = tester.getRect(fxTooltipFinder('取消添加任务'));
    expect(titleRect.top - sheetRect.top, greaterThanOrEqualTo(20));
    expect(titleRect.center.dy, closeTo(closeRect.center.dy, 1));
    expect(inputRect.left - sheetRect.left, closeTo(20, 1));
    expect(listRect.left, greaterThan(inputRect.left));
    expect(actionsRect.right, lessThan(inputRect.right));
    expect(actionsRect.bottom, lessThan(inputRect.bottom));

    // 日期展示文字与语义蓝色，第四象限仍是灰色图标。
    final dateChip = tester.widget<FxChip>(
      find.byKey(const ValueKey('task-property-date')),
    );
    final priorityButton = tester.widget<FxIconButton>(
      find.byKey(const ValueKey('task-property-priority')),
    );
    expect(dateChip.label, '今天');
    expect(dateChip.foregroundColor, AppTheme.info);
    expect(priorityButton.tooltip, '优先级：不重要 · 不紧急');

    final editable = find.byType(EditableText).first;
    expect(tester.widget<EditableText>(editable).focusNode.hasFocus, isTrue);

    await tester.tap(editable);
    await tester.pump();
    expect(tester.widget<EditableText>(editable).focusNode.hasFocus, isTrue);
    await tester.enterText(editable, '键盘开合保留标题');
    final editorState = tester.state(find.byType(TaskCreateSheet));
    final focusNode = tester.widget<EditableText>(editable).focusNode;
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.pumpAndSettle();
    expect(tester.state(find.byType(TaskCreateSheet)), same(editorState));
    expect(focusNode.hasFocus, isTrue);
    expect(tester.widget<EditableText>(editable).controller.text, '键盘开合保留标题');
    await tester.drag(find.byType(SingleChildScrollView).first, const Offset(0, -120));
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);
    tester.view.viewInsets = const FakeViewPadding();
    await tester.pumpAndSettle();
    expect(tester.state(find.byType(TaskCreateSheet)), same(editorState));
    expect(focusNode.hasFocus, isTrue);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(TaskCreateSheet), findsNothing);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Windows 快捷任务仍默认聚焦标题以便快速输入', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await tester.pumpWidget(buildFxTestHost(
      home: const Scaffold(
        body: SizedBox(
          width: 520,
          height: 640,
          child: TaskCreateSheet(quickMode: true, desktopDialog: true),
        ),
      ),
    ));
    await tester.pump();

    expect(tester.widget<FxInput>(find.byType(FxInput).first).autofocus, isTrue);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 超短屏展开后可滚动且保留输入框内提交入口', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 440);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildFxTestHost(
      home: const Scaffold(
        body: TaskCreateSheet(quickMode: true),
      ),
    ));
    await tester.pump();
    await tester.tap(find.text('更多设置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(TaskScheduleFields), findsOneWidget);
    expect(tester.widget<TaskScheduleFields>(find.byType(TaskScheduleFields)).compact, isTrue);
    expect(find.text('更多设置'), findsOneWidget);
    final scroll = find.byType(SingleChildScrollView).first;
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: scroll, matching: find.byType(Scrollable)).first,
    );
    expect(scrollable.position.maxScrollExtent, greaterThan(0));
    await tester.drag(scroll, const Offset(0, -260));
    await tester.pump();
    expect(scrollable.position.pixels, greaterThan(0));
    expect(find.text('更多设置'), findsOneWidget);
    expect(find.text('添加任务'), findsWidgets);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 大字体下紧凑日程网格自动回退单列', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildFxTestHost(
      home: MediaQuery(
        data: const MediaQueryData(
          size: Size(360, 740),
          textScaler: TextScaler.linear(2),
        ),
        child: const Scaffold(body: TaskCreateSheet(quickMode: true)),
      ),
    ));
    await tester.pump();
    await tester.tap(find.text('更多设置'));
    await tester.pump(const Duration(milliseconds: 250));

    final fields = tester.widget<TaskScheduleFields>(find.byType(TaskScheduleFields));
    expect(fields.compact, isTrue);
    expect(find.text('到期日期'), findsOneWidget);
    expect(find.text('时间'), findsOneWidget);
    // 双列宽度不足时自动退为单列，不截断字段标题。
    expect(
      tester.getTopLeft(find.text('时间')).dy,
      greaterThan(tester.getTopLeft(find.text('到期日期')).dy),
    );
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('X02 每周选日切换到其他重复频率后清理旧星期', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildFxTestHost(
      home: const Scaffold(body: TaskCreateSheet(quickMode: true)),
    ));
    await tester.pump();
    await tester.tap(find.text('更多设置'));
    await tester.pump(const Duration(milliseconds: 250));

    tester.widget<FxSelect<String>>(find.byType(FxSelect<String>))
        .onChanged!('weekly');
    await tester.pump();
    final monday = find.byWidgetPredicate(
      (widget) => widget is FxChoiceChip && widget.label == '一',
    );
    await tester.ensureVisible(monday);
    await tester.tap(monday);
    await tester.pump();
    expect(tester.widget<TaskScheduleFields>(find.byType(TaskScheduleFields))
        .selectedWeekdays, contains(1));

    tester.widget<FxSelect<String>>(find.byType(FxSelect<String>))
        .onChanged!('monthly');
    await tester.pump();
    final fields = tester.widget<TaskScheduleFields>(find.byType(TaskScheduleFields));
    expect(fields.repeatType, 'monthly');
    expect(fields.selectedWeekdays, isEmpty);
    expect(formatTaskRepeatDays(fields.repeatType, fields.selectedWeekdays), '');
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });


  testWidgets('Windows 标签加载失败说明与重试入口左对齐', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: TaskCreateSheet(
          quickMode: true,
          desktopDialog: true,
          dataService: _TwoListData(),
          tagRepository: TagRepository(dataSource: _FailingTagSource()),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final message = find.text('标签加载失败，可重试；不选标签仍可创建任务。');
    expect(message, findsOneWidget);
    expect(tester.widget<Text>(message).textAlign, TextAlign.start);
    final notice = tester.widget<Column>(
      find.byKey(const ValueKey('task-tag-load-notice')),
    );
    expect(notice.crossAxisAlignment, CrossAxisAlignment.start);
    expect(find.byKey(const ValueKey('task-picker-retry-tags')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  test('快捷与完整表单复用相同的日程存储规则', () {
    expect(formatTaskDueTime(const TimeOfDay(hour: 9, minute: 5)), '09:05');
    expect(formatTaskRepeatDays('weekly', {3, 1}), '1,3');
    expect(formatTaskRepeatDays('daily', {3, 1}), '');
    expect(
      buildTaskReminderAt(
        dueDate: DateTime(2026, 10, 19),
        dueTime: const TimeOfDay(hour: 10, minute: 0),
        advanceMinutes: 15,
      ),
      DateTime(2026, 10, 19, 9, 45),
    );
  });

  group('TaskCreateSheet', () {
    test('快速创建默认使用第四象限并安排到今天', () {
      const sheet = TaskCreateSheet(quickMode: true);

      expect(sheet.initialPriority, 'none');
      expect(sheet.defaultDueToday, isTrue);
    });

    test('四象限入口可以预设优先级且不强制安排到今天', () {
      const sheet = TaskCreateSheet(
        quickMode: true,
        initialPriority: 'important',
        defaultDueToday: false,
      );

      expect(sheet.initialPriority, 'important');
      expect(sheet.defaultDueToday, isFalse);
    });
  });

  testWidgets('Android 快捷标签连续多选后点击完成返回编辑器', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: TaskCreateSheet(
          quickMode: true,
          systemTagId: 101,
          tagRepository: TagRepository(dataSource: _CanonicalTagSource()),
        ),
      ),
    ));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('task-property-tag')));
    await tester.pump();
    await tester.tap(find.text('#学习'));
    await tester.pump();
    expect(find.text('选择标签'), findsOneWidget);
    await tester.tap(find.text('#复盘'));
    await tester.pump();
    final first = tester.widget<FxListTile>(
      find.byKey(const ValueKey('task-picker-option-tag-101')),
    );
    final second = tester.widget<FxListTile>(
      find.byKey(const ValueKey('task-picker-option-tag-102')),
    );
    expect(first.selected, isTrue);
    expect(second.selected, isTrue);
    await tester.tap(find.text('完成'));
    await tester.pump();
    expect(find.text('2 个标签'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

}
