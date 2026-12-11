import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/compare/analysis.dart';
import '../../core/compare/extract.dart';
import '../../core/compare/texts.dart';
import '../../core/db.dart';
import '../../core/glossary.dart';
import '../../core/util.dart';
import '../common.dart';
import '../paper_detail.dart';
import '../theme.dart';
import 'controller.dart';
import 'grid.dart';

/// 列头：颜色条 + 简称 + 标题。
class PaperColumnHead extends StatelessWidget {
  const PaperColumnHead({super.key, required this.ctl, required this.paper, this.trailing});

  final CompareController ctl;
  final Paper paper;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final th = Theme.of(context);
    return InkWell(
      onTap: () => showPaperDialog(context, paper.uid),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 6, 6),
        child: Row(
          children: [
            Container(width: 5, height: 32, decoration: BoxDecoration(color: seriesColorOf(context, ctl.indexOf(paper.uid)), borderRadius: BorderRadius.circular(3))),
            const SizedBox(width: 6),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(paper.shortName, maxLines: 1, overflow: TextOverflow.ellipsis, style: th.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700)),
                  Text(paper.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: th.textTheme.bodySmall),
                ],
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

// ================================================================== 并排阅读
class SideBySideTab extends StatefulWidget {
  const SideBySideTab({super.key, required this.ctl});

  final CompareController ctl;

  @override
  State<SideBySideTab> createState() => _SideBySideTabState();
}

class _SideBySideTabState extends State<SideBySideTab> {
  String section = 'question';
  final hl = TextEditingController();

  static const sections = {
    'question': '研究问题',
    'data_method': '数据和方法',
    'results': '结果',
    'conclusion': '结论',
    'limits': '研究不足',
    'novelty': '研究亮点',
    'md_abstract': '摘要（要点）',
    'zh_abstract': '中文摘要',
    'en_abstract': '英文摘要',
    'notes': 'Notes',
    'rn': '组会讨论',
  };

  String _text(AppState app, PaperTexts t) {
    String first(List<String> keys) {
      for (final k in keys) {
        final s = t.sectionText(k).trim();
        if (s.isNotEmpty) return s;
      }
      return '';
    }

    return switch (section) {
      'question' => first(['question', 'aim']),
      'data_method' => [for (final k in ['area', 'data', 'method', 'data_method']) t.sectionText(k).trim()].where((s) => s.isNotEmpty).join('\n\n'),
      'results' => first(['results']),
      'conclusion' => first(['conclusion', 'overview', 'summary']),
      'limits' => first(['limits']),
      'novelty' => first(['novelty', 'highlight']),
      'md_abstract' => first(['abstract']),
      'zh_abstract' => t.zhAbstract,
      'en_abstract' => t.paper.abstract,
      'notes' => t.paper.notes,
      'rn' => [
        for (final d in app.rn.discussionsOf(t.paper)) '${asStr(d['date'])} ${asStr(d['kind'])}：${asStr(d['text'])}',
      ].join('\n\n'),
      _ => '',
    };
  }

