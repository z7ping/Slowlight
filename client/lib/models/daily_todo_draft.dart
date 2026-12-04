// UI draft for the daily TODO workspace. Server field IDs remain authoritative;
// reusable templates suggest names or exact IDs; both are checked against live fields.
Map<String, dynamic> todoMap(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};

List<Map<String, dynamic>> todoList(Object? value) => value is List
    ? value.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
    : <Map<String, dynamic>>[];

String todoText(Object? value) => value?.toString() ?? '';

enum DailyTodoMappingState {
  mapped('已映射'),
  optionalUnmapped('可选未映射'),
  requiredUnmapped('必填未映射'),
  stale('已失效'),
  incompatible('类型不符'),
  duplicate('重复映射'),
  unavailable('请先确认状态字段');

  const DailyTodoMappingState(this.label);
  final String label;
  bool get blocking => this != DailyTodoMappingState.mapped &&
      this != DailyTodoMappingState.optionalUnmapped;
}

class DailyTodoDraft {
  static const roles = <String, String>{
    'date': '排期日期', 'title': '排期标题', 'time': '开始时间',
    'duration': '计划时长', 'category': '分类', 'status': '完成状态',
  };
  static const fieldTypes = <String, int>{
    'date': 5, 'title': 1, 'time': 1, 'duration': 2, 'category': 1, 'status': 3,
  };
  static const states = <String, String>{
    'pending': '未完成 / 撤销打卡', 'completed': '打卡完成',
    'cancelled': '排期取消',
  };

  final fields = <String, String>{};
  final statuses = <String, String>{};
  final habits = <int, Map<String, dynamic>>{};
  int windowDays = 14;
  bool exclusive = false;

  DailyTodoDraft();

  DailyTodoDraft.fromConfig(Map<String, dynamic> config) {
    final mapping = todoMap(config['Mapping']);
    fields.addAll({
      'title': todoText(mapping['TitleField']),
      'date': todoText(mapping['DateField']),
      'status': todoText(mapping['StatusField']),
      'time': todoText(config['TimeField']),
      'duration': todoText(config['DurationField']),
      'category': todoText(config['CategoryField']),
    });
    for (final entry in todoMap(mapping['StatusOptionIDs']).entries) {
      statuses[entry.key] = todoText(entry.value);
    }
    for (final item in todoList(config['Habits'])) {
      final id = item['HabitID'];
      if (id is int) habits[id] = item;
    }
    final days = config['WindowDays'];
    if (days is int) windowDays = days;
    exclusive = config['ExclusiveConfirmed'] == true;
  }

  List<Map<String, dynamic>> optionsFor(
      List<Map<String, dynamic>> remoteFields, String role) =>
      remoteFields.where((f) => f['type'] == fieldTypes[role]).toList();

  List<Map<String, dynamic>> statusOptions(
      List<Map<String, dynamic>> remoteFields) {
    for (final field in remoteFields) {
      if (field['field_id'] == fields['status'] && field['type'] == 3) {
        return todoList(todoMap(field['property'])['options']);
      }
    }
    return [];
  }

  void applyTemplate(List<Map<String, dynamic>> remote,
      Map<String, dynamic> names, Map<String, dynamic> stateNames) {
    fields.clear();
    statuses.clear();
    for (final role in roles.keys) {
      final matches = optionsFor(remote, role)
          .where((f) => f['field_name'] == names[role]).toList();
      if (matches.length == 1) fields[role] = todoText(matches.single['field_id']);
    }
    final options = statusOptions(remote);
    for (final state in states.keys) {
      final matches = options.where((o) => o['name'] == stateNames[state]).toList();
      if (matches.length == 1) statuses[state] = todoText(matches.single['id']);
    }
  }

  // Exact-ID mappings are scoped to a target; never fall back to names.
  Map<String, dynamic> exportMapping(String app, String table) => {
    'schema_version': 1,
    'provider': 'feishu',
    'entity': 'habit_occurrence',
    'app_token': app,
    'table_id': table,
    'field_ids': (Map<String, String>.from(fields)..removeWhere((_, id) => id.isEmpty)),
    'status_option_ids': Map<String, String>.from(statuses),
  };

