import 'dart:convert';

import '../db/local_db.dart';
import '../models/plan_models.dart';
import '../services/api_service.dart';
import '../services/data_mode_manager.dart';
import '../services/http_util.dart';

/// 本季重心（SeasonFocus）与实验（Trial）的统一本地/云端仓储。
class PlanRepository {
  Future<List<SeasonFocus>> listFocuses({String? seasonKey}) async {
    final key = seasonKey ?? SeasonFocus.currentSeasonKey();
    if (DataModeManager().isCloud) {
      final headers = await ApiService.authHeaders();
      final res = await HttpUtil.get(
        Uri.parse('${ApiService.baseUrl}/season-focuses')
            .replace(queryParameters: {'season_key': key}),
        headers: headers,
      ).timeout(ApiService.getTimeout);
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final body = jsonDecode(res.body) as Map<String, dynamic>;
        return (body['focuses'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => SeasonFocus.fromJson(Map<String, dynamic>.from(e)))
            .toList(growable: false);
      }
      if (res.statusCode != 404) {
        throw StateError('读取本季重心失败: ${res.statusCode}');
      }
    }

    final db = await LocalDb().database;
    final rows = await db.query(
      'season_focuses',
      where: 'season_key = ? AND deleted_at IS NULL',
      whereArgs: [key],
      orderBy: 'sort_order ASC, id DESC',
    );
    return rows.map(SeasonFocus.fromJson).toList(growable: false);
  }

  Future<SeasonFocus> createFocus({
    required String title,
    String why = '',
    String? seasonKey,
  }) async {
    final trimmed = title.trim();
    if (trimmed.isEmpty) throw ArgumentError('请填写重心标题');
    final key = seasonKey ?? SeasonFocus.currentSeasonKey();

    if (DataModeManager().isCloud) {
      final headers = await ApiService.authHeaders();
      final res = await HttpUtil.post(
        Uri.parse('${ApiService.baseUrl}/season-focuses'),
        headers: headers,
        body: jsonEncode({
          'season_key': key,
          'title': trimmed,
          'why': why.trim(),
        }),
      ).timeout(ApiService.postTimeout);
      if (res.statusCode == 409) {
        throw StateError('本季最多同时保留 2 个进行中的重心');
      }
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return SeasonFocus.fromJson(
          Map<String, dynamic>.from(jsonDecode(res.body) as Map),
        );
      }
      if (res.statusCode != 404) {
        throw StateError('创建本季重心失败: ${res.statusCode}');
      }
    }

