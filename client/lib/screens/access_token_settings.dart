import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../services/api/access_token_api.dart';
import '../services/data_mode_manager.dart';
import '../ui/fx.dart';
import '../utils/habit_record_key.dart';

/// Same account feature on desktop (dialog) and Android (sheet).
Future<void> showAccessTokens(BuildContext context, int accountId) =>
    AccessTokenPanel.show(context, AccessTokenApi(accountId));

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
const _sourceScopes = {'mcp:outputs:read','mcp:summaries:read','mcp:tag-links:write',
  'mcp:tags:read','mcp:tasks:read','mcp:habits:read','mcp:sessions:read'};

class AccessTokenPanel extends StatefulWidget {
  const AccessTokenPanel({
    super.key, required this.api, this.desktopDialog = false,
  });
  final AccessTokenApi api;
  final bool desktopDialog;

  static Future<void> show(BuildContext context, AccessTokenApi api) async {
    final key = GlobalKey<_AccessTokenPanelState>();
    final platform = Theme.of(context).platform;
    final mobile = platform == TargetPlatform.android || platform == TargetPlatform.iOS;
    if (mobile) {
      await FxSheet.show<void>(
        context: context, dismissible: false, draggable: false,
        showCloseButton: false, showDragHandle: true,
        onDismissRequested: () async { await key.currentState?._close(); },
        builder: (ctx) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          child: AccessTokenPanel(key: key, api: api),
        ),
      );
    } else {
      await FxDialog.raw<void>(
        context: context, barrierDismissible: false,
        builder: (_) => AccessTokenPanel(key: key, api: api, desktopDialog: true),
      );
    }
  }
  @override
  State<AccessTokenPanel> createState() => _AccessTokenPanelState();
}

class _AccessTokenPanelState extends State<AccessTokenPanel> {
  final _name = TextEditingController();
  List<AccessTokenMetadata>? _rows;
  List<({int id, String name})>? _sources;
  final _scopes = <String>{};
  int? _detailId;
  bool _history = false, _showAdvanced = false;
  AccessTokenMetadata? _issued;
  int _days = 30, _source = 0;
  bool _todayTasks = true, _todayReview = true, _retrySame = false;
  String? _issueRequestId, _recoveryNote;
  bool _inbox = false, _editing = false;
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
      _invalid = true; _secret = null; _issued = null; _detailId = null; _rows = null; _sources = null;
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
      _scopes.clear(); _detailId = null;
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
      final issued = await widget.api.create(name: name, days: _days,
        scopes: {..._scopes, if (_source != 0) 'mcp:records:ingest',
          if (_source == 0 && _todayTasks) 'tasks:read', if (_source == 0 && _todayReview) 'review:read'},
        issueRequestId: _issueRequestId!,
        inbox: _inbox, sourceId: _source == 0 ? null : _source);
      if (!mounted || _invalid) return;
      setState(() { _secret = issued.secret; _issued = issued.metadata; _copied = false; _editing = false; _unknown = false; _retrySame = false; _history = false; _name.clear(); });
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
          _detailId = matches.first.id; _showAdvanced = false; _history = matches.first.status != '有效'; _editing = false; _unknown = false; _retrySame = false; _error = null;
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
      if (mounted && !_invalid) {
        setState(() => _detailId = null);
        await _load();
      }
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

  Future<void> _finishSecret({bool closeDialog = false}) async {
    if (_secret == null) return;
    if (!_copied) {
      final yes = await FxDialog.confirm(context: context, title: '确认已保存令牌？',
        content: '关闭后无法再次查看明文。如未保存，需要重新创建令牌。',
        cancelText: '继续查看', confirmText: '关闭');
      if (!mounted || yes != true) return;
    }
    if (closeDialog) { _pop(); return; }
    setState(() { _secret = null; _issued = null; _copied = false; _error = null; });
    await _load();
  }

