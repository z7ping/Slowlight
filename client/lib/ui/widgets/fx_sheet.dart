import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../color_tokens.dart';
import '../layout_tokens.dart';
import 'fx_dialog.dart';
import 'fx_icon_button.dart';

/// Slowlight 统一 Sheet 入口。
///
/// 业务代码不直接调用 Material showModalBottomSheet。这里保留既有调用常见参数，
/// 由 Fx 层映射到 shadcn_ui，避免迁移时改变业务语义。
abstract final class FxSheet {
  static Future<T?> show<T>({
    required BuildContext context,
    required WidgetBuilder builder,
    Widget? title,
    Widget? description,
    List<Widget> actions = const [],
    // Opt-in only for content without an existing scroll/footer owner.
    bool fixedBody = false,
    WidgetBuilder? footerBuilder,
    ShadSheetSide side = ShadSheetSide.bottom,
    bool dismissible = true,
    bool? isDismissible,
    bool useRootNavigator = false,
    bool draggable = true,
    bool? enableDrag,
    /// Mobile bottom sheets only drag from the grip region. Explicitly hiding
    /// the handle disables dragging; guarded editors may opt in via their callback.
    bool? showDragHandle,
    /// Invoked by a gesture starting in the top 44dp grip region. The owner
    /// decides whether a dirty draft may close; never pop behind its back.
    Future<void> Function()? onDismissRequested,
    bool showCloseButton = true,
    bool isScrollControlled = true,
    /// Follow the platform IME insets without an additional tween.
    /// Useful for an autofocus editor while its bottom sheet is entering.
    bool animateKeyboardInsets = false,
    bool scrollable = false,
    bool useSafeArea = false,
    BoxConstraints? constraints,
    EdgeInsets? padding,
    // Managed body only: compact calendar gutters preserve seven 44dp targets.
    EdgeInsets? managedBodyPadding,
    Color? backgroundColor,
    Color? barrierColor,
    String? barrierLabel,
    ShapeBorder? shape,
    RouteSettings? routeSettings,
    Offset? anchorPoint,
  }) {
    assert(footerBuilder == null || actions.isEmpty);
    final effectiveDismissible = isDismissible ?? dismissible;
    // An existing business guard owns dismissal; never let a barrier bypass it.
    final barrierCanDismiss = effectiveDismissible && onDismissRequested == null;
    final managedBody = fixedBody || footerBuilder != null;
    final effectiveDraggable = enableDrag ?? draggable;
    // Keep the render anchor stable across sheet rebuilds (e.g. keyboard).
    final gripRegionKey = GlobalKey();
    final closeButtonKey = GlobalKey();
    double dragDistance = 0;
    bool dragging = false;
    bool dismissPending = false;
    int? activePointer;
    double startY = 0;
    double startX = 0;
    VelocityTracker? tracker;
    BorderRadius? radius;
    if (shape is RoundedRectangleBorder && shape.borderRadius is BorderRadius) {
      radius = shape.borderRadius as BorderRadius;
    }

    Widget buildContent(BuildContext sheetContext) {
        final platform = Theme.of(sheetContext).platform;
        final mobileBottom = side == ShadSheetSide.bottom &&
            (platform == TargetPlatform.android ||
             platform == TargetPlatform.iOS);
        final hasDismissGuard = onDismissRequested != null;
        final handleOnly = mobileBottom &&
            (showDragHandle ?? (hasDismissGuard || effectiveDraggable)) &&
            (hasDismissGuard || (effectiveDraggable && effectiveDismissible));

        Future<void> requestDismiss() async {
          if (dismissPending || !sheetContext.mounted ||
              ModalRoute.of(sheetContext)?.isCurrent != true) return;
          dismissPending = true;
          try {
            await FxDialog.requestDismiss(
              sheetContext,
              onDismissRequested: onDismissRequested,
            );
          } finally {
            dismissPending = false;
          }
        }
        final reduceMotion = MediaQuery.disableAnimationsOf(sheetContext);
        final viewInsets = MediaQuery.viewInsetsOf(sheetContext);
        final insetPadding = switch (side) {
          ShadSheetSide.bottom => EdgeInsets.only(bottom: viewInsets.bottom),
          ShadSheetSide.top => EdgeInsets.only(top: viewInsets.top),
          ShadSheetSide.left => EdgeInsets.only(left: viewInsets.left),
          ShadSheetSide.right => EdgeInsets.only(right: viewInsets.right),
        };

        Widget content = builder(sheetContext);
        if (useSafeArea) content = SafeArea(child: content);
        if (managedBody) {
          content = SingleChildScrollView(
            key: const ValueKey('fx.sheet.body.scroll'),
            primary: false,
            padding: managedBodyPadding ?? const EdgeInsets.all(SlowlightSpacing.xxxl),
            child: content,
          );
        }
        Widget? buildTitle(Widget? grip) {
          final heading = title == null ? null : (managedBody
              ? Padding(
                  padding: EdgeInsets.fromLTRB(
                    SlowlightSpacing.xxxl,
                    SlowlightSpacing.md,
                    SlowlightSpacing.xxxl + (showCloseButton
                        ? SlowlightControlSize.minTouchTarget + SlowlightSpacing.md
                        : 0),
                    SlowlightSpacing.md,
                  ),
                  child: title,
                )
              : title);
          if (grip == null) return heading;
          if (heading == null) return grip;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [grip, heading],
          );
        }

        // ShadSheet's native drag wrapper used to impose the short-sheet
        // height ratio. Preserve that constraint when replacing its drag.
        final availableHeight = (MediaQuery.sizeOf(sheetContext).height -
            viewInsets.vertical).clamp(0.0, double.infinity).toDouble();
        final effectiveConstraints = mobileBottom && !isScrollControlled
            ? (constraints ?? const BoxConstraints()).enforce(
                BoxConstraints(maxHeight: availableHeight * 9 / 16),
              )
            : constraints;
        Widget buildSheet(Widget? grip) => ShadSheet(
          closeIcon: showCloseButton ? FxIconButton(
            key: closeButtonKey,
            icon: LucideIcons.x,
            tooltip: '关闭',
            onPressed: requestDismiss,
          ) : const SizedBox.shrink(),
          // Use the compact visual grip as the header; only its top 44dp
          // gesture band may request dismissal, leaving the body scrollable.
          title: buildTitle(grip),
          description: description == null || !managedBody ? description : Padding(
            padding: const EdgeInsets.symmetric(horizontal: SlowlightSpacing.xxxl),
            child: description,
          ),
          titleTextAlign: TextAlign.start,
          descriptionTextAlign: TextAlign.start,
          actions: footerBuilder == null ? actions : [
            Container(
              key: const ValueKey('fx.sheet.footer'),
              width: double.infinity,
              decoration: BoxDecoration(border: Border(top: BorderSide(
                color: Theme.of(sheetContext).colorScheme.outlineVariant,
              ))),
              padding: const EdgeInsets.symmetric(
                horizontal: SlowlightSpacing.xxxl,
                vertical: SlowlightSpacing.md,
              ),
              child: SafeArea(top: false, child: Builder(builder: footerBuilder)),
            ),
          ],
          actionsAxis: footerBuilder == null ? null : Axis.vertical,
          actionsMainAxisSize: footerBuilder == null ? null : MainAxisSize.min,
          actionsVerticalDirection: footerBuilder == null ? null : VerticalDirection.down,
          expandActionsWhenTiny: footerBuilder == null ? null : false,
          // Grip already occupies the header slot; add no duplicate gap.
          gap: grip != null || managedBody ? 0 : null,
          constraints: effectiveConstraints,
          padding: managedBody ? EdgeInsets.zero : padding,
          radius: mobileBottom
              ? const BorderRadius.vertical(top: Radius.circular(SlowlightRadius.xl))
              : radius,
          backgroundColor: backgroundColor,
          // ShadDialog otherwise strips the painted radius below 640dp.
          removeBorderRadiusWhenTiny: mobileBottom ? false : null,
          draggable: mobileBottom ? false : effectiveDraggable && !hasDismissGuard,
          isScrollControlled: isScrollControlled,
          enterDuration: reduceMotion ? Duration.zero : const Duration(milliseconds: 250),
          exitDuration: reduceMotion ? Duration.zero : const Duration(milliseconds: 200),
          scrollable: managedBody ? false : scrollable,
          child: content,
        );

        // Compact 24dp visual strip, 36x4dp indicator; drag starts remain
        // 44dp tall without allocating a 44dp header above the content.
        Widget gripIndicator({Key? key}) => SizedBox(
          key: key,
          width: double.infinity,
          height: SlowlightSheetGrip.height,
          child: Center(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Theme.of(sheetContext).colorScheme.outlineVariant,
                borderRadius: BorderRadius.circular(SlowlightSheetGrip.lineHeight),
              ),
              child: const SizedBox(
                width: SlowlightSheetGrip.lineWidth,
                height: SlowlightSheetGrip.lineHeight,
              ),
            ),
          ),
        );

        Widget sheet;
        if (!handleOnly) {
          sheet = buildSheet(null);
        } else {
          sheet = StatefulBuilder(
            builder: (context, setDragState) {
              void reset() {
                activePointer = null;
                tracker = null;
                if (!dragging && dragDistance == 0) return;
                setDragState(() {
                  dragging = false;
                  dragDistance = 0;
                });
              }

              final grip = Semantics(
                label: '下滑关闭弹窗',
                button: true,
                // Accessibility dismissal follows the original draft guard.
                onTap: requestDismiss,
                child: SizedBox(
                  key: gripRegionKey,
                  child: gripIndicator(
                    key: ValueKey(hasDismissGuard
                        ? 'fx.sheet.dragHandle' : 'fx.sheet.visualHandle'),
                  ),
                ),
              );

              return AnimatedContainer(
                duration: dragging || reduceMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 190),
                curve: Curves.easeOutCubic,
                transform: Matrix4.translationValues(0, dragDistance, 0),
                // Listener preserves scroll/text selection recognizers; only
                // gestures beginning within 44dp of the visible grip count.
                child: Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: (event) {
                    if (activePointer != null || dismissPending ||
                        ModalRoute.of(context)?.isCurrent != true) return;
                    final closeRender = closeButtonKey.currentContext?.findRenderObject();
                    if (closeRender is RenderBox && closeRender.hasSize &&
                        (closeRender.localToGlobal(Offset.zero) & closeRender.size)
                            .contains(event.position)) return;
                    final render =
                        gripRegionKey.currentContext?.findRenderObject();
                    if (render is! RenderBox || !render.hasSize) return;
                    final origin = render.localToGlobal(Offset.zero);
                    final top = origin.dy;
                    if (event.position.dx < origin.dx ||
                        event.position.dx > origin.dx + render.size.width ||
                        event.position.dy < top ||
                        event.position.dy >
                            top + SlowlightSheetGrip.dragStartRegion) {
                      return;
                    }
                    activePointer = event.pointer;
                    startY = event.position.dy;
                    startX = event.position.dx;
                    tracker = VelocityTracker.withKind(event.kind)
                      ..addPosition(event.timeStamp, event.position);
                  },
                  onPointerMove: (event) {
                    if (event.pointer != activePointer) return;
                    tracker?.addPosition(event.timeStamp, event.position);
                    final distance =
                        (event.position.dy - startY).clamp(0.0, 1000.0).toDouble();
                    if (!dragging &&
                        (event.position.dx - startX).abs() > 6 &&
                        (event.position.dx - startX).abs() > distance) {
                      reset();
                      return;
                    }
                    if (!dragging && distance <= 6) return;
                    if (!dragging) FocusScope.of(context).unfocus();
                    setDragState(() {
                      dragging = true;
                      dragDistance = distance;
                    });
                  },
                  onPointerUp: (event) async {
                    if (event.pointer != activePointer) return;
                    tracker?.addPosition(event.timeStamp, event.position);
                    final distance =
                        (event.position.dy - startY).clamp(0.0, 1000.0).toDouble();
                    final speed =
                        tracker?.getVelocity().pixelsPerSecond.dy ?? 0;
                    final close = dragging &&
                        (distance > SlowlightSheetGrip.dismissDistance ||
                         (distance > SlowlightSheetGrip.flingDistance &&
                          speed > SlowlightSheetGrip.flingSpeed));
                    reset();
                    if (close) await requestDismiss();
                  },
                  onPointerCancel: (event) {
                    if (event.pointer == activePointer) reset();
                  },
                  child: buildSheet(grip),
                ),
              );
            },
          );
        }

        // Keep the sheet/input tree mounted as the Android IME changes.
        // For autofocus editors the platform already animates viewInsets on
        // each frame. An extra 200ms tween causes a second layout animation
        // to lag behind the keyboard and competes with sheet entry.
        final keyboardAwareSheet = MediaQuery.removeViewInsets(
          context: sheetContext,
          removeBottom: side == ShadSheetSide.bottom,
          removeTop: side == ShadSheetSide.top,
          removeLeft: side == ShadSheetSide.left,
          removeRight: side == ShadSheetSide.right,
          child: FxDialog.withEscape(sheetContext,
            allowEscape: effectiveDismissible || hasDismissGuard,
            onDismissRequested: onDismissRequested,
            child: sheet,
          ),
        );
        if (!animateKeyboardInsets || reduceMotion) {
          return Padding(padding: insetPadding, child: keyboardAwareSheet);
        }
        return AnimatedPadding(
          duration: const Duration(milliseconds: 200),
          curve: Curves.linearToEaseOut,
          padding: insetPadding,
          child: keyboardAwareSheet,
        );
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      return FxDialog.raw<T>(
        context: context,
        barrierColor: barrierColor ?? SlowlightSemanticColor.sheetBarrier,
        barrierLabel: barrierLabel,
        barrierDismissible: barrierCanDismiss,
        useRootNavigator: useRootNavigator,
        useSafeArea: false,
        routeSettings: routeSettings,
        anchorPoint: anchorPoint,
        builder: (ctx) => ShadSheetInheritedWidget(
          side: side,
          child: Builder(builder: buildContent),
        ),
      );
    }
    return showShadSheet<T>(
      context: context,
      side: side,
      backgroundColor: backgroundColor,
      barrierColor: barrierColor ?? SlowlightSemanticColor.sheetBarrier,
      barrierLabel: barrierLabel ??
          MaterialLocalizations.of(context).modalBarrierDismissLabel,
      shape: shape,
      isDismissible: barrierCanDismiss,
      useRootNavigator: useRootNavigator,
      routeSettings: routeSettings,
      anchorPoint: anchorPoint,
      builder: buildContent,
    );
  }
}
