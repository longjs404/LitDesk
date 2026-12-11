import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/search.dart';
import 'common.dart';
import 'paper_detail.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({super.key});

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final ctl = TextEditingController();
  SearchResult? result;
  String? selected;
  int? focusChunk;
  String read = 'all';
  final sources = <String>{'md', 'abstract', 'notes', 'pdf'};
  bool busy = false;

  static const sourceNames = {'md': '要点', 'abstract': '摘要', 'notes': 'Notes', 'pdf': 'PDF 正文'};

  @override
  void dispose() {
    ctl.dispose();
    super.dispose();
  }

  void _run(AppState app) {
    final q = ctl.text.trim();
    if (q.isEmpty) return;
    setState(() => busy = true);
    try {
      final kinds = <String>[
        if (sources.contains('md')) ...['md_ai', 'md_note'],
        if (sources.contains('abstract')) 'abstract',
        if (sources.contains('notes')) 'notes',
        if (sources.contains('pdf')) 'pdf',
      ];
      final r = search(
        app.db,
        q,
        vocab: app.compare.vocab,
        limit: 100,
        filters: SearchFilters(readOnly: read == 'all' ? null : read == 'read', sourceKinds: kinds.length == 5 ? const [] : kinds),
      );
      setState(() {
        result = r;
        selected = r.hits.isEmpty ? null : r.hits.first.paper.uid;
        focusChunk = r.hits.isEmpty || r.hits.first.snippets.isEmpty ? null : r.hits.first.snippets.first.chunkId;
      });
    } catch (e) {
      toast('$e', error: true);
    } finally {
      setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    if (app.pendingSearch != null) {
      final q = app.pendingSearch!;
      app.pendingSearch = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        ctl.text = q;
        _run(app);
      });
    }
    final th = Theme.of(context);
    final r = result;
    final words = r == null ? <String>[] : [for (final g in r.plan.groups) ...g.variants];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: ctl,
                  autofocus: true,
                  onSubmitted: (_) => _run(app),
                  decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: '例如：青藏高原 卫星降水 偏差订正；用引号搜原文短语，如 "bias correction"'),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(onPressed: busy ? null : () => _run(app), child: const Text('检索')),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SegmentedButton<String>(
                segments: const [ButtonSegment(value: 'all', label: Text('全部')), ButtonSegment(value: 'read', label: Text('已读')), ButtonSegment(value: 'unread', label: Text('未读'))],
                selected: {read},
                showSelectedIcon: false,
                style: const ButtonStyle(visualDensity: VisualDensity.compact),
                onSelectionChanged: (s) => setState(() => read = s.first),
              ),
              const SizedBox(width: 10),
              Text('在', style: th.textTheme.bodySmall),
              for (final e in sourceNames.entries)
                FilterChip(
                  label: Text(e.value),
                  selected: sources.contains(e.key),
                  visualDensity: VisualDensity.compact,
                  onSelected: (v) => setState(() => v ? sources.add(e.key) : (sources.length > 1 ? sources.remove(e.key) : null)),
                ),
              Text('里找', style: th.textTheme.bodySmall),
            ],
          ),
        ),
        if (r != null) _planLine(r),
        const Divider(height: 12),
        Expanded(
          child: r == null
              ? const EmptyHint(icon: Icons.manage_search, title: '在要点、摘要、Notes 和 PDF 正文里检索', body: '同义词和缩写按术语表自动扩展，例如“卫星降水”会同时找 IMERG、TRMM、CMORPH。')
              : r.hits.isEmpty
              ? EmptyHint(icon: Icons.search_off, title: r.notes.isEmpty ? '没有找到' : r.notes.join('\n'))
              : Row(
                  children: [
                    SizedBox(
                      width: 520,
                      child: Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
                            child: Row(
                              children: [
                                Text('${r.hits.length} 篇${r.total > r.hits.length ? '（共 ${r.total}）' : ''}', style: th.textTheme.bodySmall),
                                const Spacer(),
                                TextButton(onPressed: () => app.addToBasket(r.hits.take(30).map((h) => h.paper.uid)), child: Text('前 ${r.hits.length.clamp(0, 30)} 篇加入对比篮')),
                              ],
                            ),
                          ),
                          Expanded(
                            child: ListView.separated(
                              itemCount: r.hits.length,
                              separatorBuilder: (_, _) => const Divider(),
                              itemBuilder: (_, i) => _hit(app, r.hits[i]),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(
                      child: selected == null
                          ? const SizedBox.shrink()
                          : PaperDetail(key: ValueKey('$selected-$focusChunk'), uid: selected!, focusChunkId: focusChunk, highlight: words),
                    ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _planLine(SearchResult r) {
    final th = Theme.of(context);
    final expanded = [for (final g in r.plan.groups) if (g.source == 'vocab' && g.variants.length > 1) g];
    final notes = r.notes.where((n) => r.hits.isNotEmpty).toList();
    if (expanded.isEmpty && notes.isEmpty) return const SizedBox(height: 4);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      child: Text.rich(
        TextSpan(
          style: th.textTheme.bodySmall?.copyWith(color: th.colorScheme.onSurfaceVariant),
          children: [
            if (expanded.isNotEmpty) const TextSpan(text: '按术语表扩展：'),
            for (final g in expanded) ...[
              TextSpan(text: g.label, style: const TextStyle(fontWeight: FontWeight.w600)),
              TextSpan(text: '（${g.variants.where((v) => v != g.label).take(6).join('、')}${g.variants.length > 7 ? '…' : ''}）  '),
            ],
            for (final n in notes) TextSpan(text: '  $n'),
          ],
        ),
      ),
    );
  }

  Widget _hit(AppState app, SearchHit h) {
    final th = Theme.of(context);
    final cs = th.colorScheme;
    final sel = h.paper.uid == selected;
    return Material(
      color: sel ? cs.primaryContainer.withValues(alpha: 0.4) : Colors.transparent,
      child: InkWell(
        onTap: () => setState(() {
          selected = h.paper.uid;
          focusChunk = h.snippets.isEmpty ? null : h.snippets.first.chunkId;
        }),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 12, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Checkbox(value: app.inBasket(h.paper.uid), onChanged: (_) => app.toggleBasket(h.paper.uid)),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(h.paper.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w500)),
                    const SizedBox(height: 2),
                    Text(
                      '${h.paper.shortName} · ${h.paper.journal}${h.paper.readnumRaw.isEmpty ? ' · 未读' : ' · ${h.paper.readnumRaw}'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 4,
                      runSpacing: 2,
                      children: [
                        if (h.total > 1) Pill('命中 ${h.covered}/${h.total} 个概念', color: h.covered == h.total ? cs.primary : cs.outline),
                        for (final m in h.matched.take(4)) Pill(m.expanded && m.via.isNotEmpty ? '${m.term}（${m.via.take(2).join('、')}）' : m.term, color: cs.secondary),
                      ],
                    ),
                    for (final s in h.snippets)
                      InkWell(
                        onTap: () => setState(() {
                          selected = h.paper.uid;
                          focusChunk = s.chunkId;
                        }),
                        child: Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(s.source, style: TextStyle(fontSize: 11, color: cs.tertiary, fontWeight: FontWeight.w600)),
                              HighlightText(s.text, s.spans, maxLines: 3, style: th.textTheme.bodySmall?.copyWith(height: 1.4)),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
