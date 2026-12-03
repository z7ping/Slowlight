// UI draft for the daily TODO workspace. Server field IDs remain authoritative;
// templates carry semantic names only and must be confirmed against live fields.
Map<String, dynamic> todoMap(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};

List<Map<String, dynamic>> todoList(Object? value) => value is List
    ? value.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
    : <Map<String, dynamic>>[];

String todoText(Object? value) => value?.toString() ?? '';

class DailyTodoDraft {
  static const roles = <String, String>{
    'date': '排期日期', 'title': '飞书标题', 'time': '开始时间',
    'duration': '计划时长', 'category': '分类', 'status': '完成状态',
  };
  static const fieldTypes = <String, int>{
    'date': 5, 'title': 1, 'time': 1, 'duration': 2, 'category': 1, 'status': 3,
  };
  static const states = <String, String>{
    'pending': '未完成 / 撤销打卡', 'completed': '打卡完成',
    'cancelled': '排期取消',
  };
  static const preset = <String, String>{
    'date': '日期', 'title': '标题', 'time': '开始时间',
    'duration': '时长', 'category': '分类', 'status': '状态',
  };
  static const presetStates = <String, String>{
    'pending': '待完成', 'completed': '已完成', 'cancelled': '已取消',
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

  String? validate(List<Map<String, dynamic>> remote) {
    if (windowDays < 1 || windowDays > 90) return '维护窗口应为 1–90 天';
    final used = <String>{};
    for (final role in roles.keys) {
      final id = fields[role] ?? '';
      if (id.isEmpty) {
        if (role == 'date' || role == 'title' || role == 'status') {
          return '请确认${roles[role]}字段';
        }
        continue;
      }
      if (!used.add(id) ||
          !optionsFor(remote, role).any((f) => f['field_id'] == id)) {
        return '${roles[role]}字段重复、失效或类型不符';
      }
    }
    final options = statusOptions(remote);
    final usedStates = <String>{};
    for (final state in states.keys) {
      final id = statuses[state];
      if (id == null || !usedStates.add(id) ||
          !options.any((o) => o['id'] == id)) {
        return '请确认互不重复的三个状态选项';
      }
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
