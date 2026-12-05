import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/app_info_service.dart';
import '../ui/fx.dart';
import '../ui/widgets/slowlight_logo.dart';

/// 产品身份与版本信息页。
class AboutScreen extends StatefulWidget {
  /// Test seam; production uses the existing AppInfoService.
  final Future<PackageInfo> Function()? infoLoader;

  /// Test seam for live remote version queries.
  final Future<ServerVersionInfo> Function()? serverInfoLoader;

  /// Test seam; production reads the compile-time injected build metadata.
  final ClientBuildInfo? buildInfo;

  const AboutScreen({
    super.key,
    this.infoLoader,
    this.serverInfoLoader,
    this.buildInfo,
  });

  @override
  State<AboutScreen> createState() => _AboutScreenState();
}

class _AboutScreenState extends State<AboutScreen> {
  late Future<PackageInfo> _packageInfo;
  late Future<ServerVersionInfo> _serverInfo;
  late final ClientBuildInfo _buildInfo;

  @override
  void initState() {
    super.initState();
    _buildInfo = widget.buildInfo ?? ClientBuildInfo.fromEnvironment();
    _packageInfo =
        (widget.infoLoader?.call() ?? AppInfoService.instance.load());
    _serverInfo = (widget.serverInfoLoader?.call() ??
        AppInfoService.instance.loadServerVersion());
  }

  void _reloadInfo() {
    setState(() {
      _packageInfo =
          (widget.infoLoader?.call() ?? AppInfoService.instance.load());
    });
  }

  void _reloadServerInfo() {
    setState(() {
      _serverInfo = (widget.serverInfoLoader?.call() ??
          AppInfoService.instance.loadServerVersion());
    });
  }

  String _formatTime(String? raw, {String missing = '未提供'}) {
    if (raw == null || raw.isEmpty) return missing;
    final date = DateTime.tryParse(raw)?.toLocal();
    if (date == null) return missing;
    String two(int number) => number.toString().padLeft(2, '0');
    return '${date.year}-${two(date.month)}-${two(date.day)} '
        '${two(date.hour)}:${two(date.minute)}';
  }

  /// Client provenance is either fully present in the binary or absent;
  /// `未提供` is reserved for a server that answered without metadata.
  String get _clientBuildMissing => '未注入';

  Widget _clientDetails(BuildContext context) {
    final hash = _buildInfo.commitHash;
    return Column(
      children: [
        _info(context, '客户端代码 Hash', hash ?? _clientBuildMissing,
            selectable: hash != null),
        _info(context, '客户端提交时间',
            _formatTime(_buildInfo.commitTime, missing: _clientBuildMissing)),
      ],
    );
  }

