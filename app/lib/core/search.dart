import 'dart:math';

import 'db.dart';
import 'glossary.dart';
import 'mdnotes.dart';
import 'tokenize.dart';
import 'util.dart';

/// 关键词检索：SQLite FTS5 + 中英文术语展开，结果按文献聚合，并说明“为什么匹配”。

const sourceWeight = {
  'meta': 1.6,
  'notes': 1.35,
  'abstract': 1.2,
  'md_note': 1.1,
  'md_ai': 1.0,
  'ai': 0.9,
  'pdf': 0.8,
};
const sectionWeight = {'refs': 0.4, 'figures': 0.7};

class QueryGroup {
  QueryGroup(this.label, this.variants, {this.weak = false, this.source = 'query', String? typed})
    : typed = typed ?? label,
      regexes = [for (final v in variants) variantRegex(v)];

  final String label;
  final String typed; // 用户实际输入的写法（术语表扩展时可能是别名）
  final List<String> variants;
  final bool weak;
  final String source; // vocab | query | phrase
  final List<RegExp> regexes;
}

class QueryPlan {
  QueryPlan(this.groups, this.fts);

  final List<QueryGroup> groups;
  final String fts;
}

QueryPlan planQuery(String q, Vocab vocab) {
  final groups = <QueryGroup>[];
  for (final m in RegExp(r'"([^"]+)"|“([^”]+)”').allMatches(q)) {
    final phrase = (m.group(1) ?? m.group(2) ?? '').trim();
    if (phrase.isNotEmpty) groups.add(QueryGroup(phrase, [phrase], source: 'phrase'));
  }
  final rest = q.replaceAll(RegExp(r'"[^"]+"|“[^”]+”'), ' ');
  final hits = vocab.matchQuery(rest);
  final covered = List<bool>.filled(rest.length, false);
  final seen = <int>{};
  for (final (a, b, vid, typed) in hits) {
    for (var i = a; i < min(b, covered.length); i++) {
      covered[i] = true;
    }
    if (!seen.add(vid)) continue;
    final variants = vocab.variants(vid, typed);
    if (!variants.any((v) => normalize(v) == normalize(typed))) variants.add(typed);
    groups.add(QueryGroup(vocab.terms[vid]!.term, variants, source: 'vocab', typed: typed));
  }
  final remainder = StringBuffer();
  for (var i = 0; i < rest.length; i++) {
    remainder.write(covered[i] ? ' ' : rest[i]);
  }
  for (final (word, weak) in splitRemainder(remainder.toString())) {
    if (!groups.any((g) => normalize(word) == normalize(g.label))) groups.add(QueryGroup(word, [word], weak: weak));
  }
  final parts = <String>[];
  for (final g in groups) {
    for (final v in g.variants) {
      final ph = ftsPhrase(v);
      if (ph != null && !parts.contains(ph)) parts.add(ph);
    }
  }
  return QueryPlan(groups, parts.join(' OR '));
}

String locatorLabel(String kind, String section, Map<String, dynamic> loc) {
  final parts = <String>[sourceLabels[kind] ?? kind];
  if (asStr(loc['heading']).isNotEmpty) {
    parts.add(asStr(loc['heading']));
  } else if (section.isNotEmpty && sectionNames.containsKey(section) && kind.startsWith('md')) {
    parts.add(sectionNames[section]!);
  }
  if (loc['page'] != null) parts.add('第 ${loc['page']} 页');
  final lines = asList(loc['lines']);
  if (lines.length == 2) parts.add('行 ${lines[0]}–${lines[1]}');
  return parts.join(' · ');
}

/// 一段带高亮位置的片段。
class Snippet {
  Snippet({
    required this.chunkId,
    required this.kind,
    required this.section,
    required this.source,
    required this.text,
    required this.spans,
    this.page,
  });

  final int chunkId;
  final String kind, section, source, text;
  final List<(int, int)> spans; // 在 text 里的高亮位置
  final int? page;
}

