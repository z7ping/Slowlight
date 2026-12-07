import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../models/record_draft.dart';
import '../repositories/local_record_repository.dart';
import 'data_mode_manager.dart';
import 'data_change_events.dart';

const maxRecordImportBytes = 4 * 1024 * 1024;
const maxRecordImportItems = 100;

class LocalRecordImportItem {
  LocalRecordImportItem._(this.kind, this.externalId, this.draft,
      this.expectedSourceRevision, List<({String kind, int id})> links)
      : initialLinks = List.unmodifiable(links);
  final RecordKind kind;
  final String externalId;
  final RecordDraft draft;
  final int? expectedSourceRevision;
  final List<({String kind, int id})> initialLinks;

  static LocalRecordImportItem parse(Object? raw) {
    if (raw is! Map<String, dynamic>) invalidRecord();
    final kind = switch (raw['kind']) {
      'output' => RecordKind.output,
      'summary' => RecordKind.summary,
      _ => invalidRecord(),
    };
    final allowed = <String>{
      'kind', 'external_id', 'expected_source_revision', 'type_id', 'title',
      'source_url', 'local_note', 'tag_ids', 'initial_links',
      if (kind == RecordKind.output) ...[
        'occurred_date', 'occurred_at', 'description',
      ] else ...['period_start', 'period_end', 'content_markdown'],
    };
    if (raw.keys.any((key) => !allowed.contains(key))) invalidRecord();
    String string(String key, {bool required = false}) {
      if (!raw.containsKey(key) && !required) return '';
      final value = raw[key];
      if (value is! String) invalidRecord();
      return value;
    }
    final externalId = string('external_id', required: true);
    if (externalId.isEmpty || trimRecordWhitespace(externalId) != externalId ||
        !validRecordText(externalId, 200)) invalidRecord();
    final type = raw['type_id'];
    if (type is! int || type <= 0) invalidRecord();
    final revision = raw['expected_source_revision'];
    if (raw.containsKey('expected_source_revision') &&
        (revision is! int || revision < 0)) invalidRecord();
    final tags = raw.containsKey('tag_ids') ? raw['tag_ids'] : <int>[];
    if (tags is! List || tags.any((id) => id is! int)) invalidRecord();
    final normalizedTags = List<int>.unmodifiable(normalizeRecordTags(tags.cast<int>()));
    final links = raw.containsKey('initial_links') ? raw['initial_links'] : [];
    if (links is! List || links.length > 64) invalidRecord();
    final initial = <({String kind, int id})>[];
    for (final link in links) {
      if (link is! Map<String, dynamic> || link.length != 2 ||
          !const ['task', 'habit', 'session'].contains(link['kind']) ||
          link['id'] is! int || (link['id'] as int) <= 0) invalidRecord();
      initial.add((kind: link['kind'] as String, id: link['id'] as int));
    }
    DateTime? at;
    if (raw['occurred_at'] != null) {
      final value = string('occurred_at');
      final match = RegExp(
        r'^([0-9]{4}-[0-9]{2}-[0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})(?:\.[0-9]{1,9})?(Z|[+-][0-9]{2}:[0-9]{2})$',
      ).firstMatch(value);
      if (match == null || !validRecordDay(match.group(1)!) ||
          int.parse(match.group(2)!) > 23 || int.parse(match.group(3)!) > 59 ||
          int.parse(match.group(4)!) > 59) invalidRecord();
      final offset = match.group(5)!;
      if (offset != 'Z' && (int.parse(offset.substring(1, 3)) > 23 ||
          int.parse(offset.substring(4)) > 59)) invalidRecord();
      at = DateTime.tryParse(value);
      if (at == null) invalidRecord();
    }
    final draft = RecordDraft(
      typeId: type, title: string('title', required: true),
      sourceUrl: string('source_url'), localNote: string('local_note'),
      tagIds: normalizedTags, occurredAt: at,
      occurredDate: string('occurred_date', required: kind == RecordKind.output),
      description: string('description'),
      periodStart: string('period_start', required: kind == RecordKind.summary),
      periodEnd: string('period_end', required: kind == RecordKind.summary),
      contentMarkdown: string('content_markdown', required: kind == RecordKind.summary),
    );
    // The repository rechecks effective dates and IDs at each write. Do not
    // reject a legitimate replay solely because time/zone has changed.
    draft.validatedValues(kind, DateTime.now(), checkOccurrenceTime: false);
    return LocalRecordImportItem._(kind, externalId, draft, revision as int?, initial);
  }
}

class LocalRecordImportPlan {
  LocalRecordImportPlan._(this._owner, this.sourceId, this.sourceName,
      this.sourceRevision, List<LocalRecordImportItem> items)
      : items = List.unmodifiable(items);
  final Object _owner;
  final int sourceId;
  final String sourceName;
  final int sourceRevision;
  final List<LocalRecordImportItem> items;
}

