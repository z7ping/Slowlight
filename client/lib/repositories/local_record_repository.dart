import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../db/local_db.dart';
import '../models/record_draft.dart';
import '../models/classification_visuals.dart';

/// Local Data only. Cloud Cache writes must use its own synchronization
/// coordinator. No screen or public API uses this repository yet.
class LocalRecordRepository {
  LocalRecordRepository() : _open = (() => LocalDb().database);

  @visibleForTesting
  LocalRecordRepository.forTest(Database db) : _open = (() async => db);

  final Future<Database> Function() _open;

  String _table(RecordKind kind) => switch (kind) {
    RecordKind.output => 'output_records',
    RecordKind.summary => 'summary_records',
  };
  String _tagTable(RecordKind kind) => switch (kind) {
    RecordKind.output => 'output_record_tags',
    RecordKind.summary => 'summary_record_tags',
  };

  String _stamp() => DateTime.now().toUtc().toIso8601String();

  Never _conflict() => throw const RecordException(RecordFailure.conflict);
  Never _notFound() => throw const RecordException(RecordFailure.notFound);

  Future<Map<String, Object?>> _byId(
    DatabaseExecutor db, String table, int id,
  ) async {
    if (id <= 0) invalidRecord();
    final rows = await db.query(table, where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) _notFound();
    return rows.single;
  }

  Future<Map<String, Object?>> _read(
    DatabaseExecutor db, RecordKind kind, int id, {bool includeDeleted = false}
  ) async {
    final row = await _byId(db, _table(kind), id);
    if (!includeDeleted && row['deleted_at'] != null) _notFound();
    final tags = await db.rawQuery(
      'SELECT t.id FROM tags t JOIN ' + _tagTable(kind) +
      ' l ON l.tag_id = t.id WHERE l.record_id = ? ORDER BY t.id ASC', [id],
    );
    final visible = Map<String, Object?>.of(row)..remove('request_fingerprint');
    return {...visible, 'tag_ids': tags.map((t) => t['id'] as int).toList()};
  }

  Future<void> _checkType(DatabaseExecutor db, RecordKind kind, int id,
      {bool allowDisabled = false}) async {
    final row = await _byId(db, 'record_types', id);
    if (row['kind'] != kind.name ||
        (!allowDisabled && row['disabled_at'] != null)) {
      _notFound();
    }
  }

  Future<void> _checkTags(DatabaseExecutor db, List<int> ids) async {
    if (ids.isEmpty) return;
    final rows = await db.query('tags', columns: ['id'],
      where: 'id IN (' + List.filled(ids.length, '?').join(',') + ')',
      whereArgs: ids);
    if (rows.length != ids.length) invalidRecord();
  }

  Future<void> _replaceTags(DatabaseExecutor db, RecordKind kind, int id,
      List<int> ids) async {
    await _checkTags(db, ids);
    final table = _tagTable(kind);
    await db.delete(table, where: 'record_id = ?', whereArgs: [id]);
    for (final tagId in ids) {
      await db.insert(table, {'record_id': id, 'tag_id': tagId});
    }
  }

  bool _same(Map<String, Object?> row, Map<String, Object?> values,
      List<int> tags) {
    return values.entries.every((e) => row[e.key] == e.value) &&
        listEquals(row['tag_ids'] as List<int>, tags);
  }

  Future<List<Map<String, Object?>>> listTypes(RecordKind kind) async =>
      (await _open()).query('record_types', where: 'kind = ?',
          whereArgs: [kind.name], orderBy: 'sort_order ASC, id ASC');

  Future<List<Map<String, Object?>>> listSources() async =>
      (await _open()).query('record_sources', orderBy: 'id ASC');

  Future<Map<String, Object?>> saveType({
    required RecordKind kind, required String name,
    int id = 0, int expected = 0, String icon = '', String color = '',
    int sortOrder = 0, bool disabled = false,
  }) async {
    final normalizedColor = ClassificationVisuals.normalizeRecordColor(color);
    if (!ClassificationVisuals.acceptsRecordIcon(icon) ||
        normalizedColor == null || sortOrder < 0) invalidRecord();
    return _saveConfig('record_types', id, expected, validateRecordName(name),
      disabled, {'kind': kind.name, 'icon': icon, 'color': normalizedColor,
        'sort_order': sortOrder});
  }

  Future<Map<String, Object?>> saveSource({
    required String name, int id = 0, int expected = 0, bool disabled = false,
  }) => _saveConfig('record_sources', id, expected, validateRecordName(name),
      disabled, const {});

