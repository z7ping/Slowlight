import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:slowlight/db/local_db.dart';
import 'package:slowlight/models/record_draft.dart';
import 'package:slowlight/repositories/local_record_repository.dart';
import 'package:slowlight/repositories/local_tag_repository.dart';
import 'package:slowlight/repositories/record_repository.dart';
import 'package:slowlight/services/data_mode_manager.dart';

import '../helpers/isolated_test_db.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late String databasePath;
  setUpAll(() async {
    databasePath = p.join(await useIsolatedTestDb('p3_record_lookup'),
        'slowlight_offline.db');
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await LocalDb().close();
    await databaseFactory.deleteDatabase(databasePath);
    DataModeManager().resetForTesting();
    await DataModeManager().setLocal();
  });
  tearDown(() async {
    await LocalDb().close();
    await databaseFactory.deleteDatabase(databasePath);
    DataModeManager().resetForTesting();
  });

  test('record lookup matches visible fields and paginates stable identities', () async {
    final repo = await RecordRepository.open();
    final output = (await repo.saveType(kind: RecordKind.output,
        name: '文章分类')).localId;
    final summary = (await repo.saveType(kind: RecordKind.summary,
        name: '总结分类')).localId;
    final source = (await repo.saveSource(name: '外部来源')).localId;
    final tag = await LocalTagRepository().create(name: '归档标签', color: '#112233');
    final local = LocalRecordRepository.forTest(await LocalDb().database);
    final one = await repo.createManual(RecordKind.output, 'p33-output-a',
        RecordDraft(typeId: output, title: '共享成果 A', occurredDate: '2020-01-02',
          description: '正文 literal %', tagIds: [tag.id]));
    final two = await repo.createManual(RecordKind.output, 'p33-output-b',
        RecordDraft(typeId: output, title: '共享成果 B', occurredDate: '2020-01-02'));
    final deleted = await repo.createManual(RecordKind.output, 'p33-output-deleted',
        RecordDraft(typeId: output, title: '共享成果 已删除', occurredDate: '2020-01-02'));
    await repo.setDeleted(RecordKind.output, deleted.localId,
        localRevision: 1, sourceRevision: 0, deleted: true);
    final s = await repo.createManual(RecordKind.summary, 'p33-summary',
        RecordDraft(typeId: summary, title: '月总结', contentMarkdown: '**总结正文**',
          periodStart: '2020-01-01', periodEnd: '2020-02-02'));
    await local.upsertExternal(source, 'p33-external', RecordKind.output,
        RecordDraft(typeId: output, title: '外部接入', occurredDate: '2020-02-01'));

    final january = await repo.lookup(startDay: '2020-01-01', endDay: '2020-01-31',
        limit: null);
    expect(january.rows.map((r) => (r.kind, r.id)).toSet(), {
      (RecordKind.output, one.localId), (RecordKind.output, two.localId),
      (RecordKind.summary, s.localId),
    });
    expect(january.rows.every((r) => r.scope == 'local'), isTrue);
    final february = await repo.lookup(startDay: '2020-02-01', endDay: '2020-02-29',
        limit: null);
    expect(february.rows.single.title, '外部接入');
    final reviewFeb = await repo.lookup(startDay:'2020-02-01',endDay:'2020-02-29',
        intersectSummaries:true,limit:null);
    expect(reviewFeb.rows.map((r)=>(r.kind,r.id)).toSet(),{
      (RecordKind.output,february.rows.single.id),
      (RecordKind.summary,s.localId),
    });
    final counts = await repo.reviewCounts('2020-02-01','2020-02-29');
    expect(counts.outputs,1);
    expect(counts.summaries,1);
    expect(await repo.reviewCounts('2020-02-02','2020-02-02'),(outputs:0,summaries:1));
    expect(await repo.reviewCounts('2020-02-03','2020-02-29'),(outputs:0,summaries:0));
    expect(await repo.reviewCounts('2020-01-01','2020-01-31'),(outputs:2,summaries:1));
    await expectLater(repo.lookup(query:'总结',intersectSummaries:true),throwsA(isA<RecordException>()));
    for (final query in ['归档标签', '正文 literal %', '%']) {
      expect((await repo.lookup(query: query)).rows.single.id, one.localId);
    }
    expect((await repo.lookup(query: '外部来源')).rows.single.title, '外部接入');
    expect((await repo.lookup(query: '文章分类')).rows.length, 3);
    expect((await repo.lookup(query: '总结正文')).rows.single.id, s.localId);

    final first = await repo.lookup(query: '共享', limit: 1);
    expect(first.rows.single.id, two.localId);
    expect(first.incomplete, {RecordKind.output});
    final next = await repo.lookup(query: '共享', onlyKind: RecordKind.output,
        beforeDay: first.rows.single.day, beforeId: first.rows.single.id, limit: 1);
    expect(next.rows.single.id, one.localId);
    expect(next.incomplete, isEmpty);
  });
}
