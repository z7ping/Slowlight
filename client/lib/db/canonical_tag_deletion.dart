import 'package:sqflite/sqflite.dart';
import '../models/tag_deletion.dart';

class CanonicalTagDeletionSnapshot {
  const CanonicalTagDeletionSnapshot(this.tagId, this.links, this.revisions);
  final int tagId;
  final Map<String, List<Map<String, Object?>>> links;
  final Map<String, Map<int, int>> revisions;
}

/// Both ordinary and managed labels reuse these six canonical associations.
/// Call capture/detach/restore in the caller's transaction.
abstract final class CanonicalTagDeletion {
  // (parent, link table, foreign key, count only live, record CAS)
  static const specs = [
    ('tasks', 'task_tags', 'task_id', true, false),
    ('habits', 'habit_tags', 'habit_id', true, false),
    ('work_sessions', 'work_session_tags', 'work_session_id', false, false),
    ('reflections', 'reflection_tags', 'reflection_id', true, false),
    ('output_records', 'output_record_tags', 'record_id', false, true),
    ('summary_records', 'summary_record_tags', 'record_id', false, true),
  ];

  static Future<TagDeletionImpact> impact(DatabaseExecutor db, int id) async {
    final counts = <int>[];
    for (final spec in specs) {
      final live = spec.$4 ? ' AND record.deleted_at IS NULL' : '';
      final rows = await db.rawQuery(
        'SELECT COUNT(*) AS total FROM ${spec.$1} record '
        'JOIN ${spec.$2} link ON record.id = link.${spec.$3} '
        'WHERE link.tag_id = ?$live', [id]);
      counts.add((rows.single['total'] as num).toInt());
    }
    return (tasks: counts[0], habits: counts[1], sessions: counts[2],
        reflections: counts[3], outputs: counts[4], summaries: counts[5]);
  }

  static Future<CanonicalTagDeletionSnapshot> capture(DatabaseExecutor db, int id) async {
    final links = <String, List<Map<String, Object?>>>{};
    final revisions = <String, Map<int, int>>{};
    for (final spec in specs) {
      final rows = await db.query(spec.$2, where: 'tag_id = ?', whereArgs: [id]);
      links[spec.$2] = rows.map((row) => Map<String, Object?>.of(row)).toList(growable: false);
      if (!spec.$5) continue;
      final current = <int, int>{};
      for (final row in rows) {
        final recordId = row[spec.$3] as int;
        final records = await db.query(spec.$1, columns: ['local_revision'],
            where: 'id = ?', whereArgs: [recordId], limit: 1);
        if (records.length != 1) throw StateError('记录关联已变化，不能安全删除');
        current[recordId] = records.single['local_revision'] as int;
      }
      revisions[spec.$1] = current;
    }
    return CanonicalTagDeletionSnapshot(id, links, revisions);
  }

  static Future<void> _advance(DatabaseExecutor db, CanonicalTagDeletionSnapshot snapshot,
      {required bool restore}) async {
    final now = DateTime.now().toUtc().toIso8601String();
    for (final entry in snapshot.revisions.entries) {
      for (final row in entry.value.entries) {
        final expected = row.value + (restore ? 1 : 0);
        final count = await db.update(entry.key,
            {'local_revision': expected + 1, 'updated_at': now},
            where: 'id = ? AND local_revision = ?', whereArgs: [row.key, expected]);
        if (count != 1) throw StateError('记录已变化，不能安全删除或撤销标签');
      }
    }
  }

  static Future<void> detach(DatabaseExecutor db, CanonicalTagDeletionSnapshot snapshot) async {
    await _advance(db, snapshot, restore: false);
    for (final spec in specs) {
      final count = await db.delete(spec.$2, where: 'tag_id = ?', whereArgs: [snapshot.tagId]);
      if (count != snapshot.links[spec.$2]!.length) throw StateError('标签关联已变化，请重新核对');
    }
  }

  static Future<void> restore(DatabaseExecutor db, CanonicalTagDeletionSnapshot snapshot) async {
    await _advance(db, snapshot, restore: true);
    for (final spec in specs) {
      for (final row in snapshot.links[spec.$2]!) {
        final parents = await db.query(spec.$1, columns: ['id'],
            where: 'id = ?', whereArgs: [row[spec.$3]], limit: 1);
        if (parents.length != 1) throw StateError('关联记录已不存在，不能撤销');
        await db.insert(spec.$2, row);
      }
    }
  }
}
