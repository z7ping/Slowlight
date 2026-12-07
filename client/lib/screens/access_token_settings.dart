import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../services/api/access_token_api.dart';
import '../services/data_mode_manager.dart';
import '../ui/fx.dart';
import '../utils/habit_record_key.dart';

/// Same account feature on desktop (dialog) and Android (sheet).
Future<void> showAccessTokens(BuildContext context, int accountId) async {
  final api = AccessTokenApi(accountId);
  final key = GlobalKey<_AccessTokenPanelState>();
  final platform = Theme.of(context).platform;
  final mobile = platform == TargetPlatform.android || platform == TargetPlatform.iOS;
  if (mobile) {
    await FxSheet.show<void>(context: context, dismissible: false, draggable: false,
      showCloseButton: false, showDragHandle: true,
      onDismissRequested: () async { await key.currentState?._close(); },
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('访问令牌', style: SlowlightTypography.cardTitle(ctx)),
            const SizedBox(height: SlowlightSpacing.md),
            _AccessTokenPanel(key: key, api: api),
          ]),
      ));
  } else {
    await FxDialog.show<void>(context: context, title: '访问令牌', width: 540,
      showCloseButton: false, barrierDismissible: false,
      child: _AccessTokenPanel(key: key, api: api));
  }
}

const accessTokenGroups = <String, (String, List<String>)>{
  'tasks': ('任务', ['read','write','delete']),
  'lists': ('清单', ['read','write','delete']),
  'tags': ('标签', ['read','write','delete']),
  'habits': ('习惯', ['read','write','delete']),
  'sessions': ('专注', ['read','write']),
  'reminder': ('休息提醒', ['read','write']),
  'system-tags': ('观察标签', ['read','write','delete']),
  'tag-links': ('标签关联', ['read','write']),
  'reflections': ('反思', ['read','write']),
  'inbox': ('收集箱', ['read','write']),
  'review': ('回顾', ['read']),
  'analytics': ('统计', ['read']),
  'outputs': ('成果', ['read']),
  'summaries': ('总结', ['read']),
  'tag-impact': ('标签删除影响', ['read']),
  'undo-receipts': ('删除回执核对', ['read']),
  'rest-facts': ('休息历史', ['read']),
  'record-config': ('成果与总结配置', ['read']),
  'knowledge': ('每日一知内容推送', ['write']),
};
const _operations = {'read':'读','write':'写','delete':'删'};
const _sourceScopes = {'mcp:outputs:read','mcp:summaries:read','mcp:tag-links:write',
  'mcp:tags:read','mcp:tasks:read','mcp:habits:read','mcp:sessions:read'};

String _scopeLabel(String scope) {
  if (scope == 'tasks:read') return '今日任务';
  if (scope == 'review:read') return '今日回顾';
  if (scope == 'inbox:write') return '收集箱新增';
  if (scope == 'mcp:records:ingest') return '来源记录读写';
  final parts = scope.split(':');
  if (parts.length == 3 && accessTokenGroups.containsKey(parts[1])) {
    return '${accessTokenGroups[parts[1]]!.$1} · ${_operations[parts[2]] ?? parts[2]}';
  }
  return scope;
}

class _AccessTokenPanel extends StatefulWidget {
  const _AccessTokenPanel({super.key, required this.api});
  final AccessTokenApi api;
  @override
  State<_AccessTokenPanel> createState() => _AccessTokenPanelState();
}

class _AccessTokenPanelState extends State<_AccessTokenPanel> {
  final _name = TextEditingController();
  List<AccessTokenMetadata>? _rows;
  List<({int id, String name})>? _sources;
  final _scopes = <String>{};
  final _expanded = <int>{};
  int _days = 30, _source = 0;
  bool _todayTasks = true, _todayReview = true, _retrySame = false;
  String? _issueRequestId, _recoveryNote;
  bool _inbox = false, _editing = false, _permissions = false;
  bool _busy = false, _unknown = false, _invalid = false, _allowPop = false, _closing = false;
  String? _secret, _error, _sourceError;
  bool _copied = false;

