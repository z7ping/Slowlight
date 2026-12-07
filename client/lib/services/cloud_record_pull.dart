import 'dart:convert';

import 'package:sqflite/sqflite.dart';
import 'package:http/http.dart' as http;

import '../db/cloud_cache_db.dart';
import '../models/record_draft.dart';
import '../repositories/cloud_record_intent_store.dart';
import 'api_service.dart';
import 'auth_service.dart';
import 'data_mode_manager.dart';
import 'http_util.dart';

/// New-domain pull runs with the existing cloud coordinator, after legacy
/// mappings are available. It has its own cursor, committed in SQLite.
class CloudRecordPull {
  static const fullInterval = Duration(days: 1);
  static const _tables = [
    'record_types', 'record_sources', 'output_records', 'summary_records',
  ];

  static Never _invalid() => throw const FormatException('记录同步数据不完整或版本无效');

  static int _id(Object? value) {
    if (value is! int || value <= 0) _invalid();
    return value;
  }

  static int _revision(Object? value, {bool zero = false}) {
    if (value is! int || value < (zero ? 0 : 1)) _invalid();
    return value;
  }

  static String _text(Object? value) {
    if (value is! String) _invalid();
    return value;
  }

  static String _time(Object? value) {
    final text = _text(value);
    if (!RegExp(r'(Z|[+-]\d{2}:\d{2})$').hasMatch(text)) _invalid();
    final date = DateTime.tryParse(text);
    if (date == null) _invalid();
    return date.toUtc().toIso8601String();
  }

  static List<Map<String, dynamic>> _rows(Map domain, String name) {
    final values = domain[name];
    if (values is! List || values.any((row) => row is! Map<String, dynamic>)) {
      _invalid();
    }
    return values.cast<Map<String, dynamic>>();
  }

  static Future<bool> pull(Database db, int accountId,
      {required Future<bool> Function() valid}) async {
    if (!await valid()) throw StateError('云端账号已变化');
    final state = await db.query('record_sync_state', where: 'id = 1');
    final previous = state.isEmpty ? null : state.single;
    final lastFull = DateTime.tryParse(previous?['last_full_at'] as String? ?? '');
    final cursor = DateTime.tryParse(previous?['cursor'] as String? ?? '');
    final acknowledged = (await db.query('sync_intents',
      where: "entity_type IN ('output_records','summary_records') AND intent = ?",
      whereArgs: [CloudRecordIntentStore.intent])).any((row) =>
        CloudRecordIntentStore.decode(row)['state'] == 'acknowledged');
    final full = acknowledged || lastFull == null || cursor == null ||
        cursor.isBefore(lastFull) || cursor.difference(lastFull) >= fullInterval ||
        DateTime.now().toUtc().difference(lastFull) >= fullInterval;
    final combined=await fetchPages(accountId,
        since:full?null:previous!['cursor'] as String,
        valid:valid,
        get:(uri) async {
          final headers=await ApiService.authHeaders();
          if(!await valid()||headers['Authorization']==null){
            throw StateError('云端账号已变化');
          }
          return HttpUtil.get(uri,headers:headers,expectedAccountId:accountId,
              timeout:ApiService.getTimeout);
        });
    return apply(db,combined,accountId,expectedFull:full,valid:valid);
  }

