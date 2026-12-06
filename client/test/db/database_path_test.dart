import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:slowlight/db/database_path.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfiNoIsolate;

  late String originalPath;
  late String originalCwd;

  setUp(() async {
    originalPath = await databaseFactory.getDatabasesPath();
    originalCwd = Directory.current.path;
  });

  tearDown(() async {
    await databaseFactory.setDatabasesPath(originalPath);
    Directory.current = Directory(originalCwd);
  });

  test('桌面数据库目录锚定 exe 目录，与 cwd 无关', () async {
    final exe = p.join('opt', 'slowlight', 'Slowlight.exe');
    final expected = p.join(
      p.dirname(exe),
      '.dart_tool',
      'sqflite_common_ffi',
      'databases',
    );

    final cwdBefore = Directory.current.path;
    final resolved = await configureDesktopDatabasePath(executablePath: exe);

    expect(resolved, expected);
    expect(await databaseFactory.getDatabasesPath(), expected);
    expect(Directory.current.path, cwdBefore, reason: '配置数据库路径不应改变进程工作目录');
  });

  test('不同 cwd 下同一 exe 得到相同数据库目录', () async {
    final exe = p.join('opt', 'slowlight', 'Slowlight.exe');
    final first = await configureDesktopDatabasePath(executablePath: exe);

    Directory.current = Directory.systemTemp;
    final second = await configureDesktopDatabasePath(executablePath: exe);

    expect(second, first);
  });
}
