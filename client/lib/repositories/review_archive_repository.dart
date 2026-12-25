import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../db/local_db.dart';
import '../models/review_archive_models.dart';
import '../services/api_service.dart';
import '../services/data_mode_manager.dart';
import '../services/http_util.dart';

/// 收藏金句（SavedQuote）与大事记节点（MilestoneRecord）的统一 Local SQLite / Cloud REST 仓储。
class ReviewArchiveRepository {
  static const _legacyQuotesKey = 'slowlight_saved_letter_quotes_v1';
  static const _legacyMilestonesKey = 'slowlight_custom_milestones_v1';

  Future<List<SavedQuote>> listSavedQuotes() async {
    if (DataModeManager().isCloud) {
      final headers = await ApiService.authHeaders();
      final res = await HttpUtil.get(
        Uri.parse('${ApiService.baseUrl}/saved-quotes'),
        headers: headers,
      ).timeout(ApiService.getTimeout);
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final body = jsonDecode(res.body) as Map<String, dynamic>;
        return (body['quotes'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => SavedQuote.fromJson(Map<String, dynamic>.from(e)))
            .toList(growable: false);
      }
      if (res.statusCode != 404) {
        throw StateError('读取收藏金句失败: ${res.statusCode}');
      }
    }

    await _migrateLegacyQuotesIfNeeded();
    final db = await LocalDb().database;
    final rows = await db.query(
      'saved_quotes',
      where: 'deleted_at IS NULL',
      orderBy: 'id DESC',
      limit: 200,
    );
    return rows.map(SavedQuote.fromJson).toList(growable: false);
  }

  Future<SavedQuote> saveQuote({
    required String quoteText,
    String sourceLabel = '',
    String periodKey = '',
  }) async {
    final trimmed = quoteText.trim();
    if (trimmed.isEmpty) throw ArgumentError('金句内容不能为空');

    if (DataModeManager().isCloud) {
      final headers = await ApiService.authHeaders();
      final res = await HttpUtil.post(
        Uri.parse('${ApiService.baseUrl}/saved-quotes'),
        headers: headers,
        body: jsonEncode({
          'quote_text': trimmed,
          'source_label': sourceLabel.trim(),
          'period_key': periodKey.trim(),
        }),
      ).timeout(ApiService.postTimeout);
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return SavedQuote.fromJson(
          Map<String, dynamic>.from(jsonDecode(res.body) as Map),
        );
      }
      if (res.statusCode != 404) {
        throw StateError('保存金句失败: ${res.statusCode}');
      }
    }