  Future<void> _cancelEdit({bool closeDialog = false}) async {
    // An unresolved request may only leave the form through the existing
    // list-reconciliation path, which preserves its request ID and recovery note.
    if (_busy || (closeDialog && _unknown)) return;
    if (_unknown) {
      final yes = await FxDialog.confirm(context: context, title: '离开未确认的签发？',
        content: '请保存请求 ID：$_issueRequestId。稍后核对列表，避免重复签发。',
        cancelText: '继续核对', confirmText: '返回列表');
      if (!mounted || yes != true) return;
      _recoveryNote = '未确认的签发请求：$_issueRequestId。请核对列表后再签发。';
    }
    if (!_unknown && (_name.text.isNotEmpty || _days != 30 || _scopes.isNotEmpty || _source != 0 || _inbox || !_todayTasks || !_todayReview)) {
      final yes = await FxDialog.confirm(context: context, title: '放弃未保存的令牌？',
        content: closeDialog ? '关闭后将丢弃本次输入。' : '返回列表将丢弃本次输入。',
        cancelText: '继续编辑', confirmText: '放弃修改',
        destructive: true, draftDiscard: true);
      if (!mounted || yes != true) return;
    }
    if (!mounted) return;
    if (closeDialog) { _pop(); return; }
    setState(() { _editing = false; _name.clear(); _error = null; });
    await _load();
  }

  bool get _wholeCloseEnabled => !_busy && !_allowPop && !(_editing && _unknown);

  Future<void> _closeWhole() async {
    if (!_wholeCloseEnabled || _closing) return;
    _closing = true;
    try {
      if (_invalid) { _pop(); return; }
      if (_secret != null) { await _finishSecret(closeDialog: true); return; }
      if (_editing) { await _cancelEdit(closeDialog: true); return; }
      _pop();
    } finally { _closing = false; }
  }

  Future<void> _close() async {
    if (_busy || _closing) return;
    _closing = true;
    try {
      if (_invalid) { _pop(); return; }
      if (_secret != null) { await _finishSecret(); return; }
      if (_editing) { await _cancelEdit(); return; }
      if (_detailId != null) { setState(() => _detailId = null); return; }
      _pop();
    } finally { _closing = false; }
  }

