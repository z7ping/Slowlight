import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../models/record_draft.dart';
import '../repositories/record_repository.dart';
import '../services/data_mode_manager.dart';
import '../services/local_record_import_service.dart';
import '../ui/fx.dart';
import 'record_dialogs.dart';

/// Native selection only; bound the Dart read even if the selected file changes
/// after its length was checked. No arbitrary path or network access.
Future<Uint8List> readRecordImportFile(XFile file) async {
  if (!file.name.toLowerCase().endsWith('.json')) {
    throw const FormatException('请选择 JSON 文件');
  }
  final size = await file.length();
  if (size <= 0 || size > maxRecordImportBytes) {
    throw const FormatException('文件须为非空且不超过 4 MiB');
  }
  final bytes = BytesBuilder(copy: true);
  await for (final chunk in file.openRead()) {
    if (chunk.length > maxRecordImportBytes - bytes.length) {
      throw const FormatException('文件超过 4 MiB');
    }
    bytes.add(chunk);
  }
  if (bytes.isEmpty) throw const FormatException('文件为空');
  return bytes.takeBytes();
}

String recordImportStatus(String status) => switch (status) {
  'created' => '新增',
  'updated' => '更新',
  'unchanged' => '无变化',
  'failed' => '失败',
  'unknown' => '结果未确认',
  'not_attempted' => '未执行',
  _ => '结果未确认',
};

String recordImportFailure(String? code) => switch (code) {
  'invalid' => '字段、日期或关联无效',
  'notFound' => '类型、来源或关联不存在',
  'conflict' => '版本或内容冲突',
  'deleted' => '记录已删除，不自动恢复',
  'sourceOwned' => '来源字段受保护',
  'sourceDisabled' => '来源已停用',
  'outcome_unknown' => '先核对记录，勿直接重复导入',
  _ => '',
};

class LocalRecordImportDialog extends StatefulWidget {
  const LocalRecordImportDialog({super.key, this.pickFile, this.service,
    this.loadConfiguration, this.desktopDialog = false});
  final bool desktopDialog;
  final Future<XFile?> Function()? pickFile;
  final LocalRecordImportService? service;
  final Future<({List<Map<String,Object?>> sources,
    Map<RecordKind,List<Map<String,Object?>>> types})> Function()? loadConfiguration;

  static Future<bool> show(BuildContext context) async {
    if (!DataModeManager().isLocal) return false;
    final key = GlobalKey<_LocalRecordImportDialogState>();
    final mobile = Theme.of(context).platform == TargetPlatform.android ||
        Theme.of(context).platform == TargetPlatform.iOS;
    if (mobile) {
      return await FxSheet.show<bool>(
        context: context, showCloseButton: false, showDragHandle: true,
        draggable: false, isDismissible: false,
        onDismissRequested: () async { key.currentState?._close(); },
        padding: EdgeInsets.zero, backgroundColor: fxSurface(context),
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(
          top: Radius.circular(SlowlightRadius.xl))),
        builder: (ctx) => SafeArea(top: false, child: Padding(
          padding: const EdgeInsets.fromLTRB(SlowlightSpacing.xxxl, 0,
            SlowlightSpacing.xxxl, SlowlightSpacing.xxxl),
          child: Column(mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('导入记录', style: SlowlightTypography.cardTitle(ctx)),
              const SizedBox(height: SlowlightSpacing.md),
              LocalRecordImportDialog(key: key),
            ]),
        )),
      ) == true;
    }
    return await FxDialog.raw<bool>(context: context, barrierDismissible: false,
      builder: (_) => LocalRecordImportDialog(key: key, desktopDialog: true)) == true;
  }

  @override
  State<LocalRecordImportDialog> createState() => _LocalRecordImportDialogState();
}

