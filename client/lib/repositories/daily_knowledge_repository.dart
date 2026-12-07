import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import '../db/local_db.dart';
import '../models/daily_knowledge.dart';
import '../models/record_draft.dart';
import '../services/api_service.dart';
import '../services/auth_service.dart';
import '../services/data_mode_manager.dart';
import '../services/data_change_events.dart';
import '../services/http_util.dart';

class KnowledgeConflict implements Exception {
  const KnowledgeConflict();
}
class KnowledgeUnconfirmed implements Exception {
  const KnowledgeUnconfirmed();
}

/// Repository captures the account and mode generation; Cloud state is online
/// authoritative and never falls through to the Local database.
abstract class DailyKnowledgeRepository {
  static Future<DailyKnowledgeRepository> open() async {
    final mode = DataModeManager();
    final generation = mode.generation;
    if (mode.isLocal) return _LocalKnowledge(generation, await LocalDb().database);
    final account = (await AuthService.getUser())?.id;
    if (account == null || account <= 0 || mode.isLocal || mode.generation != generation) {
      throw StateError('账号或数据模式不可用');
    }
    return _CloudKnowledge(generation, account, ApiService.baseUrl);
  }

  @visibleForTesting
  static DailyKnowledgeRepository localForTest(Database db) =>
      _LocalKnowledge(DataModeManager().generation, db, valid: () => true);

  bool get isLocal;
  Future<void> verify();
  Future<List<DailyKnowledgeItem>> list(String day, {String view = 'queue', int? beforeId});
  Future<DailyKnowledgeItem> get(int id, String day);
  Future<DailyKnowledgeItem> change(DailyKnowledgeChange value);
  Future<void> ingest(DailyKnowledgeDraft draft);
}

void _queryCheck(String day, String view, int? beforeId) {
  if (!validRecordDay(day) || !const ['queue','history','saved'].contains(view) ||
      (beforeId != null && (beforeId <= 0 || view == 'queue'))) {
    throw const FormatException('知识查询无效');
  }
}

class _LocalKnowledge implements DailyKnowledgeRepository {
  _LocalKnowledge(this.generation, this.db, {this.valid});
  final bool Function()? valid;
  final int generation;
  final Database db;

  @override
  bool get isLocal => true;

  @override
  Future<void> verify() async {
    if (!(valid?.call() ?? (DataModeManager().isLocal && DataModeManager().generation == generation))) {
      throw StateError('数据模式已变化');
    }
  }

  static const _select = "SELECT k.*, COALESCE(d.decision, '') AS decision "
      'FROM daily_knowledge_items k LEFT JOIN daily_knowledge_decisions d '
      'ON d.item_id = k.id AND d.day = ? WHERE k.publish_day <= ?';

  Future<DailyKnowledgeItem> _get(DatabaseExecutor exec, int id, String day) async {
    final rows = await exec.rawQuery('$_select AND k.id = ? LIMIT 1', [day, day, id]);
    if (rows.length != 1) throw const KnowledgeConflict();
    return DailyKnowledgeItem.parse(rows.single);
  }

  @override
  Future<List<DailyKnowledgeItem>> list(String day, {String view = 'queue', int? beforeId}) async {
    _queryCheck(day, view, beforeId);
    await verify();
    final sql = StringBuffer(_select);
    final args = <Object?>[day, day];
    if (view == 'queue') {
      sql.write(' AND d.item_id IS NULL ORDER BY CASE WHEN k.publish_day = ? THEN 0 ELSE 1 END, (k.id * 37 + ?) % 1009, k.id');
      args.addAll([day, int.parse(day.replaceAll('-', ''))]);
    } else {
      if (view == 'saved') sql.write(' AND k.saved = 1');
      if (beforeId != null) { sql.write(' AND k.id < ?'); args.add(beforeId); }
      sql.write(' ORDER BY k.id DESC');
    }
    sql.write(' LIMIT 20');
    final rows = await db.rawQuery(sql.toString(), args);
    await verify();
    return rows.map(DailyKnowledgeItem.parse).toList();
  }

  @override
  Future<DailyKnowledgeItem> get(int id, String day) async {
    _queryCheck(day, 'history', null);
    await verify();
    final item = await _get(db, id, day);
    await verify();
    return item;
  }

  @override
  Future<void> ingest(DailyKnowledgeDraft draft) async {
    final data = DailyKnowledgeDraft.parse(draft.toJson()).toJson();
    await verify();
    await db.transaction((tx) async {
      await verify();
      await tx.insert('daily_knowledge_items', data, conflictAlgorithm: ConflictAlgorithm.ignore);
      final rows = await tx.query('daily_knowledge_items',
        where: 'source = ? AND external_id = ?',
        whereArgs: [draft.source, draft.externalId]);
      if (rows.length != 1 || !data.entries.every((e) => rows.single[e.key] == e.value)) {
        throw const KnowledgeConflict();
      }
      await verify();
    });
    await verify();
    DataChangeEvents().publish(DataChangeDomain.dailyKnowledge);
  }

