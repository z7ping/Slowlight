import 'dart:convert';

import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart' as p;

import '../db/cloud_cache_db.dart';
import '../models/reflection_entry.dart';
import '../services/data_mode_manager.dart';
import '../services/data_change_events.dart';

/// Cloud Data Mode 下 Reflection / Observation 的追加型缓存。
///
/// Reflection 是第一方用户解释，离线时必须先落盘；待提交记录通过
/// sync_intents(reflections/create) 交给 CloudSyncCoordinator 补交 REST。
class CloudReflectionCacheRepository {
  final CloudCacheDb _cache = CloudCacheDb();

  Future<Database> _databaseFor(int? accountId) async {
    final db=await _cache.database;
    if(accountId!=null&&(_cache.currentAccountId!=accountId||
        p.basename(db.path)!='slowlight_cloud_cache_user_$accountId.db')){
      throw StateError('回应缓存账号已变化');
    }
    return db;
  }

  Future<ReflectionEntry> createPending({
    required String content,
    required String entryType,
    String? questionId,
    String? dimensionKey,
    required Map<String, dynamic> context,
    List<int> tagIds = const [],
    String? clientRequestId,
    int? expectedAccountId,
  }) async {
    final mode = DataModeManager();
    final generation = mode.generation;
    final db = await _databaseFor(expectedAccountId);
    final account = _cache.currentAccountId;
    final now = DateTime.now().toUtc().toIso8601String();
    late int localId;
    ReflectionEntry? existingPending;
    await db.transaction((txn) async {
      if((clientRequestId?.startsWith('period:')==true||clientRequestId?.startsWith('question:')==true)&&questionId!=null){
        final existing=await txn.query('reflections',
          where: 'question_id = ? AND entry_type = ? AND sync_status = ?' +
              (clientRequestId?.startsWith('question:')==true ? ' AND context_json LIKE ?' : ''),
          whereArgs:[questionId,entryType,'pending',if(clientRequestId?.startsWith('question:')==true) '%"question_day":"${context['question_day']}"%'],limit:1);
        if(existing.isNotEmpty){
          final entry=_fromRow(existing.first);
          if(entry.content!=content)throw StateError('已有待同步回应，请先核对');
          existingPending=entry;
          return;
        }
      }
      localId = await txn.insert('reflections', {
        'entry_type': entryType,
        'question_id': questionId,
        'dimension_key': dimensionKey,
        'content': content,
        'context_json': jsonEncode(context),
        'created_at': now,
        'updated_at': now,
        'sync_status': 'pending',
      });
      await txn.insert(
        'sync_intents',
        {
          'entity_type': 'reflections',
          'entity_local_id': localId,
          'intent': 'create',
          'value': jsonEncode({
            'tag_ids': tagIds,
            if (clientRequestId != null) 'client_request_id': clientRequestId,
          }),
          'created_at': now,
          'updated_at': now,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
    if(existingPending!=null)return existingPending!;
    if (mode.isCloud && mode.generation == generation && account != null &&
        _cache.currentAccountId == account && db.isOpen) {
      DataChangeEvents().publish(DataChangeDomain.workspace);
    }
    return ReflectionEntry(
      id: -localId,
      entryType: entryType,
      questionId: questionId,
      dimensionKey: dimensionKey,
      content: content,
      context: context,
      createdAt: DateTime.parse(now).toLocal(),
    );
  }

  Future<void> cacheRemote(Iterable<ReflectionEntry> entries,{int? expectedAccountId}) async {
    final db = await _databaseFor(expectedAccountId);
    await db.transaction((txn) async {
      for (final entry in entries) {
        if (entry.id <= 0) continue;
        final values = _remoteValues(entry);
        final existing = await txn.query(
          'reflections',
          columns: ['id','server_revision'],
          where: 'server_id = ?',
          whereArgs: [entry.id],
          limit: 1,
        );
        if (existing.isEmpty) {
          await txn.insert('reflections', values);
        } else if (!_newer(existing.first['server_revision'] as String?,entry.revision)) {
          await txn.update(
            'reflections',
            values,
            where: 'id = ?',
            whereArgs: [existing.first['id']],
          );
        }
      }
    });
  }

  static bool _newer(String? known,String? incoming){
    final a=known==null?null:DateTime.tryParse(known);
    final b=incoming==null?null:DateTime.tryParse(incoming);
    return a!=null&&(b==null||!a.isBefore(b));
  }

  Future<List<ReflectionEntry>> recent({int limit = 20}) async {
    final db = await _cache.database;
    final rows = await db.query(
      'reflections',
      orderBy: 'created_at DESC',
      limit: limit,
    );
    return rows.map(_fromRow).toList(growable: false);
  }

  /// Month-scoped cache reads are always account-scoped by CloudCacheDb.
  /// An offline result is not proof that all remote records are present.
  Future<List<ReflectionEntry>> month(DateTime start, DateTime end, {
    bool pendingOnly = false,
  }) async {
    final db = await _cache.database;
    final rows = await db.query(
      'reflections',
      where: pendingOnly
          ? "created_at >= ? AND created_at < ? AND sync_status = 'pending'"
          : 'created_at >= ? AND created_at < ?',
      whereArgs: [
        start.toUtc().toIso8601String(),
        end.toUtc().toIso8601String(),
      ],
      orderBy: 'created_at DESC, id DESC',
    );
    return rows.map(_fromRow).toList(growable: false);
  }

  /// Keyword matches in account-scoped cache (including unsynced facts).
  /// A cache result cannot prove remote search completeness.
  Future<List<ReflectionEntry>> searchContent(String query, {
    bool pendingOnly = false,
  }) async {
    final db = await _cache.database;
    final literal = query.toLowerCase()
        .replaceAll('!', '!!')
        .replaceAll('%', '!%')
        .replaceAll('_', '!_');
    final rows = await db.query(
      'reflections',
      where: pendingOnly
          ? "LOWER(content) LIKE ? ESCAPE '!' AND sync_status = 'pending'"
          : "LOWER(content) LIKE ? ESCAPE '!'",
      whereArgs: ['%$literal%'],
      orderBy: 'created_at DESC, id DESC',
      limit: 501,
    );
    return rows.map(_fromRow).toList(growable: false);
  }

  /// Local pending submissions remain visible even when the exact Cloud
  /// period lookup returns no confirmed record.
  Future<ReflectionEntry?> pendingByQuestionId(String questionId,{int? expectedAccountId,DateTime? start,DateTime? end,String? questionDay}) async {
    final db = await _databaseFor(expectedAccountId);
    final rows = await db.query(
      'reflections',
      where: 'question_id = ? AND entry_type = ? AND sync_status = ?' +
          (start!=null&&end!=null&&questionDay!=null?" AND (context_json LIKE ? OR (context_json NOT LIKE '%\"question_day\"%' AND created_at >= ? AND created_at < ?))":''),
      whereArgs: [questionId, 'reflection', 'pending',if(start!=null&&end!=null&&questionDay!=null)...['%"question_day":"$questionDay"%',start.toUtc().toIso8601String(),end.toUtc().toIso8601String()]],
      orderBy: 'created_at DESC, id DESC',
      limit: 1,
    );
    return rows.isEmpty ? null : _fromRow(rows.first);
  }

  Future<void> markCreateSynced(
    Database db,
    int localId,
    ReflectionEntry remote, {
    Map<String, Object?>? expectedIntent,
    Future<bool> Function()? valid,
  }) async {
    var values = _remoteValues(remote);
    await db.transaction((txn) async {
      if (valid != null && !await valid()) throw StateError('回应回执已过期');
      if (expectedIntent != null) {
        final intents = await txn.query('sync_intents',
            where: 'entity_type = ? AND entity_local_id = ? AND intent = ?',
            whereArgs: ['reflections', localId, 'create'], limit: 1);
        if (intents.isEmpty || !const ['value', 'updated_at', 'created_at']
            .every((key) => intents.single[key] == expectedIntent[key])) {
          throw StateError('待补交回应意图已变化');
        }
      }
      final current=await txn.query('reflections',columns:['server_id','content','question_id','entry_type'],
        where:'id = ?',whereArgs:[localId],limit:1);
      if(current.isEmpty||
          (current.single['server_id']!=null&&current.single['server_id']!=remote.id)||
          !remote.acceptsCreationContent(current.single['content'] as String)||
          (current.single['question_id']??'')!=(remote.questionId??'')||
          current.single['entry_type']!=remote.entryType){
        throw StateError('待补交回应已变化');
      }
      final duplicates=await txn.query('reflections',where:"server_id = ? AND id != ? AND sync_status = 'synced'",whereArgs:[remote.id,localId],limit:1);
      if(duplicates.isNotEmpty&&_newer(duplicates.single['server_revision'] as String?,remote.revision)){
        values=Map<String,Object?>.of(duplicates.single)..remove('id');
      }
      // A read may cache the remote row before the pending POST replay ACK.
      // Consolidate the already-confirmed duplicate before assigning server_id.
      await txn.delete('reflections',
        where:"server_id = ? AND id != ? AND sync_status = 'synced'",
        whereArgs:[remote.id,localId]);
      await txn.update(
        'reflections',
        values,
        where: 'id = ?',
        whereArgs: [localId],
      );
      await txn.delete(
        'sync_intents',
        where: 'entity_type = ? AND entity_local_id = ? AND intent = ?',
        whereArgs: ['reflections', localId, 'create'],
      );
      if (valid != null && !await valid()) throw StateError('回应回执已过期');
    });
  }

  Map<String, Object?> _remoteValues(ReflectionEntry entry) => {
        'server_id': entry.id,
        'entry_type': entry.entryType,
        'question_id': entry.questionId,
        'dimension_key': entry.dimensionKey,
        'content': entry.content,
        'context_json': jsonEncode(entry.context),
        'created_at': entry.createdAt.toUtc().toIso8601String(),
        'updated_at': DateTime.now().toUtc().toIso8601String(),
        'server_revision': entry.revision,
        'sync_status': 'synced',
      };

  ReflectionEntry _fromRow(Map<String, Object?> row) {
    Map<String, dynamic> context = const {};
    try {
      final decoded = jsonDecode(row['context_json']?.toString() ?? '{}');
      if (decoded is Map) context = Map<String, dynamic>.from(decoded);
    } catch (_) {}
    final localId = row['id'] as int;
    final serverId = row['server_id'] as int?;
    return ReflectionEntry(
      id: serverId ?? -localId,
      entryType: row['entry_type'] as String? ?? 'reflection',
      questionId: row['question_id'] as String?,
      dimensionKey: row['dimension_key'] as String?,
      content: row['content'] as String? ?? '',
      revision: row['server_revision'] as String?,
      context: context,
      createdAt: DateTime.tryParse(row['created_at']?.toString() ?? '')
              ?.toLocal() ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}
