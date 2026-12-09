import 'package:flutter/foundation.dart';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

import '../services/auth_service.dart';
import 'unified_tag_schema.dart';
import 'record_schema.dart';
import 'task_hierarchy_schema.dart';

/// Cloud Data Mode 专用的离线缓存数据库。
///
/// 与 Local Data 物理隔离，并按云端用户 ID 分库，避免：
/// - Cloud Pull 数据泄漏到 Local Data Mode；
/// - 不同云端账号复用彼此的 cache / sync_queue / sync_intents。
class CloudCacheDb {
  static final CloudCacheDb _instance = CloudCacheDb._();
  factory CloudCacheDb() => _instance;
  CloudCacheDb._();

  Database? _db;
  int? _accountId;
  Future<void> _lifecycle = Future<void>.value();

  /// 测试隔离用：非 null 时替代默认数据库目录（文件名仍按账号生成）。
  @visibleForTesting
  static String? debugDatabasesDirOverride;

  /// 仅用于确定性测试账号切换发生在异步打开期间。
  @visibleForTesting
  static Future<void> Function(int accountId)? debugBeforeOpen;

  int? get currentAccountId => _accountId;

  // Serialize opening and closing, including failed opens. A failed operation
  // must not poison the queue or expose a half-published account/handle pair.
  Future<T> _serialize<T>(Future<T> Function() action) {
    final result = _lifecycle.then((_) => action());
    _lifecycle = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  Future<Database> get database async {
    final accountId = (await AuthService.getUser())?.id;
    if (accountId == null || accountId <= 0) {
      throw StateError('Cloud cache requires an authenticated cloud user');
    }

    return _serialize(() async {
      if ((await AuthService.getUser())?.id != accountId) {
        throw StateError('Cloud account changed before opening cache');
      }
      if (_db != null && _accountId == accountId) return _db!;

      await _closeUnlocked();
      final beforeOpen = debugBeforeOpen;
      if (beforeOpen != null) await beforeOpen(accountId);
      final opened = await _open(accountId);
      try {
        if ((await AuthService.getUser())?.id != accountId) {
          throw StateError('Cloud account changed while opening cache');
        }
      } catch (_) {
        await opened.close();
        rethrow;
      }

      // Publish both fields together only after the account is revalidated.
      _db = opened;
      _accountId = accountId;
      return opened;
    });
  }

  Future<Database> _open(int accountId) async {
    final dbPath = debugDatabasesDirOverride ?? await getDatabasesPath();
    final path = join(dbPath, 'slowlight_cloud_cache_user_$accountId.db');
    return openDatabase(
      path,
      version: 17,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE lists (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        server_id INTEGER,
        name TEXT NOT NULL,
        icon TEXT DEFAULT '📋',
        color TEXT DEFAULT '#1890ff',
        sort_order INTEGER DEFAULT 0,
        is_inbox INTEGER DEFAULT 0,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        deleted_at TEXT,
        version INTEGER DEFAULT 1,
        sync_status TEXT DEFAULT 'synced',
        last_modified TEXT DEFAULT '',
        device_id TEXT DEFAULT ''
      )
    ''');

    await db.execute('''
      CREATE TABLE tasks (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        server_id INTEGER,
        list_id INTEGER NOT NULL,
        title TEXT NOT NULL,
        description TEXT DEFAULT '',
        due_date TEXT,
        due_time TEXT,
        is_completed INTEGER DEFAULT 0,
        is_cancelled INTEGER NOT NULL DEFAULT 0,
        completed_at TEXT,
        priority TEXT DEFAULT 'none',
        sort_order INTEGER DEFAULT 0,
        repeat_type TEXT DEFAULT 'none',
        repeat_interval INTEGER DEFAULT 1,
        repeat_days TEXT DEFAULT '',
        reminder_at TEXT,
        reminder_advance_minutes INTEGER DEFAULT 0,
        system_tag_id INTEGER,
        task_type TEXT DEFAULT 'daily',
        mood_before INTEGER DEFAULT 0,
        mood_after INTEGER DEFAULT 0,
        is_milestone INTEGER DEFAULT 0,
        related_quest_id INTEGER,
        obsidian_link TEXT DEFAULT '',
        output_level TEXT DEFAULT '',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        deleted_at TEXT,
        version INTEGER DEFAULT 1,
        sync_status TEXT DEFAULT 'synced',
        last_modified TEXT DEFAULT '',
        device_id TEXT DEFAULT '',
        FOREIGN KEY (list_id) REFERENCES lists(id)
      )
    ''');

    await db.execute('''
      CREATE TABLE tags (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        server_id INTEGER,
        name TEXT NOT NULL,
        color TEXT DEFAULT '#0075de',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        version INTEGER DEFAULT 1,
        sync_status TEXT DEFAULT 'synced',
        last_modified TEXT DEFAULT '',
        device_id TEXT DEFAULT ''
      )
    ''');

    await db.execute('''
      CREATE TABLE task_tags (
        task_id INTEGER NOT NULL,
        tag_id INTEGER NOT NULL,
        PRIMARY KEY (task_id, tag_id),
        FOREIGN KEY (task_id) REFERENCES tasks(id) ON DELETE CASCADE,
        FOREIGN KEY (tag_id) REFERENCES tags(id) ON DELETE CASCADE
      )
    ''');

    await db.execute('''
      CREATE TABLE system_tags (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        server_id INTEGER,
        name TEXT NOT NULL,
        icon TEXT NOT NULL,
        color TEXT NOT NULL,
        dimension_key TEXT DEFAULT '',
        is_default INTEGER DEFAULT 0,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        version INTEGER DEFAULT 1,
        sync_status TEXT DEFAULT 'synced',
        last_modified TEXT DEFAULT '',
        device_id TEXT DEFAULT ''
      )
    ''');

    await db.execute('''
      CREATE TABLE habits (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        server_id INTEGER,
        name TEXT NOT NULL,
        icon TEXT DEFAULT '✅',
        color TEXT DEFAULT '#52c41a',
        frequency TEXT DEFAULT 'daily',
        schedule_rule TEXT NOT NULL DEFAULT '{}',
        record_type TEXT NOT NULL DEFAULT 'legacy',
        record_unit TEXT NOT NULL DEFAULT '次',
        record_time_label TEXT NOT NULL DEFAULT '',
        allow_multiple_per_day INTEGER NOT NULL DEFAULT 0,
        goal_period TEXT NOT NULL DEFAULT 'none',
        goal_metric TEXT NOT NULL DEFAULT 'events',
        goal_value INTEGER NOT NULL DEFAULT 0,
        goal_history TEXT NOT NULL DEFAULT '[]',
        cancelled_occurrence_keys TEXT,
        target_days INTEGER DEFAULT 0,
        streak_count INTEGER DEFAULT 0,
        preferred_period TEXT DEFAULT '',
        system_tag_id INTEGER,
        generate_task INTEGER DEFAULT 0,
        duration_min INTEGER DEFAULT 0,
        show_checkin_dialog INTEGER DEFAULT 0,
        specific_time TEXT DEFAULT '',
        reminder_at TEXT DEFAULT '{}',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        deleted_at TEXT,
        version INTEGER DEFAULT 1,
        sync_status TEXT DEFAULT 'synced',
        last_modified TEXT DEFAULT '',
        device_id TEXT DEFAULT ''
      )
    ''');

    await db.execute('''
      CREATE TABLE habit_logs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        server_id INTEGER,
        habit_id INTEGER NOT NULL,
        date TEXT NOT NULL,
        occurrence_key TEXT,
        client_key TEXT,
        occurred_at TEXT,
        count_value INTEGER,
        period TEXT DEFAULT '',
        duration_min INTEGER DEFAULT 0,
        note TEXT DEFAULT '',
        task_id INTEGER,
        created_at TEXT NOT NULL,
        version INTEGER DEFAULT 1,
        sync_status TEXT DEFAULT 'synced',
        last_modified TEXT DEFAULT '',
        device_id TEXT DEFAULT '',
        FOREIGN KEY (habit_id) REFERENCES habits(id) ON DELETE CASCADE
      )
    ''');

    await db.execute('''
      CREATE TABLE sync_queue (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        entity_type TEXT NOT NULL,
        entity_local_id INTEGER NOT NULL,
        entity_server_id INTEGER,
        operation TEXT NOT NULL,
        payload TEXT,
        retry_count INTEGER DEFAULT 0,
        last_error TEXT DEFAULT '',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');

    await ensureSyncIntents(db);
    await _createReflections(db);
    await UnifiedTagSchema.ensureTables(db);
    await RecordSchema.ensureTables(db);
    await ensureRecordSyncProjection(db);
    await _ensureRestHistory(db);
    await TaskHierarchySchema.ensure(db);
    await _ensureHierarchyProtocol(db);

    await db.execute(
        'CREATE INDEX idx_cloud_tasks_list_id ON tasks(list_id)');
    await db.execute(
        'CREATE INDEX idx_cloud_tasks_sync_status ON tasks(sync_status)');
    await db.execute(
        'CREATE INDEX idx_cloud_habits_sync_status ON habits(sync_status)');
    await db.execute(
        'CREATE INDEX idx_cloud_habit_logs_habit_id ON habit_logs(habit_id)');
    await db.execute('CREATE UNIQUE INDEX idx_cloud_habit_occurrence ON habit_logs(habit_id, occurrence_key)');
    await db.execute('CREATE UNIQUE INDEX idx_cloud_habit_client_key ON habit_logs(client_key) WHERE client_key IS NOT NULL');
    await db.execute(
        'CREATE INDEX idx_cloud_sync_queue_entity ON sync_queue(entity_type, entity_local_id)');
    await db.execute(
        'CREATE INDEX idx_cloud_sync_queue_retry ON sync_queue(retry_count)');
    await db.execute(
        'CREATE UNIQUE INDEX idx_cloud_lists_server_id ON lists(server_id) WHERE server_id IS NOT NULL');
    await db.execute(
        'CREATE UNIQUE INDEX idx_cloud_tasks_server_id ON tasks(server_id) WHERE server_id IS NOT NULL');
    await db.execute(
        'CREATE UNIQUE INDEX idx_cloud_tags_server_id ON tags(server_id) WHERE server_id IS NOT NULL');
    await db.execute(
        'CREATE UNIQUE INDEX idx_cloud_system_tags_server_id ON system_tags(server_id) WHERE server_id IS NOT NULL');
    await db.execute(
        'CREATE UNIQUE INDEX idx_cloud_habits_server_id ON habits(server_id) WHERE server_id IS NOT NULL');
    await db.execute(
        'CREATE UNIQUE INDEX idx_cloud_habit_logs_server_id ON habit_logs(server_id) WHERE server_id IS NOT NULL');
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 8) {
      final names = (await db.rawQuery('PRAGMA table_info(habits)'))
          .map((row) => row['name'].toString()).toSet();
      if (!names.contains('goal_history')) {
        await db.execute("ALTER TABLE habits ADD COLUMN goal_history TEXT NOT NULL DEFAULT '[]'");
      }
    }
    if (oldVersion < 7) {
      final names = (await db.rawQuery('PRAGMA table_info(habits)'))
          .map((row) => row['name'].toString()).toSet();
      for (final entry in <String, String>{
        'allow_multiple_per_day': 'INTEGER NOT NULL DEFAULT 0',
        'goal_period': "TEXT NOT NULL DEFAULT 'none'",
        'goal_metric': "TEXT NOT NULL DEFAULT 'events'",
        'goal_value': 'INTEGER NOT NULL DEFAULT 0',
      }.entries) {
        if (!names.contains(entry.key)) {
          await db.execute('ALTER TABLE habits ADD COLUMN ${entry.key} ${entry.value}');
        }
      }
      final logNames = (await db.rawQuery('PRAGMA table_info(habit_logs)'))
          .map((row) => row['name'].toString()).toSet();
      if (!logNames.contains('client_key')) {
        await db.execute('ALTER TABLE habit_logs ADD COLUMN client_key TEXT');
      }
      await db.execute('CREATE UNIQUE INDEX IF NOT EXISTS idx_cloud_habit_client_key ON habit_logs(client_key) WHERE client_key IS NOT NULL');
    }
    if (oldVersion < 6) {
      final habitColumns = await db.rawQuery("PRAGMA table_info(habits)");
      for (final entry in <String, String>{
        'record_type': "TEXT NOT NULL DEFAULT 'legacy'",
        'record_unit': "TEXT NOT NULL DEFAULT '次'",
        'record_time_label': "TEXT NOT NULL DEFAULT ''",
      }.entries) {
        if (!habitColumns.any((c) => c['name'] == entry.key)) {
          await db.execute('ALTER TABLE habits ADD COLUMN ${entry.key} ${entry.value}');
        }
      }
      final columns = await db.rawQuery("PRAGMA table_info(habit_logs)");
      final names = columns.map((c) => c["name"]).toSet();
      if (!names.contains("occurrence_key")) await db.execute("ALTER TABLE habit_logs ADD COLUMN occurrence_key TEXT");
      if (!names.contains("occurred_at")) await db.execute("ALTER TABLE habit_logs ADD COLUMN occurred_at TEXT");
      if (!names.contains("count_value")) await db.execute("ALTER TABLE habit_logs ADD COLUMN count_value INTEGER");
      await db.execute("CREATE UNIQUE INDEX IF NOT EXISTS idx_cloud_habit_occurrence ON habit_logs(habit_id, occurrence_key)");
    }
    if (oldVersion < 5) {
      final columns = await db.rawQuery('PRAGMA table_info(habits)');
      if (!columns.any((column) => column['name'] == 'schedule_rule')) {
        await db.execute("ALTER TABLE habits ADD COLUMN schedule_rule TEXT NOT NULL DEFAULT '{}'");
      }
    }
    if (oldVersion < 2) {
      await ensureSyncIntents(db);
    }
    if (oldVersion < 3) {
      await _createReflections(db);
    }
    if (oldVersion < 4) {
      await UnifiedTagSchema.ensureTables(db);
    }
    if (oldVersion < 10) {
      await RecordSchema.ensureTables(db);
    }
    if (oldVersion < 11) {
      await ensureRecordSyncProjection(db);
    }
    if (oldVersion < 12) await _ensureRestHistory(db);
    if (oldVersion < 13) await TaskHierarchySchema.ensure(db);
    if (oldVersion < 14) await _ensureHierarchyProtocol(db);
    if (oldVersion < 16) {
      await db.execute('ALTER TABLE habits ADD COLUMN cancelled_occurrence_keys TEXT');
    }
    if (oldVersion < 15) {
      await db.execute('ALTER TABLE tasks ADD COLUMN is_cancelled INTEGER NOT NULL DEFAULT 0');
    }
    if (oldVersion < 17) {
      final columns=await db.rawQuery('PRAGMA table_info(reflections)');
      if (!columns.any((row)=>row['name']=='server_revision')) {
        await db.execute('ALTER TABLE reflections ADD COLUMN server_revision TEXT');
      }
    }
  }

  static Future<void> _ensureHierarchyProtocol(DatabaseExecutor db) async {
    final columns = await db.rawQuery('PRAGMA table_info(tasks)');
    if (!columns.any((c) => c['name'] == 'hierarchy_protocol')) {
      await db.execute('ALTER TABLE tasks ADD COLUMN hierarchy_protocol INTEGER NOT NULL DEFAULT 0');
    }
  }

  // Exact window snapshots, not a second mutable source of truth.
  static Future<void> _ensureRestHistory(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS cloud_rest_history (
        range_start TEXT NOT NULL,
        range_end TEXT NOT NULL,
        payload TEXT NOT NULL,
        fetched_at TEXT NOT NULL,
        PRIMARY KEY(range_start, range_end)
      )
    ''');
  }

  // Account-scoped cursor commits with the new-domain graph. Remote targets
  // are not fake local IDs: Cloud Cache has no work_sessions table.
  static Future<void> ensureRecordSyncProjection(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS record_sync_state (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        cursor TEXT NOT NULL,
        last_full_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS cloud_record_links (
        record_kind TEXT NOT NULL CHECK (record_kind IN ('output','summary')),
        record_id INTEGER NOT NULL,
        target_kind TEXT NOT NULL CHECK (target_kind IN ('task','habit','session')),
        target_server_id INTEGER NOT NULL,
        available INTEGER NOT NULL CHECK (available IN (0,1)),
        created_at TEXT NOT NULL,
        PRIMARY KEY (record_kind, record_id, target_kind, target_server_id)
      )
    ''');
  }

