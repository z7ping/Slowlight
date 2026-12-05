/// Read-only projection of an existing local reminder session, not a new log.
class ActualRest {
  final int id;
  final DateTime startedAt;
  final DateTime endedAt;
  final int seconds;

  const ActualRest({
    required this.id, required this.startedAt,
    required this.endedAt, required this.seconds,
  });

  static ActualRest? fromLocalRow(Map<String, Object?> row) {
    final id = row['id'];
    final seconds = row['duration_seconds'];
    final start = DateTime.tryParse((row['rest_started_utc'] ?? row['started_at'])?.toString() ?? '')?.toLocal();
    final end = DateTime.tryParse((row['rest_ended_utc'] ?? row['ended_at'])?.toString() ?? '')?.toLocal();
    if (id is! int || id <= 0 || seconds is! int || seconds <= 0 ||
        start == null || end == null || end.isBefore(start) ||
        end.difference(start).inSeconds != seconds) return null;
    return ActualRest(id: id, startedAt: start, endedAt: end, seconds: seconds);
  }

  static String formatDuration(int seconds) {
    final minutes = seconds ~/ 60;
    final remainder = seconds % 60;
    return [
      if (minutes > 0) '$minutes 分钟',
      if (remainder > 0 || minutes == 0) '$remainder 秒',
    ].join(' ');
  }

  String get durationLabel => formatDuration(seconds);
}

typedef ActualRestResult = ({List<ActualRest> rows, bool complete});
