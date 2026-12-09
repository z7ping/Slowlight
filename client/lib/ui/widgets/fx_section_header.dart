import 'package:flutter/material.dart';

import '../layout_tokens.dart';
import '../typography_tokens.dart';

/// Slowlight 统一分区标题。
///
/// 分区标题复用 UI-04 sectionTitle，尾部说明使用 caption。
class FxSectionHeader extends StatelessWidget {
  final String title;
  final TextStyle? titleStyle;
  final String? trailing;
  final Widget? trailingWidget;

  const FxSectionHeader({
    super.key,
    required this.title,
    this.titleStyle,
    this.trailing,
    this.trailingWidget,
  });

  Widget _copy(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            title,
            style: titleStyle ?? SlowlightTypography.sectionTitle(context).copyWith(
              fontWeight: FontWeight.w600,
              color: theme.colorScheme.onSurface,
            ),
          ),
        ),
        if (trailing != null) ...[
          const SizedBox(width: SlowlightSpacing.md),
          Flexible(
            child: Text(
              trailing!,
              style: SlowlightTypography.caption(
                context,
              ).copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final action = trailingWidget;
    if (action == null) {
      return ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: SlowlightControlSize.buttonSm,
        ),
        child: Align(alignment: Alignment.centerLeft, child: _copy(context)),
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: SlowlightControlSize.buttonSm,
      ),
      // Measure actual title/action sizes instead of a 300/440dp threshold.
      child: OverflowBar(
        alignment: MainAxisAlignment.spaceBetween,
        overflowAlignment: OverflowBarAlignment.end,
        spacing: SlowlightSpacing.xl,
        overflowSpacing: SlowlightSpacing.xs,
        children: [_copy(context), action],
      ),
    );
  }
}