  static Future<void> ensureSyncIntents(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sync_intents (
        entity_type TEXT NOT NULL,
        entity_local_id INTEGER NOT NULL,
        intent TEXT NOT NULL,
        value TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        PRIMARY KEY (entity_type, entity_local_id, intent)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_cloud_sync_intents_entity '
      'ON sync_intents(entity_type, entity_local_id)',
    );
  }

  Future<void> _createReflections(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS reflections (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        server_id INTEGER,
        entry_type TEXT NOT NULL DEFAULT 'reflection',
        question_id TEXT,
        dimension_key TEXT,
        content TEXT NOT NULL,
        context_json TEXT NOT NULL DEFAULT '{}',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        server_revision TEXT,
        sync_status TEXT NOT NULL DEFAULT 'synced'
      )
    ''');
    await db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_cloud_reflections_server_id '
      'ON reflections(server_id) WHERE server_id IS NOT NULL',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_cloud_reflections_created_at '
      'ON reflections(created_at DESC)',
    );
  }

  /// Reset only the confirmed record projection, not legacy data or the
  /// durable outbox. Refuse any pending/unknown/conflicting operation.
  /// Must be called through the single-flight cloud coordinator.
  static Future<void> resetRecordProjection(Database db,
      {required Future<bool> Function() valid}) async {
    if(!await valid())throw StateError('云端账号已变化');
    await db.transaction((txn) async {
      final pending=await txn.query('sync_intents',columns:['entity_local_id'],
        where:"entity_type IN ('output_records','summary_records')",limit:1);
      if(pending.isNotEmpty)throw StateError('存在待处理记录操作，不能重置缓存');
      for(final table in RecordSchema.migrationPrimaryTables){
        final dirty=await txn.query(table,columns:['id'],
          where:"sync_status IS NULL OR sync_status <> 'synced' OR server_id IS NULL",limit:1);
        if(dirty.isNotEmpty)throw StateError('存在未确认记录数据，不能重置缓存');
      }
      await txn.delete('cloud_record_links');
      await RecordSchema.clear(txn);
      await txn.delete('record_sync_state');
      if(!await valid())throw StateError('云端账号已变化');
    });
  }

  Future<void> close() => _serialize(_closeUnlocked);

  Future<void> _closeUnlocked() async {
    final db = _db;
    _db = null;
    _accountId = null;
    if (db != null) await db.close();
  }
}
