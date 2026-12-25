class SeasonFocus {
  final int id;
  final String seasonKey;
  final String title;
  final String why;
  final String status; // active / completed / dropped
  final String dropReason;
  final int sortOrder;
  final DateTime createdAt;
  final DateTime updatedAt;

  const SeasonFocus({
    required this.id,
    required this.seasonKey,
    required this.title,
    this.why = '',
    this.status = 'active',
    this.dropReason = '',
    this.sortOrder = 0,
    required this.createdAt,
    required this.updatedAt,
  });

  bool get isActive => status == 'active';
  bool get isDropped => status == 'dropped';
  bool get isCompleted => status == 'completed';

  static String currentSeasonKey([DateTime? now]) {
    final dt = now ?? DateTime.now();
    final quarter = ((dt.month - 1) ~/ 3) + 1;
    return '${dt.year}-Q$quarter';
  }

  factory SeasonFocus.fromJson(Map<String, dynamic> json) => SeasonFocus(
        id: (json['id'] as num?)?.toInt() ?? 0,
        seasonKey: json['season_key'] as String? ?? currentSeasonKey(),
        title: json['title'] as String? ?? '',
        why: json['why'] as String? ?? '',
        status: json['status'] as String? ?? 'active',
        dropReason: json['drop_reason'] as String? ?? '',
        sortOrder: (json['sort_order'] as num?)?.toInt() ?? 0,
        createdAt: DateTime.tryParse(json['created_at']?.toString() ?? '')
                ?.toLocal() ??
            DateTime.now(),
        updatedAt: DateTime.tryParse(json['updated_at']?.toString() ?? '')
                ?.toLocal() ??
            DateTime.now(),
      );
}

class TrialItem {
  final int id;
  final int? focusId;
  final String title;
  final String hypothesis;
  final String reality;
  final String status; // active / completed / dropped
  final String dropReason;
  final DateTime startedAt;
  final DateTime? endedAt;
  final DateTime createdAt;
  final DateTime updatedAt;

  const TrialItem({
    required this.id,
    this.focusId,
    required this.title,
    this.hypothesis = '',
    this.reality = '',
    this.status = 'active',
    this.dropReason = '',
    required this.startedAt,
    this.endedAt,
    required this.createdAt,
    required this.updatedAt,
  });

  bool get isActive => status == 'active';
  bool get isDropped => status == 'dropped';
  bool get isCompleted => status == 'completed';

  factory TrialItem.fromJson(Map<String, dynamic> json) => TrialItem(
        id: (json['id'] as num?)?.toInt() ?? 0,
        focusId: (json['focus_id'] as num?)?.toInt(),
        title: json['title'] as String? ?? '',
        hypothesis: json['hypothesis'] as String? ?? '',
        reality: json['reality'] as String? ?? '',
        status: json['status'] as String? ?? 'active',
        dropReason: json['drop_reason'] as String? ?? '',
        startedAt: DateTime.tryParse(json['started_at']?.toString() ?? '')
                ?.toLocal() ??
            DateTime.now(),
        endedAt: DateTime.tryParse(json['ended_at']?.toString() ?? '')
            ?.toLocal(),
        createdAt: DateTime.tryParse(json['created_at']?.toString() ?? '')
                ?.toLocal() ??
            DateTime.now(),
        updatedAt: DateTime.tryParse(json['updated_at']?.toString() ?? '')
                ?.toLocal() ??
            DateTime.now(),
      );
}
