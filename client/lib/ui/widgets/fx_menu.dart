import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../layout_tokens.dart';
import '../typography_tokens.dart';
import 'fx_cursor.dart';
import 'fx_tooltip.dart';

/// Slowlight 统一弹出菜单项。
class FxMenuItem<T> extends StatelessWidget {
  const FxMenuItem({
    super.key,
    this.value,
    required this.child,
    this.onTap,
    this.enabled = true,
    this.height = 40,
    this.padding,
    this.textStyle,
    this.labelTextStyle,
    this.mouseCursor,
  });

  final T? value;
  final Widget child;
  final VoidCallback? onTap;
  final bool enabled;
  final double height;
  final EdgeInsetsGeometry? padding;
  final TextStyle? textStyle;
  final WidgetStateProperty<TextStyle?>? labelTextStyle;
  final MouseCursor? mouseCursor;

  @override
  Widget build(BuildContext context) {
    final control = SlowlightTypography.control(context);
    final style = labelTextStyle?.resolve(const <WidgetState>{}) ?? textStyle;
    return DefaultTextStyle.merge(
      style: TextStyle(fontSize: control.fontSize, height: control.height)
          .merge(style),
      child: child,
    );
  }
}

typedef FxMenuItemBuilder<T> = List<FxMenuItem<T>> Function(BuildContext context);
typedef FxMenuContentBuilder = Widget Function(
  BuildContext context,
  VoidCallback dismiss,
);

/// Slowlight 统一弹出菜单。
///
/// API 兼容项目中既有 PopupMenuButton / PopupMenuItem 常用调用形态；
/// Fx owns the visual rows; reuse the keyboard-safe Flutter popup route
/// for modal ordering, focus traversal and barrier/Back/Escape handling.
class FxMenu<T> extends StatefulWidget {
  const FxMenu({
    super.key,
    this.itemBuilder,
    this.contentBuilder,
    this.initialValue,
    this.onSelected,
    this.onCanceled,
    this.onOpened,
    this.tooltip,
    this.child,
    this.icon,
    this.iconSize,
    this.enabled = true,
    this.padding = const EdgeInsets.all(8),
    this.offset = Offset.zero,
    this.constraints,
    this.requestFocus,
    this.enableFeedback,
    this.elevation,
    this.shadowColor,
    this.surfaceTintColor,
    this.splashRadius,
    this.shape,
    this.color,
    this.menuPadding,
    this.preferAbove = false,
    this.position,
    this.clipBehavior = Clip.none,
    this.useRootNavigator = false,
    this.popUpAnimationStyle,
    this.style,
  });

  final FxMenuItemBuilder<T>? itemBuilder;
  /// Interactive multi-select content; dismiss means explicit completion.
  final FxMenuContentBuilder? contentBuilder;
  final T? initialValue;
  final ValueChanged<T>? onSelected;
  final VoidCallback? onCanceled;
  final VoidCallback? onOpened;
  final String? tooltip;
  final Widget? child;
  final Widget? icon;
  final double? iconSize;
  final bool enabled;
  final EdgeInsetsGeometry padding;
  final Offset offset;
  final BoxConstraints? constraints;
  final bool? requestFocus;
  final bool? enableFeedback;

  // 兼容旧 PopupMenuButton 调用；Fx 视觉不直接透传 Material 样式。
  final double? elevation;
  final Color? shadowColor;
  final Color? surfaceTintColor;
  final double? splashRadius;
  final ShapeBorder? shape;
  final Color? color;
  final EdgeInsetsGeometry? menuPadding;
  /// Prefer above the trigger, flipping when the visible space is insufficient.
  final bool preferAbove;
  final Object? position;
  final Clip clipBehavior;
  final bool useRootNavigator;
  final Object? popUpAnimationStyle;
  final Object? style;

  @override
  State<FxMenu<T>> createState() => _FxMenuState<T>();
}

