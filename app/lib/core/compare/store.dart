import '../db.dart';
import '../util.dart';
import 'model.dart';

/// 对比的保存、读取和修改记录。每次大改（大模型填表、删栏目、清空）之前存一份快照，可以恢复。

class ComparisonSummary {
  ComparisonSummary(this.id, this.name, this.n, this.dims, this.updated);

  final int id;
  final String name;
  final int n;
  final int dims;
  final String updated;
}

List<ComparisonSummary> listComparisons(LitDb db) => [
  for (final r in db.select('select id, name, uids, dims, updated from comparisons order by updated desc'))
    ComparisonSummary(r['id'] as int, asStr(r['name']), asList(r['uids']).length, asList(r['dims']).length, asStr(r['updated'])),
];

Comparison? loadComparison(LitDb db, int id) {
  final r = db.select('select * from comparisons where id=?', [id]);
  if (r.isEmpty) return null;
  final row = r.first;
  return Comparison(
    id: id,
    name: asStr(row['name']),
    uids: strList(row['uids']),
    dims: [for (final d in asList(row['dims'])) Dimension.fromJson(asMap(d))],
    cells: Comparison.cellsFromJson(asMap(row['cells'])),
    extra: asMap(row['extra']),
    note: asStr(row['note']),
    created: asStr(row['created']),
    updated: asStr(row['updated']),
  );
}

int saveComparison(LitDb db, Comparison c) {
  final now = nowIso();
  final args = [
    c.name.trim().isEmpty ? '未命名对比' : c.name.trim(),
    jsonStr(c.uids),
    jsonStr([for (final d in c.dims) d.toJson()]),
    jsonStr(c.cellsJson()),
    jsonStr(c.extra),
    c.note,
  ];
  if (c.id == null) {
    db.exec(
      'insert into comparisons(name, uids, dims, cells, extra, note, created, updated) values(?,?,?,?,?,?,?,?)',
      [...args, now, now],
    );
    c.id = db.db.lastInsertRowId;
    c.created = now;
  } else {
    db.exec('update comparisons set name=?, uids=?, dims=?, cells=?, extra=?, note=?, updated=? where id=?', [...args, now, c.id]);
  }
  c.updated = now;
  return c.id!;
}

void deleteComparison(LitDb db, int id) {
  snapshotComparison(db, id, '删除对比');
  db.exec('delete from comparisons where id=?', [id]);
}

/// 存一份快照（最多保留 30 份）。
void snapshotComparison(LitDb db, int id, String what) {
  final r = db.select('select * from comparisons where id=?', [id]);
  if (r.isEmpty) return;
  final row = r.first;
  db.exec('insert into comparison_history(comparison_id, at, what, snapshot) values(?,?,?,?)', [
    id,
    nowIso(),
    what,
    jsonStr({for (final k in ['name', 'uids', 'dims', 'cells', 'extra', 'note']) k: row[k]}),
  ]);
  db.exec(
    'delete from comparison_history where comparison_id=? and id not in (select id from comparison_history where comparison_id=? order by id desc limit 30)',
    [id, id],
  );
}

class HistoryEntry {
  HistoryEntry(this.id, this.comparisonId, this.at, this.what, this.name);

  final int id, comparisonId;
  final String at, what, name;
}

List<HistoryEntry> historyOf(LitDb db, {int? comparisonId}) => [
  for (final r in db.select(
    'select h.id, h.comparison_id, h.at, h.what, h.snapshot from comparison_history h '
    '${comparisonId == null ? '' : 'where h.comparison_id=?'} order by h.id desc limit 100',
    [?comparisonId],
  ))
    HistoryEntry(r['id'] as int, r['comparison_id'] as int, asStr(r['at']), asStr(r['what']), asStr(asMap(r['snapshot'])['name'])),
];

/// 恢复到某个快照（对比已删除时重新建回来）。恢复前先存一份当前状态。
int restoreSnapshot(LitDb db, int historyId) {
  final r = db.select('select comparison_id, snapshot from comparison_history where id=?', [historyId]);
  if (r.isEmpty) throw StateError('找不到这条记录');
  final id = r.first['comparison_id'] as int;
  final s = asMap(r.first['snapshot']);
  final exists = db.select('select 1 from comparisons where id=?', [id]).isNotEmpty;
  if (exists) snapshotComparison(db, id, '恢复之前');
  final now = nowIso();
  if (exists) {
    db.exec('update comparisons set name=?, uids=?, dims=?, cells=?, extra=?, note=?, updated=? where id=?', [
      s['name'], s['uids'], s['dims'], s['cells'], s['extra'], s['note'], now, id, //
    ]);
  } else {
    db.exec('insert into comparisons(id, name, uids, dims, cells, extra, note, created, updated) values(?,?,?,?,?,?,?,?,?)', [
      id, s['name'], s['uids'], s['dims'], s['cells'], s['extra'], s['note'], now, now, //
    ]);
  }
  return id;
}

// ------------------------------------------------------------------ 文献组（和 1.0 一样：一组文献，便于反复调出）
List<(int, String, List<String>)> listPaperSets(LitDb db) => [
  for (final r in db.select('select id, name, uids from paper_sets order by name')) (r['id'] as int, asStr(r['name']), strList(r['uids'])),
];

void savePaperSet(LitDb db, String name, List<String> uids) {
  final n = name.trim();
  if (n.isEmpty || uids.isEmpty) throw ArgumentError('请填写名称，并至少选一篇文献');
  db.exec(
    'insert into paper_sets(name, uids, created) values(?,?,?) on conflict(name) do update set uids=excluded.uids, created=excluded.created',
    [n, jsonStr(uids), nowIso()],
  );
}

void deletePaperSet(LitDb db, int id) => db.exec('delete from paper_sets where id=?', [id]);