    final db = await LocalDb().database;
    final activeRows = await db.query(
      'season_focuses',
      columns: ['id'],
      where: "season_key = ? AND status = 'active' AND deleted_at IS NULL",
      whereArgs: [key],
    );
    if (activeRows.length >= 2) {
      throw StateError('本季最多同时保留 2 个进行中的重心');
    }
    final now = DateTime.now().toUtc().toIso8601String();
    final id = await db.insert('season_focuses', {
      'season_key': key,
      'title': trimmed,
      'why': why.trim(),
      'status': 'active',
      'drop_reason': '',
      'sort_order': activeRows.length,
      'created_at': now,
      'updated_at': now,
    });
    final row = (await db.query(
      'season_focuses',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    ))
        .single;
    return SeasonFocus.fromJson(row);
  }

  Future<SeasonFocus> updateFocus(
    int id, {
    String? title,
    String? why,
    String? status,
    String? dropReason,
  }) async {
    if (DataModeManager().isCloud) {
      final headers = await ApiService.authHeaders();
      final res = await HttpUtil.put(
        Uri.parse('${ApiService.baseUrl}/season-focuses/$id'),
        headers: headers,
        body: jsonEncode({
          if (title != null) 'title': title.trim(),
          if (why != null) 'why': why.trim(),
          if (status != null) 'status': status,
          if (dropReason != null) 'drop_reason': dropReason.trim(),
        }),
      ).timeout(ApiService.postTimeout);
      if (res.statusCode == 409) {
        throw StateError('本季最多同时保留 2 个进行中的重心');
      }
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return SeasonFocus.fromJson(
          Map<String, dynamic>.from(jsonDecode(res.body) as Map),
        );
      }
      if (res.statusCode != 404) {
        throw StateError('更新本季重心失败: ${res.statusCode}');
      }
    }

    final db = await LocalDb().database;
    final existing = await db.query(
      'season_focuses',
      where: 'id = ? AND deleted_at IS NULL',
      whereArgs: [id],
      limit: 1,
    );
    if (existing.isEmpty) throw StateError('未找到对应重心');
    final current = SeasonFocus.fromJson(existing.single);
    if (status == 'active' && !current.isActive) {
      final activeRows = await db.query(
        'season_focuses',
        columns: ['id'],
        where:
            "season_key = ? AND status = 'active' AND id <> ? AND deleted_at IS NULL",
        whereArgs: [current.seasonKey, id],
      );
      if (activeRows.length >= 2) {
        throw StateError('本季最多同时保留 2 个进行中的重心');
      }
    }
    final now = DateTime.now().toUtc().toIso8601String();
    await db.update(
      'season_focuses',
      {
        if (title != null) 'title': title.trim(),
        if (why != null) 'why': why.trim(),
        if (status != null) 'status': status,
        if (dropReason != null) 'drop_reason': dropReason.trim(),
        'updated_at': now,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    final updated = (await db.query(
      'season_focuses',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    ))
        .single;
    return SeasonFocus.fromJson(updated);
  }

  Future<List<TrialItem>> listTrials() async {
    if (DataModeManager().isCloud) {
      final headers = await ApiService.authHeaders();
      final res = await HttpUtil.get(
        Uri.parse('${ApiService.baseUrl}/trials'),
        headers: headers,
      ).timeout(ApiService.getTimeout);
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final body = jsonDecode(res.body) as Map<String, dynamic>;
        return (body['trials'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => TrialItem.fromJson(Map<String, dynamic>.from(e)))
            .toList(growable: false);
      }
      if (res.statusCode != 404) {
        throw StateError('读取实验失败: ${res.statusCode}');
      }
    }

    final db = await LocalDb().database;
    final rows = await db.query(
      'trials',
      where: 'deleted_at IS NULL',
      orderBy: 'id DESC',
    );
    return rows.map(TrialItem.fromJson).toList(growable: false);
  }

  Future<TrialItem> createTrial({
    required String title,
    String hypothesis = '',
    String reality = '',
    int? focusId,
  }) async {
    final trimmed = title.trim();
    if (trimmed.isEmpty) throw ArgumentError('请填写实验标题');

    if (DataModeManager().isCloud) {
      final headers = await ApiService.authHeaders();
      final res = await HttpUtil.post(
        Uri.parse('${ApiService.baseUrl}/trials'),
        headers: headers,
        body: jsonEncode({
          'title': trimmed,
          'hypothesis': hypothesis.trim(),
          'reality': reality.trim(),
          if (focusId != null) 'focus_id': focusId,
        }),
      ).timeout(ApiService.postTimeout);
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return TrialItem.fromJson(
          Map<String, dynamic>.from(jsonDecode(res.body) as Map),
        );
      }
      if (res.statusCode != 404) {
        throw StateError('创建实验失败: ${res.statusCode}');
      }
    }

    final db = await LocalDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final id = await db.insert('trials', {
      'focus_id': focusId,
      'title': trimmed,
      'hypothesis': hypothesis.trim(),
      'reality': reality.trim(),
      'status': 'active',
      'drop_reason': '',
      'started_at': now,
      'ended_at': null,
      'created_at': now,
      'updated_at': now,
    });
    final row = (await db.query(
      'trials',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    ))
        .single;
    return TrialItem.fromJson(row);
  }

  Future<TrialItem> updateTrial(
    int id, {
    String? title,
    String? hypothesis,
    String? reality,
    String? status,
    String? dropReason,
  }) async {
    if (DataModeManager().isCloud) {
      final headers = await ApiService.authHeaders();
      final res = await HttpUtil.put(
        Uri.parse('${ApiService.baseUrl}/trials/$id'),
        headers: headers,
        body: jsonEncode({
          if (title != null) 'title': title.trim(),
          if (hypothesis != null) 'hypothesis': hypothesis.trim(),
          if (reality != null) 'reality': reality.trim(),
          if (status != null) 'status': status,
          if (dropReason != null) 'drop_reason': dropReason.trim(),
        }),
      ).timeout(ApiService.postTimeout);
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return TrialItem.fromJson(
          Map<String, dynamic>.from(jsonDecode(res.body) as Map),
        );
      }
      if (res.statusCode != 404) {
        throw StateError('更新实验失败: ${res.statusCode}');
      }
    }

    final db = await LocalDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.update(
      'trials',
      {
        if (title != null) 'title': title.trim(),
        if (hypothesis != null) 'hypothesis': hypothesis.trim(),
        if (reality != null) 'reality': reality.trim(),
        if (status != null) 'status': status,
        if (status == 'active') 'ended_at': null,
        if (status != null && status != 'active') 'ended_at': now,
        if (dropReason != null) 'drop_reason': dropReason.trim(),
        'updated_at': now,
      },
      where: 'id = ? AND deleted_at IS NULL',
      whereArgs: [id],
    );
    final updated = (await db.query(
      'trials',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    ))
        .single;
    return TrialItem.fromJson(updated);
  }
}
