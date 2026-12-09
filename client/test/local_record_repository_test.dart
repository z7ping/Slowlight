import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/db/record_schema.dart';
import 'package:slowlight/models/record_draft.dart';
import 'package:slowlight/repositories/local_record_repository.dart';
import 'package:slowlight/services/local_record_import_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Matcher failure(RecordFailure code) =>
    throwsA(isA<RecordException>().having((e) => e.code, 'code', code));

void main() {
  sqfliteFfiInit();
  late Database db;
  late LocalRecordRepository repo;
  late int outputType;
  late int summaryType;
  late String today;
  const output = RecordKind.output;
  const summary = RecordKind.summary;

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute('PRAGMA foreign_keys = ON');
    await db.execute('CREATE TABLE tags (id INTEGER PRIMARY KEY, name TEXT)');
    await db.execute('CREATE TABLE tasks (id INTEGER PRIMARY KEY, title TEXT)');
    await db.insert('tags', {'id': 1, 'name': 'tag'});
    await db.insert('tasks', {'id': 1, 'title': 'unrelated task'});
    await RecordSchema.ensureTables(db);
    repo = LocalRecordRepository.forTest(db);
    today = recordDay(DateTime.now());
    outputType = (await repo.saveType(kind: output, name: 'custom'))['id'] as int;
    summaryType = (await repo.saveType(kind: summary, name: 'custom'))['id'] as int;
  });

  tearDown(() => db.close());

  RecordDraft draft({String title = 'result', List<int> tags = const [1],
      int? typeId}) => RecordDraft(
    typeId: typeId ?? outputType, title: title, occurredDate: today, tagIds: tags,
  );

  test('local file import requires confirmed plan and preserves item outcomes', () async {
    var local = true;
    final service = LocalRecordImportService.forTest(repo, () => local);
    final sourceId = (await repo.saveSource(name: 'import source'))['id'] as int;
    Map<String, Object?> item(String key, String title) => {
      'kind': 'output', 'external_id': key, 'type_id': outputType,
      'title': title, 'occurred_date': today,
    };
    Uint8List bytes(List<Map<String, Object?>> items) =>
        Uint8List.fromList(utf8.encode(jsonEncode({'items': items})));
    final plan = await service.prepare(bytes([
      item('a', 'first'),
      {...item('b', 'missing type'), 'type_id': 999999},
      item('a', 'changed'),
      item('c', 'last'),
    ]), sourceId: sourceId);
    expect(plan.sourceName, 'import source');
    expect(plan.items, hasLength(4));
    expect(await db.query('output_records'), isEmpty);
    await expectLater(service.execute(plan, confirmed: false), throwsStateError);
    expect(await db.query('output_records'), isEmpty);
    final result = await service.execute(plan, confirmed: true);
    expect(result.map((row) => row.status),
        ['created', 'failed', 'failed', 'created']);
    expect(result[1].code, 'notFound');
    expect(result[2].code, 'conflict');
    final current = await service.inspect(plan, 0);
    expect(current.status, 'found');
    expect(current.id, result[0].recordId);
    expect(current.sourceRevision, 1);
    expect((await service.inspect(plan, 1)).status, 'not_found');
    final again = await service.execute(plan, confirmed: true);
    expect(again[0].status, 'unchanged');
    expect(again[0].recordId, result[0].recordId);
    expect(await db.query('output_records'), hasLength(2));
    await expectLater(service.prepare(bytes([
      {...item('bad', 'invalid'), 'source_id': 999},
    ]), sourceId: sourceId), failure(RecordFailure.invalid));
    await expectLater(service.prepare(bytes(List.generate(101,
        (i) => item('item-$i', 'result'))), sourceId: sourceId),
        failure(RecordFailure.invalid));
    local = false;
    await expectLater(service.execute(plan, confirmed: true), throwsStateError);
    local = true;
    await repo.saveSource(name: 'renamed', id: sourceId, expected: 1);
    await expectLater(service.execute(plan, confirmed: true), throwsStateError);
    expect(await db.query('output_records'), hasLength(2));
  });

  test('legacy migration rejects record domain data, including unused configuration', () async {
    // Setup creates unused types: configuration alone must prevent omission.
    await expectLater(db.transaction(RecordSchema.guardLegacyMigration), throwsStateError);
    await RecordSchema.clear(db);
    await db.transaction(RecordSchema.guardLegacyMigration);
    expect(await db.query('tags'), [{'id': 1, 'name': 'tag'}]);
    expect(await db.query('tasks'), [{'id': 1, 'title': 'unrelated task'}]);
  });

  test('migration snapshot includes all eight tables, stable IDs and tombstones', () async {
    await db.execute('ALTER TABLE tasks ADD COLUMN deleted_at TEXT');
    await db.execute('CREATE TABLE legacy_system_tag_aliases (system_tag_id INTEGER PRIMARY KEY, tag_id INTEGER NOT NULL)');
    await db.insert('legacy_system_tag_aliases', {'system_tag_id': 7, 'tag_id': 1});
    final result = await repo.createManual(output, 'migration-request', draft());
    final id = result['id'] as int;
    final linked = await repo.setLink(output, id, 1, 'task', 1, attached: true);
    expect(linked['local_revision'], 2);
    await db.delete('tasks', where: 'id = ?', whereArgs: [1]);
    await repo.setDeleted(output, id, localRevision: 2,
        sourceRevision: 0, deleted: true);
    final domain = (await db.transaction((txn) =>
        RecordSchema.migrationSnapshot(txn, {'task': <int>{},
          'habit': <int>{}, 'session': <int>{}})))!;
    expect(domain['version'], 1);
    expect(domain.keys.toSet(), {'version', 'tag_aliases', ...RecordSchema.migrationTables});
    expect(domain['tag_aliases'], [{'system_tag_id': 7, 'tag_id': 1}]);
    final migrated = (domain['output_records'] as List).single as Map;
    expect(migrated['id'], id);
    expect(migrated['local_revision'], 3);
    expect(migrated['deleted_at'], isNotNull);
    expect(migrated['request_fingerprint'], startsWith('v1:'));
    expect(migrated.containsKey('server_id'), isFalse);
    expect(migrated.containsKey('sync_status'), isFalse);
    expect((domain['record_links'] as List).single['target_unavailable'], isTrue);
    expect((domain['output_record_tags'] as List).single,
        {'record_id': id, 'tag_id': 1});
    final counts = RecordSchema.migrationCounts({'record_domain': domain});
    expect(counts['record_types'], 2);
    expect(counts['output_records'], 1);
    expect(counts['record_links'], 1);
    expect(counts['summary_records'], 0);
    // Applying cloud IDs must not change the original source fingerprint.
    await db.update('output_records', {'server_id': 99}, where: 'id = ?', whereArgs: [id]);
    final after = await db.transaction((txn) =>
        RecordSchema.migrationSnapshot(txn, {'task': <int>{},
          'habit': <int>{}, 'session': <int>{}}));
    expect(after, domain);
    await RecordSchema.clear(db);
    expect(await db.transaction((txn) =>
        RecordSchema.migrationSnapshot(txn, const {})), isNull);
  });

  test('external identity replay, source CAS, local ownership and tombstone', () async {
    await db.execute('ALTER TABLE tasks ADD COLUMN deleted_at TEXT');
    final source = await repo.saveSource(name: 'source');
    final sourceId = source['id'] as int;
    RecordDraft data(String title) => RecordDraft(
        typeId: outputType, title: title, occurredDate: today,
        localNote: 'initial', tagIds: [1]);
    await expectLater(repo.upsertExternal(sourceId, 'external', output,
        data('result'), initialLinks: [(kind: 'task', id: 999)]),
        failure(RecordFailure.notFound));
    await expectLater(repo.readExternal(sourceId, 'external'),
        failure(RecordFailure.notFound));
    final created = await repo.upsertExternal(sourceId, 'external', output,
        data('result'), initialLinks: [(kind: 'task', id: 1)]);
    final id = created.record['id'] as int;
    expect(created.status, 'created');
    expect(created.record['source_revision'], 1);
    expect(created.record['local_revision'], 1);
    final again = await repo.upsertExternal(sourceId, 'external', output,
        data(' result '));
    expect(again.status, 'unchanged');
    expect(again.record, created.record);
    final local = await repo.editSupplement(output, id, 1,
        note: 'local', tagIds: []);
    expect(local['local_revision'], 2);
    await expectLater(repo.upsertExternal(sourceId, 'external', output,
        data('changed')), failure(RecordFailure.conflict));
    final updated = await repo.upsertExternal(sourceId, 'external', output,
        data('changed'), expectedSourceRevision: 1);
    expect(updated.status, 'updated');
    expect(updated.record['local_note'], 'local');
    expect(updated.record['tag_ids'], isEmpty);
    expect(updated.record['source_revision'], 2);
    expect(updated.record['local_revision'], 2);
    expect(await repo.listLinks(output, id),
        [{'kind': 'task', 'id': 1, 'available': true}]);
    await expectLater(repo.upsertExternal(sourceId, 'external', output,
        data('stale'), expectedSourceRevision: 1), failure(RecordFailure.conflict));
    await expectLater(repo.upsertExternal(sourceId, 'external', summary,
        RecordDraft(typeId: summaryType, title: 'summary',
            contentMarkdown: 'text', periodStart: today, periodEnd: today)),
        failure(RecordFailure.conflict));
    await repo.setDeleted(output, id, localRevision: 2,
        sourceRevision: 2, deleted: true);
    expect((await repo.readExternal(sourceId, 'external')).status, 'deleted');
    await expectLater(repo.upsertExternal(sourceId, 'external', output,
        data('result')), failure(RecordFailure.deleted));
    await repo.setDeleted(output, id, localRevision: 3,
        sourceRevision: 2, deleted: false);
    expect((await repo.readExternal(sourceId, 'external')).record['source_revision'], 3);
    await expectLater(repo.upsertExternal(sourceId, 'external', output,
        data('stale'), expectedSourceRevision: 2), failure(RecordFailure.conflict));
    await repo.saveSource(name: 'source', id: sourceId, expected: 1, disabled: true);
    expect((await repo.upsertExternal(sourceId, 'external', output,
        data('changed'))).status, 'unchanged');
    await expectLater(repo.upsertExternal(sourceId, 'new', output,
        data('result')), failure(RecordFailure.sourceDisabled));
    expect(await db.query('record_external_keys'), hasLength(1));
  });

  test('external summary source isolation and orphan rejection', () async {
    final a = (await repo.saveSource(name: 'source A'))['id'] as int;
    final b = (await repo.saveSource(name: 'source B'))['id'] as int;
    final draft = RecordDraft(typeId: summaryType, title: 'summary',
        contentMarkdown: 'text', periodStart: today, periodEnd: today);
    final first = await repo.upsertExternal(a, 'same', summary, draft);
    final second = await repo.upsertExternal(b, 'same', summary, draft);
    expect(first.status, 'created');
    expect(second.status, 'created');
    expect(first.record['recorded_at'], isNotNull);
    expect(first.record['id'], isNot(second.record['id']));
    await db.delete('record_external_keys',
        where: 'source_id = ? AND external_id = ?', whereArgs: [a, 'same']);
    await expectLater(repo.upsertExternal(a, 'same', summary, draft),
        failure(RecordFailure.conflict));
    expect(await db.query('summary_records', where: 'source_id = ?', whereArgs: [a]),
        hasLength(1));
  });

  test('manual create, deduplicated tags, replay, bounded list, revision and restore', () async {
    final row = await repo.createManual(output, 'request-1', draft(tags: [1, 1]));
    final id = row['id'] as int;
    expect(row['occurred_at'], isNull);
    expect(row['tag_ids'], [1]);
    expect(row['local_revision'], 1);
    expect((await repo.createManual(output, 'request-1', draft()))['id'], id);
    await expectLater(repo.createManual(output, 'request-1', draft(title: 'changed')),
      failure(RecordFailure.conflict));
    await expectLater(repo.createManual(output, 'invalid', draft(typeId: summaryType)),
      failure(RecordFailure.notFound));
    await expectLater(repo.createManual(output, 'invalid-tag', draft(tags: [2])),
      failure(RecordFailure.invalid));
    expect(await db.query('output_records'), hasLength(1));
    expect(await repo.list(output, limit: 1), hasLength(1));
    expect((await repo.list(output, limit: 1)).single.containsKey('description'), isFalse);
    expect(await repo.list(output, beforeId: id), isEmpty);
    final edited = await repo.editManual(output, id, 1, draft(title: 'edited', tags: []));
    expect(edited['local_revision'], 2);
    expect(edited['tag_ids'], isEmpty);
    await expectLater(repo.editManual(output, id, 1, draft()), failure(RecordFailure.conflict));
    final replayed = await repo.createManual(output, 'request-1', draft());
    expect(replayed['id'], id);
    expect(replayed['local_revision'], 2);
    expect(replayed['title'], 'edited');
    await expectLater(repo.createManual(output, 'request-1', draft(title: 'edited', tags: [])),
        failure(RecordFailure.conflict));
    expect((await repo.readByRequest(output, 'request-1'))['local_revision'], 2);
    final deleted = await repo.setDeleted(output, id,
        localRevision: 2, sourceRevision: 0, deleted: true);
    expect(deleted['deleted_at'], isNotNull);
    await expectLater(repo.get(output, id), failure(RecordFailure.notFound));
    await expectLater(repo.createManual(output, 'request-1', draft()), failure(RecordFailure.deleted));
    expect(await repo.list(output), isEmpty);
    final restored = await repo.setDeleted(output, id,
        localRevision: 3, sourceRevision: 0, deleted: false);
    expect(restored['id'], id);
    expect(restored['local_revision'], 4);
    expect(restored['deleted_at'], isNull);
    expect(await db.query('tasks'), [{'id': 1, 'title': 'unrelated task'}]);
  });

  test('fingerprint contract and legacy fallback', () async {
    final value = RecordDraft(typeId: 1, title: '结果',
        occurredDate: '2026-12-01', tagIds: const [2, 1, 2]);
    final fields = value.validatedValues(output, DateTime.utc(2026, 12, 2));
    expect(recordRequestFingerprint(output, fields, normalizeRecordTags(value.tagIds)),
        'v1:32b0189c583fb8b967c71e13463a2a6b12eb289755568b2963261c09a7a8e65a');
    final row = await repo.createManual(output, 'legacy', draft());
    final id = row['id'] as int;
    await db.update('output_records', {'request_fingerprint': null},
        where: 'id = ?', whereArgs: [id]);
    expect((await repo.createManual(output, 'legacy', draft()))['id'], id);
    await repo.editManual(output, id, 1, draft(title: 'edited'));
    await expectLater(repo.createManual(output, 'legacy', draft()),
        failure(RecordFailure.conflict));
  });

  test('type and source names use NFC before duplicate checks', () async {
    final type = await repo.saveType(kind: output, name: ' e\u0301 ');
    expect(type['name'], 'é');
    await expectLater(repo.saveType(kind: output, name: 'é'),
        failure(RecordFailure.conflict));
    expect((await repo.saveType(kind: summary, name: 'é'))['name'], 'é');
    expect((await repo.saveType(kind: output, name: 'É'))['name'], 'É');

    final source = await repo.saveSource(name: 'A\u030a');
    expect(source['name'], 'Å');
    await expectLater(repo.saveSource(name: 'Å'),
        failure(RecordFailure.conflict));
    expect((await repo.saveSource(name: 'Ａ'))['name'], 'Ａ');
  });

  test('type uses the existing classification visual presets', () async {
    final type = await repo.saveType(kind: output, name: 'visual',
        icon: '📚', color: '#1890ff');
    expect(type['color'], '#1890FF');
    final same = await repo.saveType(kind: output, name: 'visual',
        id: type['id'] as int, expected: 1, icon: '📚', color: '#1890ff');
    expect(same['revision'], 1);
    await expectLater(repo.saveType(kind: output, name: 'invalid visual', icon: 'custom'),
        failure(RecordFailure.invalid));
    await expectLater(repo.saveType(kind: output, name: 'invalid color', color: '#000000'),
        failure(RecordFailure.invalid));
  });

  test('type rename and disable retain references, new records cannot use disabled type', () async {
    await expectLater(repo.saveType(kind: output, name: ' custom '),
        failure(RecordFailure.conflict));
    final row = await repo.createManual(output, 'original', draft());
    final disabled = await repo.saveType(kind: output, name: 'renamed',
        id: outputType, expected: 1, disabled: true);
    expect(disabled['revision'], 2);
    expect(disabled['disabled_at'], isNotNull);
    expect((await repo.get(output, row['id'] as int))['type_id'], outputType);
    await expectLater(repo.createManual(output, 'new', draft()), failure(RecordFailure.notFound));
    expect((await repo.editManual(output, row['id'] as int, 1, draft(title: 'edit')))['title'], 'edit');
    await expectLater(repo.saveType(kind: summary, name: 'wrong',
        id: outputType, expected: 2), failure(RecordFailure.notFound));
    expect(await repo.listTypes(summary), hasLength(1));
  });

  test('summary preserves range and Markdown and rejects output fields', () async {
    final row = await repo.createManual(summary, 'summary-1', RecordDraft(
        typeId: summaryType, title: 'summary', periodStart: '2026-01-01',
        periodEnd: '2026-01-02', contentMarkdown: '## Heading\n\nText'));
    expect(row['content_markdown'], '## Heading\n\nText');
    expect(row['recorded_at'], isNotNull);
    await expectLater(repo.createManual(summary, 'bad', RecordDraft(
        typeId: summaryType, title: 'summary', periodStart: '2026-01-02',
        periodEnd: '2026-01-01', contentMarkdown: 'Text')), failure(RecordFailure.invalid));
    expect(await repo.list(summary), hasLength(1));
  });

  test('external fields protected; tombstone and record update atomically', () async {
    final source = (await repo.saveSource(name: 'custom source'))['id'] as int;
    final stamp = DateTime.now().toUtc().toIso8601String();
    final id = await db.insert('summary_records', {
      'type_id': summaryType, 'title': 'external', 'source_id': source,
      'external_id': 'stable-id', 'source_revision': 1,
      'content_markdown': 'original', 'period_start': today, 'period_end': today,
      'created_at': stamp, 'updated_at': stamp, 'recorded_at': stamp,
    });
    await db.insert('record_external_keys', {
      'source_id': source, 'external_id': 'stable-id', 'kind': 'summary',
      'record_id': id, 'created_at': stamp, 'updated_at': stamp,
    });
    await expectLater(repo.editManual(summary, id, 1, RecordDraft(
      typeId: summaryType, title: 'changed', periodStart: today,
      periodEnd: today, contentMarkdown: 'changed')), failure(RecordFailure.sourceOwned));
    final updated = await repo.editSupplement(summary, id, 1, note: 'note', tagIds: [1]);
    expect(updated['content_markdown'], 'original');
    expect(updated['source_revision'], 1);
    expect(updated['local_revision'], 2);
    await expectLater(repo.setDeleted(summary, id,
        localRevision: 2, sourceRevision: 0, deleted: true), failure(RecordFailure.conflict));
    await repo.setDeleted(summary, id, localRevision: 2, sourceRevision: 1, deleted: true);
    expect((await db.query('record_external_keys')).single['deleted_at'], isNotNull);
    final restored = await repo.setDeleted(summary, id,
        localRevision: 3, sourceRevision: 1, deleted: false);
    expect(restored['id'], id);
    expect(restored['source_revision'], 2);
    expect(restored['local_revision'], 4);
    expect((await db.query('record_external_keys')).single['deleted_at'], isNull);
    // Missing external identity cannot leave the domain row half-deleted.
    await db.delete('record_external_keys');
    await expectLater(repo.setDeleted(summary, id,
        localRevision: 4, sourceRevision: 2, deleted: true), failure(RecordFailure.conflict));
    expect((await repo.get(summary, id))['deleted_at'], isNull);
  });

  test('explicit associations preserve targets and allow detaching a deleted target', () async {
    await db.execute('ALTER TABLE tasks ADD COLUMN deleted_at TEXT');
    final row = await repo.createManual(output, 'links', draft());
    final id = row['id'] as int;
    await expectLater(repo.setLink(output, id, 1, 'task', 2, attached: true),
        failure(RecordFailure.notFound));
    final linked = await repo.setLink(output, id, 1, 'task', 1, attached: true);
    expect(linked['local_revision'], 2);
    expect((await repo.setLink(output, id, 2, 'task', 1, attached: true))['local_revision'], 2);
    await expectLater(repo.setLink(output, id, 1, 'task', 1, attached: false),
        failure(RecordFailure.conflict));
    expect(await repo.listLinks(output, id), [{'kind': 'task', 'id': 1, 'available': true}]);
    expect((await db.query('tasks')).single['title'], 'unrelated task');
    await db.update('tasks', {'deleted_at': '2026-12-04'});
    expect(await repo.listLinks(output, id), [{'kind': 'task', 'id': 1, 'available': false}]);
    expect((await repo.setLink(output, id, 2, 'task', 1, attached: false))['local_revision'], 3);
    expect(await repo.listLinks(output, id), isEmpty);
  });

  test('AI summary links an existing task and habit without mutating either target', () async {
    await db.execute('CREATE TABLE habits (id INTEGER PRIMARY KEY, name TEXT, deleted_at TEXT)');
    await db.insert('habits',{'id':2,'name':'habit'});
    final row=await repo.createManual(summary,'ai-summary-links',RecordDraft(
      typeId:summaryType,title:'本期 AI 辅助复盘',periodStart:today,
      periodEnd:today,contentMarkdown:'复盘材料'));
    final id=row['id'] as int;
    await repo.setLink(summary,id,1,'task',1,attached:true);
    await repo.setLink(summary,id,2,'habit',2,attached:true);
    final links=await repo.listLinks(summary,id);
    expect(links.map((r)=>r['kind']).toSet(),{'task','habit'});
    expect((await db.query('tasks')).single['title'],'unrelated task');
    expect((await db.query('habits')).single['name'],'habit');
    await expectLater(repo.setLink(summary,id,2,'habit',2,attached:false),failure(RecordFailure.conflict));
    await repo.setLink(summary,id,3,'habit',2,attached:false);
    expect((await repo.listLinks(summary,id)).single['kind'],'task');
  });

  test('legacy tag deletion guard protects live and deleted records', () async {
    await RecordSchema.guardTagDeletion(db, 1);
    final row = await repo.createManual(output, 'guard', draft());
    final id = row['id'] as int;
    await expectLater(RecordSchema.guardTagDeletion(db, 1), throwsStateError);
    await repo.setDeleted(output, id, localRevision: 1, sourceRevision: 0, deleted: true);
    await expectLater(RecordSchema.guardTagDeletion(db, 1), throwsStateError);
    await repo.setDeleted(output, id, localRevision: 2, sourceRevision: 0, deleted: false);
    await repo.editSupplement(output, id, 3, note: '', tagIds: []);
    await RecordSchema.guardTagDeletion(db, 1);
  });

  test('record tag detach and undo preserve tombstones and reject stale receipts', () async {
    final out = await repo.createManual(output, 'detach-out', draft());
    final sum = await repo.createManual(summary, 'detach-sum', RecordDraft(
        typeId: summaryType, title: 'summary', contentMarkdown: 'text',
        periodStart: today, periodEnd: today, tagIds: [1]));
    final outId = out['id'] as int;
    final sumId = sum['id'] as int;
    await repo.setDeleted(summary, sumId, localRevision: 1,
        sourceRevision: 0, deleted: true);
    final receipt = await db.transaction((txn) async {
      final snapshot = await RecordSchema.captureTagUndo(txn, 1);
      expect(snapshot.length, 2);
      await RecordSchema.applyTagUndo(txn, 1, snapshot, restore: false);
      await txn.delete('tags', where: 'id = ?', whereArgs: [1]);
      return snapshot;
    });
    expect(await db.query('output_record_tags'), isEmpty);
    expect(await db.query('summary_record_tags'), isEmpty);
    expect((await repo.get(output, outId))['local_revision'], 2);
    final deleted = (await db.query('summary_records')).single;
    expect(deleted['local_revision'], 3);
    expect(deleted['deleted_at'], isNotNull);

    // A later edit of the second record must roll back even the first restore.
    await db.update('summary_records', {'local_revision': 4},
        where: 'id = ?', whereArgs: [sumId]);
    await expectLater(db.transaction((txn) async {
      await txn.insert('tags', {'id': 1, 'name': 'tag'});
      await RecordSchema.applyTagUndo(txn, 1, receipt, restore: true);
    }), throwsStateError);
    expect(await db.query('tags'), isEmpty);
    expect(await db.query('output_record_tags'), isEmpty);
    expect((await repo.get(output, outId))['local_revision'], 2);

    // Reset only the simulated conflict, then check exact identity restoration.
    await db.update('summary_records', {'local_revision': 3},
        where: 'id = ?', whereArgs: [sumId]);
    await db.transaction((txn) async {
      await txn.insert('tags', {'id': 1, 'name': 'tag'});
      await RecordSchema.applyTagUndo(txn, 1, receipt, restore: true);
    });
    expect((await repo.get(output, outId))['tag_ids'], [1]);
    expect((await repo.get(output, outId))['local_revision'], 3);
    final restored = (await db.query('summary_records')).single;
    expect(restored['deleted_at'], deleted['deleted_at']);
    expect(restored['local_revision'], 4);
    expect(restored['source_revision'], deleted['source_revision']);
    expect(await db.query('summary_record_tags'),
        [{'record_id': sumId, 'tag_id': 1}]);
  });

  test('validation rejects invalid dates, credentials, future facts and malformed text', () {
    expect(validRecordDay('2026-02-30'), isFalse);
    expect(validRecordDay('0000-01-01'), isFalse);
    expect(validRecordDay('2024-02-29'), isTrue);
    expect(validRecordUrl('javascript:alert(1)'), isFalse);
    expect(validRecordUrl('https://user:secret@example.com'), isFalse);
    expect(validRecordUrl('https://example.com/article'), isTrue);
    expect(validRecordText(String.fromCharCode(0xD800), 100), isFalse);
    expect(validRecordText('\uFFFD', 100), isTrue);
    final now = DateTime(2026, 12, 4, 12);
    expect(() => RecordDraft(typeId: 1, title: 'future', occurredDate: '2026-12-05')
        .validatedValues(output, now), failure(RecordFailure.invalid));
    expect(() => RecordDraft(typeId: 1, title: 'wrong day', occurredDate: '2026-12-03',
        occurredAt: now).validatedValues(output, now), failure(RecordFailure.invalid));
  });
}
