part of 'daily_todo_screen.dart';

extension _DailyTodoSections on _DailyTodoScreenState {
  // V4 uses one surface: rows, shared section headers and semantic dividers.
  Widget _flat(Widget child) => child;
  Widget _gap() => const SizedBox(height: SlowlightSpacing.md);
  Widget _caption(String text) => Text(text, style: SlowlightTypography.caption(context));
  Widget _feedback(String text, {bool error = false}) => Padding(
    padding: const EdgeInsets.only(bottom: SlowlightSpacing.md),
    child: Text(text, style: SlowlightTypography.secondary(context).copyWith(
      color: error ? Theme.of(context).colorScheme.error : null)),
  );
  Widget _actions(List<Widget> children) => FxActionBar(actions: children);
  Widget _statusGroup(List<Widget> children) => Wrap(
      spacing: SlowlightSpacing.md, runSpacing: SlowlightSpacing.md, children: children);
  Widget _line() => Divider(height: SlowlightSpacing.xl, thickness: 1, color: fxDivider(context));

  DailyTodoDraft get _savedDraft => DailyTodoDraft.fromConfig(todoMap(_target['config']));
  String get _tableName => todoText(_display['table_name']).isNotEmpty
      ? todoText(_display['table_name']) : _table.isEmpty ? '未绑定目标表' : '目标表名称尚未读取';
  String _range(int days) => days == 1 ? '当天' : '含当天 $days 天';
  String get _previewState => todoText(_previewSummary['state']);
  List<Map<String, dynamic>> get _problems => todoList(_previewSummary['issues']);
  bool get _hasPreviewChanges => _items.any((i) =>
      const {'create','bind','update','cancel'}.contains(_op(i)['Action']));
  bool get _hasConflicts => _items.any((i) => _op(i)['Action'] == 'conflict');
  bool get _canSave => !_busy && !_blocked && !_writeUncertain && !_targetBusy &&
      _dirty && _inspected && _draft.validate(_fields) == null &&
      int.tryParse(_days.text.trim()) == _draft.windowDays;
  String get _workspaceStatus {
    if (_targetBusy) return '同步进行中或待核对';
    if (_writeUncertain) return '结果未确认';
    if (_recordError != null) return '读取同步记录失败';
    if (_targetId != null && !_dirty && _inspected && _draft.validate(_fields) != null) return '已保存的字段需要修正';
    if (_showTargetEditor || _table.isEmpty) return '尚未选择目标表';
    if (_dirty) return '有未保存的修改';
    if (_targetId == null) return '映射待完善';
    if (_previewState == 'blocked') return '预览受阻，尚未同步';
    if (_previewState == 'read_error') return '预览未完成';
    if (_digest != null) {
      if (_hasConflicts) return '预览受阻，存在匹配冲突';
      return _hasPreviewChanges ? '预览通过，尚未同步' : '无需变更';
    }
    if (_previewState == 'conflict') return '上次预览存在匹配冲突';
    if (_previewState == 'ready') return '上次预览通过，需重新预览';
    if (_previewState == 'empty') return '上次预览无需变更';
    if (_target['manual_verified'] == true && _target['last_result'] == 'confirmed') return '同步正常';
    if (_target['last_result'] == 'partial' || _target['last_result'] == 'failed') return '上次同步未全部完成';
    return '配置已保存，等待预览';
  }
  String get _workspaceDescription {
    if (_targetBusy || _writeUncertain) return '请核对同步记录，结果确认前不要重复写入。';
    if (_recordError != null) return '以下为上次已读取的配置，请刷新同步记录。';
    if (_targetId != null && !_dirty && _inspected && _draft.validate(_fields) != null) return '请检查字段和状态对应关系，保存后重新预览。';
    if (_showTargetEditor || _table.isEmpty) return '粘贴多维表格链接，选择需要同步的表。';
    if (_dirty) return '摘要仍为已保存配置，草稿尚未生效。';
    if (_targetId == null) return '确认字段和习惯的对应关系后保存。';
    if (_previewState == 'blocked') return '飞书原表中有 ${_previewSummary['count']} 条记录需要修正，本次未写入飞书。';
    if (_previewState == 'read_error') return todoText(_previewSummary['message']);
    if (_digest != null) return _hasConflicts ? '请在预览中确认对应原行。'
        : _hasPreviewChanges ? '核对本次变化，确认后才会写入。' : '当前范围没有需要修改的记录。';
    if (_previewState.isNotEmpty) return '以下为上次预览摘要，不能直接执行。请重新预览当前数据。';
    if (_target['manual_verified'] == true && _target['last_result'] == 'confirmed') return '最近同步已获得确认回执。';
    if (_target['last_result'] == 'partial' || _target['last_result'] == 'failed') return '请查看同步记录，仅对明确失败项重新预览。';
    return '先预览预计变化，确认后再写入飞书。';
  }
  bool get _attention => _writeUncertain || _targetBusy || _recordError != null ||
      _previewState == 'blocked' || _previewState == 'read_error' || _hasConflicts;

