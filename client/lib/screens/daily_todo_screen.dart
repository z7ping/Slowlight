import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/daily_todo_draft.dart';
import '../repositories/feishu_integration_repository.dart';
import '../services/api_service.dart';
import '../services/auth_service.dart';
import '../services/data_mode_manager.dart';
import '../ui/fx.dart';

part 'daily_todo_screen_sections.dart';

/// An absent or malformed counter is not a confirmed zero.
Map<String, int>? confirmedDailyTodoCounts(Object? raw) {
  if (raw is! Map) return null;
  const keys = ['Confirmed', 'Rejected', 'Unknown', 'Unchanged', 'Skipped'];
  if (keys.any((key) => raw[key] is! int || (raw[key] as int) < 0)) return null;
  return {for (final key in keys) key: raw[key] as int};
}

class DailyTodoScreen extends StatefulWidget {
  final FeishuIntegrationRepository repository;
  final Future<int?> Function()? accountId;
  final String? initialLink;
  final String? suggestedLink;
  const DailyTodoScreen({super.key, required this.repository, this.accountId, this.initialLink, this.suggestedLink});

  @override
  State<DailyTodoScreen> createState() => _DailyTodoScreenState();
}

class _DailyTodoScreenState extends State<DailyTodoScreen> {
  final _link = TextEditingController();
  final _days = TextEditingController(text: '14');
  final _from = TextEditingController();
  final _through = TextEditingController();
  final _choices = <Map<String, dynamic>>[];
  List<int> _retryIds = [];
  List<Map<String, dynamic>> _targets = [], _habits = [], _templates = [];
  List<Map<String, dynamic>> _fields = [], _items = [], _records = [];
  List<Map<String, dynamic>> _availableTables = [];
  String _discoveredApp = '';
  Map<String, dynamic> _target = {}, _display = {}, _previewSummary = {};
  bool _showTargetEditor = false;
  DailyTodoDraft _draft = DailyTodoDraft();
  int _tab = 0, _epoch = 0, _nextRecord = 0;
  int? _account;
  int? _unresolved;
  bool _busy = false, _loaded = false, _dirty = false, _inspected = false;
  bool _history = false, _recordsLoaded = false, _blocked = false;
  bool _leaving = false, _confirmingExit = false, _writeUncertain = false;
  String? _error, _notice, _recordError, _digest;
  String _app = '', _table = '', _today = '', _filter = 'all';

  int? get _targetId => _target['id'] as int?;
  int get _revision => _target['revision'] as int? ?? 0;
  bool get _targetBusy => _target['busy'] == true;
  bool get _ready => _targetId != null && !_showTargetEditor && !_dirty && !_targetBusy &&
      !_writeUncertain && !_blocked && _recordError == null &&
      _unresolved == 0 && _draft.habits.isNotEmpty;
  String get _targetLink => _app.isEmpty || _table.isEmpty
      ? '' : todoText(_display['link']).isNotEmpty
          ? todoText(_display['link']) : 'https://feishu.cn/base/$_app?table=$_table';

  Uri? get _externalTarget {
    final uri = Uri.tryParse(todoText(_display['link']));
    if (uri == null || uri.scheme != 'https' || uri.userInfo.isNotEmpty ||
        uri.hasPort || !(uri.host.endsWith('.feishu.cn') ||
        uri.host.endsWith('.feishu.com')) || uri.path != '/base/$_app' ||
        uri.queryParameters['table'] != _table) return null;
    return uri;
  }

  Future<void> _openFeishu() async {
    final uri = _externalTarget;
    if (uri == null) return;
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {}
    if (mounted) FxNotice.showContent(context, const Text('无法打开飞书，请检查浏览器'),
        variant: FxNoticeVariant.warning);
  }

  Future<void> _loadDisplay() async {
    if (_targetId == null || _dirty || _targetBusy || _writeUncertain) return;
    try {
      final data = await _request('inspect', body: {'link': _targetLink});
      if (todoText(data['app_token']) != _app || todoText(data['table_id']) != _table ||
          data['fields'] is! List) throw StateError('目标表响应不一致');
      setState(() {
        _fields = todoList(data['fields']);
        _display = todoMap(data['display']);
        _target = {..._target, 'display': _display};
        _inspected = true;
      });
    } catch (_) {
      if (mounted && !_blocked) setState(() => _notice = '无法读取表名或字段，请刷新后重试。');
    }
  }

  @override
  void initState() {
    super.initState();
    DataModeManager().addListener(_modeChanged);
    _initialize();
  }

  @override
  void dispose() {
    DataModeManager().removeListener(_modeChanged);
    for (final controller in [_link, _days, _from, _through]) {
      controller.dispose();
    }
    super.dispose();
  }

