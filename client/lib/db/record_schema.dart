import 'package:sqflite/sqflite.dart';

typedef RecordTagUndoEntry = ({String kind, int recordId, int revision});

/// Shared additive schema for Local Data and account-scoped Cloud Cache.
/// Both databases use local IDs for relationships; server IDs are nullable
/// mapping fields. Neither database seeds business types or data sources.
/// This migration does not enable CRUD or synchronization.
abstract final class RecordSchema {
  static const List<String> statements = [
    '''
      CREATE TABLE IF NOT EXISTS record_types (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        server_id INTEGER,
        sync_status TEXT NOT NULL DEFAULT 'synced',
        kind TEXT NOT NULL CHECK (kind IN ('output','summary')),
        name TEXT NOT NULL,
        icon TEXT NOT NULL DEFAULT '',
        color TEXT NOT NULL DEFAULT '',
        sort_order INTEGER NOT NULL DEFAULT 0,
        disabled_at TEXT,
        revision INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        UNIQUE(kind, name)
      )
    ''',
    '''
      CREATE TABLE IF NOT EXISTS record_sources (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        server_id INTEGER,
        sync_status TEXT NOT NULL DEFAULT 'synced',
        name TEXT NOT NULL UNIQUE,
        disabled_at TEXT,
        revision INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''',
    '''
      CREATE TABLE IF NOT EXISTS output_records (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        server_id INTEGER,
        sync_status TEXT NOT NULL DEFAULT 'synced',
        type_id INTEGER NOT NULL REFERENCES record_types(id),
        title TEXT NOT NULL,
        description TEXT NOT NULL DEFAULT '',
        occurred_at TEXT,
        occurred_date TEXT NOT NULL,
        source_id INTEGER REFERENCES record_sources(id),
        external_id TEXT,
        source_url TEXT NOT NULL DEFAULT '',
        local_note TEXT NOT NULL DEFAULT '',
        client_request_id TEXT UNIQUE,
        request_fingerprint TEXT,
        source_revision INTEGER NOT NULL DEFAULT 0,
        local_revision INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        deleted_at TEXT,
        CHECK ((source_id IS NULL AND external_id IS NULL) OR
          (source_id IS NOT NULL AND external_id IS NOT NULL AND length(external_id) > 0))
      )
    ''',
    '''
      CREATE TABLE IF NOT EXISTS summary_records (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        server_id INTEGER,
        sync_status TEXT NOT NULL DEFAULT 'synced',
        type_id INTEGER NOT NULL REFERENCES record_types(id),
        title TEXT NOT NULL,
        content_markdown TEXT NOT NULL,
        period_start TEXT NOT NULL,
        period_end TEXT NOT NULL,
        recorded_at TEXT NOT NULL,
        source_id INTEGER REFERENCES record_sources(id),
        external_id TEXT,
        source_url TEXT NOT NULL DEFAULT '',
        local_note TEXT NOT NULL DEFAULT '',
        client_request_id TEXT UNIQUE,
        request_fingerprint TEXT,
        source_revision INTEGER NOT NULL DEFAULT 0,
        local_revision INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        deleted_at TEXT,
        CHECK ((source_id IS NULL AND external_id IS NULL) OR
          (source_id IS NOT NULL AND external_id IS NOT NULL AND length(external_id) > 0)),
        CHECK (period_end >= period_start)
      )
    ''',
    '''
      CREATE TABLE IF NOT EXISTS record_external_keys (
        source_id INTEGER NOT NULL REFERENCES record_sources(id),
        external_id TEXT NOT NULL CHECK (length(external_id) > 0),
        kind TEXT NOT NULL CHECK (kind IN ('output','summary')),
        record_id INTEGER NOT NULL,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        deleted_at TEXT,
        PRIMARY KEY (source_id, external_id)
      )
    ''',
    '''
      CREATE TABLE IF NOT EXISTS output_record_tags (
        record_id INTEGER NOT NULL REFERENCES output_records(id),
        tag_id INTEGER NOT NULL REFERENCES tags(id),
        PRIMARY KEY (record_id, tag_id)
      )
    ''',
    '''
      CREATE TABLE IF NOT EXISTS summary_record_tags (
        record_id INTEGER NOT NULL REFERENCES summary_records(id),
        tag_id INTEGER NOT NULL REFERENCES tags(id),
        PRIMARY KEY (record_id, tag_id)
      )
    ''',
    '''
      CREATE TABLE IF NOT EXISTS record_links (
        record_kind TEXT NOT NULL CHECK (record_kind IN ('output','summary')),
        record_id INTEGER NOT NULL,
        target_kind TEXT NOT NULL CHECK (target_kind IN ('task','habit','session')),
        target_id INTEGER NOT NULL,
        created_at TEXT NOT NULL,
        PRIMARY KEY (record_kind, record_id, target_kind, target_id)
      )
    ''',
    '''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_record_types_server_id ON record_types(server_id) WHERE server_id IS NOT NULL
    ''',
    '''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_record_sources_server_id ON record_sources(server_id) WHERE server_id IS NOT NULL
    ''',
    '''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_output_records_server_id ON output_records(server_id) WHERE server_id IS NOT NULL
    ''',
    '''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_summary_records_server_id ON summary_records(server_id) WHERE server_id IS NOT NULL
    ''',
    '''
      CREATE INDEX IF NOT EXISTS idx_record_types_updated_at ON record_types(updated_at, id)
    ''',
    '''
      CREATE INDEX IF NOT EXISTS idx_record_sources_updated_at ON record_sources(updated_at, id)
    ''',
    '''
      CREATE INDEX IF NOT EXISTS idx_output_records_updated_at ON output_records(updated_at, id)
    ''',
    '''
      CREATE INDEX IF NOT EXISTS idx_summary_records_updated_at ON summary_records(updated_at, id)
    ''',
    '''
      CREATE INDEX IF NOT EXISTS idx_output_records_type_id ON output_records(type_id)
    ''',
    '''
      CREATE INDEX IF NOT EXISTS idx_output_records_source_id ON output_records(source_id)
    ''',
    '''
      CREATE INDEX IF NOT EXISTS idx_summary_records_type_id ON summary_records(type_id)
    ''',
    '''
      CREATE INDEX IF NOT EXISTS idx_summary_records_source_id ON summary_records(source_id)
    ''',
    '''
      CREATE INDEX IF NOT EXISTS idx_output_records_date ON output_records(occurred_date, id)
    ''',
    '''
      CREATE INDEX IF NOT EXISTS idx_output_records_instant ON output_records(occurred_at, id)
    ''',
    '''
      CREATE INDEX IF NOT EXISTS idx_summary_records_period ON summary_records(period_start, period_end, id)
    ''',
    '''
      CREATE INDEX IF NOT EXISTS idx_output_record_tags_tag_id ON output_record_tags(tag_id)
    ''',
    '''
      CREATE INDEX IF NOT EXISTS idx_summary_record_tags_tag_id ON summary_record_tags(tag_id)
    ''',
    '''
      CREATE INDEX IF NOT EXISTS idx_record_external_keys_record ON record_external_keys(kind, record_id)
    ''',
  ];

