import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:slowlight/services/migration_service.dart';

void main() {
  test('不支持的非空迁移域阻断扫描，不删除任何记录', () async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath);
    try {
      await db.execute('CREATE TABLE reminder_sessions (id INTEGER PRIMARY KEY)');
      await db.execute('CREATE TABLE daily_knowledge_items (id INTEGER PRIMARY KEY)');
      await MigrationService.requireSupportedCoverage(db);
      await db.insert('reminder_sessions', {'id': 1});
      await db.insert('daily_knowledge_items', {'id': 2});
      await expectLater(db.transaction((txn) => MigrationService.requireSupportedCoverage(txn)),
        throwsA(isA<MigrationCoverageBlocked>().having((e) => e.counts, 'counts', {'电脑休息记录': 1, '每日一知': 1})));
      expect((await db.query('reminder_sessions')).length, 1);
      expect((await db.query('daily_knowledge_items')).length, 1);
    } finally { await db.close(); }
  });

  test('行为事件及排期复合身份回执缺失时拒绝成功', () {
    final snapshot=<String,dynamic>{'fact_domain':{'version':1,'behavior_events':[{'id':2}],
      'habit_occurrence_cancellations':[{'habit_id':3,'occurrence_key':'day:2026-11-04'}]}};
    final counts={'behavior_events':1,'habit_occurrence_cancellations':1};
    final receipt=<String,dynamic>{'behavior_events':{'2':20},'habit_occurrence_cancellations':{'3:day:2026-11-04':30}};
    expect(()=>MigrationService.requireFactReceipt(snapshot,receipt,counts),returnsNormally);
    expect(()=>MigrationService.requireFactReceipt(snapshot,{...receipt,'habit_occurrence_cancellations':{}},counts),throwsStateError);
    expect(()=>MigrationService.requireFactReceipt(snapshot,receipt,{...counts,'behavior_events':0}),throwsStateError);
  });

  test('反思关联回执必须覆盖精确本地关系且使用远端标签身份', () {
    final snapshot = <String, dynamic>{'observation_domain': {
      'version': 1, 'reflections': [{'id': 7}], 'habit_tags': [],
      'work_session_tags': [], 'reflection_tags': [{'entity_id': 7,'tag_id': 5}],
    }};
    final counts = {'reflections':1,'habit_tags':0,'work_session_tags':0,'reflection_tags':1};
    final receipt = <String, dynamic>{'reflections':{'7':70},'tags':{'5':50},
      'habit_tags':{},'work_session_tags':{},'reflection_tags':{'7:5':50}};
    expect(() => MigrationService.requireObservationReceipt(snapshot,receipt,counts), returnsNormally);
    expect(() => MigrationService.requireObservationReceipt(snapshot,{...receipt,'reflection_tags':{'7:5':5}},counts),throwsStateError);
    expect(() => MigrationService.requireObservationReceipt(snapshot,receipt,{...counts,'reflections':0}),throwsStateError);
  });

  test('云端核心迁移统计必须精确匹配原快照', () {
    final snapshot = <String, dynamic>{for (final k in ['lists','tags','system_tags','habits','tasks','subtasks','habit_logs','sessions']) k: <Object>[]};
    snapshot['tasks'] = [{'id': 1}];
    final counts = {for (final e in snapshot.entries) e.key: (e.value as List).length};
    expect(() => MigrationService.requireCoreCounts(snapshot, counts), returnsNormally);
    expect(() => MigrationService.requireCoreCounts(snapshot, {...counts, 'tasks': 0}), throwsStateError);
    expect(() => MigrationService.requireCoreCounts(snapshot, {...counts}..remove('sessions')), throwsStateError);
  });

  test('迁移回执必须恰好覆盖原快照 ID，不允许注入额外映射', () {
    final rows = [{'id': 1}, {'id': 2}];
    expect(() => MigrationService.requireExactMapping(rows, {'1': 101, '2': 102}),
        returnsNormally);
    expect(() => MigrationService.requireExactMapping(rows, {'1': 101}),
        throwsStateError);
    expect(() => MigrationService.requireExactMapping(rows, {'1': 101, '2': 102, '9': 109}),
        throwsStateError);
    expect(() => MigrationService.requireExactMapping([], {'9': 109}), throwsStateError);
    expect(() => MigrationService.requireExactMapping([{'id': 1}, {'id': 1}], {'1': 101}),
        throwsStateError);
  });

  test('X11 迁移回执只能恢复到执行迁移时的云端账号', () {
    expect(() => MigrationService.requireRecoveryAccount(25, 25),
        returnsNormally);
    expect(() => MigrationService.requireRecoveryAccount(25, 26),
        throwsStateError);
    expect(() => MigrationService.requireRecoveryAccount(25, null),
        throwsStateError);
    // Legacy rows have no account binding: never guess their owner.
    expect(() => MigrationService.requireRecoveryAccount(null, 25),
        throwsStateError);
    expect(() => MigrationService.requireRecoveryAccount(0, 25),
        throwsStateError);
  });
}
