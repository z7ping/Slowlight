import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../models/read_state.dart';
import '../repositories/migration_history_repository.dart';
import '../services/data_mode_manager.dart';
import '../services/migration_service.dart';
import '../theme/app_theme.dart';
import '../ui/fx.dart';

/// An absent or unrecognized audit status is not proof of success.
String migrationHistoryStatusLabel(Object? status) => switch (status) {
  'succeeded' => '成功',
  'failed' => '待核对',
  'running' => '结果未确认',
  _ => '状态待核对',
};

class MigrationHistoryDialog extends StatefulWidget {
  const MigrationHistoryDialog({super.key, this.fullScreen = false});

  final bool fullScreen;

  static Future<void> show(BuildContext context) async {
    if (Theme.of(context).platform == TargetPlatform.android) {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => const Scaffold(
            body: SafeArea(
              child: MigrationHistoryDialog(fullScreen: true),
            ),
          ),
        ),
      );
      return;
    }
    await FxDialog.show<void>(
      context: context,
      width: 720,
      title: '迁移历史',
      showCloseButton: false,
      child: const MigrationHistoryDialog(),
    );
  }

  @override
  State<MigrationHistoryDialog> createState() => _MigrationHistoryDialogState();
}

class _MigrationHistoryDialogState extends State<MigrationHistoryDialog> {
  final _repository = MigrationHistoryRepository();
  late String _source = DataModeManager().isLocal ? 'local' : 'cloud';
  final _read = ReadState<List<Map<String, dynamic>>>();
  int? _retryingId;

  @override
  void initState() {
    super.initState();
    DataModeManager().addListener(_modeChanged);
    _reload();
  }

  @override
  void dispose() {
    DataModeManager().removeListener(_modeChanged);
    _read.reset();
    super.dispose();
  }

  void _modeChanged() {
    if (!mounted) return;
    _source = DataModeManager().isLocal ? 'local' : 'cloud';
    _read.reset();
    _reload();
  }

  Future<void> _reload() async {
    if (!mounted) return;
    final source = _source;
    final generation = DataModeManager().generation;
    final version = _read.begin((source, generation));
    setState(() {});
    try {
      final reports = await (source == 'local' ? _repository.local() : _repository.cloud());
      if (!mounted || generation != DataModeManager().generation ||
          !_read.accepts(version)) return;
      setState(() => _read.complete(version, reports));
    } catch (error) {
      if (!mounted || generation != DataModeManager().generation ||
          !_read.accepts(version)) return;
      setState(() => _read.fail(version, error));
    }
  }

  Widget _readNotice() => Row(children: [
    Expanded(child: Text(_read.loading ? '正在刷新 · 上次记录'
        : '刷新失败 · 上次记录', style: SlowlightTypography.caption(context))),
    if (!_read.loading)
      FxButton(label: '重试', size: FxButtonSize.sm, onPressed: _reload),
  ]);

