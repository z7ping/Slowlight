import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter/services.dart';

import '../screens/conflict_screen.dart';
import '../services/cloud_sync_coordinator.dart';
import '../services/auth_service.dart';
import '../services/data_mode_manager.dart';
import '../services/sync_service.dart';
import '../ui/fx.dart';
import '../ui/sync_status_text.dart';

/// UI wording is deliberately weaker than a server-confirmed sync receipt.
/// A cleared queue alone is not evidence that cloud writes succeeded.
String syncDetailResultLabel({
  required bool busy,
  required bool failed,
  required bool conflictsKnown,
  required int conflictCount,
  required int pendingCount,
  SyncQueueRunEvidence? lastQueueRun,
  bool networkUnreachable = false,
  bool standalonePendingUnknown = false,
}) {
  final phase = cloudSyncViewState(
    status: failed ? SyncStatusEnum.error : SyncStatusEnum.idle,
    isSyncing: busy,
    conflictCheckFailed: !conflictsKnown,
    conflictCount: conflictCount,
    pendingCount: pendingCount,
    lastQueueRun: lastQueueRun,
    networkUnreachable: networkUnreachable,
    standalonePendingUnknown: standalonePendingUnknown,
  );
  return switch (phase) {
    CloudSyncViewState.syncing => '同步中',
    CloudSyncViewState.conflict => '冲突待处理',
    CloudSyncViewState.partial =>
      '部分成功（已处理 ${lastQueueRun!.processed} 项，'
          '未完成 ${lastQueueRun.failed} 项）',
    CloudSyncViewState.networkUnreachable => '网络不可达（可能离线）',
    CloudSyncViewState.failed => '同步未完成',
    CloudSyncViewState.unknown => (lastQueueRun?.unknown ?? 0) > 0
        ? '写入结果待确认' : '状态待确认',
    CloudSyncViewState.pending => '待同步',
    CloudSyncViewState.idle => '无待处理项',
  };
}

/// Failed/unknown writes must be reconciled before any user-triggered replay.
/// SyncService uses conflict status for ambiguous creates; one global error
/// does not prove the entire failed batch is safe to submit again.
bool syncMayStartUserRetry({
  required SyncStatusEnum status,
  required bool conflictsKnown,
  required int conflictCount,
  required bool hasRequestError,
  bool failuresKnown = true,
  int pendingFailureCount = 0,
  bool verifiedAfterFailure = false,
  bool standalonePendingKnown = true,
}) =>
    status != SyncStatusEnum.syncing &&
    (status == SyncStatusEnum.idle || verifiedAfterFailure) &&
    conflictsKnown &&
    conflictCount == 0 &&
    failuresKnown &&
    standalonePendingKnown &&
    pendingFailureCount == 0 &&
    (!hasRequestError || verifiedAfterFailure);

/// A failed conflict read is an unknown status, never a healthy pill.
bool shouldShowCloudSyncBadge({
  required bool showHealthy,
  required bool conflictReadFailed,
  required int pendingCount,
  required int conflictCount,
  required SyncStatusEnum status,
  bool standalonePendingUnknown = false,
}) => showHealthy || conflictReadFailed || standalonePendingUnknown || pendingCount > 0 ||
    conflictCount > 0 || status != SyncStatusEnum.idle;

/// 同步状态指示器 — 显示在 AppBar 或 Drawer
class SyncStatusBadge extends StatelessWidget {
  final bool showHealthy;
  final bool showLocal;