// Private route adapter, not a second visual component. PopupMenuItem's
// disabled wrapper used to dim rich content and expose disabled semantics.
// Keep the native popup route/scroll shell but let existing Fx rows and
// buttons own their own enabled, focus and activation semantics.
class _FxMenuEntry extends PopupMenuEntry<Object?> {
  const _FxMenuEntry({required this.child});

  final Widget child;

  @override
  double get height => 0;

  @override
  bool represents(Object? value) => false;

  @override
  State<_FxMenuEntry> createState() => _FxMenuEntryState();
}

class _FxMenuEntryState extends State<_FxMenuEntry> {
  @override
  Widget build(BuildContext context) => widget.child;
}

typedef _MenuGeometry = ({
  RelativeRect position,
  double width,
  double height,
  bool above,
  Rect anchor,
});

class _FxMenuState<T> extends State<FxMenu<T>> {
  final GlobalKey _anchorKey = GlobalKey();
  final FocusNode _triggerFocus = FocusNode(debugLabel: 'FxMenu trigger');
  ModalRoute<dynamic>? _menuRoute;
  bool _menuOpen = false;
  bool _watchingKeys = false;
  Completer<Object?>? _invalidated;
  final List<ScrollPosition> _anchorScrolls = [];
  Rect? _lastAnchor;