    final db = await LocalDb().database;
    final existing = await db.query(
      'saved_quotes',
      where: 'quote_text = ? AND deleted_at IS NULL',
      whereArgs: [trimmed],
      limit: 1,
    );
    if (existing.isNotEmpty) {
      return SavedQuote.fromJson(existing.single);
    }
    final now = DateTime.now().toUtc().toIso8601String();
    final id = await db.insert('saved_quotes', {
      'quote_text': trimmed,
      'source_label': sourceLabel.trim(),
      'period_key': periodKey.trim(),
      'created_at': now,
    });
    final row = (await db.query(
      'saved_quotes',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    ))
        .single;
    return SavedQuote.fromJson(row);
  }

  Future<void> deleteSavedQuote(int id) async {
    if (DataModeManager().isCloud) {
      final headers = await ApiService.authHeaders();
      final res = await HttpUtil.delete(
        Uri.parse('${ApiService.baseUrl}/saved-quotes/$id'),
        headers: headers,
      ).timeout(ApiService.postTimeout);
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return;
      }
      if (res.statusCode != 404) {
        throw StateError('删除金句失败: ${res.statusCode}');
      }
    }

    final db = await LocalDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.update(
      'saved_quotes',
      {'deleted_at': now},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<List<MilestoneRecord>> listMilestones({String? kind}) async {
    if (DataModeManager().isCloud) {
      final headers = await ApiService.authHeaders();
      final uri = Uri.parse('${ApiService.baseUrl}/milestones').replace(
        queryParameters:
            kind != null && kind.isNotEmpty ? {'kind': kind} : null,
      );
      final res = await HttpUtil.get(uri, headers: headers)
          .timeout(ApiService.getTimeout);
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final body = jsonDecode(res.body) as Map<String, dynamic>;
        return (body['milestones'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => MilestoneRecord.fromJson(Map<String, dynamic>.from(e)))
            .toList(growable: false);
      }
      if (res.statusCode != 404) {
        throw StateError('读取大事记失败: ${res.statusCode}');
      }
    }

    await _migrateLegacyMilestonesIfNeeded();
    final db = await LocalDb().database;
    final where = kind != null && kind.isNotEmpty
        ? 'kind = ? AND deleted_at IS NULL'
        : 'deleted_at IS NULL';
    final args = kind != null && kind.isNotEmpty ? [kind] : null;
    final rows = await db.query(
      'milestones',
      where: where,
      whereArgs: args,
      orderBy: 'occurred_on DESC, id DESC',
      limit: 300,
    );
    return rows.map(MilestoneRecord.fromJson).toList(growable: false);
  }

  Future<MilestoneRecord> createMilestone({
    required String kind,
    required String title,
    String note = '',
    required String occurredOn,
  }) async {
    final trimmed = title.trim();
    if (trimmed.isEmpty) throw ArgumentError('请填写大事记标题');

    if (DataModeManager().isCloud) {
      final headers = await ApiService.authHeaders();
      final res = await HttpUtil.post(
        Uri.parse('${ApiService.baseUrl}/milestones'),
        headers: headers,
        body: jsonEncode({
          'kind': kind,
          'title': trimmed,
          'note': note.trim(),
          'occurred_on': occurredOn,
        }),
      ).timeout(ApiService.postTimeout);
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return MilestoneRecord.fromJson(
          Map<String, dynamic>.from(jsonDecode(res.body) as Map),
        );
      }
      if (res.statusCode != 404) {
        throw StateError('创建大事记失败: ${res.statusCode}');
      }
    }

    final db = await LocalDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    final id = await db.insert('milestones', {
      'kind': kind,
      'title': trimmed,
      'note': note.trim(),
      'occurred_on': occurredOn,
      'created_at': now,
      'updated_at': now,
    });
    final row = (await db.query(
      'milestones',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    ))
        .single;
    return MilestoneRecord.fromJson(row);
  }

  Future<void> deleteMilestone(int id) async {
    if (DataModeManager().isCloud) {
      final headers = await ApiService.authHeaders();
      final res = await HttpUtil.delete(
        Uri.parse('${ApiService.baseUrl}/milestones/$id'),
        headers: headers,
      ).timeout(ApiService.postTimeout);
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return;
      }
      if (res.statusCode != 404) {
        throw StateError('删除大事记失败: ${res.statusCode}');
      }
    }

    final db = await LocalDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.update(
      'milestones',
      {'deleted_at': now, 'updated_at': now},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> _migrateLegacyQuotesIfNeeded() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_legacyQuotesKey);
      if (raw == null || raw.isEmpty) return;
      final list = (jsonDecode(raw) as List).map((e) => e.toString()).toList();
      final db = await LocalDb().database;
      final now = DateTime.now().toUtc().toIso8601String();
      for (final text in list) {
        final trimmed = text.trim();
        if (trimmed.isEmpty) continue;
        final existing = await db.query(
          'saved_quotes',
          columns: ['id'],
          where: 'quote_text = ? AND deleted_at IS NULL',
          whereArgs: [trimmed],
          limit: 1,
        );
        if (existing.isEmpty) {
          await db.insert('saved_quotes', {
            'quote_text': trimmed,
            'source_label': '历史迁移',
            'period_key': '',
            'created_at': now,
          });
        }
      }
      await prefs.remove(_legacyQuotesKey);
    } catch (_) {}
  }

  Future<void> _migrateLegacyMilestonesIfNeeded() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_legacyMilestonesKey);
      if (raw == null || raw.isEmpty) return;
      final list = (jsonDecode(raw) as List).whereType<Map>().toList();
      final db = await LocalDb().database;
      final now = DateTime.now().toUtc().toIso8601String();
      for (final item in list) {
        final title = (item['title'] as String? ?? '').trim();
        if (title.isEmpty) continue;
        await db.insert('milestones', {
          'kind': (item['kind'] as String?) ?? 'highlight',
          'title': title,
          'note': (item['note'] as String?) ?? '',
          'occurred_on': (item['date_text'] as String?) ?? now.substring(0, 10),
          'created_at': now,
          'updated_at': now,
        });
      }
      await prefs.remove(_legacyMilestonesKey);
    } catch (_) {}
  }
}
