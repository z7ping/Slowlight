import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite/sqflite.dart';

import '../repositories/cloud_record_intent_store.dart';
import 'api_service.dart';
import 'http_util.dart';

class _MissingRecordDependency implements Exception {
  const _MissingRecordDependency();
}

typedef RecordIntentRun = ({int attempted, int failed, int unknown,
  bool networkUnreachable});

/// Durable outbox consumer, called only by the existing single-flight
/// coordinator. Freeze mapped request bytes BEFORE the first HTTP attempt.
class CloudRecordIntentSync {
  final CloudRecordIntentStore store;
  final Future<http.Response> Function(Uri uri,Map<String,String> headers) _get;
  final Future<http.Response> Function(Uri uri,Map<String,String> headers,String wire) _post;
  final Future<Map<String,String>> Function()? _testHeaders;

  CloudRecordIntentSync(this.store)
      : _get = ((uri, headers) => HttpUtil.get(uri, headers: headers,
            expectedAccountId: store.accountId, timeout: ApiService.getTimeout)),
        _post = ((uri, headers, wire) => HttpUtil.post(uri, headers: headers,
            body: wire, expectedAccountId: store.accountId,
            beforeSend: store.requireValid, timeout: ApiService.postTimeout)),
        _testHeaders = null;

  @visibleForTesting
  CloudRecordIntentSync.forTest(this.store,{
    required Future<http.Response> Function(Uri,Map<String,String>) get,
    required Future<http.Response> Function(Uri,Map<String,String>,String) post,
    required Future<Map<String,String>> Function() headers,
  }) : _get=get,_post=post,_testHeaders=headers;

  static const _path = '/sync/record-intents';
  static const _where = 'entity_type = ? AND entity_local_id = ? AND intent = ? AND value = ? AND updated_at = ?';

  static List<Object?> _args(Map<String,Object?> row) => [
    row['entity_type'],row['entity_local_id'],CloudRecordIntentStore.intent,
    row['value'],row['updated_at'],
  ];

  static String _hash(String wire) => sha256.convert(utf8.encode(wire)).toString();

  static bool _positive(Object? value) => value is int && value > 0;
  static bool _nonnegative(Object? value) => value is int && value >= 0;

  Future<int> _mapped(DatabaseExecutor db,String table,Object? id) async {
    if (!_positive(id)) throw const FormatException('无效本地映射');
    final rows = await db.query(table,where:'id = ?',whereArgs:[id],limit:1);
    if (rows.isEmpty) throw const _MissingRecordDependency();
    final server = rows.single['server_id'];
    if (!_positive(server) || rows.single['sync_status'] != 'synced') {
      throw StateError('依赖映射尚未完成');
    }
    return server as int;
  }

  Future<Map<String,Object?>> _transition(DatabaseExecutor db,
      Map<String,Object?> snapshot,Map<String,dynamic> data) async {
    final updated = <String,Object?>{
      'value':jsonEncode(data),'updated_at':CloudRecordIntentStore.now(),
    };
    final count = await db.update('sync_intents',updated,where:_where,whereArgs:_args(snapshot));
    if (count != 1) throw StateError('记录同步意图已变化');
    return {...snapshot,...updated};
  }

  Future<Map<String,Object?>> _freeze(Map<String,Object?> snapshot,
      Map<String,dynamic> data) async {
    await store.requireValid();
    return store.db.transaction((txn) async {
      final table = snapshot['entity_type'] as String;
      final row = await CloudRecordIntentStore.row(txn,table,snapshot['entity_local_id'] as int);
      if (row['sync_status'] != 'pending') throw StateError('记录待同步状态已变化');
      final body = Map<String,dynamic>.from(data['body'] as Map);
      final operation = data['operation'];
      final id = operation == 'create' ? 0 : row['server_id'];
      if (operation != 'create' && !_positive(id)) throw StateError('记录映射尚未完成');
      if (operation == 'create' && row['server_id'] != null) throw StateError('新建记录已有远端映射');
      if (operation != 'create' && body['expected_revision'] != row['local_revision']) {
        throw StateError('本地基线已变化');
      }
      if (body.containsKey('expected_source_revision') &&
          body['expected_source_revision'] != row['source_revision']) {
        throw StateError('本地来源基线已变化');
      }
      if (body.containsKey('type_id')) {
        body['type_id'] = await _mapped(txn,'record_types',body['type_id']);
      }
      if (body.containsKey('tag_ids')) {
        final mapped = <int>[];
        for (final tag in body['tag_ids'] as List) {
          mapped.add(await _mapped(txn,'tags',tag));
        }
        body['tag_ids'] = mapped.toSet().toList()..sort();
      }
      if (operation == 'link') {
        final target = body['target_kind'];
        final explicitServer = body.remove('target_is_server') == true;
        if (!const ['task','habit','session'].contains(target) ||
            !_positive(body['target_id'])) {
          throw const FormatException('关联目标无效');
        }
        if ((target == 'task' || target == 'habit') && !explicitServer) {
          body['target_id'] = await _mapped(txn,'${target}s',body['target_id']);
        }
      }
      final wire = jsonEncode({
        'account_id':store.accountId,'request_id':data['request_id'],
        'kind':data['kind'],'operation':operation,'record_id':id,'body':body,
      });
      if (utf8.encode(wire).length > 1024*1024) throw const FormatException('记录请求过大');
      await store.requireValid();
      return _transition(txn,snapshot,{...data,'state':'sent','wire':wire});
    });
  }

