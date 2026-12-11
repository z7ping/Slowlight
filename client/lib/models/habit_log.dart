/// HabitLog.date 是用户日历日期，不是时间点；createdAt 才是 UTC instant。
class HabitLog {
  final int id;
  final int habitId;
  final String date;
  final String? occurrenceKey;
  final String period;
  final int durationMin;
  final int? countValue;
  final DateTime? occurredAt;
  final String note;
  final DateTime createdAt;
  /// False when legacy/corrupt data supplied no persisted created_at.
  final bool hasCreatedAt;

  const HabitLog({
    required this.id,
    required this.habitId,
    required this.date,
    this.occurrenceKey,
    required this.period,
    required this.durationMin,
    this.countValue,
    this.occurredAt,
    required this.note,
    required this.createdAt,
    this.hasCreatedAt = true,
  });

  /// An undo must identify the record created by this exact request, not a
  /// pre-existing record returned by an occurrence/day uniqueness check.
  /// The same client key also covers a successful idempotent replay.
  static int? undoLogId(Map<String, dynamic> receipt, {
    required int habitId, required String clientKey,
  }) {
    if (habitId == 0 || clientKey.trim().isEmpty) return null;
    final log = receipt['log'];
    if (log is! Map || log['habit_id'] != habitId ||
        log['client_key'] != clientKey) return null;
    final id = log['id'];
    return id is int && id != 0 ? id : null;
  }

  /// Missing or damaged items must never become a confirmed empty history.
  static List<HabitLog> parseHistory(Object? raw) {
    if (raw is! List) {
      throw const FormatException('习惯记录响应缺少 logs 数组');
    }
    final result = <HabitLog>[];
    for (final value in raw) {
      if (value is! Map) {
        throw const FormatException('习惯记录包含无效条目');
      }
      final row = Map<String, dynamic>.from(value);
      final id = row['id'];
      final habitId = row['habit_id'];
      final date = row['date'];
      if (id is! int || id == 0 || habitId is! int || habitId == 0 ||
          date is! String || !_isValidDay(date)) {
        throw const FormatException('习惯记录缺少有效身份或日期');
      }
      result.add(HabitLog.fromJson(row));
    }
    return result;
  }

  static bool _isValidDay(String value) {
    if (!RegExp(r'^[0-9]{4}-[0-9]{2}-[0-9]{2}$').hasMatch(value)) {
      return false;
    }
    final parsed = DateTime.tryParse(value);
    return parsed != null &&
        parsed.toIso8601String().substring(0, 10) == value;
  }

  /// Exact civil date required for both historical writes and reads.
  /// DateTime.parse may normalize February 30, so compare the round trip.
  static void validateDate(String? date) {
    if (date != null && !_isValidDay(date)) {
      throw const FormatException('打卡日期应为真实的 YYYY-MM-DD');
    }
  }

  /// All storage modes agree with the server's YYYY-MM month format.
  static void validateMonth(String? month) {
    if (month != null &&
        !RegExp(r'^[0-9]{4}-(0[1-9]|1[0-2])$').hasMatch(month)) {
      throw const FormatException('month 应为 YYYY-MM');
    }
  }

  factory HabitLog.fromJson(Map<String, dynamic> json) {
    return HabitLog(
      id: json['id'] as int? ?? 0,
      habitId: json['habit_id'] as int? ?? 0,
      date: json['date'] as String? ?? '',
      occurrenceKey: json['occurrence_key'] as String?,
      period: json['period'] as String? ?? '',
      durationMin: json['duration_min'] as int? ?? 0,
      countValue: json['count_value'] as int?,
      occurredAt: json['occurred_at'] == null || json['occurred_at'] == ''
          ? null : DateTime.parse(json['occurred_at'].toString()).toLocal(),
      note: json['note'] as String? ?? '',
      hasCreatedAt: json['created_at'] != null && json['created_at'] != '',
      createdAt: json['created_at'] == null || json['created_at'] == ''
          ? DateTime.now()
          : DateTime.parse(json['created_at'].toString()).toLocal(),
    );
  }
}
