/// Six confirmed association counts; new-domain counts include tombstones.
typedef TagDeletionImpact = ({
  int tasks, int habits, int sessions, int reflections, int outputs, int summaries,
});

TagDeletionImpact? parseTagDeletionImpact(Object? raw) {
  if (raw is! Map) return null;
  int? count(String key) {
    final value = raw[key];
    return value is num && value >= 0 && value % 1 == 0 ? value.toInt() : null;
  }
  final tasks = count('tasks');
  final habits = count('habits');
  final sessions = count('sessions');
  final reflections = count('reflections');
  final outputs = count('outputs');
  final summaries = count('summaries');
  if (tasks == null || habits == null || sessions == null ||
      reflections == null || outputs == null || summaries == null) return null;
  return (tasks: tasks, habits: habits, sessions: sessions,
      reflections: reflections, outputs: outputs, summaries: summaries);
}

Map<String, String> tagDeletionQuery(TagDeletionImpact impact) => {
  'expected_tasks': impact.tasks.toString(),
  'expected_habits': impact.habits.toString(),
  'expected_sessions': impact.sessions.toString(),
  'expected_reflections': impact.reflections.toString(),
  'expected_outputs': impact.outputs.toString(),
  'expected_summaries': impact.summaries.toString(),
};

class TagDeletionUndo {
  TagDeletionUndo(this._restore);
  final Future<void> Function() _restore;
  bool _used = false;
  bool _busy = false;

  Future<void> restore() async {
    if (_used || _busy) throw StateError('这次撤销已执行或正在核对');
    _busy = true;
    try {
      await _restore();
      _used = true;
    } finally {
      _busy = false;
    }
  }
}