  Future<Map<String,String>> _headers() async {
    await store.requireValid();
    if (_testHeaders == null) ApiService.validateCloudEndpoint();
    final headers = await (_testHeaders?.call() ?? ApiService.authHeaders());
    await store.requireValid();
    if (headers['Authorization'] == null) throw StateError('云端凭据不可用');
    return headers;
  }

  static Map<String,dynamic>? _object(String body) {
    try {
      final raw = jsonDecode(body);
      return raw is Map<String,dynamic> ? raw : null;
    } catch (_) {return null;}
  }

  static bool _validReceipt(Map<String,dynamic>? receipt, Map<String,dynamic> request,
      String wire) {
    if (receipt == null ||
        receipt['request_id'] != request['request_id'] ||
        receipt['request_hash'] != _hash(wire) ||
        receipt['kind'] != request['kind'] ||
        receipt['operation'] != request['operation'] ||
        !_positive(receipt['record_id']) ||
        !_positive(receipt['local_revision']) ||
        !_nonnegative(receipt['source_revision']) ||
        receipt['deleted'] is! bool) return false;
    final op = request['operation'];
    final body = request['body'] as Map;
    if (op == 'create') {
      return receipt['source_revision'] == 0 && receipt['deleted'] == false;
    }
    final expected = body['expected_revision'] as int;
    if (receipt['record_id'] != request['record_id'] ||
        (receipt['local_revision'] as int) < expected ||
        (receipt['local_revision'] as int) > expected+1) return false;
    if (op == 'delete' || op == 'restore') {
      final source = body['expected_source_revision'] as int;
      return receipt['deleted'] == (op == 'delete') &&
          (receipt['source_revision'] as int) >= source &&
          (receipt['source_revision'] as int) <= source+(op=='restore'?1:0);
    }
    return receipt['deleted'] == false;
  }

  Future<void> _ack(Map<String,Object?> snapshot,Map<String,dynamic> data,
      Map<String,dynamic> receipt) async {
    await store.requireValid();
    await store.db.transaction((txn) async {
      final table = snapshot['entity_type'] as String;
      final localId = snapshot['entity_local_id'] as int;
      final row = await CloudRecordIntentStore.row(txn,table,localId);
      if (row['sync_status'] != 'pending' ||
          (row['server_id'] != null && row['server_id'] != receipt['record_id'])) {
        throw StateError('记录回执映射冲突');
      }
      if (data['operation'] == 'create') {
        if (row['client_request_id'] != receipt['request_id']) {
          throw StateError('记录请求身份冲突');
        }
        await txn.update(table,{'server_id':receipt['record_id']},
            where:'id = ?',whereArgs:[localId]);
      }
      // Keep pending until a complete authoritative graph is installed.
      // A receipt alone is not a current record or complete tag/link snapshot.
      await _transition(txn,snapshot,{...data,'state':'acknowledged','receipt':receipt});
      await store.requireValid();
    });
  }

  Future<void> _reject(Map<String,Object?> snapshot,Map<String,dynamic> data,
      String state,String code) async {
    await store.requireValid();
    await store.db.transaction((txn) async {
      await _transition(txn,snapshot,{...data,'state':state,'code':code});
      await txn.update(snapshot['entity_type'] as String,{'sync_status':'conflict'},
          where:'id = ?',whereArgs:[snapshot['entity_local_id']]);
      await store.requireValid();
    });
  }

