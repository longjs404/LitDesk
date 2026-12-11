import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

/// 测试夹具：按 test/fixtures/library.json 造一个与 EndNote 21 库结构兼容的 .enl（SQLite）和附件目录。

const _cols = [
  'trash_state', 'reference_type', 'author', 'year', 'title', 'secondary_title', 'volume', 'number', 'pages', //
  'keywords', 'abstract', 'label', 'url', 'notes', 'research_notes', 'electronic_resource_number', 'rating',
  'language', 'type_of_work', 'custom_3', 'added_to_library', 'record_last_updated', 'author_address',
];

const _earlyHints = {
  'Summary': '*写完笔记之后最后填，概述文章的内容，以后查阅笔记的时候先看这一段。*',
  'Research Objective(s)': '*作者的研究目标是什么？*',
  'Method(s)': '*作者解决问题的方法/算法是什么？*',
  'Evaluation': '*作者如何评估自己的方法？*',
  'Conclusion': '*作者给出了哪些结论？*',
  'Notes(optional)': '*不在以上列表中，但需要特别记录的笔记。*',
};

String fixtureDir() {
  for (final c in ['test/fixtures', 'app/test/fixtures']) {
    if (Directory(c).existsSync()) return c;
  }
  throw StateError('找不到 test/fixtures');
}

List<Map<String, dynamic>> fixtureRecords() {
  final m = jsonDecode(File(p.join(fixtureDir(), 'library.json')).readAsStringSync()) as Map;
  final list = m['records'] as List;
  return [
    for (var i = 0; i < list.length; i++) {...Map<String, dynamic>.from(list[i] as Map), 'pdf_file': 'paper${i + 1}.pdf'},
  ];
}

String mdFor(Map<String, dynamic> r) {
  final num = '${r['custom_3'] ?? ''}'.split('-').first;
  final secs = Map<String, dynamic>.from((r['md_sections'] ?? {}) as Map);
  final b = StringBuffer();
  if (r['md'] == 'early') {
    b.writeln('[toc]\n\n# Paper Num： $num\n\n# Main Info\n');
    b.writeln('- **title:** ${r['title']}');
    b.writeln('- **other info:** \n|author | year | IF |DOI |read time |\n|:---:|:---:|:---:|:---:|:---:|');
    b.writeln('| ${r['author'].toString().split('\r').first} |${r['year']}07 |6.16 |- |20220924 |');
    for (final e in secs.entries) {
      b.writeln('# ${e.key}\n');
      if (_earlyHints[e.key] != null) b.writeln('${_earlyHints[e.key]}\n');
      b.writeln('${e.value}\n');
    }
  } else {
    b.writeln('[toc]\n\n# Paper Num： $num\n\n我将仔细阅读这篇文献。\n\n---\n');
    b.writeln('# 文章基本信息\n\n- **标题**: ${r['title']}\n- **DOI**: ${r['electronic_resource_number'] ?? ''}\n\n---\n');
    for (final e in secs.entries) {
      b.writeln('# ${e.key}\n\n${e.value}\n\n---\n');
    }
    b.writeln('**补充说明**：本文具有参考价值。');
  }
  return b.toString().replaceAll('\n', '\r\n');
}