  /// Collect one bounded pass. The server's first-page timestamp is a replay
  /// watermark, not a cross-request MVCC snapshot.
  static Future<Map<String,dynamic>> fetchPages(int accountId,
      {required String? since,required Future<bool> Function() valid,
      required Future<http.Response> Function(Uri) get}) async {
    final full=since==null;
    // Fetch bounded owner graphs, validate every page, then apply the complete
    // pass in the existing transaction. No intermediate page advances cursor.
    final combined=<String,dynamic>{
      'version':1,'account_id':accountId,'full':full,
      for(final table in _tables)table:<Map<String,dynamic>>[],
      'record_external_keys':<Map<String,dynamic>>[],
      'record_links':<Map<String,dynamic>>[],
    };
    String? until;
    var bytes=0, pages=0;
    for(final table in _tables){
      var after=0;
      while(true){
        if(!await valid())throw StateError('云端账号已变化');
        if(++pages>10000)throw StateError('记录同步页数超过容量上限，保留原游标');
        final uri=Uri.parse('${ApiService.baseUrl}/sync/changes').replace(
          queryParameters:{
            'record_domain':'1','record_only':'1','record_page':table,
            'record_after':after.toString(),
            if(until!=null)'record_until':until,
            if(since!=null)'record_since':since,
          });
        final response=await get(uri);
        if(response.statusCode!=200)throw StateError('记录分页读取失败，保留原游标');
        final size=response.bodyBytes.length;
        bytes+=size;
        if(size>9*1024*1024||bytes>128*1024*1024){
          throw StateError('记录同步容量超限，保留原缓存及游标');
        }
        final raw=jsonDecode(response.body);
        if(raw is! Map<String,dynamic>||raw['record_domain'] is! Map<String,dynamic>)_invalid();
        final domain=raw['record_domain'] as Map<String,dynamic>;
        final stamp=_text(domain['server_time']);
        _time(stamp);
        if(domain['version']!=1||domain['account_id']!=accountId||domain['full']!=full||
            (until!=null&&stamp!=until))_invalid();
        until??=stamp;
        final page=domain['page'];
        if(page is! Map||page['table']!=table||!page.containsKey('next_after_id'))_invalid();
        for(final name in _tables){
          final part=_rows(domain,name);
          if(name!=table&&part.isNotEmpty)_invalid();
          if(name==table&&part.length>16)_invalid();
        }
        final part=_rows(domain,table);
        final ids=<int>{};
        var last=after;
        for(final item in part){
          final id=_id(item['id']);
          if(id<=last||!ids.add(id))_invalid();
          last=id;
        }
        final keys=_rows(domain,'record_external_keys');
        final links=_rows(domain,'record_links');
        final kind=table=='output_records'?'output':table=='summary_records'?'summary':null;
        if(keys.any((k)=>kind==null||k['kind']!=kind||!ids.contains(k['record_id']))||
            links.any((l)=>kind==null||l['record_kind']!=kind||!ids.contains(l['record_id'])))_invalid();
        (combined[table] as List<Map<String,dynamic>>).addAll(part);
        (combined['record_external_keys'] as List<Map<String,dynamic>>).addAll(keys);
        (combined['record_links'] as List<Map<String,dynamic>>).addAll(links);
        final next=page['next_after_id'];
        if(next==null)break;
        if(part.isEmpty||next!=last||last<=after)_invalid();
        after=last;
      }
    }
    combined['server_time']=until;
    if(!await valid())throw StateError('云端账号已变化');
    return combined;
  }