  Widget _workspaceHeader() => FxActionBar(
    leading: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(_tableName, style: SlowlightTypography.componentPageTitle(context)),
      _caption(_targetId == null ? 'Slowlight → 飞书 · 尚未保存配置' :
        'Slowlight → 飞书 · ${_savedDraft.habits.length} 个习惯 · ${_range(_savedDraft.windowDays)}'),
    ]),
    actions: [
      if (_externalTarget != null) FxButton(label: '在飞书打开', icon: LucideIcons.externalLink,
        size: FxButtonSize.sm, variant: FxButtonVariant.ghost, onPressed: _openFeishu),
    ],
  );

  Future<void> _previewRolling() async {
    if (!_ready || _busy) return;
    setState(() { _history = false; _invalidate(); });
    await _preview();
  }

  Widget _workspaceFooter() {
    final actions = <Widget>[];
    FxButton primary(String label, Future<void> Function()? callback) =>
        FxButton(label: label, onPressed: _busy ? null : callback);
    if (_targetBusy || _writeUncertain || _recordError != null) {
      actions.add(primary(_tab == 4 ? '刷新记录' : '核对记录',
        _tab == 4 ? _refresh : () => _changeTab(4)));
    } else if (_showTargetEditor || _table.isEmpty) {
      actions.add(primary(_tab == 0 ? '读取数据表' : '选择目标表', _tab == 0 ? () => _inspect() : () => _changeTab(0)));
    } else if (_dirty) {
      actions.add(FxButton(label: '放弃草稿', variant: FxButtonVariant.outline,
        onPressed: _busy ? null : () async {
          if (!await _discardIfDirty() || !mounted || _blocked) return;
          final latest = _targets.where((t) => t['id'] == _targetId).toList();
          setState(() { _selectTarget(latest.isEmpty ? {} : latest.single); _tab = 0; _error = null; });
          if (_targetId != null) await _perform(_loadRecords);
        }));
      actions.add(primary('保存配置', _canSave ? _save : null));
    } else if (_targetId == null) {
      actions.add(primary('完善映射', () => _changeTab(1)));
    } else if (_inspected && _draft.validate(_fields) != null) {
      actions.add(primary('完善映射', () => _changeTab(1)));
    } else if (_digest != null && _hasConflicts) {
      if (_tab == 3) actions.add(primary('重新预览', _ready ? () => _preview(preserveRetry: true) : null));
      else actions.add(primary('查看冲突', () => _changeTab(3)));
    } else if (_digest != null && _hasPreviewChanges) {
      actions.add(FxButton(label: '重新预览', variant: FxButtonVariant.outline,
        onPressed: _busy || !_ready ? null : () => _preview(preserveRetry: _retryIds.isNotEmpty)));
      actions.add(primary(_tab == 3 ? '确认同步' : '查看预览',
        _tab == 3 ? (_ready && _draft.exclusive ? _execute : null) : () => _changeTab(3)));
    } else if (_previewState == 'blocked' || _previewState == 'read_error' || _digest != null) {
      actions.add(primary('重新预览', _ready ? () => _preview(preserveRetry: _retryIds.isNotEmpty) : null));
    } else if ((_target['last_result'] == 'partial' || _target['last_result'] == 'failed') && _tab != 4 && _tab != 3) {
      actions.add(primary('查看失败记录', () => _changeTab(4)));
    } else {
      actions.add(primary('预览变更', _ready ? (_tab == 3 ? () => _preview(preserveRetry: _retryIds.isNotEmpty) : _previewRolling) : null));
    }
    return Column(mainAxisSize: MainAxisSize.min, children: [
      _line(),
      FxActionBar(leading: _caption(_workspaceStatus), actions: actions),
    ]);
  }

  Widget _tabBody() {
    switch (_tab) {
      case 1: return _fieldsView();
      case 2: return _habitsView();
      case 3: return _previewView();
      case 4: return _recordsView();
      default: return _overview();
    }
  }

  Widget _targetPicker() => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const FxSectionHeader(title: '目标表'),
      if (_targets.isNotEmpty) ...[
        FxSelect<int>(
          value: _targetId ?? 0, enabled: !_busy && (!_writeUncertain || _targetId == null),
          options: [
            for (final t in _targets)
              FxSelectOption(value: t['id'] as int,
                  label: todoText(todoMap(t['display'])['table_name']).isEmpty
                      ? '名称尚未读取 · 目标 ${t['id']}' : todoText(todoMap(t['display'])['table_name'])),
            const FxSelectOption(value: 0, label: '绑定其他目标表'),
          ],
          onChanged: _switchTarget,
        ),
        _gap(),
      ],
      FxInput(label: '飞书多维表格链接', controller: _link,
        placeholder: 'https://…feishu.cn/base/…',
        enabled: !_busy && (!_writeUncertain || _targetId == null),
        onChanged: (_) => _edit(() {
          _inspected = false;
          _clearTableDiscovery();
        })),
      _gap(),
      _caption('粘贴多维表格链接即可读取数据表；若链接已指向具体表，将直接检查字段。'),
      if (_discoveredApp.isNotEmpty) ...[
        _gap(),
        if (_availableTables.isEmpty)
          _caption('没有可用数据表，请检查应用的表格访问权限后重试。')
        else ...[
          const Text('目标数据表'),
          const SizedBox(height: SlowlightSpacing.xs),
          FxSelect<String>(
            key: const ValueKey('daily-todo-target-table-picker'),
            value: _inspected && _app == _discoveredApp &&
                _availableTables.any((t) => t['table_id'] == _table) ? _table : null,
            placeholder: '请选择数据表',
            enabled: !_busy && (!_writeUncertain || _targetId == null),
            options: [
              for (final t in _availableTables)
                FxSelectOption(value: todoText(t['table_id']),
                  label: _availableTables.where((other) => other['name'] == t['name']).length > 1
                    ? '${todoText(t['name'])} · ${todoText(t['table_id'])}'
                    : todoText(t['name'])),
            ],
            onChanged: _chooseTable,
          ),
          _caption('选择后自动读取对应字段，不会创建或修改飞书数据。'),
        ],
      ],

      if (_targetId != null) FxButton(label: '取消切换', variant: FxButtonVariant.ghost,
        onPressed: _busy ? null : () async {
          if (!await _discardIfDirty() || !mounted) return;
          setState(() { _selectTarget(_target); _showTargetEditor = false; });
          await _perform(_loadRecords);
        }),
    ]);

  Widget _problemList() {
    if (_previewState != 'blocked' || _problems.isEmpty || _dirty) return const SizedBox.shrink();
    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final issue in _problems) {
      grouped.putIfAbsent(todoText(issue['record_id']), () => []).add(issue);
    }
    return FxExpansionTile(
      key: ValueKey('daily-todo-problems-${_previewSummary['checked_at']}'),
      initiallyExpanded: true, dense: true, tilePadding: EdgeInsets.zero,
      childrenPadding: EdgeInsets.zero,
      title: Text('问题记录 · ${grouped.length} 条'),
      children: [
        for (final group in grouped.values)
          FxListTile(
            title: todoText(group.first['title']).trim().isEmpty ? '无标题记录' : todoText(group.first['title']),
            subtitle: group.map((i) => '${todoText(i['field_name'])}：${todoText(i['reason'])}').join('；'),
            leading: Icon(LucideIcons.circleAlert, size: SlowlightIconSize.sm,
                color: Theme.of(context).colorScheme.error),
            density: FxListTileDensity.detailed, showDivider: true),
        _caption('在飞书补齐或修正上述字段后重新预览。'),
      ],
    );
  }

  Widget _statusSection() => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text(_workspaceStatus, style: SlowlightTypography.cardTitle(context).copyWith(
      color: _attention ? Theme.of(context).colorScheme.error : null)),
    const SizedBox(height: SlowlightSpacing.xs),
    _caption(_workspaceDescription),
    if (todoText(_previewSummary['checked_at']).isNotEmpty && !_dirty)
      _caption('上次预览：${todoText(_previewSummary['checked_at'])}'),
    _line(),
    _problemList(),
  ]);

  Widget _savedMappingSummary() {
    final saved = _savedDraft;
    String displayName(String role) {
      final id = saved.fields[role] ?? '';
      if (id.isEmpty) return '未映射';
      for (final field in todoList(_display['fields'])) {
        if (field['field_id'] == id) return todoText(field['field_name']);
      }
      return '字段名称尚未读取';
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      FxSectionHeader(title: '已保存的映射', trailingWidget: FxButton(label: '编辑', icon: LucideIcons.pencil, size: FxButtonSize.sm,
        variant: FxButtonVariant.ghost, onPressed: _busy || _writeUncertain || _table.isEmpty ? null : () => _changeTab(1))),
      if (_targetId == null) _caption('尚未保存配置')
      else for (final role in ['title','date','status'])
        Padding(padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.md), child: Row(children: [
          Expanded(child: _caption(DailyTodoDraft.roles[role]!)),
          const Icon(LucideIcons.arrowRight, size: SlowlightIconSize.sm),
          const SizedBox(width: SlowlightSpacing.md),
          Expanded(flex: 2, child: Text(displayName(role))),
        ])),
      _line(),
      FxListTile(title: '同步习惯', subtitle: _targetId == null ? '尚未选择' :
        _habits.where((h) => saved.habits.containsKey(h['id'])).map((h) => todoText(h['name'])).join('、'),
        trailing: FxButton(label: '${_targetId == null ? 0 : saved.habits.length} 项', size: FxButtonSize.sm,
          variant: FxButtonVariant.ghost, onPressed: _busy || _table.isEmpty ? null : () => _changeTab(2)),
        density: FxListTileDensity.detailed),
    ]);
  }

  Widget _syncSettings() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    const FxSectionHeader(title: '同步设置'),
    FxListTile(title: '同步范围', subtitle: _targetId == null ? '尚未设置' : _range(_savedDraft.windowDays),
      trailing: FxButton(label: '修改', variant: FxButtonVariant.ghost, size: FxButtonSize.sm,
        onPressed: _busy || _writeUncertain || _targetId == null ? null : () async {
          if (!_inspected) {
            await _inspect(selectedLink: _targetLink, openTab: 0);
            if (!mounted || !_inspected || _blocked) return;
          }
          final next = await _textEditor('同步范围', '含当天的天数（1–90）', _days.text);
          if (!mounted || next == null) return;
          final days = int.tryParse(next);
          if (days == null || days < 1 || days > 90) {
            setState(() => _error = '同步范围必须为 1–90 天'); return;
          }
          _edit(() { _days.text = next; _draft.windowDays = days; });
        }), showDivider: true),
    FxListTile(title: '自动同步', subtitle: _target['manual_verified'] == true
      ? '首次手动同步已确认' : '首次手动同步成功后可开启',
      trailing: FxSwitch(value: _target['auto_enabled'] == true,
        onChanged: _busy || _dirty || _targetId == null ||
          (_target['auto_enabled'] != true && (_writeUncertain || _target['manual_verified'] != true || _targetBusy)) ? null : _auto),
      density: FxListTileDensity.detailed, showDivider: true),
    FxCheckbox(value: _draft.exclusive, enabled: !_busy && _inspected && !_writeUncertain,
      label: '确认其他工作流不会同时修改这批记录',
      onChanged: (value) => _edit(() => _draft.exclusive = value)),
    if (!_draft.exclusive) _caption('确认并保存后才可执行同步。'),
    if (!_inspected && _targetId != null && !_writeUncertain)
      FxButton(label: '读取字段后编辑同步设置', icon: LucideIcons.pencil,
        size: FxButtonSize.sm, variant: FxButtonVariant.ghost,
        onPressed: _busy ? null : () => _inspect(selectedLink: _targetLink, openTab: 0)),
    _line(),
    FxListTile(title: '最近同步', subtitle: _targetId == null ? '尚无记录' : _resultName(todoText(_target['last_result'])),
      trailing: FxButton(label: '查看', size: FxButtonSize.sm, variant: FxButtonVariant.ghost,
        onPressed: _targetId == null || _busy ? null : () => _changeTab(4)), showDivider: true),
    _actions([
      FxButton(label: '历史补录', variant: FxButtonVariant.ghost, onPressed: _ready && !_busy ? () {
        setState(() { _history = true; _invalidate(); _previewSummary = {}; _tab = 3; });
      } : null),
      FxButton(label: '切换目标表', variant: FxButtonVariant.ghost,
        onPressed: _busy || _writeUncertain || _targetBusy ? null : () {
          setState(() { _showTargetEditor = true; _tab = 0; });
        }),
    ]),
  ]);

  Widget _overview() => ListView(padding: EdgeInsets.zero, children: [
    _statusSection(),
    if (_showTargetEditor || _table.isEmpty) _targetPicker()
    else LayoutBuilder(builder: (context, constraints) {
      final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
      final wide = constraints.maxWidth >= 720 * scale;
      return wide ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(flex: 3, child: _savedMappingSummary()),
        const SizedBox(width: SlowlightSpacing.page),
        Expanded(flex: 2, child: _syncSettings()),
      ]) : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _savedMappingSummary(), _line(), _syncSettings(),
      ]);
    }),
  ]);

  Widget _fieldsView() {
    if (_writeUncertain || _targetBusy) return ListView(children: [_statusSection()]);
    if (!_inspected) return ListView(children: [
      _flat(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('请先读取真实目标表字段'),
        _gap(),
        FxButton(label: '前往目标表', onPressed: _busy ? null : () => _changeTab(0)),
      ])),
    ]);
    final validation = _draft.validate(_fields);
    final fieldStates = {
      for (final role in DailyTodoDraft.roles.keys)
        role: _draft.fieldMappingState(_fields, role),
    };
    final statusStates = {
      for (final state in DailyTodoDraft.states.keys)
        state: _draft.statusMappingState(_fields, state),
    };
    final mapped = fieldStates.values.where((s) => s == DailyTodoMappingState.mapped).length;
    final optional = fieldStates.values.where((s) => s == DailyTodoMappingState.optionalUnmapped).length;
    final mappedStatuses = statusStates.values.where((s) => s == DailyTodoMappingState.mapped).length;
    final issues = [...fieldStates.values, ...statusStates.values].where((s) => s.blocking).length;
    return ListView(padding: EdgeInsets.zero, children: [
      const FxSectionHeader(title: '映射关系预览'),
      _flat(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        FxSelect<String>(key: const ValueKey('daily-todo-mapping-template'),
          placeholder: '应用内置预设或个人模板', enabled: !_busy && _templates.isNotEmpty,
          options: [
            for (var i = 0; i < _templates.length; i++)
              FxSelectOption(value: '$i', label: '${todoText(_templates[i]['Name'])}${_templates[i]['Builtin'] == true ? '（内置）' : _templates[i]['ExactMapping'] != null ? '（当前表 ID）' : ''}'),
          ],
          onChanged: (value) {
            if (value == null) return;
            _applyMappingTemplate(_templates[int.parse(value)]);
          }),
        _gap(),
        _caption('Slowlight → 飞书字段 · 直接选择即可修改映射'),
        _gap(),
        Text('字段 $mapped/${fieldStates.length} · 状态 $mappedStatuses/${statusStates.length}'
            '${optional > 0 ? ' · $optional 个可选未映射' : ''}'
            '${issues > 0 ? ' · $issues 项待修正' : ''}',
          key: const ValueKey('daily-todo-mapping-summary'),
          style: SlowlightTypography.caption(context).copyWith(
            color: issues > 0 ? Theme.of(context).colorScheme.error : null)),
        _gap(),
        for (final entry in DailyTodoDraft.roles.entries) ...[
          _fieldSelector(entry.key, entry.value, fieldStates[entry.key]!),
          _gap(),
        ],
      ])),
      _gap(),
      const FxSectionHeader(title: '状态值映射'),
      _flat(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _caption('Slowlight → 飞书状态选项'),
        _gap(),
        for (final entry in DailyTodoDraft.states.entries) ...[
          _statusSelector(entry.key, entry.value, statusStates[entry.key]!),
          _gap(),
        ],
        if (validation != null && issues == 0)
          Text(validation, style: TextStyle(color: Theme.of(context).colorScheme.error))
        else if (validation == null)
          const Text('映射校验通过 · 保存配置后生效'),
      ])),
      _gap(),
      _flat(FxExpansionTile(
        key: const ValueKey('daily-todo-mapping-advanced'),
        title: const Text('高级设置'),
        children: [
          _caption('按 ID 保存；名称仅供展示。通用模板按名称建议，专属模板不回退。'),
          _gap(),
          for (final entry in DailyTodoDraft.roles.entries)
            _caption('${entry.value}：${(_draft.fields[entry.key] ?? '').isEmpty ? '未映射' : _draft.fields[entry.key]}'),
          for (final entry in DailyTodoDraft.states.entries)
            _caption('${entry.value}：${(_draft.statuses[entry.key] ?? '').isEmpty ? '未映射' : _draft.statuses[entry.key]}'),
          _gap(),
          _actions([
            FxButton(label: '导入 / 编辑 JSON', icon: LucideIcons.pencil,
                variant: FxButtonVariant.outline,
                onPressed: _busy ? null : _importMapping),
            FxButton(label: '复制 JSON', variant: FxButtonVariant.outline,
                onPressed: _busy || validation != null ? null : _exportMapping),
            FxButton(label: '保存为我的模板', variant: FxButtonVariant.outline,
                onPressed: _busy || _dirty || _targetId == null || validation != null
                    ? null : () => _saveTemplate()),
            FxButton(label: '保存当前表 ID 模板', variant: FxButtonVariant.outline,
                onPressed: _busy || _dirty || _targetId == null || validation != null
                    ? null : () => _saveTemplate(exact: true)),
          ]),
        ],
      )),
    ]);
  }

  Widget _mappingRow({
    required String label,
    required DailyTodoMappingState state,
    required Widget selector,
    String? requirement,
  }) {
    final colors = Theme.of(context).colorScheme;
    final status = Text(state.label,
        style: SlowlightTypography.caption(context).copyWith(
          color: state.blocking ? colors.error : colors.onSurfaceVariant));
    final source = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: SlowlightTypography.secondary(context)),
      if (requirement != null) _caption(requirement),
    ]);
    final arrow = Icon(LucideIcons.arrowRight, size: SlowlightIconSize.sm,
        color: colors.onSurfaceVariant);
    return LayoutBuilder(builder: (context, constraints) {
      final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
      if (constraints.maxWidth < 250 * textScale) {
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [Expanded(child: source), const SizedBox(width: SlowlightSpacing.md), arrow]),
          const SizedBox(height: SlowlightSpacing.xs),
          selector,
          const SizedBox(height: SlowlightSpacing.xs),
          status,
        ]);
      }
      final separateStatus = constraints.maxWidth >= 480 * textScale;
      return Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
        Expanded(flex: 2, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          source,
          if (!separateStatus) status,
        ])),
        const SizedBox(width: SlowlightSpacing.md),
        arrow,
        const SizedBox(width: SlowlightSpacing.md),
        Expanded(flex: 3, child: selector),
        if (separateStatus) ...[
          const SizedBox(width: SlowlightSpacing.md),
          Expanded(child: status),
        ],
      ]);
    });
  }

  Widget _fieldSelector(String role, String label, DailyTodoMappingState state) {
    final choices = _draft.optionsFor(_fields, role);
    final id = _draft.fields[role] ?? '';
    final optional = !DailyTodoDraft.isRequiredRole(role);
    final exists = choices.any((f) => f['field_id'] == id);
    return _mappingRow(label: label, state: state,
      requirement: optional ? '选填 / 写入' : '必填 / 读写',
      selector: Semantics(label: '$label 对应飞书字段', child: FxSelect<String>(
        key: ValueKey('daily-todo-field-$role'),
        value: exists ? id : (optional && id.isEmpty ? '' : null),
        placeholder: '选择实际字段', enabled: !_busy && !_writeUncertain && !_targetBusy,
        options: [
          if (optional) const FxSelectOption(value: '', label: '不映射'),
          for (final f in choices)
            FxSelectOption(value: todoText(f['field_id']), label: todoText(f['field_name'])),
        ],
        onChanged: (value) => _edit(() {
          final next = value ?? '';
          if (role == 'status' && next != id) _draft.statuses.clear();
          _draft.fields[role] = next;
        }),
      )),
    );
  }

  Widget _statusSelector(String key, String label, DailyTodoMappingState state) {
    final options = _draft.statusOptions(_fields);
    final id = _draft.statuses[key];
    return _mappingRow(label: label, state: state,
      selector: Semantics(label: '$label 对应飞书状态', child: FxSelect<String>(
        key: ValueKey('daily-todo-status-$key'),
        value: options.any((o) => o['id'] == id) ? id : null,
        placeholder: '选择状态选项', enabled: !_busy && !_writeUncertain && !_targetBusy && options.isNotEmpty,
        options: [
          for (final o in options)
            FxSelectOption(value: todoText(o['id']), label: todoText(o['name'])),
        ],
        onChanged: (value) => _edit(() {
          if (value != null) _draft.statuses[key] = value;
        }),
      )),
    );
  }

  Widget _habitsView() {
    if (_writeUncertain || _targetBusy || !_inspected) return _fieldsView();
    final habits = <Map<String, dynamic>>[
      ..._habits,
      for (final id in _draft.habits.keys)
        if (!_habits.any((h) => h['id'] == id))
          {'id': id, 'name': '已删除的习惯 #$id', 'deleted': true},
    ];
    return ListView.builder(
      padding: EdgeInsets.zero, itemCount: habits.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          FxSectionHeader(title: '同步习惯', trailing: '${_draft.habits.length} 项'),
          _caption('Slowlight 习惯 / 飞书标题 / 同步'),
          _gap(),
          if (habits.isEmpty) const Text('当前云端没有可选习惯。'),
        ]);
        final habit = habits[index - 1];
        final id = habit['id'] as int;
        final selected = _draft.habits[id];
        final name = todoText(habit['name']);
        final title = selected == null ? '未参与同步' :
          todoText(selected['Title']).isEmpty ? name : todoText(selected['Title']);
        return Column(children: [
          Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            Expanded(flex: 3, child: Text(name)),
            const SizedBox(width: SlowlightSpacing.md),
            Expanded(flex: 4, child: selected != null && habit['deleted'] != true
              ? FxButton(label: title, variant: FxButtonVariant.ghost, size: FxButtonSize.sm,
                expanded: true, onPressed: _busy ? null : () => _editHabit(id)) : _caption(title)),
            const SizedBox(width: SlowlightSpacing.md),
            Semantics(label: '同步$name', child: FxSwitch(value: selected != null,
              onChanged: _busy ? null : (value) => _edit(() {
                if (value) _draft.habits[id] = {'HabitID': id, 'Title': '', 'Category': ''};
                else _draft.habits.remove(id);
              }))),
          ]),
          if (habit['deleted'] == true) _caption('已删除；历史绑定保留'),
          _line(),
        ]);
      },
    );
  }

  String _actionName(String action) => const {
    'create': '新建', 'bind': '绑定', 'update': '更新', 'cancel': '取消',
    'unchanged': '无变更', 'conflict': '冲突', 'skip': '跳过',
  }[action] ?? action;

  String _resultName(String state) => const {
    'confirmed': '已确认', 'rejected': '明确失败', 'unknown': '结果未确认',
    'pending': '待核对', 'partial': '部分成功', 'failed': '未完成',
  }[state] ?? (state.isEmpty ? '尚未执行' : state);

  String _fieldName(String id) {
    for (final field in _fields) {
      if (field['field_id'] == id) return todoText(field['field_name']);
    }
    return '字段名称尚未读取';
  }

  String _changeText(Map<String, dynamic> item, MapEntry<String, dynamic> change) {
    final formatted = todoMap(todoMap(item['display_changes'])[change.key]);
    final values = formatted.isEmpty ? todoMap(change.value) : formatted;
    return '${_fieldName(change.key)}：${values['Before'] ?? '空'} → ${values['After'] ?? '空'}';
  }

  Widget _previewView() {
    if (_writeUncertain || _targetBusy || _dirty || _previewState == 'blocked' || _previewState == 'read_error') {
      return ListView(children: [_statusSection()]);
    }
    final filtered = _filter == 'all' ? _items :
        _items.where((item) => _op(item)['Action'] == _filter).toList();
    return ListView.builder(
      padding: EdgeInsets.zero, itemCount: filtered.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const FxSectionHeader(title: '差异预览'),
          _flat(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            FxSegmented(labels: const ['滚动维护', '历史补录'],
                selectedIndex: _history ? 1 : 0,
                onChanged: (i) {
                  if (_busy) return;
                  setState(() { _history = i == 1; _invalidate(); _previewSummary = {}; });
                }),
            if (_history) ...[
              _gap(),
              FxInput(label: '起始日期 YYYY-MM-DD', controller: _from, enabled: !_busy,
                  onChanged: (_) => setState(_invalidate)),
              _gap(),
              FxInput(label: '截止日期 YYYY-MM-DD', controller: _through, enabled: !_busy,
                  onChanged: (_) => setState(_invalidate)),
              _caption('历史仅补录实际打卡事实，保留旧行计划字段。'),
            ],
            _gap(),
            if (_retryIds.isNotEmpty) _caption('本次仅重试选定失败行'),
            if (!_ready) _caption('请先保存配置，开启至少一个习惯并核对执行状态。'),
            if (!_draft.exclusive) _caption('确认唯一执行端后才能写入。'),
            if (_digest != null) ...[
              _gap(),
              _statusGroup([
                FxChoiceChip(label: '全部 ${_items.length}', selected: _filter == 'all',
                  onTap: _busy ? null : () => setState(() => _filter = 'all')),
                for (final action in ['create','bind','update','cancel','conflict','unchanged','skip'])
                  FxChoiceChip(label: '${_actionName(action)} ${_items.where((i) => _op(i)['Action'] == action).length}',
                    selected: _filter == action, onTap: _busy ? null : () => setState(() => _filter = action)),
              ]),
              _gap(),
              if (_items.isEmpty) _caption('当前范围无差异。'),
            ],
          ])),
          _gap(),
        ]);
        final item = filtered[index - 1];
        final op = _op(item);
        final action = todoText(op['Action']);
        final changes = todoMap(op['Changes']);
        return Padding(padding: const EdgeInsets.only(bottom: SlowlightSpacing.md),
          child: _flat(FxExpansionTile(
            key: ValueKey('${todoMap(op['Key'])['HabitID']}:${todoMap(op['Key'])['Occurrence']}'),
            title: Text('${todoText(item['Date'])} · ${todoText(item['Title'])}'),
            tilePadding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.md),
            childrenPadding: const EdgeInsets.only(bottom: SlowlightSpacing.md),
            subtitle: Text('${_actionName(action)} · ${todoText(op['RecordID']).isEmpty ? '尚未绑定' : '已有飞书记录'}'
              '${changes.isNotEmpty ? '\n${_changeText(item, changes.entries.first)}' : ''}'),
            dense: true,
            children: [
              if (todoText(op['Reason']).isNotEmpty) Text(todoText(op['Reason'])),
              for (final change in changes.entries.skip(1)) Padding(
                padding: const EdgeInsets.only(bottom: SlowlightSpacing.xs),
                child: Text(_changeText(item, change))),
              if (action == 'conflict')
                FxButton(label: '处理冲突', variant: FxButtonVariant.outline,
                  onPressed: _busy ? null : () => _resolve(item)),
            ],
          )),
        );
      },
    );
  }

  Widget _recordsView() => ListView.builder(
    padding: EdgeInsets.zero, itemCount: _records.length + 2,
    itemBuilder: (context, index) {
      if (index == 0) return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const FxSectionHeader(title: '同步记录'),
        _flat(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_unresolved == null ? '未确认数量未知' : '待核对 $_unresolved 行'),
          _gap(),
          if (_recordError != null) Text(_recordError!, style: TextStyle(
            color: Theme.of(context).colorScheme.error)),
          _actions([
            if (_targetBusy) FxButton(label: '恢复遗留执行锁', variant: FxButtonVariant.outline,
              onPressed: _busy || _dirty ? null : _recover),
          ]),
          if (_recordsLoaded && _records.isEmpty) _caption('尚无执行记录'),
          if (!_recordsLoaded && _recordError == null) _caption('尚未读取同步记录'),
        ])),
        _gap(),
      ]);
      if (index == _records.length + 1) return _nextRecord > 0
          ? FxButton(label: '加载更多', variant: FxButtonVariant.outline,
            onPressed: _busy ? null : () => _perform(() => _loadRecords(more: true)))
          : const SizedBox.shrink();
      final record = _records[index - 1], item = todoMap(record['item']);
      final op = _op(item), state = todoText(record['state']);
      return Padding(padding: const EdgeInsets.only(bottom: SlowlightSpacing.md),
        child: _flat(FxExpansionTile(
          key: ValueKey(record['id']),
          tilePadding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.md),
          childrenPadding: const EdgeInsets.only(bottom: SlowlightSpacing.md),
          title: Text('${record['date']} · ${todoText(item['Title']).isEmpty ? '习惯 #${todoMap(op['Key'])['HabitID']}' : item['Title']}'),
          subtitle: Text('${_actionName(todoText(op['Action']))} · ${_resultName(state)}'),
          dense: true,
          children: [
            _caption('对应记录：${todoText(record['record_id']).isEmpty ? '未确认' : '已有飞书记录'}'),
            _caption('执行时间：${todoText(record['created_at'])}'),
            for (final entry in todoMap(op['Changes']).entries)
              Text(_changeText(item, entry)),
            if (state == 'rejected') FxButton(label: '重试此失败行', variant: FxButtonVariant.outline,
              onPressed: _busy || !_ready ? null : () => _retry(record)),
            if (state == 'unknown' || state == 'pending')
              FxButton(label: '核对结果', variant: FxButtonVariant.outline,
                onPressed: _busy || _targetBusy || _dirty ? null : () => _reconcile(record)),
          ],
        )),
      );
    },
  );
}
