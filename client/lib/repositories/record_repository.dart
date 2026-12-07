import '../models/record_draft.dart';
import '../models/observation_tag.dart';
import '../db/local_db.dart';
import 'package:sqflite/sqflite.dart';
import '../services/api/record_config_api.dart';
import '../services/cloud_sync_coordinator.dart';
import '../services/data_mode_manager.dart';
import '../services/data_change_events.dart';
import '../services/sync_service.dart';
import 'cloud_record_intent_store.dart';
import 'local_record_repository.dart';

typedef RecordMutationResult = ({int localId, bool queued});

/// A read-only projection for the calendar and search. The ID is always
/// local to the repository's account scope; never a server ID.
typedef RecordListItem = ({
  RecordKind kind, int id, String scope, String title, String day,
  String instant, String typeName, String sourceName, String syncStatus,
});

typedef RecordLookupResult = ({
  List<RecordListItem> rows, Set<RecordKind> incomplete,
});

/// One data-mode/account-bound entry point for future record pages. Every
/// record, type and tag ID in this interface is a local SQLite identity.
/// Cloud session links are explicitly server IDs; never mix ID namespaces.
/// Open a new repository after login or a mode switch.
class RecordRepository {
  static const _preview = bool.fromEnvironment('SLOWLIGHT_RECORDS_PREVIEW');
  static bool get available => DataModeManager().isLocal || _preview;
  final LocalRecordRepository? _local;
  final CloudRecordIntentStore? _cloud;

  RecordRepository._(this._local,this._cloud);

  static Future<RecordRepository> open() async {
    if (!available) {
      throw StateError('成果与总结尚未开放');
    }
    final repo = DataModeManager().isLocal
        ? RecordRepository._(LocalRecordRepository(),null)
        : RecordRepository._(null,await CloudRecordIntentStore.open());
    await repo._valid();
    return repo;
  }

  bool get isLocal => _local != null;
  String get scope => isLocal ? 'local' : 'cloud:${_cloud!.accountId}';

  Future<void> _valid() async {
    if (isLocal != DataModeManager().isLocal) throw StateError('数据模式已变化');
    await _cloud?.requireValid();
  }

  Future<T> _read<T>(Future<T> Function() work) async {
    await _valid();
    final result = await work();
    await _valid();
    return result;
  }

  /// Cloud cache is not necessarily complete before the first full pull.
  /// Callers must distinguish unavailable data from a confirmed empty list.
  Future<bool> cacheInitialized() => _read(() async {
    if (isLocal) return true;
    return (await _cloud!.db.query('record_sync_state',where:'id = 1')).isNotEmpty;
  });

  Future<List<Map<String,Object?>>> listTypes(RecordKind kind) => _read(() async {
    if (isLocal) return _local!.listTypes(kind);
    return _cloud!.db.query('record_types',where:'kind = ?',whereArgs:[kind.name],
        orderBy:'sort_order ASC, id ASC');
  });

  Future<List<Map<String,Object?>>> listSources() => _read(() async {
    if (isLocal) return _local!.listSources();
    return _cloud!.db.query('record_sources',orderBy:'id ASC');
  });

  Future<List<Map<String,Object?>>> list(RecordKind kind,
      {int beforeId = 0,int limit = 40}) => _read(() async {
    if (beforeId < 0 || limit < 1 || limit > 100) invalidRecord();
    if (isLocal) return _local!.list(kind,beforeId:beforeId,limit:limit);
    return _cloud!.db.query(CloudRecordIntentStore.table(kind),
        columns:['id','server_id','type_id','title','source_id','local_revision',
          'source_revision','created_at','updated_at','sync_status'],
        where:'deleted_at IS NULL'+(beforeId == 0 ? '' : ' AND id < ?'),
        whereArgs:[if(beforeId != 0) beforeId],orderBy:'id DESC',limit:limit);
  });

  Future<Database> _database() async => isLocal ? await LocalDb().database : _cloud!.db;

