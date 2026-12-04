import 'package:sqflite/sqflite.dart';

import '../db/local_db.dart';
import '../db/record_schema.dart';
import '../db/local_product_core_schema.dart';
import '../models/tag.dart';
import 'observation_tag_repository.dart';

/// 本地普通标签仓储（内部实现，被 LocalApiService 使用）。
class LocalTagRepository {
  final _db = LocalDb();

  Future<List<Tag>> getAll() async {
    await LocalProductCoreSchema.ensureReady();
    final db = await _db.database;
    final maps = await db.query('tags', orderBy: 'created_at ASC');
    return maps.map(_fromMap).toList();
  }

  Future<Tag> create({required String name, required String color}) async {
    final db = await _db.database;
    final now = DateTime.now().toUtc().toIso8601String();
    final id = await db.insert('tags', {
      'name': name,
      'color': color,
      'created_at': now,
      'updated_at': now,
    });
    return Tag(
      id: id,
      name: name,
      color: color,
      createdAt: DateTime.parse(now).toLocal(),
    );
  }

  Future<Tag> update({required int id, String? name, String? color}) async {
    final db = await _db.database;
    final now = DateTime.now().toUtc().toIso8601String();
    final updates = <String, dynamic>{'updated_at': now};
    if (name != null) updates['name'] = name;
    if (color != null) updates['color'] = color;
    await db.update('tags', updates, where: 'id = ?', whereArgs: [id]);

    final maps = await db.query(
      'tags',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (maps.isEmpty) throw Exception('标签不存在');
    return _fromMap(maps.first);
  }

  static const _links = {
    'task_tags': ('tasks', 'task_id'),
    'habit_tags': ('habits', 'habit_id'),
    'work_session_tags': ('work_sessions', 'work_session_id'),
    'reflection_tags': ('reflections', 'reflection_id'),
  };

  Future<_CanonicalTagSnapshot> _capture(Transaction txn, int id) async {
    final tags = await txn.query('tags', where: 'id = ?', whereArgs: [id]);
    if (tags.length != 1) throw StateError('标签不存在');
    if ((await txn.query('legacy_system_tag_aliases', columns: ['tag_id'],
        where: 'tag_id = ?', whereArgs: [id], limit: 1)).isNotEmpty) {
      throw StateError('该标签由观察标签管理，请从观察标签入口删除');
    }
    final links = <String, List<Map<String, Object?>>>{};
    for (final table in _links.keys) {
      final (parent, key) = _links[table]!;
      final rows = await txn.query(table, where: 'tag_id = ?', whereArgs: [id]);
      final owned = await txn.rawQuery('SELECT l.$key FROM $table l '
          'JOIN $parent p ON p.id = l.$key WHERE l.tag_id = ?', [id]);
      if (owned.length != rows.length) throw StateError('标签存在无效关联');
      links[table] = rows;
    }
    final records = await RecordSchema.captureTagUndo(txn, id);
    for (final kind in const ['output', 'summary']) {
      final rows = await txn.query('${kind}_record_tags', columns: ['record_id'],
          where: 'tag_id = ?', whereArgs: [id]);
      if (rows.length != records.where((entry) => entry.kind == kind).length) {
        throw StateError('标签存在无效记录关联');
      }
    }
    return _CanonicalTagSnapshot(tags.single, links, records);
  }

  Future<ObservationTagUsage> getDeletionImpact(int id) async {
    await LocalProductCoreSchema.ensureReady();
    final db = await _db.database;
    return db.transaction((txn) async => (await _capture(txn, id)).impact);
  }

  Future<_CanonicalTagSnapshot> _delete(
      int id, ObservationTagUsage? expected) async {
    await LocalProductCoreSchema.ensureReady();
    final db = await _db.database;
    return db.transaction((txn) async {
      final snapshot = await _capture(txn, id);
      final impact = snapshot.impact;
      if (expected != null && impact != expected) {
        throw StateError('标签关联已变化，请重新核对删除范围');
      }
      if (expected == null && (impact.habits + impact.sessions +
          impact.reflections + impact.outputs + impact.summaries > 0)) {
        throw StateError('请先核对六类关联并使用可撤销删除');
      }
      await RecordSchema.applyTagUndo(txn, id, snapshot.records, restore: false);
      for (final entry in snapshot.links.entries) {
        final removed = await txn.delete(entry.key,
            where: 'tag_id = ?', whereArgs: [id]);
        if (removed != entry.value.length) throw StateError('标签关联已变化');
      }
      if (await txn.delete('tags', where: 'id = ?', whereArgs: [id]) != 1) {
        throw StateError('标签已变化');
      }
      return snapshot;
    });
  }

  Future<void> delete(int id) async {
    await _delete(id, null);
  }

  Future<ObservationTagDeletionUndo> deleteWithUndo(
      int id, {required ObservationTagUsage expectedImpact}) async {
    final db = await _db.database;
    final snapshot = await _delete(id, expectedImpact);
    return ObservationTagDeletionUndo(() async {
      // Retain the original database handle, never restore into another DB.
      await db.transaction((txn) async {
        await txn.insert('tags', snapshot.tag);
        for (final entry in snapshot.links.entries) {
          final (parent, key) = _links[entry.key]!;
          for (final row in entry.value) {
            final exists = await txn.query(parent, columns: ['id'],
                where: 'id = ?', whereArgs: [row[key]], limit: 1);
            if (exists.length != 1) throw StateError('原关联记录已变化');
            await txn.insert(entry.key, row);
          }
        }
        await RecordSchema.applyTagUndo(txn, id, snapshot.records, restore: true);
      });
    });
  }

  Future<List<int>> getTaskIdsByTag(int tagId) async {
    final db = await _db.database;
    final maps =
        await db.query('task_tags', where: 'tag_id = ?', whereArgs: [tagId]);
    return maps.map((m) => m['task_id'] as int).toList();
  }

  Tag _fromMap(Map<String, dynamic> map) => Tag(
        id: map['id'] as int,
        name: map['name'] as String,
        color: (map['color'] as String?) ?? '#0075de',
        createdAt: DateTime.parse(map['created_at'] as String).toLocal(),
      );
}

class _CanonicalTagSnapshot {
  const _CanonicalTagSnapshot(this.tag, this.links, this.records);
  final Map<String, Object?> tag;
  final Map<String, List<Map<String, Object?>>> links;
  final List<RecordTagUndoEntry> records;

  ObservationTagUsage get impact => (
    tasks: links['task_tags']!.length,
    habits: links['habit_tags']!.length,
    sessions: links['work_session_tags']!.length,
    reflections: links['reflection_tags']!.length,
    outputs: records.where((entry) => entry.kind == 'output').length,
    summaries: records.where((entry) => entry.kind == 'summary').length,
  );
}