  void _modeChanged() {
    if (!mounted || DataModeManager().isCloud) return;
    ++_epoch;
    setState(() {
      _blocked = true;
      _writeUncertain = _writeUncertain || _busy;
      _busy = false;
      _targets = []; _habits = []; _templates = []; _target = {};
      _fields = []; _items = []; _records = [];
      _display = {}; _previewSummary = {};
      _clearTableDiscovery();
      _draft = DailyTodoDraft();
      _link.clear();
      _digest = null;
      _dirty = false;
      _error = '数据模式已变化，请返回飞书设置。云端自动同步不会因本机模式切换而停止。';
    });
  }

  bool _current(int epoch) => mounted && !_blocked && epoch == _epoch;

  Future<int?> _readAccount() async => widget.accountId != null
      ? await widget.accountId!() : (await AuthService.getUser())?.id;

  Future<void> _assertAccount() async {
    if (!mounted || !DataModeManager().isCloud || _blocked) {
      throw StateError('每日 TODO 仅支持当前云端账户');
    }
    final userId = await _readAccount();
    if (userId == null || userId != _account) {
      if (mounted) {
        ++_epoch;
        setState(() {
          _blocked = true;
          _busy = false;
          _targets = []; _habits = []; _templates = []; _target = {};
          _fields = []; _items = []; _records = [];
      _display = {}; _previewSummary = {};
          _clearTableDiscovery();
          _draft = DailyTodoDraft(); _digest = null; _link.clear();
          _dirty = false;
          _error = '云端账户已变化，请返回后重新进入。';
        });
      }
      throw StateError('云端账户已变化');
    }
  }

  Future<Map<String, dynamic>> _request(
    String operation, {
    Map<String, dynamic>? body,
    Map<String, String>? query,
  }) async {
    await _assertAccount();
    final epoch = _epoch;
    try {
      final response = await widget.repository.dailyTodo(operation,
          body: body,
          query: {...?query, 'account_id': '$_account'});
      await _assertAccount();
      if (!_current(epoch)) throw StateError('请求所属工作区已变化');
      return response;
    } catch (_) {
      // A rejected preview contains remote row titles too. Apply the same
      // account/epoch boundary as a successful response.
      await _assertAccount();
      if (!_current(epoch)) throw StateError('请求所属工作区已变化');
      rethrow;
    }
  }

  Future<void> _initialize() async {
    if (_busy) return;
    setState(() { _busy = true; _error = null; });
    final epoch = _epoch;
    try {
      if (!DataModeManager().isCloud) throw StateError('本机模式不支持每日 TODO');
      _account = await _readAccount();
      if (_account == null) throw StateError('请先登录云端账号');
      await _refreshWorkspace(selectInitial: widget.initialLink == null);
      if (!_current(epoch)) return;
      final link = widget.initialLink ?? (_targetId == null ? widget.suggestedLink : null);
      if (link != null && link.isNotEmpty) {
        setState(() { _link.text = link; });
      }
      if (_targetId != null) {
        await _loadRecords();
        if (_current(epoch) && _display.isEmpty) await _loadDisplay();
        else if (_current(epoch) && todoText(_display['table_name']).isEmpty) await _loadDisplay();
      }
      if (_current(epoch)) setState(() => _loaded = true);
    } catch (error) {
      if (_current(epoch)) setState(() => _error = '$error');
    } finally {
      if (_current(epoch)) setState(() => _busy = false);
    }
  }

  Future<void> _perform(Future<void> Function() action, {bool write = false}) async {
    if (_busy || _blocked) return;
    final epoch = _epoch;
    setState(() { _busy = true; _error = null; _notice = null; });
    try {
      await action();
    } catch (error) {
      if (_current(epoch)) {
        setState(() {
          _error = '$error';
          if (write && (error is! DailyTodoRequestRejected ||
              (confirmedDailyTodoCounts(error.result)?['Unknown'] ?? 1) > 0)) {
            _writeUncertain = true;
            _error = '操作结果未确认。请刷新工作区并核对同步记录，勿重复提交。\n$error';
          }
        });
        FxNotice.showContent(context, Text(_error ?? '每日 TODO 操作未完成'),
            variant: FxNoticeVariant.warning);
      }
    } finally {
      if (_current(epoch)) setState(() => _busy = false);
    }
  }

  Future<void> _refreshWorkspace({bool selectInitial = false}) async {
    final data = await _request('workspace');
    if (!mounted || _blocked) return;
    setState(() {
      _targets = todoList(data['targets']);
      _habits = todoList(data['habits']);
      _templates = todoList(data['templates']);
      _today = todoText(data['today']);
      if (selectInitial && _targets.isNotEmpty) {
        _selectTarget(_targets.first);
      } else if (_targetId != null) {
        final matches = _targets.where((t) => t['id'] == _targetId).toList();
        if (matches.isNotEmpty) {
          final latest = matches.single;
          if (latest['revision'] != _revision && !_dirty) {
            _selectTarget(latest);
          } else if (latest['revision'] != _revision && _dirty) {
            _error = '云端配置已变化；草稿保留。请放弃草稿并重新选择目标。';
            _invalidate();
          } else {
            _target = latest;
            if (!_dirty) {
              _display = todoMap(latest['display']);
              if (_digest == null) _previewSummary = todoMap(latest['preview_summary']);
            }
          }
        } else {
          _error = '当前目标已不存在，请重新选择。';
          _target = {};
          _invalidate();
        }
      }
    });
  }