  Future<Map<String, Object?>> _saveConfig(String table, int id, int expected,
      String name, bool disabled, Map<String, Object?> extra) async {
    if (id < 0 || (id == 0 ? expected != 0 : expected < 1)) invalidRecord();
    final db = await _open();
    return db.transaction((txn) async {
      final current = id == 0 ? <String, Object?>{} : await _byId(txn, table, id);
      final kind = extra['kind'];
      if (id != 0) {
        if (kind != null && current['kind'] != kind) _notFound();
        if (current['revision'] != expected) _conflict();
      }
      final duplicates = await txn.query(table, columns: ['id'],
        where: 'name = ? AND id <> ?' + (kind != null ? ' AND kind = ?' : ''),
        whereArgs: [name, id, if (kind != null) kind], limit: 1);
      if (duplicates.isNotEmpty) _conflict();
      final now = _stamp();
      final values = <String, Object?>{
        ...extra, 'name': name,
        'disabled_at': disabled ? current['disabled_at'] ?? now : null,
      };
      if (id == 0) {
        final newId = await txn.insert(table, {...values, 'revision': 1,
          'created_at': now, 'updated_at': now});
        return _byId(txn, table, newId);
      }
      if (values.entries.every((e) => current[e.key] == e.value)) return current;
      final count = await txn.update(table,
        {...values, 'revision': expected + 1, 'updated_at': now},
        where: 'id = ? AND revision = ?', whereArgs: [id, expected]);
      if (count != 1) _conflict();
      return _byId(txn, table, id);
    });
  }

  Future<Map<String, Object?>> get(RecordKind kind, int id) async {
    final db = await _open();
    return db.transaction((txn) => _read(txn, kind, id));
  }

  Future<List<Map<String, Object?>>> list(RecordKind kind,
      {int beforeId = 0, int limit = 40}) async {
    if (beforeId < 0 || limit < 1 || limit > 100) invalidRecord();
    return (await _open()).query(_table(kind),
      columns: ['id','type_id','title','source_id','local_revision',
        'source_revision','created_at','updated_at'],
      where: 'deleted_at IS NULL' + (beforeId != 0 ? ' AND id < ?' : ''),
      whereArgs: [if (beforeId != 0) beforeId], orderBy: 'id DESC', limit: limit);
  }

  Future<Map<String, Object?>> readByRequest(RecordKind kind, String requestId) async {
    validateRecordRequestId(requestId);
    final db = await _open();
    return db.transaction((txn) async {
      final rows = await txn.query(_table(kind), columns: ['id'],
        where: 'client_request_id = ? AND source_id IS NULL',
        whereArgs: [requestId], limit: 1);
      if (rows.isEmpty) _notFound();
      return _read(txn, kind, rows.single['id'] as int, includeDeleted: true);
    });
  }

  Future<Map<String, Object?>> createManual(RecordKind kind, String requestId,
      RecordDraft draft) async {
    validateRecordRequestId(requestId);
    final tags = normalizeRecordTags(draft.tagIds);
    final now = DateTime.now();
    final values = draft.validatedValues(kind, now, checkOccurrenceTime: false);
    final fingerprint = recordRequestFingerprint(kind, values, tags);
    final db = await _open();
    return db.transaction((txn) async {
      final table = _table(kind);
      final existing = await txn.query(table, columns: ['id', 'request_fingerprint'],
        where: 'client_request_id = ?', whereArgs: [requestId], limit: 1);
      if (existing.isNotEmpty) {
        final row = await _read(txn, kind, existing.single['id'] as int,
            includeDeleted: true);
        if (row['deleted_at'] != null) {
          throw const RecordException(RecordFailure.deleted);
        }
        if (row['source_id'] != null) _conflict();
        final priorFingerprint = existing.single['request_fingerprint'];
        if (priorFingerprint != null) {
          if (priorFingerprint != fingerprint) _conflict();
        } else if (row['local_revision'] != 1 || !_same(row, values, tags)) {
          _conflict();
        }
        return row;
      }
      draft.validatedValues(kind, now);
      await _checkType(txn, kind, draft.typeId);
      await _checkTags(txn, tags);
      final stamp = _stamp();
      final id = await txn.insert(table, {
        ...values, 'client_request_id': requestId, 'local_revision': 1,
        'request_fingerprint': fingerprint,
        'source_revision': 0, 'created_at': stamp, 'updated_at': stamp,
        if (kind == RecordKind.summary) 'recorded_at': stamp,
      });
      await _replaceTags(txn, kind, id, tags);
      return _read(txn, kind, id);
    });
  }

