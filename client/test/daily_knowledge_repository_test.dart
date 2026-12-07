import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:slowlight/db/daily_knowledge_schema.dart';
import 'package:slowlight/models/daily_knowledge.dart';
import 'package:slowlight/repositories/daily_knowledge_repository.dart';
import 'package:slowlight/ui/responsive_layout.dart';

void main() {
  test('Today content width breakpoints', () {
    expect([320, 660, 661, 999, 1000, 1440].map((w) =>
      TodayWorkspaceLayout.columns(w.toDouble())).toList(), [1, 1, 2, 2, 3, 3]);
  });

  test('knowledge identity, day decisions, revision and undo in SQLite', () async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    try {
      await DailyKnowledgeSchema.ensure(db);
      await DailyKnowledgeSchema.ensure(db);
      final repo = DailyKnowledgeRepository.localForTest(db);
      const draft = DailyKnowledgeDraft(source: 'Hermes', externalId: 'a',
        publishDay: '2026-10-23', title: 'Worktree', category: 'Git',
        summary: '摘要', body: '正文', minutes: 2);
      await repo.ingest(draft);
      await repo.ingest(draft);
      expect(await repo.list('2026-10-22'), isEmpty);
      final first = (await repo.list('2026-10-23')).single;
      final save = DailyKnowledgeChange(first, '2026-10-23', saved: true, decision: 'save');
      final after = await repo.change(save);
      expect(save.confirms(after), isTrue);
      expect(await repo.list('2026-10-23'), isEmpty);
      expect((await repo.list('2026-10-23', view: 'saved')).single.saved, isTrue);
      expect((await repo.list('2026-10-24')).single.decision, isEmpty);
      await expectLater(repo.change(save), throwsA(isA<KnowledgeConflict>()));
      final undo = DailyKnowledgeChange(after, '2026-10-23', saved: false, decision: '');
      expect(undo.confirms(await repo.change(undo)), isTrue);
      expect((await repo.list('2026-10-23')).single.saved, isFalse);
      await expectLater(repo.ingest(DailyKnowledgeDraft.parse({...draft.toJson(), 'title': 'changed'})),
        throwsA(isA<KnowledgeConflict>()));
      await DailyKnowledgeSchema.clear(db);
      expect(await repo.list('2026-10-23', view: 'history'), isEmpty);
    } finally {
      await db.close();
    }
  });
}
