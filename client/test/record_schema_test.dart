import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/db/record_schema.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  test('record schema is additive, repeatable, and preserves legacy rows', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await db.execute('PRAGMA foreign_keys = ON');
    await db.execute('CREATE TABLE tags (id INTEGER PRIMARY KEY, name TEXT)');
    await db.execute('CREATE TABLE tasks (id INTEGER PRIMARY KEY, title TEXT)');
    await db.insert('tags', {'id': 1, 'name': 'existing'});
    await db.insert('tasks', {'id': 1, 'title': 'legacy task'});

    // Build the preceding schema directly, then upgrade populated records.
    // Avoid depending on SQLite's newer DROP COLUMN support.
    for (final statement in RecordSchema.statements) {
      await db.execute(statement.replaceAll('        request_fingerprint TEXT,\n', ''));
    }
    const legacyStamp = '2026-12-01T00:00:00Z';
    final legacyType = await db.insert('record_types', {
      'kind': 'output', 'name': 'legacy', 'created_at': legacyStamp,
      'updated_at': legacyStamp,
    });
    final legacyRecord = await db.insert('output_records', {
      'type_id': legacyType, 'title': 'legacy output', 'occurred_date': '2026-12-01',
      'client_request_id': 'legacy-request', 'local_revision': 2,
      'created_at': legacyStamp, 'updated_at': legacyStamp,
    });
    await RecordSchema.ensureTables(db);
    await RecordSchema.ensureTables(db);
    for (final table in ['output_records', 'summary_records']) {
      final columns = await db.rawQuery('PRAGMA table_info(' + table + ')');
      expect(columns.where((column) => column['name'] == 'request_fingerprint'), hasLength(1));
    }
    final legacy = (await db.query('output_records',
        where: 'id = ?', whereArgs: [legacyRecord])).single;
    expect(legacy['request_fingerprint'], isNull);
    expect(legacy['title'], 'legacy output');
    expect(legacy['local_revision'], 2);
    expect(legacy['client_request_id'], 'legacy-request');
    await RecordSchema.clear(db);
    expect(await db.query('record_types'), isEmpty);
    expect(await db.query('record_sources'), isEmpty);
    expect(await db.query('tasks'), [{'id': 1, 'title': 'legacy task'}]);
    expect(await db.query('tags'), [{'id': 1, 'name': 'existing'}]);

    const stamp = '2026-12-04T00:00:00Z';
    final metadata = {'created_at': stamp, 'updated_at': stamp};
    final outputType = await db.insert('record_types', {
      ...metadata, 'kind': 'output', 'name': 'custom',
    });
    final summaryType = await db.insert('record_types', {
      ...metadata, 'kind': 'summary', 'name': 'custom',
    });
    await expectLater(
      db.insert('record_types', {...metadata, 'kind': 'output', 'name': 'custom'}),
      throwsA(isA<DatabaseException>()),
    );
    await expectLater(
      db.insert('record_types', {...metadata, 'kind': 'unknown', 'name': 'other'}),
      throwsA(isA<DatabaseException>()),
    );
    final source = await db.insert('record_sources', {
      ...metadata, 'name': 'custom source',
    });
    final base = {
      ...metadata,
      'type_id': outputType,
      'title': 'result',
      'occurred_date': '2026-12-01',
    };
    final record = await db.insert('output_records', {
      ...base, 'client_request_id': 'request-1',
    });
    final saved = (await db.query('output_records', where: 'id = ?', whereArgs: [record])).single;
    expect(saved['occurred_at'], isNull);
    expect(saved['occurred_date'], '2026-12-01');
    await expectLater(
      db.insert('output_records', {...base, 'client_request_id': 'request-1'}),
      throwsA(isA<DatabaseException>()),
    );
    await expectLater(
      db.insert('output_records', {...base, 'source_id': source}),
      throwsA(isA<DatabaseException>()),
    );
    await expectLater(
      db.insert('summary_records', {
        ...metadata, 'type_id': summaryType, 'title': 'summary',
        'content_markdown': 'text', 'period_start': '2026-12-03',
        'period_end': '2026-12-01', 'recorded_at': stamp,
      }),
      throwsA(isA<DatabaseException>()),
    );
    final external = await db.insert('output_records', {
      ...base, 'source_id': source, 'external_id': 'external-1',
    });
    final key = {
      ...metadata, 'source_id': source, 'external_id': 'external-1',
      'kind': 'output', 'record_id': external, 'deleted_at': stamp,
    };
    await db.insert('record_external_keys', key);
    await expectLater(
      db.insert('record_external_keys', {...key, 'kind': 'summary'}),
      throwsA(isA<DatabaseException>()),
    );
    await db.insert('output_record_tags', {'record_id': record, 'tag_id': 1});
    await expectLater(
      db.insert('output_record_tags', {'record_id': record, 'tag_id': 1}),
      throwsA(isA<DatabaseException>()),
    );
    await db.transaction((txn) => RecordSchema.clear(txn));
    expect(await db.query('record_external_keys'), isEmpty);
    expect(await db.query('output_records'), isEmpty);
    expect(await db.query('record_types'), isEmpty);
    expect(await db.query('tags'), [{'id': 1, 'name': 'existing'}]);
    expect(await db.query('tasks'), [{'id': 1, 'title': 'legacy task'}]);
  });
}