class LocalRecordImportOutcome {
  const LocalRecordImportOutcome(this.index, this.externalId, this.status,
      {this.recordId, this.localRevision, this.sourceRevision, this.code});
  final int index;
  final String externalId;
  final String status;
  final int? recordId;
  final int? localRevision;
  final int? sourceRevision;
  final String? code;
}

/// A selected file's bytes are the input, so the service never opens an
/// arbitrary path or sends it to a remote server. The caller must show the
/// immutable plan and obtain explicit confirmation before execute.
class LocalRecordImportService {
  LocalRecordImportService()
      : _repo = LocalRecordRepository(),
        _isLocal = (() => DataModeManager().isLocal);

  @visibleForTesting
  LocalRecordImportService.forTest(this._repo, this._isLocal);

  final LocalRecordRepository _repo;
  final bool Function() _isLocal;
  final Object _owner = Object();
  bool _executing = false;

  Future<Map<String, Object?>> _source(int id) async {
    if (!_isLocal()) throw StateError('仅支持本地数据模式导入');
    if (id <= 0) invalidRecord();
    final sources = await _repo.listSources();
    final matched = sources.where((row) => row['id'] == id);
    if (matched.length != 1) throw const RecordException(RecordFailure.notFound);
    final source = matched.single;
    if (source['disabled_at'] != null) {
      throw const RecordException(RecordFailure.sourceDisabled);
    }
    return source;
  }

  Future<LocalRecordImportPlan> prepare(Uint8List bytes, {required int sourceId}) async {
    if (bytes.isEmpty || bytes.length > maxRecordImportBytes) invalidRecord();
    final raw = jsonDecode(utf8.decode(bytes, allowMalformed: false));
    if (raw is! Map<String, dynamic> || raw.length != 1 ||
        raw['items'] is! List) invalidRecord();
    final items = raw['items'] as List;
    if (items.isEmpty || items.length > maxRecordImportItems) invalidRecord();
    final parsed = items.map(LocalRecordImportItem.parse).toList();
    final source = await _source(sourceId);
    return LocalRecordImportPlan._(_owner, sourceId, source['name'] as String,
        source['revision'] as int, parsed);
  }

  /// Read-only lookup for uncertain receipts. A found row is not proof that
  /// this particular import succeeded; show its current identity/version.
  Future<({String status, RecordKind? kind, int? id, int? sourceRevision})>
      inspect(LocalRecordImportPlan plan, int index) async {
    if (!_isLocal() || !identical(plan._owner, _owner) || _executing ||
        index < 0 || index >= plan.items.length) {
      throw StateError('导入计划或数据模式已变化');
    }
    try {
      final result = await _repo.readExternal(plan.sourceId, plan.items[index].externalId);
      if (!_isLocal()) throw StateError('数据模式已变化');
      return (status: result.status, kind: result.kind,
        id: result.record['id'] as int,
        sourceRevision: result.record['source_revision'] as int);
    } on RecordException catch (e) {
      if (e.code != RecordFailure.notFound || !_isLocal()) rethrow;
      return (status: 'not_found', kind: null, id: null, sourceRevision: null);
    }
  }

  Future<List<LocalRecordImportOutcome>> execute(
      LocalRecordImportPlan plan, {required bool confirmed}) async {
    if (!confirmed || !identical(plan._owner, _owner) || _executing || !_isLocal()) {
      throw StateError('导入计划未确认或数据模式已变化');
    }
    _executing = true;
    final mode = DataModeManager();
    final generation = mode.generation;
    var changed = false;
    try {
      final source = await _source(plan.sourceId);
      if (source['revision'] != plan.sourceRevision) {
        throw StateError('来源配置已变化，请重新核对文件');
      }
      final outcomes = <LocalRecordImportOutcome>[];
      var stop = false;
      for (var i = 0; i < plan.items.length; i++) {
        final item = plan.items[i];
        if (stop || !_isLocal()) {
          stop = true;
          outcomes.add(LocalRecordImportOutcome(i, item.externalId, 'not_attempted'));
          continue;
        }
        try {
          final result = await _repo.upsertExternal(
            plan.sourceId, item.externalId, item.kind, item.draft,
            expectedSourceRevision: item.expectedSourceRevision,
            initialLinks: item.initialLinks,
          );
          if (result.status != 'unchanged') changed = true;
          final row = result.record;
          outcomes.add(LocalRecordImportOutcome(i, item.externalId, result.status,
              recordId: row['id'] as int,
              sourceRevision: row['source_revision'] as int,
              localRevision: row['local_revision'] as int));
        } on RecordException catch (error) {
          outcomes.add(LocalRecordImportOutcome(i, item.externalId, 'failed',
              code: error.code.name));
          if (error.code == RecordFailure.sourceDisabled) stop = true;
        } catch (_) {
          outcomes.add(LocalRecordImportOutcome(i, item.externalId, 'unknown',
              code: 'outcome_unknown'));
          stop = true;
        }
      }
      return List.unmodifiable(outcomes);
    } finally {
      _executing = false;
      if (changed && mode.isLocal && generation == mode.generation) {
        DataChangeEvents().publish(DataChangeDomain.records);
      }
    }
  }
}
