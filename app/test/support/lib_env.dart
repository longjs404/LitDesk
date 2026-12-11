import 'dart:io';

import 'package:litdesk/core/db.dart';
import 'package:litdesk/core/glossary.dart';
import 'package:litdesk/core/sync.dart';
import 'package:path/path.dart' as p;

import 'env.dart';
import 'fixture_lib.dart';

/// 建一个合成文献库并完成同步，返回数据库。
Future<LitDb> syncedLibrary(Directory tmp) async {
  final enl = makeLibrary(p.join(tmp.path, 'lib'));
  final db = LitDb.open(p.join(tmp.path, 'home', 'litdesk.db'));
  seedGlossary(db.db, loadSeedTables());
  await Syncer(db, LibrarySettings(enlPath: enl)).run();
  return db;
}

String uidByTitle(LitDb db, String prefix) =>
    db.select("select uid from papers where title like ? and status='active'", ['$prefix%']).first['uid'] as String;
