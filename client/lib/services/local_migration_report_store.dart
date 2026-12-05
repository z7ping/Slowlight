import '../db/record_schema.dart';
import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../db/local_db.dart';

/// 本机迁移留痕。只保存摘要、可重试快照和错误摘要，不保存 Secret。
class LocalMigrationReportStore {
  Future<Database> _database() async {
    final db = await LocalDb().database;
    await db.execute('''
      CREATE TABLE IF NOT EXISTS migration_reports (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        conflict_policy TEXT NOT NULL,
        snapshot TEXT NOT NULL DEFAULT '{}',
        scanned TEXT NOT NULL DEFAULT '{}',
        created TEXT NOT NULL DEFAULT '{}',
        status TEXT NOT NULL,
        error_summary TEXT NOT NULL DEFAULT '',
        server_report_id INTEGER,
        cloud_account_id INTEGER
      )
    ''');
    for (final column in const [
      'updated_at TEXT NOT NULL DEFAULT \'\'',
      'snapshot TEXT NOT NULL DEFAULT \'{}\'',
      'scanned TEXT NOT NULL DEFAULT \'{}\'',
      'error_summary TEXT NOT NULL DEFAULT \'\'',
      'cloud_account_id INTEGER',
    ]) {
      try {
        await db.execute('ALTER TABLE migration_reports ADD COLUMN $column');
      } on DatabaseException {
        // 已存在的列无需处理；兼容此前狗粮阶段创建的简版表。
      }
    }
    return db;
  }

  Future<int> start(Map<String, dynamic> snapshot, String policy, {
    required int cloudAccountId,
  }) async {
    final db = await _database();
    final now = DateTime.now().toUtc().toIso8601String();
    return db.insert('migration_reports', {
      'created_at': now,
      'updated_at': now,
      'conflict_policy': policy,
      'snapshot': jsonEncode(snapshot),
      'scanned': jsonEncode(_scanned(snapshot)),
      'created': '{}',
      'status': 'running',
      'error_summary': '',
      'cloud_account_id': cloudAccountId,
    });
  }

  Future<void> succeed(int id, Map<String, dynamic> result) async {
    final db = await _database();
    await succeedInTransaction(db, id, result);
  }

  Future<void> succeedInTransaction(DatabaseExecutor db, int id,
      Map<String, dynamic> result, {int? expectedAccountId}) async {
    final changed = await db.update(
        'migration_reports',
        {
          'updated_at': DateTime.now().toUtc().toIso8601String(),
          'created': jsonEncode(result['created'] ?? {}),
          // The full user-content snapshot is only needed until recovery.
          'snapshot': '{}',
          'status': 'succeeded',
          'error_summary': '',
          'server_report_id': result['report']?['id'],
        },
        where: "id = ? AND status IN ('running', 'failed')"
            "${expectedAccountId == null ? '' : ' AND cloud_account_id = ?'}",
        whereArgs: [id, if (expectedAccountId != null) expectedAccountId]);
    if (changed != 1) throw StateError('迁移报告状态或账号已变化');
  }

  Future<void> fail(int id, Object error) async {
    final db = await _database();
    await db.update(
        'migration_reports',
        {
          'updated_at': DateTime.now().toUtc().toIso8601String(),
          'status': 'failed',
          'error_summary': _summary(error),
        },
        where: "id = ? AND status IN ('running', 'failed')",
        whereArgs: [id]);
  }

  // The original cloud account ID stays in the local audit row, never in
  // the fingerprinted server snapshot (which must remain byte-compatible).
  Future<({Map<String, dynamic> snapshot, int? cloudAccountId})?>
      retryRecord(int id) async {
    final db = await _database();
    final rows = await db.query('migration_reports',
        where: "id = ? AND status IN ('failed', 'running')",
        whereArgs: [id], limit: 1);
    if (rows.isEmpty) return null;
    final raw = rows.first['snapshot']?.toString() ?? '{}';
    return (
      snapshot: Map<String, dynamic>.from(jsonDecode(raw) as Map),
      cloudAccountId: rows.first['cloud_account_id'] as int?,
    );
  }

  Future<Map<String, dynamic>?> retrySnapshot(int id) async =>
      (await retryRecord(id))?.snapshot;

  Future<List<Map<String, dynamic>>> all() async {
    final db = await _database();
    return (await db.query('migration_reports',
            orderBy: 'created_at DESC', limit: 20))
        .map((row) => {...Map<String, dynamic>.from(row), 'source': 'local'})
        .toList();
  }

  Map<String, int> _scanned(Map<String, dynamic> snapshot) => {
        for (final key in const [
          'lists',
          'tags',
          'system_tags',
          'habits',
          'tasks',
          'subtasks',
          'habit_logs',
          'sessions'
        ])
          key: (snapshot[key] as List?)?.length ?? 0,
        ...RecordSchema.migrationCounts(snapshot),
      };

  String _summary(Object error) {
    final text = error.toString().replaceFirst('Exception: ', '');
    return text.length > 300 ? '${text.substring(0, 300)}…' : text;
  }
}