  /// Period facts are authoritative server IDs in Cloud and SQLite IDs in
  /// Local. Resolve the exact scope before opening the shared record detail.
  /// Missing cache mapping is unavailable, never an ID-number fallback.
  Future<int?> resolveReviewRecordId(RecordKind kind,int id,{required String expectedScope,
      required bool serverIdentity}) => _read(() async {
    if(id<=0||scope!=expectedScope||serverIdentity==isLocal) {
      throw StateError('记录归属或身份命名空间已变化');
    }
    final db=await _database();
    final rows=await db.query(CloudRecordIntentStore.table(kind),columns:['id'],
        where:serverIdentity?'server_id=? AND deleted_at IS NULL':'id=? AND deleted_at IS NULL',
        whereArgs:[id],limit:2);
    if(rows.length>1)throw StateError('记录身份映射异常');
    return rows.isEmpty?null:rows.single['id'] as int;
  });

  // Record relationships always use local SQLite IDs, never the public
  // TagRepository's server-ID projection in Cloud mode.
  Future<List<ObservationTag>> tagChoices() => _read(() async {
    final db=await _database();
    final rows=await db.query('tags',columns:['id','name','color'],orderBy:'name ASC,id ASC');
    return rows.map((r)=>ObservationTag(id:r['id'] as int,name:r['name'] as String,
        icon:'',color:r['color'] as String? ?? '#0075de')).toList();
  });

  /// Review uses output occurrence dates and overlapping summary ranges.
  /// This predicate is also used for the review lookup, never for legacy
  /// calendar/search (which place summaries on their start date).
  static String _reviewMembership(RecordKind kind) =>
      kind == RecordKind.output
          ? 'r.occurred_date BETWEEN ? AND ?'
          : 'r.period_end >= ? AND r.period_start <= ?';

  /// Local authority only; a Cloud Cache total is not a server-confirmed
  /// period total, even if its initial pull once succeeded.
  Future<({int outputs,int summaries})> reviewCounts(String startDay,String endDay) =>
      _read(() async {
    if(!isLocal||!validRecordDay(startDay)||!validRecordDay(endDay)||
        startDay.compareTo(endDay)>0) invalidRecord();
    final db=await _database();
    final rows=await db.rawQuery(
      'SELECT '
      '(SELECT COUNT(*) FROM output_records r WHERE r.deleted_at IS NULL AND ${_reviewMembership(RecordKind.output)}) AS outputs, '
      '(SELECT COUNT(*) FROM summary_records r WHERE r.deleted_at IS NULL AND ${_reviewMembership(RecordKind.summary)}) AS summaries',
      [startDay,endDay,startDay,endDay]);
    return (outputs:rows.single['outputs'] as int,summaries:rows.single['summaries'] as int);
  });

  /// Day membership is based on the recorded day/period start, not created_at.
  /// Count is independent of the bounded display result.
  Future<({List<Map<String,Object?>> rows,int outputCount,int total})> dayFacts(String day,
      {int limit=100}) => _read(() async {
    if(!validRecordDay(day)||limit<1||limit>200)invalidRecord();
    if(!await cacheInitialized())throw StateError('记录缓存尚未初始化');
    final db=await _database();
    return db.transaction((txn) async {
      final rows=await txn.rawQuery("""
        SELECT r.id,'output' AS kind,r.title,r.occurred_at AS instant,r.sync_status,
          t.name AS type_name,s.name AS source_name
        FROM output_records r JOIN record_types t ON t.id=r.type_id
          LEFT JOIN record_sources s ON s.id=r.source_id
        WHERE r.deleted_at IS NULL AND r.occurred_date=?
        UNION ALL
        SELECT r.id,'summary' AS kind,r.title,
          r.recorded_at AS instant,
          r.sync_status,t.name,s.name
        FROM summary_records r JOIN record_types t ON t.id=r.type_id
          LEFT JOIN record_sources s ON s.id=r.source_id
        WHERE r.deleted_at IS NULL AND r.period_start=?
        ORDER BY instant DESC,kind,id DESC LIMIT ?
      """,[day,day,limit]);
      final outputs=Sqflite.firstIntValue(await txn.rawQuery(
        'SELECT COUNT(*) FROM output_records WHERE deleted_at IS NULL AND occurred_date=?',[day]))!;
      final summaries=Sqflite.firstIntValue(await txn.rawQuery(
        'SELECT COUNT(*) FROM summary_records WHERE deleted_at IS NULL AND period_start=?',[day]))!;
      return (rows:rows,outputCount:outputs,total:outputs+summaries);
    });
  });