  // The external key remains authoritative for both live and deleted records.
  void _validateExternalId(int sourceId, String externalId) {
    if (sourceId <= 0 || externalId.isEmpty ||
        trimRecordWhitespace(externalId) != externalId ||
        !validRecordText(externalId, 200)) {
      invalidRecord();
    }
  }

  Future<Map<String, Object?>?> _externalKey(DatabaseExecutor db,
      int sourceId, String externalId) async {
    final keys = await db.query('record_external_keys',
        where: 'source_id = ? AND external_id = ?',
        whereArgs: [sourceId, externalId], limit: 1);
    return keys.isEmpty ? null : keys.single;
  }

  Future<({RecordKind kind, Map<String, Object?> record})>
      _externalRow(DatabaseExecutor db, Map<String, Object?> key) async {
    final kind = switch (key['kind']) {
      'output' => RecordKind.output,
      'summary' => RecordKind.summary,
      _ => _conflict(),
    };
    final id = key['record_id'];
    if (id is! int || id <= 0) _conflict();
    final rows = await db.query(_table(kind), columns: ['id'],
        where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) _conflict();
    final row = await _read(db, kind, id, includeDeleted: true);
    if (row['source_id'] != key['source_id'] ||
        row['external_id'] != key['external_id'] ||
        (row['source_revision'] as int) < 1 ||
        (row['local_revision'] as int) < 1 ||
        (row['deleted_at'] != null) != (key['deleted_at'] != null)) {
      _conflict();
    }
    return (kind: kind, record: row);
  }

  /// Lookup never mutates the record. Deleted keys are returned explicitly.
  Future<({String status, RecordKind kind, Map<String, Object?> record})>
      readExternal(int sourceId, String externalId) async {
    _validateExternalId(sourceId, externalId);
    final db = await _open();
    return db.transaction((txn) async {
      await _byId(txn, 'record_sources', sourceId);
      final key = await _externalKey(txn, sourceId, externalId);
      if (key == null) _notFound();
      final result = await _externalRow(txn, key);
      return (status: result.record['deleted_at'] == null ? 'found' : 'deleted',
          kind: result.kind, record: result.record);
    });
  }

  bool _sameExternal(Map<String, Object?> row, Map<String, Object?> values) {
    return values.entries.every((entry) {
      if (entry.key == 'local_note') return true;
      if (entry.key == 'occurred_at') {
        final current = row[entry.key] as String?;
        final incoming = entry.value as String?;
        if (current == null || incoming == null) return current == incoming;
        final a = DateTime.tryParse(current);
        final b = DateTime.tryParse(incoming);
        return a != null && b != null && a.isAtSameMomentAs(b);
      }
      return row[entry.key] == entry.value;
    });
  }

