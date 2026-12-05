import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import '../db/cloud_cache_db.dart';
import '../models/record_draft.dart';
import '../services/auth_service.dart';
import '../services/cloud_record_pull.dart';
import '../services/data_mode_manager.dart';

/// The row is the last confirmed state (except a new offline draft). Desired
/// edits live in the durable intent, never masquerade as a confirmed version.
/// One outstanding mutation per record keeps its base revisions unambiguous.
class CloudRecordIntentStore {
  static const intent = 'record_mutation';
  static const _preview = bool.fromEnvironment('SLOWLIGHT_RECORDS_PREVIEW');
  static const entityTypes = ['output_records', 'summary_records'];
  final Database db;
  final int accountId;
  final Future<bool> Function() valid;

  CloudRecordIntentStore(this.db, this.accountId, this.valid);

  static Future<CloudRecordIntentStore> open() async {
    if (!_preview) {
      throw StateError('成果与总结同步尚未开放');
    }
    final generation = DataModeManager().generation;
    final accountId = (await AuthService.getUser())?.id;
    if (accountId == null || accountId <= 0) {
      throw StateError('云端账号不可用');
    }
    final db = await CloudCacheDb().database;
    final store = CloudRecordIntentStore(db, accountId,
        () async => DataModeManager().generation == generation &&
            await CloudRecordPull.accountValid(db, accountId) &&
            DataModeManager().generation == generation);
    await store.requireValid();
    return store;
  }

