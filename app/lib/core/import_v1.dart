import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'compare/model.dart';
import 'compare/store.dart';
import 'db.dart';
import 'linkage.dart';
import 'util.dart';

/// 导入 LitDesk 1.0 的数据：保存的文献组、主题文献矩阵（变成对比）、摘要译文、“不发送给 API”标记。
/// 1.0 的数据库只读打开，不做任何修改。可以重复导入：已经导入过的矩阵跳过，文献组按名字覆盖。
class V1ImportResult {
  int papers = 0, matched = 0, sets = 0, comparisons = 0, skipped = 0, translations = 0, noApi = 0;
  final List<String> notes = [];

  String get summary => [
    '1.0 中 $papers 篇文献，对上 $matched 篇',
    '文献组 $sets 个',
    '对比 $comparisons 个${skipped > 0 ? '（$skipped 个之前导入过，跳过）' : ''}',
    '摘要译文 $translations 条',
    '“不发送给 API”标记 $noApi 篇',
  ].join('，');
}

bool _hasTable(Database d, String name) =>
    d.select("select 1 from sqlite_master where type='table' and name=?", [name]).isNotEmpty;

V1ImportResult importV1(LitDb db, String v1DbPath) {
  if (!File(v1DbPath).existsSync()) throw ArgumentError('找不到 1.0 的数据库：$v1DbPath');
  final src = sqlite3.open(v1DbPath, mode: OpenMode.readOnly);
  final res = V1ImportResult();
  try {
    if (!_hasTable(src, 'papers')) throw ArgumentError('这不是 LitDesk 1.0 的数据库（没有 papers 表）');
    // 1.0 uid → 2.0 uid：按 DOI、EndNote 记录号、标题对应
    final map = <String, String>{};
    final noApi = <String>{};
    final cols = {for (final r in src.select('pragma table_info(papers)')) asStr(r['name'])};
    for (final r in src.select("select * from papers where status != 'trashed'")) {
      res.papers++;
      final uid2 = findPaperUid(db, doi: asStr(r['doi']), enlId: r['enl_id'] as int?, title: asStr(r['title']));
      if (uid2 == null) continue;
      map[asStr(r['uid'])] = uid2;
      res.matched++;
      if (cols.contains('no_api') && (r['no_api'] as int? ?? 0) != 0) noApi.add(uid2);
    }
    List<String> mapUids(Object? raw) => [
      for (final u in strList(raw))
        if (map.containsKey(u)) map[u]!,
    ];

    db.db.execute('begin');
    try {
      for (final uid in noApi) {
        db.exec('update papers set no_api=1 where uid=?', [uid]);
      }
      res.noApi = noApi.length;

      if (_hasTable(src, 'translations')) {
        for (final r in src.select("select text_hash, text, model, created from translations where lang='zh'")) {
          db.exec('insert or ignore into translations(hash, src, dst, model, created) values(?,?,?,?,?)', [
            r['text_hash'],
            '',
            r['text'],
            asStr(r['model']),
            asStr(r['created']),
          ]);
          if (db.db.updatedRows > 0) res.translations++;
        }
      }

      if (_hasTable(src, 'paper_sets')) {
        for (final r in src.select('select name, uids from paper_sets')) {
          final uids = mapUids(r['uids']);
          if (uids.isEmpty) continue;
          savePaperSet(db, asStr(r['name']), uids);
          res.sets++;
        }
      }

      if (_hasTable(src, 'matrices')) {
        for (final r in src.select('select * from matrices order by id')) {
          final origin = 'v1:matrix:${r['id']}';
          if (db.select('select 1 from comparisons where origin=?', [origin]).isNotEmpty) {
            res.skipped++;
            continue;
          }
          final uids = mapUids(r['uids']);
          final lost = strList(r['uids']).length - uids.length;
          final dims = [for (final f in asList(r['fields'])) if (f is Map) _dim(asMap(f))];
          final cells = <String, Map<String, Cell>>{};
          final raw = asMap(r['cells']);
          for (final e in raw.entries) {
            final uid2 = map[e.key];
            if (uid2 == null) continue;
            cells[uid2] = {for (final c in asMap(e.value).entries) c.key: _cell(asMap(c.value))};
          }
          final c = Comparison(
            name: asStr(r['name']).isEmpty ? '1.0 文献矩阵 ${r['id']}' : asStr(r['name']),
            uids: uids,
            dims: dims,
            cells: cells,
            note: lost > 0 ? '从 1.0 导入时有 $lost 篇文献在当前文献库里没找到。' : '',
          );
          final id = saveComparison(db, c);
          db.exec('update comparisons set origin=? where id=?', [origin, id]);
          res.comparisons++;
          if (lost > 0) res.notes.add('“${c.name}”有 $lost 篇文献没对上');
        }
      }
      db.db.execute('commit');
    } catch (_) {
      db.db.execute('rollback');
      rethrow;
    }
  } finally {
    src.close();
  }
  return res;
}

Dimension _dim(Map<String, dynamic> f) {
  final key = asStr(f['key']);
  for (final d in presetDims) {
    if (d.key == key) {
      final out = d.copy();
      if (asStr(f['name']).isNotEmpty) out.name = asStr(f['name']);
      return out;
    }
  }
  return Dimension(key: key, name: asStr(f['name']).isEmpty ? key : asStr(f['name']), hint: asStr(f['hint']), kind: DimKind.custom);
}

Cell _cell(Map<String, dynamic> m) {
  final value = asStr(m['value']).trim();
  final mode = asStr(m['mode']);
  final status = value.isEmpty
      ? CellStatus.empty
      : mode == 'llm'
      ? CellStatus.llm
      : mode == 'rule' || mode.isEmpty
      ? CellStatus.auto
      : CellStatus.manual;
  final source = asStr(m['source']);
  return Cell(
    value: value,
    status: status,
    model: asStr(m['model']),
    error: asStr(m['error']),
    verified: m['verified'] as bool?,
    note: '从 1.0 文献矩阵导入',
    evidence: [
      if (source.isNotEmpty || asStr(m['quote']).isNotEmpty) Evidence(kind: 'v1', label: source.isEmpty ? '1.0' : source, quote: asStr(m['quote'])),
    ],
  );
}