  static Future<void> ensureTables(DatabaseExecutor db) async {
    for (final statement in statements) {
      await db.execute(statement);
    }
    // CREATE IF NOT EXISTS does not change existing v23/v9 tables.
    // Leave old fingerprints NULL: their original request may be unknown.
    for (final table in const ['output_records', 'summary_records']) {
      final columns = await db.rawQuery('PRAGMA table_info(' + table + ')');
      if (!columns.any((column) => column['name'] == 'request_fingerprint')) {
        await db.execute('ALTER TABLE ' + table + ' ADD COLUMN request_fingerprint TEXT');
      }
    }
  }

  /// Fail closed until the existing deletion/undo contract includes both
  /// record kinds. Tombstones retain their tags for explicit restoration.
  static Future<void> guardTagDeletion(DatabaseExecutor db, int tagId) async {
    for (final table in const ['output_record_tags', 'summary_record_tags']) {
      final rows = await db.query(table, columns: ['record_id'],
          where: 'tag_id = ?', whereArgs: [tagId], limit: 1);
      if (rows.isNotEmpty) {
        throw StateError('标签已关联成果或总结，暂不可删除');
      }
    }
  }

  // The kind-to-table mapping is internal, never supplied as SQL by callers.
  static const _recordTagTables = {
    'output': ('output_records', 'output_record_tags'),
    'summary': ('summary_records', 'summary_record_tags'),
  };

  /// Capture original links and their local revisions, including tombstones.
  /// The caller must hold the same transaction used to delete the tag.
  static Future<List<RecordTagUndoEntry>> captureTagUndo(
      Transaction txn, int tagId) async {
    final result = <RecordTagUndoEntry>[];
    for (final entry in _recordTagTables.entries) {
      final (records, links) = entry.value;
      final rows = await txn.rawQuery(
        'SELECT r.id AS record_id, r.local_revision AS revision '
        'FROM $records r JOIN $links l ON l.record_id = r.id '
        'WHERE l.tag_id = ? ORDER BY r.id ASC', [tagId]);
      for (final row in rows) {
        result.add((kind: entry.key, recordId: row['record_id'] as int,
          revision: row['revision'] as int));
      }
    }
    return result;
  }