  String? importMapping(Map<String, dynamic> value, String app, String table,
      List<Map<String, dynamic>> remote) {
    if (value['schema_version'] != 1 || value['provider'] != 'feishu' ||
        value['entity'] != 'habit_occurrence' || app.isEmpty || table.isEmpty ||
        value['app_token'] != app || value['table_id'] != table) {
      return '映射版本、实体或目标表不匹配';
    }
    final nextFields = value['field_ids'], nextStatuses = value['status_option_ids'];
    if (nextFields is! Map || nextStatuses is! Map) return '缺少字段或状态 ID 映射';
    final candidate = DailyTodoDraft()..windowDays = windowDays;
    for (final entry in nextFields.entries) {
      if (!roles.containsKey(entry.key) || entry.value is! String) return '存在未知字段或非法 ID';
      candidate.fields[entry.key as String] = entry.value as String;
    }
    for (final entry in nextStatuses.entries) {
      if (!states.containsKey(entry.key) || entry.value is! String) return '存在未知状态或非法 ID';
      candidate.statuses[entry.key as String] = entry.value as String;
    }
    final error = candidate.validate(remote);
    if (error != null) return error;
    fields..clear()..addAll(candidate.fields);
    statuses..clear()..addAll(candidate.statuses);
    return null;
  }

  static bool isRequiredRole(String role) =>
      role == 'date' || role == 'title' || role == 'status';

  DailyTodoMappingState fieldMappingState(
      List<Map<String, dynamic>> remote, String role) {
    final id = fields[role] ?? '';
    if (id.isEmpty) {
      return isRequiredRole(role)
          ? DailyTodoMappingState.requiredUnmapped
          : DailyTodoMappingState.optionalUnmapped;
    }
    if (!remote.any((f) => f['field_id'] == id)) {
      return DailyTodoMappingState.stale;
    }
    if (!optionsFor(remote, role).any((f) => f['field_id'] == id)) {
      return DailyTodoMappingState.incompatible;
    }
    if (roles.keys.where((key) => fields[key] == id).length > 1) {
      return DailyTodoMappingState.duplicate;
    }
    return DailyTodoMappingState.mapped;
  }

  DailyTodoMappingState statusMappingState(
      List<Map<String, dynamic>> remote, String state) {
    if (fieldMappingState(remote, 'status').blocking) {
      return DailyTodoMappingState.unavailable;
    }
    final id = statuses[state] ?? '';
    if (id.isEmpty) return DailyTodoMappingState.requiredUnmapped;
    if (!statusOptions(remote).any((option) => option['id'] == id)) {
      return DailyTodoMappingState.stale;
    }
    if (states.keys.where((key) => statuses[key] == id).length > 1) {
      return DailyTodoMappingState.duplicate;
    }
    return DailyTodoMappingState.mapped;
  }

  String? validate(List<Map<String, dynamic>> remote) {
    if (windowDays < 1 || windowDays > 90) return '维护窗口应为 1–90 天';
    for (final role in roles.keys) {
      final state = fieldMappingState(remote, role);
      if (state.blocking) return '${roles[role]}：${state.label}';
    }
    for (final state in states.keys) {
      final result = statusMappingState(remote, state);
      if (result.blocking) return '${states[state]}：${result.label}';
    }
    return null;
  }

  Map<String, dynamic> toConfig() => {
    'Mapping': {
      'TitleField': fields['title'] ?? '',
      'DateField': fields['date'] ?? '',
      'StatusField': fields['status'] ?? '',
      'FieldTypes': {
        for (final role in roles.keys)
          if ((fields[role] ?? '').isNotEmpty) fields[role]!: fieldTypes[role]!,
      },
      'StatusOptionIDs': statuses,
    },
    'TimeField': fields['time'] ?? '',
    'DurationField': fields['duration'] ?? '',
    'CategoryField': fields['category'] ?? '',
    'WindowDays': windowDays,
    'ExclusiveConfirmed': exclusive,
    'Habits': habits.values.toList(),
  };
}
