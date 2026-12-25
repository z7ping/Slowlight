import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../app_theme.dart';
import '../color_tokens.dart';
import '../layout_tokens.dart';
import '../typography_tokens.dart';
import 'fx_cursor.dart';
import 'fx_surface.dart';

/// FxChip — 标签/徽章组件。
///
/// 普通状态默认使用 muted secondary；显式 primary 仍使用 ShadBadge。
/// 所有变体由 Fx 层统一配对背景/前景，不让页面自行手写 Chip。
/// Windows 保持 22–26px 左右的紧凑视觉；移动端命中尺寸由平台密度层解析。
class FxChip extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final VoidCallback? onDeleted;
  final FxChipVariant variant;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final Color? borderColor;
  final double? borderRadius;
  final EdgeInsetsGeometry? padding;

  const FxChip({
    super.key,
    required this.label,
    this.icon,
    this.onTap,
    this.onDeleted,
    this.variant = FxChipVariant.secondary,
    this.backgroundColor,
    this.foregroundColor,
    this.borderColor,
    this.borderRadius,
    this.padding,
  });

  Widget _content(BuildContext context, {Color? color}) {
    final deleteTargetSize = SlowlightPlatformDensity.chipDeleteTargetSize;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          Icon(icon, size: SlowlightIconSize.xs, color: color),
          const SizedBox(width: SlowlightSpacing.xs),
        ],
        Flexible(
          child: Text(
            label,
            style: SlowlightTypography.componentChip(
              context,
            ).copyWith(color: color),
          ),
        ),
        if (onDeleted != null) ...[
          const SizedBox(width: SlowlightSpacing.xs),
          Semantics(
            button: true,
            label: '移除$label',
            child: FxInkWell(
            onTap: onDeleted,
            borderRadius: BorderRadius.circular(SlowlightRadius.pill),
            focusColor: Theme.of(context).colorScheme.primary.withValues(alpha: .16),
            child: SizedBox(
              width: deleteTargetSize,
              height: deleteTargetSize,
              child: Center(
                child: Icon(
                  LucideIcons.x,
                  size: SlowlightIconSize.xs,
                  color: color,
                ),
              ),
            ),
            ),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasExplicitVisualOverride =
        backgroundColor != null ||
        foregroundColor != null ||
        borderColor != null ||
        borderRadius != null ||
        padding != null;

    Widget badge;
    if (!hasExplicitVisualOverride && variant == FxChipVariant.primary) {
      // The inherited Material label style already has a foreground; passing
      // null to copyWith cannot clear it. Pair with ShadBadge's actual scheme.
      badge = ShadBadge(child: _content(context,
          color: ShadTheme.of(context).colorScheme.primaryForeground));
    } else {
      final resolvedBackground = backgroundColor ??
          switch (variant) {
            FxChipVariant.primary => scheme.primary,
            FxChipVariant.secondary => fxSubtleSurface(context),
            FxChipVariant.outline => Colors.transparent,
            FxChipVariant.destructive => scheme.errorContainer,
          };
      final resolvedForeground = foregroundColor ??
          switch (variant) {
            FxChipVariant.primary => scheme.onPrimary,
            FxChipVariant.secondary => scheme.onSurfaceVariant,
            FxChipVariant.outline => scheme.onSurface,
            FxChipVariant.destructive => scheme.onErrorContainer,
          };
      final resolvedBorder = borderColor != null
          ? Border.all(color: borderColor!)
          : variant == FxChipVariant.outline
          ? Border.all(color: scheme.outline)
          : null;

      badge = Container(
        padding:
            padding ?? const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: resolvedBackground,
          border: resolvedBorder,
          borderRadius: BorderRadius.circular(
            borderRadius ?? SlowlightRadius.pill,
          ),
        ),
        child: _content(context, color: resolvedForeground),
      );
    }

    if (onTap != null) {
      if (SlowlightPlatformDensity.expandClickableChipHitArea) {
        badge = ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: SlowlightControlSize.minTouchTarget,
          ),
          child: Align(
            alignment: Alignment.center,
            widthFactor: 1,
            child: badge,
          ),
        );
      } else {
        // 保持 Wrap 中的固有内容宽度，不使用桌面无意义的 32/44px 最小高度。
        badge = Align(
          alignment: Alignment.center,
          widthFactor: 1,
          child: badge,
        );
      }
      badge = FxInkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(borderRadius ?? SlowlightRadius.pill),
        focusColor: scheme.primary.withValues(alpha: .12),
        child: badge,
      );
    }
    return badge;
  }
}

/// FxChoiceChip — 清单、优先级、标签等“可选择”项目的统一视觉。
///
/// 选中状态同时使用底色、文字色和边框表达，避免仅靠很浅的背景色区分。
class FxChoiceChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final IconData? icon;
  final Color? selectionColor;
  /// Strong selected state for dense date/weekday selectors; default is unchanged.
  final bool filledSelection;

  const FxChoiceChip({
    super.key,
    required this.label,
    required this.selected,
    this.onTap,
    this.icon,
    this.selectionColor,
    this.filledSelection = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final scheme = theme.colorScheme;
    final Color accentColor;
    if (filledSelection) {
      accentColor = scheme.primary;
    } else if (selectionColor != null) {
      accentColor = selectionColor!;
    } else if (isDark) {
      accentColor = switch (activePalette.name) {
        'zinc' || 'orange' => SlowlightSemanticColor.amberDark,
        'stone' => const Color(0xFFD6D3D1),
        'slate' => const Color(0xFF60A5FA),
        'rose' => const Color(0xFFFB7185),
        _ => activePalette.accent,
      };
    } else {
      accentColor = activePalette.accent;
    }
    final selectedAlpha = isDark ? .24 : .13;
    return Semantics(
      selected: selected,
      button: onTap != null,
      child: FxChip(
      label: label,
      icon: icon,
      variant: FxChipVariant.outline,
      backgroundColor: selected
          ? (filledSelection
              ? accentColor
              : accentColor.withValues(alpha: selectedAlpha))
          : scheme.surfaceContainerLowest,
      foregroundColor: selected
          ? (filledSelection
              ? scheme.onPrimary
              : (isDark ? scheme.onSurface : accentColor))
          : scheme.onSurface,
      borderColor: selected ? accentColor : scheme.outline,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      onTap: onTap,
      ),
    );
  }
}

enum FxChipVariant { primary, secondary, outline, destructive }
