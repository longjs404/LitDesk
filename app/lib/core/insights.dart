import 'db.dart';
import 'glossary.dart';
import 'tokenize.dart';
import 'util.dart';

/// 全库统计：阅读看板、数据与方法地图。只读本机索引，不调用模型。

final _termCache = <String, Map<int, Set<String>>>{};

String _cacheKey(LitDb db) {
  final a = db.select('select coalesce(max(id),0) a, count(*) b from chunks').first;
  final b = db.select('select count(*) a, coalesce(max(id),0) b from vocab').first;
  final c = db.select('select coalesce(max(id),0) a from sync_runs').first;
  return '${db.path}|${a['a']}|${a['b']}|${b['a']}|${b['b']}|${c['a']}';
}

/// {术语 id: 出现过的文献 uid}：每个术语（含同义写法）出现在哪些文献里。不算参考文献栏目。
Map<int, Set<String>> termPapers(LitDb db, Vocab vocab) {
  final key = _cacheKey(db);
  final hit = _termCache[key];
  if (hit != null) return hit;
  final out = <int, Set<String>>{};
  const sql = 'select distinct c.paper_uid from chunks_fts f join chunks c on c.id=f.rowid join papers p on p.uid=c.paper_uid '
      "where chunks_fts match ? and p.status='active' and c.section != 'refs'";
  for (final t in vocab.terms.values) {
    final safe = <String>[], risky = <String>[];
    for (final v in vocab.variants(t.id)) {
      // 短的单个英文词经词干化后可能撞上常用词（Andes → and），这类写法要回到原文再核对一遍
      (RegExp(r'^[A-Za-z]{1,6}$').hasMatch(v.trim()) ? risky : safe).add(v);
    }
    final hit = <String>{};
    try {
      final phrases = [for (final v in safe) ftsPhrase(v)].whereType<String>().where((p) => p.isNotEmpty).toList();
      if (phrases.isNotEmpty) {
        for (final r in db.select(sql, [phrases.join(' OR ')])) {
          hit.add(asStr(r['paper_uid']));
        }
      }
      for (final v in risky) {
        final ph = ftsPhrase(v);
        if (ph == null || ph.isEmpty) continue;
        final re = variantRegex(v);
        for (final r in db.select(sql.replaceFirst('distinct c.paper_uid', 'c.paper_uid, c.text'), [ph])) {
          final uid = asStr(r['paper_uid']);
          if (!hit.contains(uid) && re.hasMatch(normalize(asStr(r['text'])))) hit.add(uid);
        }
      }
    } catch (_) {}
    if (hit.isNotEmpty) out[t.id] = hit;
  }
  _termCache
    ..clear()
    ..[key] = out;
  return out;
}

class TermRow {
  TermRow({
    required this.id,
    required this.term,
    required this.table,
    required this.uids,
    required this.nRead,
    required this.first,
    required this.last,
    required this.hist,
    required this.recent,
    required this.partners,
  });

  final int id;
  final String term, table;
  final List<String> uids;
  final int nRead, recent;
  final int? first, last;
  final List<int> hist;
  final List<(String, int)> partners;

  int get n => uids.length;
}

class TermMap {
  TermMap(this.kind, this.partnerKind, this.years, this.rows, this.papers);

  final String kind, partnerKind;
  final (int, int) years;
  final List<TermRow> rows;
  final int papers;
}

/// 某类术语的全库使用情况：篇数、按发表年份的分布、常一起出现的另一类术语。
TermMap termMap(LitDb db, {String kind = '数据', String partnerKind = '方法'}) {
  final vocab = Vocab(db.db);
  final tp = termPapers(db, vocab);
  final years = <String, int>{
    for (final r in db.select("select uid, year from papers where status='active' and year is not null"))
      asStr(r['uid']): r['year'] as int,
  };
  final read = {for (final r in db.select("select uid from papers where status='active' and readnum is not null")) asStr(r['uid'])};
  final ys = years.values.where((y) => y > 0).toList();
  final y1 = ys.isEmpty ? DateTime.now().year : ys.reduce((a, b) => a > b ? a : b);
  final y0 = ys.isEmpty ? y1 - 25 : [ys.reduce((a, b) => a < b ? a : b), y1 - 30].reduce((a, b) => a > b ? a : b);
  final partners = {for (final e in tp.entries) if (vocab.terms[e.key]?.kind == partnerKind) e.key: e.value};
  final rows = <TermRow>[];
  for (final e in tp.entries) {
    final t = vocab.terms[e.key];
    if (t == null || t.kind != kind) continue;
    final uids = e.value;
    final hist = <int, int>{};
    for (final u in uids) {
      final y = years[u];
      if (y != null) hist[y] = (hist[y] ?? 0) + 1;
    }
    final pairs = [
      for (final pe in partners.entries)
        if (pe.key != e.key) (vocab.terms[pe.key]!.term, uids.intersection(pe.value).length),
    ]..sort((a, b) => a.$2 != b.$2 ? b.$2 - a.$2 : b.$1.compareTo(a.$1));
    final yrs = hist.keys.toList()..sort();
    rows.add(TermRow(
      id: e.key,
      term: t.term,
      table: t.table,
      uids: uids.toList()..sort(),
      nRead: uids.intersection(read).length,
      first: yrs.isEmpty ? null : yrs.first,
      last: yrs.isEmpty ? null : yrs.last,
      hist: [for (var y = y0; y <= y1; y++) hist[y] ?? 0],
      recent: [for (var y = y1 - 4; y <= y1; y++) hist[y] ?? 0].fold(0, (a, b) => a + b),
      partners: [for (final x in pairs.take(6)) if (x.$2 > 0) x],
    ));
  }
  rows.sort((a, b) => a.n != b.n ? b.n - a.n : a.term.compareTo(b.term));
  final n = db.select("select count(*) n from papers where status='active'").first['n'] as int;
  return TermMap(kind, partnerKind, (y0, y1), rows, n);
}

