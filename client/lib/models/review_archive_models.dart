/// 收藏金句模型（对应服务端 saved_quotes 与本地 SQLite saved_quotes 表）。
class SavedQuote {
  final int id;
  final String quoteText;
  final String sourceLabel;
  final String periodKey;
  final DateTime createdAt;

  const SavedQuote({
    required this.id,
    required this.quoteText,
    this.sourceLabel = '',
    this.periodKey = '',
    required this.createdAt,
  });

  factory SavedQuote.fromJson(Map<String, dynamic> json) => SavedQuote(
        id: (json['id'] as num?)?.toInt() ?? 0,
        quoteText: (json['quote_text'] as String?) ?? '',
        sourceLabel: (json['source_label'] as String?) ?? '',
        periodKey: (json['period_key'] as String?) ?? '',
        createdAt: DateTime.tryParse(json['created_at']?.toString() ?? '')
                ?.toLocal() ??
            DateTime.now(),
      );
}

/// 大事记节点模型（对应服务端 milestones 与本地 SQLite milestones 表）。
class MilestoneRecord {
  final int id;
  final String kind; // highlight / turning / low / dropped
  final String title;
  final String note;
  final String occurredOn; // YYYY-MM-DD
  final DateTime createdAt;
  final DateTime updatedAt;

  const MilestoneRecord({
    required this.id,
    required this.kind,
    required this.title,
    this.note = '',
    required this.occurredOn,
    required this.createdAt,
    required this.updatedAt,
  });

  factory MilestoneRecord.fromJson(Map<String, dynamic> json) =>
      MilestoneRecord(
        id: (json['id'] as num?)?.toInt() ?? 0,
        kind: (json['kind'] as String?) ?? 'highlight',
        title: (json['title'] as String?) ?? '',
        note: (json['note'] as String?) ?? '',
        occurredOn: (json['occurred_on'] as String?) ?? '',
        createdAt: DateTime.tryParse(json['created_at']?.toString() ?? '')
                ?.toLocal() ??
            DateTime.now(),
        updatedAt: DateTime.tryParse(json['updated_at']?.toString() ?? '')
                ?.toLocal() ??
            DateTime.now(),
      );
}