  /// Local Data only: shared by explicit file import and any future local
  /// ingestion entry point. Source updates never replace local supplements.
  Future<({String status, Map<String, Object?> record})> upsertExternal(
      int sourceId, String externalId, RecordKind kind, RecordDraft draft,
      {int? expectedSourceRevision,
      List<({String kind, int id})> initialLinks = const []}) async {
    _validateExternalId(sourceId, externalId);
    if ((expectedSourceRevision != null && expectedSourceRevision < 0) ||
        initialLinks.length > _maxLinks) invalidRecord();
    final links = initialLinks.toSet();
    for (final link in links) {
      _target(link.kind);
      if (link.id <= 0) invalidRecord();
    }
    final tags = normalizeRecordTags(draft.tagIds);
    final now = DateTime.now();
    final values = draft.validatedValues(kind, now, checkOccurrenceTime: false);
    final db = await _open();
    return db.transaction((txn) async {
      final source = await _byId(txn, 'record_sources', sourceId);
      final key = await _externalKey(txn, sourceId, externalId);
      final table = _table(kind);
      if (key != null) {
        final existing = await _externalRow(txn, key);
        if (existing.kind != kind) _conflict();
        final row = existing.record;
        if (row['deleted_at'] != null) {
          throw const RecordException(RecordFailure.deleted);
        }
        if (_sameExternal(row, values)) {
          return (status: 'unchanged', record: row);
        }
        if (source['disabled_at'] != null) {
          throw const RecordException(RecordFailure.sourceDisabled);
        }
        final revision = row['source_revision'] as int;
        if (expectedSourceRevision != revision) _conflict();
        draft.validatedValues(kind, now);
        await _checkType(txn, kind, draft.typeId,
            allowDisabled: row['type_id'] == draft.typeId);
        final stamp = _stamp();
        final id = row['id'] as int;
        final sourceValues = Map<String, Object?>.of(values)..remove('local_note');
        final count = await txn.update(table, {
          ...sourceValues, 'source_revision': revision + 1, 'updated_at': stamp,
        }, where: 'id = ? AND source_id = ? AND external_id = ? '
            'AND source_revision = ? AND deleted_at IS NULL',
            whereArgs: [id, sourceId, externalId, revision]);
        if (count != 1) _conflict();
        final changedKey = await txn.update('record_external_keys',
            {'updated_at': stamp},
            where: 'source_id = ? AND external_id = ? AND kind = ? '
                'AND record_id = ? AND deleted_at IS NULL',
            whereArgs: [sourceId, externalId, kind.name, id]);
        if (changedKey != 1) _conflict();
        return (status: 'updated', record: await _read(txn, kind, id));
      }
      for (final table in ['output_records', 'summary_records']) {
        final orphan = await txn.query(table, columns: ['id'],
            where: 'source_id = ? AND external_id = ?',
            whereArgs: [sourceId, externalId], limit: 1);
        if (orphan.isNotEmpty) _conflict();
      }
      if (source['disabled_at'] != null) {
        throw const RecordException(RecordFailure.sourceDisabled);
      }
      if (expectedSourceRevision != null && expectedSourceRevision != 0) {
        _conflict();
      }
      draft.validatedValues(kind, now);
      await _checkType(txn, kind, draft.typeId);
      await _checkTags(txn, tags);
      for (final link in links) {
        if (!await _targetAvailable(txn, link.kind, link.id)) _notFound();
      }
      final stamp = _stamp();
      final id = await txn.insert(table, {
        ...values, 'source_id': sourceId, 'external_id': externalId,
        'source_revision': 1, 'local_revision': 1,
        'created_at': stamp, 'updated_at': stamp,
        if (kind == RecordKind.summary) 'recorded_at': stamp,
      });
      await txn.insert('record_external_keys', {
        'source_id': sourceId, 'external_id': externalId, 'kind': kind.name,
        'record_id': id, 'created_at': stamp, 'updated_at': stamp,
      });
      await _replaceTags(txn, kind, id, tags);
      for (final link in links) {
        await txn.insert('record_links', {
          'record_kind': kind.name, 'record_id': id, 'target_kind': link.kind,
          'target_id': link.id, 'created_at': stamp,
        });
      }
      return (status: 'created', record: await _read(txn, kind, id));
    });
  }

  Future<Map<String, Object?>> editManual(RecordKind kind, int id,
      int expected, RecordDraft draft) async {
    if (expected < 1) invalidRecord();
    final tags = normalizeRecordTags(draft.tagIds);
    final values = draft.validatedValues(kind, DateTime.now());
    final db = await _open();
    return db.transaction((txn) async {
      final row = await _read(txn, kind, id);
      if (row['source_id'] != null) {
        throw const RecordException(RecordFailure.sourceOwned);
      }
      if (row['local_revision'] != expected) _conflict();
      await _checkType(txn, kind, draft.typeId,
        allowDisabled: row['type_id'] == draft.typeId);
      if (_same(row, values, tags)) return row;
      await _replaceTags(txn, kind, id, tags);
      final count = await txn.update(_table(kind), {
        ...values, 'local_revision': expected + 1, 'updated_at': _stamp(),
      }, where: 'id = ? AND local_revision = ? AND source_id IS NULL AND deleted_at IS NULL',
        whereArgs: [id, expected]);
      if (count != 1) _conflict();
      return _read(txn, kind, id);
    });
  }

  Future<Map<String, Object?>> editSupplement(RecordKind kind, int id,
      int expected, {required String note, required List<int> tagIds}) async {
    if (expected < 1 || !validRecordText(note, 256 * 1024)) invalidRecord();
    final tags = normalizeRecordTags(tagIds);
    final db = await _open();
    return db.transaction((txn) async {
      final row = await _read(txn, kind, id);
      if (row['local_revision'] != expected) _conflict();
      await _replaceTags(txn, kind, id, tags);
      final count = await txn.update(_table(kind), {
        'local_note': note, 'local_revision': expected + 1,
        'updated_at': _stamp(),
      }, where: 'id = ? AND local_revision = ? AND deleted_at IS NULL',
        whereArgs: [id, expected]);
      if (count != 1) _conflict();
      return _read(txn, kind, id);
    });
  }

  // Explicit associations are local metadata, not actions on the target.
  static const _maxLinks = 64;

  (String, bool) _target(String kind) => switch (kind) {
    'task' => ('tasks', true),
    'habit' => ('habits', true),
    'session' => ('work_sessions', false),
    _ => invalidRecord(),
  };

