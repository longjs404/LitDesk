import '../db.dart';
import '../glossary.dart';
import '../mdnotes.dart';
import '../search.dart';
import '../tokenize.dart';
import '../util.dart';
import 'extract.dart';
import 'model.dart';
import 'texts.dart';

/// 离线填表：不调用模型，按栏目从 md 要点、摘要、Notes、PDF 正文里摘录或用规则提取，每一格都记下依据。

const _termKind = {'area': '区域', 'data': '数据', 'method': '方法'};

/// 这些词表里归在“方法”下的其实是评价指标，已经有“评价指标与数值”一栏，方法栏里不再列。
const _metricTerms = {'效率系数', '误差指标'};
const _mdSection = {
  'area': ['area'],
  'data': ['data', 'data_method'],
  'method': ['method', 'data_method'],
  'finding': ['conclusion', 'results', 'summary', 'overview'],
  'limit': ['limits'],
};

String plainMd(String text) {
  var t = text.replaceAll(RegExp(r'\*\*|__|`'), '');
  t = t.replaceAll(RegExp(r'^\s*\|?\s*:?-{3,}.*$', multiLine: true), '');
  t = t.replaceAll(RegExp(r'^[ \t]*\|[ \t]*', multiLine: true), '');
  t = t.replaceAll(RegExp(r'[ \t]*\|[ \t]*$', multiLine: true), '');
  t = t.replaceAll(RegExp(r'[ \t]*\|[ \t]*'), '；');
  return t.replaceAll(RegExp(r'^\s*(?:[-*+]|\d+[.、)])\s+', multiLine: true), '');
}

String firstBit(String text, [int n = 160]) {
  final t = plainMd(text).replaceAll(RegExp(r'\s+'), ' ').trim().replaceAll(RegExp(r'^[ ；]+|[ ；]+$'), '');
  if (t.length <= n) return t;
  var cut = -1;
  for (final ch in ['。', '；', '. ', ';']) {
    final i = t.lastIndexOf(ch, n);
    if (i > cut) cut = i;
  }
  return cut > n * 0.4 ? t.substring(0, cut + 1).trim() : '${t.substring(0, n)}…';
}

Evidence evidenceOf(TextChunk c, [String quote = '']) => Evidence(
  kind: c.kind,
  label: c.label,
  quote: quote.isEmpty ? clip(c.text.replaceAll(RegExp(r'\s+'), ' '), 240) : quote,
  chunkId: c.id,
  page: c.page,
  file: c.file,
);

class OfflineFiller {
  OfflineFiller(this.vocab) : scanner = TermScanner(vocab);

  final Vocab vocab;
  final TermScanner scanner;
  final Map<String, List<TermHit>> _termsCache = {};

  List<TermHit> terms(PaperTexts t, String kind) =>
      _termsCache.putIfAbsent('${t.paper.uid}|$kind', () => scanner.scan(t, kinds: {kind}));

  Cell fill(PaperTexts t, Dimension d, {List<Map<String, dynamic>> discussions = const []}) {
    switch (d.kind) {
      case DimKind.md:
        return _md(t, d.source);
      case DimKind.field:
        return _field(t, d.source);
      case DimKind.smart:
        return _smart(t, d.source);
      case DimKind.custom:
        return _custom(t, d);
      case DimKind.discussion:
        return _discussion(discussions);
    }
  }

  Cell _md(PaperTexts t, String section) {
    var chunks = t.section(section);
    // 早期格式和当前格式的栏目名不同：科学问题 ↔ Research Objective(s)，研究亮点 ↔ Highlight
    if (chunks.isEmpty && section == 'question') chunks = t.section('aim');
    if (chunks.isEmpty && section == 'novelty') chunks = t.section('highlight');
    if (chunks.isEmpty && section == 'summary') chunks = t.section('overview');
    if (chunks.isEmpty) return Cell();
    final text = section == 'question' && t.section('question').isEmpty ? t.sectionText('aim') : t.sectionText(chunks.first.section);
    return Cell(
      value: text,
      status: CellStatus.auto,
      evidence: [for (final c in chunks.take(3)) evidenceOf(c)],
      note: 'md 要点“${sectionNames[chunks.first.section] ?? chunks.first.section}”栏目原文',
    );
  }

  Cell _field(PaperTexts t, String field) {
    final p = t.paper;
    switch (field) {
      case 'notes':
        if (!p.hasUserNotes) return Cell();
        return Cell(value: p.notes, status: CellStatus.auto, evidence: [Evidence(kind: 'notes', label: sourceLabels['notes']!, quote: p.notes)]);
      case 'abstract':
        if (p.abstract.isEmpty) return Cell();
        return Cell(value: p.abstract, status: CellStatus.auto, evidence: [Evidence(kind: 'abstract', label: sourceLabels['abstract']!, quote: clip(p.abstract, 240))]);
      case 'zh_abstract':
        if (t.zhAbstract.isEmpty) return Cell(note: p.abstract.isEmpty ? '' : '可以翻译摘要');
        return Cell(value: t.zhAbstract, status: CellStatus.auto, evidence: [Evidence(kind: t.zhSource.contains('翻译') ? 'translation' : 'md_ai', label: t.zhSource, quote: clip(t.zhAbstract, 200))]);
      case 'meta':
        final v = [
          if (p.year != null) '${p.year}',
          if (p.journal.isNotEmpty) p.journal,
          if (p.firstAuthor.isNotEmpty) '第一作者 ${p.firstAuthor}',
          if (p.label.isNotEmpty) 'Label ${p.label}',
          if (p.readnumRaw.isNotEmpty) 'ReadNum ${p.readnumRaw}',
        ].join('；');
        return Cell(value: v, status: CellStatus.auto, evidence: [Evidence(kind: 'meta', label: '题录')]);
    }
    return Cell();
  }