  /// Search only the current account's visible projection. Date membership
  /// follows dayFacts: an output's occurrence day or a summary's period start.
  /// Search pages use a stable (day,id) cursor within each kind.
  /// An unbounded projection is allowed only for a finite calendar range.
  Future<RecordLookupResult> lookup({
    String? query, String? startDay, String? endDay,
    RecordKind? onlyKind, String? beforeDay, int? beforeId, int? limit = 20,
    bool intersectSummaries = false,
  }) => _read(() async {
    final keyword = query?.trim();
    final dateRange = startDay != null && endDay != null;
    final cursor = beforeDay != null && beforeId != null;
    if ((limit == null && !dateRange) ||
        (limit != null && (limit < 1 || limit > 1000)) ||
        ((startDay != null || endDay != null) &&
          (!dateRange || !validRecordDay(startDay!) ||
            !validRecordDay(endDay!) || startDay!.compareTo(endDay!) > 0)) ||
        ((beforeDay != null || beforeId != null) &&
          (!cursor || onlyKind == null || !validRecordDay(beforeDay!) ||
            beforeId! <= 0)) ||
        (intersectSummaries && !dateRange) ||
        (!dateRange && (keyword == null || keyword.isEmpty))) {
      invalidRecord();
    }
    if (!await cacheInitialized()) throw StateError('记录缓存尚未初始化');
    final db = await _database();
    return db.transaction((txn) async {
      final rows = <RecordListItem>[];
      final incomplete = <RecordKind>{};
      for (final kind in RecordKind.values.where((k) => onlyKind == null || k == onlyKind)) {
        final table = CloudRecordIntentStore.table(kind);
        final tags = CloudRecordIntentStore.tagTable(kind);
        final output = kind == RecordKind.output;
        final date = output ? 'occurred_date' : 'period_start';
        final instant = output ? 'occurred_at' : 'recorded_at';
        final body = output ? 'description' : 'content_markdown';
        final where = <String>['r.deleted_at IS NULL'];
        final args = <Object?>[];
        if (dateRange) {
          where.add(intersectSummaries ? _reviewMembership(kind) : 'r.$date BETWEEN ? AND ?');
          args.addAll([startDay, endDay]);
        }
        if (cursor) {
          where.add('(r.$date < ? OR (r.$date = ? AND r.id < ?))');
          args.addAll([beforeDay, beforeDay, beforeId]);
        }
        if (keyword != null && keyword.isNotEmpty) {
          final fields = ['r.title', 'r.$body', 'r.local_note', 't.name', 's.name'];
          final matches = [
            for (final field in fields) "instr(lower(coalesce($field,'')),lower(?)) > 0",
            "EXISTS (SELECT 1 FROM $tags rt JOIN tags tag ON tag.id=rt.tag_id "
                "WHERE rt.record_id=r.id AND instr(lower(tag.name),lower(?)) > 0)",
          ];
          where.add('(${matches.join(' OR ')})');
          args.addAll(List.filled(matches.length, keyword));
        }
        final found = await txn.rawQuery(
          'SELECT r.id,r.title,r.$date AS day,r.$instant AS instant,r.sync_status,r.source_id,'
          't.name AS type_name,s.name AS source_name '
          'FROM $table r JOIN record_types t ON t.id=r.type_id '
          'LEFT JOIN record_sources s ON s.id=r.source_id '
          'WHERE ${where.join(' AND ')} ORDER BY r.$date DESC,r.id DESC'
          '${limit == null ? '' : ' LIMIT ?'}',
          [...args, if (limit != null) limit + 1],
        );
        if (limit != null && found.length > limit) incomplete.add(kind);
        for (final row in limit == null ? found : found.take(limit)) {
          rows.add((
            kind: kind, id: row['id'] as int, scope: scope,
            title: row['title'] as String, day: row['day'] as String,
            instant: row['instant'] as String? ?? '',
            typeName: row['type_name'] as String,
            sourceName: row['source_id'] == null ? '手动记录'
                : row['source_name'] as String? ?? '来源未确认',
            syncStatus: row['sync_status'] as String,
          ));
        }
      }
      return (rows: rows, incomplete: incomplete);
    });
  });

