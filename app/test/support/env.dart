import 'dart:io';

import 'package:enough_convert/enough_convert.dart';
import 'package:litdesk/core/glossary.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

List<int> gbkBytes(String s) => const GbkCodec().encode(s);

/// 读内置术语表（测试里直接读 assets 目录，不经过 Flutter 的资源包）。
List<SeedTable> loadSeedTables() {
  final dir = Directory('assets/glossary').existsSync() ? Directory('assets/glossary') : Directory('app/assets/glossary');
  final files = dir.listSync().whereType<File>().where((f) => f.path.endsWith('.csv')).toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  return [for (final f in files) SeedTable(p.basenameWithoutExtension(f.path), f.readAsStringSync())];
}

/// 用另一个连接对库加排他锁（模拟 EndNote 正在写），返回解锁函数。
void Function() openSqliteForLock(String path) {
  final db = sqlite3.open(path);
  db.execute('begin exclusive');
  return () {
    db.execute('rollback');
    db.close();
  };
}