  static Future<bool> apply(Database db, Map<String, dynamic> domain, int accountId,
      {required bool expectedFull, required Future<bool> Function() valid}) async {
    if (domain['version'] != 1 || domain['account_id'] != accountId ||
        domain['full'] != expectedFull) _invalid();
    final time = _time(domain['server_time']);
    // Preserve the wire timestamp for the next server query.
    final wireTime = domain['server_time'] as String;
    final rows = {for (final table in _tables) table: _rows(domain, table)};
    final keys = _rows(domain, 'record_external_keys');
    final links = _rows(domain, 'record_links');
    final seen = <String, Set<int>>{};
    for (final table in _tables) {
      final ids = <int>{};
      for (final row in rows[table]!) {
        if (!ids.add(_id(row['id']))) _invalid();
      }
      seen[table] = ids;
    }
    final keyMap = <(String, int), Map<String, dynamic>>{};
    for (final key in keys) {
      final kind = _text(key['kind']);
      final id = _id(key['record_id']);
      if (kind != 'output' && kind != 'summary' ||
          !seen['${kind}_records']!.contains(id) ||
          keyMap.containsKey((kind, id))) _invalid();
      keyMap[(kind, id)] = key;
    }
    final byOwner = <(String,int), List<Map<String,dynamic>>>{};
    final uniqueLinks = <(String,int,String,int)>{};
    for (final link in links) {
      final kind = _text(link['record_kind']);
      final id = _id(link['record_id']);
      final target = _text(link['target_kind']);
      final targetId = _id(link['target_id']);
      if (kind != 'output' && kind != 'summary' ||
          !seen['${kind}_records']!.contains(id) ||
          !const ['task','habit','session'].contains(target) ||
          link['available'] is! bool ||
          !uniqueLinks.add((kind,id,target,targetId))) _invalid();
      (byOwner[(kind,id)] ??= []).add(link);
    }
    if (!await valid()) throw StateError('云端账号已变化');
    var changed = false;
    final complete = await db.transaction((txn) async {
      var blocked = false;
      final pending = await txn.query('sync_intents',
          where: "entity_type IN ('output_records','summary_records') AND intent = ?",
          whereArgs:[CloudRecordIntentStore.intent]);
      final intents = <(String,int),Map<String,Object?>>{
        for (final item in pending)
          (item['entity_type'] as String,item['entity_local_id'] as int):item,
      };
      final state = await txn.query('record_sync_state', where: 'id = 1');
      final previous = state.isEmpty ? null : state.single;
      if (previous == null && !expectedFull) _invalid();
      if (previous != null && DateTime.parse(time).isBefore(DateTime.parse(previous['cursor'] as String))) {
        _invalid();
      }
      for (final table in _tables) {
        // Full missing identities are inconsistencies, never implicit deletes.
        if (expectedFull) {
          final mapped = await txn.query(table, columns: ['server_id'],
              where: 'server_id IS NOT NULL');
          if (mapped.any((row) => !seen[table]!.contains(row['server_id']))) {
            throw StateError('完整对账缺少已缓存身份，保留原缓存');
          }
        }
      }

      // Configuration is online-only. Temporarily release changed names
      // within the same transaction to handle cloud rename swaps safely.
      for (final table in ['record_types','record_sources']) {
        for (final remote in rows[table]!) {
          final id = _id(remote['id']);
          final prior = await _find(txn,table,id);
          final revision = _revision(remote['revision']);
          _checkWritable(prior, revision, null);
          if (prior != null && prior['name'] != remote['name']) {
            if (prior['revision'] == revision) _invalid();
            await txn.update(table, {'name': '\u0000sync-$id'},
                where: 'id = ?', whereArgs: [prior['id']]);
          }
        }
        for (final remote in rows[table]!) {
          final values = _configurationValues(table, remote);
          final prior = await _find(txn,table,_id(values['server_id']));
          if (prior == null || values.entries.any((e) => prior[e.key] != e.value)) changed = true;
          await _upsert(txn,table,values);
        }
      }
      for (final kind in ['output','summary']) {
        final table = '${kind}_records';
        for (final remote in rows[table]!) {
          final id = _id(remote['id']);
          if (remote['kind'] != kind || !remote.containsKey('deleted_at') ||
              !remote.containsKey('source_id') || !remote.containsKey('external_id') ||
              !remote.containsKey('client_request_id')) _invalid();
          final prior = await _find(txn,table,id);
          final localRevision = _revision(remote['local_revision']);
          final sourceRevision = _revision(remote['source_revision'],zero:true);
          Map<String,Object?>? acknowledgedIntent;
          if (prior != null && prior['sync_status'] != 'synced') {
            final intent = intents[(table,_id(prior['id']))];
            if (intent == null) {
              throw StateError('记录存在未登记的本地待处理修改，保留原缓存和游标');
            }
            final data = CloudRecordIntentStore.decode(intent);
            if (data['state'] != 'acknowledged') {
              blocked = true;
              continue;
            }
            final receipt = data['receipt'];
            if (receipt is! Map || receipt['record_id'] != id ||
                receipt['kind'] != kind ||
                localRevision < _id(receipt['local_revision']) ||
                sourceRevision < _revision(receipt['source_revision'],zero:true) ||
                localRevision < (prior['local_revision'] as int) ||
                sourceRevision < (prior['source_revision'] as int)) _invalid();
            if (data['operation'] == 'create' &&
                remote['client_request_id'] != data['request_id']) _invalid();
            acknowledgedIntent = intent;
          } else {
            _checkWritable(prior,localRevision,sourceRevision);
          }
          // An unresolved create can already exist on the server after a lost
          // response. Do not insert a duplicate or guess its identity.
          if (prior == null && remote['client_request_id'] != null) {
            final draft = await txn.query(table,columns:['id'],
                where:"client_request_id = ? AND server_id IS NULL AND sync_status <> 'synced'",
                whereArgs:[remote['client_request_id']],limit:1);
            if (draft.isNotEmpty) {
              blocked = true;
              continue;
            }
          }
          final type = await _find(txn,'record_types',_id(remote['type_id']));
          if (type == null || type['kind'] != kind) _invalid();
          final source = remote['source_id'] == null ? null :
              await _find(txn,'record_sources',_id(remote['source_id']));
          final key = keyMap[(kind,id)];
          if ((source != null) != (key != null) ||
              (remote['source_id'] != null) != (source != null) ||
              (remote['external_id'] != null) != (key != null)) _invalid();
          if ((source != null && sourceRevision < 1) ||
              (source == null && sourceRevision != 0)) _invalid();
          if (key != null && (key['source_id'] != remote['source_id'] ||
              key['external_id'] != remote['external_id'] ||
              (key['deleted_at'] == null) != (remote['deleted_at'] == null))) _invalid();
          final values = <String,Object?>{
            'server_id':id, 'type_id':type['id'], 'source_id':source?['id'],
            'external_id':remote['external_id'] == null ? null : _text(remote['external_id']),
            'title':_text(remote['title']), 'source_url':_text(remote['source_url']),
            'local_note':_text(remote['local_note']),
            'client_request_id':remote['client_request_id'] == null ? null : _text(remote['client_request_id']),
            'local_revision':localRevision, 'source_revision':sourceRevision,
            'created_at':_time(remote['created_at']), 'updated_at':_time(remote['updated_at']),
            'deleted_at':remote['deleted_at'] == null ? null : _time(remote['deleted_at']),
            'sync_status':'synced',
          };
          if (kind == 'output') {
            values.addAll({'description':_text(remote['description']),
              'occurred_date':_text(remote['occurred_date']),
              'occurred_at':remote['occurred_at'] == null ? null : _time(remote['occurred_at'])});
          } else {
            values.addAll({'content_markdown':_text(remote['content_markdown']),
              'period_start':_text(remote['period_start']), 'period_end':_text(remote['period_end']),
              'recorded_at':_time(remote['recorded_at'])});
          }
          if (prior == null || values.entries.any((e) => prior[e.key] != e.value)) changed = true;
          final localId = await _upsert(txn,table,values);
          final rawTags = remote['tag_ids'];
          if (rawTags is! List || rawTags.length > 64) _invalid();
          final tagIds = <int>{};
          for (final raw in rawTags) {
            final tag = await _find(txn,'tags',_id(raw));
            if (tag == null || !tagIds.add(_id(tag['id']))) {
              throw StateError('记录标签映射未完成');
            }
          }
          final tagTable = '${kind}_record_tags';
          final existingTags = (await txn.query(tagTable,columns:['tag_id'],
              where:'record_id = ?',whereArgs:[localId]))
              .map((row) => row['tag_id'] as int).toSet();
          if (existingTags.length != tagIds.length ||
              !existingTags.containsAll(tagIds)) {
            changed = true;
            await txn.delete(tagTable,where:'record_id = ?',whereArgs:[localId]);
            for (final tagId in tagIds) {
              await txn.insert(tagTable,{'record_id':localId,'tag_id':tagId});
            }
          }
          await txn.delete('record_external_keys',
              where:'kind = ? AND record_id = ?',whereArgs:[kind,localId]);
          if (key != null) {
            await txn.insert('record_external_keys',{
              'source_id':source!['id'],'external_id':_text(key['external_id']),
              'kind':kind,'record_id':localId,'created_at':_time(key['created_at']),
              'updated_at':_time(key['updated_at']),
              'deleted_at':key['deleted_at'] == null ? null : _time(key['deleted_at']),
            });
          }
          final nextLinks = byOwner[(kind,id)] ?? const <Map<String,dynamic>>[];
          final priorLinks = await txn.query('cloud_record_links',
              where:'record_kind = ? AND record_id = ?',whereArgs:[kind,localId]);
          final priorKeys = priorLinks.map((row) =>
            (row['target_kind'], row['target_server_id'], row['available'], row['created_at'])).toSet();
          final nextKeys = nextLinks.map((row) =>
            (row['target_kind'], row['target_id'], row['available'] == true ? 1 : 0, _time(row['created_at']))).toSet();
          if (priorKeys.length != nextKeys.length || !priorKeys.containsAll(nextKeys)) {
            changed = true;
          }
          await txn.delete('cloud_record_links',
              where:'record_kind = ? AND record_id = ?',whereArgs:[kind,localId]);
          for (final link in nextLinks) {
            await txn.insert('cloud_record_links',{
              'record_kind':kind,'record_id':localId,'target_kind':link['target_kind'],
              'target_server_id':link['target_id'],'available':link['available'] == true ? 1 : 0,
              'created_at':_time(link['created_at']),
            });
          }
          if (acknowledgedIntent != null) {
            changed = true;
            final removed = await txn.delete('sync_intents',
                where:'entity_type = ? AND entity_local_id = ? AND intent = ? AND value = ? AND updated_at = ?',
                whereArgs:[table,localId,CloudRecordIntentStore.intent,
                  acknowledgedIntent['value'],acknowledgedIntent['updated_at']]);
            if (removed != 1) _invalid();
          }
        }
      }
      if (!await valid()) throw StateError('云端账号已变化');
      // Other records can still refresh while a conflict is retained. Replay
      // this window next time: never advance past a skipped pending record.
      if (blocked) return false;
      await txn.insert('record_sync_state', {
        'id':1, 'cursor':wireTime,
        'last_full_at':expectedFull ? wireTime : previous!['last_full_at'],
      },conflictAlgorithm:ConflictAlgorithm.replace);
      return true;
    });
    if (!complete) throw StateError('仍有记录同步意图待核对，游标未推进');
    return changed;
  }

