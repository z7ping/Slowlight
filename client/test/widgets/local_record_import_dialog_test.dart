import 'dart:convert';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/db/record_schema.dart';
import 'package:slowlight/models/record_draft.dart';
import 'package:slowlight/repositories/local_record_repository.dart';
import 'package:slowlight/services/local_record_import_service.dart';
import 'package:slowlight/ui/fx.dart';
import 'package:slowlight/widgets/local_record_import_dialog.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/fx_test_host.dart';

void main() {
  test('selected file read enforces JSON name and byte bound', () async {
    final data = Uint8List.fromList(utf8.encode('{"items":[]}'));
    expect(await readRecordImportFile(XFile.fromData(data, path: 'a.json', name: 'a.json')), data);
    await expectLater(readRecordImportFile(XFile.fromData(data, path: 'a.txt', name: 'a.txt')),
        throwsFormatException);
    await expectLater(readRecordImportFile(XFile.fromData(Uint8List(0), path: 'a.json', name: 'a.json')),
        throwsFormatException);
    await expectLater(readRecordImportFile(XFile.fromData(
        Uint8List(maxRecordImportBytes + 1), path: 'large.json', name: 'large.json')), throwsFormatException);
  });

  group('local file import dialog', () {
    late Database db;
    late LocalRecordRepository repo;
    late Map<String,Object?> source;
    late Map<RecordKind,List<Map<String,Object?>>> types;
    late Uint8List data;
    setUp(() async {
      sqfliteFfiInit();
      db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await db.execute('PRAGMA foreign_keys = ON');
      await db.execute('CREATE TABLE tags (id INTEGER PRIMARY KEY, name TEXT)');
      await RecordSchema.ensureTables(db);
      repo = LocalRecordRepository.forTest(db);
      final type = (await repo.saveType(kind: RecordKind.output, name: '文章'))['id'] as int;
      source = await repo.saveSource(name: '导入测试源');
      types = {
        RecordKind.output: await repo.listTypes(RecordKind.output),
        RecordKind.summary: await repo.listTypes(RecordKind.summary),
      };
      final day = recordDay(DateTime.now());
      data = Uint8List.fromList(utf8.encode(jsonEncode({'items': [
        {'kind': 'output', 'external_id': 'a', 'type_id': type,
          'title': '有效记录', 'occurred_date': day},
        {'kind': 'output', 'external_id': 'b', 'type_id': 999999,
          'title': '无效类型记录', 'occurred_date': day},
      ]})));
    });
    tearDown(() => db.close());

    testWidgets('preview is read-only, explicit confirmation preserves partial results',
        (tester) async {
      final service = LocalRecordImportService.forTest(repo, () => true);
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(buildFxTestHost(home: Scaffold(body: Center(
        child: SizedBox(width: 560, child: LocalRecordImportDialog(
          service: service,
          loadConfiguration: () async => (sources: [source], types: types),
          pickFile: () async => XFile.fromData(data, path: 'records.json', name: 'records.json'),
        )),
      ))));
      await tester.pumpAndSettle();
      final select = find.byKey(const ValueKey('record-import.source'));
      tester.widget<FxSelect<int>>(select).onChanged!(source['id'] as int);
      await tester.pumpAndSettle();

      // The real SQLite service uses an isolate; perform the callbacks and
      // drain their asynchronous work in the real zone, then render the state.
      await tester.runAsync(() async {
        final button = tester.widget<FxButton>(find.byKey(const ValueKey('record-import.pick')));
        button.onPressed!();
        await Future<void>.delayed(const Duration(seconds: 1));
      });
      await tester.pumpAndSettle();
      expect(find.text('导入预览'), findsOneWidget);
      expect(await tester.runAsync(() => db.query('output_records')), isEmpty);
      await tester.runAsync(() async {
        final button = tester.widget<FxButton>(find.byKey(const ValueKey('record-import.confirm')));
        button.onPressed!();
        await Future<void>.delayed(const Duration(seconds: 1));
      });
      await tester.pumpAndSettle();
      expect(find.text('逐项结果'), findsOneWidget);
      expect(find.text('已确认 1 / 2 项；失败、未确认与未执行不计入成功。'), findsOneWidget);
      expect(await tester.runAsync(() => db.query('output_records')), hasLength(1));
      expect(find.byKey(const ValueKey('record-import.confirm')), findsNothing);
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });
  });
}