  @override
  Future<DailyKnowledgeItem> change(DailyKnowledgeChange value) async {
    await verify();
    final item = await db.transaction((tx) async {
      await verify();
      final prior = await _get(tx, value.prior.id, value.day);
      if (prior.revision != value.prior.revision) throw const KnowledgeConflict();
      if (value.matches(prior)) return prior;
      final changed = await tx.update('daily_knowledge_items',
        {'saved': value.saved ? 1 : 0, 'read': value.read ? 1 : 0, 'revision': prior.revision + 1},
        where: 'id = ? AND revision = ?', whereArgs: [prior.id, prior.revision]);
      if (changed != 1) throw const KnowledgeConflict();
      if (value.decision.isEmpty) {
        await tx.delete('daily_knowledge_decisions', where: 'item_id = ? AND day = ?',
          whereArgs: [prior.id, value.day]);
      } else {
        await tx.insert('daily_knowledge_decisions',
          {'item_id': prior.id, 'day': value.day, 'decision': value.decision},
          conflictAlgorithm: ConflictAlgorithm.replace);
      }
      final result = await _get(tx, prior.id, value.day);
      await verify();
      return result;
    });
    await verify();
    if (!value.unchanged) DataChangeEvents().publish(DataChangeDomain.dailyKnowledge);
    return item;
  }
}

class _CloudKnowledge implements DailyKnowledgeRepository {
  _CloudKnowledge(this.generation, this.account, this.base);
  final int generation, account;
  final String base;

  @override
  bool get isLocal => false;

  @override
  Future<void> verify() async {
    if (DataModeManager().isLocal || DataModeManager().generation != generation ||
        ApiService.baseUrl != base || (await AuthService.getUser())?.id != account ||
        DataModeManager().isLocal || DataModeManager().generation != generation) {
      throw StateError('账号或数据源已变化');
    }
  }

  Future<Object?> _request(String method, String suffix,
      {Map<String,String>? query, Map<String,Object?>? body}) async {
    await verify();
    ApiService.validateCloudEndpoint();
    final uri = Uri.parse('$base/daily-knowledge$suffix').replace(queryParameters: query);
    final headers = {...await ApiService.authHeaders(), 'X-Slowlight-Account-ID': '$account'};
    await verify();
    final auth = headers['Authorization'];
    if (auth == null || !auth.startsWith('Bearer ') ||
        AuthService.cloudAccountIdForToken(auth.substring(7)) != account) {
      throw StateError('登录已失效');
    }
    try {
      final response = method == 'GET'
        ? await HttpUtil.get(uri, headers: headers, expectedAccountId: account, timeout: ApiService.getTimeout)
        : await HttpUtil.put(uri, headers: headers, expectedAccountId: account,
            beforeSend: verify, timeout: ApiService.postTimeout, body: jsonEncode(body));
      await verify();
      if (response.statusCode == 409) throw const KnowledgeConflict();
      if (response.statusCode == 200 && response.headers['x-slowlight-account-id'] == '$account') {
        return jsonDecode(response.body);
      }
      if (method != 'GET' && response.statusCode >= 500) throw const KnowledgeUnconfirmed();
      throw StateError('知识请求未确认');
    } on KnowledgeConflict {
      rethrow;
    } catch (_) {
      if (method != 'GET') throw const KnowledgeUnconfirmed();
      rethrow;
    }
  }

  @override
  Future<List<DailyKnowledgeItem>> list(String day, {String view = 'queue', int? beforeId}) async {
    _queryCheck(day, view, beforeId);
    final raw = await _request('GET', '', query: {'day': day, 'view': view,
      if (beforeId != null) 'before_id': '$beforeId'});
    if (raw is! List || raw.length > 20) throw const FormatException('知识列表格式无效');
    final items = raw.map(DailyKnowledgeItem.parse).toList();
    if (items.map((item) => item.id).toSet().length != items.length ||
        items.any((item) => item.draft.publishDay.compareTo(day) > 0 ||
          (view == 'queue' && item.decision.isNotEmpty) ||
          (view == 'saved' && !item.saved) ||
          (beforeId != null && item.id >= beforeId))) {
      throw const FormatException('知识列表身份无效');
    }
    return items;
  }

  @override
  Future<DailyKnowledgeItem> get(int id, String day) async {
    _queryCheck(day, 'history', null);
    final item = DailyKnowledgeItem.parse(await _request('GET', '/$id', query: {'day': day}));
    if (item.id != id) throw const FormatException('知识身份无效');
    return item;
  }

  @override
  Future<DailyKnowledgeItem> change(DailyKnowledgeChange value) async {
    final raw = await _request('PUT', '/${value.prior.id}/state', body: value.toJson());
    try {
      final result = DailyKnowledgeItem.parse(raw);
      if (!value.confirms(result)) throw const KnowledgeUnconfirmed();
      return result;
    } catch (_) {
      throw const KnowledgeUnconfirmed();
    }
  }

  @override
  Future<void> ingest(DailyKnowledgeDraft draft) async {
    throw StateError('云端内容由外部授权接口推送');
  }
}