  static Map<String,Object?> _configurationValues(String table,Map<String,dynamic> remote) {
    if (table != 'record_types' && table != 'record_sources') _invalid();
    if (!remote.containsKey('disabled_at')) _invalid();
  final values = <String,Object?>{
    'server_id': _id(remote['id']),
    'name': validateRecordName(_text(remote['name'])),
    'revision': _revision(remote['revision']),
    'disabled_at': remote['disabled_at'] == null ? null : _time(remote['disabled_at']),
    'created_at': _time(remote['created_at']),
    'updated_at': _time(remote['updated_at']),
    'sync_status': 'synced',
  };
  if (table == 'record_types') {
    final kind = _text(remote['kind']);
    if (kind != 'output' && kind != 'summary') _invalid();
    values.addAll({'kind': kind, 'icon': _text(remote['icon']),
      'color': _text(remote['color']), 'sort_order': _revision(remote['sort_order'],zero:true)});
  }
    return values;
  }

  /// An online configuration receipt is authoritative for its own row only.
  /// It cannot advance a pull cursor or replace a newer cached revision.
  static Future<int> applyConfiguration(Database db,String table,
      Map<String,dynamic> remote,{required Future<bool> Function() valid}) async {
    final values = _configurationValues(table,remote);
    if (!await valid()) throw StateError('云端账号已变化');
    return db.transaction((txn) async {
      final prior = await _find(txn,table,_id(remote['id']));
      final revision = _revision(remote['revision']);
      if (prior != null && prior['sync_status'] == 'synced' &&
          (prior['revision'] as int) > revision) {
        if (!await valid()) throw StateError('云端账号已变化');
        return _id(prior['id']);
      }
      _checkWritable(prior,revision,null);
      if (prior != null && prior['revision'] == revision &&
          values.entries.any((entry) => prior[entry.key] != entry.value)) _invalid();
      final id = await _upsert(txn,table,values);
      if (!await valid()) throw StateError('云端账号已变化');
      return id;
    });
  }

