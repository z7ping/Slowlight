import 'package:sqflite/sqflite.dart';

/// Independent editorial material and personal interactions. Not a record fact.
abstract final class DailyKnowledgeSchema {
  static Future<void> ensure(DatabaseExecutor db) async {
    await db.execute("""
      CREATE TABLE IF NOT EXISTS daily_knowledge_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        source TEXT NOT NULL,
        external_id TEXT NOT NULL,
        publish_day TEXT NOT NULL,
        title TEXT NOT NULL,
        category TEXT NOT NULL,
        summary TEXT NOT NULL,
        body TEXT NOT NULL,
        source_url TEXT NOT NULL DEFAULT '',
        minutes INTEGER NOT NULL CHECK(minutes BETWEEN 1 AND 30),
        saved INTEGER NOT NULL DEFAULT 0 CHECK(saved IN (0,1)),
        read INTEGER NOT NULL DEFAULT 0 CHECK(read IN (0,1)),
        revision INTEGER NOT NULL DEFAULT 1,
        UNIQUE(source, external_id)
      )
    """);
    await db.execute("""
      CREATE TABLE IF NOT EXISTS daily_knowledge_decisions (
        item_id INTEGER NOT NULL,
        day TEXT NOT NULL,
        decision TEXT NOT NULL CHECK(decision IN ('skip','save')),
        PRIMARY KEY(item_id, day),
        FOREIGN KEY(item_id) REFERENCES daily_knowledge_items(id) ON DELETE CASCADE
      )
    """);
    await db.execute('CREATE INDEX IF NOT EXISTS idx_knowledge_publish_day ON daily_knowledge_items(publish_day, id)');
  }

  static Future<void> clear(DatabaseExecutor db) async {
    await db.delete('daily_knowledge_decisions');
    await db.delete('daily_knowledge_items');
  }
}