// ------------------------------------------------------------------ 阅读看板
String? monthOfMs(int? ms) {
  if (ms == null || ms <= 0) return null;
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}';
}

class ReadingStats {
  ReadingStats({
    required this.papers,
    required this.read,
    required this.withNotes,
    required this.thisYear,
    required this.pace,
    required this.firstReadnum,
    required this.latestReadnum,
    required this.months,
    required this.readByMonth,
    required this.addedByMonth,
    required this.years,
    required this.yearAll,
    required this.yearRead,
    required this.journals,
    required this.labels,
    required this.quarters,
    required this.topics,
    required this.recent,
  });

  final int papers, read, withNotes, thisYear;
  final double pace;
  final int? firstReadnum, latestReadnum;
  final List<String> months;
  final List<int> readByMonth, addedByMonth;
  final List<int> years, yearAll, yearRead;
  final List<(String, int)> journals, labels;
  final List<String> quarters;

  /// (主题, 已读篇数, 各季度篇数)
  final List<(String, int, List<int>)> topics;

  /// (uid, ReadNum, 标题, 月份)
  final List<(String, String, String, String?)> recent;

  int get unread => papers - read;

  static const note = '读完时间按 md 笔记文件的创建时间估计；没有 md 笔记的已读文献不计入按月统计。';
}

Map<String, int> _noteTimes(LitDb db) => {
  for (final r in db.select(
    "select paper_uid, min(coalesce(ctime, mtime)) t from attachments where kind='md' and present=1 group by paper_uid",
  ))
    if (r['t'] != null) asStr(r['paper_uid']): r['t'] as int,
};

