import '../db.dart';
import '../util.dart';
import '../xlsx.dart';
import 'analysis.dart';
import 'model.dart';

/// 对比导出：Markdown（带 EndNote 临时引文，粘到 Word 后 Update Citations 变成正式引文）和 Excel。

String _cellMd(String s) => s.replaceAll('|', '\\|').replaceAll(RegExp(r'\r?\n'), '<br>');

String statusLabel(Cell c) => switch (c.status) {
  CellStatus.empty => '',
  CellStatus.auto => '原文摘录/规则提取',
  CellStatus.manual => '手动填写',
  CellStatus.llm => c.verified == true
      ? '大模型（摘录已核对）'
      : c.verified == false
      ? '大模型（摘录未核对到）'
      : '大模型',
};

String comparisonMarkdown(Comparison c, List<Paper> papers, {bool transpose = false}) {
  final b = StringBuffer('# ${c.name}\n\n');
  b.writeln('${papers.length} 篇文献，${c.dims.length} 个栏目。导出于 ${nowIso().replaceFirst('T', ' ')}。\n');
  for (final p in papers) {
    b.writeln('- **${p.shortName}** ${p.title}${p.journal.isEmpty ? '' : '. *${p.journal}*'} ${p.tempCitation}');
  }
  b.writeln();
  if (!transpose) {
    b.writeln('| 文献 | ${c.dims.map((d) => _cellMd(d.name)).join(' | ')} |');
    b.writeln('|${List.filled(c.dims.length + 1, ' --- ').join('|')}|');
    for (final p in papers) {
      b.writeln('| ${p.shortName} ${p.tempCitation} | ${c.dims.map((d) => _cellMd(c.cellOrNull(p.uid, d.key)?.value ?? '')).join(' | ')} |');
    }
  } else {
    b.writeln('| 栏目 | ${papers.map((p) => '${p.shortName} ${p.tempCitation}').join(' | ')} |');
    b.writeln('|${List.filled(papers.length + 1, ' --- ').join('|')}|');
    for (final d in c.dims) {
      b.writeln('| ${_cellMd(d.name)} | ${papers.map((p) => _cellMd(c.cellOrNull(p.uid, d.key)?.value ?? '')).join(' | ')} |');
    }
  }
  final syn = asMap(c.extra['synthesis']);
  if (syn.isNotEmpty) {
    final keyToPaper = {for (final e in asMap(syn['papers']).entries) e.key: papers.where((p) => p.uid == e.value).firstOrNull};
    String cite(Iterable<String> keys) => keys.map((k) => keyToPaper[k]?.tempCitation ?? k).join('');
    b.writeln('\n## 异同归纳（${asStr(syn['model'])}，草稿，结论只基于这几篇）\n');
    final cons = asList(syn['consensus']);
    if (cons.isNotEmpty) {
      b.writeln('### 一致之处\n');
      for (final x in cons) {
        final m = asMap(x);
        b.writeln('- ${asStr(m['text'])} ${cite(strList(m['papers']))}${asMap(m['check'])['ok'] == false ? '（核对未通过）' : ''}');
      }
    }
    final dis = asList(syn['disagreements']);
    if (dis.isNotEmpty) {
      b.writeln('\n### 分歧\n');
      for (final x in dis) {
        final m = asMap(x);
        b.writeln('- ${asStr(m['text'])}');
        for (final pos in asList(m['positions'])) {
          final pm = asMap(pos);
          b.writeln('  - ${keyToPaper[asStr(pm['paper'])]?.shortName ?? asStr(pm['paper'])}：${asStr(pm['stance'])} ${cite([asStr(pm['paper'])])}');
        }
        if (asStr(m['possible_reasons']).isNotEmpty) b.writeln('  - 可能原因：${asStr(m['possible_reasons'])}');
      }
    }
    final uni = asList(syn['unique']);
    if (uni.isNotEmpty) {
      b.writeln('\n### 各自独有\n');
      for (final x in uni) {
        final m = asMap(x);
        b.writeln('- ${keyToPaper[asStr(m['paper'])]?.shortName ?? ''}：${asStr(m['text'])} ${cite([asStr(m['paper'])])}');
      }
    }
    final gaps = asList(syn['gaps']);
    if (gaps.isNotEmpty) {
      b.writeln('\n### 共同的不足\n');
      for (final x in gaps) {
        final m = asMap(x);
        b.writeln('- ${asStr(m['text'])}${asStr(m['basis']) == 'inference' ? '（推断）' : ''} ${cite(strList(m['papers']))}');
      }
    }
  }
  if (c.note.trim().isNotEmpty) b.writeln('\n## 我的小结\n\n${c.note.trim()}');
  return b.toString();
}

List<int> comparisonXlsx(Comparison c, List<Paper> papers, {TermMatrix? terms, Map<String, PaperNumbers>? numbers}) {
  final head = ['ReadNum', '简称', '标题', '年份', '期刊', for (final d in c.dims) d.name, for (final d in c.dims) '${d.name}（依据）'];
  final rows = <List<Object?>>[];
  for (final p in papers) {
    final vals = [for (final d in c.dims) c.cellOrNull(p.uid, d.key)?.value ?? ''];
    final why = [
      for (final d in c.dims)
        () {
          final cell = c.cellOrNull(p.uid, d.key);
          if (cell == null || cell.isEmpty) return '';
          return [
            statusLabel(cell),
            if (cell.note.isNotEmpty) cell.note,
            for (final e in cell.evidence.take(2)) '${e.label}${e.quote.isEmpty ? '' : '：${e.quote}'}',
          ].join('；');
        }(),
    ];
    rows.add([p.readnumRaw, p.shortName, p.title, p.year, p.journal, ...vals, ...why]);
  }
  final sheets = [
    Sheet('对比表', head, rows, widths: {0: 10, 1: 14, 2: 40, 3: 8, 4: 20}),
  ];
  if (terms != null && terms.rows.isNotEmpty) {
    final byUid = {for (final p in papers) p.uid: p};
    sheets.add(Sheet('术语异同', ['术语', '类别', '出现篇数', for (final u in terms.uids) byUid[u]?.shortName ?? u], [
      for (final r in terms.rows) [r.term.term, r.term.kind, r.n, for (final u in terms.uids) r.counts[u] ?? ''],
    ]));
  }
  if (numbers != null && numbers.isNotEmpty) {
    final rowsN = <List<Object?>>[];
    for (final p in papers) {
      final n = numbers[p.uid];
      if (n == null) continue;
      for (final m in n.metrics) {
        rowsN.add([p.shortName, m.metric, m.value, m.from, m.unit, m.found.sentence, m.found.chunk.label]);
      }
      for (final t in n.trends) {
        rowsN.add([p.shortName, '趋势', t.value, null, '${t.unit}/${t.per}', t.found.sentence, t.found.chunk.label]);
      }
    }
    sheets.add(Sheet('指标与数值', ['文献', '指标', '数值', '原值（提高前）', '单位', '原句', '出处'], rowsN, widths: {5: 60, 6: 30}));
  }
  return buildXlsx(sheets);
}
