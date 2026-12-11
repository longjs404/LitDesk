import 'package:sqlite3/sqlite3.dart';

import 'csv.dart';
import 'util.dart';

/// 术语词表：规范词、同义词（中英文、缩写）与类别。
///
/// 检索时把查询里的术语展开成中英文同义词（“冻土”能搜到只写 permafrost 的文献）；
/// 横向对比里的术语异同、方法/数据/区域栏目的离线填写也用它。内置 10 张水文气象术语表，可由用户增删。

const seedVersion = 3;
const termKinds = ['主题', '方法', '对象', '区域', '数据', '其它'];
const userTable = '自定义';

class SeedTable {
  SeedTable(this.name, this.csv);

  final String name;
  final String csv;
}

class Term {
  Term({required this.id, required this.term, required this.kind, required this.table, this.parentId, this.origin = ''});

  final int id;
  final String term;
  final String kind;
  final String table;
  final int? parentId;
  final String origin;
  final List<String> aliases = [];
}

/// 两个字母以内的缩写（AR、ET、TP）在正文里歧义太大，只在用户亲自输入时才参与检索。
bool isShortAbbr(String alias) => RegExp(r'^[A-Za-z]{1,2}$').hasMatch(alias);

List<({String term, String kind, List<String> aliases})> parseSeedCsv(String text) {
  final rows = parseCsv(text);
  if (rows.isEmpty) return const [];
  final head = [for (final h in rows.first) h.trim().toLowerCase()];
  int col(String n) => head.indexOf(n);
  final ti = col('term'), ki = col('kind'), ai = col('aliases');
  final out = <({String term, String kind, List<String> aliases})>[];
  for (final r in rows.skip(1)) {
    String at(int i) => i >= 0 && i < r.length ? r[i].trim() : '';
    final term = at(ti);
    if (term.isEmpty) continue;
    out.add((
      term: term,
      kind: at(ki).isEmpty ? '主题' : at(ki),
      aliases: [for (final a in at(ai).split('|')) if (a.trim().isNotEmpty) a.trim()],
    ));
  }
  return out;
}

/// 把内置术语表写入词表。只在版本有变化时执行；用户删掉的内置词条不会被再次加回来。
int seedGlossary(Database db, List<SeedTable> tables) {
  final row = db.select("select value from meta where key='glossary_seed'");
  final state = row.isEmpty ? <String, dynamic>{} : asMap(row.first['value']);
  if (state['version'] == seedVersion) return 0;
  final offered = <String>{...strList(state['offered'])};
  var n = 0;
  db.execute('begin');
  try {
    for (final t in tables) {
      for (final r in parseSeedCsv(t.csv)) {
        final ex = db.select('select id, tbl from vocab where term=?', [r.term]);
        int vid;
        if (ex.isEmpty && offered.contains(r.term)) continue;
        if (ex.isEmpty) {
          db.execute("insert into vocab(term, kind, origin, tbl) values(?,?, 'seed', ?)", [r.term, r.kind, t.name]);
          vid = db.lastInsertRowId;
          n++;
        } else {
          vid = ex.first['id'] as int;
          if (asStr(ex.first['tbl']).isEmpty) db.execute('update vocab set tbl=? where id=?', [t.name, vid]);
        }
        for (final a in r.aliases) {
          if (a != r.term) db.execute('insert or ignore into vocab_alias(alias, vocab_id) values(?,?)', [a, vid]);
        }
        offered.add(r.term);
      }
    }
    db.execute("update vocab set tbl=? where tbl='' or tbl is null", [userTable]);
    db.execute(
      "insert into meta(key, value) values('glossary_seed', ?) on conflict(key) do update set value=excluded.value",
      [
        jsonStr({'version': seedVersion, 'offered': offered.toList()..sort()}),
      ],
    );
    db.execute('commit');
  } catch (_) {
    db.execute('rollback');
    rethrow;
  }
  return n;
}

class Vocab {
  Vocab(Database db) {
    for (final r in db.select('select id, term, kind, parent_id, origin, tbl from vocab')) {
      final id = r['id'] as int;
      terms[id] = Term(
        id: id,
        term: asStr(r['term']),
        kind: asStr(r['kind']),
        table: asStr(r['tbl']).isEmpty ? userTable : asStr(r['tbl']),
        parentId: r['parent_id'] as int?,
        origin: asStr(r['origin']),
      );
    }
    for (final r in db.select('select alias, vocab_id from vocab_alias')) {
      terms[r['vocab_id']]?.aliases.add(asStr(r['alias']));
    }
    for (final t in terms.values) {
      for (final name in [t.term, ...t.aliases]) {
        _lookup.putIfAbsent(normalize(name).trim(), () => t.id);
      }
    }
    _ordered = _lookup.entries.toList()..sort((a, b) => b.key.length - a.key.length);
  }

  final Map<int, Term> terms = {};
  final Map<String, int> _lookup = {};
  late final List<MapEntry<String, int>> _ordered;

