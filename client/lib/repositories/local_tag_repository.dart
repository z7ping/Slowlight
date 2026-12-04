import '../db/local_db.dart';
import '../db/canonical_tag_deletion.dart';
import '../models/tag_deletion.dart';
import '../db/record_schema.dart';
import '../db/local_product_core_schema.dart';
import '../models/tag.dart';
import 'package:sqflite/sqflite.dart';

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

  Future<void> delete(int id) async {
    final db = await _db.database;
    await db.transaction((txn) async {
      await _assertOrdinary(txn, id);
      await RecordSchema.guardTagDeletion(txn, id);
      await txn.delete('tags', where: 'id = ?', whereArgs: [id]);
    });
  }

  Future<void> _assertOrdinary(DatabaseExecutor db, int id) async {
    final aliases = await db.query('legacy_system_tag_aliases',
        columns: ['system_tag_id'], where: 'tag_id = ?', whereArgs: [id], limit: 1);
    if (aliases.isNotEmpty) throw StateError('请从观察标签管理删除此标签');
  }

  Future<TagDeletionImpact> getDeletionImpact(int id) async {
    await LocalProductCoreSchema.ensureReady();
    final db = await _db.database;
    return db.transaction((txn) async {
      await _assertOrdinary(txn, id);
      if ((await txn.query('tags', columns: ['id'], where: 'id = ?',
          whereArgs: [id], limit: 1)).isEmpty) throw StateError('标签不存在');
      return CanonicalTagDeletion.impact(txn, id);
    });
  }

  Future<TagDeletionUndo> deleteWithUndo(int id, {required TagDeletionImpact expectedImpact}) async {
    await LocalProductCoreSchema.ensureReady();
    final db = await _db.database;
    final snapshot = await db.transaction((txn) async {
      await _assertOrdinary(txn, id);
      final rows = await txn.query('tags', where: 'id = ?', whereArgs: [id], limit: 1);
      if (rows.length != 1) throw StateError('标签不存在');
      if (await CanonicalTagDeletion.impact(txn, id) != expectedImpact) {
        throw StateError('标签关联已变化，请重新核对');
      }
      final links = await CanonicalTagDeletion.capture(txn, id);
      await CanonicalTagDeletion.detach(txn, links);
      final count = await txn.delete('tags', where: 'id = ?', whereArgs: [id]);
      if (count != 1) throw StateError('标签删除未确认');
      return (tag: Map<String, Object?>.of(rows.single), links: links);
    });
    return TagDeletionUndo(() async {
      await db.transaction((txn) async {
        final duplicate = await txn.query('tags', columns: ['id'],
            where: 'id = ? OR name = ?', whereArgs: [id, snapshot.tag['name']], limit: 1);
        if (duplicate.isNotEmpty) throw StateError('标签身份已变化，不能撤销');
        await txn.insert('tags', snapshot.tag);
        await CanonicalTagDeletion.restore(txn, snapshot.links);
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