  static Future<Map<String,Object?>?> _find(DatabaseExecutor db,String table,int serverId) async {
    final rows = await db.query(table,where:'server_id = ?',whereArgs:[serverId],limit:2);
    if (rows.length > 1) _invalid();
    return rows.isEmpty ? null : rows.single;
  }

  static void _checkWritable(Map<String,Object?>? prior,int revision,int? sourceRevision) {
    if (prior == null) return;
    if (prior['sync_status'] != 'synced') {
      throw StateError('记录存在本地待处理修改，保留原缓存和游标');
    }
    final old = prior[sourceRevision == null ? 'revision' : 'local_revision'] as int;
    if (revision < old || sourceRevision != null && sourceRevision < (prior['source_revision'] as int)) {
      throw StateError('远端记录版本回退，保留原缓存和游标');
    }
  }

  static Future<int> _upsert(DatabaseExecutor db,String table,Map<String,Object?> values) async {
    final prior = await _find(db,table,_id(values['server_id']));
    if (prior == null) return db.insert(table,values);
    final id = _id(prior['id']);
    if (values.entries.every((entry) => prior[entry.key] == entry.value)) return id;
    if (await db.update(table,values,where:'id = ?',whereArgs:[id]) != 1) _invalid();
    return id;
  }

  /// Use the same account and database handle captured by the coordinator.
  static Future<bool> accountValid(Database db,int accountId) async =>
      DataModeManager().isCloud && db.isOpen &&
      CloudCacheDb().currentAccountId == accountId &&
      (await AuthService.getUser())?.id == accountId;
}
