import 'record_draft.dart';

class DailyKnowledgeDraft {
  const DailyKnowledgeDraft({required this.source, required this.externalId,
    required this.publishDay, required this.title, required this.category,
    required this.summary, required this.body, required this.minutes,
    this.sourceUrl = ''});

  final String source, externalId, publishDay, title, category, summary, body, sourceUrl;
  final int minutes;

  Map<String, Object?> toJson() => {
    'source': source, 'external_id': externalId, 'publish_day': publishDay,
    'title': title, 'category': category, 'summary': summary, 'body': body,
    'source_url': sourceUrl, 'minutes': minutes,
  };

  static DailyKnowledgeDraft parse(Object? raw, {bool allowState = false}) {
    if (raw is! Map) throw const FormatException('知识内容须为 JSON 对象');
    const fields = {'source','external_id','publish_day','title','category',
      'summary','body','source_url','minutes'};
    if (!allowState && raw.keys.any((key) => !fields.contains(key))) {
      throw const FormatException('知识内容包含不支持的字段');
    }
    String text(String key, int max, {bool optional = false}) {
      final value = raw[key] ?? (optional ? '' : null);
      if (value is! String || (!optional && value.trim().isEmpty) ||
          value.runes.length > max || !validRecordText(value, max * 4)) {
        throw const FormatException('知识内容字段无效');
      }
      return value;
    }
    final value = DailyKnowledgeDraft(
      source: text('source', 100), externalId: text('external_id', 200),
      publishDay: text('publish_day', 10), title: text('title', 200),
      category: text('category', 80), summary: text('summary', 600),
      body: text('body', 32000), sourceUrl: text('source_url', 2048, optional: true),
      minutes: raw['minutes'] is int ? raw['minutes'] as int : 0,
    );
    if (value.source != value.source.trim() ||
        value.externalId != value.externalId.trim() ||
        !validRecordDay(value.publishDay) || !validRecordUrl(value.sourceUrl) ||
        value.minutes < 1 || value.minutes > 30) {
      throw const FormatException('知识日期、身份、来源链接或阅读时长无效');
    }
    return value;
  }
}

class DailyKnowledgeItem {
  const DailyKnowledgeItem({required this.id, required this.draft,
    required this.saved, required this.read, required this.decision,
    required this.revision});
  final int id, revision;
  final DailyKnowledgeDraft draft;
  final bool saved, read;
  final String decision;

  static DailyKnowledgeItem parse(Object? raw) {
    if (raw is! Map || raw['id'] is! int || (raw['id'] as int) <= 0 ||
        raw['revision'] is! int || (raw['revision'] as int) <= 0 ||
        !const ['', 'skip', 'save'].contains(raw['decision'])) {
      throw const FormatException('知识状态无效');
    }
    bool flag(Object? v) {
      if (v == true || v == 1) return true;
      if (v == false || v == 0) return false;
      throw const FormatException('知识状态无效');
    }
    return DailyKnowledgeItem(id: raw['id'] as int,
      draft: DailyKnowledgeDraft.parse(raw, allowState: true),
      saved: flag(raw['saved']), read: flag(raw['read']),
      decision: raw['decision'] as String, revision: raw['revision'] as int);
  }
}

class DailyKnowledgeChange {
  DailyKnowledgeChange(this.prior, this.day, {bool? saved, bool? read, String? decision})
      : saved = saved ?? prior.saved, read = read ?? prior.read,
        decision = decision ?? prior.decision {
    if (!validRecordDay(day) || !const ['', 'skip', 'save'].contains(this.decision)) {
      throw const FormatException('知识操作无效');
    }
  }
  final DailyKnowledgeItem prior;
  final String day, decision;
  final bool saved, read;
  bool matches(DailyKnowledgeItem item) => item.id == prior.id &&
    item.saved == saved && item.read == read && item.decision == decision;
  bool get unchanged => matches(prior);
  Map<String, Object?> toJson() => {'day': day, 'expected_revision': prior.revision,
    'saved': saved, 'read': read, 'decision': decision};
  bool confirms(DailyKnowledgeItem item) => matches(item) &&
    item.revision == prior.revision + (unchanged ? 0 : 1);
}