  void _clearTableDiscovery() {
    _availableTables = [];
    _discoveredApp = '';
  }

  void _selectTarget(Map<String, dynamic> target) {
    _clearTableDiscovery();
    _target = target;
    _display = todoMap(target['display']);
    _previewSummary = todoMap(target['preview_summary']);
    _showTargetEditor = target.isEmpty;
    _app = todoText(target['app_token']);
    _table = todoText(target['table_id']);
    _draft = DailyTodoDraft.fromConfig(todoMap(target['config']));
    _link.text = _targetLink;
    _days.text = '${_draft.windowDays}';
    _fields = todoList(_display['fields']);
    _inspected = false;
    _dirty = false;
    _records = [];
    _recordsLoaded = false;
    _recordError = null;
    _nextRecord = 0;
    _unresolved = null;
    _invalidate();
  }

  void _invalidate({bool keepChoices = false}) {
    _digest = null;
    _items = [];
    _filter = 'all';
    if (!keepChoices) _choices.clear();
    _retryIds = [];
  }

  void _edit(VoidCallback change) {
    if (_busy || _blocked || _targetBusy || _writeUncertain) return;
    setState(() {
      change();
      _dirty = true;
      _invalidate();
    });
  }

  Future<bool> _discardIfDirty() async {
    if (!_dirty) return true;
    return await FxDialog.confirm(
      context: context, title: '放弃未保存的映射？',
      content: '当前配置草稿将丢失，已保存的配置和原行绑定不变。',
      confirmText: '放弃修改', draftDiscard: true,
    ) == true;
  }

  Future<void> _switchTarget(int? id) async {
    if (_busy || (_writeUncertain && _targetId != null) || !await _discardIfDirty() || !mounted || _blocked) return;
    setState(() {
      if (id == 0 || id == null) {
        _selectTarget({});
      } else {
        _selectTarget(_targets.firstWhere((t) => t['id'] == id));
      }
      _tab = 0;
      _error = null;
      _notice = null;
      _writeUncertain = false;
    });
    if (_targetId != null) await _perform(_loadRecords);
  }

  Future<void> _chooseTable(String? tableId) async {
    if (tableId == null || _busy || _blocked || _discoveredApp.isEmpty ||
        !_availableTables.any((t) => t['table_id'] == tableId)) return;
    final source = Uri.tryParse(_link.text.trim());
    final link = (source ?? Uri.https('feishu.cn', '/base/$_discoveredApp'))
        .replace(path: '/base/$_discoveredApp', queryParameters: {'table': tableId}, fragment: '').toString();
    await _inspect(selectedLink: link, selectedTable: tableId);
  }

  Future<void> _inspect({String? selectedLink, String? selectedTable, int openTab = 1}) async {
    if (_busy || _blocked || (_writeUncertain && _targetId != null)) return;
    final link = selectedLink ?? _link.text.trim();
    if (link.isEmpty) { setState(() => _error = '请填写飞书多维表格链接'); return; }
    final epoch = _epoch;
    await _perform(() async {
      if (selectedTable == null && !_inspected) {
        setState(_clearTableDiscovery);
      }
      final data = await _request('inspect', body: {'link': link});
      final app = todoText(data['app_token']), table = todoText(data['table_id']);
      if (app.isEmpty) throw StateError('未读取到有效的多维表格');
      if (table.isEmpty) {
        if (selectedTable != null || data['tables'] is! List) {
          throw StateError('未读取到有效的目标表');
        }
        final tables = todoList(data['tables']);
        setState(() {
          _discoveredApp = app;
          _availableTables = tables;
          _inspected = false;
          _tab = 0;
          _invalidate();
          _notice = tables.isEmpty ? '当前多维表格没有可用数据表' : '请选择目标数据表';
        });
        return;
      }
      if ((selectedTable != null && (table != selectedTable || app != _discoveredApp)) ||
          data['fields'] is! List) {
        throw StateError('目标表或字段响应不一致，请重新读取');
      }
      final fields = todoList(data['fields']);
      final changedTarget = app != _app || table != _table;
      if (changedTarget && _app.isNotEmpty && _table.isNotEmpty && _dirty) {
        final confirmed = await FxDialog.confirm(context: context,
          title: '切换目标数据表？', content: '其他目标表将使用独立配置，当前未保存的映射草稿会丢失。',
          confirmText: '切换目标');
        if (confirmed != true || !_current(epoch)) return;
        await _assertAccount();
      }
      if (!_current(epoch)) return;
      final discovered = _discoveredApp == app ? _availableTables : <Map<String, dynamic>>[];
      setState(() {
        if (changedTarget) {
          final matches = _targets.where((t) =>
              t['app_token'] == app && t['table_id'] == table).toList();
          _selectTarget(matches.isEmpty ? {} : matches.single);
          _app = app; _table = table;
          if (matches.isEmpty) _dirty = true;
        }
        _display = todoMap(data['display']);
        if (_display.isEmpty) _display = {'fields': fields};
        if (_targetId != null) _target = {..._target, 'display': _display};
        _link.text = _targetLink;
        if (discovered.isNotEmpty) {
          _availableTables = discovered;
          _discoveredApp = app;
        }
        _fields = fields;
        _inspected = true;
        _tab = openTab;
        _showTargetEditor = false;
        _invalidate();
      });
      if (_targetId != null) await _loadRecords();
    });
  }

