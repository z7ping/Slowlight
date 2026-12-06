import 'package:flutter/material.dart';

import '../typography_tokens.dart';

/// FxEmptyState — 空状态统一表达。
///
/// Android 使用更易读的空状态说明；桌面端保持高保真中的紧凑标题/说明密度。
class FxEmptyState extends StatelessWidget {
  final String? emoji;
  final IconData? icon;
  final String title;
  final String subtitle;
  final Widget? action;
  final EdgeInsetsGeometry padding;
  final double emojiSize;

  const FxEmptyState({
    super.key,
    this.emoji,
    this.icon,
    required this.title,
    this.subtitle = '',
    this.action,
    this.padding = const EdgeInsets.symmetric(vertical: 48),
    this.emojiSize = 30,
  }) : assert(emoji != null || icon != null);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final android = SlowlightTypography.useAndroidComponentTypography;
    return Padding(
      padding: padding,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null)
            Icon(
              icon,
              size: emojiSize,
              color: theme.colorScheme.onSurfaceVariant,
            )
          else
            Text(emoji!, style: TextStyle(fontSize: emojiSize)),
          const SizedBox(height: 8),
          Text(
            title,
            textAlign: TextAlign.center,
            style: SlowlightTypography.componentDialogTitle(context),
          ),
          if (subtitle.trim().isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: (android
                      ? SlowlightTypography.secondary(context)
                      : SlowlightTypography.caption(context))
                  .copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
          if (action != null) ...[
            const SizedBox(height: 12),
            action!,
          ],
        ],
      ),
    );
  }
}
