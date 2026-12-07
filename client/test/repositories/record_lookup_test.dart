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
import 'package:slowlight/models/review_overview.dart';
import 'package:slowlight/models/review_window.dart';
import 'package:slowlight/models/review_timeline.dart';
import 'package:slowlight/services/api/review_api.dart';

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
        name: '文章分类')).localId!;
    final summary = (await repo.saveType(kind: RecordKind.summary,
        name: '总结分类')).localId!;
    final source = (await repo.saveSource(name: '外部来源')).localId!;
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

  test('local overview combines native counts and valid period facts without cloud data', () async {
    final repo=await RecordRepository.open();
    final output=(await repo.saveType(kind:RecordKind.output,name:'文章')).localId!;
    final summary=(await repo.saveType(kind:RecordKind.summary,name:'总结')).localId!;
    await repo.createManual(RecordKind.output,'overview-output',
        RecordDraft(typeId:output,title:'成果',occurredDate:'2020-02-01'));
    await repo.createManual(RecordKind.summary,'overview-summary',
        RecordDraft(typeId:summary,title:'跨期总结',contentMarkdown:'正文',
          periodStart:'2020-01-30',periodEnd:'2020-02-01'));
    final db=await LocalDb().database;
    final actual=DateTime(2020,2,1,12).toUtc();
    Future<void> rest(int seconds,int actualSeconds,{int? owner=0,int skipped=0}) async {
      await db.insert('reminder_sessions',{
        'type':'rest','started_at':'2020-01-30T12:00:00.000',
        'ended_at':'2020-01-30T12:01:00.000',
        'rest_started_utc':actual.toIso8601String(),
        'rest_ended_utc':actual.add(Duration(seconds:actualSeconds)).toIso8601String(),
        'duration_seconds':seconds,'skipped':skipped,'rest_account_id':owner,
        'created_at':'2020-01-30T12:00:00.000','synced':0,
      });
    }
    await rest(81,81);
    await rest(10,15);
    await rest(100,100,owner:7);
    await rest(60,60,skipped:1);
    final window=await ReviewApi.resolveWindow(ReviewPeriod.custom,
      customStart:'2020-02-01',customEnd:'2020-02-01');
    final result=await ReviewApi.getOverview(window);
    expect(result.core,isNotNull);
    expect(result.measure('task_completed').count,0);
    expect(result.measure('output').count,1);
    expect(result.measure('summary').count,1);
    expect(result.measure('rest').count,1);
    expect(result.measure('rest').seconds,81);
    expect(result.measure('rest').coverage,ReviewCoverage.partial);
    expect(result.measure('rest').comparable,isFalse);
    final selection=await ReviewApi.openTimeline(window);
    final all=<ReviewFact>[];
    var partial=false,pages=0;
    ReviewTimelineCursor? cursor;
    do {
      final page=await ReviewApi.getTimelinePage(selection,limit:1,before:cursor);
      partial=partial||page.partial;
      all.addAll(page.items);
      cursor=page.next;
      pages++;
    } while(cursor!=null&&pages<10);
    expect(cursor,isNull);
    expect(partial,isTrue);
    expect(all.map((r)=>r.kind).toSet(),{'output','summary','rest'});
    expect(all.length,3);
    final summaryFact=all.singleWhere((r)=>r.kind=='summary');
    expect(summaryFact.sourceDay,'2020-01-30');
    expect(summaryFact.day,'2020-02-01');
    expect(summaryFact.periodEnd,'2020-02-01');
    expect(summaryFact.occurredAt,isNull);
    final restFact=all.singleWhere((r)=>r.kind=='rest');
    expect(restFact.durationSeconds,81);
    expect(restFact.occurredAt,actual);
    expect(await repo.resolveReviewRecordId(RecordKind.summary,summaryFact.id,
        expectedScope:summaryFact.scope,serverIdentity:summaryFact.serverIdentity),summaryFact.id);
    await expectLater(repo.resolveReviewRecordId(RecordKind.summary,summaryFact.id,
        expectedScope:'cloud:7',serverIdentity:true),throwsStateError);
  });
}