  Future<void> _save() async {
    if (!_canSave) return;
    final validation = _draft.validate(_fields);
    if (validation != null) { setState(() { _error = validation; _tab = 1; }); return; }
    if (int.tryParse(_days.text.trim()) != _draft.windowDays) {
      setState(() => _error = '维护窗口必须是 1–90 天'); return;
    }
    final confirmed = await FxDialog.confirm(
      context: context, title: '保存每日 TODO 配置',
      content: '保存后旧预览失效，自动同步暂停；已有飞书记录及原行绑定保留。',
      confirmText: '保存配置',
    );
    if (confirmed != true || !mounted || _busy || _blocked) return;
    await _perform(() async {
      final data = await _request('config', body: {
        'link': _targetLink, 'revision': _revision, 'config': _draft.toConfig(),
      });
      setState(() {
        _target = data;
        _display = todoMap(data['display']);
        _previewSummary = {};
        _dirty = false;
        _tab = 0;
        _invalidate();
        _notice = '配置已保存，自动同步尚未开启。';
      });
      await _refreshWorkspace();
      await _loadRecords();
    }, write: true);
  }

  Map<String, dynamic> _requestContext() => {
    'target_id': _targetId, 'revision': _revision,
  };

  Map<String, dynamic> _options() => {
    'From': _history ? _from.text.trim() : '',
    'Through': _history ? _through.text.trim() : '',
    'Choices': _choices,
  };

  Future<void> _preview({bool preserveRetry = false}) async {
    if (!_ready || _busy) return;
    if (_history && (_from.text.trim().isEmpty || _through.text.trim().isEmpty)) {
      setState(() => _error = '请选择历史起止日期'); return;
    }
    if (!preserveRetry) _retryIds = [];
    await _perform(() async {
      setState(() { _digest = null; _items = []; _previewSummary = {}; _tab = 3; });
      Map<String, dynamic> data;
      try {
        data = await _request('preview', body: {
          ..._requestContext(), 'options': _options(), 'attempt_ids': _retryIds,
        });
      } on DailyTodoRequestRejected catch (error) {
        if (!mounted || _blocked) return;
        final summary = error.previewSummary;
        if (summary == null) rethrow;
        setState(() {
          _previewSummary = summary;
          if (error.fields != null) {
            _fields = error.fields!;
            _display = {..._display, 'fields': _fields};
          }
          if (!_history && _retryIds.isEmpty) _tab = 0;
        });
        return;
      }
      setState(() {
        _items = todoList(data['items']);
        _previewSummary = todoMap(data['preview_summary']);
        _fields = todoList(data['fields']);
        _display = {..._display, 'fields': _fields};
        _inspected = true;
        _digest = todoText(data['digest']);
        _filter = 'all';
        _notice = '预览已更新，尚未写入飞书。';
      });
    });
  }

