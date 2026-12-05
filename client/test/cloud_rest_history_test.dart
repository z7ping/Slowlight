import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:slowlight/services/cloud_rest_history.dart';

void main() {
  late Database db;
  final from=DateTime.utc(2026,8,20,16);
  final until=from.add(const Duration(days:1));
  Map<String,Object?> fact(int id,DateTime start,{int owner=7}) => {
    'id':id,'account_id':owner,'client_key':'rest-${id.toRadixString(16).padLeft(32,'0')}',
    'device_id':List.filled(64,'a').join(),
    'started_at':start.toIso8601String(),
    'ended_at':start.add(const Duration(seconds:20)).toIso8601String(),
    'duration_seconds':20,
  };
  String payload(List<Map<String,Object?>> rows,{int owner=7,bool complete=true}) => jsonEncode({
    'version':1,'account_id':owner,'from':from.toIso8601String(),
    'until':until.toIso8601String(),'complete':complete,'rows':rows,
  });
  setUp(() async {
    sqfliteFfiInit();
    db=await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute('CREATE TABLE cloud_rest_history (range_start TEXT NOT NULL, '
      'range_end TEXT NOT NULL,payload TEXT NOT NULL,fetched_at TEXT NOT NULL,'
      'PRIMARY KEY(range_start,range_end))');
  });
  tearDown(() => db.close());

  test('UTC start-window assigns cross-midnight rest once and rejects foreign rows', () {
    final rows=CloudRestHistory.decode(payload([fact(2,until.subtract(const Duration(seconds:1))),
      fact(1,from)]),7,from,until);
    expect(rows.map((r)=>r.id),[1,2]);
    expect(rows.last.endedAt.toUtc().isAfter(until),isTrue);
    for(final bad in [
      payload([fact(3,until)]),
      payload([fact(4,from,owner:8)]),
      payload([fact(1,from),fact(1,from)]),
      payload([],owner:8),
      payload([],complete:false),
    ]) {
      expect(()=>CloudRestHistory.decode(bad,7,from,until),throwsFormatException);
    }
  });

  test('read failure preserves validated cached history and marks it incomplete', () async {
    final fresh=await CloudRestHistory.loadWindow(db,7,from,until,
      valid:() async=>true,fetch:() async=>http.Response(payload([fact(1,from)]),200));
    expect(fresh.complete,isTrue);
    final stale=await CloudRestHistory.loadWindow(db,7,from,until,
      valid:() async=>true,fetch:() async=>throw StateError('offline'));
    expect(stale.complete,isFalse);
    expect(stale.rows.single.id,1);
    final mismatch=await CloudRestHistory.loadWindow(db,7,from,until,
      valid:() async=>true,fetch:() async=>http.Response(payload([],owner:8),200));
    expect(mismatch.complete,isFalse);
    expect(mismatch.rows.single.id,1);
    await expectLater(CloudRestHistory.loadWindow(db,8,from,until,
      valid:() async=>true,fetch:() async=>throw StateError('offline')),
      throwsFormatException);
  });

  test('account changes during fetch neither install nor return history', () async {
    var valid=true;
    await expectLater(CloudRestHistory.loadWindow(db,7,from,until,
      valid:() async=>valid,fetch:() async {
        valid=false;
        return http.Response(payload([fact(1,from)]),200);
      }),throwsStateError);
    expect(await db.query('cloud_rest_history'),isEmpty);
  });
}