class _LocalRecordImportDialogState extends State<LocalRecordImportDialog> {
  late final _service = widget.service ?? LocalRecordImportService();
  List<Map<String,Object?>>? _sources;
  Map<RecordKind,List<Map<String,Object?>>> _types = {};
  int? _sourceId;
  String? _fileName, _error;
  LocalRecordImportPlan? _plan;
  List<LocalRecordImportOutcome>? _outcomes;
  bool _loading = true, _picking = false, _writing = false;
  bool _attempted = false, _allowPop = false;
  final Map<int,String> _checks = {};
  final Set<int> _checking = {};
  bool get _busy => _loading || _picking || _writing;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final loader = widget.loadConfiguration;
      final data = loader != null ? await loader() : await _readConfiguration();
      if (!mounted) return;
      setState(() {
        _sources = data.sources.where((r) => r['disabled_at'] == null).toList();
        _types = data.types;
        _sourceId = null;
        _plan = null;
        _fileName = null;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() {
        _loading = false; _sources = null; _error = '配置读取未确认，请重试。';
      });
    }
  }

  Future<({List<Map<String,Object?>> sources,
      Map<RecordKind,List<Map<String,Object?>>> types})> _readConfiguration() async {
    if (!DataModeManager().isLocal) throw StateError('Data mode changed');
    final repo = await RecordRepository.open();
    if (!repo.isLocal) throw StateError('Data mode changed');
    final sources = await repo.listSources();
    final types = <RecordKind,List<Map<String,Object?>>>{};
    for (final kind in RecordKind.values) {
      types[kind] = await repo.listTypes(kind);
    }
    return (sources: sources, types: types);
  }

  Future<void> _pick() async {
    final source = _sourceId;
    if (_busy || _attempted || source == null) return;
    setState(() { _picking = true; _error = null; });
    try {
      final picker = widget.pickFile;
      final file = picker != null ? await picker() : await openFile(
        acceptedTypeGroups: const [XTypeGroup(label: 'JSON',
          extensions: ['json'], mimeTypes: ['application/json'],
          uniformTypeIdentifiers: ['public.json'])]);
      if (!mounted || file == null) return;
      // A replacement file invalidates the old plan before reading begins.
      setState(() { _plan = null; _fileName = file.name; });
      final bytes = await readRecordImportFile(file);
      final plan = await _service.prepare(bytes, sourceId: source);
      if (!mounted) return;
      setState(() => _plan = plan);
    } on FormatException {
      if (mounted) setState(() => _error = '文件无效：须为 UTF-8 JSON，非空且不超过 4 MiB。');
    } on RecordException catch (e) {
      if (mounted) setState(() => _error =
          '无法生成预览：${recordImportFailure(e.code.name)}。请核对格式、来源与字段（每批 1–100 项）。');
    } catch (_) {
      if (mounted) setState(() => _error = '文件或来源读取未确认，请核对后重新选择。');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _execute() async {
    final plan = _plan;
    if (_busy || _attempted || plan == null) return;
    // The visible preview and explicit primary action are the confirmation.
    setState(() { _writing = true; _attempted = true; _error = null; });
    try {
      final results = await _service.execute(plan, confirmed: true);
      if (mounted) setState(() => _outcomes = results);
    } catch (_) {
      // Do not retry an uncertain write or call it a completed import.
      if (mounted) setState(() => _error = '导入结果未确认。请核对来源配置及已有记录后再决定后续操作。');
    } finally {
      if (mounted) setState(() => _writing = false);
    }
  }

  void _close() {
    if (_writing || _picking || _allowPop) return;
    setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !FxDialog.finish<bool>(context, _attempted)) {
        setState(() => _allowPop = false);
      }
    });
  }

  Future<void> _inspect(int index) async {
    final plan = _plan;
    if (plan == null || _writing || !_attempted || _checking.contains(index)) return;
    setState(() { _checking.add(index); _checks.remove(index); });
    try {
      final result = await _service.inspect(plan, index);
      if (!mounted) return;
      setState(() => _checks[index] = switch (result.status) {
        'found' => '当前存在：${recordKindLabel(result.kind!)} · ID ${result.id} · 来源版本 ${result.sourceRevision}（不代表本次写入已确认）',
        'deleted' => '当前记录已删除，不自动恢复',
        'not_found' => '当前未找到该来源外部键（不代表可以盲目重试）',
        _ => '核对结果未确认',
      });
    } catch (_) {
      if (mounted) setState(() => _checks[index] = '核对未确认，请重试读取。');
    } finally {
      if (mounted) setState(() => _checking.remove(index));
    }
  }

  String _typeName(LocalRecordImportItem item) {
    final matching = (_types[item.kind] ?? const <Map<String,Object?>>[])
        .where((r) => r['id'] == item.draft.typeId);
    if (matching.isEmpty) return '类型 ID ${item.draft.typeId}（未找到）';
    final row = matching.first;
    return '${row['name']}（ID ${item.draft.typeId}${row['disabled_at'] != null ? '，已停用' : ''}）';
  }

  Widget _caption(String text) => Text(text, style: SlowlightTypography.caption(context));

  @override
  Widget build(BuildContext context) {
    final sources = _sources;
    final plan = _plan;
    final outcomes = _outcomes;
    final confirmedCount = outcomes?.where((o) =>
        const ['created', 'updated', 'unchanged'].contains(o.status)).length ?? 0;
    final body = Column(mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                _caption('仅导入本机成果与总结 · UTF-8 JSON · 1–100 项 / 4 MiB'),
                const SizedBox(height: SlowlightSpacing.md),
                if (_loading)
                  const FxSkeletonGroup(child: FxSkeletonList(kind: FxSkeletonRowKind.timeline, count: 2))
                else if (sources == null)
                  FxButton(label: '重新读取配置', variant: FxButtonVariant.outline,
                    onPressed: _load)
                else if (sources.isEmpty)
                  const FxEmptyState(icon: LucideIcons.database,
                    title: '暂无启用的数据来源',
                    subtitle: '请先返回记录与分类，添加并启用数据来源。',
                    padding: EdgeInsets.symmetric(vertical: SlowlightSpacing.md))
                else ...[
                  FxFormField(label: '数据来源', child: FxSelect<int>(
                    key: const ValueKey('record-import.source'),
                    value: _sourceId, placeholder: '选择来源',
                    enabled: !_busy && !_attempted,
                    options: [for (final row in sources)
                      FxSelectOption(value: row['id'] as int, label: row['name'] as String)],
                    onChanged: (value) => setState(() {
                      _sourceId = value; _fileName = null; _plan = null; _error = null;
                    }))),
                  const SizedBox(height: SlowlightSpacing.md),
                  if (!_attempted) ...[
                    FxButton(key: const ValueKey('record-import.pick'),
                      label: _picking ? '读取中…' : _fileName == null ? '选择 JSON 文件' : '重新选择文件',
                      variant: FxButtonVariant.outline,
                      onPressed: _busy || _sourceId == null ? null : _pick),
                    if (_fileName != null) _caption(_fileName!),
                    if (plan == null) ...[
                      const SizedBox(height: SlowlightSpacing.md),
                      _caption('文件中的 type_id 使用本机类型 ID；关联和标签同样使用本机 ID。'),
                      for (final kind in RecordKind.values)
                        _caption('${recordKindLabel(kind)}类型：${(_types[kind] ?? const <Map<String,Object?>>[]).where((r) => r['disabled_at'] == null).map((r) => "${r['name']} = ${r['id']}").join('、')}'),
                    ],
                  ],
                  if (plan != null) ...[
                    const SizedBox(height: SlowlightSpacing.md),
                    FxSectionHeader(title: outcomes == null ? '导入预览' : '逐项结果',
                      trailing: '${plan.items.length} 项'),
                    _caption('来源：${plan.sourceName} · ${_fileName ?? ''}'),
                    if (outcomes == null && !_attempted)
                      _caption('预览只核对文件结构。实际新增、更新、冲突及关联以执行结果为准。'),
                    if (outcomes != null)
                      _caption('已确认 $confirmedCount / ${plan.items.length} 项；失败、未确认与未执行不计入成功。'),
                    for (var i = 0; i < plan.items.length; i++) ...[
                      if (i != 0) FxSeparator.horizontal(height: 1),
                      _item(plan.items[i], i, outcomes != null && i < outcomes.length ? outcomes[i] : null),
                    ],
                    if (outcomes?.any((o) => o.status == 'unknown' || o.status == 'not_attempted') == true)
                      _caption('存在未确认或未执行项。展开对应条目，核对来源外部键，不要直接整批重试。'),
                  ],
                ],
                if (_writing) ...[
                  const SizedBox(height: SlowlightSpacing.md),
                  const Center(child: FxSpinner()),
                  _caption('正在逐项导入，请勿关闭。'),
                ],
                if (_error != null) ...[
                  const SizedBox(height: SlowlightSpacing.md),
                  Text(_error!, style: SlowlightTypography.caption(context)
                    .copyWith(color: Theme.of(context).colorScheme.error)),
                ],
      ]);
    final actions = FxDialogActions(actions: [
            FxButton(label: _attempted ? '关闭' : '取消',
              variant: FxButtonVariant.outline,
              onPressed: _picking || _writing ? null : _close),
            if (!_attempted || _writing)
              FxButton(key: const ValueKey('record-import.confirm'),
                label: _writing ? '导入中…' : '确认导入',
                onPressed: _busy || _attempted || plan == null ? null : _execute),
          ]);
    return PopScope(canPop: _allowPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) FxDialog.requestDismiss(context, fromBack: true,
          onDismissRequested: () async { _close(); });
      },
      child: widget.desktopDialog
        ? FxDialog.surface(context, title: '导入记录',
            closeEnabled: !_writing && !_picking && !_allowPop,
            child: body, footerBuilder: (_) => actions)
        : Column(mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              ConstrainedBox(constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .52),
                child: SingleChildScrollView(primary: false, child: body)),
              const SizedBox(height: SlowlightSpacing.md), actions,
            ]),
    );
  }

  Widget _item(LocalRecordImportItem item, int index, LocalRecordImportOutcome? outcome) {
    final draft = item.draft;
    final date = item.kind == RecordKind.output ? draft.occurredDate
        : '${draft.periodStart} 至 ${draft.periodEnd}';
    final reason = recordImportFailure(outcome?.code);
    final body = item.kind == RecordKind.output ? draft.description : draft.contentMarkdown;
    return FxExpansionTile(
      key: ValueKey('record-import.item.$index.${item.externalId}'),
      title: Text('${index + 1}. ${draft.title}'),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _caption('${recordKindLabel(item.kind)} · ${_typeName(item)} · $date'),
        _caption('外部 ID：${item.externalId}'),
        if (outcome != null)
          _caption('${recordImportStatus(outcome.status)}${reason.isEmpty ? '' : ' · $reason'}'),
      ]),
      tilePadding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.md),
      childrenPadding: const EdgeInsets.only(bottom: SlowlightSpacing.md),
      children: [
        if (item.expectedSourceRevision != null)
          _caption('预期来源版本：${item.expectedSourceRevision}'),
        if (draft.occurredAt != null) _caption('发生时间：${draft.occurredAt!.toLocal()}'),
        if (draft.sourceUrl.isNotEmpty) _caption('原始链接：${draft.sourceUrl}'),
        if (draft.tagIds.isNotEmpty) _caption('标签 ID：${draft.tagIds.join('、')}'),
        if (item.initialLinks.isNotEmpty)
          _caption('初始关联：${item.initialLinks.map((l) => '${l.kind}:${l.id}').join('、')}'),
        if (body.isNotEmpty) SelectableText(body, style: SlowlightTypography.body(context)),
        if (draft.localNote.isNotEmpty) _caption('本地备注：${draft.localNote}'),
        if (outcome?.recordId != null)
          _caption('本机记录 ID：${outcome!.recordId} · 来源版本：${outcome.sourceRevision}'),
        if (_attempted && !_writing &&
            (outcome == null || const ['failed','unknown','not_attempted'].contains(outcome.status))) ...[
          FxButton(label: _checking.contains(index) ? '核对中…' : '核对现有记录',
            variant: FxButtonVariant.outline, size: FxButtonSize.sm,
            onPressed: _checking.contains(index) ? null : () => _inspect(index)),
          if (_checks[index] != null) _caption(_checks[index]!),
        ],
      ],
    );
  }
}