  const SyncStatusBadge({
    super.key,
    this.showHealthy = false,
    this.showLocal = false,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: DataModeManager(),
      builder: (context, _) {
        if (DataModeManager().isLocal) {
          return showLocal
              ? _statusPill(
                context,
                icon: LucideIcons.circleCheck,
                text: '本地数据',
                color: Theme.of(context).colorScheme.primary,
              )
              : const SizedBox.shrink();
        }

        return ListenableBuilder(
          listenable: SyncService(),
          builder: (context, _) {
            final sync = SyncService();
            return ListenableBuilder(
              listenable: Listenable.merge([
                CloudSyncCoordinator().standalonePendingCount,
                CloudSyncCoordinator().standalonePendingUnknown,
                CloudSyncCoordinator().isSyncing,
                CloudSyncCoordinator().lastIntentRun,
              ]),
              builder: (context, _) {
                final coordinator = CloudSyncCoordinator();
                final pending = sync.pendingCount +
                    coordinator.standalonePendingCount.value;
                final pendingUnknown = coordinator.standalonePendingUnknown.value;
                final status = coordinator.status;
                return FutureBuilder<List<Map<String, dynamic>>>(
                  future: sync.getAllConflicts(),
                  builder: (context, snapshot) {
                    final conflicts = snapshot.data ?? const [];
                    if (!shouldShowCloudSyncBadge(
                      showHealthy: showHealthy,
                      // Do not flash a transient badge on every healthy
                      // FutureBuilder reload; show unknown only on real error.
                      conflictReadFailed: snapshot.hasError,
                      standalonePendingUnknown: pendingUnknown,
                      pendingCount: pending,
                      conflictCount: conflicts.length,
                      status: status,
                    )) {
                      return const SizedBox.shrink();
                    }
                    final phase = cloudSyncViewState(
                      status: status,
                      isSyncing: false,
                      conflictCheckFailed: snapshot.hasError,
                      conflictCount: conflicts.length,
                      pendingCount: pending,
                      lastQueueRun: coordinator.lastRunEvidence,
                      networkUnreachable: coordinator.networkUnreachable,
                      standalonePendingUnknown: pendingUnknown,
                    );
                    final label = switch (phase) {
                      CloudSyncViewState.syncing => '同步中',
                      CloudSyncViewState.conflict =>
                        '${conflicts.length} 个冲突',
                      CloudSyncViewState.partial => '部分成功 · 待核对',
                      CloudSyncViewState.networkUnreachable => '网络不可达',
                      CloudSyncViewState.failed => '同步失败',
                      CloudSyncViewState.unknown =>
                        (coordinator.lastRunEvidence?.unknown ?? 0) > 0
                            ? '写入待核对' : '状态待核对',
                      CloudSyncViewState.pending => '$pending 待同步',
                      CloudSyncViewState.idle => _getStatusText(status),
                    };
                    return FxGestureDetector(
                      onTap: () => showDetails(context, sync),
                      child: _statusPill(
                        context,
                        icon: status == SyncStatusEnum.error
                            ? LucideIcons.cloudOff : LucideIcons.cloud,
                        text: label,
                        color: _getColor(status, context),
                        loading: phase == CloudSyncViewState.syncing,
                      ),
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _statusPill(
    BuildContext context, {
    required IconData icon,
    required String text,
    required Color color,
    bool loading = false,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (loading)
            SizedBox(
              width: 12,
              height: 12,
              child: FxCircularProgress(strokeWidth: 1.5, color: color),
            )
          else
            Icon(icon, size: 13, color: color),
          const SizedBox(width: 6),
          Text(
            text,
            style: SlowlightTypography.caption(
              context,
            ).copyWith(color: color, fontWeight: FontWeight.w500),
          ),
        ],
      ),
    );
  }

  Color _getColor(SyncStatusEnum status, BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    switch (status) {
      case SyncStatusEnum.idle:
        return scheme.onSurfaceVariant;
      case SyncStatusEnum.syncing:
        return scheme.primary;
      case SyncStatusEnum.error:
        return scheme.error;
    }
  }

  String _getStatusText(SyncStatusEnum status) {
    switch (status) {
      case SyncStatusEnum.idle:
        return '同步待机';
      case SyncStatusEnum.syncing:
        return '同步中';
      case SyncStatusEnum.error:
        return '同步失败';
    }
  }


  static void showDetails(BuildContext context, SyncService sync) {
    final notice = FxNotice.capture(context);
    Widget content(BuildContext ctx) => _SyncStatusDetails(
      sync: sync,
      notice: notice,
      onConflicts: () {
        Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => const ConflictScreen(),
        ));
      },
    );

    if (SlowlightPlatformDensity.usesMobileTouchTargets) {
      FxSheet.show(
        context: context,
        useSafeArea: true,
        showCloseButton: false,
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.88,
        ),
        builder: content,
      );
    } else {
      FxDialog.show(
        context: context,
        width: 480,
        showCloseButton: false,
        child: content(context),
      );
    }
  }
}

/// 跨平台共享内容，承载方式由既有 FxDialog / FxSheet 负责。
class _SyncStatusDetails extends StatefulWidget {
  const _SyncStatusDetails({
    required this.sync,
    required this.notice,
    required this.onConflicts,
  });

  final SyncService sync;
  final FxNoticeHandle notice;
  final VoidCallback onConflicts;

  @override
  State<_SyncStatusDetails> createState() => _SyncStatusDetailsState();
}

class _SyncStatusDetailsState extends State<_SyncStatusDetails> {
  late Future<List<Map<String, dynamic>>> _conflicts;
  late Future<List<SyncPendingFailure>> _failures;
  bool _expanded = false;
  bool _showAllFailures = false;
  bool _retrying = false;
  String? _feedback;
  String? _requestError;
  bool _conflictReadFailed = false;
  // A successful read-only reconciliation can unlock a new explicit attempt;
  // a stale global error by itself is not proof that queued writes are unsafe.
  bool _verifiedRetrySafe = false;
  late final Future<({int accountId, int generation})?> _openingScope;
  bool _scopeExpired = false;

  Future<({int accountId, int generation})?> _captureScope() async {
    final mode = DataModeManager();
    final generation = mode.generation;
    final id = (await AuthService.getUser())?.id;
    if (id == null || !mode.isCloud || generation != mode.generation) return null;
    return (accountId: id, generation: generation);
  }

  Future<({int accountId, int generation})> _requireOpeningScope() async {
    final scope = await _openingScope;
    if (scope == null || !DataModeManager().isCloud ||
        DataModeManager().generation != scope.generation ||
        (await AuthService.getUser())?.id != scope.accountId ||
        DataModeManager().generation != scope.generation) {
      if (mounted && !_scopeExpired) {
        setState(() {
          _scopeExpired = true;
          _verifiedRetrySafe = false;
          _feedback = '账号或数据模式已变化，请关闭后重新打开同步状态。';
        });
      }
      throw StateError('同步状态所属账号已变化');
    }
    return scope;
  }

  Future<List<Map<String, dynamic>>> _readConflicts() async {
    final scope = await _requireOpeningScope();
    return widget.sync.getAllConflicts(expectedAccountId: scope.accountId,
        expectedGeneration: scope.generation);
  }

  Future<List<SyncPendingFailure>> _readFailures() async {
    final scope = await _requireOpeningScope();
    return widget.sync.getPendingFailures(expectedAccountId: scope.accountId,
        expectedGeneration: scope.generation);
  }

  @override
  void initState() {
    super.initState();
    _openingScope = _captureScope();
    _conflicts = _readConflicts();
    _failures = _readFailures();
  }

  Future<void> _verifyOnly() async {
    if (_retrying || _scopeExpired) return;
    setState(() {
      _retrying = true;
      _verifiedRetrySafe = false;
      _feedback = null;
    });
    try {
      // Only remote GETs and local queue bookkeeping for provably applied
      // writes. Never reissue a failed or ambiguous remote mutation.
      final scope = await _requireOpeningScope();
      final reconciliation = await widget.sync.reconcileFailedWrites(
          expectedAccountId: scope.accountId, expectedGeneration: scope.generation);
      final completions = await CloudSyncCoordinator().reconcileSentCompletions(
          expectedAccountId: scope.accountId, expectedGeneration: scope.generation);
      final records = const bool.fromEnvironment('SLOWLIGHT_RECORDS_PREVIEW')
          ? await CloudSyncCoordinator().reconcileSentRecords(
              expectedAccountId: scope.accountId, expectedGeneration: scope.generation)
          : const SyncReconciliationReport(verified:0,conflicts:0,unknown:0);
      final conflicts = await _readConflicts();
      final failures = await _readFailures();
      await _requireOpeningScope();
      await CloudSyncCoordinator().refreshStandalonePendingCount();
      await _requireOpeningScope();
      if (!mounted) return;
      setState(() {
        _conflicts = Future.value(conflicts);
        _failures = Future.value(failures);
        _conflictReadFailed = false;
        _requestError = null;
        _verifiedRetrySafe = reconciliation.unknown + completions.unknown + records.unknown == 0 &&
            reconciliation.conflicts + completions.conflicts + records.conflicts == 0 &&
            conflicts.isEmpty &&
            failures.isEmpty &&
            !CloudSyncCoordinator().standalonePendingUnknown.value;
        _feedback = '远端核对：${reconciliation.verified + completions.verified + records.verified} 项已验证写入，'
            '${reconciliation.conflicts + completions.conflicts + records.conflicts} 项状态不一致，'
            '${reconciliation.unknown + completions.unknown + records.unknown} 项仍未知。'
            '${conflicts.isNotEmpty ? '请先解决同步冲突。' : ''}'
            '本次没有重复提交写入。';
      });
    } catch (error) {
      if (!mounted || _scopeExpired) return;
      setState(() {
        _requestError = error.toString();
        _failures = _readFailures();
        _conflictReadFailed = true;
        _verifiedRetrySafe = false;
        _feedback = '核对失败，结果仍未确认；没有重新提交数据。';
      });
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  Future<void> _retry() async {
    if (_retrying || _scopeExpired ||
        CloudSyncCoordinator().status == SyncStatusEnum.syncing) return;
    final verified = _verifiedRetrySafe;
    if (!verified &&
        (CloudSyncCoordinator().status != SyncStatusEnum.idle ||
            _requestError != null || widget.sync.lastError != null)) {
      await _verifyOnly();
      return;
    }
    setState(() {
      _retrying = true;
      _verifiedRetrySafe = false;
      _requestError = null;
      _feedback = null;
    });
    try {
      // Re-read immediately before sending: a previously closed conflict
      // panel may have left a stale zero-conflicts snapshot on screen.
      final scope = await _requireOpeningScope();
      final before = await _readConflicts();
      final failedRows = await _readFailures();
      await _requireOpeningScope();
      if (!mounted) return;
      if (before.isNotEmpty || failedRows.isNotEmpty ||
          CloudSyncCoordinator().status == SyncStatusEnum.syncing ||
          (!verified &&
              (CloudSyncCoordinator().status != SyncStatusEnum.idle ||
                  widget.sync.lastError != null))) {
        setState(() {
          _conflicts = Future.value(before);
          _failures = Future.value(failedRows);
          _conflictReadFailed = false;
          _feedback = '发现尚未核对的失败记录、冲突或同步状态变化，'
              '没有重新提交数据；请先核对状态。';
        });
        return;
      }
      if (CloudSyncCoordinator().standalonePendingUnknown.value) {
        setState(() {
          _feedback = '待同步数量尚未确认，未重新提交数据；请先核对状态。';
        });
        return;
      }
      final completed = await CloudSyncCoordinator().syncNow(
          expectedAccountId: scope.accountId, expectedGeneration: scope.generation);
      final conflicts = await _readConflicts();
      final failures = await _readFailures();
      await _requireOpeningScope();
      if (!mounted) return;
      final pending = widget.sync.pendingCount +
          CloudSyncCoordinator().standalonePendingCount.value;
      if (cloudSyncFullySettled(
        requestSucceeded: completed,
        status: CloudSyncCoordinator().status,
        conflictCheckFailed: false,
        conflictCount: conflicts.length,
        pendingCount: pending,
        standalonePendingUnknown:
            CloudSyncCoordinator().standalonePendingUnknown.value,
      )) {
        Navigator.of(context).pop();
        widget.notice.show('同步已完成', variant: FxNoticeVariant.success);
        return;
      }
      setState(() {
        _conflicts = Future.value(conflicts);
        _failures = Future.value(failures);
        _conflictReadFailed = false;
        _feedback = CloudSyncCoordinator().status == SyncStatusEnum.error
            ? '本次同步仍未完成，请查看错误或冲突。'
            : '同步请求已执行，仍有待处理项或结果尚未确认。';
      });
    } catch (error) {
      if (!mounted || _scopeExpired) return;
      setState(() {
        _requestError = error.toString();
        _failures = _readFailures();
        _conflictReadFailed = true;
        _verifiedRetrySafe = false;
        _feedback = '同步请求未完成，请查看技术详情。';
      });
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_scopeExpired) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(_feedback!, style: SlowlightTypography.secondary(context)),
          const SizedBox(height: SlowlightSpacing.xl),
          FxButton(
            label: '稍后处理',
            expanded: true,
            variant: FxButtonVariant.outline,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      );
    }
    return ListenableBuilder(
      listenable: widget.sync,
      builder: (context, _) => ListenableBuilder(
        listenable: Listenable.merge([
          CloudSyncCoordinator().standalonePendingCount,
          CloudSyncCoordinator().standalonePendingUnknown,
          CloudSyncCoordinator().isSyncing,
          CloudSyncCoordinator().lastIntentRun,
        ]),
        builder: (context, _) => FutureBuilder<List<Map<String, dynamic>>>(
          future: _conflicts,
          builder: (context, snapshot) {
            final scheme = Theme.of(context).colorScheme;
            final status = CloudSyncCoordinator().status;
            final pending = widget.sync.pendingCount +
                CloudSyncCoordinator().standalonePendingCount.value;
            final pendingUnknown =
                CloudSyncCoordinator().standalonePendingUnknown.value;
            final count = snapshot.data?.length ?? 0;
            final conflictsKnown =
                !_conflictReadFailed &&
                snapshot.connectionState == ConnectionState.done &&
                    !snapshot.hasError;
            final raw = _requestError ?? widget.sync.lastError;
            final hasRaw = raw != null && raw.trim().isNotEmpty;
            final failed = _requestError != null || status == SyncStatusEnum.error;
            final busy = _retrying || status == SyncStatusEnum.syncing;
            return ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.78,
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(SlowlightSpacing.xs),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(SlowlightSpacing.xl),
                          decoration: BoxDecoration(
                            color: (failed ? scheme.error : scheme.primary)
                                .withValues(alpha: 0.09),
                            borderRadius: BorderRadius.circular(SlowlightRadius.lg),
                          ),
                          child: Icon(
                            failed ? LucideIcons.triangleAlert
                                : busy ? LucideIcons.refreshCw : LucideIcons.cloud,
                            size: SlowlightIconSize.xl,
                            color: failed ? scheme.error : scheme.primary,
                          ),
                        ),
                        const SizedBox(width: SlowlightSpacing.xl),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                busy ? '正在同步' :
                                    failed ? '同步未完成' : '同步状态',
                                style: SlowlightTypography.sectionTitle(context),
                              ),
                              const SizedBox(height: SlowlightSpacing.xs),
                              Text(
                                busy ? '正在处理云端与本地数据…'
                                    : failed ? '同步过程中遇到异常，请检查后重试。'
                                        : '查看当前云端数据同步情况。',
                                style: SlowlightTypography.secondary(context)
                                    .copyWith(color: scheme.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                        FxIconButton(
                          icon: LucideIcons.x,
                          tooltip: '关闭同步状态',
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ),
                    const SizedBox(height: SlowlightSpacing.xxxl),
                    Container(
                      padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(SlowlightRadius.lg),
                      ),
                      child: Column(
                        children: [
                          _row(
                            context,
                            '同步结果',
                            syncDetailResultLabel(
                              busy: busy,
                              failed: failed,
                              conflictsKnown: conflictsKnown,
                              conflictCount: count,
                              pendingCount: pending,
                              lastQueueRun: _requestError == null
                                  ? CloudSyncCoordinator().lastRunEvidence : null,
                              networkUnreachable: _requestError == null &&
                                  CloudSyncCoordinator().networkUnreachable,
                              standalonePendingUnknown: pendingUnknown,
                            ),
                            color: failed ? scheme.error : null,
                          ),
                          const SizedBox(height: SlowlightSpacing.xl),
                          _row(context, '待同步数据',
                              pendingUnknown ? '数量待确认' : '$pending 项'),
                          if (!conflictsKnown || count > 0) ...[
                            const SizedBox(height: SlowlightSpacing.xl),
                            _row(context, '同步冲突',
                                !conflictsKnown
                                    ? snapshot.hasError ? '状态待确认' : '核对中…'
                                    : '$count 项'),
                          ],
                        ],
                      ),
                    ),
                    if (failed || hasRaw) ...[
                      const SizedBox(height: SlowlightSpacing.xxxl),
                      Row(
                        children: [
                          Icon(LucideIcons.database,
                              size: SlowlightIconSize.sm,
                              color: scheme.onSurfaceVariant),
                          const SizedBox(width: SlowlightSpacing.md),
                          Expanded(
                            child: Text(
                              syncErrorTitle(raw),
                              style: SlowlightTypography.cardTitle(context),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: SlowlightSpacing.md),
                      Text(
                        syncErrorDescription(raw),
                        style: SlowlightTypography.secondary(context)
                            .copyWith(color: scheme.onSurfaceVariant),
                      ),
                      if (hasRaw) ...[
                        const SizedBox(height: SlowlightSpacing.md),
                        FxActionBar(
                          stackBelow: 280,
                          leading: FxButton(
                            label: _expanded ? '收起技术详情' : '查看技术详情',
                            icon: _expanded
                                ? LucideIcons.chevronUp
                                : LucideIcons.chevronDown,
                            size: FxButtonSize.sm,
                            variant: FxButtonVariant.ghost,
                            onPressed: () =>
                                setState(() => _expanded = !_expanded),
                          ),
                          actions: [
                            FxButton(
                              label: '复制错误',
                              icon: LucideIcons.copy,
                              size: FxButtonSize.sm,
                              variant: FxButtonVariant.ghost,
                              onPressed: () async {
                                await Clipboard.setData(
                                  ClipboardData(text: raw),
                                );
                                widget.notice.show('错误详情已复制');
                              },
                            ),
                          ],
                        ),
                        if (_expanded) ...[
                          const SizedBox(height: SlowlightSpacing.md),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(SlowlightSpacing.xl),
                            decoration: BoxDecoration(
                              color: scheme.surfaceContainerHighest,
                              borderRadius:
                                  BorderRadius.circular(SlowlightRadius.md),
                            ),
                            child: SelectionArea(
                              child: Text(
                                raw,
                                softWrap: true,
                                style: SlowlightTypography.caption(context),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ],
                    // Read-only evidence from the account's actual queue.
                    FutureBuilder<List<SyncPendingFailure>>(
                      future: _failures,
                      builder: (context, failureSnapshot) {
                        if (failureSnapshot.hasError) {
                          return Padding(
                            padding: const EdgeInsets.only(top: SlowlightSpacing.xl),
                            child: Text(
                              '失败明细读取失败，请点击「核对状态」重试',
                              style: SlowlightTypography.secondary(context),
                            ),
                          );
                        }
                        final failures =
                            failureSnapshot.data ?? const <SyncPendingFailure>[];
                        if (failures.isEmpty) return const SizedBox.shrink();
                        final shown = _showAllFailures
                            ? failures
                            : failures.take(3).toList(growable: false);
                        return Padding(
                          padding: const EdgeInsets.only(top: SlowlightSpacing.xl),
                          child: FxCard(
                            expanded: true,
                            padding: const EdgeInsets.all(SlowlightSpacing.xl),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '待核对的失败记录 · ${failures.length} 项',
                                  style: SlowlightTypography.cardTitle(context),
                                ),
                                const SizedBox(height: SlowlightSpacing.md),
                                for (final entry in shown) ...[
                                  Text(
                                    '${entry.entityType} #${entry.entityLocalId}'
                                    ' · ${entry.operation} · 已尝试 ${entry.retryCount} 次',
                                    style: SlowlightTypography.secondary(context),
                                  ),
                                  if (entry.error.isNotEmpty)
                                    SelectionArea(
                                      child: Text(
                                        entry.error,
                                        softWrap: true,
                                        style: SlowlightTypography.caption(context),
                                      ),
                                    ),
                                  const SizedBox(height: SlowlightSpacing.md),
                                ],
                                if (failures.length > 3)
                                  FxButton(
                                    label: _showAllFailures
                                        ? '收起失败明细'
                                        : '查看全部 ${failures.length} 项',
                                    size: FxButtonSize.sm,
                                    variant: FxButtonVariant.ghost,
                                    onPressed: () => setState(
                                      () => _showAllFailures = !_showAllFailures,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                    if (_feedback != null) ...[
                      const SizedBox(height: SlowlightSpacing.xl),
                      Text(
                        _feedback!,
                        style: SlowlightTypography.secondary(context)
                            .copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                    if (conflictsKnown && count > 0) ...[
                      const SizedBox(height: SlowlightSpacing.xl),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: FxButton(
                          label: '解决 $count 个冲突',
                          icon: LucideIcons.triangleAlert,
                          variant: FxButtonVariant.outline,
                          onPressed: _scopeExpired ? null : () async {
                            try {
                              await _requireOpeningScope();
                              if (!context.mounted) return;
                              Navigator.of(context).pop();
                              widget.onConflicts();
                            } catch (_) {
                              // The old dialog cannot navigate into a new account.
                            }
                          },
                        ),
                      ),
                    ],
                    const SizedBox(height: SlowlightSpacing.xxxl),
                    FutureBuilder<List<SyncPendingFailure>>(
                      future: _failures,
                      builder: (context, failuresSnapshot) {
                        final failuresKnown =
                            failuresSnapshot.connectionState == ConnectionState.done &&
                            !failuresSnapshot.hasError;
                        final canSync = syncMayStartUserRetry(
                          status: status,
                          conflictsKnown: conflictsKnown,
                          conflictCount: count,
                          hasRequestError: _requestError != null ||
                              widget.sync.lastError != null,
                          failuresKnown: failuresKnown,
                          pendingFailureCount: failuresSnapshot.data?.length ?? 0,
                          standalonePendingKnown: !pendingUnknown,
                          verifiedAfterFailure: _verifiedRetrySafe,
                        );
                        return Builder(
                          builder: (context) {
                            final dismiss = FxButton(
                              label: '稍后处理',
                              expanded: true,
                              variant: FxButtonVariant.outline,
                              onPressed: () => Navigator.of(context).pop(),
                            );
                            final retry = FxButton(
                              label: busy ? '核对中…'
                                  : canSync ? '立即同步' : '核对状态',
                              expanded: true,
                              icon: busy ? LucideIcons.timer
                                  : canSync ? LucideIcons.refreshCw : LucideIcons.shieldCheck,
                              onPressed: busy || _scopeExpired ? null
                                  : canSync ? _retry : _verifyOnly,
                            );
                        return Row(
                              children: [
                                Expanded(child: dismiss),
                                const SizedBox(width: SlowlightSpacing.md),
                                Expanded(flex: 2, child: retry),
                              ],
                            );
                          },
                        );
                      },
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _row(BuildContext context, String label, String value,
      {Color? color}) {
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: SlowlightTypography.secondary(context).copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Text(
          value,
          style: SlowlightTypography.secondary(context)
              .copyWith(fontWeight: FontWeight.w600, color: color),
        ),
      ],
    );
  }
}

/// 对原始错误仅做有依据的归类；失败信息不臆造成功状态或根因。
String syncErrorTitle(String? error) =>
    error?.toLowerCase().contains('sqlite') == true
        ? '本地数据库异常'
        : '同步处理异常';

String syncErrorDescription(String? error) {
  if (error == null || error.trim().isEmpty) {
    return '失败原因待确认，请稍后重试。';
  }
  final code = RegExp(r'sqlite_error:\s*(\d+)', caseSensitive: false)
      .firstMatch(error);
  if (code != null) {
    return 'SQLite 返回错误代码 ' +
        code.group(1)! +
        '，请展开技术详情查看原始异常。';
  }
  return '本次同步未完成，可展开技术详情查看原始异常。';
}