  /// A stale receipt rolls back the whole delete/undo transaction. Only
  /// local_revision and updated_at change; source fields and tombstones stay.
  static Future<void> applyTagUndo(Transaction txn, int tagId,
      List<RecordTagUndoEntry> entries, {required bool restore}) async {
    if (entries.isEmpty) return;
    final tag = await txn.query('tags', columns: ['id'],
        where: 'id = ?', whereArgs: [tagId], limit: 1);
    if (tag.length != 1) throw StateError('统一标签身份已变化');
    final now = DateTime.now().toUtc().toIso8601String();
    for (final entry in entries) {
      final tables = _recordTagTables[entry.kind];
      if (tables == null || entry.recordId <= 0 || entry.revision < 1) {
        throw StateError('标签撤销证据无效');
      }
      final (records, links) = tables;
      final expected = entry.revision + (restore ? 1 : 0);
      final changed = await txn.update(records, {
        'local_revision': expected + 1, 'updated_at': now,
      }, where: 'id = ? AND local_revision = ?',
         whereArgs: [entry.recordId, expected]);
      if (changed != 1) throw StateError('关联记录已变化，无法安全操作标签');
      if (restore) {
        await txn.insert(links, {'record_id': entry.recordId, 'tag_id': tagId});
      } else {
        final removed = await txn.delete(links,
            where: 'record_id = ? AND tag_id = ?',
            whereArgs: [entry.recordId, tagId]);
        if (removed != 1) throw StateError('标签关联已变化');
      }
    }
  }

  // Parent-first portable snapshot order; reset reverses this list.
  // Include metadata, external identity keys and all tombstones.
  static const migrationPrimaryTables = [
    'record_types', 'record_sources', 'output_records', 'summary_records',
  ];
  static const migrationTables = [
    ...migrationPrimaryTables,
    'record_external_keys', 'output_record_tags', 'summary_record_tags',
    'record_links',
  ];
  static const _migrationOrders = {
    'record_external_keys': 'source_id, external_id',
    'output_record_tags': 'record_id, tag_id',
    'summary_record_tags': 'record_id, tag_id',
    'record_links': 'record_kind, record_id, target_kind, target_id',
  };

  /// Capture all eight tables within the existing migration transaction.
  /// Exclude local cache/mapping fields from the portable source identity.
  static Future<Map<String, dynamic>?> migrationSnapshot(
      Transaction txn, Map<String, Set<int>> liveTargets) async {
    final domain = <String, dynamic>{'version': 1};
    var count = 0;
    for (final table in migrationTables) {
      final rows = await txn.query(table,
          orderBy: _migrationOrders[table] ?? 'id');
      domain[table] = rows.map((row) {
        final value = Map<String, Object?>.of(row)
          ..remove('server_id')..remove('sync_status');
        if (table == 'record_links') {
          final kind = value['target_kind'];
          final id = value['target_id'];
          if (kind is! String || id is! int || !liveTargets.containsKey(kind)) {
            throw StateError('记录关联目标无效，无法安全迁移');
          }
          value['target_unavailable'] = !liveTargets[kind]!.contains(id);
        }
        return value;
      }).toList(growable: false);
      count += rows.length;
    }
    final aliases = await txn.query('legacy_system_tag_aliases',
        columns: ['system_tag_id', 'tag_id'], orderBy: 'system_tag_id');
    if (count == 0 && aliases.isEmpty) return null;
    domain['tag_aliases'] = aliases;
    return domain;
  }

  static Map<String, int> migrationCounts(Map<String, dynamic> snapshot) {
    final domain = snapshot['record_domain'];
    if (domain == null) return {for (final table in migrationTables) table: 0};
    if (domain is! Map || domain['version'] != 1) {
      throw const FormatException('成果与总结迁移版本不支持');
    }
    return {
      for (final table in migrationTables)
        table: (domain[table] as List).length,
    };
  }

  /// Compatibility check for any explicitly legacy-only export path.
  static Future<void> guardLegacyMigration(DatabaseExecutor db) async {
    for (final table in migrationTables.reversed) {
      if ((await db.rawQuery('SELECT 1 FROM ' + table + ' LIMIT 1')).isNotEmpty) {
        throw StateError('本机存在成果、总结或相关配置，当前迁移尚不支持这些数据。为避免遗漏，已停止迁移。');
      }
    }
  }

  /// Explicit local database reset only. Not a normal record delete path.
  static Future<void> clear(DatabaseExecutor db) async {
    for (final table in migrationTables.reversed) {
      await db.delete(table);
    }
  }
}