  @override
  void initState() {
    super.initState();
    DataModeManager().addListener(_modeChanged);
    _load();
  }

  @override
  void dispose() {
    DataModeManager().removeListener(_modeChanged);
    _secret = null;
    _name.dispose();
    super.dispose();
  }

  void _modeChanged() {
    if (!mounted || widget.api.modeValid) return;
    setState(() {
      _invalid = true; _secret = null; _rows = null; _sources = null;
      _error = '账号或数据模式已变化，请重新进入。';
    });
  }

  String _safeError(Object error, String fallback) =>
      error is AccessTokenRejected ? error.message : fallback;

  Future<void> _load() async {
    if (_invalid) return;
    setState(() { _busy = true; _error = null; });
    try {
      final rows = await widget.api.list();
      if (!mounted || _invalid) return;
      setState(() { _rows = rows; _unknown = false; _retrySame = false; });
    } catch (e) {
      if (mounted && !_invalid) setState(() => _error = _safeError(e, '读取未确认，请重新读取。'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _new() async {
    if (_busy || _invalid || _rows == null || _error != null || _unknown) return;
    setState(() {
      _editing = true; _name.clear(); _days = 30; _source = 0;
      _inbox = false; _todayTasks = true; _todayReview = true; _retrySame = false; _recoveryNote = null;
      final key = createHabitRecordKey();
      _issueRequestId = '${key.substring(0,8)}-${key.substring(8,12)}-${key.substring(12,16)}-${key.substring(16,20)}-${key.substring(20)}';
      _scopes.clear(); _permissions = false;
      _error = null; _sourceError = null; _sources = null; _busy = true;
    });
    await _loadSources();
  }

  Future<void> _loadSources() async {
    if (_invalid) return;
    setState(() { _busy = true; _sourceError = null; });
    try {
      final rows = await widget.api.sources();
      if (mounted && !_invalid) setState(() {
        _sources = rows;
        if (_source != 0 && !rows.any((row) => row.id == _source)) {
          _source = 0; _scopes.clear(); _inbox = false;
          _sourceError = '原来源已不可用，请重新选择。';
        }
      });
    } catch (_) {
      if (mounted && !_invalid) setState(() => _sourceError = '数据来源读取未确认，可重新读取或创建不绑定来源的令牌。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _create() async {
    if (_busy || (_unknown && !_retrySame) || _invalid) return;
    final name = _name.text.trim();
    if (name.isEmpty || name.runes.length > 100 || name.contains('\u0000')) {
      setState(() => _error = '名称须为 1–100 个字符。'); return;
    }
    if (_source == 0 && !_todayTasks && !_todayReview && !_inbox && _scopes.isEmpty) {
      setState(() => _error = '至少选择一项权限。'); return;
    }
    setState(() { _busy = true; _error = null; });
    try {
      final secret = await widget.api.create(name: name, days: _days,
        scopes: {..._scopes, if (_source != 0) 'mcp:records:ingest',
          if (_source == 0 && _todayTasks) 'tasks:read', if (_source == 0 && _todayReview) 'review:read'},
        issueRequestId: _issueRequestId!,
        inbox: _inbox, sourceId: _source == 0 ? null : _source);
      if (!mounted || _invalid) return;
      setState(() { _secret = secret; _copied = false; _editing = false; _unknown = false; _retrySame = false; _name.clear(); });
    } on AccessTokenUnconfirmed {
      if (mounted && !_invalid) setState(() {
        _unknown = true; _retrySame = false; _error = '签发结果未确认，请核对请求 ID，不要重新创建。';
      });
    } catch (e) {
      if (mounted && !_invalid) setState(() => _error = _safeError(e, '签发未完成，输入已保留。'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reconcileIssue() async {
    if (_busy || _invalid || !_unknown || _issueRequestId == null) return;
    setState(() => _busy = true);
    try {
      final rows = await widget.api.list();
      if (!mounted || _invalid) return;
      final matches = rows.where((row) => row.issueRequestId == _issueRequestId).toList();
      setState(() {
        _rows = rows;
        if (matches.isNotEmpty) {
          _expanded.add(matches.first.id); _editing = false; _unknown = false; _retrySame = false; _error = null;
          _recoveryNote = '已找到签发记录，明文无法恢复；如未保存，请撤销该令牌再创建。';
        } else {
          _retrySame = true; _error = '尚未找到签发记录，可使用原请求重试，不会重复签发。';
        }
      });
    } catch (_) {
      if (mounted && !_invalid) setState(() { _retrySame = false; _error = '核对未确认，请再次读取。'; });
    } finally { if (mounted) setState(() => _busy = false); }
  }

  Future<void> _revoke(AccessTokenMetadata row) async {
    if (_busy || _invalid || _error != null || _unknown) return;
    final yes = await FxDialog.confirm(context: context, title: '撤销访问令牌？',
      content: '撤销「${row.name}」后，使用该令牌的工具将无法继续访问。',
      confirmText: '撤销', destructive: true);
    if (yes != true || !mounted || _invalid || _busy) return;
    setState(() { _busy = true; _error = null; });
    try {
      await widget.api.revoke(row.id);
      if (mounted && !_invalid) await _load();
    } on AccessTokenUnconfirmed {
      if (mounted && !_invalid) setState(() {
        _unknown = true; _error = '撤销结果未确认，请重新读取列表核对。';
      });
    } catch (e) {
      if (mounted && !_invalid) setState(() => _error = _safeError(e, '撤销未完成，请重新读取。'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copy() async {
    final secret = _secret;
    if (secret == null || _invalid) return;
    try {
      await widget.api.verify();
      if (!mounted || _invalid || _secret != secret) return;
      await Clipboard.setData(ClipboardData(text: secret));
      if (mounted && !_invalid && _secret == secret) setState(() { _copied = true; _error = null; });
    } catch (_) {
      if (mounted && !_invalid) setState(() => _error = '复制未完成，可手动选择令牌。');
    }
  }

  Future<void> _finishSecret() async {
    if (_secret == null) return;
    if (!_copied) {
      final yes = await FxDialog.confirm(context: context, title: '确认已保存令牌？',
        content: '关闭后无法再次查看明文。如未保存，需要重新创建令牌。',
        cancelText: '继续查看', confirmText: '关闭');
      if (!mounted || yes != true) return;
    }
    setState(() { _secret = null; _copied = false; _error = null; });
    await _load();
  }

  Future<void> _cancelEdit() async {
    if (_busy) return;
    if (_unknown) {
      final yes = await FxDialog.confirm(context: context, title: '离开未确认的签发？',
        content: '请保存请求 ID：$_issueRequestId。稍后核对列表，避免重复签发。',
        cancelText: '继续核对', confirmText: '返回列表');
      if (!mounted || yes != true) return;
      _recoveryNote = '未确认的签发请求：$_issueRequestId。请核对列表后再签发。';
    }
    if (!_unknown && (_name.text.isNotEmpty || _days != 30 || _scopes.isNotEmpty || _source != 0 || _inbox || !_todayTasks || !_todayReview)) {
      final yes = await FxDialog.confirm(context: context, title: '放弃未保存的令牌？',
        content: '返回列表将丢弃本次输入。', cancelText: '继续编辑', confirmText: '放弃修改',
        destructive: true, draftDiscard: true);
      if (!mounted || yes != true) return;
    }
    if (!mounted) return;
    setState(() { _editing = false; _name.clear(); _error = null; });
    await _load();
  }

  Future<void> _close() async {
    if (_busy || _closing) return;
    _closing = true;
    try {
      if (_invalid) { _pop(); return; }
      if (_secret != null) { await _finishSecret(); return; }
      if (_editing) { await _cancelEdit(); return; }
      _pop();
    } finally { _closing = false; }
  }

  void _pop() {
    if (!mounted) return;
    setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop();
    });
  }

  String _date(DateTime? value, String absent) {
    if (value == null) return absent;
    final local = value.toLocal();
    return '${local.year}-${local.month.toString().padLeft(2,'0')}-${local.day.toString().padLeft(2,'0')} ${local.hour.toString().padLeft(2,'0')}:${local.minute.toString().padLeft(2,'0')}';
  }

  Widget _message(String value) => Text(value, style: SlowlightTypography.caption(context)
      .copyWith(color: Theme.of(context).colorScheme.error));

  Widget _list() {
    final rows = _rows;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (_recoveryNote != null) Text(_recoveryNote!, style: SlowlightTypography.caption(context)),
      if (_busy && rows == null) const Padding(padding: EdgeInsets.all(SlowlightSpacing.xl),
        child: FxSkeletonGroup(child: FxSkeletonList(kind: FxSkeletonRowKind.habit, count: 2))),
      if (_error != null) ...[
        _message(rows == null ? _error! : '上次列表 · $_error'),
        FxButton(label: '重新读取', variant: FxButtonVariant.outline, onPressed: _busy ? null : _load),
      ],
      if (rows != null && rows.isEmpty && !_busy && _error == null)
        const FxEmptyState(icon: LucideIcons.keyRound, title: '暂无访问令牌',
          padding: EdgeInsets.symmetric(vertical: SlowlightSpacing.xl)),
      if (rows != null && rows.isNotEmpty) ...[
        for (final row in rows) ...[
          FxListTile(density: FxListTileDensity.detailed, title: row.name,
            subtitle: '${row.status} · ${_date(row.expiresAt, '永久')}\n最近授权：${_date(row.lastUsedAt, '暂无记录')}',
            trailing: Icon(_expanded.contains(row.id) ? LucideIcons.chevronDown : LucideIcons.chevronRight),
            onTap: () => setState(() { if (!_expanded.add(row.id)) _expanded.remove(row.id); })),
          if (_expanded.contains(row.id)) ...[
            if (row.issueRequestId != null) SelectableText('签发请求：${row.issueRequestId}', style: SlowlightTypography.caption(context)),
            if (row.sourceId != null) Text('绑定来源 #${row.sourceId}', style: SlowlightTypography.caption(context)),
            Text(row.scopes.map(_scopeLabel).join('、'), style: SlowlightTypography.caption(context)),
            if (row.revokedAt == null)
              Align(alignment: Alignment.centerRight, child: FxButton(label: '撤销', variant: FxButtonVariant.destructive,
                size: FxButtonSize.sm, onPressed: _busy || _error != null || _unknown ? null : () => _revoke(row))),
          ],
          FxSeparator.horizontal(height: 1),
        ],
      ],
    ]);
  }

  Widget _form() {
    final enabled = !_busy && !_unknown;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('创建令牌', style: SlowlightTypography.cardTitle(context)),
      const SizedBox(height: SlowlightSpacing.md),
      FxInput(key: const ValueKey('access_token.name'), label: '名称', controller: _name, maxLength: 100, enabled: enabled),
      const SizedBox(height: SlowlightSpacing.md),
      FxFormField(label: '有效期', child: FxSelect<int>(value: _days, enabled: enabled,
        options: const [FxSelectOption(value:30,label:'30 天'), FxSelectOption(value:90,label:'90 天'),
          FxSelectOption(value:365,label:'365 天'), FxSelectOption(value:0,label:'永久')],
        onChanged: (v) { if (v != null) setState(() => _days = v); })),
      if (_days == 0) Text('长期有效，直至撤销或账号失效。', style: SlowlightTypography.caption(context)),
      const SizedBox(height: SlowlightSpacing.md),
      FxFormField(label: '数据来源', child: FxSelect<int>(value: _source, enabled: enabled,
        options: [const FxSelectOption(value:0,label:'不绑定来源'),
          for(final s in _sources ?? <({int id, String name})>[]) FxSelectOption(value:s.id,label:s.name)],
        onChanged: (v) { if (v != null) setState(() { _source = v; _inbox = false; _scopes.clear(); }); })),
      if (_sourceError != null) ...[
        _message(_sourceError!),
        FxButton(label: '重新读取来源', variant: FxButtonVariant.outline, size: FxButtonSize.sm,
          onPressed: enabled ? _loadSources : null),
      ],
      Text(_source == 0 ? '按需选择最小权限。' : '仅允许访问绑定来源的记录接口。',
        style: SlowlightTypography.caption(context)),
      if (_source == 0) ...[
        FxCheckbox(value: _todayTasks, enabled: enabled, label: '今日任务读取', onChanged: (v) => setState(() => _todayTasks = v)),
        FxCheckbox(value: _todayReview, enabled: enabled, label: '今日回顾读取', onChanged: (v) => setState(() => _todayReview = v)),
      ],
      if (_source == 0) FxCheckbox(value: _inbox, enabled: enabled, label: '收集箱新增',
        onChanged: (v) => setState(() => _inbox = v)),
      FxListTile(title: '业务权限（按需选择）', density: FxListTileDensity.compact,
        trailing: Icon(_permissions ? LucideIcons.chevronDown : LucideIcons.chevronRight),
        onTap: () => setState(() => _permissions = !_permissions)),
      if (_permissions)
        for (final group in accessTokenGroups.entries)
          if (_source == 0 || group.value.$2.any((op) => _sourceScopes.contains('mcp:${group.key}:$op')))
            Padding(padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.xs),
              child: Wrap(spacing: SlowlightSpacing.md, runSpacing: SlowlightSpacing.xs,
                crossAxisAlignment: WrapCrossAlignment.center, children: [
                  Text(group.value.$1, style: SlowlightTypography.body(context)),
                  for (final op in group.value.$2)
                    if (_source == 0 || _sourceScopes.contains('mcp:${group.key}:$op'))
                      FxCheckbox(value: _scopes.contains('mcp:${group.key}:$op'), enabled: enabled,
                        label: _operations[op], onChanged: (v) => setState(() {
                          final scope = 'mcp:${group.key}:$op';
                          if (v) { _scopes.add(scope); } else { _scopes.remove(scope); }
                        })),
                ])),
      if (_error != null) _message(_error!),
      if (_unknown) ...[
        SelectableText('签发请求：$_issueRequestId', style: SlowlightTypography.caption(context)),
        FxButton(label: '核对签发', variant: FxButtonVariant.outline, onPressed: _busy ? null : _reconcileIssue),
      ],
    ]);
  }

  Widget _receipt() => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    Text('令牌已创建', style: SlowlightTypography.cardTitle(context)),
    const SizedBox(height: SlowlightSpacing.md),
    const Text('明文仅显示一次，请妥善保存。关闭后无法再次查看。'),
    const SizedBox(height: SlowlightSpacing.md),
    FxCard(expanded: true, padding: const EdgeInsets.all(SlowlightSpacing.md), child: SelectableText(_secret!,
      key: const ValueKey('access_token.secret'))),
    const SizedBox(height: SlowlightSpacing.md),
    FxButton(label: _copied ? '已复制 · 再次复制' : '复制令牌', variant: FxButtonVariant.outline, onPressed: _copy),
    if (_error != null) _message(_error!),
  ]);

  @override
  Widget build(BuildContext context) {
    return PopScope(canPop: _allowPop, onPopInvokedWithResult: (didPop, _) { if (!didPop) _close(); },
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ConstrainedBox(constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .48),
          child: SingleChildScrollView(child: _invalid ? _message(_error!) :
            _secret != null ? _receipt() : _editing ? _form() : _list())),
        const SizedBox(height: SlowlightSpacing.md),
        FxDialogActions(actions: [
          if (_invalid) FxButton(label: '关闭', onPressed: _busy ? null : _pop)
          else if (_secret != null) FxButton(label: '完成', onPressed: _finishSecret)
          else if (_editing) ...[
            FxButton(label: _unknown ? '返回列表' : '取消', variant: FxButtonVariant.outline,
              onPressed: _busy ? null : _cancelEdit),
            FxButton(key: const ValueKey('access_token.create'), label: _busy ? '处理中…' : _retrySame ? '原请求重试' : '创建',
              onPressed: _busy || (_unknown && !_retrySame) ? null : _create),
          ] else ...[
            FxButton(label: '关闭', variant: FxButtonVariant.outline, onPressed: _busy ? null : _close),
            FxButton(label: '创建令牌', onPressed: _busy || _unknown || _error != null || _rows == null ? null : _new),
          ],
        ]),
      ]));
  }
}