  static String newRequestId() {
    final random = Random.secure();
    return 'record-' + List.generate(16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  static String table(RecordKind kind) => '${kind.name}_records';
  static String tagTable(RecordKind kind) => '${kind.name}_record_tags';
  static String now() => DateTime.now().toUtc().toIso8601String();

  Future<void> requireValid() async {
    if (accountId <= 0 || !await valid()) throw StateError('云端账号已变化');
  }

  static Future<Map<String, Object?>> row(DatabaseExecutor db,
      String table, int id) async {
    if (id <= 0) invalidRecord();
    final rows = await db.query(table, where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) throw const RecordException(RecordFailure.notFound);
    return rows.single;
  }

  static Map<String, dynamic> decode(Map<String, Object?> intentRow) {
    final data = jsonDecode(intentRow['value'] as String);
    if (data is! Map<String, dynamic> || data['version'] != 1) {
      throw const FormatException('记录同步意图格式错误');
    }
    return data;
  }

  Future<void> _validateRefs(DatabaseExecutor txn, RecordKind kind,
      int typeId, List<int> tags, {int? currentType}) async {
    final type = await row(txn, 'record_types', typeId);
    if (type['kind'] != kind.name ||
        (type['disabled_at'] != null && typeId != currentType)) invalidRecord();
    for (final id in tags) {
      await row(txn, 'tags', id);
    }
  }

  Future<void> _insert(DatabaseExecutor txn, RecordKind kind, int localId,
      String requestId, String operation, Map<String, Object?> body,
      String stamp) async {
    validateRecordRequestId(requestId);
    await txn.insert('sync_intents', {
      'entity_type': table(kind), 'entity_local_id': localId,
      'intent': intent,
      'value': jsonEncode({'version': 1, 'account_id': accountId,
        'kind': kind.name, 'request_id': requestId, 'operation': operation,
        'state': 'queued', 'body': body}),
      'created_at': stamp, 'updated_at': stamp,
    });
  }

  Future<int> createPending(RecordKind kind, String requestId, RecordDraft draft) async {
    await requireValid();
    validateRecordRequestId(requestId);
    final values = draft.validatedValues(kind, DateTime.now());
    final tags = normalizeRecordTags(draft.tagIds);
    final fingerprint = recordRequestFingerprint(kind, values, tags);
    return db.transaction((txn) async {
      final prior = await txn.query(table(kind), where: 'client_request_id = ?',
          whereArgs: [requestId], limit: 1);
      if (prior.isNotEmpty) {
        final existing = prior.single;
        if (existing['request_fingerprint'] != fingerprint ||
            existing['deleted_at'] != null) {
          throw const RecordException(RecordFailure.conflict);
        }
        await requireValid();
        return existing['id'] as int;
      }
      await _validateRefs(txn,kind,draft.typeId,tags);
      final stamp = now();
      final localId = await txn.insert(table(kind), {
        ...values, 'client_request_id': requestId, 'request_fingerprint': fingerprint,
        'local_revision': 1, 'source_revision': 0, 'sync_status': 'pending',
        'created_at': stamp, 'updated_at': stamp,
        if (kind == RecordKind.summary) 'recorded_at': stamp,
      });
      for (final id in tags) {
        await txn.insert(tagTable(kind), {'record_id': localId, 'tag_id': id});
      }
      await _insert(txn,kind,localId,requestId,'create',
          {...values,'tag_ids':tags},stamp);
      await requireValid();
      return localId;
    });
  }

  Future<void> _existing(RecordKind kind, int id, int expected,
      String operation, Future<Map<String,Object?>> Function(
          Transaction txn, Map<String,Object?> current) build) async {
    await requireValid();
    await db.transaction((txn) async {
      final state = await txn.query('record_sync_state',where:'id = 1',limit:1);
      if(state.isEmpty)throw StateError('请先完成记录全量核对');
      final current = await row(txn,table(kind),id);
      if (current['sync_status'] != 'synced' ||
          current['local_revision'] != expected ||
          expected < 1 || current['server_id'] == null) {
        throw const RecordException(RecordFailure.conflict);
      }
      final deleted = current['deleted_at'] != null;
      if (deleted && operation != 'restore' ||
          !deleted && operation == 'restore') {
        throw const RecordException(RecordFailure.deleted);
      }
      final body = await build(txn,current);
      await _insert(txn,kind,id,newRequestId(),operation,
          {'expected_revision':expected,...body},now());
      await txn.update(table(kind),{'sync_status':'pending'},
          where:'id = ?',whereArgs:[id]);
      await requireValid();
    });
  }

  Future<void> editManualPending(RecordKind kind,int id,int expected,RecordDraft draft) =>
      _existing(kind,id,expected,'patch',(txn,current) async {
        if (current['source_id'] != null) {
          throw const RecordException(RecordFailure.sourceOwned);
        }
        final values = draft.validatedValues(kind,DateTime.now());
        final tags = normalizeRecordTags(draft.tagIds);
        await _validateRefs(txn,kind,draft.typeId,tags,currentType:current['type_id'] as int);
        return {...values,'tag_ids':tags};
      });

  Future<void> supplementPending(RecordKind kind,int id,int expected,
      {required String note,required List<int> tagIds}) =>
      _existing(kind,id,expected,'patch',(txn,current) async {
        if (!validRecordText(note,256*1024)) invalidRecord();
        final tags = normalizeRecordTags(tagIds);
        for(final id in tags){await row(txn,'tags',id);}
        return {'local_note':note,'tag_ids':tags};
      });

  Future<void> setDeletedPending(RecordKind kind,int id,int expected,int sourceRevision,
      {required bool deleted}) =>
      _existing(kind,id,expected,deleted?'delete':'restore',(txn,current) async {
        if (sourceRevision < 0 || current['source_revision'] != sourceRevision) {
          throw const RecordException(RecordFailure.conflict);
        }
        return {'expected_source_revision':sourceRevision};
      });

  // Task/habit targets use local IDs until mapped. Sessions have no local
  // table in Cloud Cache and must use an explicitly supplied remote ID.
  Future<void> linkPending(RecordKind kind,int id,int expected,String targetKind,
      int targetId,{required bool attached,bool targetIsServer=false}) =>
      _existing(kind,id,expected,'link',(txn,current) async {
        if (!const ['task','habit','session'].contains(targetKind) || targetId<=0) invalidRecord();
        if (targetKind!='session' && !targetIsServer) {
          await row(txn,'${targetKind}s',targetId);
        }
        return {'target_kind':targetKind,'target_id':targetId,'attached':attached,
          if(targetIsServer || targetKind=='session') 'target_is_server':true};
      });

  /// Explicit remote-wins resolution for a known rejection only. Unknown
  /// results and acknowledged operations cannot be discarded. Keep the
  /// confirmed base and force a full reconciliation before another edit.
  Future<void> discardRejected(RecordKind kind,int id,{required bool confirmed}) async {
    if (!confirmed) throw StateError('须明确确认放弃本地修改');
    await requireValid();
    await db.transaction((txn) async {
      final current=await row(txn,table(kind),id);
      final rows=await txn.query('sync_intents',
          where:'entity_type = ? AND entity_local_id = ? AND intent = ?',
          whereArgs:[table(kind),id,intent],limit:1);
      if(rows.length!=1 || current['sync_status']!='conflict') {
        throw StateError('没有可放弃的已确认冲突');
      }
      final snapshot=rows.single;
      final data=decode(snapshot);
      if(data['account_id']!=accountId ||
          !const ['conflict','rejected'].contains(data['state'])) {
        throw StateError('未确认的写入不能放弃');
      }
      if(data['operation']=='create' && current['server_id']==null){
        await txn.delete(tagTable(kind),where:'record_id = ?',whereArgs:[id]);
        await txn.delete(table(kind),where:'id = ?',whereArgs:[id]);
      }else{
        await txn.update(table(kind),{'sync_status':'synced'},where:'id = ?',whereArgs:[id]);
      }
      final removed=await txn.delete('sync_intents',
          where:'entity_type = ? AND entity_local_id = ? AND intent = ? AND value = ? AND updated_at = ?',
          whereArgs:[table(kind),id,intent,snapshot['value'],snapshot['updated_at']]);
      if(removed!=1)throw StateError('记录同步意图已变化');
      await txn.delete('record_sync_state',where:'id = 1');
      await requireValid();
    });
  }

  Future<List<Map<String,Object?>>> pending() async {
    await requireValid();
    return db.query('sync_intents',
        where:"entity_type IN ('output_records','summary_records') AND intent = ?",
        whereArgs:[intent],orderBy:'created_at ASC,entity_type ASC,entity_local_id ASC');
  }

  // An explicit read API lets a future UI present the pending draft separately
  // from the last confirmed base. It does not imply successful remote writes.
  Future<Map<String,dynamic>?> pendingFor(RecordKind kind,int id) async {
    await requireValid();
    final rows = await db.query('sync_intents',
        where:'entity_type = ? AND entity_local_id = ? AND intent = ?',
        whereArgs:[table(kind),id,intent],limit:1);
    return rows.isEmpty?null:decode(rows.single);
  }
}