/// 在 root 下创建 Test.enl 和 Test.Data/PDF/...，返回 .enl 路径。
String makeLibrary(String root, {List<Map<String, dynamic>>? records}) {
  Directory(root).createSync(recursive: true);
  final enl = p.join(root, 'Test.enl');
  if (File(enl).existsSync()) File(enl).deleteSync();
  final db = sqlite3.open(enl);
  db.createCollation(name: 'ENCI_Base', function: (a, b) => (a ?? '').toLowerCase().compareTo((b ?? '').toLowerCase()));
  db.execute(
    'CREATE TABLE refs(id INTEGER PRIMARY KEY AUTOINCREMENT, ${_cols.map((c) => (c == 'trash_state' || c == 'reference_type') ? '$c INTEGER NOT NULL DEFAULT 0' : "$c TEXT NOT NULL DEFAULT ''${(c == 'title' || c == 'author') ? ' COLLATE ENCI_Base' : ''}").join(', ')})',
  );
  db.execute('CREATE TABLE file_res(refs_id INTEGER NOT NULL, file_path TEXT NOT NULL, file_type INTEGER NOT NULL, file_pos INTEGER NOT NULL)');
  db.execute('CREATE TABLE groups(group_id INTEGER PRIMARY KEY AUTOINCREMENT, recs_stamp INT, spec BLOB, members BLOB)');
  db.execute('CREATE TABLE tag_groups(group_id INTEGER PRIMARY KEY AUTOINCREMENT, spec BLOB)');
  db.execute('CREATE TABLE tag_members(tag_ids TEXT)');
  db.execute('CREATE TABLE misc(code INT, subcode INT, value BLOB)');
  final pdfRoot = p.join(root, 'Test.Data', 'PDF');
  final recs = records ?? fixtureRecords();
  final groupIds = <int>[];
  for (var n = 0; n < recs.length; n++) {
    final r = Map<String, dynamic>.from(recs[n]);
    final row = <String, Object?>{
      for (final c in _cols)
        if (r.containsKey(c)) c: (c == 'trash_state' || c == 'reference_type') ? int.parse('${r[c]}') : '${r[c]}',
    };
    row.putIfAbsent('added_to_library', () => '1790000000');
    row.putIfAbsent('record_last_updated', () => '1790000000');
    final cols = row.keys.toList();
    db.execute('insert into refs(${cols.join(',')}) values(${List.filled(cols.length, '?').join(',')})', row.values.toList());
    final rid = db.lastInsertRowId;
    db.execute('insert into tag_members(rowid, tag_ids) values(?, ?)', [rid, r['tag'] == true ? ' 1 ' : '']);
    if (r['group'] == true || n == 0) groupIds.add(rid);
    final dir = (n + 1).toString().padLeft(4, '0');
    var pos = 0;
    if (r['md'] == 'current' || r['md'] == 'early' || r['md'] == 'missing') {
      final rel = '$dir/markdown.md';
      db.execute('insert into file_res values(?,?,?,?)', [rid, rel, 0, pos++]);
      if (r['md'] != 'missing') {
        final f = File(p.join(pdfRoot, rel))..createSync(recursive: true);
        f.writeAsStringSync(mdFor(r));
      }
    }
    if (r['pdf'] == true) {
      final rel = '$dir/paper.pdf';
      db.execute('insert into file_res values(?,?,?,?)', [rid, rel, 1, pos++]);
      final src = File(p.join(fixtureDir(), 'pdf', '${r['pdf_file']}'));
      final f = File(p.join(pdfRoot, rel))..createSync(recursive: true);
      f.writeAsBytesSync(src.readAsBytesSync());
    }
  }
  final members = ByteData(4 * (2 + groupIds.length));
  members.setUint32(0, 0x02000000, Endian.little);
  members.setUint32(4, groupIds.length, Endian.little);
  for (var i = 0; i < groupIds.length; i++) {
    members.setUint32(8 + 4 * i, groupIds[i], Endian.little);
  }
  db.execute('insert into groups(recs_stamp, spec, members) values(1, ?, ?)', [
    utf8.encode('<group><name>frozen</name><id>G-1</id><type>TYPE;3</type></group>'),
    members.buffer.asUint8List(),
  ]);
  db.execute('insert into tag_groups(spec) values(?)', [utf8.encode('<group><name>read again</name><rule>COLOR;ff8000</rule></group>')]);
  Directory(p.join(pdfRoot, '9999')).createSync(recursive: true);
  File(p.join(pdfRoot, '9999', 'markdown.md')).writeAsStringSync('# 孤立笔记\n\n没有关联到任何记录\n');
  db.close();
  return enl;
}