  /// 同义写法 → 规范词条；不在词表里返回 null。
  Term? canonical(String name) {
    final id = _lookup[normalize(name).trim()];
    return id == null ? null : terms[id];
  }

  List<String> variants(int vid, [String typed = '']) {
    final t = terms[vid]!;
    var out = [
      t.term,
      for (final a in t.aliases)
        if (!isShortAbbr(a) || normalize(a) == normalize(typed)) a,
    ];
    if (isShortAbbr(t.term) && normalize(t.term) != normalize(typed)) out = out.sublist(1);
    return out;
  }

  /// 在查询里找词表术语，最长优先、互不重叠。返回 [(起, 止, id, 命中的写法)]。
  List<(int, int, int, String)> matchQuery(String q) {
    final s = normalize(q);
    final taken = List<bool>.filled(s.length, false);
    final hits = <(int, int, int, String)>[];
    for (final e in _ordered) {
      final name = e.key;
      if (name.length < 2) continue;
      final asciiStart = RegExp(r'^[0-9a-z]').hasMatch(name);
      final asciiEnd = RegExp(r'[0-9a-z]$').hasMatch(name);
      final pat = RegExp(
        (asciiStart ? r'(?<![0-9a-z])' : '') + RegExp.escape(name) + (asciiEnd ? r'(?:s|es)?(?![0-9a-z])' : ''),
      );
      for (final m in pat.allMatches(s)) {
        var free = true;
        for (var i = m.start; i < m.end; i++) {
          if (taken[i]) {
            free = false;
            break;
          }
        }
        if (!free) continue;
        for (var i = m.start; i < m.end; i++) {
          taken[i] = true;
        }
        hits.add((m.start, m.end, e.value, q.length == s.length ? q.substring(m.start, m.end) : name));
      }
    }
    hits.sort((a, b) => a.$1 - b.$1);
    return hits;
  }
}

/// 导入术语表 CSV（列：term, kind, aliases[, parent][, table]；同义词用 | 分隔）。
Map<String, int> importGlossaryCsv(Database db, String text, {String table = ''}) {
  final rows = parseCsv(text);
  if (rows.isEmpty) throw const FormatException('文件是空的');
  final head = [for (final h in rows.first) h.trim().toLowerCase()];
  int col(List<String> names) {
    for (final n in names) {
      final i = head.indexOf(n);
      if (i >= 0) return i;
    }
    return -1;
  }

  final ti = col(['term', '规范词', '术语']);
  if (ti < 0) throw const FormatException('没有找到 term（规范词）这一列。第一行应是表头：term,kind,aliases');
  final ki = col(['kind', '类别']), ai = col(['aliases', '同义词']), pi = col(['parent', '上位词']);
  final bi = col(['table', 'tbl', '术语表']);
  var added = 0, existing = 0, aliases = 0;
  final parents = <(int, String)>[];
  db.execute('begin');
  for (final r in rows.skip(1)) {
    String at(int i) => i >= 0 && i < r.length ? r[i].trim() : '';
    final term = at(ti);
    if (term.isEmpty) continue;
    var kind = at(ki);
    if (!termKinds.contains(kind)) kind = '主题';
    final tbl = at(bi).isNotEmpty ? at(bi) : (table.isNotEmpty ? table : userTable);
    final ex = db.select('select id from vocab where term=?', [term]);
    int vid;
    if (ex.isEmpty) {
      db.execute("insert into vocab(term, kind, origin, tbl) values(?,?, 'user', ?)", [term, kind, tbl]);
      vid = db.lastInsertRowId;
      added++;
    } else {
      vid = ex.first['id'] as int;
      existing++;
    }
    for (final a in at(ai).split(RegExp(r'[|\n;；]+'))) {
      final x = a.trim();
      if (x.isEmpty || normalize(x) == normalize(term)) continue;
      db.execute('insert or ignore into vocab_alias(alias, vocab_id) values(?,?)', [x, vid]);
      aliases += db.updatedRows;
    }
    if (at(pi).isNotEmpty) parents.add((vid, at(pi)));
  }
  for (final (vid, parent) in parents) {
    final r = db.select('select id from vocab where term=?', [parent]);
    if (r.isNotEmpty && r.first['id'] != vid) db.execute('update vocab set parent_id=? where id=?', [r.first['id'], vid]);
  }
  db.execute('commit');
  return {'added': added, 'existing': existing, 'aliases_added': aliases};
}

String exportGlossaryCsv(Database db) {
  final v = Vocab(db);
  final list = v.terms.values.toList()..sort((a, b) => '${a.table}${a.term}'.compareTo('${b.table}${b.term}'));
  return toCsv([
    ['term', 'kind', 'aliases', 'parent', 'table'],
    for (final t in list) [t.term, t.kind, t.aliases.join('|'), v.terms[t.parentId]?.term ?? '', t.table],
  ]);
}