/// 截取命中位置附近的一段文字，并换算高亮位置。
Snippet makeSnippet(int id, String kind, String section, String source, String text, List<(int, int)> spans,
    {int width = 260, int? page}) {
  final start = spans.isEmpty ? 0 : max(0, spans.first.$1 - width ~/ 3);
  final end = min(text.length, start + width);
  final pre = start > 0 ? '…' : '';
  final body = text.substring(start, end).replaceAll('\n', ' ');
  final out = [
    for (final (a, b) in spans)
      if (b > start && a < end) (max(a, start) - start + pre.length, min(b, end) - start + pre.length),
  ];
  return Snippet(
    chunkId: id,
    kind: kind,
    section: section,
    source: source,
    text: '$pre$body${end < text.length ? '…' : ''}',
    spans: out,
    page: page,
  );
}

class SearchHit {
  SearchHit(this.paper, this.score, this.covered, this.total, this.matched, this.snippets);

  final Paper paper;
  final double score;
  final int covered, total;
  final List<({String term, List<String> via, bool weak, bool expanded})> matched;
  final List<Snippet> snippets;
}

class SearchResult {
  SearchResult(this.query, this.plan, this.hits, this.total, this.notes);

  final String query;
  final QueryPlan plan;
  final List<SearchHit> hits;
  final int total;
  final List<String> notes;
}

class SearchFilters {
  const SearchFilters({
    this.uids,
    this.yearFrom,
    this.yearTo,
    this.readOnly,
    this.labels = const [],
    this.sourceKinds = const [],
    this.sections = const [],
    this.withPdf = true,
  });

  final Set<String>? uids;
  final int? yearFrom, yearTo;
  final bool? readOnly; // true=只看已读（有 ReadNum）；false=只看未读
  final List<String> labels, sourceKinds, sections;
  final bool withPdf;
}

Set<String>? _paperFilter(LitDb db, SearchFilters f) {
  final where = ["status='active'"];
  final args = <Object?>[];
  if (f.yearFrom != null) {
    where.add('year >= ?');
    args.add(f.yearFrom);
  }
  if (f.yearTo != null) {
    where.add('year <= ?');
    args.add(f.yearTo);
  }
  if (f.readOnly == true) where.add('readnum is not null');
  if (f.readOnly == false) where.add('readnum is null');
  if (f.labels.isNotEmpty) {
    where.add('label in (${List.filled(f.labels.length, '?').join(',')})');
    args.addAll(f.labels);
  }
  if (where.length == 1) return f.uids;
  final got = {for (final r in db.select('select uid from papers where ${where.join(' and ')}', args)) asStr(r['uid'])};
  return f.uids == null ? got : got.intersection(f.uids!);
}

