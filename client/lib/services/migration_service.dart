import 'dart:math';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import '../db/local_db.dart';
import '../db/record_schema.dart';
import 'api_service.dart';
import 'auth_service.dart';
import 'local_migration_report_store.dart';
import '../repositories/migration_history_repository.dart';

class MigrationPlan {
  final Map<String, dynamic> snapshot;
  final Map<String, dynamic> preview;
  final String? authToken;

  const MigrationPlan({
    required this.snapshot,
    required this.preview,
    required this.authToken,
  });

  List<Map<String, dynamic>> get conflicts =>
      (preview['conflicts'] as List? ?? const [])
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();

  Map<String, dynamic> get counts {
    final counts = Map<String, dynamic>.from(preview['summary'] as Map);
    // The old wire format remains valid only when the captured domain is empty.
    if (!snapshot.containsKey('record_domain')) {
      for (final table in RecordSchema.migrationTables) {
        counts.putIfAbsent(table, () => 0);
      }
    }
    if (!snapshot.containsKey('observation_domain')) {
      for (final table in MigrationService.observationTables) {
        counts.putIfAbsent(table, () => 0);
      }
    }
    if (!snapshot.containsKey('fact_domain')) {
      for (final table in MigrationService.factTables) { counts.putIfAbsent(table, () => 0); }
    }
    return counts;
  }
}

class MigrationExecutionException implements Exception {
  final String message;
  final int localReportId;
  final bool outcomeUnknown;
  const MigrationExecutionException(
    this.message, this.localReportId, {required this.outcomeUnknown});
  @override
  String toString() => message;
}

class MigrationCoverageBlocked implements Exception {
  final Map<String, int> counts;
  const MigrationCoverageBlocked(this.counts);
  @override
  String toString() => '本机包含尚不支持迁移的数据：${counts.entries.map((e) => '${e.key} ${e.value} 条').join('、')}。本地数据全部保留，未提交迁移。';
}

/// 本地数据合并的客户端边界：先生成快照并请求只读预览，执行操作不在此阶段发生。
class MigrationService {
  static const _coreTables = [
    'lists', 'tags', 'system_tags', 'habits', 'tasks',
    'subtasks', 'habit_logs', 'sessions',
  ];

  // These real local data domains have no complete migration wire contract.
  // Never silently omit them from a supposedly complete Local → Cloud import.
  static const _unsupportedTables = <String, String>{
    'reminder_sessions': '电脑休息记录',
    'daily_knowledge_items': '每日一知',
    'daily_knowledge_decisions': '每日一知操作记录',
  };

  static const factTables = ['behavior_events','habit_occurrence_cancellations'];

