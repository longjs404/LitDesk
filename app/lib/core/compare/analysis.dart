import '../glossary.dart';
import '../search.dart';
import '../tokenize.dart';
import '../util.dart';
import 'extract.dart';
import 'texts.dart';

/// 对比工作台里不调用模型的分析：术语异同、原话对照、指标与数值、研究时段。

// ------------------------------------------------------------------ 术语异同
class TermRow {
  TermRow(this.term, this.counts, this.examples);

  final Term term;
  final Map<String, int> counts; // uid → 出现次数
  final Map<String, Found> examples; // uid → 一处原文

  int get n => counts.length;
}

class TermMatrix {
  TermMatrix(this.uids, this.rows);

  final List<String> uids;
  final List<TermRow> rows;

  List<TermRow> get shared => [for (final r in rows) if (r.n == uids.length && uids.length > 1) r];
  List<TermRow> uniqueTo(String uid) => [for (final r in rows) if (r.n == 1 && r.counts.containsKey(uid)) r];
  List<TermRow> partial() => [for (final r in rows) if (r.n > 1 && r.n < uids.length) r];
}

TermMatrix termMatrix(List<PaperTexts> papers, TermScanner scanner, {Set<String>? kinds}) {
  final rows = <int, TermRow>{};
  for (final t in papers) {
    for (final h in scanner.scan(t, kinds: kinds, maxFoundPerTerm: 1, dropParents: false)) {
      final r = rows.putIfAbsent(h.term.id, () => TermRow(h.term, {}, {}));
      r.counts[t.paper.uid] = h.count;
      if (h.found.isNotEmpty) r.examples[t.paper.uid] = h.found.first;
    }
  }
  final order = {for (var i = 0; i < termKinds.length; i++) termKinds[i]: i};
  final list = rows.values.toList()
    ..sort((a, b) {
      final k = (order[a.term.kind] ?? 9) - (order[b.term.kind] ?? 9);
      if (k != 0) return k;
      if (a.n != b.n) return b.n - a.n;
      return b.counts.values.fold(0, (x, y) => x + y) - a.counts.values.fold(0, (x, y) => x + y);
    });
  return TermMatrix([for (final p in papers) p.paper.uid], list);
}

// ------------------------------------------------------------------ 原话对照
class KwicLine {
  KwicLine(this.sentence, this.spans, this.chunk);

  final String sentence;
  final List<(int, int)> spans;
  final TextChunk chunk;
}

class KwicResult {
  KwicResult(this.query, this.variants, this.rows);

  final String query;
  final List<String> variants;
  final Map<String, List<KwicLine>> rows; // uid → 句子
}

/// 原话对照。synonyms 为 null 时自动：输入的是术语表里的规范词（如“卫星降水”）就连同义词一起找，
/// 输入的是某个具体写法（如“IMERG”）就只找这个写法；true、false 强制打开或关闭同义词。
KwicResult kwic(List<PaperTexts> papers, String query, Vocab vocab, {int perPaper = 8, bool withPdf = true, bool? synonyms}) {
  final plan = planQuery(query, vocab);
  final strong = [for (final g in plan.groups) if (!g.weak) g];
  final use = [
    for (final g in strong.isEmpty ? plan.groups : strong)
      if (g.source == 'vocab' && (synonyms == false || (synonyms == null && normalize(g.typed) != normalize(g.label))))
        QueryGroup(g.typed, [g.typed])
      else
        g,
  ];
  final rows = <String, List<KwicLine>>{};
  for (final t in papers) {
    final out = <KwicLine>[];
    final seen = <String>{};
    final chunks = [
      for (final c in t.chunks)
        if (c.kind != 'meta' && !const {'refs', 'basic', 'meta'}.contains(c.section) && (withPdf || c.kind != 'pdf')) c,
    ];
    for (final c in chunks) {
      for (final s in splitSentences(c.text)) {
        final hay = normalize(s);
        final spans = <(int, int)>[];
        var groupsHit = 0;
        for (final g in use) {
          var hit = false;
          for (final re in g.regexes) {
            for (final m in re.allMatches(hay)) {
              spans.add((m.start, m.end));
              hit = true;
            }
          }
          if (hit) groupsHit++;
        }
        if (groupsHit == 0) continue;
        if (use.length > 1 && groupsHit < use.length && out.length >= perPaper ~/ 2) continue;
        final key = normKey(s);
        if (!seen.add(key)) continue;
        spans.sort((a, b) => a.$1 - b.$1);
        out.add(KwicLine(s, spans, c));
      }
    }
    // 全部概念都命中的句子排前面，其次是笔记，再其次是 PDF
    int rank(KwicLine l) {
      final full = use.every((g) => g.regexes.any((r) => r.hasMatch(normalize(l.sentence))));
      return (full ? 0 : 10) + (l.chunk.kind.startsWith('md') ? 0 : l.chunk.kind == 'abstract' ? 1 : 2);
    }

    out.sort((a, b) => rank(a) - rank(b));
    rows[t.paper.uid] = out.take(perPaper).toList();
  }
  return KwicResult(query, [for (final g in use) ...g.variants], rows);
}

/// 给原话对照推荐的检索词：所选文献共有、或多数文献有的术语。
List<String> suggestKwicTerms(TermMatrix m, {int limit = 12}) {
  final list = [...m.rows]..sort((a, b) => b.n - a.n);
  return [for (final r in list.take(limit)) if (r.n > 1) r.term.term];
}

// ------------------------------------------------------------------ 指标与数值
class PaperNumbers {
  PaperNumbers(this.uid, this.metrics, this.trends, this.periods, this.resolution);

  final String uid;
  final List<MetricValue> metrics;
  final List<TrendValue> trends;
  final List<Period> periods;
  final Resolution resolution;

  /// 每个指标取第一个数值（md 结果栏目优先，其次摘要，再次 PDF）。
  Map<String, MetricValue> get representative {
    int rank(MetricValue m) {
      final c = m.found.chunk;
      if (c.kind.startsWith('md') && (c.section == 'results' || c.section == 'conclusion')) return 0;
      if (c.kind.startsWith('md')) return 1;
      if (c.kind == 'abstract') return 2;
      return 3;
    }

    final sorted = [...metrics]..sort((a, b) => rank(a) - rank(b));
    final out = <String, MetricValue>{};
    for (final m in sorted) {
      out.putIfAbsent(m.metric, () => m);
    }
    return out;
  }
}

PaperNumbers numbersOf(PaperTexts t) =>
    PaperNumbers(t.paper.uid, extractMetrics(t), extractTrends(t), extractPeriods(t), extractResolution(t));
