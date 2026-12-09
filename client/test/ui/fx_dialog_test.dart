import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/ui/fx.dart';

import '../support/fx_test_host.dart';

void main() {
  testWidgets('UI-32 空白说明不产生弹窗副标题', (tester) async {
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: Builder(builder: (context) => FxButton(
        label: '打开帮助',
        onPressed: () async {
          await FxDialog.show<void>(
            context: context, title: '帮助', description: '   ',
            child: const Text('真实帮助内容'),
          );
        },
      ))),
    ));
    await tester.tap(find.text('打开帮助'));
    await tester.pumpAndSettle();
    expect(fxDialogSurface(tester).description, isNull);
    expect(find.text('真实帮助内容'), findsOneWidget);
    await disposeFxTestHost(tester);
  });

  Widget buildHost() {
    return buildFxTestHost(
      home: Builder(
        builder: (context) => Scaffold(
          body: FxButton(
            label: '打开弹窗',
            onPressed: () => unawaited(FxDialog.confirm(
              context: context,
              title: '删除任务',
              content: '确定删除吗？',
              confirmText: '删除',
              destructive: true,
            )),
          ),
        ),
      ),
    );
  }

  testWidgets('Windows FxDialog 使用 UI-14 标题、宽度、圆角和唯一关闭按钮', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    await tester.pumpWidget(buildHost());
    final barrierBaseline = find.byType(ModalBarrier).evaluate().length;

    await tester.tap(find.text('打开弹窗'));
    await tester.pumpAndSettle();

    final barriers = tester.widgetList<ModalBarrier>(find.byType(ModalBarrier));
    expect(find.byType(ModalBarrier), findsNWidgets(barrierBaseline + 1));
    expect(
      barriers.any((barrier) => barrier.color == FxDialog.barrierColor),
      isTrue,
    );

    final dialog = fxDialogSurface(tester);
    expect(
      find.ancestor(
        of: fxDialogSurfaceFinder(),
        matching: find.byType(SafeArea),
      ),
      findsOneWidget,
    );
    expect(dialog.constraints?.minWidth, SlowlightDialogWidth.confirm);
    expect(dialog.constraints?.maxWidth, SlowlightDialogWidth.confirm);
    expect(dialog.radius, BorderRadius.circular(SlowlightRadius.lg));
    expect(dialog.padding, EdgeInsets.zero);
    expect(find.byKey(const ValueKey('fx.dialog.footer')), findsOneWidget);
    expect(dialog.closeIconPosition?.top, SlowlightSpacing.md);
    expect(dialog.closeIconPosition?.right, SlowlightSpacing.xxxl);
    expect(dialog.removeBorderRadiusWhenTiny, isFalse);
    expect(dialog.closeIcon, isA<FxIconButton>());
    expect(find.byKey(const ValueKey('fx.dialog.close')), findsOneWidget);
    final closeSurface = fxIconButtonSurface(tester);
    expect(closeSurface.width, SlowlightDialogCloseButton.size);
    expect(closeSurface.height, SlowlightDialogCloseButton.size);
    final title = tester.widget<Text>(find.text('删除任务'));
    final description = tester.widget<Text>(find.text('确定删除吗？'));
    expect(title.style?.fontSize, SlowlightTypography.desktopDialogTitleSize);
    expect(title.style?.fontWeight, FontWeight.w600);
    expect(
      description.style?.fontSize,
      SlowlightTypography.desktopSecondarySize,
    );
    expect(description.style?.fontWeight, FontWeight.w400);
    for (final label in ['取消', '删除']) {
      expect(tester.widget<Text>(find.text(label)).style?.fontSize,
          SlowlightTypography.desktopButtonSize);
    }

    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();

    expect(find.text('删除任务'), findsNothing);
    expect(find.byType(ModalBarrier), findsNWidgets(barrierBaseline));
    await disposeFxTestHost(tester);
  });

  testWidgets('UI-14 正文独立滚动，标题与操作区位置不变', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: Builder(
          builder: (context) => FxButton(
            label: '打开滚动弹窗',
            onPressed: () async {
              await FxDialog.show<void>(
                context: context,
                title: '长内容弹窗',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: List.generate(
                    60,
                    (index) => Text('正文项目 ${index + 1}'),
                  ),
                ),
                footerBuilder: (dialogContext) => FxDialogActions(
                  actions: [
                    FxButton(
                      label: '关闭正文',
                      onPressed: () async {
                        await Navigator.of(dialogContext).maybePop();
                      },
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开滚动弹窗'));
    await tester.pumpAndSettle();
    final title = find.byKey(const ValueKey('fx.dialog.title'));
    final footer = find.byKey(const ValueKey('fx.dialog.footer'));
    final body = find.byKey(const ValueKey('fx.dialog.body.scroll'));
    expect(title, findsOneWidget);
    expect(footer, findsOneWidget);
    expect(body, findsOneWidget);
    final titleRect = tester.getRect(title);
    final footerRect = tester.getRect(footer);
    expect(titleRect.height, greaterThanOrEqualTo(
      SlowlightDialogCloseButton.size + SlowlightSpacing.md * 2,
    ));
    expect(footerRect.height, greaterThanOrEqualTo(
      SlowlightControlSize.button + SlowlightSpacing.md * 2 + 1,
    ));
    expect(titleRect.top, greaterThanOrEqualTo(SlowlightSpacing.xxxl));
    expect(footerRect.bottom, lessThanOrEqualTo(600 - SlowlightSpacing.xxxl));
    final position = tester.state<ScrollableState>(
      find.descendant(of: body, matching: find.byType(Scrollable)),
    ).position;
    expect(position.maxScrollExtent, greaterThan(0));
    await tester.drag(body, const Offset(0, -240));
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(0));
    expect(tester.getRect(title), titleRect);
    expect(tester.getRect(footer), footerRect);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('关闭正文'));
    await tester.pumpAndSettle();
    expect(title, findsNothing);
    await disposeFxTestHost(tester);
  });

  testWidgets('UI-15 公共 X 遵守现有 PopScope，不直接绕过退出保护',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    var requests = 0;
    StateSetter? updateGuard;
    var canClose = false;
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: Builder(
          builder: (context) => FxButton(
            label: '打开受保护弹窗',
            onPressed: () async {
              await FxDialog.show<void>(
                context: context,
                title: '未保存的草稿',
                barrierDismissible: false,
                fixedBody: true,
                child: StatefulBuilder(
                  builder: (_, setState) {
                    updateGuard = setState;
                    return PopScope<void>(
                      canPop: canClose,
                      onPopInvokedWithResult: (didPop, _) {
                        if (!didPop) requests++;
                      },
                      child: const Text('草稿内容'),
                    );
                  },
                ),
              );
            },
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开受保护弹窗'));
    await tester.pumpAndSettle();
    final close = find.byKey(const ValueKey('fx.dialog.close'));
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(requests, 1);
    expect(find.text('草稿内容'), findsOneWidget);
    updateGuard!(() => canClose = true);
    await tester.pump();
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(requests, 1);
    expect(find.text('草稿内容'), findsNothing);
    expect(find.text('打开受保护弹窗'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('FxDialog fullTask 变体使用 680dp 标准宽度', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: Builder(
          builder: (context) => FxButton(
            label: '打开完整任务弹窗',
            onPressed: () {
              FxDialog.show<void>(
                context: context,
                title: '任务详情',
                variant: FxDialogVariant.fullTask,
                child: const Text('任务内容'),
              );
            },
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开完整任务弹窗'));
    await tester.pumpAndSettle();
    expect(fxDialogSurface(tester).constraints?.maxWidth,
        SlowlightDialogWidth.fullTask);
    await tester.tap(find.byKey(const ValueKey('fx.dialog.close')));
    await tester.pumpAndSettle();
    await disposeFxTestHost(tester);
  });

  testWidgets('Android 草稿确认采用左 40% 放弃、右 60% 继续编辑', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    bool? discarded;
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: Builder(builder: (context) => FxButton(
          label: '编辑草稿',
          onPressed: () {
            unawaited(FxDialog.confirm(
              context: context,
              title: '放弃未保存的修改？',
              content: '退出后草稿不会保存。',
              confirmText: '放弃修改',
              destructive: true,
              draftDiscard: true,
            ).then((value) => discarded = value));
          },
        )),
      ),
    ));

    await tester.tap(find.text('编辑草稿'));
    await tester.pumpAndSettle();

    final discard = find.byKey(const ValueKey('fx.dialog.discardDraft'));
    final keep = find.byKey(const ValueKey('fx.dialog.keepEditing'));
    expect(find.byKey(const ValueKey('fx.dialog.draftActions')), findsOneWidget);
    expect(discard, findsOneWidget);
    expect(keep, findsOneWidget);
    expect(tester.widget<FxButton>(discard).variant, FxButtonVariant.outline);
    expect(tester.widget<FxButton>(keep).variant, FxButtonVariant.primary);
    final left = tester.getRect(discard);
    final right = tester.getRect(keep);
    expect(left.right, lessThan(right.left));
    expect(left.width / right.width, closeTo(2 / 3, .02));
    expect(left.height, greaterThanOrEqualTo(44));
    expect(right.height, greaterThanOrEqualTo(44));
    final dialog = fxDialogSurface(tester);
    expect(dialog.removeBorderRadiusWhenTiny, isFalse);
    expect(dialog.radius,
        const BorderRadius.all(Radius.circular(SlowlightRadius.xl)));

    await tester.tap(find.text('继续编辑'));
    await tester.pumpAndSettle();
    expect(discarded, isFalse);
    expect(find.text('放弃未保存的修改？'), findsNothing);

    await tester.tap(find.text('编辑草稿'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();
    expect(discarded, isTrue);
    await disposeFxTestHost(tester);
  });


  testWidgets('Android 数据模式确认使用左 40% 取消、右 60% 确认', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    bool? confirmed;
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: Builder(
          builder: (context) => FxButton(
            label: '切换数据模式',
            onPressed: () {
              unawaited(FxDialog.confirm(
                context: context,
                title: '切换为本地数据？',
                content: '仅改变数据来源，不自动迁移或删除记录。',
                confirmText: '确认切换',
                mobilePairedActions: true,
                supportingText: '不会自动迁移、合并或删除记录。',
              ).then((value) => confirmed = value));
            },
          ),
        ),
      ),
    ));

    Future<void> open() async {
      await tester.tap(find.text('切换数据模式'));
      await tester.pumpAndSettle();
    }

    await open();
    final cancel = find.byKey(const ValueKey('fx.dialog.cancel'));
    final confirm = find.byKey(const ValueKey('fx.dialog.confirm'));
    expect(find.byKey(const ValueKey('fx.dialog.pairedActions')),
        findsOneWidget);
    expect(find.text('不会自动迁移、合并或删除记录。'), findsOneWidget);
    expect(tester.widget<FxButton>(cancel).variant, FxButtonVariant.outline);
    expect(tester.widget<FxButton>(confirm).variant, FxButtonVariant.primary);
    final left = tester.getRect(cancel);
    final right = tester.getRect(confirm);
    expect(left.right, lessThan(right.left));
    expect(left.width / right.width, closeTo(2 / 3, .02));
    expect(left.height, greaterThanOrEqualTo(44));
    expect(right.height, greaterThanOrEqualTo(44));
    expect(fxDialogSurface(tester).closeIcon,
        isA<SizedBox>());

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(confirmed, isFalse);

    await open();
    await tester.tap(find.text('确认切换'));
    await tester.pumpAndSettle();
    expect(confirmed, isTrue);
    await disposeFxTestHost(tester);
  });

  testWidgets('Windows 草稿确认仍使用原有桌面危险确认布局', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: Builder(builder: (context) => FxButton(
          label: '编辑草稿',
          onPressed: () => unawaited(FxDialog.confirm(
            context: context,
            title: '放弃未保存的修改？',
            content: '未保存内容将丢失。',
            confirmText: '放弃修改',
            destructive: true,
            draftDiscard: true,
          )),
        )),
      ),
    ));

    await tester.tap(find.text('编辑草稿'));
    await tester.pumpAndSettle();
    final dialog = fxDialogSurface(tester);
    expect(dialog.constraints?.maxWidth, SlowlightDialogWidth.confirm);
    expect(dialog.scrollable, isFalse);
    expect(dialog.radius, BorderRadius.circular(SlowlightRadius.lg));
    expect(dialog.padding, EdgeInsets.zero);
    expect(find.byKey(const ValueKey('fx.dialog.footer')), findsOneWidget);
    expect(dialog.closeIconPosition?.top, SlowlightSpacing.md);
    expect(dialog.closeIconPosition?.right, SlowlightSpacing.xxxl);
    expect(find.byKey(const ValueKey('fx.dialog.close')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('fx.dialog.close')));
    await tester.pumpAndSettle();
    expect(find.text('编辑草稿'), findsOneWidget);
    expect(find.text('放弃未保存的修改？'), findsNothing);
    await tester.tap(find.text('编辑草稿'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('fx.dialog.draftActions')), findsNothing);
    expect(find.text('取消'), findsOneWidget);
    expect(find.text('放弃修改'), findsOneWidget);
    final discard = find.widgetWithText(FxButton, '放弃修改');
    expect(tester.widget<FxButton>(discard).variant, FxButtonVariant.destructive);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await disposeFxTestHost(tester);
  });

  testWidgets('Android FxDialog 使用 Android 语义排版', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    await tester.pumpWidget(buildHost());
    await tester.tap(find.text('打开弹窗'));
    await tester.pumpAndSettle();

    final dialog = fxDialogSurface(tester);
    expect(dialog.radius, BorderRadius.circular(SlowlightRadius.xl));
    expect(dialog.scrollable, isFalse);
    expect(dialog.closeIcon, isA<SizedBox>());
    expect(dialog.titleTextAlign, TextAlign.start);
    expect(dialog.descriptionTextAlign, TextAlign.start);

    expect(
      tester.widget<Text>(find.text('删除任务')).style?.fontSize,
      SlowlightTypography.cardTitleSize,
    );
    expect(
      tester.widget<Text>(find.text('确定删除吗？')).style?.fontSize,
      SlowlightTypography.secondarySize,
    );
    expect(
      tester.widget<Text>(find.text('删除')).style?.fontSize,
      SlowlightTypography.buttonSize,
    );

    // A short confirmation uses its visible Cancel action, not a second X.
    expect(fxDialogSurface(tester).closeIcon,
        isA<SizedBox>());

    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    await disposeFxTestHost(tester);
  });

  testWidgets('Android FxDialog.show 标题与说明左对齐', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(
        body: Builder(
          builder: (context) => FxButton(
            label: '打开带说明弹窗',
            onPressed: () => unawaited(FxDialog.show<void>(
              context: context,
              title: '弹窗标题',
              description: '这是一段辅助说明',
              child: const SizedBox(height: 80, child: Text('弹窗内容')),
            )),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('打开带说明弹窗'));
    await tester.pumpAndSettle();
    final dialog = fxDialogSurface(tester);
    expect(dialog.titleTextAlign, TextAlign.start);
    expect(dialog.descriptionTextAlign, TextAlign.start);
    expect(tester.takeException(), isNull);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    await disposeFxTestHost(tester);
  });

  testWidgets('UI-15 Escape requests the protected top dialog and never completes its parent',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    BuildContext? parentContext;
    var requests = 0;
    bool? parentResult;
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: Builder(
        builder: (context) => FxButton(
          label: '打开受保护编辑器',
          onPressed: () async {
            parentResult = await FxDialog.show<bool>(
              context: context,
              title: '受保护编辑器',
              barrierDismissible: false,
              child: Builder(builder: (ctx) {
                parentContext = ctx;
                return PopScope<bool>(
                  canPop: false,
                  onPopInvokedWithResult: (didPop, _) {
                    if (didPop) return;
                    FxDialog.requestDismiss(ctx, onDismissRequested: () async {
                      requests++;
                      final discard = await FxDialog.confirm(
                        context: ctx,
                        title: '放弃本次编辑？',
                        content: '保留或放弃当前草稿。',
                        cancelText: '继续编辑',
                        confirmText: '放弃修改',
                        destructive: true,
                        barrierDismissible: false,
                      );
                      if (discard == true) FxDialog.finish<bool>(ctx, false);
                    });
                  },
                  child: Focus(
                    autofocus: true,
                    child: const Text('当前草稿'),
                  ),
                );
              }),
            );
          },
        ),
      )),
    ));
    await tester.tap(find.text('打开受保护编辑器'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(requests, 1);
    expect(find.text('放弃本次编辑？'), findsOneWidget);
    expect(FxDialog.finish<bool>(parentContext!, true), isFalse);
    expect(parentResult, isNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('放弃本次编辑？'), findsNothing);
    expect(find.text('当前草稿'), findsOneWidget);
    expect(parentResult, isNull);
    await tester.tap(find.byKey(const ValueKey('fx.dialog.close')));
    await tester.pumpAndSettle();
    expect(requests, 2);
    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();
    expect(parentResult, isFalse);
    expect(find.text('当前草稿'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('UI-15 Android Back first dismisses IME, then requests the draft guard',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var requests = 0;
    await tester.pumpWidget(buildFxTestHost(
      home: Scaffold(body: Builder(
        builder: (context) => FxButton(
          label: '打开带草稿表单',
          onPressed: () => unawaited(FxDialog.show<void>(
            context: context,
            title: '带草稿表单',
            barrierDismissible: false,
            child: Builder(builder: (ctx) => PopScope<void>(
              canPop: false,
              onPopInvokedWithResult: (didPop, _) {
                if (!didPop) FxDialog.requestDismiss(ctx,
                  fromBack: true,
                  onDismissRequested: () async { requests++; },
                );
              },
              child: const FxInput(autofocus: true),
            )),
          )),
        ),
      )),
    ));
    await tester.tap(find.text('打开带草稿表单'));
    await tester.pumpAndSettle();
    final input = find.byType(EditableText);
    await tester.showKeyboard(input);
    await tester.enterText(input, '未保存内容');
    tester.view.viewInsets = const FakeViewPadding(bottom: 240);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(requests, 0);
    expect(find.text('带草稿表单'), findsOneWidget);
    expect(tester.widget<EditableText>(input).controller.text, '未保存内容');
    expect(tester.widget<EditableText>(input).focusNode.hasFocus, isFalse);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(requests, 1);
    expect(find.text('带草稿表单'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });


}
