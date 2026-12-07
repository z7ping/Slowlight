import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../layout_tokens.dart';
import '../typography_tokens.dart';

/// FxInput — 文本输入组件。
///
/// 页面层统一使用 FxInput；底层优先由 shadcn_ui 的 ShadInput 提供输入能力。
/// Fx 不重复绘制 ShadInput 已由主题提供的边框 / Focus Ring；默认字号、占位符
/// 与内边距均由当前平台 Theme / SlowlightTypography 解析，组件本身不判断平台。
class FxInput extends StatelessWidget {
  // 字段标签与输入区的历史高保真内部几何，不扩散为共享 spacing。
  static const double _labelGap = 6;

  final TextEditingController? controller;
  final String? placeholder;
  final String? label;
  /// 表单内联错误，不另起通知或弹窗。
  final String? errorText;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final TapRegionCallback? onPressedOutside;
  final VoidCallback? onEditingComplete;
  final bool obscureText;
  final bool enableSuggestions;
  final bool autocorrect;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final int? minLines;
  final int? maxLines;
  final int? maxLength;
  final bool enabled;
  final bool readOnly;
  final bool autofocus;
  final FocusNode? focusNode;
  final Widget? leading;
  final Widget? trailing;
  final TextStyle? style;
  final TextStyle? placeholderStyle;
  /// Borderless edit surface for inline titles. Uses ShadInput itself,
  /// rather than a second text-field implementation or local border hacks.
  final bool plain;
  /// Suppress the inline underline when a parent workspace already owns focus.
  final bool showPlainFocusUnderline;
  final List<TextInputFormatter>? inputFormatters;
  final EdgeInsets? contentPadding;

  const FxInput({
    super.key,
    this.controller,
    this.placeholder,
    this.label,
    this.errorText,
    this.onChanged,
    this.onSubmitted,
    this.onPressedOutside,
    this.onEditingComplete,
    this.obscureText = false,
    this.enableSuggestions = true,
    this.autocorrect = true,
    this.keyboardType,
    this.textInputAction,
    this.minLines,
    this.maxLines = 1,
    this.maxLength,
    this.enabled = true,
    this.readOnly = false,
    this.autofocus = false,
    this.focusNode,
    this.leading,
    this.trailing,
    this.style,
    this.placeholderStyle,
    this.plain = false,
    this.showPlainFocusUnderline = true,
    this.inputFormatters,
    this.contentPadding,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final multiline = maxLines != 1 || (minLines != null && minLines! > 1);
    final input = ShadInput(
      decoration: plain ? ShadDecoration.none : null,
      controller: controller,
      onChanged: onChanged,
      onSubmitted: onSubmitted,
      onPressedOutside: onPressedOutside,
      onEditingComplete: onEditingComplete,
      obscureText: obscureText,
      enableSuggestions: enableSuggestions,
      autocorrect: autocorrect,
      keyboardType: keyboardType,
      textInputAction: textInputAction,
      minLines: minLines,
      maxLines: maxLines,
      maxLength: maxLength,
      enabled: enabled,
      readOnly: readOnly,
      autofocus: autofocus,
      focusNode: focusNode,
      style: style ?? SlowlightTypography.control(context).copyWith(
        color: theme.colorScheme.onSurface,
      ),
      inputFormatters: inputFormatters,
      placeholder: placeholder == null || placeholder!.trim().isEmpty
          ? null : Text(placeholder!),
      placeholderStyle:
          placeholderStyle ??
          SlowlightTypography.control(
            context,
          ).copyWith(color: theme.colorScheme.onSurfaceVariant),
      leading: leading,
      trailing: trailing,
      // v0.26.5 没有 ShadInput.alignment；输入文本从内部 Stack 顶端布局。
      // 单行在内部使用对称留白，使文字、光标与居中占位符真正对齐。
      // 显式 contentPadding 的特殊字段保留原有几何；多行仍从顶部开始。
      inputPadding: !multiline && contentPadding == null
          ? EdgeInsets.symmetric(
              vertical: SlowlightPlatformDensity.singleLineInputVerticalPadding,
            )
          : null,
      placeholderAlignment: multiline ? Alignment.topLeft : Alignment.centerLeft,
      // 把约束直接交给 ShadInput，确保边框与内部编辑区域同高；
      // 多行不限制高度，维持原有顶部对齐及自动增长行为。
      constraints: multiline
          ? null
          : BoxConstraints(minHeight: SlowlightPlatformDensity.inputMinHeight),
      // 单行采用组件内部高度约束；多行保留编辑区垂直留白。
      // 显式 contentPadding 仅供已确认的特殊场景使用。
      padding: contentPadding ??
          (multiline
              ? EdgeInsets.symmetric(
                  horizontal: SlowlightPlatformDensity.inputHorizontalPadding,
                  vertical: SlowlightPlatformDensity.multilineInputVerticalPadding,
                )
              : null),
    );

    // The borderless title still needs a visible keyboard-focus state.
    // Keep the cue inside FxInput so screens never layer custom borders.
    final Widget field = plain && showPlainFocusUnderline
        ? _PlainFocusBorder(child: input)
        : input;

    if (label == null && (errorText == null || errorText!.trim().isEmpty)) {
      return field;
    }
    final labelStyle = SlowlightTypography.fieldLabel(context)
        .copyWith(color: theme.colorScheme.onSurfaceVariant);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (label != null) ...[
          Text(label!, style: labelStyle),
          const SizedBox(height: _labelGap),
        ],
        field,
        if (errorText != null && errorText!.trim().isNotEmpty) ...[
          const SizedBox(height: SlowlightSpacing.xs),
          Text(
            errorText!,
            style: SlowlightTypography.secondary(context)
                .copyWith(color: theme.colorScheme.error),
          ),
        ],
      ],
    );
  }
}

/// 无边框输入的键盘聚焦下划线。
///
/// Flutter 的 `Focus` 没有 `builder` 参数，这里自持 FocusNode 并监听
/// `hasFocus`（ShadInput 内部节点获得焦点时本节点是其祖先，同样为 true）；
/// `canRequestFocus: false` 只禁止本节点自身接收焦点，不影响内部输入框。
class _PlainFocusBorder extends StatefulWidget {
  const _PlainFocusBorder({required this.child});

  final Widget child;

  @override
  State<_PlainFocusBorder> createState() => _PlainFocusBorderState();
}

class _PlainFocusBorderState extends State<_PlainFocusBorder> {
  final FocusNode _focusNode = FocusNode(canRequestFocus: false);
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_handleFocusChange);
  }

  void _handleFocusChange() {
    final focused = _focusNode.hasFocus;
    if (focused == _focused) return;
    setState(() => _focused = focused);
  }

  @override
  void dispose() {
    _focusNode.removeListener(_handleFocusChange);
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final focused = _focused;
    return Focus(
      focusNode: _focusNode,
      child: AnimatedContainer(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero : const Duration(milliseconds: 150),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: focused
                  ? theme.colorScheme.primary
                  : theme.colorScheme.outlineVariant.withValues(alpha: .45),
              width: focused ? 2 : 1,
            ),
          ),
        ),
        child: widget.child,
      ),
    );
  }
}