  static Future<Map<String,dynamic>?> readFactDomain(DatabaseExecutor db, {required bool preserveCoreHistory}) async {
    final tables = (await db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table'"))
        .map((row) => row['name']).toSet();
    final events = tables.contains('behavior_events')
        ? await db.query('behavior_events',columns:['id','event_type','entity_type','entity_id','system_tag_id','duration_min','occurred_at','metadata','is_deleted','created_at'],orderBy:'id ASC')
        : <Map<String,Object?>>[];
    final exceptions = tables.contains('habit_occurrence_cancellations')
        ? await db.query('habit_occurrence_cancellations',orderBy:'habit_id ASC, occurrence_key ASC')
        : <Map<String,Object?>>[];
    if (!preserveCoreHistory && events.isEmpty && exceptions.isEmpty) return null;
    return {'version':1,'behavior_events':[
      for (final row in events) {...row,'is_deleted':row['is_deleted']==1},
    ],'habit_occurrence_cancellations':[
      for (final row in exceptions) {...row,'cancelled':row['cancelled']==1},
    ]};
  }

  static void requireFactCounts(Map<String,dynamic> snapshot,Object? rawCounts) {
    final domain = snapshot['fact_domain'];
    if (domain == null) return;
    if (domain is! Map || domain['version'] != 1 || rawCounts is! Map) {
      throw StateError('行为事件迁移协议未确认');
    }
    for (final table in factTables) {
      final rows=domain[table];
      if (rows is! List || rawCounts[table]!=rows.length) {
        throw StateError('云端未确认完整 $table 迁移范围');
      }
    }
  }

  static void requireFactReceipt(Map<String,dynamic> snapshot,Map rawMap,Object? created) {
    requireFactCounts(snapshot,created);
    final domain=snapshot['fact_domain'];
    if (domain is! Map) return;
    final events=rawMap['behavior_events'];
    requireExactMapping(domain['behavior_events'] as List,events);
    if (events is! Map || events.values.any((v)=>v is! int||v<=0)) {
      throw StateError('行为事件回执未确认');
    }
    final rows=domain['habit_occurrence_cancellations'] as List;
    final keys=rows.map((row){
      final r=row as Map;
      return '${r['habit_id']}:${r['occurrence_key']}';
    }).toSet();
    final exceptions=rawMap['habit_occurrence_cancellations'];
    if (keys.length!=rows.length||exceptions is! Map||exceptions.length!=keys.length||
      keys.any((k)=>exceptions[k] is! int||(exceptions[k] as int)<=0)) {
      throw StateError('排期例外回执未确认');
    }
  }

  static const observationTables = [
    'reflections', 'habit_tags', 'work_session_tags', 'reflection_tags',
  ];
  static const _observationOwners = {
    'habit_tags': 'habit_id', 'work_session_tags': 'work_session_id',
    'reflection_tags': 'reflection_id',
  };

  static Future<Map<String, dynamic>?> readObservationDomain(DatabaseExecutor db) async {
    final tables = (await db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table'"))
        .map((row) => row['name']).toSet();
    final domain = <String, dynamic>{'version': 1};
    var count = 0;
    for (final table in observationTables) {
      final owner = _observationOwners[table];
      final rows = tables.contains(table)
          ? await db.query(table, columns: owner == null
              ? ['id','entry_type','question_id','dimension_key','content','context_json','created_at','updated_at','deleted_at']
              : [owner,'tag_id'],
              orderBy: owner == null ? 'id ASC' : '$owner ASC, tag_id ASC')
          : <Map<String, Object?>>[];
      domain[table] = owner == null ? rows : [
        for (final row in rows) {'entity_id': row[owner], 'tag_id': row['tag_id']},
      ];
      count += rows.length;
    }
    return count == 0 ? null : domain;
  }

  static void requireObservationCounts(Map<String, dynamic> snapshot, Object? rawCounts) {
    final domain = snapshot['observation_domain'];
    if (domain == null) return;
    if (domain is! Map || domain['version'] != 1 || rawCounts is! Map) {
      throw StateError('反思与标签迁移协议未确认');
    }
    for (final table in observationTables) {
      final rows = domain[table];
      if (rows is! List || rawCounts[table] != rows.length) {
        throw StateError('云端未确认完整 $table 迁移范围');
      }
    }
  }

  static void requireObservationReceipt(Map<String, dynamic> snapshot, Map rawMap, Object? created) {
    requireObservationCounts(snapshot, created);
    final domain = snapshot['observation_domain'];
    if (domain is! Map) return;
    final rows = domain['reflections'] as List;
    final mapping = rawMap['reflections'];
    requireExactMapping(rows, mapping);
    if (mapping is! Map || mapping.values.any((v) => v is! int || v <= 0)) {
      throw StateError('反思迁移映射未确认');
    }
    final tags = rawMap['tags'];
    if (tags is! Map) throw StateError('标签迁移映射未确认');
    for (final table in _observationOwners.keys) {
      final links = domain[table] as List;
      final receipt = rawMap[table];
      if (receipt is! Map || receipt.length != links.length || links.any((row) {
        final link = row as Map;
        final expected = tags[link['tag_id'].toString()];
        return expected is! int || expected <= 0 ||
          receipt['${link['entity_id']}:${link['tag_id']}'] != expected;
      })) {
        throw StateError('云端未确认完整 $table 关联映射');
      }
    }
  }

  static Future<void> requireSupportedCoverage(DatabaseExecutor db) async {
    final tables = (await db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table'"))
        .map((row) => row['name']).toSet();
    final omitted = <String, int>{};
    for (final entry in _unsupportedTables.entries) {
      if (!tables.contains(entry.key)) continue;
      final count = (await db.rawQuery('SELECT COUNT(*) AS count FROM ${entry.key}')).single['count'];
      if (count is! int || count < 0) {
        throw StateError('本机迁移范围读取未确认');
      }
      if (count > 0) omitted[entry.value] = count;
    }
    if (omitted.isNotEmpty) throw MigrationCoverageBlocked(Map.unmodifiable(omitted));
  }

  static void requireCoreCounts(Map<String, dynamic> snapshot, Object? rawCounts) {
    if (rawCounts is! Map) throw StateError('云端迁移统计缺失');
    for (final table in _coreTables) {
      final rows = snapshot[table];
      if (rows is! List || rawCounts[table] != rows.length) {
        throw StateError('云端未确认完整 $table 迁移范围');
      }
    }
  }

  Future<Map<String, dynamic>> preview() async {
    return (await prepare()).preview;
  }

  /// Snapshot and preview must be obtained together, not rebuilt on submit.
  Future<MigrationPlan> prepare() async {
    final identity = await _cloudIdentity();
    final snapshot = await _snapshot();
    await _verifyCloudIdentity(identity);
    final preview = await ApiService.previewMigration(snapshot,
        expectedAccountId: identity.userId,
        beforeSend: () => _verifyCloudIdentity(identity));
    await _verifyCloudIdentity(identity);
    if (preview['can_execute'] != true) {
      throw StateError('云端未确认可执行迁移，请重新检查');
    }
    requireCoreCounts(snapshot, preview['summary']);
    requireObservationCounts(snapshot, preview['summary']);
    requireFactCounts(snapshot, preview['summary']);
    if (preview['preview_version'] is! String ||
        (preview['preview_version'] as String).isEmpty) {
      throw const FormatException('服务端迁移预览版本缺失，请升级服务端');
    }
    final plan = MigrationPlan(
      snapshot: snapshot,
      preview: preview,
      authToken: identity.token,
    );
    for (final entry in RecordSchema.migrationCounts(snapshot).entries) {
      if (plan.counts[entry.key] != entry.value) {
        throw const FormatException('云端未确认完整成果与总结迁移范围，请升级服务端');
      }
    }
    return plan;
  }

  /// Submit the exact preview snapshot and explicit choices.
  Future<Map<String, dynamic>> executePlan(
    MigrationPlan plan,
    Map<String, String> choices,
  ) async {
    if (plan.preview['can_execute'] != true) {
      throw StateError('当前预览未确认可执行迁移');
    }
    if (plan.authToken != await AuthService.getToken()) {
      throw StateError('云端账号已变化，请重新预览迁移');
    }
    final current = await _snapshot();
    if (jsonEncode(current) != jsonEncode(plan.snapshot)) {
      throw StateError('本机数据已变化，请重新预览迁移');
    }
    if (choices.length != plan.conflicts.length) {
      throw StateError('仍有冲突尚未处理');
    }
    final normalized = <Map<String, dynamic>>[];
    for (final conflict in plan.conflicts) {
      final entity = conflict['entity']?.toString() ?? '';
      final id = (conflict['local_id'] as num?)?.toInt();
      final key = '$entity:$id';
      final policy = choices[key];
      if (id == null || !const ['cloud', 'local', 'both'].contains(policy)) {
        throw StateError('迁移冲突选择不完整，请重新确认');
      }
      normalized.add({
        'entity': entity,
        'local_id': id,
        'policy': policy,
      });
    }
    final payload = Map<String, dynamic>.from(plan.snapshot)
      ..['preview_version'] = plan.preview['preview_version']
      ..['conflict_choices'] = normalized
      ..['conflict_policy'] = 'reject';
    return _executeSnapshot(payload, 'reject', expectedToken: plan.authToken!);
  }

  Future<Map<String, dynamic>?> latestReport() =>
      MigrationHistoryRepository().latest();

  Future<List<Map<String, dynamic>>> reports() =>
      MigrationHistoryRepository().all();

  @Deprecated('Use prepare() and executePlan() to guarantee preview safety.')
  Future<Map<String, dynamic>> execute(
      {String conflictPolicy = 'reject'}) async {
    throw StateError('必须先预览并确认迁移，禁止直接执行全量上传');
  }

  /// 只重放本机留痕中的失败快照；成功或云端审计记录不具备重试资格。
  Future<Map<String, dynamic>> retryLocalReport(int reportID) async {
    // Historical callers must use the read-only receipt check too.
    return recoverReport(reportID);
  }

  // Recovery is safe only for the same cloud account. Legacy report rows
  // without a stored account must not map another user's remote IDs locally.
  static void requireRecoveryAccount(int? recordedId, int? currentId) {
    if (recordedId == null || recordedId <= 0) {
      throw StateError('旧迁移记录缺少原云端账号，不能自动恢复 ID 映射');
    }
    if (currentId == null || currentId <= 0 || currentId != recordedId) {
      throw StateError('当前云端账号与原迁移账号不同，请切回原账号核对');
    }
  }

  Future<({String token, int userId})> _cloudIdentity() async {
    final token = await AuthService.getToken();
    final user = await AuthService.getUser();
    if (token == null || token.startsWith('local:') ||
        user == null || user.id <= 0 ||
        AuthService.cloudAccountIdForToken(token) != user.id) {
      throw StateError('云端账号未确认，请先登录原云端账号');
    }
    return (token: token, userId: user.id);
  }

  Future<void> _verifyCloudIdentity(
      ({String token, int userId}) expected) async {
    final current = await _cloudIdentity();
    requireRecoveryAccount(expected.userId, current.userId);
    if (current.token != expected.token) {
      throw StateError('云端登录凭据已变化，请重新核对迁移回执');
    }
  }

  Future<Map<String, dynamic>> _executeSnapshot(
      Map<String, dynamic> snapshot, String conflictPolicy,
      {required String expectedToken}) async {
    final identity = await _cloudIdentity();
    if (identity.token != expectedToken) {
      throw StateError('云端账号已变化，请重新预览迁移');
    }
    snapshot['conflict_policy'] = conflictPolicy;
    final store = LocalMigrationReportStore();
    final localID = await store.start(
      snapshot, conflictPolicy, cloudAccountId: identity.userId,
    );
    try {
      await _verifyCloudIdentity(identity);
      final result = await ApiService.executeMigration(snapshot,
          expectedAccountId: identity.userId,
          beforeSend: () => _verifyCloudIdentity(identity));
      // If another login was used mid-request, the remote commit may have
      // succeeded; retain the receipt as unknown but never apply its ID map.
      await _verifyCloudIdentity(identity);
      _verifyReceiptOwner(result, identity.userId);
      _verifyIdMap(snapshot, result['id_map'], result['created']);
      await _applyIdMap(snapshot, result['id_map'],
          verifyIdentity: () => _verifyCloudIdentity(identity),
          acknowledge: (txn) => store.succeedInTransaction(txn, localID, result,
              expectedAccountId: identity.userId));
      return result;
    } on MigrationCommitRejected catch (error) {
      await store.fail(localID, error);
      // HTTP 409 definitively rejected this submission, no success is claimed.
      throw StateError('迁移已被服务端安全拒绝：$error。请重新扫描。');
    } catch (error) {
      await store.fail(localID, error);
      throw MigrationExecutionException(
        '迁移执行结果需要核对，请在迁移记录中检查回执并恢复映射。错误：$error',
        localID,
        outcomeUnknown: true,
      );
    }
  }

  /// Query the receipt without re-executing an import, then restore local IDs.
  Future<Map<String, dynamic>> recoverReport(int localReportId) async {
    final store = LocalMigrationReportStore();
    final pending = await store.retryRecord(localReportId);
    if (pending == null) {
      throw StateError('没有可恢复的迁移快照，或迁移记录已经完成');
    }
    final identity = await _cloudIdentity();
    requireRecoveryAccount(pending.cloudAccountId, identity.userId);
    final snapshot = pending.snapshot;
    final result = await ApiService.recoverMigration(snapshot,
        expectedAccountId: identity.userId,
        beforeSend: () => _verifyCloudIdentity(identity));
    await _verifyCloudIdentity(identity);
    _verifyReceiptOwner(result, identity.userId);
    _verifyIdMap(snapshot, result['id_map'], result['created']);
    await _applyIdMap(snapshot, result['id_map'],
        verifyIdentity: () => _verifyCloudIdentity(identity),
        acknowledge: (txn) => store.succeedInTransaction(txn, localReportId, result,
            expectedAccountId: identity.userId));
    return result;
  }

  static void _verifyReceiptOwner(Map<String, dynamic> result, int accountId) {
    final report = result['report'];
    if (report is! Map || report['user_id'] != accountId) {
      throw StateError('迁移回执缺少原账号身份，禁止恢复映射');
    }
  }

  /// Validate exact mapping keys. A remote receipt cannot authorize writes
  /// to local IDs outside the confirmed snapshot.
  static void requireExactMapping(List entries, Object? mapping) {
    final ids = entries.map((item) {
      if (item is! Map || item['id'] is! int || (item['id'] as int) <= 0) {
        throw StateError('迁移快照记录身份无效');
      }
      return item['id'].toString();
    }).toSet();
    if (ids.length != entries.length ||
        (mapping is! Map && ids.isNotEmpty) ||
        (mapping is Map && (mapping.length != ids.length ||
            mapping.keys.any((key) => !ids.contains(key.toString()))))) {
      throw StateError('迁移回执映射范围与原快照不一致');
    }
  }

  /// A 200 response with a partial mapping must not be reported as a successful import.
  void _verifyIdMap(Map<String, dynamic> snapshot, Object? rawMap, Object? created) {
    if (rawMap is! Map) {
      throw StateError('云端未返回可恢复的迁移 ID 映射');
    }
    requireCoreCounts(snapshot, created);
    requireObservationReceipt(snapshot, rawMap, created);
    requireFactReceipt(snapshot, rawMap, created);
    for (final table in _coreTables) {
      final entries = snapshot[table] as List? ?? const [];
      final mapping = rawMap[table];
      requireExactMapping(entries, mapping);
      if (entries.isNotEmpty && mapping is! Map) {
        throw StateError('云端缺少 $table 的迁移映射');
      }
      for (final item in entries) {
        if (item is! Map) continue;
        final id = item['id']?.toString();
        if (id == null || id.isEmpty) continue;
        final value = mapping is Map ? mapping[id] : null;
        final remote = value is num ? value.toInt() : int.tryParse('$value');
        if (remote == null || remote <= 0) {
          throw StateError('云端未确认 $table 记录 $id 的迁移结果');
        }
      }
    }
    final hierarchy = snapshot['task_hierarchy'];
    if (hierarchy is Map) {
      final links = hierarchy['links'] as List;
      final aliases = [
        for (final link in links)
          if ((link as Map)['legacy_subtask_id'] != null)
            {'id': link['legacy_subtask_id']},
      ];
      requireExactMapping(aliases, rawMap['hierarchy_aliases']);
    }
    final domain = snapshot['record_domain'];
    if (domain is Map) {
      if (created is! Map) throw StateError('云端未返回成果与总结迁移结果');
      for (final entry in RecordSchema.migrationCounts(snapshot).entries) {
        if (created[entry.key] != entry.value) {
          throw StateError('云端未确认完整 ${entry.key} 迁移结果');
        }
      }
      for (final table in RecordSchema.migrationPrimaryTables) {
        final rows = domain[table] as List;
        final map = rawMap[table];
        if (map is! Map || map.length != rows.length) {
          throw StateError('云端缺少完整 $table 映射');
        }
        for (final row in rows) {
          final id = (row as Map)['id'].toString();
          final remote = map[id];
          if (remote is! int || remote <= 0) {
            throw StateError('云端未确认 $table 记录 $id');
          }
        }
      }
      final aliases = domain['tag_aliases'] as List;
      final aliasMap = rawMap['tag_aliases'];
      final tags = rawMap['tags'];
      if (aliasMap is! Map || aliasMap.length != aliases.length || tags is! Map ||
          aliases.any((row) {
            final alias = row as Map;
            return aliasMap[alias['system_tag_id'].toString()] !=
                tags[alias['tag_id'].toString()];
          })) {
        throw StateError('云端未确认统一标签身份映射');
      }
      final unavailable = rawMap['unavailable_targets'];
      final missing = (domain['record_links'] as List).where(
          (row) => (row as Map)['target_unavailable'] == true).map((row) {
        final link = row as Map;
        return '${link['target_kind']}:${link['target_id']}';
      }).toSet();
      if (unavailable is! Map || unavailable.length != missing.length ||
          missing.any((key) => unavailable[key] is! int ||
              (unavailable[key] as int) <= 0)) {
        throw StateError('云端未确认失效关联映射');
      }
    }
  }

  Future<void> _applyIdMap(Map<String, dynamic> snapshot, Object? rawMap,
      {required Future<void> Function() verifyIdentity,
      required Future<void> Function(Transaction) acknowledge}) async {
    if (rawMap is! Map) throw StateError('迁移映射缺失');
    final tables = {
      'lists': 'lists',
      'tags': 'tags',
      'system_tags': 'system_tags',
      'habits': 'habits',
      'tasks': 'tasks',
      'subtasks': 'subtasks',
      'habit_logs': 'habit_logs',
      if (snapshot.containsKey('observation_domain')) 'reflections': 'reflections',
      for (final table in RecordSchema.migrationPrimaryTables) table: table,
    };
    final db = await LocalDb().database;
    await db.transaction((txn) async {
      await verifyIdentity();
      final prefs = await SharedPreferences.getInstance();
      final source = prefs.getString('slowlight_migration_source_id');
      if (source == null || source != snapshot['source_id']) {
        throw StateError('本机迁移来源已变化，保留回执待人工核对');
      }
      final current = await _readSnapshot(txn, source);
      // Never attach a receipt to different local data after the preview.
      final original = Map<String, dynamic>.from(snapshot)
        ..remove('preview_version')..remove('conflict_choices')..remove('conflict_policy');
      if (jsonEncode(current) != jsonEncode(original)) {
        throw StateError('本机数据已变化，保留原迁移回执待人工核对');
      }
      for (final entry in tables.entries) {
        final rawEntries = rawMap[entry.key];
        if (rawEntries is! Map) continue;
        for (final mapping in rawEntries.entries) {
          final localID = int.tryParse(mapping.key.toString());
          final serverID = mapping.value is num
              ? (mapping.value as num).toInt()
              : int.tryParse(mapping.value.toString());
          if (localID == null || serverID == null) continue;
          final changed = await txn.update(entry.value, {'server_id': serverID},
              where: 'id = ? AND (server_id IS NULL OR server_id = ?)',
              whereArgs: [localID, serverID]);
          if (changed != 1) {
            throw StateError('本机记录身份已变化，未应用迁移映射');
          }
        }
      }
      final aliases = rawMap['hierarchy_aliases'];
      if (aliases is Map) {
        for (final mapping in aliases.entries) {
          final localID = int.tryParse(mapping.key.toString());
          final serverID = mapping.value;
          if (localID == null || serverID is! int || serverID <= 0) {
            throw StateError('历史子任务别名回执无效');
          }
          final old = await txn.query('subtasks', columns: ['id', 'server_id'],
              where: 'id = ?', whereArgs: [localID], limit: 1);
          // New Task children have an alias but no old source row. Never
          // invent a source row or replace the local Task alias.
          if (old.isEmpty) continue;
          if (old.single['server_id'] != null && old.single['server_id'] != serverID) {
            throw StateError('历史子任务别名映射已变化');
          }
          await txn.update('subtasks', {'server_id': serverID},
              where: 'id = ?', whereArgs: [localID]);
        }
      }
      await acknowledge(txn);
      await verifyIdentity();
    });
  }

  Future<Map<String, dynamic>> _snapshot() async {
    final prefs = await SharedPreferences.getInstance();
    var sourceID = prefs.getString('slowlight_migration_source_id');
    if (sourceID == null || sourceID.isEmpty) {
      final secureRandom = Random.secure();
      sourceID = List.generate(
        16, (_) => secureRandom.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      if (!await prefs.setString('slowlight_migration_source_id', sourceID)) {
        throw StateError('迁移来源标识持久化失败');
      }
    }
    final db = await LocalDb().database;
    return db.transaction((txn) => _readSnapshot(txn, sourceID!));
  }

  Future<Map<String, dynamic>> _readSnapshot(Transaction txn, String sourceID) async {
      await requireSupportedCoverage(txn);
      final lists = await txn.query('lists', where: 'deleted_at IS NULL', orderBy: 'id ASC');
      final tags = await txn.query('tags', orderBy: 'id ASC');
      final systemTags = await txn.query('system_tags', orderBy: 'id ASC');
      final habits = await txn.query('habits', where: 'deleted_at IS NULL', orderBy: 'id ASC');
      final tasks = await txn.query('tasks', where: 'deleted_at IS NULL', orderBy: 'id ASC');
      final hierarchy = [
        for (final row in tasks)
          if (row['parent_task_id'] != null || row['legacy_subtask_id'] != null)
            {'task_id': row['id'], 'parent_task_id': row['parent_task_id'],
             'legacy_subtask_id': row['legacy_subtask_id']},
      ];
      final subtasks = await txn.rawQuery('''
        SELECT s.* FROM subtasks s WHERE NOT EXISTS
          (SELECT 1 FROM tasks t WHERE t.legacy_subtask_id = s.id)
        ORDER BY s.id ASC
      ''');
      final taskTags = await txn.query('task_tags', orderBy: 'task_id ASC, tag_id ASC');
      final habitLogs = await txn.query('habit_logs', orderBy: 'id ASC');
      final goalRevisions = await txn.query('habit_goal_revisions',
          orderBy: 'habit_id ASC, revision ASC');
      final sessions = await txn.query('work_sessions', orderBy: 'id ASC');
      if (sessions.any((r)=>r['ended_at']==null || r['ended_at']=='')) {
        throw StateError('存在尚未结束的专注会话，请先结束后重新检查');
      }
      final factDomain = await readFactDomain(txn,preserveCoreHistory: habits.isNotEmpty||tasks.isNotEmpty||habitLogs.isNotEmpty||sessions.isNotEmpty||systemTags.isNotEmpty);
      final observationDomain = await readObservationDomain(txn);
      final recordDomain = await RecordSchema.migrationSnapshot(txn, {
        'task': tasks.map((row) => row['id'] as int).toSet(),
        'habit': habits.map((row) => row['id'] as int).toSet(),
        'session': sessions.map((row) => row['id'] as int).toSet(),
      });

      return {
        'source_id': sourceID,
        'lists': lists.map(_list).toList(),
        'tags': tags.map(_tag).toList(),
        'system_tags': systemTags.map((row)=>_tag(row,systemTag:factDomain!=null)).toList(),
        'habits': habits.map((row) => _habit(
          row,
          goalRevisions.where((revision) => revision['habit_id'] == row['id'])
              .toList(growable: false),
          preserveHistory: factDomain!=null,
        )).toList(),
        if (hierarchy.isNotEmpty)
          'task_hierarchy': {'version': 1, 'links': hierarchy},
        'tasks': tasks
            .map((row) => _task(
                row,
                taskTags
                    .where((link) => link['task_id'] == row['id'])
                    .map((link) => link['tag_id'])
                    .whereType<int>()
                    .toList(), hierarchy: hierarchy.isNotEmpty, preserveHistory: factDomain!=null))
            .toList(),
        'subtasks': subtasks.map((row) =>
            _subtask(row, hierarchy: hierarchy.isNotEmpty)).toList(),
        'habit_logs': habitLogs.map((row)=>_log(row,preserveHistory:factDomain!=null)).toList(),
        'sessions': sessions.map((row)=>_session(row,preserveHistory:factDomain!=null)).toList(),
        if (recordDomain != null) 'record_domain': recordDomain,
        if (observationDomain != null) 'observation_domain': observationDomain,
        if (factDomain != null) 'fact_domain': factDomain,
      };
  }

  Map<String, dynamic> _list(Map<String, Object?> row) => {
        'id': row['id'],
        'name': row['name'],
        'icon': row['icon'],
        'color': row['color'],
        'is_inbox': row['is_inbox'] == 1,
      };

  Map<String, dynamic> _tag(Map<String, Object?> row,{bool systemTag=false}) => {
        if(systemTag)...{'dimension_key':row['dimension_key']??'', 'sort_order':row['sort_order']??0,'is_default':row['is_default']==1},
        'id': row['id'],
        'name': row['name'],
        'icon': row['icon'],
        'color': row['color'],
      };

  Map<String, dynamic> _habit(Map<String, Object?> row,
      List<Map<String, Object?>> versions,{bool preserveHistory=false}) => {
        if(preserveHistory)...{'created_at':row['created_at'],'updated_at':row['updated_at']},
        'id': row['id'],
        'name': row['name'],
        'icon': row['icon'],
        'color': row['color'],
        'frequency': row['frequency'],
        'schedule_rule': row['schedule_rule'] ?? '{}',
        'record_type':row['record_type'] ?? 'legacy',
        'record_unit':row['record_unit'] ?? '次',
        'record_time_label':row['record_time_label'] ?? '',
        'allow_multiple_per_day': row['allow_multiple_per_day'] == 1,
        'goal_period': row['goal_period'] ?? 'none',
        'goal_metric': row['goal_metric'] ?? 'events',
        'goal_value': row['goal_value'] ?? 0,
        // Copy only actually saved versions. Missing legacy history
        // stays unknown; never invent historical targets during migration.
        'goal_history': versions,
        'target_days': row['target_days'],
        'preferred_period': row['preferred_period'],
        'duration_min': row['duration_min'],
        'generate_task': row['generate_task'] == 1,
        'show_checkin_dialog': row['show_checkin_dialog'] == 1,
        'specific_time': row['specific_time'],
        'reminder_at': row['reminder_at'],
        'system_tag_id': row['system_tag_id'],
      };

  Map<String, dynamic> _task(Map<String, Object?> row, List<int> tagIds,
      {bool hierarchy = false,bool preserveHistory=false}) => {
        if (hierarchy||preserveHistory) ...{'created_at':row['created_at'],'updated_at':row['updated_at']},
        if(hierarchy) 'related_quest_id':row['related_quest_id'],
        'id': row['id'],
        'list_id': row['list_id'],
        'title': row['title'],
        'description': row['description'],
        'priority': row['priority'],
        'is_completed': row['is_completed'] == 1,
        if (row['is_cancelled'] == 1) 'is_cancelled': true,
        'sort_order': row['sort_order'],
        'repeat_type': row['repeat_type'],
        'repeat_interval': row['repeat_interval'],
        'repeat_days': row['repeat_days'],
        'task_type': row['task_type'],
        'mood_before': row['mood_before'],
        'mood_after': row['mood_after'],
        'is_milestone': row['is_milestone'] == 1,
        'obsidian_link': row['obsidian_link'],
        'output_level': row['output_level'],
        'due_date': row['due_date'],
        'due_time': row['due_time'],
        'completed_at': row['completed_at'],
        'reminder_at': row['reminder_at'],
        'reminder_advance_minutes': row['reminder_advance_minutes'],
        'system_tag_id': row['system_tag_id'],
        'tag_ids': tagIds,
      };

  Map<String, dynamic> _log(Map<String, Object?> row,{bool preserveHistory=false}) => {
        if(preserveHistory)...{'created_at':row['created_at'],'client_key':row['client_key']},
        'id': row['id'],
        'habit_id': row['habit_id'],
        'task_id': row['task_id'],
        'date': row['date'],
        'occurrence_key': row['occurrence_key'],
        'occurred_at': row['occurred_at'],
        'count_value': row['count_value'],
        'period': row['period'],
        'duration_min': row['duration_min'],
        'note': row['note'],
      };

  Map<String, dynamic> _subtask(Map<String, Object?> row,
      {bool hierarchy = false}) => {
        if (hierarchy) ...{'created_at': row['created_at'], 'updated_at': row['updated_at']},
        'id': row['id'],
        'task_id': row['task_id'],
        'title': row['title'],
        'is_completed': row['is_completed'] == 1,
        'sort_order': row['sort_order']
      };

  Map<String, dynamic> _session(Map<String, Object?> row,{bool preserveHistory=false}) => {
        if(preserveHistory)...{
          'created_at':row['created_at'],'target_minutes':row['target_minutes']??0,
          'naturally_completed':row['naturally_completed']==1,'paused_at':row['paused_at'],
          'paused_duration_sec':row['paused_duration_sec']??0,'revision':row['revision']??0,
        },
        'id': row['id'],
        'session_type': row['session_type'] ?? row['type'] ?? 'work',
        'task_id': row['task_id'],
        'system_tag_id': row['system_tag_id'],
        'started_at': row['started_at'],
        'ended_at': row['ended_at'],
        'duration_sec': row['duration_sec'],
        'device': row['device'],
      };
}
