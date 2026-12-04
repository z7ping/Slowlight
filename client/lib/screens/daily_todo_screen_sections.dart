part of 'daily_todo_screen.dart';

extension _DailyTodoSections on _DailyTodoScreenState {
  Widget _card(Widget child) => FxCard(
    expanded: true, child: child);
  Widget _gap() => const SizedBox(height: SlowlightSpacing.md);
  Widget _caption(String text) => Text(text, style: SlowlightTypography.caption(context));
  Widget _feedback(String text, {bool error = false}) => Padding(
    padding: const EdgeInsets.only(top: SlowlightSpacing.md),
    child: _card(Text(text, style: error
        ? TextStyle(color: Theme.of(context).colorScheme.error) : null)),
  );
  Widget _actions(List<Widget> children) => FxActionBar(actions: children);
  Widget _statusGroup(List<Widget> children) => Wrap(
      spacing: SlowlightSpacing.md, runSpacing: SlowlightSpacing.md, children: children);

  Widget _workspaceHeader() => _card(Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      FxActionBar(
        leading: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text('Slowlight → 飞书', style: SlowlightTypography.cardTitle(context)),
          _caption('云端模式 · ${_draft.habits.length} 个习惯 · ${_draft.windowDays} 天'),
        ]),
        actions: [
          FxButton(label: '刷新', size: FxButtonSize.sm, variant: FxButtonVariant.ghost,
            onPressed: _busy ? null : _refresh),
        ]),
      _gap(),
      _statusGroup([
        FxChip(label: _targetId == null ? '未绑定' : _targetBusy ? '执行中 / 待核对' :
          _target['auto_enabled'] == true ? '自动同步开启' : '自动同步关闭'),
        if (_dirty) const FxChip(label: '未保存草稿'),
        if (_writeUncertain) const FxChip(label: '结果未确认', variant: FxChipVariant.destructive),
      ]),
    ],
  ));

  Widget _draftFooter() => Padding(
    padding: const EdgeInsets.only(top: SlowlightSpacing.md),
    child: _card(FxDialogActions(actions: [
      FxButton(label: '放弃草稿', variant: FxButtonVariant.outline, onPressed: _busy ? null : () async {
        if (!await _discardIfDirty() || !mounted || _blocked) return;
        final latest = _targets.where((t) => t['id'] == _targetId).toList();
        setState(() { _selectTarget(latest.isEmpty ? {} : latest.single); _tab = 0; _error = null; });
        if (_targetId != null) await _perform(_loadRecords);
      }),
      FxButton(label: '保存配置', onPressed: _busy || !_inspected || _writeUncertain ||
          (_tab == 1 && _draft.validate(_fields) != null) ? null : _save),
    ])),
  );

  Widget _tabBody() {
    switch (_tab) {
      case 1: return _fieldsView();
      case 2: return _habitsView();
      case 3: return _previewView();
      case 4: return _recordsView();
      default: return _overview();
    }
  }

  Widget _overview() => ListView(padding: EdgeInsets.zero, children: [
    const FxSectionHeader(title: '目标表'),
    _card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (_targets.isNotEmpty) ...[
        FxSelect<int>(
          value: _targetId ?? 0, enabled: !_busy && (!_writeUncertain || _targetId == null),
          options: [
            for (final t in _targets)
              FxSelectOption(value: t['id'] as int,
                  label: '每日 TODO · ${todoText(t['table_id'])}'),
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
      _actions([
        if (_targetId != null) FxButton(label: '查看同步记录', variant: FxButtonVariant.outline,
            onPressed: _busy ? null : () => _changeTab(4)),
        FxButton(label: '读取数据表', onPressed: _busy || (_writeUncertain && _targetId != null) ? null : () => _inspect()),
      ]),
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
    ])),
    _gap(),
    const FxSectionHeader(title: '维护策略'),
    _card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      FxInput(label: '滚动窗口（含当天，1–90 天）', controller: _days,
        enabled: !_busy && _inspected,
        keyboardType: TextInputType.number,
        onChanged: (value) => _edit(() => _draft.windowDays = int.tryParse(value) ?? 0)),
      _gap(),
      FxCheckbox(value: _draft.exclusive, enabled: !_busy && _inspected,
        label: '已确认同一批行由 Slowlight 唯一执行',
        onChanged: (value) => _edit(() => _draft.exclusive = value)),
      _caption('原飞书工作流可以继续运行，但不要与 Slowlight 重复创建或改写同一批行。'),
      _gap(),
      FxSwitch(value: _target['auto_enabled'] == true, label: '自动同步',
        description: '云端每 5 分钟核对；首次手动完整成功后可开启。',
        onChanged: _busy || _dirty || _targetId == null ||
            (_target['auto_enabled'] != true && (_writeUncertain ||
              (_target['manual_verified'] != true || _targetBusy)))
            ? null : _auto),
      _gap(),
      _caption('最近结果：${_resultName(todoText(_target['last_result']))}'),
      if (_targetBusy) ...[
        _gap(),
        FxButton(label: '恢复遗留执行锁', variant: FxButtonVariant.outline,
          onPressed: _busy || _dirty ? null : _recover),
      ],
    ])),
    _gap(),
    const FxSectionHeader(title: '手动同步'),
    _card(_actions([
      FxButton(label: '历史补录', variant: FxButtonVariant.outline,
        onPressed: _ready && !_busy ? () {
          setState(() { _history = true; _invalidate(); _tab = 3; });
        } : null),
      FxButton(label: '预览变更', onPressed: _ready && !_busy ? () {
        setState(() { _history = false; _invalidate(); }); return _preview();
      } : null),
    ])),
  ]);

  Widget _fieldsView() {
    if (!_inspected) return ListView(children: [
      _card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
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
      _card(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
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
      _card(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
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
      FxCard(expanded: true, padding: EdgeInsets.zero, child: FxExpansionTile(
        key: const ValueKey('daily-todo-mapping-advanced'),
        title: const Text('高级设置'),
        subtitle: const Text('字段 ID、JSON 和模板管理'),
        children: [
          _caption('按 ID 保存；名称仅供展示。通用模板按名称建议，专属模板不回退。'),
          _gap(),
          for (final entry in DailyTodoDraft.roles.entries)
            _caption('${entry.value}：${(_draft.fields[entry.key] ?? '').isEmpty ? '未映射' : _draft.fields[entry.key]}'),
          for (final entry in DailyTodoDraft.states.entries)
            _caption('${entry.value}：${(_draft.statuses[entry.key] ?? '').isEmpty ? '未映射' : _draft.statuses[entry.key]}'),
          _gap(),
          _actions([
            FxButton(label: '导入 / 编辑 JSON', variant: FxButtonVariant.outline,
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
        placeholder: '选择实际字段', enabled: !_busy,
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
        placeholder: '选择状态选项', enabled: !_busy && options.isNotEmpty,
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
    if (!_inspected) return _fieldsView();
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
          const FxSectionHeader(title: '习惯映射'),
          _caption('逐项启用；首次按日期和标题找原行，以后按记录 ID 更新。'),
          _gap(),
          if (habits.isEmpty) const Text('当前云端没有可选习惯。'),
        ]);
        final habit = habits[index - 1];
        final id = habit['id'] as int;
        final selected = _draft.habits[id];
        return Padding(padding: const EdgeInsets.only(bottom: SlowlightSpacing.md),
          child: _card(Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              ConstrainedBox(constraints: BoxConstraints(
                minHeight: SlowlightPlatformDensity.usesMobileTouchTargets
                    ? SlowlightControlSize.minTouchTarget : SlowlightControlSize.buttonSm),
                child: FxCheckbox(value: selected != null,
                  label: todoText(habit['name']), enabled: !_busy,
                  onChanged: (value) => _edit(() {
                    if (value) _draft.habits[id] = {'HabitID': id, 'Title': '', 'Category': ''};
                    else _draft.habits.remove(id);
                  }))),
              if (selected != null) _caption(todoText(selected['Title']).isEmpty
                  ? '标题跟随习惯名称' : todoText(selected['Title'])),
              if (habit['deleted'] == true) _caption('删除后保留历史绑定，请核对未来取消预览。'),
            ])),
            if (selected != null && habit['deleted'] != true)
              FxButton(label: '编辑', size: FxButtonSize.sm, variant: FxButtonVariant.outline,
                  onPressed: _busy ? null : () => _editHabit(id)),
          ])),
        );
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
    return id;
  }

  Widget _previewView() {
    final filtered = _filter == 'all' ? _items :
        _items.where((item) => _op(item)['Action'] == _filter).toList();
    final conflicts = _items.where((item) => _op(item)['Action'] == 'conflict').length;
    return ListView.builder(
      padding: EdgeInsets.zero, itemCount: filtered.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const FxSectionHeader(title: '差异预览'),
          _card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            FxSegmented(labels: const ['滚动维护', '历史补录'],
                selectedIndex: _history ? 1 : 0,
                onChanged: (i) {
                  if (_busy) return;
                  setState(() { _history = i == 1; _invalidate(); });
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
            _actions([
              FxButton(label: '生成预览', variant: _digest == null ? FxButtonVariant.primary : FxButtonVariant.outline, onPressed: _ready && !_busy
                  ? () => _preview(preserveRetry: _retryIds.isNotEmpty) : null),
              FxButton(label: '确认执行', variant: _digest == null ? FxButtonVariant.outline : FxButtonVariant.primary, onPressed: _ready && !_busy && _digest != null &&
                  conflicts == 0 && _draft.exclusive ? _execute : null),
            ]),
            if (!_ready) _caption('请先保存配置，开启至少一个习惯并核对执行状态。'),
            if (!_draft.exclusive) _caption('确认唯一执行端后才能写入。'),
            if (_digest != null) ...[
              _gap(),
              _statusGroup([
                for (final action in ['create','bind','update','cancel','conflict','unchanged','skip'])
                  FxChip(label: '${_actionName(action)} ${_items.where((i) => _op(i)['Action'] == action).length}'),
              ]),
              _gap(),
              FxSelect<String>(value: _filter, enabled: !_busy,
                options: [
                  const FxSelectOption(value: 'all', label: '全部'),
                  for (final action in ['create','bind','update','cancel','conflict','unchanged','skip'])
                    FxSelectOption(value: action, label: _actionName(action)),
                ],
                onChanged: (value) => setState(() => _filter = value ?? 'all')),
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
          child: _card(FxExpansionTile(
            key: ValueKey('${todoMap(op['Key'])['HabitID']}:${todoMap(op['Key'])['Occurrence']}'),
            title: Text('${todoText(item['Date'])} · ${todoText(item['Title'])}'),
            subtitle: Text('${_actionName(action)} · ${todoText(op['RecordID']).isEmpty ? '尚未绑定' : op['RecordID']}'),
            dense: true,
            children: [
              if (todoText(op['Reason']).isNotEmpty) Text(todoText(op['Reason'])),
              for (final change in changes.entries) Padding(
                padding: const EdgeInsets.only(bottom: SlowlightSpacing.xs),
                child: Text('${_fieldName(change.key)}：${todoMap(change.value)['Before'] ?? '空'} → ${todoMap(change.value)['After'] ?? '空'}')),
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
        _card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_unresolved == null ? '未确认数量未知' : '待核对 $_unresolved 行'),
          _gap(),
          if (_recordError != null) Text(_recordError!, style: TextStyle(
            color: Theme.of(context).colorScheme.error)),
          _actions([
            FxButton(label: '刷新记录', variant: FxButtonVariant.outline,
              onPressed: _busy || _targetId == null ? null : _refresh),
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
        child: _card(FxExpansionTile(
          key: ValueKey(record['id']),
          title: Text('${record['date']} · ${todoText(item['Title']).isEmpty ? '习惯 #${todoMap(op['Key'])['HabitID']}' : item['Title']}'),
          subtitle: Text('${_actionName(todoText(op['Action']))} · ${_resultName(state)}'),
          dense: true,
          children: [
            _caption('原行：${todoText(record['record_id']).isEmpty ? '未知' : record['record_id']}'),
            _caption('执行时间：${todoText(record['created_at'])}'),
            for (final entry in todoMap(op['Changes']).entries)
              Text('${_fieldName(entry.key)}：${todoMap(entry.value)['Before'] ?? '空'} → ${todoMap(entry.value)['After'] ?? '空'}'),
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