  @override
  void dispose() {
    hl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.read<AppState>();
    final ctl = widget.ctl;
    final th = Theme.of(context);
    final words = hl.text.split(RegExp(r'[\s,，、;；]+')).where((w) => w.trim().isNotEmpty).toList();
    final texts = [for (final p in ctl.papers) ctl.svc.texts(p)];
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final e in sections.entries)
                      ChoiceChip(label: Text(e.value), selected: section == e.key, onSelected: (_) => setState(() => section = e.key)),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 240,
                child: TextField(
                  controller: hl,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(prefixIcon: Icon(Icons.highlight, size: 18), hintText: '高亮词，空格分隔'),
                ),
              ),
            ],
          ),
        ),
        const Divider(),
        Expanded(
          child: Scrollbar(
            thumbVisibility: true,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.all(12),
              itemCount: texts.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (_, i) {
                final t = texts[i];
                final text = _text(app, t);
                return SizedBox(
                  width: 360,
                  child: Card(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        PaperColumnHead(ctl: ctl, paper: t.paper),
                        const Divider(),
                        Expanded(
                          child: text.isEmpty
                              ? Center(child: Text('这篇没有“${sections[section]}”', style: th.textTheme.bodySmall))
                              : SingleChildScrollView(
                                  padding: const EdgeInsets.all(12),
                                  child: HighlightText(text, findSpans(text, words), selectable: true, style: th.textTheme.bodyMedium?.copyWith(height: 1.6)),
                                ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

// ================================================================== 术语异同
class TermsTab extends StatefulWidget {
  const TermsTab({super.key, required this.ctl, required this.onKwic});

  final CompareController ctl;
  final void Function(String term) onKwic;

  @override
  State<TermsTab> createState() => _TermsTabState();
}

class _TermsTabState extends State<TermsTab> {
  final kinds = <String>{...termKinds};
  String show = 'all';

  @override
  Widget build(BuildContext context) {
    final ctl = widget.ctl;
    final th = Theme.of(context);
    final cs = th.colorScheme;
    final m = ctl.terms;
    final n = ctl.papers.length;
    bool keep(TermRow r) =>
        kinds.contains(r.term.kind.isEmpty ? '其它' : r.term.kind) &&
        switch (show) {
          'shared' => r.n == n && n > 1,
          'partial' => r.n > 1 && r.n < n,
          'unique' => r.n == 1,
          _ => true,
        };
    final rows = [for (final r in m.rows) if (keep(r)) r]
      ..sort((a, b) => b.n != a.n ? b.n - a.n : termKinds.indexOf(a.term.kind) - termKinds.indexOf(b.term.kind));
    final counts = (m.shared.length, m.partial().length, m.rows.where((r) => r.n == 1).length);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SegmentedButton<String>(
                segments: [
                  ButtonSegment(value: 'all', label: Text('全部 ${m.rows.length}')),
                  ButtonSegment(value: 'shared', label: Text('共有 ${counts.$1}')),
                  ButtonSegment(value: 'partial', label: Text('部分共有 ${counts.$2}')),
                  ButtonSegment(value: 'unique', label: Text('独有 ${counts.$3}')),
                ],
                selected: {show},
                showSelectedIcon: false,
                onSelectionChanged: (s) => setState(() => show = s.first),
              ),
              const SizedBox(width: 12),
              for (final k in termKinds)
                FilterChip(label: Text(k), selected: kinds.contains(k), onSelected: (v) => setState(() => v ? kinds.add(k) : kinds.remove(k))),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
          child: Text('按术语表在要点、摘要、Notes（没有要点时用 PDF 正文）里找概念，同义词和缩写算同一个。点圆点看原句，点术语名做原话对照。', style: th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
        ),
        const Divider(),
        Expanded(
          child: rows.isEmpty
              ? const EmptyHint(icon: Icons.category_outlined, title: '没有符合条件的术语')
              : StickyGrid(
                  rows: rows.length,
                  cols: n,
                  colWidth: (_) => 120,
                  rowHeight: (_) => 34,
                  headerHeight: 48,
                  firstColWidth: 250,
                  corner: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Align(alignment: Alignment.centerLeft, child: Text('术语（${rows.length}）', style: th.textTheme.labelLarge)),
                  ),
                  header: (i) => PaperColumnHead(ctl: ctl, paper: ctl.papers[i]),
                  rowHeader: (r) {
                    final t = rows[r].term;
                    return InkWell(
                      onTap: () => widget.onKwic(t.term),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: Row(
                          children: [
                            Expanded(
                              child: Tooltip(
                                message: t.aliases.isEmpty ? t.term : '${t.term}：${t.aliases.take(12).join('、')}',
                                child: Text(t.term, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w500)),
                              ),
                            ),
                            Pill(t.kind.isEmpty ? '其它' : t.kind, color: cs.secondary),
                            const SizedBox(width: 4),
                            Text('${rows[r].n}/$n', style: TextStyle(fontSize: 11, color: cs.outline)),
                          ],
                        ),
                      ),
                    );
                  },
                  cell: (r, col) {
                    final row = rows[r];
                    final uid = ctl.papers[col].uid;
                    final k = row.counts[uid];
                    final ex = row.examples[uid];
                    return Container(
                      decoration: BoxDecoration(border: Border(right: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.5)), bottom: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.5)))),
                      alignment: Alignment.center,
                      child: k == null
                          ? null
                          : Tooltip(
                              message: ex == null ? '' : '${ex.chunk.label}\n${clip(ex.sentence, 260)}',
                              child: InkWell(
                                onTap: ex == null ? null : () => showPaperDialog(context, uid, focusChunkId: ex.chunk.id, highlight: [ex.text]),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Container(width: 10, height: 10, decoration: BoxDecoration(color: seriesColorOf(context, col), shape: BoxShape.circle)),
                                    const SizedBox(width: 4),
                                    Text('$k', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                                  ],
                                ),
                              ),
                            ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

// ================================================================== 指标与数值
class NumbersTab extends StatelessWidget {
  const NumbersTab({super.key, required this.ctl});

  final CompareController ctl;

  @override
  Widget build(BuildContext context) {
    final th = Theme.of(context);
    final cs = th.colorScheme;
    final nums = ctl.numbers;
    final metrics = [
      for (final d in metricDefs)
        if (nums.values.any((n) => n.representative.containsKey(d.key))) d,
    ];
    final anyPeriod = nums.values.any((n) => n.periods.isNotEmpty);
    Widget valueCell(String uid, Found? f, String text, {bool strong = false}) {
      if (text.isEmpty) return Text('—', style: TextStyle(color: cs.outline));
      final child = Text(text, style: TextStyle(fontWeight: strong ? FontWeight.w600 : null));
      if (f == null) return child;
      return Tooltip(
        message: '${f.chunk.label}\n${clip(f.sentence, 260)}',
        child: InkWell(onTap: () => showPaperDialog(context, uid, focusChunkId: f.chunk.id, highlight: [f.text]), child: child),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        Text('从要点、摘要和正文里按规则提取的数字。各篇的研究区、数据和评价方式不同，数值只适合粗看量级和方向；把鼠标停在数字上看原句，点一下打开原文。',
            style: th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
        const SizedBox(height: 10),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            headingRowHeight: 38,
            dataRowMinHeight: 36,
            dataRowMaxHeight: 52,
            columnSpacing: 22,
            headingTextStyle: th.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600),
            columns: [
              const DataColumn(label: Text('文献')),
              const DataColumn(label: Text('研究时段')),
              const DataColumn(label: Text('分辨率')),
              for (final d in metrics)
                DataColumn(
                  label: Tooltip(message: d.higherBetter == null ? '' : (d.higherBetter! ? '越大越好' : '越小越好'), child: Text(d.key)),
                ),
              const DataColumn(label: Text('趋势')),
            ],
            rows: [
              for (final p in ctl.papers)
                DataRow(
                  cells: () {
                    final n = nums[p.uid]!;
                    final per = n.periods.isEmpty ? null : n.periods.first;
                    return [
                      DataCell(
                        Row(
                          children: [
                            Container(width: 4, height: 20, color: seriesColorOf(context, ctl.indexOf(p.uid))),
                            const SizedBox(width: 6),
                            Text(p.shortName, style: const TextStyle(fontWeight: FontWeight.w600)),
                          ],
                        ),
                      ),
                      DataCell(valueCell(p.uid, per?.found.firstOrNull, per?.label ?? '')),
                      DataCell(valueCell(p.uid, n.resolution.found.firstOrNull, n.resolution.label)),
                      for (final d in metrics) DataCell(valueCell(p.uid, n.representative[d.key]?.found, n.representative[d.key]?.display ?? '', strong: true)),
                      DataCell(valueCell(p.uid, n.trends.firstOrNull?.found, n.trends.take(2).map((t) => t.display).join('；'))),
                    ];
                  }(),
                ),
            ],
          ),
        ),
        if (anyPeriod) ...[
          const SectionTitle('研究时段', padding: EdgeInsets.fromLTRB(0, 20, 0, 8)),
          _PeriodChart(ctl: ctl),
        ],
        if (metrics.isNotEmpty) ...[
          const SectionTitle('各指标的数值', padding: EdgeInsets.fromLTRB(0, 20, 0, 8)),
          Wrap(
            spacing: 16,
            runSpacing: 16,
            children: [for (final d in metrics) _MetricChart(ctl: ctl, def: d)],
          ),
        ],
      ],
    );
  }
}

/// 研究时段：每篇一行，横条从起始年画到结束年，年份轴共用。
class _PeriodChart extends StatelessWidget {
  const _PeriodChart({required this.ctl});

  final CompareController ctl;

  @override
  Widget build(BuildContext context) {
    final th = Theme.of(context);
    final cs = th.colorScheme;
    final nums = ctl.numbers;
    final rows = [
      for (final p in ctl.papers)
        if (nums[p.uid]!.periods.isNotEmpty) (p, nums[p.uid]!.periods.first),
    ];
    final lo = rows.map((r) => r.$2.start).reduce(min);
    final hi = rows.map((r) => r.$2.end).reduce(max);
    final y0 = (lo ~/ 5) * 5, y1 = ((hi + 4) ~/ 5) * 5 == hi ? hi + 1 : ((hi + 4) ~/ 5) * 5;
    final span = max(1, y1 - y0);
    const labelW = 150.0;
    return LayoutBuilder(
      builder: (context, box) {
        const labelRoom = 86.0;
        final w = min(box.maxWidth, 900.0) - labelW - 16;
        final plotW = w - labelRoom;
        double x(num year) => (year - y0) / span * plotW;
        final ticks = [for (var y = y0; y <= y1; y += span > 40 ? 10 : 5) y];
        return SizedBox(
          width: labelW + w + 16,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final (p, per) in rows)
                SizedBox(
                  height: 26,
                  child: Row(
                    children: [
                      SizedBox(width: labelW, child: Text(p.shortName, maxLines: 1, overflow: TextOverflow.ellipsis, style: th.textTheme.bodySmall)),
                      SizedBox(
                        width: w + 16,
                        child: Stack(
                          children: [
                            for (final t in ticks) Positioned(left: x(t), top: 0, bottom: 0, child: Container(width: 1, color: cs.outlineVariant.withValues(alpha: 0.5))),
                            Positioned(
                              left: x(per.start),
                              top: 7,
                              child: Tooltip(
                                message: '${per.label}\n${per.found.isEmpty ? '' : '${per.found.first.chunk.label}：${clip(per.found.first.sentence, 200)}'}',
                                child: Container(
                                  width: max(4, x(per.end + 1) - x(per.start)),
                                  height: 12,
                                  decoration: BoxDecoration(color: seriesColorOf(context, ctl.indexOf(p.uid)), borderRadius: BorderRadius.circular(4)),
                                ),
                              ),
                            ),
                            Positioned(
                              left: x(per.end + 1) + 6,
                              top: 4,
                              child: Text(per.label, style: th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              Padding(
                padding: const EdgeInsets.only(left: labelW),
                child: SizedBox(
                  height: 18,
                  width: w + 16,
                  child: Stack(
                    children: [
                      for (final t in ticks) Positioned(left: max(0, x(t) - 14), child: Text('$t', style: th.textTheme.labelSmall?.copyWith(color: cs.outline))),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 一个指标：每篇一根横条，从 0 画起（偏差可能为负，左右都画），条后写数值。
class _MetricChart extends StatelessWidget {
  const _MetricChart({required this.ctl, required this.def});

  final CompareController ctl;
  final MetricDef def;

  @override
  Widget build(BuildContext context) {
    final th = Theme.of(context);
    final cs = th.colorScheme;
    final nums = ctl.numbers;
    final rows = [
      for (final p in ctl.papers)
        if (nums[p.uid]!.representative[def.key] != null) (p, nums[p.uid]!.representative[def.key]!),
    ];
    final vmax = max(0.0, rows.map((r) => r.$2.value).reduce(max));
    final vmin = min(0.0, rows.map((r) => r.$2.value).reduce(min));
    final units = {for (final r in rows) r.$2.unit};
    const labelW = 110.0, valueW = 84.0, barW = 170.0;
    final range = max(1e-9, vmax - vmin);
    final zero = (0 - vmin) / range * barW;
    return SizedBox(
      width: labelW + barW + valueW + 24,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(def.key, style: th.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(width: 8),
                  if (def.higherBetter != null) Text(def.higherBetter! ? '越大越好' : '越小越好', style: th.textTheme.bodySmall?.copyWith(color: cs.outline)),
                  if (units.length > 1) ...[const SizedBox(width: 8), Tooltip(message: '各篇的单位不同：${units.where((u) => u.isNotEmpty).join('、')}', child: Icon(Icons.info_outline, size: 15, color: cs.error))],
                ],
              ),
              const SizedBox(height: 8),
              for (final (p, v) in rows)
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: SizedBox(
                    height: 20,
                    child: Row(
                      children: [
                        SizedBox(width: labelW, child: Text(p.shortName, maxLines: 1, overflow: TextOverflow.ellipsis, style: th.textTheme.bodySmall)),
                        SizedBox(
                          width: barW,
                          child: Stack(
                            children: [
                              Positioned(left: zero, top: 0, bottom: 0, child: Container(width: 1, color: cs.outline)),
                              Positioned(
                                left: v.value >= 0 ? zero : zero - (v.value.abs() / range * barW),
                                top: 4,
                                child: Tooltip(
                                  message: '${v.found.chunk.label}\n${clip(v.found.sentence, 220)}',
                                  child: InkWell(
                                    onTap: () => showPaperDialog(context, p.uid, focusChunkId: v.found.chunk.id, highlight: [v.found.text]),
                                    child: Container(
                                      width: max(2, v.value.abs() / range * barW),
                                      height: 12,
                                      decoration: BoxDecoration(
                                        color: seriesColorOf(context, ctl.indexOf(p.uid)),
                                        borderRadius: v.value >= 0
                                            ? const BorderRadius.horizontal(right: Radius.circular(4))
                                            : const BorderRadius.horizontal(left: Radius.circular(4)),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        SizedBox(width: valueW, child: Text(v.display, maxLines: 1, overflow: TextOverflow.ellipsis, style: th.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600))),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ================================================================== 原话对照
class KwicTab extends StatefulWidget {
  const KwicTab({super.key, required this.ctl, required this.query});

  final CompareController ctl;
  final ValueNotifier<String> query;

  @override
  State<KwicTab> createState() => _KwicTabState();
}

class _KwicTabState extends State<KwicTab> {
  final input = TextEditingController();
  KwicResult? result;
  String syn = 'auto';
  bool withPdf = true;

  @override
  void initState() {
    super.initState();
    widget.query.addListener(_external);
    if (widget.query.value.isNotEmpty) _external();
  }

  @override
  void dispose() {
    widget.query.removeListener(_external);
    input.dispose();
    super.dispose();
  }

  void _external() {
    input.text = widget.query.value;
    _run();
  }

  void _run() {
    final q = input.text.trim();
    if (q.isEmpty) return;
    setState(() => result = widget.ctl.svc.kwicOf(widget.ctl.c, q, withPdf: withPdf, synonyms: syn == 'auto' ? null : syn == 'on'));
  }

  @override
  Widget build(BuildContext context) {
    final app = context.read<AppState>();
    final ctl = widget.ctl;
    final th = Theme.of(context);
    final cs = th.colorScheme;
    final r = result;
    final sugg = suggestKwicTerms(ctl.terms);
    final canSend = app.canSend('hydrospeak', 'sentence');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
          child: Row(
            children: [
              SizedBox(
                width: 340,
                child: TextField(
                  controller: input,
                  onSubmitted: (_) => _run(),
                  decoration: const InputDecoration(prefixIcon: Icon(Icons.format_quote), hintText: '一个词或短语，例如：IMERG、偏差订正'),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(onPressed: _run, child: const Text('对照')),
              const SizedBox(width: 16),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'auto', label: Text('自动'), tooltip: '输入规范术语时连同义词一起找，输入具体写法时只找这个写法'),
                  ButtonSegment(value: 'on', label: Text('含同义词')),
                  ButtonSegment(value: 'off', label: Text('只找原词')),
                ],
                selected: {syn},
                showSelectedIcon: false,
                onSelectionChanged: (s) {
                  syn = s.first;
                  _run();
                },
              ),
              const SizedBox(width: 8),
              FilterChip(
                label: const Text('含 PDF 正文'),
                selected: withPdf,
                onSelected: (v) {
                  withPdf = v;
                  _run();
                },
              ),
            ],
          ),
        ),
        if (sugg.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('几篇都提到的：', style: th.textTheme.bodySmall),
                for (final s in sugg)
                  ActionChip(
                    label: Text(s),
                    visualDensity: VisualDensity.compact,
                    onPressed: () {
                      input.text = s;
                      _run();
                    },
                  ),
              ],
            ),
          ),
        const Divider(),
        Expanded(
          child: r == null
              ? const EmptyHint(icon: Icons.compare_arrows, title: '同一个词，各篇原文怎么说', body: '输入一个词，按文献列出含这个词的原句，方便对照各篇的说法和数字。')
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  children: [
                    if (r.variants.length > 1)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text('找的写法：${r.variants.take(12).join('、')}${r.variants.length > 12 ? '…' : ''}', style: th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                      ),
                    for (final p in ctl.papers) ...[
                      Padding(
                        padding: const EdgeInsets.only(top: 10, bottom: 4),
                        child: Row(
                          children: [
                            Container(width: 4, height: 18, color: seriesColorOf(context, ctl.indexOf(p.uid))),
                            const SizedBox(width: 6),
                            Text(p.shortName, style: const TextStyle(fontWeight: FontWeight.w700)),
                            const SizedBox(width: 8),
                            Expanded(child: Text(p.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: th.textTheme.bodySmall)),
                            Text('${r.rows[p.uid]?.length ?? 0} 句', style: th.textTheme.bodySmall?.copyWith(color: cs.outline)),
                          ],
                        ),
                      ),
                      if ((r.rows[p.uid] ?? const []).isEmpty)
                        Padding(padding: const EdgeInsets.only(left: 10, bottom: 6), child: Text('没有提到', style: th.textTheme.bodySmall?.copyWith(color: cs.outline))),
                      for (final l in r.rows[p.uid] ?? const <KwicLine>[])
                        Padding(
                          padding: const EdgeInsets.only(left: 10, bottom: 6),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    HighlightText(l.sentence, l.spans, selectable: true, style: th.textTheme.bodyMedium?.copyWith(height: 1.5)),
                                    Text(l.chunk.label, style: TextStyle(fontSize: 11, color: cs.tertiary)),
                                  ],
                                ),
                              ),
                              IconButton(tooltip: '复制', iconSize: 16, visualDensity: VisualDensity.compact, icon: const Icon(Icons.copy), onPressed: () => copyText(l.sentence)),
                              IconButton(
                                tooltip: canSend ? '收进 HydroSpeak 句子本' : 'HydroSpeak 还没有开启联动',
                                iconSize: 16,
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(Icons.bookmark_add_outlined),
                                onPressed: canSend
                                    ? () {
                                        app.sendSentence(l.sentence, p, section: l.chunk.label);
                                        toast('已发到 HydroSpeak 句子本');
                                      }
                                    : null,
                              ),
                              IconButton(
                                tooltip: '看原文',
                                iconSize: 16,
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(Icons.open_in_new),
                                onPressed: () => showPaperDialog(context, p.uid, focusChunkId: l.chunk.id, highlight: [for (final (s, e) in l.spans) l.sentence.substring(s, e)]),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ],
                ),
        ),
      ],
    );
  }
}