  KeyEventResult _handleMenuKey(KeyEvent event) {
    final route = _menuRoute;
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape &&
        route?.isCurrent == true) {
      route?.navigator?.maybePop();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _stopWatching() {
    if (_watchingKeys) {
      FocusManager.instance.removeEarlyKeyEventHandler(_handleMenuKey);
      _watchingKeys = false;
    }
    for (final position in _anchorScrolls) {
      position.removeListener(_anchorMoved);
    }
    _anchorScrolls.clear();
  }

  void _watchAnchor() {
    _stopWatching();
    // A quick menu can intentionally leave focus in the parent text field.
    // Escape still belongs to the current popup, not that parent editor.
    FocusManager.instance.addEarlyKeyEventHandler(_handleMenuKey);
    _watchingKeys = true;
    context.visitAncestorElements((element) {
      if (element is StatefulElement && element.state is ScrollableState) {
        final scroll = (element.state as ScrollableState).position;
        if (!_anchorScrolls.contains(scroll)) {
          _anchorScrolls.add(scroll);
          scroll.addListener(_anchorMoved);
        }
      }
      return true;
    });
  }

  void _removeMenuAfterFrame() {
    final route = _menuRoute;
    final invalidated = _invalidated;
    if (route == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!route.isActive) {
        if (invalidated != null && !invalidated.isCompleted) invalidated.complete(null);
        return;
      }
      // Flutter 3.29 removeRoute does not complete its pushed Future.
      // Complete our invalidation race explicitly for a covered stale menu.
      if (route.isCurrent) {
        route.navigator?.pop();
      } else {
        route.navigator?.removeRoute(route);
        if (invalidated != null && !invalidated.isCompleted) {
          invalidated.complete(null);
        }
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _anchorMoved() {
    if (!_menuOpen || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_menuOpen || !mounted) return;
      final route = _menuRoute;
      if (route == null || !route.isActive) return;
      final overlay = route.navigator?.overlay?.context.findRenderObject();
      if (overlay is! RenderBox) return;
      final anchor = _visibleAnchor(overlay);
      // The modal barrier blocks user scrolling in the parent. If a
      // programmatic scroll moves/removes the trigger, dismiss stale geometry.
      // Window/IME relayouts use positionBuilder below to reposition instead.
      if (anchor == null || anchor != _lastAnchor) _removeMenuAfterFrame();
    });
  }

  @override
  void dispose() {
    _stopWatching();
    _removeMenuAfterFrame();
    _triggerFocus.dispose();
    super.dispose();
  }

  Rect? _visibleAnchor(RenderBox overlay) {
    if (!mounted || !overlay.attached || !overlay.hasSize) return null;
    final target = _anchorKey.currentContext?.findRenderObject();
    if (target is! RenderBox || !target.attached || !target.hasSize) return null;
    final rect = target.localToGlobal(Offset.zero, ancestor: overlay) & target.size;
    var visible = rect.intersect(Offset.zero & overlay.size);
    for (RenderObject? ancestor = target.parent;
        ancestor != null && ancestor != overlay;
        ancestor = ancestor.parent) {
      if (ancestor is RenderBox && ancestor is RenderAbstractViewport &&
          ancestor.hasSize) {
        visible = visible.intersect(
          ancestor.localToGlobal(Offset.zero, ancestor: overlay) & ancestor.size,
        );
      }
    }
    return visible.isEmpty ? null : rect;
  }

  _MenuGeometry? _geometry(
    RenderBox overlay,
    BoxConstraints desired,
    double desiredHeight,
  ) {
    final anchor = _visibleAnchor(overlay);
    if (anchor == null) return null;
    // FxSheet consumes viewInsets in its subtree. Read the actual view as
    // well as inherited media data, otherwise an open IME is mistaken for
    // free space. Convert the safe viewport to overlay-local coordinates.
    final view = MediaQueryData.fromView(View.of(context));
    final media = MediaQuery.of(context);
    final origin = overlay.localToGlobal(Offset.zero);
    const screenPadding = 8.0; // Flutter popup route's own safe inset.
    final safe = Rect.fromLTRB(
      math.max(view.viewPadding.left, media.viewPadding.left) + screenPadding - origin.dx,
      math.max(view.viewPadding.top, media.viewPadding.top) + screenPadding - origin.dy,
      view.size.width - math.max(view.viewPadding.right, media.viewPadding.right) -
          screenPadding - origin.dx,
      view.size.height - math.max(
        math.max(view.viewInsets.bottom, media.viewInsets.bottom),
        math.max(view.viewPadding.bottom, media.viewPadding.bottom),
      ) - screenPadding - origin.dy,
    ).intersect(Offset.zero & overlay.size);
    if (safe.isEmpty || !safe.overlaps(anchor)) return null;
    final gap = SlowlightSpacing.xs;
    final above = math.max(0.0, anchor.top - gap - safe.top);
    final below = math.max(0.0, safe.bottom - anchor.bottom - gap);
    final preferAbove = widget.preferAbove || view.viewInsets.bottom > 0 ||
        media.viewInsets.bottom > 0;
    final openAbove = preferAbove
        ? above >= desiredHeight || above >= below
        : below < desiredHeight && above > below;
    final available = openAbove ? above : below;
    if (available < (SlowlightPlatformDensity.usesMobileTouchTargets
        ? SlowlightControlSize.minTouchTarget : 30)) return null;
    final height = math.min(desiredHeight, available);
    final width = math.min(desired.maxWidth, safe.width);
    if (height <= 0 || width <= 0) return null;
    final x = (anchor.left + (anchor.width - width) / 2 + widget.offset.dx)
        .clamp(safe.left, safe.right - width).toDouble();
    final y = (openAbove ? anchor.top - gap - height : anchor.bottom + gap)
        .clamp(safe.top, safe.bottom - height).toDouble();
    return (
      position: RelativeRect.fromLTRB(
        x, y, overlay.size.width - x - width, overlay.size.height - y - height,
      ),
      width: width,
      height: height,
      above: openAbove,
      anchor: anchor,
    );
  }

  Future<void> _openMenu() async {
    if (_menuOpen || !mounted || !widget.enabled) return;
    final navigator = Navigator.of(context, rootNavigator: widget.useRootNavigator);
    final overlay = navigator.overlay?.context.findRenderObject();
    if (overlay is! RenderBox) return;
    final ownerRoute = ModalRoute.of(context);
    final theme = Theme.of(context);
    final mobile = SlowlightPlatformDensity.usesMobileTouchTargets;
    final custom = widget.contentBuilder;
    final items = custom == null ? widget.itemBuilder?.call(context) ?? <FxMenuItem<T>>[] : <FxMenuItem<T>>[];
    if (custom == null && items.isEmpty) return;
    final base = widget.constraints ?? (custom == null
        ? const BoxConstraints(minWidth: 168, maxWidth: 220)
        : const BoxConstraints(minWidth: 160, maxWidth: 320));
    final width = base.maxWidth.isFinite ? base.maxWidth : math.max(base.minWidth, 220.0);
    final desired = base.copyWith(maxWidth: width);
    final padding = (widget.menuPadding ?? const EdgeInsets.all(5))
        .resolve(Directionality.of(context));
    double rowHeight(FxMenuItem<T> item) => math.max(
      item.height, mobile ? SlowlightControlSize.minTouchTarget : 0,
    );
    final menuText = SlowlightTypography.control(context);
    final preferredHeight = custom != null
        ? (base.maxHeight.isFinite ? base.maxHeight : 320.0)
        : items.fold<double>(padding.vertical, (sum, item) =>
            sum + math.max(rowHeight(item), MediaQuery.textScalerOf(context).scale(menuText.fontSize!) *
                (menuText.height ?? 1.5) + 16));
    final desiredHeight = math.min(preferredHeight, base.maxHeight);
    final firstGeometry = _geometry(overlay, desired, desiredHeight);
    if (firstGeometry == null) return;
    var geometry = firstGeometry;
    final selectedValue = widget.initialValue;
    final onSelected = widget.onSelected;
    final onCanceled = widget.onCanceled;

    // Preserve Android quick-input IME/caret. Other menus request focus by
    // default; callers may explicitly opt out or in.
    // Task quick-input menus explicitly prefer above and never steal its
    // title caret, including the frame before the IME publishes insets.
    final takeFocus = widget.requestFocus ?? !widget.preferAbove;
    final previousFocus = FocusManager.instance.primaryFocus;
    final explicitDone = Object();
    _menuOpen = true;
    final invalidated = Completer<Object?>();
    _invalidated = invalidated;
    _lastAnchor = geometry.anchor;
    _watchAnchor();
    Object? result;
    try {
      final pending = showMenu<Object?>(
        context: context,
        useRootNavigator: widget.useRootNavigator,
        requestFocus: takeFocus,
        positionBuilder: (routeContext, _) {
          _menuRoute = ModalRoute.of(routeContext);
          if (mounted) {
            final current = _geometry(overlay, desired, desiredHeight);
            if (current != null) {
              geometry = current;
              _lastAnchor = current.anchor;
            } else {
              _removeMenuAfterFrame();
            }
          } else {
            _removeMenuAfterFrame();
          }
          return geometry.position;
        },
        popUpAnimationStyle: MediaQuery.disableAnimationsOf(context)
            ? AnimationStyle.noAnimation
            : AnimationStyle(duration: const Duration(milliseconds: 180)),
        // Child owns the bounded menu width/height; outer route may further
        // clamp it for display features and safe area.
        constraints: BoxConstraints(maxWidth: width),
        menuPadding: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        color: theme.colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 8,
        shadowColor: Colors.black.withValues(alpha: .16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SlowlightRadius.lg),
          side: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
        items: [
          _FxMenuEntry(
            child: Builder(builder: (routeContext) {
              // Register media changes so the rich content and scroll bounds
              // update when window size or IME changes.
              MediaQuery.of(routeContext);
              final current = mounted
                  ? _geometry(overlay, desired, desiredHeight) ?? geometry
                  : geometry;
              void finish(Object value) {
                if (ModalRoute.of(routeContext)?.isCurrent == true) {
                  Navigator.of(routeContext).pop(value);
                }
              }
              final initial = items.indexWhere((item) =>
                  item.enabled && item.value == selectedValue);
              final first = initial >= 0 ? initial : items.indexWhere((item) => item.enabled);
              final rows = Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var index = 0; index < items.length; index++)
                    Semantics(
                      selected: items[index].value != null &&
                          items[index].value == selectedValue,
                      enabled: items[index].enabled,
                      child: FxInkWell(
                        autofocus: takeFocus && index == first,
                        onTap: items[index].enabled ? () => finish(items[index]) : null,
                        mouseCursor: items[index].mouseCursor,
                        hoverColor: theme.colorScheme.onSurface.withValues(alpha: .06),
                        focusColor: theme.colorScheme.onSurface.withValues(alpha: .06),
                        borderRadius: BorderRadius.circular(SlowlightRadius.md),
                        child: Container(
                          constraints: BoxConstraints(minHeight: rowHeight(items[index])),
                          padding: items[index].padding ??
                              const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          decoration: BoxDecoration(
                            color: items[index].value != null &&
                                items[index].value == selectedValue
                                ? theme.colorScheme.surfaceContainerHighest
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(SlowlightRadius.md),
                          ),
                          child: Opacity(
                            opacity: items[index].enabled ? 1 : .5,
                            child: items[index],
                          ),
                        ),
                      ),
                    ),
                ],
              );
              return SizedBox(
                key: const ValueKey('fx.menu.surface'),
                width: current.width,
                // Above-trigger positioning needs a known height, preserving
                // the existing keyboard-safe quick-menu geometry.
                height: current.above ? current.height : null,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: current.height),
                  child: DefaultTextStyle.merge(
                    style: TextStyle(color: theme.colorScheme.onSurface),
                    textAlign: TextAlign.start,
                    child: FocusTraversalGroup(
                      policy: WidgetOrderTraversalPolicy(),
                      child: CallbackShortcuts(
                        bindings: {
                          const SingleActivator(LogicalKeyboardKey.arrowDown):
                              () => FocusManager.instance.primaryFocus?.nextFocus(),
                          const SingleActivator(LogicalKeyboardKey.arrowUp):
                              () => FocusManager.instance.primaryFocus?.previousFocus(),
                        },
                        child: custom != null
                            ? custom(routeContext, () => finish(explicitDone))
                            : SingleChildScrollView(
                                primary: false,
                                padding: padding,
                                child: rows,
                              ),
                      ),
                    ),
                  ),
                ),
              );
            }),
          ),
        ],
      );
      widget.onOpened?.call();
      result = await Future.any<Object?>([pending, invalidated.future]);
    } finally {
      _stopWatching();
      _menuOpen = false;
      _menuRoute = null;
      _invalidated = null;
      _lastAnchor = null;
    }
    if (!mounted) return;
    // Native popup routes restore the previous scope. Explicitly restore
    // the trigger for keyboard menus, but never steal an active IME or the
    // focus of a newer route.
    if (ownerRoute?.isCurrent == true && takeFocus) {
      if (_triggerFocus.context != null && _triggerFocus.canRequestFocus) {
        _triggerFocus.requestFocus();
      } else if (previousFocus?.context != null &&
          previousFocus!.canRequestFocus) {
        previousFocus?.requestFocus();
      }
    }
    if (result is FxMenuItem<T>) {
      result.onTap?.call();
      if (result.value != null) onSelected?.call(result.value as T);
    } else if (!identical(result, explicitDone)) {
      onCanceled?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final trigger =
        widget.child ?? widget.icon ?? Icon(LucideIcons.ellipsis, size: widget.iconSize ?? 20);
    Widget clickable = Padding(
      padding: widget.child == null ? widget.padding : EdgeInsets.zero,
      child: trigger,
    );
    clickable = FxInkWell(
      focusNode: _triggerFocus,
      onTap: widget.enabled ? _openMenu : null,
      enableFeedback: widget.enableFeedback ?? true,
      borderRadius: BorderRadius.circular(SlowlightRadius.md),
      child: clickable,
    );
    if (widget.tooltip case final message? when message.isNotEmpty) {
      clickable = FxTooltip(message: message, child: clickable);
    }
    return KeyedSubtree(key: _anchorKey, child: clickable);
  }
}