SearchResult search(LitDb db, String query0, {SearchFilters filters = const SearchFilters(), int limit = 50, int snippetsPerPaper = 3, Vocab? vocab}) {
  final query = query0.trim();
  final v = vocab ?? Vocab(db.db);
  final plan = planQuery(query, v);
  final groups = plan.groups;
  final strong = [for (final g in groups) if (!g.weak) g];
  final allowed = _paperFilter(db, filters);
  final notes = <String>[];
  final kw = <int, double>{};
  if (plan.fts.isNotEmpty) {
    try {
      for (final r in db.select(
        'select rowid, bm25(chunks_fts) s from chunks_fts where chunks_fts match ? order by s limit 3000',
        [plan.fts],
      )) {
        kw[r['rowid'] as int] = -(r['s'] as num).toDouble();
      }
    } catch (e) {
      notes.add('关键词检索出错：$e');
    }
  }
  final perPaper = <String, List<Map<String, Object?>>>{};
  final ids = kw.keys.toList();
  for (var i = 0; i < ids.length; i += 800) {
    final part = ids.sublist(i, min(i + 800, ids.length));
    for (final r in db.select(
      'select id, paper_uid, source_kind, section, locator, text from chunks where id in (${List.filled(part.length, '?').join(',')})',
      part,
    )) {
      final uid = asStr(r['paper_uid']);
      final kind = asStr(r['source_kind']);
      final section = asStr(r['section']);
      if (allowed != null && !allowed.contains(uid)) continue;
      if (filters.sourceKinds.isNotEmpty && !filters.sourceKinds.contains(kind)) continue;
      if (!filters.withPdf && kind == 'pdf') continue;
      if (filters.sections.isNotEmpty && !filters.sections.contains(section)) continue;
      final loc = asMap(r['locator']);
      final text = asStr(r['text']);
      final hay = normalize(text);
      final head = normalize(asStr(loc['heading']));
      final matched = <(int, String)>[];
      final spans = <(int, int)>{};
      for (var gi = 0; gi < groups.length; gi++) {
        final g = groups[gi];
        String? via;
        for (var k = 0; k < g.variants.length; k++) {
          final ms = g.regexes[k].allMatches(hay).toList();
          if (ms.isNotEmpty || g.regexes[k].hasMatch(head)) {
            via ??= g.variants[k];
            for (final m in ms) {
              spans.add((m.start, m.end));
            }
          }
        }
        if (via != null) matched.add((gi, via));
      }
      final nStrong = matched.where((m) => !groups[m.$1].weak).length;
      final w = (sourceWeight[kind] ?? 1.0) * (sectionWeight[section] ?? 1.0);
      final id = r['id'] as int;
      final kscore = (kw[id] ?? 0) * w * (1 + 0.5 * max(0, nStrong - 1));
      perPaper.putIfAbsent(uid, () => []).add({
        'id': id,
        'kind': kind,
        'section': section,
        'loc': loc,
        'text': text,
        'matched': matched,
        'spans': (spans.toList()..sort((a, b) => a.$1 - b.$1)),
        'kscore': kscore,
      });
    }
  }
  final scored = <(String, double, Set<int>)>[];
  for (final e in perPaper.entries) {
    final ch = [...e.value]..sort((a, b) => (b['kscore'] as double).compareTo(a['kscore'] as double));
    final cov = <int>{
      for (final c in ch)
        for (final (gi, _) in c['matched'] as List<(int, String)>)
          if (!groups[gi].weak) gi,
    };
    var s = 0.0;
    const wts = [1.0, 0.3, 0.15];
    for (var i = 0; i < ch.length && i < 3; i++) {
      s += (ch[i]['kscore'] as double) * wts[i];
    }
    if (strong.isNotEmpty) s *= 0.6 + 0.4 * cov.length / strong.length;
    if (s > 0) scored.add((e.key, s, cov));
  }
  scored.sort((a, b) => b.$2.compareTo(a.$2));
  final total = scored.length;
  final top = scored.take(limit).toList();
  final papers = {for (final pp in papersByUids(db, [for (final s in top) s.$1])) pp.uid: pp};
  final hits = <SearchHit>[];
  for (final (uid, score, cov) in top) {
    final pp = papers[uid];
    if (pp == null) continue;
    final ch = [...perPaper[uid]!]..sort((a, b) => (b['kscore'] as double).compareTo(a['kscore'] as double));
    final via = <int, Set<String>>{};
    for (final c in ch) {
      for (final (gi, v) in c['matched'] as List<(int, String)>) {
        via.putIfAbsent(gi, () => {}).add(v);
      }
    }
    final matched = [
      for (final e in (via.entries.toList()..sort((a, b) => a.key - b.key)))
        (
          term: groups[e.key].label,
          via: e.value.toList()..sort(),
          weak: groups[e.key].weak,
          expanded: e.value.any((v) => normalize(v) != normalize(groups[e.key].label)),
        ),
    ];
    hits.add(
      SearchHit(pp, score, cov.length, strong.length, matched, [
        for (final c in ch.take(snippetsPerPaper))
          makeSnippet(
            c['id'] as int,
            c['kind'] as String,
            c['section'] as String,
            locatorLabel(c['kind'] as String, c['section'] as String, c['loc'] as Map<String, dynamic>),
            c['text'] as String,
            c['spans'] as List<(int, int)>,
            page: asInt((c['loc'] as Map<String, dynamic>)['page']),
          ),
      ]),
    );
  }
  if (hits.isEmpty) notes.insert(0, '当前文献库中未找到与该查询匹配的文献。');
  return SearchResult(query, plan, hits, total, notes);
}
