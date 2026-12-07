import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slowlight/db/cloud_cache_db.dart';
import 'package:slowlight/db/record_schema.dart';
import 'package:slowlight/models/record_draft.dart';
import 'package:slowlight/repositories/cloud_record_intent_store.dart';
import 'package:slowlight/services/cloud_record_pull.dart';
import 'package:slowlight/services/cloud_record_intent_sync.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  late Database db;
  const t1 = '2026-12-04T01:00:00.000Z';
  const t2 = '2026-12-04T01:05:00.000Z';
  const t3 = '2026-12-04T01:10:00.000Z';
  final type = {'id': 200, 'kind':'summary','name':'type','icon':'','color':'',
    'sort_order':0,'revision':1,'created_at':t1,'updated_at':t1,'disabled_at':null};
  final source = {'id': 300,'name':'source','revision':1,'created_at':t1,
    'updated_at':t1,'disabled_at':null};
  final row = <String,dynamic>{
    'id':400,'kind':'summary','type_id':200,'source_id':300,'external_id':'a',
    'title':'title','content_markdown':'body','period_start':'2026-01-01',
    'period_end':'2026-01-02','recorded_at':t1,'local_note':'note',
    'source_url':'','client_request_id':null,'local_revision':1,'source_revision':1,
    'created_at':t1,'updated_at':t1,'deleted_at':null,'tag_ids':[100],
  };
  final key = <String,dynamic>{'source_id':300,'external_id':'a',
    'kind':'summary','record_id':400,'created_at':t1,'updated_at':t1,
    'deleted_at':null};
  final link = <String,dynamic>{'record_kind':'summary','record_id':400,
    'target_kind':'session','target_id':500,'available':true,'created_at':t1};
  Map<String,dynamic> domain(String stamp, {bool full = false,
    Map<String,dynamic>? record, Map<String,dynamic>? identity,
    bool includeLink = true}) => {
      'version':1,'account_id':7,'server_time':stamp,'full':full,
      'record_types':full?[type]:[], 'record_sources':full?[source]:[],
      'output_records':[], 'summary_records':[record??row],
      'record_external_keys':[identity??key],
      'record_links':includeLink?[link]:[],
    };
  Future<bool> apply(Map<String,dynamic> data,{bool valid = true}) =>
    CloudRecordPull.apply(db,data,7,expectedFull:data['full'] as bool,
      valid:() async => valid);
  Future<String> cursor() async =>
    (await db.query('record_sync_state')).single['cursor'] as String;

  setUp(() async {
    db=await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute('PRAGMA foreign_keys=ON');
    await db.execute("CREATE TABLE tags (id INTEGER PRIMARY KEY, server_id INTEGER, sync_status TEXT DEFAULT 'synced')");
    await db.insert('tags',{'id':1,'server_id':100});
    await RecordSchema.ensureTables(db);
    await CloudCacheDb.ensureRecordSyncProjection(db);
    await CloudCacheDb.ensureSyncIntents(db);
  });
  tearDown(()=>db.close());

  test('projection reports changes but not cursor-only advances or repeated snapshots',() async {
    expect(await apply(domain(t1,full:true)),isTrue);
    expect(await apply(domain(t2,full:true)),isFalse);
    expect(await apply(domain(t3)),isFalse);
    expect(await cursor(),t3);
    expect(await apply(domain(t3,includeLink:false)),isTrue);
    expect(await apply(domain(t3,includeLink:false)),isFalse);
  });

  test('initial load maps IDs, retains remote-only target and commits cursor',() async {
    await apply(domain(t1,full:true));
    final cached=(await db.query('summary_records')).single;
    expect(cached['id'],isNot(400));
    expect(cached['type_id'],(await db.query('record_types')).single['id']);
    expect(cached['source_id'],(await db.query('record_sources')).single['id']);
    expect((await db.query('summary_record_tags')).single['tag_id'],1);
    expect((await db.query('cloud_record_links')).single['target_server_id'],500);
    expect(await db.query('record_links'),isEmpty);
    expect(await cursor(),t1);
    await apply(domain(t2));
    expect((await db.query('summary_records')).single['id'],cached['id']);
    expect(await cursor(),t2);
    await apply(domain(t3,record:{...row,'deleted_at':t3,'updated_at':t3,'local_revision':2},
      identity:{...key,'deleted_at':t3,'updated_at':t3},includeLink:false));
    expect((await db.query('summary_records')).single['deleted_at'],t3);
    expect((await db.query('record_external_keys')).single['deleted_at'],t3);
    expect(await db.query('cloud_record_links'),isEmpty);
    expect(await cursor(),t3);
  });

  test('invalid graph, old revision and pending local changes retain cursor',() async {
    await apply(domain(t1,full:true));
    await expectLater(apply({...domain(t2),'account_id':8}),throwsFormatException);
    await expectLater(apply(domain(t2,record:{...row,'tag_ids':[999]})),throwsStateError);
    expect(await cursor(),t1);
    expect((await db.query('summary_records')).single['title'],'title');
    await apply(domain(t2,record:{...row,'local_revision':2,'local_note':'new','updated_at':t2}));
    await expectLater(apply(domain(t3)),throwsStateError);
    expect(await cursor(),t2);
    await db.update('summary_records',{'sync_status':'pending'});
    await expectLater(apply(domain(t3,record:{...row,'local_revision':3})),throwsStateError);
    expect(await cursor(),t2);
    expect((await db.query('summary_records')).single['local_note'],'new');
    await expectLater(apply(domain(t3,full:true),valid:false),throwsStateError);
    expect(await cursor(),t2);
  });
  test('local supplement intent survives a conflicting pull; receipt and graph commit together',() async {
    await apply(domain(t1,full:true));
    final id=(await db.query('summary_records')).single['id'] as int;
    final store=CloudRecordIntentStore(db,7,() async => true);
    await store.supplementPending(RecordKind.summary,id,1,note:'offline',tagIds:[1]);
    final pending=(await store.pending()).single;
    final data=CloudRecordIntentStore.decode(pending);
    expect(data['state'],'queued');
    expect((await db.query('summary_records')).single['local_note'],'note');
    await expectLater(apply(domain(t2,record:{...row,'local_revision':2,'local_note':'another device','updated_at':t2})),throwsStateError);
    expect(await cursor(),t1);
    expect(await store.pending(),hasLength(1));
    await expectLater(store.discardRejected(RecordKind.summary,id,confirmed:true),throwsStateError);
    // Simulate a verified durable receipt; an older graph cannot consume it.
    await db.update('sync_intents',{'value':jsonEncode({...data,'state':'acknowledged','receipt':{
      'kind':'summary','record_id':400,'local_revision':2,'source_revision':1,'deleted':false,
    }})});
    await expectLater(apply(domain(t2)),throwsFormatException);
    expect(await store.pending(),hasLength(1));
    await apply(domain(t3,full:true,record:{...row,'local_revision':3,'local_note':'later edit','updated_at':t3}));
    expect(await store.pending(),isEmpty);
    expect((await db.query('summary_records')).single['sync_status'],'synced');
    expect((await db.query('summary_records')).single['local_note'],'later edit');
    expect(await cursor(),t3);
  });

  test('offline creation keeps one draft and request identity until acknowledged',() async {
    await apply(domain(t1,full:true));
    final store=CloudRecordIntentStore(db,7,() async => true);
    final typeId=(await db.query('record_types')).single['id'] as int;
    final draft=RecordDraft(typeId:typeId,title:'manual',contentMarkdown:'body',
      periodStart:'2026-01-01',periodEnd:'2026-01-02',tagIds:[1]);
    final id=await store.createPending(RecordKind.summary,'stable-create',draft);
    expect(await store.createPending(RecordKind.summary,'stable-create',draft),id);
    final pending=(await store.pending()).single;
    expect(CloudRecordIntentStore.decode(pending)['request_id'],'stable-create');
    final manual={...row,'id':401,'source_id':null,'external_id':null,
      'source_revision':0,'client_request_id':'stable-create','title':'manual'};
    final full=domain(t2,full:true);
    full['summary_records']=[row,manual];
    await expectLater(apply(full),throwsStateError);
    expect(await db.query('summary_records'),hasLength(2));
    expect(await cursor(),t1);
    await db.update('summary_records',{'server_id':401},where:'id = ?',whereArgs:[id]);
    await db.update('sync_intents',{'value':jsonEncode({
      ...CloudRecordIntentStore.decode(pending),'state':'acknowledged','receipt':{
        'kind':'summary','record_id':401,'local_revision':1,'source_revision':0,'deleted':false,
      }})});
    await apply({...full,'server_time':t3});
    expect(await store.pending(),isEmpty);
    expect((await db.query('summary_records',where:'server_id = 401')).single['id'],id);
    expect(await db.query('summary_records'),hasLength(2));
  });

  test('lost ACK is reconciled by exact frozen request hash without another mutation',() async {
    await apply(domain(t1,full:true));
    final store=CloudRecordIntentStore(db,7,() async=>true);
    final typeId=(await db.query('record_types')).single['id'] as int;
    final id=await store.createPending(RecordKind.summary,'lost-ack',
        RecordDraft(typeId:typeId,title:'manual',contentMarkdown:'body',
          periodStart:'2026-01-01',periodEnd:'2026-01-02',tagIds:[1]));
    String? frozen;
    var posts=0,gets=0;
    final sync=CloudRecordIntentSync.forTest(store,
      headers:() async=>{'Authorization':'Bearer test'},
      post:(uri,headers,wire) async {
        posts++;
        frozen=wire;
        final request=jsonDecode(wire) as Map;
        expect(request['account_id'],7);
        expect(request['body']['type_id'],200);
        expect(request['body']['tag_ids'],[100]);
        final staged=CloudRecordIntentStore.decode((await store.pending()).single);
        expect(staged['state'],'sent');
        expect(staged['wire'],wire);
        throw StateError('lost response');
      },
      get:(uri,headers) async {
        gets++;
        final digest=sha256.convert(utf8.encode(frozen!)).toString();
        expect(uri.queryParameters['request_hash'],digest);
        expect(uri.queryParameters['request_id'],'lost-ack');
        return http.Response(jsonEncode({
          'request_id':'lost-ack','request_hash':digest,'kind':'summary',
          'operation':'create','record_id':401,'local_revision':1,
          'source_revision':0,'deleted':false,
        }),200);
      });
    final first=await sync.run();
    expect(first.unknown,1);
    expect(posts,1);
    expect(gets,0);
    final second=await sync.reconcileSent();
    expect(second.verified,1);
    expect(second.unknown,0);
    expect(posts,1);
    expect(gets,1);
    expect(CloudRecordIntentStore.decode((await store.pending()).single)['state'],'acknowledged');
    expect((await db.query('summary_records',where:'id = ?',whereArgs:[id])).single['server_id'],401);
    expect((await db.query('summary_records',where:'id = ?',whereArgs:[id])).single['sync_status'],'pending');
  });

  test('online configuration receipt cannot regress newer cached revision or cursor',() async {
    await apply(domain(t1,full:true));
    final old=(await db.query('record_sources')).single;
    final id=await CloudRecordPull.applyConfiguration(db,'record_sources',
      {...source,'name':'renamed','revision':2,'updated_at':t2},
      valid:() async=>true);
    expect(id,old['id']);
    expect(await cursor(),t1);
    await CloudRecordPull.applyConfiguration(db,'record_sources',source,valid:() async=>true);
    expect((await db.query('record_sources')).single['name'],'renamed');
    expect(await cursor(),t1);
    await expectLater(CloudRecordPull.applyConfiguration(db,'record_sources',
      {...source,'revision':3},valid:() async=>false),throwsStateError);
    expect((await db.query('record_sources')).single['revision'],2);
  });

  test('projection reset rejects pending operations and retains legacy mappings',() async {
    await apply(domain(t1,full:true));
    final store=CloudRecordIntentStore(db,7,() async=>true);
    final id=(await db.query('summary_records')).single['id'] as int;
    await store.supplementPending(RecordKind.summary,id,1,note:'pending',tagIds:[1]);
    await expectLater(CloudCacheDb.resetRecordProjection(db,valid:() async=>true),throwsStateError);
    expect(await cursor(),t1);
    expect(await store.pending(),hasLength(1));
    await db.delete('sync_intents');
    await expectLater(CloudCacheDb.resetRecordProjection(db,valid:() async=>true),throwsStateError);
    await db.update('summary_records',{'sync_status':'synced'});
    await expectLater(CloudCacheDb.resetRecordProjection(db,valid:() async=>false),throwsStateError);
    expect(await cursor(),t1);
    await CloudCacheDb.resetRecordProjection(db,valid:() async=>true);
    expect(await db.query('record_sync_state'),isEmpty);
    expect(await db.query('summary_records'),isEmpty);
    expect(await db.query('record_external_keys'),isEmpty);
    expect(await db.query('cloud_record_links'),isEmpty);
    expect(await db.query('tags'),hasLength(1));
    await apply(domain(t2,full:true));
    expect(await cursor(),t2);
    expect(await db.query('summary_records'),hasLength(1));
  });

  test('paged pass freezes first watermark and rejects malformed continuation before cache apply',() async {
    final calls=<Uri>[];
    Future<http.Response> get(Uri uri) async {
      calls.add(uri);
      final q=uri.queryParameters;
      final table=q['record_page']!;
      expect(q['record_since'],t1);
      expect(q['record_until'],calls.length==1?null:t2);
      final after=q['record_after'];
      final d=<String,dynamic>{
        'version':1,'account_id':7,'server_time':t2,'full':false,
        'record_types':[],'record_sources':[],'output_records':[],
        'summary_records':[],'record_external_keys':[],'record_links':[],
        'page':{'table':table,'next_after_id':null},
      };
      if(table=='summary_records'){
        final id=after=='0'?400:401;
        d['summary_records']=[{...row,'id':id}];
        d['record_external_keys']=[{...key,'record_id':id}];
        if(after=='0')d['page']['next_after_id']=400;
      }
      return http.Response(jsonEncode({'record_domain':d}),200);
    }
    final result=await CloudRecordPull.fetchPages(7,since:t1,valid:() async=>true,get:get);
    expect(calls,hasLength(5));
    expect(result['server_time'],t2);
    expect(result['summary_records'],hasLength(2));
    calls.clear();
    await expectLater(CloudRecordPull.fetchPages(7,since:t1,valid:() async=>true,
      get:(uri) async {
        final data=jsonDecode((await get(uri)).body) as Map;
        data['record_domain']['account_id']=8;
        return http.Response(jsonEncode(data),200);
      }),throwsFormatException);
    expect(await db.query('record_sync_state'),isEmpty);
  });

}