  void _pop() {
    if (!mounted || _allowPop) return;
    setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !FxDialog.finish<void>(context)) {
        setState(() => _allowPop = false);
      }
    });
  }

  String _date(DateTime? value, String absent) {
    if (value == null) return absent;
    final local = value.toLocal();
    return '${local.year}-${local.month.toString().padLeft(2,'0')}-${local.day.toString().padLeft(2,'0')} ${local.hour.toString().padLeft(2,'0')}:${local.minute.toString().padLeft(2,'0')}';
  }

  Widget _message(String value) => Text(value, style: SlowlightTypography.caption(context)
      .copyWith(color: Theme.of(context).colorScheme.error));


  bool get _mobile {
    final platform = Theme.of(context).platform;
    return platform == TargetPlatform.android || platform == TargetPlatform.iOS;
  }

  bool get _writable => !_busy && !_unknown && !_invalid && _error == null;
  AccessTokenMetadata? get _detail {
    for (final row in _rows ?? const <AccessTokenMetadata>[]) {
      if (row.id == _detailId) return row;
    }
    return null;
  }

  String get _title => _invalid ? '访问令牌' : _secret != null ? '令牌已创建'
      : _editing ? '创建令牌' : _detail != null ? '令牌详情' : '访问令牌';

  Widget _caption(String value) => Text(value,
      style: SlowlightTypography.caption(context).copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant));

  Widget _status(AccessTokenMetadata row) => FxChip(label: row.status,
      variant: row.status == '有效' ? FxChipVariant.outline : FxChipVariant.secondary,
      icon: row.status == '有效' ? LucideIcons.check : null);

  Future<void> _openDetail(AccessTokenMetadata row) async {
    setState(() { _detailId = row.id; _showAdvanced = false; });
    if (row.sourceId != null && _sources == null && !_busy) await _loadSources();
  }

  Widget _rowActions(AccessTokenMetadata row, {bool desktop = false}) {
    final actions = <Widget>[
      FxButton(key: ValueKey('access_token.detail.${row.id}'), label: '详情',
        variant: FxButtonVariant.ghost, size: FxButtonSize.sm,
        onPressed: _busy ? null : () => _openDetail(row)),
      if (row.revokedAt == null)
        FxButton(key: ValueKey('access_token.revoke.${row.id}'), label: '撤销',
          variant: FxButtonVariant.ghost, size: FxButtonSize.sm,
          foregroundColor: Theme.of(context).colorScheme.error,
          onPressed: _writable ? () => _revoke(row) : null),
    ];
    if (desktop) return Row(mainAxisAlignment: MainAxisAlignment.end, children: [
      for (var i = 0; i < actions.length; i++) ...[
        if (i > 0) const SizedBox(width: SlowlightSpacing.xs),
        actions[i],
      ],
    ]);
    return Wrap(alignment: WrapAlignment.end, spacing: SlowlightSpacing.xs,
      crossAxisAlignment: WrapCrossAlignment.center, children: actions);
  }

  Widget _tableCell(Widget child, {bool header = false, Key? key}) => Padding(
    key: key,
    padding: const EdgeInsets.symmetric(horizontal: SlowlightSpacing.xs,
      vertical: SlowlightSpacing.md),
    child: ConstrainedBox(constraints: BoxConstraints(
      minHeight: header ? 0 : SlowlightControlSize.buttonSm),
      child: Align(alignment: Alignment.centerLeft, heightFactor: 1, child: child)));

  Widget _tableTime(DateTime? value, String absent) =>
      _caption(_date(value, absent).replaceFirst(' ', '\n'));

  Widget _desktopList(List<AccessTokenMetadata> rows) => Table(
    key: const ValueKey('access_token.table'),
    columnWidths: const {0: FlexColumnWidth(), 1: FixedColumnWidth(76),
      2: FixedColumnWidth(92), 3: FixedColumnWidth(92),
      4: FixedColumnWidth(92), 5: FixedColumnWidth(124)},
    defaultVerticalAlignment: TableCellVerticalAlignment.middle,
    border: TableBorder(horizontalInside: BorderSide(color: fxDivider(context))),
    children: [
      TableRow(decoration: BoxDecoration(color: fxSubtleSurface(context)),
        children: [for (final label in ['令牌名称','状态','创建时间','到期时间','最近授权','操作'])
          _tableCell(label == '操作' ? Align(alignment: Alignment.centerRight, child: _caption(label)) : _caption(label),
            header: true, key: label == '令牌名称' ? const ValueKey('access_token.table.header') : null)]),
      for (final row in rows) TableRow(children: [
        _tableCell(Text(row.name, style: SlowlightTypography.body(context).copyWith(fontWeight: FontWeight.w600))),
        _tableCell(Align(alignment: Alignment.centerLeft, child: _status(row))),
        _tableCell(_tableTime(row.createdAt, '—')),
        _tableCell(_tableTime(row.expiresAt, '永久')),
        _tableCell(_tableTime(row.lastUsedAt, '暂无记录')),
        _tableCell(_rowActions(row, desktop: true)),
      ]),
    ]);

  Widget _tokenIdentity(AccessTokenMetadata row, TextStyle style) => Row(
    crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(child: Text(row.name, style: style.copyWith(fontWeight: FontWeight.w600))),
      const SizedBox(width: SlowlightSpacing.md),
      _status(row),
    ]);

  Widget _compactList(List<AccessTokenMetadata> rows) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final row in rows) ...[
        Padding(padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.xl),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _tokenIdentity(row, SlowlightTypography.body(context)),
            const SizedBox(height: SlowlightSpacing.xs),
            _caption('创建时间：${_date(row.createdAt, '—')}'),
            _caption('到期时间：${_date(row.expiresAt, '永久')}'),
            _caption('最近授权：${_date(row.lastUsedAt, '暂无记录')}'),
            const SizedBox(height: SlowlightSpacing.xs),
            _rowActions(row),
          ])),
        FxSeparator.horizontal(height: 1, margin: EdgeInsets.zero),
      ],
    ]);

  Widget _list() {
    final rows = _rows;
    final active = rows?.where((row) => row.status == '有效').toList() ?? <AccessTokenMetadata>[];
    final history = rows?.where((row) => row.status != '有效').toList() ?? <AccessTokenMetadata>[];
    final shown = _history ? history : active;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (rows != null) Align(alignment: Alignment.centerLeft, child: FxSegmented(
        labels: ['有效 ${active.length}', '历史 ${history.length}'],
        selectedIndex: _history ? 1 : 0,
        onChanged: (index) => setState(() => _history = index == 1))),
      if (rows != null) const SizedBox(height: SlowlightSpacing.md),
      if (_recoveryNote != null) _caption(_recoveryNote!),
      if (_busy && rows == null) const Padding(padding: EdgeInsets.all(SlowlightSpacing.xl),
        child: FxSkeletonGroup(child: FxSkeletonList(kind: FxSkeletonRowKind.habit, count: 2))),
      if (_error != null) ...[
        _message(rows == null ? _error! : '上次列表 · $_error'),
        FxButton(label: '重新读取', variant: FxButtonVariant.outline, onPressed: _busy ? null : _load),
      ],
      if (rows != null && shown.isEmpty && !_busy && _error == null)
        FxEmptyState(icon: LucideIcons.keyRound, title: _history ? '暂无历史令牌' : '暂无有效令牌',
          padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.page)),
      if (shown.isNotEmpty) LayoutBuilder(builder: (context, constraints) =>
        !_mobile && constraints.maxWidth >= 600 && MediaQuery.textScalerOf(context).scale(14) <= 16.1
          ? _desktopList(shown) : _compactList(shown)),
    ]);
  }

  String _sourceName(int? id) {
    if (id == null) return '不绑定来源';
    for (final row in _sources ?? <({int id, String name})>[]) {
      if (row.id == id) return '${row.name} (#$id)';
    }
    return '来源 #$id';
  }

  Widget _detailField(String label, String value) => Column(
    crossAxisAlignment: CrossAxisAlignment.start, children: [
      _caption(label), const SizedBox(height: SlowlightSpacing.xs),
      SelectableText(value, style: SlowlightTypography.body(context)),
    ]);

  Widget _detailBody(AccessTokenMetadata row) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      if (_recoveryNote != null) _caption(_recoveryNote!),
      if (_error != null) ...[
        _message(_error!),
        FxButton(label: '重新读取', variant: FxButtonVariant.outline, onPressed: _busy ? null : _load),
      ],
      _tokenIdentity(row, SlowlightTypography.cardTitle(context)),
      const SizedBox(height: SlowlightSpacing.md),
      LayoutBuilder(builder: (context, constraints) {
        final width = !_mobile && constraints.maxWidth >= 420
          ? (constraints.maxWidth - SlowlightSpacing.xxxl) / 2 : constraints.maxWidth;
        return Wrap(spacing: SlowlightSpacing.xxxl, runSpacing: SlowlightSpacing.xl, children: [
          for (final entry in [
            ('创建时间', _date(row.createdAt, '—')),
            ('到期时间', _date(row.expiresAt, '永久')),
            ('最近授权', _date(row.lastUsedAt, '暂无记录')),
            ('撤销时间', _date(row.revokedAt, '未撤销')),
            ('数据来源', _sourceName(row.sourceId)),
          ]) SizedBox(width: width, child: _detailField(entry.$1, entry.$2)),
        ]);
      }),
      if (row.sourceId != null && _sourceError != null) ...[
        _caption(_sourceError!),
        FxButton(label: '重新读取来源', size: FxButtonSize.sm,
          variant: FxButtonVariant.outline, onPressed: _busy ? null : _loadSources),
      ],
      const SizedBox(height: SlowlightSpacing.xxxl),
      const FxSeparator.horizontal(height: 1, margin: EdgeInsets.zero),
      const SizedBox(height: SlowlightSpacing.md),
      FxSectionHeader(title: '授权范围', trailing: '已授权 ${row.scopes.toSet().length} 项 · 只读'),
      _caption('✓ 已授权　○ 未授权　— 不适用'),
      if (row.sourceId != null) _caption('绑定来源记录接入：${row.scopes.contains('mcp:records:ingest') ? '已授权' : '未授权'}'),
      const SizedBox(height: SlowlightSpacing.md),
      _permissionMatrix(readOnly: row),
      if (_otherScopes(row).isNotEmpty) ...[
        const SizedBox(height: SlowlightSpacing.md),
        _detailField('其他已授权权限', _otherScopes(row).join('、')),
      ],
      if (row.issueRequestId != null) ...[
        const SizedBox(height: SlowlightSpacing.md),
        Align(alignment: Alignment.centerLeft, child: Semantics(expanded: _showAdvanced,
          child: FxButton(label: '高级信息', size: FxButtonSize.sm,
            variant: FxButtonVariant.ghost, icon: _showAdvanced ? LucideIcons.chevronDown : LucideIcons.chevronRight,
            onPressed: () => setState(() => _showAdvanced = !_showAdvanced)))),
        if (_showAdvanced) _detailField('签发请求', row.issueRequestId!),
      ],
      const SizedBox(height: SlowlightSpacing.md),
      _caption('明文不可再次查看。'),
    ]);

  // The feature owns the permission layout, not new visual controls.
  // All available scopes are derived from the existing server-aligned catalog.
  static const _sections = <String, List<String>>{
    '任务与习惯': ['tasks','lists','tags','habits','sessions'],
    '记录与回顾': ['system-tags','tag-links','reflections','inbox','review','analytics','outputs','summaries'],
    '其他业务': ['reminder','tag-impact','undo-receipts','rest-facts','record-config','knowledge'],
  };
  static const _ops = ['read','write','delete'];

  List<({String title, List<({String name,List<String?> keys})> rows})> _permissionGroupsFor(bool bound) {
    final result = <({String title, List<({String name,List<String?> keys})> rows})>[];
    for (final section in _sections.entries) {
      final items = <({String name,List<String?> keys})>[];
      for (final id in section.value) {
        final module = accessTokenGroups[id]!;
        final keys = <String?>[for (final op in _ops)
          if (module.$2.contains(op) && (!bound || _sourceScopes.contains('mcp:$id:$op')))
            'mcp:$id:$op' else null];
        if (keys.any((key) => key != null)) items.add((name: module.$1, keys: keys));
      }
      if (items.isNotEmpty) result.add((title: section.key, rows: items));
    }
    if (!bound) result.add((title: '快捷权限', rows: [
      (name: '今日任务', keys: <String?>['tasks:read',null,null]),
      (name: '今日回顾', keys: <String?>['review:read',null,null]),
      (name: '收集箱新增', keys: <String?>[null,'inbox:write',null]),
    ]));
    return result;
  }

  List<({String title, List<({String name,List<String?> keys})> rows})> get _permissionGroups => _permissionGroupsFor(_source != 0);

  List<String> _otherScopes(AccessTokenMetadata row) {
    final known = _permissionGroupsFor(row.sourceId != null).expand((group) => group.rows)
      .expand((item) => item.keys).whereType<String>().toSet();
    if (row.sourceId != null) known.add('mcp:records:ingest');
    return row.scopes.toSet().difference(known).toList();
  }

  bool _selected(String key) => switch (key) {
    'tasks:read' => _todayTasks, 'review:read' => _todayReview,
    'inbox:write' => _inbox, _ => _scopes.contains(key),
  };

  void _setScope(String key, bool value) {
    switch (key) {
      case 'tasks:read': _todayTasks = value; break;
      case 'review:read': _todayReview = value; break;
      case 'inbox:write': _inbox = value; break;
      default: if (value) { _scopes.add(key); } else { _scopes.remove(key); }
    }
  }

  int get _permissionCount => _permissionGroups.expand((group) => group.rows)
      .expand((row) => row.keys).whereType<String>().where(_selected).length + (_source != 0 ? 1 : 0);

  void _bulkPermission({required bool readsOnly}) {
    setState(() {
      for (final group in _permissionGroups) {
        for (final row in group.rows) {
          for (var i = 0; i < row.keys.length; i++) {
            final key = row.keys[i];
            if (key != null && (!readsOnly || i == 0)) _setScope(key, readsOnly);
          }
        }
      }
    });
  }

  Widget _permissionCell(String name, String? key, int index, double width, bool enabled, Set<String>? grants) {
    final height = _mobile ? SlowlightControlSize.minTouchTarget : SlowlightControlSize.buttonSm;
    if (key == null) return SizedBox(width: width, child: Semantics(label: '不适用', child: Center(child: _caption('—'))));
    if (grants != null) {
      final granted = grants.contains(key);
      final colors = Theme.of(context).colorScheme;
      return SizedBox(width: width, height: height, child: Center(child: Semantics(
        key: ValueKey('access_token.grant.$key'),
        label: '$name ${['读取','写入','删除'][index]} · ${granted ? '已授权' : '未授权'}',
        child: Icon(granted ? LucideIcons.check : LucideIcons.circle,
          size: SlowlightIconSize.sm,
          color: granted ? colors.onSurface : colors.onSurfaceVariant))));
    }
    final selected = _selected(key);
    return SizedBox(width: width, child: ConstrainedBox(
      constraints: BoxConstraints(minHeight: height),
      child: FxInkWell(canRequestFocus: false, excludeFromSemantics: true,
        onTap: enabled ? () => setState(() => _setScope(key, !selected)) : null,
        child: Center(child: Semantics(
          label: '$name ${['读取','写入','删除'][index]}',
          child: FxCheckbox(key: ValueKey('access_token.scope.$key'), value: selected,
            enabled: enabled, onChanged: (v) => setState(() => _setScope(key, v))))))));
  }

  Widget _permissionMatrix({bool enabled = false, AccessTokenMetadata? readOnly}) => LayoutBuilder(builder: (context, constraints) {
    final width = (constraints.maxWidth * .16).clamp(
      _mobile ? SlowlightControlSize.minTouchTarget : 32.0, 120.0).toDouble();
    final groups = _permissionGroupsFor(readOnly != null ? readOnly.sourceId != null : _source != 0);
    final grants = readOnly?.scopes.toSet();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ColoredBox(color: fxSubtleSurface(context), child: Padding(
        padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.md),
        child: Row(children: [
          Expanded(child: _caption('业务模块')),
          for (final label in ['读取','写入','删除'])
            SizedBox(width: width, child: Center(child: _caption(label))),
        ]))),
      for (final group in groups) ...[
        FxSectionHeader(title: group.title),
        for (final row in group.rows) ...[
          Row(children: [
            Expanded(child: Padding(
              padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.xs),
              child: Text(row.name, style: SlowlightTypography.body(context)))),
            for (var i = 0; i < row.keys.length; i++)
              _permissionCell(row.name, row.keys[i], i, width, enabled, grants),
          ]),
          const FxSeparator.horizontal(height: 1, margin: EdgeInsets.zero),
        ],
      ],
    ]);
  });

  Widget _form() {
    final enabled = !_busy && !_unknown;
    final name = FxInput(key: const ValueKey('access_token.name'), label: '名称',
      controller: _name, maxLength: 100, enabled: enabled,
      errorText: _error == '名称须为 1–100 个字符。' ? _error : null,
      onChanged: (_) { if (_error == '名称须为 1–100 个字符。') setState(() => _error = null); });
    final expiry = FxFormField(label: '有效期', child: FxSelect<int>(value: _days, enabled: enabled,
      options: const [FxSelectOption(value:30,label:'30 天'), FxSelectOption(value:90,label:'90 天'),
        FxSelectOption(value:365,label:'365 天'), FxSelectOption(value:0,label:'永久')],
      onChanged: (v) { if (v != null) setState(() => _days = v); }));
    final source = FxFormField(label: '数据来源', child: FxSelect<int>(value: _source, enabled: enabled,
      options: [const FxSelectOption(value:0,label:'不绑定来源'),
        for(final s in _sources ?? <({int id, String name})>[]) FxSelectOption(value:s.id,label:s.name)],
      onChanged: (v) { if (v != null) setState(() {
        _source = v; _inbox = false; _scopes.clear();
        if (_source == 0) { _todayTasks = true; _todayReview = true; }
      }); }));
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      LayoutBuilder(builder: (context, constraints) {
        if (!_mobile && constraints.maxWidth >= 480) {
          return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(flex: 5, child: name), const SizedBox(width: SlowlightSpacing.xl),
            Expanded(flex: 3, child: expiry), const SizedBox(width: SlowlightSpacing.xl),
            Expanded(flex: 4, child: source),
          ]);
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          name, const SizedBox(height: SlowlightSpacing.md),
          if (constraints.maxWidth >= 260 && MediaQuery.textScalerOf(context).scale(14) <= 18.2)
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: expiry), const SizedBox(width: SlowlightSpacing.md), Expanded(child: source),
            ])
          else ...[expiry, const SizedBox(height: SlowlightSpacing.md), source],
        ]);
      }),
      if (_days == 0) _caption('长期有效，直至撤销或账号失效。'),
      if (_sourceError != null) ...[
        _message(_sourceError!),
        FxButton(label: '重新读取来源', variant: FxButtonVariant.outline, size: FxButtonSize.sm,
          onPressed: enabled ? _loadSources : null),
      ],
      if (_source != 0) _caption('包含绑定来源的记录接入权限。'),
      const SizedBox(height: SlowlightSpacing.xl),
      FxActionBar(leading: Text('授权范围 · 已选 $_permissionCount 项', style: SlowlightTypography.body(context)
          .copyWith(fontWeight: FontWeight.w600)), actions: [
        FxButton(label: '全选读取', variant: FxButtonVariant.ghost, size: FxButtonSize.sm,
          onPressed: enabled ? () => _bulkPermission(readsOnly: true) : null),
        FxButton(label: '清空', variant: FxButtonVariant.ghost, size: FxButtonSize.sm,
          onPressed: enabled ? () => _bulkPermission(readsOnly: false) : null),
      ]),
      const SizedBox(height: SlowlightSpacing.xs),
      if (_unknown) SelectableText('签发请求：$_issueRequestId', style: SlowlightTypography.caption(context)),
      _permissionMatrix(enabled: enabled),
    ]);
  }

  Widget _receipt() => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    if (_issued != null) ...[
      _tokenIdentity(_issued!, SlowlightTypography.cardTitle(context)),
      _caption('创建时间：${_date(_issued!.createdAt, '—')}'),
      _caption('到期时间：${_date(_issued!.expiresAt, '永久')}'),
      const SizedBox(height: SlowlightSpacing.xl),
    ],
    Text('请立即保存令牌', style: SlowlightTypography.body(context).copyWith(fontWeight: FontWeight.w600)),
    _caption('完整明文仅显示此次，关闭后无法再次查看。'),
    const SizedBox(height: SlowlightSpacing.xl),
    FxCard(expanded: true, padding: const EdgeInsets.all(SlowlightSpacing.xl), child: SelectableText(_secret!,
      key: const ValueKey('access_token.secret'))),
    const SizedBox(height: SlowlightSpacing.md),
    FxButton(label: _copied ? '已复制 · 再次复制' : '复制令牌',
      variant: FxButtonVariant.outline, onPressed: _copy),
    if (_error != null) _message(_error!),
  ]);

  List<Widget> _footer() => [
    if (_invalid) FxButton(label: '关闭', onPressed: _busy ? null : _pop)
    else if (_secret != null) FxButton(label: '完成', onPressed: _busy ? null : _close)
    else if (_editing) ...[
      FxButton(label: _unknown ? '返回列表' : '取消', variant: FxButtonVariant.outline,
        onPressed: _busy ? null : _close),
      if (_unknown && !_retrySame)
        FxButton(label: _busy ? '处理中…' : '核对签发', onPressed: _busy ? null : _reconcileIssue)
      else FxButton(key: const ValueKey('access_token.create'), label: _busy ? '处理中…' : _retrySame ? '原请求重试' : '创建令牌',
        onPressed: _busy ? null : _create),
    ] else if (_detail != null) ...[
      if (!widget.desktopDialog)
        FxButton(label: '返回', variant: FxButtonVariant.outline,
          onPressed: _busy ? null : _close),
      if (_detail!.revokedAt == null)
        FxButton(label: '撤销令牌', variant: FxButtonVariant.destructive,
          onPressed: _writable ? () => _revoke(_detail!) : null),
    ] else FxButton(label: '关闭', variant: FxButtonVariant.outline,
      onPressed: _busy ? null : _close),
  ];

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final maxHeight = (height - keyboard - (_mobile ? 80 : 96))
      .clamp(0.0, height * .84).toDouble();
    final detail = _detail;
    final list = !_invalid && _secret == null && !_editing && detail == null;
    final createAction = list ? FxButton(
      key: const ValueKey('access_token.new'), label: '创建令牌',
      icon: LucideIcons.plus,
      onPressed: _writable && _rows != null ? _new : null,
    ) : null;
    final scroll = SingleChildScrollView(
      key: ValueKey(_invalid ? 'invalid' : _secret != null ? 'receipt' : _editing ? 'form' : detail != null ? 'detail.${detail.id}' : 'list'),
      primary: false,
      child: _invalid ? _message(_error!) :
        _secret != null ? _receipt() : _editing ? _form() : detail != null ? _detailBody(detail) : _list(),
    );
    final actions = _footer();
    final hasError = _editing && _error != null;
    final footer = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (hasError) ...[
          _message(_error!), const SizedBox(height: SlowlightSpacing.xs),
        ],
        FxDialogActions(actions: actions),
      ],
    );
    return PopScope(
      canPop: _allowPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) FxDialog.requestDismiss(context, fromBack: true,
          onDismissRequested: widget.desktopDialog ? _closeWhole : _close);
      },
      child: widget.desktopDialog
        ? FxDialog.surface(
            context,
            title: _title,
            variant: FxDialogVariant.fullTask,
            bodyOwnsScroll: true,
            closeEnabled: _wholeCloseEnabled,
            headerLeading: !_invalid && _secret == null && (_editing || detail != null)
              ? FxIconButton(
                  key: const ValueKey('access_token.back'),
                  icon: LucideIcons.chevronLeft,
                  tooltip: '返回上一层',
                  onPressed: _busy ? null : () => FxDialog.requestDismiss(
                    context, onDismissRequested: _close),
                ) : null,
            headerTrailing: createAction,
            child: scroll,
            footerBuilder: actions.isEmpty && !hasError ? null : (_) => footer,
          )
        : ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              FxSectionHeader(title: _title,
                titleStyle: SlowlightTypography.componentDialogTitle(context),
                trailingWidget: createAction),
              const SizedBox(height: SlowlightSpacing.md),
              Flexible(child: scroll),
              const SizedBox(height: SlowlightSpacing.md),
              const FxSeparator.horizontal(height: 1, margin: EdgeInsets.zero),
              const SizedBox(height: SlowlightSpacing.md),
              footer,
            ]),
          ),
    );
  }
}