  Cell _smart(PaperTexts t, String rule) {
    final vals = <String>[];
    final ev = <Evidence>[];
    final notes = <String>[];
    if (_termKind.containsKey(rule)) {
      final hits = [
        for (final h in terms(t, _termKind[rule]!))
          if (rule != 'method' || !_metricTerms.contains(h.term.term)) h,
      ];
      if (hits.isNotEmpty) {
        vals.add(hits.take(5).map((h) => h.display).join('；'));
        notes.add('词表术语（${_termKind[rule]}）');
        for (final h in hits.take(2)) {
          if (h.found.isNotEmpty) ev.add(evidenceOf(h.found.first.chunk, clip(h.found.first.sentence, 200)));
        }
      }
    }
    for (final sec in _mdSection[rule] ?? const <String>[]) {
      final chunks = t.section(sec);
      if (chunks.isEmpty) continue;
      // 数据和方法合在一个栏目里时，只取对应的小节
      var use = chunks;
      if (sec == 'data_method') {
        final want = rule == 'data' ? RegExp('数据|data', caseSensitive: false) : RegExp('方法|method', caseSensitive: false);
        use = [for (final c in chunks) if (want.hasMatch(c.heading.split(' > ').last)) c];
        if (use.isEmpty) continue;
      }
      final text = [for (final c in use) c.text].join('\n');
      vals.add(firstBit(text, rule == 'finding' || rule == 'limit' ? 220 : 160));
      ev.add(evidenceOf(use.first));
      notes.add('md 要点“${sectionNames[sec] ?? sec}”');
      break;
    }
    switch (rule) {
      case 'period':
        final ps = extractPeriods(t);
        if (ps.isNotEmpty) {
          vals.add(ps.take(2).map((x) => x.label).join('；'));
          ev.addAll([for (final f in ps.first.found.take(2)) evidenceOf(f.chunk, clip(f.sentence, 200))]);
          notes.add('规则匹配：${ps.first.label} 出现 ${ps.first.count} 次');
        }
      case 'scale':
        final r = extractResolution(t);
        if (r.label.isNotEmpty) {
          vals.add(r.label);
          ev.addAll([for (final f in r.found.take(2)) evidenceOf(f.chunk, clip(f.sentence, 200))]);
          notes.add('规则匹配');
        }
      case 'metrics':
        final ms = extractMetrics(t);
        final trends = extractTrends(t);
        if (ms.isNotEmpty || trends.isNotEmpty) {
          final first = <String, MetricValue>{};
          for (final m in ms) {
            first.putIfAbsent(m.metric, () => m);
          }
          vals.add([
            for (final m in first.values) '${m.metric} ${m.display}',
            for (final tr in trends.take(2)) '趋势 ${tr.display}',
          ].join('；'));
          ev.addAll([for (final m in first.values.take(3)) evidenceOf(m.found.chunk, clip(m.found.sentence, 200))]);
          notes.add('规则匹配：${ms.length} 个指标数值${trends.isEmpty ? '' : '、${trends.length} 个趋势'}');
        }
      case 'finding':
        if (vals.isEmpty && t.paper.abstract.isNotEmpty) {
          final ss = splitSentences(t.paper.abstract);
          final last = ss.length <= 2 ? ss : ss.sublist(ss.length - 2);
          vals.add(firstBit(last.join(' '), 260));
          ev.add(Evidence(kind: 'abstract', label: sourceLabels['abstract']!, quote: clip(last.join(' '), 240)));
          notes.add('摘要最后两句');
        }
    }
    if (vals.isEmpty) return Cell();
    return Cell(value: vals.join('\n'), status: CellStatus.auto, evidence: ev, note: notes.join('；'));
  }

  /// 自定义栏目：按栏目名和说明在原文里找最相关的一句。
  Cell _custom(PaperTexts t, Dimension d) {
    final plan = planQuery('${d.name} ${d.hint}', vocab);
    final groups = [for (final g in plan.groups) if (!g.weak) g];
    if (groups.isEmpty) return Cell();
    var best = 0;
    TextChunk? bestChunk;
    String bestSentence = '';
    for (final c in t.scanChunks) {
      for (final s in splitSentences(c.text)) {
        final hay = normalize(s);
        var n = 0;
        for (final g in groups) {
          if (g.regexes.any((r) => r.hasMatch(hay))) n++;
        }
        final score = n * 10 + (c.kind.startsWith('md') ? 2 : 0) + (s.length > 20 ? 1 : 0);
        if (n > 0 && score > best) {
          best = score;
          bestChunk = c;
          bestSentence = s;
        }
      }
    }
    if (bestChunk == null) return Cell();
    return Cell(
      value: clip(bestSentence, 260),
      status: CellStatus.auto,
      evidence: [evidenceOf(bestChunk, clip(bestSentence, 240))],
      note: '按栏目名在原文里找到的最相关一句，仅供参考',
    );
  }

  Cell _discussion(List<Map<String, dynamic>> ds) {
    if (ds.isEmpty) return Cell();
    final lines = [
      for (final d in ds.take(6))
        '${asStr(d['date'])} ${asStr(d['kind'])}${asStr(d['meeting']).isEmpty ? '' : '（${asStr(d['meeting'])}）'}：${asStr(d['text'])}',
    ];
    return Cell(
      value: lines.join('\n'),
      status: CellStatus.auto,
      evidence: [Evidence(kind: 'rn', label: 'ResearchNote', quote: clip(lines.first, 200))],
      note: '共 ${ds.length} 条讨论记录',
    );
  }
}