  Widget _serverDetails(BuildContext context) {
    return FutureBuilder<ServerVersionInfo>(
      future: _serverInfo,
      builder: (context, snapshot) {
        final loading = snapshot.connectionState == ConnectionState.waiting;
        final failed = snapshot.hasError;
        final data = snapshot.data;
        final pending = loading ? '查询中…' : (failed ? '未确认' : '未提供');
        return Column(
          children: [
            _info(context, '服务端版本',
                loading ? '查询中…' : (failed ? '查询失败' : data?.version ?? '未提供')),
            _info(context, '服务端代码 Hash', data?.commitHash ?? pending,
                selectable: data?.commitHash != null),
            _info(context, '服务端提交时间',
                _formatTime(data?.commitTime, missing: pending)),
            _info(context, '服务端部署时间',
                _formatTime(data?.deployedAt, missing: pending)),
            Align(
              alignment: Alignment.centerRight,
              child: FxButton(
                label: loading ? '查询中…' : '重新查询服务端版本',
                size: FxButtonSize.sm,
                variant: FxButtonVariant.ghost,
                onPressed: loading ? null : _reloadServerInfo,
              ),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const FxPageHeader(title: '关于所行映我'),
            Expanded(
              child: FutureBuilder<PackageInfo>(
                future: _packageInfo,
                builder: (context, snapshot) {
                  final info = snapshot.data;
                  final failed = snapshot.hasError;
                  return ListView(
                    padding: const EdgeInsets.fromLTRB(24, 22, 24, 40),
                    children: [
                      Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 640),
                          child: Column(
                            children: [
                              const Center(child: SlowlightLogo(size: 92)),
                              const SizedBox(height: 14),
                              Center(
                                child: Text(
                                  '所行映我 · Slowlight',
                                  style: SlowlightTypography.hero(context),
                                ),
                              ),
                              const SizedBox(height: 8),
                              Center(
                                child: Text(
                                  '行为留下轨迹，时间让自我显影',
                                  textAlign: TextAlign.center,
                                  style: SlowlightTypography.secondary(
                                    context,
                                  ).copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 24),
                              _info(
                                context,
                                theme.platform == TargetPlatform.android
                                    ? 'APK 版本'
                                    : '客户端版本',
                                info == null
                                    ? (failed ? '读取失败' : '读取中…')
                                    : '${info.version}+${info.buildNumber}',
                              ),
                              _clientDetails(context),
                              if (failed) ...[
                                const SizedBox(height: 8),
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: FxButton(
                                    label: '重试读取版本',
                                    size: FxButtonSize.sm,
                                    variant: FxButtonVariant.ghost,
                                    onPressed: _reloadInfo,
                                  ),
                                ),
                              ],
                              _serverDetails(context),
                              _info(context, '数据', '本地优先 · 你的记录属于你'),
                              _info(context, '开源许可', '许可证待定'),
                              _link(
                                context,
                                '项目主页',
                                'https://github.com/z7ping/Slowlight',
                              ),
                              const SizedBox(height: 28),
                              _dataExplanation(context),
                              const SizedBox(height: 18),
                              Text(
                                '所行映我不是给人打分的教练，而是一面能记住行为和解释的镜子。',
                                textAlign: TextAlign.center,
                                style: SlowlightTypography.caption(
                                  context,
                                ).copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _dataExplanation(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: .45),
        borderRadius: BorderRadius.circular(SlowlightRadius.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('数据说明', style: SlowlightTypography.cardTitle(context)),
          const SizedBox(height: 10),
          _dataPoint(context, '本地优先', '记录默认保存在本机。'),
          _dataPoint(context, '云端数据', '登录后可使用服务端数据；切换模式不会自动上传本地模式中的记录。'),
          _dataPoint(context, 'AI 服务', '启用后，相关内容会发送到你选择的 AI 服务。'),
          _dataPoint(context, '可控范围', '你可以在设置中调整数据同步和 AI 服务。'),
        ],
      ),
    );
  }

  Widget _dataPoint(BuildContext context, String title, String text) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '•  ',
            style: SlowlightTypography.secondary(context).copyWith(
              color: theme.colorScheme.primary,
              fontWeight: FontWeight.w700,
            ),
          ),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '$title：',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  TextSpan(text: text),
                ],
              ),
              style: SlowlightTypography.secondary(
                context,
              ).copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }

  Widget _link(BuildContext context, String title, String url) {
    final theme = Theme.of(context);
    return FxInkWell(
      onTap: () =>
          launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
      child: Container(
        constraints: const BoxConstraints(minHeight: 52),
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(color: theme.colorScheme.outlineVariant),
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: SlowlightTypography.secondary(
                  context,
                ).copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            Text(
              'GitHub',
              style: SlowlightTypography.secondary(
                context,
              ).copyWith(color: theme.colorScheme.primary),
            ),
            const SizedBox(width: 4),
            Icon(LucideIcons.externalLink,
                size: 15, color: theme.colorScheme.primary),
          ],
        ),
      ),
    );
  }

  Widget _info(BuildContext context, String title, String value,
      {bool selectable = false}) {
    final theme = Theme.of(context);
    return Container(
      constraints: const BoxConstraints(minHeight: 52),
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: SlowlightTypography.secondary(
              context,
            ).copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: selectable
                ? SelectableText(
                    value,
                    textAlign: TextAlign.end,
                    style: SlowlightTypography.secondary(context).copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  )
                : Text(
                    value,
                    textAlign: TextAlign.end,
                    style: SlowlightTypography.secondary(context).copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