  Future<Map<String,Object?>> get(RecordKind kind,int id) => _read(() async {
    if (isLocal) return _local!.get(kind,id);
    final store = _cloud!;
    return store.db.transaction((txn) async {
      final row = await CloudRecordIntentStore.row(txn,CloudRecordIntentStore.table(kind),id);
      if (row['deleted_at'] != null) throw const RecordException(RecordFailure.notFound);
      final tags = await txn.query(CloudRecordIntentStore.tagTable(kind),
          columns:['tag_id'],where:'record_id = ?',whereArgs:[id],orderBy:'tag_id ASC');
      final visible = Map<String,Object?>.of(row)..remove('request_fingerprint');
      return {...visible,'tag_ids':tags.map((tag)=>tag['tag_id'] as int).toList()};
    });
  });

  Future<List<Map<String,Object?>>> listLinks(RecordKind kind,int id) => _read(() async {
    if (isLocal) return _local!.listLinks(kind,id);
    return _cloud!.db.transaction((txn) async {
      final row = await CloudRecordIntentStore.row(txn,CloudRecordIntentStore.table(kind),id);
      if (row['deleted_at'] != null) throw const RecordException(RecordFailure.notFound);
      final links=await txn.query('cloud_record_links',
          where:'record_kind = ? AND record_id = ?',whereArgs:[kind.name,id],
          orderBy:'target_kind ASC,target_server_id ASC',limit:65);
      if(links.length>64)throw const RecordException(RecordFailure.conflict);
      return [
        for(final link in links)
          {'kind':link['target_kind'],'id':link['target_server_id'],
            'available':link['available']==1,'id_namespace':'server'},
      ];
    });
  });

  Future<Map<String,dynamic>?> pendingFor(RecordKind kind,int id) =>
      _read(() async => isLocal ? null : await _cloud!.pendingFor(kind,id));

  Future<List<Map<String,Object?>>> pending() =>
      _read(() async => isLocal ? <Map<String,Object?>>[] : await _cloud!.pending());

  /// UI can request synchronization through the existing single-flight
  /// coordinator, not a second transport. A queued result is still queued.
  Future<bool> sync() async {
    await _valid();
    if(isLocal)return true;
    final result=await CloudSyncCoordinator().syncNow();
    await _valid();
    return result;
  }

  Future<RecordMutationResult> _queued(int id) async {
    await _valid();
    await CloudSyncCoordinator().refreshStandalonePendingCount();
    await _valid();
    DataChangeEvents().publish(DataChangeDomain.records);
    return (localId:id,queued:true);
  }

  Future<RecordMutationResult> createManual(RecordKind kind,String requestId,RecordDraft draft) async {
    await _valid();
    if(isLocal){
      final result=await DataChangeEvents().afterLocalWrite(() => _local!.createManual(kind,requestId,draft), domain: DataChangeDomain.records);
      return (localId:result['id'] as int,queued:false);
    }
    return _queued(await _cloud!.createPending(kind,requestId,draft));
  }

  Future<RecordMutationResult> editManual(RecordKind kind,int id,int expected,RecordDraft draft) async {
    await _valid();
    if(isLocal){
      await DataChangeEvents().afterLocalWrite(() => _local!.editManual(kind,id,expected,draft), domain: DataChangeDomain.records);
      return (localId:id,queued:false);
    }
    await _cloud!.editManualPending(kind,id,expected,draft);
    return _queued(id);
  }

  Future<RecordMutationResult> editSupplement(RecordKind kind,int id,int expected,
      {required String note,required List<int> tagIds}) async {
    await _valid();
    if(isLocal){
      await DataChangeEvents().afterLocalWrite(() => _local!.editSupplement(kind,id,expected,note:note,tagIds:tagIds), domain: DataChangeDomain.records);
      return (localId:id,queued:false);
    }
    await _cloud!.supplementPending(kind,id,expected,note:note,tagIds:tagIds);
    return _queued(id);
  }

