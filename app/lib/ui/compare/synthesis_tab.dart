import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/compare/export.dart';
import '../../core/compare/service.dart';
import '../../core/linkage.dart';
import '../../core/util.dart';
import '../common.dart';
import '../paper_detail.dart';
import '../theme.dart';
import 'controller.dart';

/// 异同归纳：大模型找一致、分歧、各自独有和共同的不足，每条都核对依据；下面写自己的小结。
class SynthesisTab extends StatefulWidget {
  const SynthesisTab({super.key, required this.ctl});

  final CompareController ctl;

  @override
  State<SynthesisTab> createState() => _SynthesisTabState();
}

class _SynthesisTabState extends State<SynthesisTab> {
  late final TextEditingController note = TextEditingController(text: widget.ctl.c.note);
  final focus = TextEditingController();
  final saver = Debouncer(const Duration(milliseconds: 800));

  @override
  void dispose() {
    saver.dispose();
    widget.ctl.setNote(note.text);
    note.dispose();
    focus.dispose();
    super.dispose();
  }

  Future<void> _run(AppState app) async {
    final ctl = widget.ctl;
    if (!app.llm.configured) {
      toast('先在设置里启用一家大模型服务商', error: true);
      return;
    }
    final pv = ctl.svc.synthesisPreview(ctl.c, focus: focus.text.trim());
    final ok = await confirm(
      context,
      '让大模型归纳异同',
      '将把 ${pv.papers} 篇文献的要点片段（约 ${pv.chars} 字，约 ${pv.tokens} tokens）一次发给 ${app.settings.enabledProviders.first.effectiveLabel}。'
          '${pv.warnings.isEmpty ? '' : '\n\n${pv.warnings.join('\n')}'}\n\n每条结论都要引用来源，回来后逐条核对。',
      ok: '发送',
    );
    if (!ok || !mounted) return;
    await runWithProgress(context, '正在归纳异同', (report, _) async {
      report('等待大模型回答…', null);
      return ctl.svc.llmSynthesis(ctl.c, app.llmRunner, focus: focus.text.trim());
    });
    ctl.changed(data: false);
  }

  @override
  Widget build(BuildContext context) {
    final app = context.read<AppState>();
    final ctl = widget.ctl;
    final th = Theme.of(context);
    final cs = th.colorScheme;
    final syn = asMap(ctl.c.extra['synthesis']);
    final keys = synthesisPaperKeys(syn);
    final sources = asMap(syn['sources']);
    String paperName(String key) => ctl.paperLabel(keys[key] ?? '');
    int colorIdx(String key) => ctl.indexOf(keys[key] ?? '');

    Widget paperChips(List<String> ks) => Wrap(
      spacing: 4,
      runSpacing: 2,
      children: [
        for (final k in ks)
          if (keys.containsKey(k)) PaperPill(paperName(k), color: seriesColorOf(context, colorIdx(k))),
      ],
    );

    Widget check(Map<String, dynamic> item) {
      final c = asMap(item['check']);
      if (c.isEmpty) return const SizedBox.shrink();
      final ok = c['ok'] == true;
      return Tooltip(
        message: ok ? '引用的来源都存在，摘录都在原文里找到了' : strList(c['problems']).join('\n'),
        child: Pill(ok ? '依据核对通过' : '依据有问题', color: ok ? const Color(0xFF2E7D32) : const Color(0xFFE67E22), icon: ok ? Icons.verified_outlined : Icons.report_gmailerrorred),
      );
    }

    Widget sourceList(List<String> sids, List<String> quotes) {
      final items = [for (final s in sids) if (sources.containsKey(s)) (s, asMap(sources[s]))];
      if (items.isEmpty) return const SizedBox.shrink();
      return ExpansionTile(
        tilePadding: EdgeInsets.zero,
        dense: true,
        title: Text('依据 ${items.length} 处', style: th.textTheme.bodySmall?.copyWith(color: cs.primary)),
        children: [
          for (final (sid, s) in items)
            InkWell(
              onTap: () => showPaperDialog(context, keys[asStr(s['paper'])] ?? '', focusChunkId: asInt(s['chunk']), highlight: quotes),
              child: Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(width: 3, height: 34, color: seriesColorOf(context, colorIdx(asStr(s['paper'])))),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('$sid · ${paperName(asStr(s['paper']))} · ${asStr(s['label'])}', style: TextStyle(fontSize: 11, color: cs.tertiary, fontWeight: FontWeight.w600)),
                          HighlightText(clip(asStr(s['text']), 420), findSpans(asStr(s['text']), quotes.where((q) => q.length > 3)), style: th.textTheme.bodySmall?.copyWith(height: 1.45)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      );
    }

    Widget item({required String text, List<String> papers = const [], Widget? extra, required Map<String, dynamic> raw, List<String> sids = const [], List<String> quotes = const []}) => Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText(text, style: th.textTheme.bodyMedium?.copyWith(height: 1.5)),
            const SizedBox(height: 6),
            Row(children: [Expanded(child: paperChips(papers)), check(raw)]),
            ?extra,
            sourceList(sids, quotes),
          ],
        ),
      ),
    );