  Future<void> _execute() async {
    if (!_ready || _digest == null || !_draft.exclusive || !_hasPreviewChanges || _items.any((i) => _op(i)['Action'] == 'conflict')) return;
    final approval = _digest!;
    final confirmed = await FxDialog.confirm(
      context: context, title: '确认同步至每日 TODO',
      content: '将执行当前已确认的${_history ? '历史补录' : '滚动维护'}预览。'
          '取消排期只修改状态，不删除原行；外部工作流应避免同时写入同一批行。',
      confirmText: '确认执行',
    );
    if (confirmed != true || !mounted || _busy || _blocked || _digest != approval) return;
    await _perform(() async {
      setState(() { _digest = null; _writeUncertain = true; });
      try {
        final data = await _request('execute', body: {
          ..._requestContext(), 'digest': approval, 'options': _options(),
          'attempt_ids': _retryIds, 'confirmed': true,
        });
        final result = confirmedDailyTodoCounts(data['result']);
        if (result == null || result['Unknown'] != 0 || result['Rejected'] != 0) {
          throw StateError('执行回执未完整确认');
        }
        setState(() {
          _writeUncertain = false;
          _notice = '已确认 ${result['Confirmed']} 行 · 无变更 ${result['Unchanged']} · 跳过 ${result['Skipped']}';
        });
      } on DailyTodoRequestRejected catch (error) {
        if (!mounted || _blocked) return;
        final result = confirmedDailyTodoCounts(error.result);
        setState(() {
          _writeUncertain = result == null || result['Unknown']! > 0;
          _error = result == null ? '${error.message}\n执行回执未确认，请核对同步记录' :
              '${error.message}\n已确认 ${result['Confirmed']} · 失败 ${result['Rejected']} · 未确认 ${result['Unknown']}';
        });
      }
      if (_blocked || !mounted) return;
      setState(() { _invalidate(); _previewSummary = {}; _tab = 4; });
      await _refreshWorkspace();
      await _loadRecords();
    }, write: true);
  }

  Future<void> _auto(bool enabled) async {
    if (_busy || _targetId == null || _dirty || (enabled && _writeUncertain)) return;
    if (enabled) {
      final confirmed = await FxDialog.confirm(
        context: context, title: '开启自动同步？',
        content: '云端服务每 5 分钟核对滚动排期与打卡。关闭客户端后仍会同步。'
            '请确认原飞书工作流不与 Slowlight 写入同一批行。',
        confirmText: '开启',
      );
      if (confirmed != true || !mounted || _busy || _blocked) return;
    }
    await _perform(() async {
      final result = await _request('auto', body: {..._requestContext(), 'enabled': enabled});
      if (result['enabled'] != enabled) throw StateError('自动同步回执未确认');
      await _refreshWorkspace();
      if (_target['auto_enabled'] != enabled) throw StateError('自动同步状态未确认');
      setState(() => _notice = enabled ? '自动同步已开启' : '自动同步已关闭，原行及绑定保留');
    }, write: true);
  }

  Future<void> _loadRecords({bool more = false}) async {
    if (_targetId == null) return;
    try {
      final data = await _request('records', query: {
        'target_id': '$_targetId',
        if (more && _nextRecord > 0) 'before_id': '$_nextRecord',
      });
      final next = data['next'], unresolved = data['unresolved'];
      if (data['items'] is! List || next is! int || next < 0 ||
          unresolved is! int || unresolved < 0) {
        throw StateError('同步记录回执未确认');
      }
      setState(() {
        final rows = todoList(data['items']);
        _records = more ? [..._records, ...rows] : rows;
        _nextRecord = next;
        _unresolved = unresolved;
        _recordsLoaded = true;
        _recordError = null;
        _writeUncertain = _targetBusy || (_unresolved ?? 1) > 0;
      });
    } catch (error) {
      if (mounted && !_blocked) {
        setState(() {
          _recordError = '$error';
          if (!more) _unresolved = null;
        });
      }
    }
  }

  Future<void> _refresh() async {
    await _perform(() async {
      await _refreshWorkspace();
      if (_targetId != null) {
        await _loadRecords();
        if (!_dirty) await _loadDisplay();
      } else if (_writeUncertain) {
        setState(() {
          _writeUncertain = false;
          _notice = '已刷新云端目标列表，请选择实际已保存的目标。';
        });
      }
      setState(() { _digest = null; _items = []; _choices.clear(); _retryIds = [];
        if (!_dirty) _previewSummary = todoMap(_target['preview_summary']); });
    });
  }

  Future<void> _changeTab(int index) async {
    if (_busy || _blocked) return;
    if (_showTargetEditor && index != 0) {
      setState(() => _tab = index);
      return;
    }
    if ((index == 1 || index == 2) && !_inspected && _targetId != null && !_writeUncertain && !_targetBusy && !_dirty) {
      await _inspect(selectedLink: _targetLink, openTab: index);
      return;
    }
    setState(() => _tab = index);
    if (index == 4 && !_recordsLoaded && _targetId != null) {
      await _perform(_loadRecords);
    }
  }

  Map<String, dynamic> _op(Map<String, dynamic> item) => todoMap(item['Operation']);