  Future<RecordMutationResult> setDeleted(RecordKind kind,int id,
      {required int localRevision,required int sourceRevision,required bool deleted}) async {
    await _valid();
    if(isLocal){
      await DataChangeEvents().afterLocalWrite(() => _local!.setDeleted(kind,id,localRevision:localRevision,
          sourceRevision:sourceRevision,deleted:deleted), domain: DataChangeDomain.records);
      return (localId:id,queued:false);
    }
    await _cloud!.setDeletedPending(kind,id,localRevision,sourceRevision,deleted:deleted);
    return _queued(id);
  }

  /// Cloud targets default to local IDs, except sessions. Existing link
  /// projections carry server IDs; pass targetIsServer explicitly to detach.
  Future<RecordMutationResult> setLink(RecordKind kind,int id,int expected,
      String targetKind,int targetId,{required bool attached,bool targetIsServer=false}) async {
    await _valid();
    if(isLocal){
      if(targetIsServer)invalidRecord();
      await DataChangeEvents().afterLocalWrite(() => _local!.setLink(kind,id,expected,targetKind,targetId,attached:attached), domain: DataChangeDomain.records);
      return (localId:id,queued:false);
    }
    await _cloud!.linkPending(kind,id,expected,targetKind,targetId,
        attached:attached,targetIsServer:targetIsServer);
    return _queued(id);
  }

  Future<void> resetCloudProjection({required bool confirmed}) async {
    await _valid();
    if(isLocal)throw StateError('本地数据不能作为云端缓存重置');
    await CloudSyncCoordinator().resetRecordCache(confirmed:confirmed);
    await _valid();
  }

  Future<SyncReconciliationReport> reconcileSent() async {
    await _valid();
    if(isLocal)throw StateError('本地模式没有云端待核对操作');
    final result=await CloudSyncCoordinator().reconcileSentRecords();
    await _valid();
    return result;
  }

  Future<void> discardRejected(RecordKind kind,int id,{required bool confirmed}) async {
    await _valid();
    if(isLocal)throw StateError('本地模式没有云端待处理操作');
    await _cloud!.discardRejected(kind,id,confirmed:confirmed);
    await CloudSyncCoordinator().refreshStandalonePendingCount();
  }

  Future<RecordConfigSaveResult> saveType({required RecordKind kind,required String name,
      int id=0,int expected=0,String icon='',String color='',int sortOrder=0,bool disabled=false}) async {
    await _valid();
    if(isLocal){
      final result=await DataChangeEvents().afterLocalWrite(() => _local!.saveType(kind:kind,name:name,id:id,expected:expected,
          icon:icon,color:color,sortOrder:sortOrder,disabled:disabled), domain: DataChangeDomain.records);
      return (localId:result['id'] as int,serverId:null,
          revision:result['revision'] as int,cacheReady:true);
    }
    return CloudRecordConfigApi(_cloud!).saveType(kind:kind,name:name,id:id,
        expected:expected,icon:icon,color:color,sortOrder:sortOrder,disabled:disabled);
  }

  Future<RecordConfigSaveResult> saveSource({required String name,
      int id=0,int expected=0,bool disabled=false}) async {
    await _valid();
    if(isLocal){
      final result=await DataChangeEvents().afterLocalWrite(() => _local!.saveSource(name:name,id:id,expected:expected,disabled:disabled), domain: DataChangeDomain.records);
      return (localId:result['id'] as int,serverId:null,
          revision:result['revision'] as int,cacheReady:true);
    }
    return CloudRecordConfigApi(_cloud!).saveSource(name:name,id:id,
        expected:expected,disabled:disabled);
  }

  Future<List<Map<String,dynamic>>> readRemoteConfiguration({RecordKind? kind}) async {
    await _valid();
    if(isLocal)throw StateError('本地模式没有云端配置');
    return CloudRecordConfigApi(_cloud!).readRemote(kind:kind);
  }
}
