import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// 桌面端默认数据库目录的最后一段固定结构，与 sqflite_common_ffi 的默认路径一致。
const desktopDatabasesRelativePath = r'.dart_tool/sqflite_common_ffi/databases';

/// 把桌面端数据库目录固定为可执行文件所在目录，而不是进程工作目录。
///
/// sqflite_common_ffi 的 `getDatabasesPath()` 默认返回
/// `<cwd>/.dart_tool/sqflite_common_ffi/databases`。通过快捷方式启动时 cwd 是安装目录，
/// 数据恰好落在安装目录；但用 `explorer.exe <exe>` 等方式启动时 cwd 会变成
/// `C:\WINDOWS\system32`，SQLite 因无权限建库而报 error 14。
///
/// 以 exe 目录为锚点后，任何启动方式都指向同一位置，正常安装用户的数据路径不变。
/// 必须在任何 `LocalDb` / `CloudCacheDb` 访问之前调用。
Future<String> configureDesktopDatabasePath({String? executablePath}) async {
  final exe = executablePath ?? Platform.resolvedExecutable;
  final directory = p.join(
    p.dirname(exe),
    '.dart_tool',
    'sqflite_common_ffi',
    'databases',
  );
  await databaseFactory.setDatabasesPath(directory);
  return directory;
}