  Future<void> _resolve(Map<String, dynamic> item) async {
    final op = _op(item);
    final candidates = <String>{
      ...((op['Candidates'] as List?) ?? const []).map(todoText),
      if (todoText(op['RecordID']).isNotEmpty) todoText(op['RecordID']),
    }.where((id) => id.isNotEmpty).toList();
    String? selected;
    bool restore = false;
    final choice = await _editor<Map<String, dynamic>>(
      '处理匹配冲突',
      (ctx) => StatefulBuilder(builder: (ctx, update) => Column(
        mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(todoText(op['Reason'])),
          const SizedBox(height: SlowlightSpacing.xl),
          FxSelect<String>(
            value: selected, placeholder: '选择处理方式',
            options: [
              const FxSelectOption(value: '__skip', label: '本次跳过此行'),
              if (op['CanCreate'] == true) const FxSelectOption(value: '__create', label: '确认新建此实例'),
              for (final id in candidates) FxSelectOption(value: id, label: '绑定 / 确认 $id'),
            ],
            onChanged: (value) => update(() => selected = value),
          ),
          if (selected != null && selected != '__skip' && selected != '__create') ...[
            const SizedBox(height: SlowlightSpacing.md),
            FxCheckbox(value: restore, label: '若原行已取消，明确恢复',
                onChanged: (value) => update(() => restore = value)),
            Text('如原行已完成，选择确认表示同意按当前 Slowlight 状态同步。',
                style: SlowlightTypography.caption(ctx)),
          ],
          const SizedBox(height: SlowlightSpacing.xl),
          _editorActions(ctx, selected == null ? null : () {
            Navigator.of(ctx).pop({
              'Key': todoMap(op['Key']),
              'RecordID': selected == '__skip' || selected == '__create' ? '' : selected,
              'Skip': selected == '__skip',
              'Create': selected == '__create',
              'Restore': selected != '__skip' && selected != '__create' && restore,
            });
          }),
        ],
      )),
    );
    if (choice == null || !mounted || _blocked || _busy) return;
    setState(() {
      final key = todoMap(choice['Key']);
      _choices.removeWhere((x) {
        final existing = todoMap(x['Key']);
        return existing['HabitID'] == key['HabitID'] && existing['Occurrence'] == key['Occurrence'];
      });
      _choices.add(choice);
      _digest = null;
    });
    await _preview(preserveRetry: true);
  }

  Future<void> _retry(Map<String, dynamic> record) async {
    if (!_ready || _busy) return;
    final id = record['id'];
    if (id is! int) return;
    setState(() {
      _invalidate();
      _retryIds = [id];
      _previewSummary = {};
      final date = todoText(record['date']);
      _history = _today.isNotEmpty && date.compareTo(_today) < 0;
      _from.text = _history ? date : '';
      _through.text = _history ? date : '';
    });
    await _preview(preserveRetry: true);
  }

  Future<void> _reconcile(Map<String, dynamic> record) async {
    if (_busy || _targetBusy || _dirty) return;
    final id = await _textEditor('核对未确认结果', '飞书原行 Record ID',
      todoText(record['record_id']),
      description: '请先在飞书中找到对应原行。系统将重新读取并核对日期与写入值，不会重发原请求。');
    if (id == null || id.isEmpty || !mounted || _blocked) return;
    await _perform(() async {
      await _request('reconcile', body: {
        ..._requestContext(), 'attempt_id': record['id'], 'record_id': id,
        'confirmed': true,
      });
      await _refreshWorkspace();
      await _loadRecords();
      setState(() => _notice = '原行已核对，绑定已确认。');
    }, write: true);
  }

  Future<void> _recover() async {
    final confirmed = await FxDialog.confirm(
      context: context, title: '恢复遗留执行锁',
      content: '仅在所有旧版本服务实例已经停止或升级、上次执行超过 10 分钟后使用。'
          '未确认行会进入待核对状态，不会自动重发。',
      confirmText: '确认恢复', destructive: true,
    );
    if (confirmed != true || !mounted || _busy || _blocked) return;
    await _perform(() async {
      await _request('recover', body: {..._requestContext(), 'confirmed': true});
      await _refreshWorkspace();
      await _loadRecords();
      setState(() => _notice = '执行锁已恢复；请核对所有未确认行。');
    }, write: true);
  }

  Future<void> _importMapping() async {
    if (_busy || !_inspected || _blocked) return;
    final controller = TextEditingController(text: _draft.validate(_fields) == null
        ? const JsonEncoder.withIndent('  ').convert(_draft.exportMapping(_app, _table)) : '');
    final epoch = _epoch;
    final app = _app, table = _table;
    try {
      final raw = await _editor<String>('导入或编辑 JSON 映射', (ctx) => Column(
        mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('粘贴当前目标表的 ID 映射。校验通过后仅更新草稿，保存前不会影响同步。'),
          const SizedBox(height: SlowlightSpacing.md),
          FxInput(label: 'JSON', controller: controller, minLines: 4, maxLines: 10,
              maxLength: 16000, autocorrect: false, enableSuggestions: false),
          const SizedBox(height: SlowlightSpacing.md),
          _editorActions(ctx, () => Navigator.of(ctx).pop(controller.text.trim())),
        ],
      ));
      if (raw == null || !_current(epoch) || _busy || !_inspected || app != _app || table != _table) return;
      String? error;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! Map<String, dynamic>) throw const FormatException('映射须为 JSON 对象');
        error = _draft.importMapping(decoded, app, table, _fields);
      } on FormatException {
        error = 'JSON 格式无效';
      }
      if (error != null) {
        setState(() => _error = error);
        return;
      }
      _edit(() {});
      setState(() { _error = null; _notice = 'ID 映射已导入，请确认并保存配置'; });
    } finally { controller.dispose(); }
  }

  Future<void> _exportMapping() async {
    if (_busy || !_inspected || _draft.validate(_fields) != null) return;
    final epoch = _epoch;
    try {
      await Clipboard.setData(ClipboardData(text:
        const JsonEncoder.withIndent('  ').convert(_draft.exportMapping(_app, _table))));
      if (_current(epoch)) setState(() => _notice = 'JSON 映射已复制，不含凭据或原行 ID');
    } catch (_) {
      if (_current(epoch)) setState(() => _error = '无法复制 JSON 映射');
    }
  }

  void _applyMappingTemplate(Map<String, dynamic> tpl) {
    if (_busy || _blocked || !_inspected) return;
    if (tpl['ExactMapping'] != null) {
      final error = _draft.importMapping(todoMap(tpl['ExactMapping']), _app, _table, _fields);
      if (error != null) {
        setState(() => _error = error);
        return;
      }
      _edit(() {});
    } else {
      _edit(() => _draft.applyTemplate(_fields, todoMap(tpl['Fields']), todoMap(tpl['Statuses'])));
    }
    setState(() => _error = null);
  }

  Future<void> _saveTemplate({bool exact = false}) async {
    if (_dirty || _targetId == null || _busy) return;
    final name = await _textEditor(exact ? '保存当前表 ID 模板' : '保存为我的模板', '模板名称', '',
      description: exact ? '仅用于当前目标表，保存字段及状态 ID，不保存凭据或原行 ID。' : '仅保存字段语义和状态名称，不保存目标表或原行 ID。');
    if (name == null || name.isEmpty || !mounted || _blocked) return;
    if (_templates.any((t) => t['Builtin'] != true && t['Name'] == name)) {
      final replace = await FxDialog.confirm(
        context: context, title: '覆盖同名模板？', content: '将更新「$name」的字段与状态规则。',
        confirmText: '覆盖模板',
      );
      if (replace != true || !mounted || _blocked) return;
    }
    await _perform(() async {
      await _request('templates', body: {..._requestContext(), 'name': name, 'target_specific': exact});
      await _refreshWorkspace();
      setState(() => _notice = '个人模板已保存');
    }, write: true);
  }

  Future<T?> _editor<T>(String title, WidgetBuilder builder, {
    required bool Function() isDirty,
    required T Function() value,
  }) {
    BuildContext? editorContext;
    bool closing = false;
    Future<void> close() async {
      final ctx = editorContext;
      if (ctx == null || !ctx.mounted || closing) return;
      closing = true;
      try {
        if (isDirty()) {
          final discard = await FxDialog.confirm(context: ctx,
            title: '放弃未保存的修改？',
            content: '关闭后将丢失本次编辑。',
            cancelText: '继续编辑', confirmText: '放弃修改',
            destructive: true, draftDiscard: true);
          if (discard != true || !ctx.mounted) return;
        }
        FxDialog.finish<T>(ctx);
      } finally { closing = false; }
    }
    Widget body(BuildContext ctx) {
      editorContext = ctx;
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) FxDialog.requestDismiss(ctx, fromBack: true, onDismissRequested: close);
        },
        child: builder(ctx),
      );
    }
    Widget footer(BuildContext ctx) => FxDialogActions(actions: [
      FxButton(label: '取消', variant: FxButtonVariant.outline,
        onPressed: () => FxDialog.requestDismiss(ctx, onDismissRequested: close)),
      FxButton(label: '确认', onPressed: () => FxDialog.finish<T>(ctx, value())),
    ]);
    if (Theme.of(context).platform == TargetPlatform.android ||
        Theme.of(context).platform == TargetPlatform.iOS) {
      return FxSheet.show<T>(context: context, title: Text(title),
        builder: body, dismissible: false, draggable: false,
        showCloseButton: false, showDragHandle: true, fixedBody: true,
        onDismissRequested: close, footerBuilder: footer, useSafeArea: true);
    }
    return FxDialog.show<T>(context: context, title: title,
      child: Builder(builder: body), fixedBody: true,
      barrierDismissible: false, footerBuilder: footer);
  }

  Future<String?> _textEditor(String title, String label, String initial,
      {String? description}) async {
    final controller = TextEditingController(text: initial);
    try {
      return await _editor<String>(title, (ctx) => Column(
        mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (description != null) Text(description),
          const SizedBox(height: SlowlightSpacing.md),
          FxInput(label: label, controller: controller),
        ],
      ), isDirty: () => controller.text.trim() != initial.trim(),
        value: () => controller.text.trim());
    } finally { controller.dispose(); }
  }

  Future<void> _editHabit(int id) async {
    final current = _draft.habits[id];
    if (current == null) return;
    final title = TextEditingController(text: todoText(current['Title']));
    final category = TextEditingController(text: todoText(current['Category']));
    try {
      final next = await _editor<Map<String, dynamic>>('编辑习惯映射', (ctx) => Column(
        mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Expanded(child: FxInput(label: '飞书标题规则', controller: title,
                placeholder: '留空则跟随习惯名称')),
            FxIconButton(
              key: const ValueKey('daily-todo.habit-mapping.help'),
              icon: LucideIcons.info,
              tooltip: '习惯映射说明',
              onPressed: () async {
                await FxDialog.show<void>(
                  context: ctx,
                  title: '习惯映射说明',
                  child: const Text('已有原行按记录 ID 更新，改名不会丢失绑定。'),
                );
              },
            ),
          ]),
          Text('可用 {name}、{time}、{duration}；小时排期建议包含时间。', style: SlowlightTypography.caption(ctx)),
          const SizedBox(height: SlowlightSpacing.xl),
          FxInput(label: '飞书分类', controller: category, placeholder: '留空使用当前唯一标签'),
        ],
      ), isDirty: () => title.text.trim() != todoText(current['Title']).trim() ||
          category.text.trim() != todoText(current['Category']).trim(),
        value: () => {
          'HabitID': id, 'Title': title.text.trim(), 'Category': category.text.trim(),
        });
      if (next != null && mounted) _edit(() => _draft.habits[id] = next);
    } finally { title.dispose(); category.dispose(); }
  }

  Future<void> _leave() async {
    if (_confirmingExit || _leaving) return;
    _confirmingExit = true;
    try {
      if (_busy) {
        final confirmed = await FxDialog.confirm(context: context,
          title: '离开同步工作区？',
          content: '正在进行的云端请求可能继续执行。再次进入后先刷新并核对同步记录。',
          confirmText: '离开');
        if (confirmed != true) return;
      } else if (!await _discardIfDirty()) { return; }
      if (!mounted) return;
      setState(() => _leaving = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).maybePop();
      });
    } finally { _confirmingExit = false; }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _leaving || (!_dirty && !_busy),
    onPopInvoked: (didPop) { if (!didPop) _leave(); },
    child: Scaffold(body: SafeArea(child: Column(
      children: [
        FxPageHeader(title: '每日 TODO 同步', onBack: _leave,
          actionIcon: _loaded && !_blocked ? LucideIcons.refreshCw : null,
          actionTooltip: '刷新', onAction: _busy ? null : _refresh),
        if (_blocked)
          Expanded(child: Center(child: Padding(
            padding: const EdgeInsets.all(SlowlightSpacing.page), child: Text(_error ?? '工作区已失效'))))
        else if (!_loaded)
          Expanded(child: Center(child: _busy ? const FxSkeletonPage(kind: FxSkeletonPageKind.configuration) :
              FxEmptyState(icon: LucideIcons.cloudOff, title: '无法读取每日 TODO',
                subtitle: _error ?? '请检查云端连接',
                action: FxButton(label: '重新加载', onPressed: _initialize))))
        else
          Expanded(child: Center(child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1120),
            child: Padding(
              padding: const EdgeInsets.all(SlowlightSpacing.xl),
              child: LayoutBuilder(builder: (context, constraints) {
                // Keep navigation and one primary action outside the scrolling
                // body; very short keyboard-constrained windows scroll the header.
                final compactHeight = constraints.maxHeight < 360;
                final header = Column(crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min, children: [
                    _workspaceHeader(),
                    const SizedBox(height: SlowlightSpacing.md),
                    FxSegmented(labels: const ['概览', '字段', '习惯', '预览', '记录'],
                        selectedIndex: _tab, onChanged: _changeTab),
                    const SizedBox(height: SlowlightSpacing.md),
                  ]);
                return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (!compactHeight) header,
                  Expanded(child: NestedScrollView(
                    headerSliverBuilder: (context, innerScrolled) => [
                      SliverToBoxAdapter(child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          if (compactHeight) header,
                          if (_error != null) _feedback(_error!, error: true),
                          if (_notice != null) _feedback(_notice!),
                          if (_busy) const Padding(
                            padding: EdgeInsets.all(SlowlightSpacing.md),
                            child: Center(child: FxCircularProgress())),
                        ],
                      )),
                    ],
                    body: KeyedSubtree(key: ValueKey(_tab), child: _tabBody()),
                  )),
                  _workspaceFooter(),
                ]);
              }),
            ),
          ))),
      ],
    ))),
  );
}