  Future<String> _process(Map<String,Object?> snapshot,{bool lookupOnly=false}) async {
    var data = CloudRecordIntentStore.decode(snapshot);
    if (data['account_id'] != store.accountId ||
        snapshot['entity_type'] != '${data['kind']}_records' ||
        !CloudRecordIntentStore.entityTypes.contains(snapshot['entity_type'])) {
      throw const FormatException('记录意图身份不符');
    }
    final wasSent = data['state'] == 'sent';
    if (lookupOnly && !wasSent) return 'not_attempted';
    switch(data['state']){
      case 'acknowledged':return 'acknowledged';
      case 'conflict':case 'rejected':return 'failed';
      case 'queued':
        try {
          snapshot = await _freeze(snapshot,data);
        } on _MissingRecordDependency {
          // No request has been sent. Preserve the user's intent for explicit
          // resolution rather than retry a missing local identity forever.
          await _reject(snapshot,data,'rejected','dependency_missing');
          return 'failed';
        }
        data = CloudRecordIntentStore.decode(snapshot);
        break;
      case 'sent':break;
      default:throw const FormatException('未知记录意图状态');
    }
    final wire = data['wire'] as String;
    final request = _object(wire);
    if (request == null || request['account_id'] != store.accountId ||
        request['request_id'] != data['request_id'] || request['kind'] != data['kind'] ||
        request['operation'] != data['operation']) throw const FormatException('冻结意图身份不符');

    // After a lost ACK or process death, first reconcile by the exact hash.
    // A fresh, newly frozen intent can go directly to its first POST.
    if (wasSent) {
      final lookup = await _get(
        Uri.parse('${ApiService.baseUrl}$_path').replace(queryParameters:{
          'account_id':store.accountId.toString(),
          'request_id':data['request_id'] as String,'request_hash':_hash(wire),
        }),await _headers());
      await store.requireValid();
      final read = _object(lookup.body);
      if (lookup.statusCode == 200) {
        if (!_validReceipt(read,request,wire)) return 'unknown';
        await _ack(snapshot,data,read!);
        return 'acknowledged';
      }
      if (lookup.statusCode == 409 && read?['code'] == 'record_conflict') {
        await _reject(snapshot,data,'conflict','record_conflict');
        return 'failed';
      }
      if (lookup.statusCode != 404 || read?['code'] != 'record_not_found') return 'unknown';
      if (lookupOnly) return 'unknown';
  
    }

    final response = await _post(Uri.parse('${ApiService.baseUrl}$_path'),
      await _headers(),wire);
    await store.requireValid();
    final result = _object(response.body);
    if (response.statusCode == 200) {
      if (!_validReceipt(result,request,wire)) return 'unknown';
      await _ack(snapshot,data,result!);
      return 'acknowledged';
    }
    final code = result?['code'];
    if (response.statusCode == 409 &&
        const ['record_conflict','record_deleted','source_owned','source_disabled'].contains(code)) {
      await _reject(snapshot,data,'conflict',code as String);
      return 'failed';
    }
    if ((response.statusCode == 400 && code == 'invalid_record') ||
        (response.statusCode == 404 && code == 'record_not_found')) {
      await _reject(snapshot,data,'rejected',code as String);
      return 'failed';
    }
    return 'unknown';
  }

  /// Explicit read-only reconciliation: never freeze queued work or POST.
  Future<({int verified,int conflicts,int unknown})> reconcileSent() async {
    var verified=0,conflicts=0,unknown=0;
    for(final item in await store.pending()){
      await store.requireValid();
      if(CloudRecordIntentStore.decode(item)['state']!='sent')continue;
      try{
        final status=await _process(item,lookupOnly:true);
        if(status=='acknowledged')verified++;
        else if(status=='failed')conflicts++;
        else unknown++;
      }catch(_){
        await store.requireValid();
        unknown++;
      }
    }
    return (verified:verified,conflicts:conflicts,unknown:unknown);
  }

  Future<RecordIntentRun> run() async {
    var attempted=0,failed=0,unknown=0;
    var network=false;
    var submitted=0;
    for(final item in await store.pending()){
      await store.requireValid();
      final data=CloudRecordIntentStore.decode(item);
      if(data['state']=='acknowledged')continue;
      if(data['state']=='conflict'||data['state']=='rejected'){
        attempted++;failed++;continue;
      }
      if(submitted>=50)continue;
      submitted++;
      attempted++;
      try{
        final status=await _process(item);
        if(status=='unknown'){unknown++;failed++;break;}
        if(status=='failed')failed++;
      }catch(error){
        failed++;
        network |= error is SocketException;
        // A crash/timeout must retain the original frozen payload.
        await store.requireValid();
        final current=await store.db.query('sync_intents',
          where:'entity_type = ? AND entity_local_id = ? AND intent = ?',
          whereArgs:[item['entity_type'],item['entity_local_id'],CloudRecordIntentStore.intent],limit:1);
        if(current.isNotEmpty && CloudRecordIntentStore.decode(current.single)['state']=='sent'){
          unknown++;
          break;
        }
        if(error is SocketException)break;
      }
    }
    return (attempted:attempted,failed:failed,unknown:unknown,networkUnreachable:network);
  }
}
