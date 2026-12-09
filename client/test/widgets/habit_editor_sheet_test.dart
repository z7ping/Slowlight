import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slowlight/services/data_mode_manager.dart';
import 'package:slowlight/models/tag.dart';
import 'package:slowlight/repositories/tag_repository.dart';
import 'package:slowlight/widgets/tag_picker.dart';
import 'package:slowlight/ui/fx.dart';
import 'package:slowlight/widgets/habit_editor_dialog.dart';

import '../support/fx_test_host.dart';
import '../helpers/isolated_test_db.dart';

class _HabitTagFixture extends TagRepository {
  @override
  Future<List<Tag>> getTags() async => [
    Tag(id: 810, name: '读书', color: '#0075de', createdAt: DateTime(2026)),
    Tag(id: 811, name: '学习', color: '#52c41a', createdAt: DateTime(2026)),
  ];
}

void main() {
  setUpAll(() async {
    await useIsolatedTestDb('habit_editor_sheet');
    SharedPreferences.setMockInitialValues({'data_mode': 'local'});
    FlutterSecureStorage.setMockInitialValues({});
    await DataModeManager().setLocal();
  });
  testWidgets('Android habit editor opens a single sheet and cancels safely',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: Builder(
          builder: (context) => FxButton(
            label: '打开习惯编辑',
            onPressed: () => unawaited(HabitEditorDialog.show(context)),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开习惯编辑'));
    await tester.pumpAndSettle();

    expect(fxSheetSurfaceFinder(), findsOneWidget);
    expect(fxDialogSurfaceFinder(), findsOneWidget);
    expect(find.text('添加习惯'), findsOneWidget);
    final help = find.byKey(const ValueKey('habit-editor-record-help'));
    expect(help, findsOneWidget);
    expect(tester.getSize(help).height, greaterThanOrEqualTo(44));
    expect(find.text('习惯记录说明'), findsNothing);
    await tester.tap(help);
    await tester.pumpAndSettle();
    expect(find.text('习惯记录说明'), findsOneWidget);
    expect(find.textContaining('计数型始终填写实际次数'), findsOneWidget);
    expect(find.byKey(const ValueKey('fx.dialog.body.scroll')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('fx.dialog.close')));
    await tester.pumpAndSettle();
    expect(find.text('习惯记录说明'), findsNothing);
    expect(find.text('创建习惯'), findsOneWidget);
    final footer = find.byKey(const ValueKey('habit-editor-mobile-footer'));
    expect(footer, findsOneWidget);
    final cancel = find.descendant(
      of: footer,
      matching: find.widgetWithText(FxButton, '取消'),
    );
    final submit = find.descendant(
      of: footer,
      matching: find.widgetWithText(FxButton, '创建习惯'),
    );
    expect(cancel, findsOneWidget);
    expect(submit, findsOneWidget);
    // V3 high fidelity keeps two full-width touch targets in a 5:7 ratio.
    final ratio = tester.getSize(submit).width / tester.getSize(cancel).width;
    expect(ratio, closeTo(1.4, 0.02));
    expect(tester.getSize(cancel).height, greaterThanOrEqualTo(44));
    expect(tester.getSize(submit).height, greaterThanOrEqualTo(44));
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(HabitEditorDialog), findsNothing);
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 200% 字号下习惯操作保持 5:7 同排且主操作避让键盘', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildFxTestHost(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: const TextScaler.linear(2),
        ),
        child: child!,
      ),
      home: Scaffold(
          body: Builder(
        builder: (context) => FxButton(
          label: '打开习惯编辑大字',
          onPressed: () => unawaited(HabitEditorDialog.show(context)),
        ),
      )),
    ));
    await tester.tap(find.text('打开习惯编辑大字'));
    await tester.pumpAndSettle();
    final footer = find.byKey(const ValueKey('habit-editor-mobile-footer'));
    final cancel = find.descendant(
      of: footer,
      matching: find.widgetWithText(FxButton, '取消'),
    );
    final save = find.byKey(const ValueKey('habit-editor-primary-action'));
    expect(footer, findsOneWidget);
    expect(cancel, findsOneWidget);
    expect(save, findsOneWidget);
    expect(tester.getSize(save).width / tester.getSize(cancel).width,
        closeTo(1.4, 0.08));
    expect(
        (tester.getRect(save).center.dy - tester.getRect(cancel).center.dy)
            .abs(),
        lessThan(28));
    expect(tester.getSize(cancel).height, greaterThanOrEqualTo(44));
    expect(tester.getSize(save).height, greaterThanOrEqualTo(44));

    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.pumpAndSettle();
    expect(tester.getBottomRight(save).dy, lessThanOrEqualTo(800 - 280 + 1));
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Windows habit editor continues to use a dialog', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: Builder(
          builder: (context) => FxButton(
            label: '打开习惯编辑',
            onPressed: () => unawaited(HabitEditorDialog.show(context)),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开习惯编辑'));
    await tester.pumpAndSettle();

    expect(fxDialogSurfaceFinder(), findsWidgets);
    expect(fxSheetSurfaceFinder(), findsNothing);
    final close = find.byKey(const ValueKey('fx.dialog.close'));
    expect(close, findsOneWidget);
    expect(tester.getSize(close).width, closeTo(30, 1));
    expect(find.text('创建习惯'), findsOneWidget);
    expect(
        find.byKey(const ValueKey('habit-editor-mobile-footer')), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await disposeFxTestHost(tester);
  });

  testWidgets('V3 多选标签浮窗完成后保留选择，父 Sheet 不关闭',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: Builder(
        builder: (context) => FxButton(
          label: '打开标签习惯',
          onPressed: () => unawaited(HabitEditorDialog.show(context,
            tagRepository: _HabitTagFixture())),
        ),
      )),
    ));
    await tester.tap(find.text('打开标签习惯'));
    await tester.pumpAndSettle();
    final trigger = find.byKey(const ValueKey('habit-editor-tags-menu'));
    expect(trigger, findsOneWidget);
    expect(find.byType(TagPicker), findsNothing);
    await tester.ensureVisible(trigger);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    final surface = find.byKey(const ValueKey('fx.menu.surface'));
    expect(surface, findsOneWidget);
    final first = find.descendant(of: surface, matching: find.text('#读书'));
    final second = find.descendant(of: surface, matching: find.text('#学习'));
    await tester.ensureVisible(first);
    await tester.tap(first);
    await tester.pumpAndSettle();
    await tester.ensureVisible(second);
    await tester.tap(second);
    await tester.pumpAndSettle();
    expect(surface, findsOneWidget);
    await tester.tap(find.descendant(of: surface, matching: find.text('完成')));
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
    expect(find.byType(HabitEditorDialog), findsOneWidget);
    expect(find.descendant(of: trigger, matching: find.text('#读书、#学习')), findsOneWidget);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    final picker = tester.widget<TagPicker>(find.byType(TagPicker));
    expect(picker.selectedTags.map((tag) => tag.id).toSet(), {810, 811});
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
    expect(find.byType(HabitEditorDialog), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });
}