    List<Map<String, dynamic>> list(String k) => [for (final x in asList(syn[k])) if (x is Map) asMap(x)];
    final consensus = list('consensus'), dis = list('disagreements'), unique = list('unique'), gaps = list('gaps');

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 32),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                controller: focus,
                decoration: const InputDecoration(labelText: '想重点比较什么（可不填）', hintText: '例如：各产品在高海拔地区的误差和原因'),
              ),
            ),
            const SizedBox(width: 10),
            FilledButton.icon(
              onPressed: ctl.papers.length < 2 ? null : () => _run(app),
              icon: const Icon(Icons.auto_awesome, size: 18),
              label: Text(syn.isEmpty ? '让大模型归纳异同' : '重新归纳'),
            ),
          ],
        ),
        const SizedBox(height: 6),
        if (syn.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Text(
              '归纳会找出这些文献一致的地方、互相矛盾的地方、各自独有的内容和共同没解决的问题。'
              '每条都必须引用各篇的原文片段，回来后逐条核对：引用了不存在的来源、漏引某一篇、摘录在原文里找不到，都会标出来。',
              style: th.textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
            ),
          )
        else ...[
          Text(
            '${asStr(syn['model'])} · ${shortDate(asStr(syn['at']))}${asStr(syn['focus']).isEmpty ? '' : ' · 关注：${asStr(syn['focus'])}'} · 发送了 ${keys.length} 篇的 ${sources.length} 个片段',
            style: th.textTheme.bodySmall?.copyWith(color: cs.outline),
          ),
          SectionTitle('一致之处（${consensus.length}）'),
          for (final c in consensus)
            item(text: asStr(c['text']), papers: strList(c['papers']), raw: c, sids: strList(c['sources']), quotes: strList(c['quotes'])),
          SectionTitle('分歧（${dis.length}）'),
          for (final d in dis)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SelectableText(asStr(d['text']), style: th.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                    for (final pos in [for (final x in asList(d['positions'])) if (x is Map) asMap(x)])
                      Padding(
                        padding: const EdgeInsets.only(top: 8, left: 4),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                PaperPill(paperName(asStr(pos['paper'])), color: seriesColorOf(context, colorIdx(asStr(pos['paper'])))),
                                const SizedBox(width: 8),
                                Expanded(child: SelectableText(asStr(pos['stance']))),
                                check(pos),
                              ],
                            ),
                            sourceList(strList(pos['sources']), [asStr(pos['quote'])]),
                          ],
                        ),
                      ),
                    if (asStr(d['possible_reasons']).isNotEmpty)
                      Padding(padding: const EdgeInsets.only(top: 6), child: Text('可能的原因：${asStr(d['possible_reasons'])}', style: th.textTheme.bodySmall)),
                  ],
                ),
              ),
            ),
          SectionTitle('各自独有（${unique.length}）'),
          for (final u in unique)
            item(text: asStr(u['text']), papers: [asStr(u['paper'])], raw: u, sids: strList(u['sources']), quotes: [asStr(u['quote'])]),
          SectionTitle('共同的不足（${gaps.length}）'),
          for (final g in gaps)
            item(
              text: asStr(g['text']),
              papers: strList(g['papers']),
              raw: const {},
              extra: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Pill(asStr(g['basis']) == 'stated' ? '文献明说的不足' : '大模型的推断，需要自己判断', color: asStr(g['basis']) == 'stated' ? cs.secondary : const Color(0xFFE67E22)),
              ),
            ),
        ],
        SectionTitle(
          '我的小结',
          trailing: Wrap(
            spacing: 4,
            children: [
              TextButton.icon(
                onPressed: () => copyText(comparisonMarkdown(ctl.c, ctl.papers), what: '已复制整个对比（Markdown）'),
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('复制 Markdown'),
              ),
              TextButton.icon(
                onPressed: app.canSend('researchnote', 'comparison')
                    ? () {
                        ctl.setNote(note.text);
                        app.sendComparisonToResearchNote(ctl.c);
                        toast('已发到 ResearchNote 收件箱');
                      }
                    : null,
                icon: const Icon(Icons.forum_outlined, size: 16),
                label: Text(app.canSend('researchnote', 'comparison') ? '发到 ResearchNote' : 'ResearchNote 未开启联动'),
              ),
              TextButton.icon(
                onPressed: app.canSend('reviewme', 'review_note')
                    ? () {
                        ctl.setNote(note.text);
                        app.sendToReview(
                          '文献对比：${ctl.c.name}',
                          comparisonSummary(ctl.c).isEmpty ? '${ctl.papers.length} 篇文献的横向对比' : comparisonSummary(ctl.c),
                          refs: [for (final p in ctl.papers.take(12)) PaperRef.of(p)],
                          link: linkTo(linkAppId, 'compare', {'id': '${ctl.c.id}'}),
                        );
                        toast('已记入今天的复盘');
                      }
                    : null,
                icon: const Icon(Icons.event_note_outlined, size: 16),
                label: Text(app.canSend('reviewme', 'review_note') ? '记入今天复盘' : 'ReviewMe 未开启联动'),
              ),
            ],
          ),
        ),
        TextField(
          controller: note,
          minLines: 5,
          maxLines: 20,
          onChanged: (v) => saver(() => ctl.setNote(v)),
          decoration: const InputDecoration(hintText: '看完对比后自己的判断：哪些结论站得住，分歧从哪来，下一步读什么、做什么。会随对比一起导出。'),
        ),
      ],
    );
  }
}
