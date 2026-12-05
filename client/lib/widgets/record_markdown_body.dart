import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/record_draft.dart';
import '../ui/fx.dart';

/// Read-only Markdown within the existing record detail scroll surface.
/// External content is data, not executable HTML or a resource loader.
class RecordMarkdownBody extends StatelessWidget {
  const RecordMarkdownBody({super.key, required this.data});

  final String data;

  static bool canOpenLink(String? href) =>
      href != null && href.isNotEmpty && validRecordUrl(href);

  Future<void> _openLink(BuildContext context, String? href) async {
    if (!canOpenLink(href)) {
      FxNotice.warning(context, '仅支持有效的 HTTP(S) 链接');
      return;
    }
    try {
      if (!await launchUrl(Uri.parse(href!), mode: LaunchMode.externalApplication)
          && context.mounted) {
        FxNotice.warning(context, '无法打开链接');
      }
    } catch (_) {
      if (context.mounted) FxNotice.warning(context, '无法打开链接');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final body = SlowlightTypography.body(context);
    final section = SlowlightTypography.sectionTitle(context);
    final heading = SlowlightTypography.cardTitle(context);
    final code = body.copyWith(fontFamily: 'monospace');
    final subtle = fxSubtleSurface(context);
    final border = fxDivider(context);
    final decoration = BoxDecoration(
      color: subtle,
      borderRadius: BorderRadius.circular(SlowlightRadius.md),
    );
    return MarkdownBody(
      data: data,
      selectable: true,
      fitContent: false,
      // Upstream otherwise loads network, file and asset images. This
      // callback is invoked for all parsed image destinations.
      imageBuilder: (uri, title, alt) => Text(
        alt == null || alt.trim().isEmpty
            ? '图片（未加载）'
            : '图片（未加载）：$alt',
        style: SlowlightTypography.secondary(context),
      ),
      onTapLink: (_, href, __) => _openLink(context, href),
      styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
        p: body,
        h1: section,
        h2: section,
        h3: heading,
        h4: heading,
        h5: body.copyWith(fontWeight: FontWeight.w600),
        h6: body.copyWith(fontWeight: FontWeight.w600),
        a: body.copyWith(
          color: activePalette.accent,
          decoration: TextDecoration.underline,
        ),
        code: code.copyWith(backgroundColor: subtle),
        blockquote: body.copyWith(color: theme.colorScheme.onSurfaceVariant),
        blockquoteDecoration: decoration,
        blockquotePadding: const EdgeInsets.all(SlowlightSpacing.md),
        codeblockDecoration: decoration,
        codeblockPadding: const EdgeInsets.all(SlowlightSpacing.md),
        blockSpacing: SlowlightSpacing.md,
        listIndent: SlowlightSpacing.xxxl,
        listBullet: body,
        tableBody: body,
        tableHead: body.copyWith(fontWeight: FontWeight.w600),
        tableBorder: TableBorder.all(color: border),
        tableCellsPadding: const EdgeInsets.all(SlowlightSpacing.md),
        // Horizontal scrolling stays confined to wide tables/code blocks.
        tableColumnWidth: const IntrinsicColumnWidth(),
        horizontalRuleDecoration: BoxDecoration(
          border: Border(top: BorderSide(color: border)),
        ),
        textScaler: MediaQuery.textScalerOf(context),
      ),
    );
  }
}