  Future<bool> _targetAvailable(
      DatabaseExecutor db, String kind, int id) async {
    if (id <= 0) invalidRecord();
    final spec = _target(kind);
    final rows = await db.query(spec.$1, columns: ['id'],
        where: 'id = ?' + (spec.$2 ? ' AND deleted_at IS NULL' : ''),
        whereArgs: [id], limit: 1);
    return rows.isNotEmpty;
  }

  Future<List<Map<String, Object?>>> listLinks(RecordKind kind, int id) async {
    final db = await _open();
    return db.transaction((txn) async {
      await _read(txn, kind, id);
      final rows = await txn.query('record_links',
          where: 'record_kind = ? AND record_id = ?',
          whereArgs: [kind.name, id],
          orderBy: 'target_kind ASC, target_id ASC', limit: _maxLinks + 1);
      if (rows.length > _maxLinks) _conflict();
      return [
        for (final row in rows)
          {
            'kind': row['target_kind'],
            'id': row['target_id'],
            'available': await _targetAvailable(txn,
                row['target_kind'] as String, row['target_id'] as int),
          },
      ];
    });
  }

  Future<Map<String, Object?>> setLink(RecordKind kind, int id, int expected,
      String targetKind, int targetId, {required bool attached}) async {
    _target(targetKind);
    if (id <= 0 || targetId <= 0 || expected < 1) invalidRecord();
    final db = await _open();
    return db.transaction((txn) async {
      final row = await _read(txn, kind, id);
      if (row['local_revision'] != expected) _conflict();
      const owner = 'record_kind = ? AND record_id = ?';
      const match = owner + ' AND target_kind = ? AND target_id = ?';
      final args = [kind.name, id, targetKind, targetId];
      final existing = await txn.query('record_links',
          columns: ['target_id'], where: match, whereArgs: args, limit: 1);
      if (existing.isNotEmpty == attached) return row;
      final now = _stamp();
      if (attached) {
        final count = await txn.rawQuery(
            'SELECT COUNT(*) AS n FROM record_links WHERE ' + owner,
            [kind.name, id]);
        if ((count.single['n'] as int) >= _maxLinks) invalidRecord();
        if (!await _targetAvailable(txn, targetKind, targetId)) _notFound();
        await txn.insert('record_links', {
          'record_kind': kind.name, 'record_id': id,
          'target_kind': targetKind, 'target_id': targetId,
          'created_at': now,
        });
      } else {
        final count = await txn.delete('record_links',
            where: match, whereArgs: args);
        if (count != 1) _conflict();
      }
      final changed = await txn.update(_table(kind), {
        'local_revision': expected + 1, 'updated_at': now,
      }, where: 'id = ? AND local_revision = ? AND deleted_at IS NULL',
          whereArgs: [id, expected]);
      if (changed != 1) _conflict();
      return _read(txn, kind, id);
    });
  }

  Future<Map<String, Object?>> setDeleted(RecordKind kind, int id, {
      required int localRevision, required int sourceRevision,
      required bool deleted,
  }) async {
    if (localRevision < 1 || sourceRevision < 0) invalidRecord();
    final db = await _open();
    return db.transaction((txn) async {
      final row = await _read(txn, kind, id, includeDeleted: true);
      if (row['local_revision'] != localRevision ||
          row['source_revision'] != sourceRevision) _conflict();
      if ((row['deleted_at'] != null) == deleted) return row;
      if (!deleted) {
        await _checkType(txn, kind, row['type_id'] as int, allowDisabled: true);
        await _checkTags(txn, row['tag_ids'] as List<int>);
      }
      final now = _stamp();
      final source = row['source_id'] as int?;
      if (source != null) {
        await _byId(txn, 'record_sources', source);
        final externalId = row['external_id'] as String?;
        if (externalId == null) _conflict();
        final count = await txn.update('record_external_keys', {
          'deleted_at': deleted ? now : null, 'updated_at': now,
        }, where: 'source_id = ? AND external_id = ? AND kind = ? AND record_id = ? AND deleted_at IS ' +
          (deleted ? 'NULL' : 'NOT NULL'),
          whereArgs: [source, externalId, kind.name, id]);
        if (count != 1) _conflict();
      }
      final count = await txn.update(_table(kind), {
        'deleted_at': deleted ? now : null, 'updated_at': now,
        'local_revision': localRevision + 1,
        if (!deleted && source != null) 'source_revision': sourceRevision + 1,
      }, where: 'id = ? AND local_revision = ? AND source_revision = ?',
        whereArgs: [id, localRevision, sourceRevision]);
      if (count != 1) _conflict();
      return _read(txn, kind, id, includeDeleted: true);
    });
  }
}