ReadingStats readingStats(LitDb db, {DateTime? now}) {
  final today = now ?? DateTime.now();
  final papers = db.select("select uid, readnum, readnum_raw, title, year, journal, label, added_at from papers where status='active'");
  final read = [for (final p in papers) if (p['readnum'] != null) p];
  final noteTime = _noteTimes(db);
  final byMonth = <String, int>{};
  for (final p in read) {
    final m = monthOfMs(noteTime[asStr(p['uid'])]);
    if (m != null) byMonth[m] = (byMonth[m] ?? 0) + 1;
  }
  final added = <String, int>{};
  for (final p in papers) {
    final s = asInt(p['added_at']);
    final m = s == null || s <= 0 ? null : monthOfMs(s * 1000);
    if (m != null) added[m] = (added[m] ?? 0) + 1;
  }
  var months = ({...byMonth.keys, ...added.keys}.toList()..sort());
  if (months.isNotEmpty) {
    // 补齐中间没有读的月份
    var y = int.parse(months.first.substring(0, 4)), m = int.parse(months.first.substring(5, 7));
    final end = months.last;
    final full = <String>[];
    while (true) {
      final key = '${y.toString().padLeft(4, '0')}-${m.toString().padLeft(2, '0')}';
      full.add(key);
      if (key.compareTo(end) >= 0 || full.length > 240) break;
      m++;
      if (m > 12) {
        y++;
        m = 1;
      }
    }
    months = full;
  }
  final vocab = Vocab(db.db);
  final tp = termPapers(db, vocab);
  final readIds = {for (final p in read) asStr(p['uid'])};
  // 主题随阅读时间的变化：按季度，前 12 个主题
  final quarter = <String, String>{};
  for (final p in read) {
    final mth = monthOfMs(noteTime[asStr(p['uid'])]);
    if (mth != null) quarter[asStr(p['uid'])] = '${mth.substring(0, 4)}Q${(int.parse(mth.substring(5, 7)) - 1) ~/ 3 + 1}';
  }
  final allQ = quarter.values.toSet().toList()..sort();
  final quarters = allQ.length > 12 ? allQ.sublist(allQ.length - 12) : allQ;
  final topics = <(String, int, List<int>)>[];
  for (final e in tp.entries) {
    final t = vocab.terms[e.key];
    if (t == null || (t.kind != '主题' && t.kind != '对象')) continue;
    final hit = e.value.intersection(readIds);
    if (hit.isEmpty) continue;
    final cnt = <String, int>{};
    for (final u in hit) {
      final q = quarter[u];
      if (q != null) cnt[q] = (cnt[q] ?? 0) + 1;
    }
    topics.add((t.term, hit.length, [for (final q in quarters) cnt[q] ?? 0]));
  }
  topics.sort((a, b) => b.$2 - a.$2);
  final yrAll = <int, int>{}, yrRead = <int, int>{};
  for (final p in papers) {
    final y = asInt(p['year']);
    if (y == null || y <= 0) continue;
    yrAll[y] = (yrAll[y] ?? 0) + 1;
    if (p['readnum'] != null) yrRead[y] = (yrRead[y] ?? 0) + 1;
  }
  var ys = yrAll.keys.toList()..sort();
  if (ys.isNotEmpty) {
    final lo = ys.first > ys.last - 40 ? ys.first : ys.last - 40;
    ys = [for (var y = lo; y <= ys.last; y++) y];
  }
  List<(String, int)> top(Iterable<String> xs, int n) {
    final c = <String, int>{};
    for (final x in xs) {
      c[x] = (c[x] ?? 0) + 1;
    }
    final l = c.entries.toList()..sort((a, b) => a.value != b.value ? b.value - a.value : a.key.compareTo(b.key));
    return [for (final e in l.take(n)) (e.key, e.value)];
  }

  final journals = top([for (final p in read) if (asStr(p['journal']).isNotEmpty) asStr(p['journal'])], 12);
  final labels = top([
    for (final p in read)
      for (final lab in asStr(p['label']).replaceAll('；', ';').split(';'))
        if (lab.trim().isNotEmpty) lab.trim(),
  ], 12);
  final nums = [for (final p in read) p['readnum'] as int]..sort();
  final last6 = months.length > 6 ? months.sublist(months.length - 6) : months;
  final recent = [...read]..sort((a, b) => (noteTime[asStr(b['uid'])] ?? 0) - (noteTime[asStr(a['uid'])] ?? 0));
  final yearKey = '${today.year}';
  return ReadingStats(
    papers: papers.length,
    read: read.length,
    withNotes: read.where((p) => noteTime.containsKey(asStr(p['uid']))).length,
    thisYear: byMonth.entries.where((e) => e.key.startsWith(yearKey)).fold(0, (a, e) => a + e.value),
    pace: last6.isEmpty ? 0 : (last6.fold(0, (a, m) => a + (byMonth[m] ?? 0)) / last6.length * 10).round() / 10,
    firstReadnum: nums.isEmpty ? null : nums.first,
    latestReadnum: nums.isEmpty ? null : nums.last,
    months: months,
    readByMonth: [for (final m in months) byMonth[m] ?? 0],
    addedByMonth: [for (final m in months) added[m] ?? 0],
    years: ys,
    yearAll: [for (final y in ys) yrAll[y] ?? 0],
    yearRead: [for (final y in ys) yrRead[y] ?? 0],
    journals: journals,
    labels: labels,
    quarters: quarters,
    topics: topics.take(12).toList(),
    recent: [
      for (final p in recent.take(8))
        (asStr(p['uid']), asStr(p['readnum_raw']), asStr(p['title']), monthOfMs(noteTime[asStr(p['uid'])])),
    ],
  );
}

/// 某个月读完的文献（按 ReadNum 排序）。
List<(String, String, String)> readingMonth(LitDb db, String month) {
  final noteTime = _noteTimes(db);
  final out = <(String, String, String, int)>[];
  for (final r in db.select("select uid, readnum, readnum_raw, title from papers where status='active' and readnum is not null")) {
    if (monthOfMs(noteTime[asStr(r['uid'])]) == month) {
      out.add((asStr(r['uid']), asStr(r['readnum_raw']), asStr(r['title']), r['readnum'] as int));
    }
  }
  out.sort((a, b) => a.$4 - b.$4);
  return [for (final x in out) (x.$1, x.$2, x.$3)];
}