  @override
  Widget build(BuildContext context) {
    final cloudMode = DataModeManager().isCloud;
    if (widget.fullScreen) return _mobilePage(context, cloudMode);
    final theme = Theme.of(context);
    return SizedBox(
      width: 660,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (cloudMode) ...[
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: FxSegmented(
                labels: const ['云端审计', '本机记录'],
                selectedIndex: _source == 'cloud' ? 0 : 1,
                onChanged: (index) {
                  _source = index == 0 ? 'cloud' : 'local';
                  _reload();
                },
              ),
            ),
            const SizedBox(height: SlowlightSpacing.xl),
          ] else ...[
            const FxChip(label: '本机记录', variant: FxChipVariant.secondary),
            const SizedBox(height: SlowlightSpacing.xl),
          ],
          ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: 180,
              maxHeight: (MediaQuery.sizeOf(context).height - 260).clamp(
                240,
                480,
              ),
            ),
            child: Builder(
              builder: (context) {
                if (_read.phase == ReadPhase.initialLoading) {
                  return const FxSkeletonPage(kind: FxSkeletonPageKind.entities);
                }
                if (!_read.confirmed) return _errorState();
                final reports = _read.value!;
                final notice = _read.loading || _read.error != null;
                if (reports.isEmpty && !notice) return _emptyState();
                return ListView(
                  children: [
                    if (notice) _readNotice(),
                    for (final report in reports)
                      Padding(padding: const EdgeInsets.only(bottom: SlowlightSpacing.xs),
                          child: _report(report)),
                  ],
                );
              },
            ),
          ),
          const SizedBox(height: SlowlightSpacing.xl),
          Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: SlowlightSpacing.md,
            runSpacing: SlowlightSpacing.md,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 500),
                child: Text(
                  _source == 'local'
                      ? '本机失败记录仅核对原始云端回执，不会再次导入。'
                      : '云端审计不包含原始用户内容或应用密钥。',
                  style: SlowlightTypography.caption(
                    context,
                  ).copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
              FxButton(
                label: '关闭',
                icon: LucideIcons.x,
                variant: FxButtonVariant.outline,
                onPressed:
                    () => Navigator.of(context, rootNavigator: true).pop(),
              ),
            ],
          ),
        ],
      ),
    );
  }


  /// Android history is a normal secondary page; desktop keeps its dialog.
  /// A SliverList preserves lazy report rendering without a tall empty panel.
  Widget _mobilePage(BuildContext context, bool cloudMode) {
    final theme = Theme.of(context);
    final hint = _source == 'local'
        ? '本机失败记录仅核对原始云端回执，不会再次导入。'
        : '云端审计不包含原始用户内容或应用密钥。';

    return Column(
      children: [
        const FxPageHeader(title: '迁移历史', centerTitle: true),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: SlowlightSpacing.xxxl,
            ),
            child: Builder(
              builder: (context) {
                final slivers = <Widget>[
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.only(
                        top: SlowlightSpacing.xxxl,
                        bottom: SlowlightSpacing.xl,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '历史来源',
                            style: SlowlightTypography.caption(context).copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: SlowlightSpacing.md),
                          if (cloudMode)
                            FxSegmented(
                              labels: const ['云端审计', '本机记录'],
                              selectedIndex: _source == 'cloud' ? 0 : 1,
                              onChanged: (index) {
                                final selected =
                                    index == 0 ? 'cloud' : 'local';
                                if (_source == selected) return;
                                _source = selected;
                                _reload();
                              },
                            )
                          else
                            const FxChip(
                              label: '当前仅查看本机记录',
                              variant: FxChipVariant.secondary,
                            ),
                        ],
                      ),
                    ),
                  ),
                ];
                if (_read.phase == ReadPhase.initialLoading) {
                  slivers.add(
                    const SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.all(SlowlightSpacing.page),
                        child: FxSkeletonGroup(child: FxSkeletonContent(kind: FxSkeletonPageKind.entities)),
                      ),
                    ),
                  );
                } else if (!_read.confirmed) {
                  slivers.add(
                    SliverToBoxAdapter(
                      child: FxCard(
                        expanded: true,
                        padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
                        child: _errorState(),
                      ),
                    ),
                  );
                } else {
                  final reports = _read.value!;
                  final notice = _read.loading || _read.error != null;
                  if (notice) slivers.add(SliverToBoxAdapter(child: _readNotice()));
                  if (reports.isEmpty && !notice) {
                    slivers.add(
                      SliverToBoxAdapter(
                        child: FxCard(
                          expanded: true,
                          padding: EdgeInsets.zero,
                          child: FxEmptyState(
                            icon: LucideIcons.history,
                            title: _source == 'local'
                                ? '还没有本机迁移记录'
                                : '还没有云端审计记录',
                            emojiSize: SlowlightIconSize.xl,
                            padding: const EdgeInsets.symmetric(
                              horizontal: SlowlightSpacing.xxxl,
                              vertical: SlowlightSpacing.page,
                            ),
                          ),
                        ),
                      ),
                    );
                  } else {
                    slivers.add(
                      SliverList(
                        delegate: SliverChildBuilderDelegate(
                          (context, index) => Padding(
                            padding: const EdgeInsets.only(
                              bottom: SlowlightSpacing.md,
                            ),
                            child: _report(reports[index]),
                          ),
                          childCount: reports.length,
                        ),
                      ),
                    );
                  }
                }
                slivers.add(
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: SlowlightSpacing.xl,
                      ),
                      child: Text(
                        hint,
                        style: SlowlightTypography.caption(context).copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                );
                return CustomScrollView(
                  key: ValueKey('migration-history-' + _source),
                  slivers: slivers,
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  Widget _errorState() {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(LucideIcons.triangleAlert, color: theme.colorScheme.error),
          const SizedBox(height: SlowlightSpacing.xs),
          Text(
            '读取${_source == 'local' ? '本机' : '云端'}迁移历史失败',
            style: SlowlightTypography.cardTitle(context),
          ),
          const SizedBox(height: 4),
          Text(
            '请检查连接后重新加载。',
            textAlign: TextAlign.center,
            style: SlowlightTypography.caption(
              context,
            ).copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: SlowlightSpacing.md),
          FxButton(
            label: '重新加载',
            variant: FxButtonVariant.outline,
            size: FxButtonSize.sm,
            onPressed: _reload,
          ),
        ],
      ),
    );
  }

  Widget _emptyState() {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            LucideIcons.history,
            size: 30,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: SlowlightSpacing.xs),
          Text(
            _source == 'local' ? '还没有本机迁移记录' : '还没有云端审计记录',
            style: SlowlightTypography.cardTitle(context),
          ),
        ],
      ),
    );
  }

  Widget _report(Map<String, dynamic> report) {
    final status = report['status']?.toString() ?? 'unknown';
    final local = report['source'] == 'local';
    final id = (report['id'] as num?)?.toInt();
    final pendingRecovery = local &&
        (status == 'failed' || status == 'running') && id != null;
    final accountId = (report['cloud_account_id'] as num?)?.toInt();
    final canRetry = pendingRecovery && accountId != null && accountId > 0;
    final theme = Theme.of(context);
    return FxCard(
      padding: const EdgeInsets.all(SlowlightSpacing.md),
      expanded: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                local ? LucideIcons.monitor : LucideIcons.cloud,
                size: 18,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: SlowlightSpacing.xs),
              Expanded(
                child: Text(
                  _formatTime(report['created_at']),
                  style: SlowlightTypography.secondary(
                    context,
                  ).copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: 8),
              _statusBadge(status),
            ],
          ),
          const SizedBox(height: SlowlightSpacing.xs),
          Text(
            '${local ? '本机记录' : '云端审计'} · ${_policy(report['conflict_policy'])}',
            style: SlowlightTypography.caption(
              context,
            ).copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: SlowlightSpacing.md),
          _countLine('扫描', report['scanned']),
          const SizedBox(height: 4),
          _countLine('写入', report['created']),
          if (_error(report).isNotEmpty) ...[
            const SizedBox(height: SlowlightSpacing.xs),
            Text(
              _error(report),
              style: SlowlightTypography.caption(
                context,
              ).copyWith(color: theme.colorScheme.error),
            ),
          ],
          if (pendingRecovery && !canRetry) ...[
            const SizedBox(height: SlowlightSpacing.xs),
            Text(
              '旧记录缺少原云端账号信息，不能自动恢复映射',
              style: SlowlightTypography.caption(context)
                  .copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
          if (canRetry) ...[
            const SizedBox(height: SlowlightSpacing.md),
            Align(
              alignment: Alignment.centerRight,
              child: FxButton(
                label: _retryingId == id ? '核对中…' : '核对并恢复',
                icon: LucideIcons.refreshCw,
                variant: FxButtonVariant.outline,
                size: FxButtonSize.sm,
                onPressed: _retryingId == null && _read.phase == ReadPhase.ready
                    ? () => _retry(report) : null,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _statusBadge(String status) {
    final theme = Theme.of(context);
    final failed = status == 'failed';
    final succeeded = status == 'succeeded';
    final color = failed
        ? theme.colorScheme.error
        : succeeded
            ? theme.colorScheme.primary
            : theme.colorScheme.tertiary;
    final label = migrationHistoryStatusLabel(status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .10),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: SlowlightTypography.caption(
          context,
        ).copyWith(fontWeight: FontWeight.w600, color: color),
      ),
    );
  }

  Widget _countLine(String label, Object? value) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 48,
          child: Text(
            label,
            style: SlowlightTypography.caption(
              context,
            ).copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
        Expanded(
          child: Text(
            _counts(value),
            style: SlowlightTypography.caption(context),
          ),
        ),
      ],
    );
  }

  Future<void> _retry(Map<String, dynamic> report) async {
    final id = (report['id'] as num?)?.toInt();
    if (id == null || _read.phase != ReadPhase.ready || _retryingId != null) return;
    setState(() => _retryingId = id);
    try {
      await MigrationService().recoverReport(id);
      if (!mounted) return;
      _message('已核对原始云端回执并恢复本机映射');
      _reload();
    } catch (error) {
      if (mounted) {
        _message('尚未确认云端已提交，不会再次导入：$error');
        _reload();
      }
    } finally {
      if (mounted) setState(() => _retryingId = null);
    }
  }

  void _message(String text) {
    FxNotice.showContent(context, Text(text));
  }

  String _formatTime(Object? value) {
    final raw = value?.toString() ?? '';
    final time = DateTime.tryParse(raw)?.toLocal();
    if (time == null) return raw.isEmpty ? '未知时间' : raw;
    String two(int value) => value.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}';
  }

  String _error(Map<String, dynamic> report) {
    final error = report['error_summary']?.toString().trim() ?? '';
    return error.isEmpty ? '' : '错误：$error';
  }

  String _policy(Object? value) => switch (value) {
    'local' => '保留本地，云端留备份',
    'cloud' => '保留云端',
    'both' => '两份都保留',
    _ => '策略未确认',
  };

  String _counts(Object? value) {
    try {
      final raw =
          value is Map
              ? Map<String, dynamic>.from(value)
              : Map<String, dynamic>.from(
                jsonDecode(value?.toString() ?? '{}') as Map,
              );
      const labels = {
        'lists': '清单',
        'tasks': '任务',
        'subtasks': '子任务',
        'habits': '习惯',
        'habit_logs': '打卡',
        'sessions': '专注',
        'record_types': '类型',
        'record_sources': '来源',
        'output_records': '成果',
        'summary_records': '总结',
        'record_external_keys': '外部身份',
        'output_record_tags': '成果标签',
        'summary_record_tags': '总结标签',
        'record_links': '显式关联',
      };
      return labels.entries
          .where((item) => !item.key.startsWith('record_') &&
              !item.key.startsWith('output_') && !item.key.startsWith('summary_') ||
              raw.containsKey(item.key))
          .map((item) => '${item.value} ${raw[item.key] ?? '—'}')
          .join(' · ');
    } catch (_) {
      return '统计摘要不可用';
    }
  }
}
