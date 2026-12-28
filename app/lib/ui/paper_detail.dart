import 'package:material_ui/material_ui.dart';
import 'package:longjs_linkhub/local_model.dart' as suite;
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/authors.dart';
import '../core/compare/store.dart';
import '../core/compare/texts.dart';
import '../core/db.dart';
import '../core/linkage.dart';
import '../core/mdnotes.dart';
import '../core/plan.dart';
import '../core/translate.dart';
import '../core/util.dart';
import '../core/wordlist/lists.dart';
import 'common.dart';
import 'markdown_view.dart';
import 'plan_page.dart' show addToPlanDialog;
import 'words_page.dart' show generateWordList;

/// 在对话框里看一篇文献（对比工作台里点依据时用，不离开当前对比）。
Future<void> showPaperDialog(BuildContext context, String uid, {int? focusChunkId, List<String> highlight = const []}) => showDialog(
  context: context,
  builder: (c) => Dialog(
    insetPadding: const EdgeInsets.all(32),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 980),
      child: Column(
        children: [
          Align(alignment: Alignment.topRight, child: IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(c))),
          Expanded(child: PaperDetail(uid: uid, focusChunkId: focusChunkId, highlight: highlight)),
        ],
      ),
    ),
  ),
);

Future<void> openPdf(BuildContext context, String path, {int page = 1, String title = ''}) => Navigator.of(context).push(
  MaterialPageRoute(builder: (_) => PdfViewerPage(path: path, page: page, title: title)),
);

class PdfViewerPage extends StatelessWidget {
  const PdfViewerPage({super.key, required this.path, this.page = 1, this.title = ''});

  final String path;
  final int page;
  final String title;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(title.isEmpty ? p.basename(path) : title, maxLines: 1, overflow: TextOverflow.ellipsis),
      actions: [
        TextButton.icon(onPressed: () => openUrl(Uri.file(path).toString()), icon: const Icon(Icons.open_in_new, size: 18), label: const Text('用系统程序打开')),
        const SizedBox(width: 8),
      ],
    ),
    body: PdfViewer.file(path, initialPageNumber: page < 1 ? 1 : page),
  );
}

class PaperDetail extends StatefulWidget {
  const PaperDetail({super.key, required this.uid, this.focusChunkId, this.highlight = const []});

  final String uid;
  final int? focusChunkId;
  final List<String> highlight;

  @override
  State<PaperDetail> createState() => _PaperDetailState();
}

class _PaperDetailState extends State<PaperDetail> {
  bool translating = false;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final paper = app.paper(widget.uid);
    if (paper == null) return const EmptyHint(icon: Icons.help_outline, title: '这篇文献不在文献库里了');
    final t = app.compare.texts(paper);
    final atts = [for (final r in app.db.select('select * from attachments where paper_uid=? order by pos', [paper.uid])) Map<String, Object?>.of(r)];
    final mdAtt = atts.where((a) => a['kind'] == 'md' && a['present'] == 1 && asMap(a['info'])['status'] == 'ok').firstOrNull;
    final pdfs = atts.where((a) => a['kind'] == 'pdf' && a['present'] == 1).toList();
    final discussions = app.rn.discussionsOf(paper);
    final comps = [
      for (final s in listComparisons(app.db))
        if (strList(app.db.select('select uids from comparisons where id=?', [s.id]).first['uids']).contains(paper.uid)) s,
    ];
    TextChunk? focus;
    if (widget.focusChunkId != null) focus = t.chunks.where((c) => c.id == widget.focusChunkId).firstOrNull;

    final tabs = <(String, Widget)>[
      ('要点', _mdTab(mdAtt)),
      ('摘要', _abstractTab(app, paper, t)),
      if (paper.notes.trim().isNotEmpty) ('Notes', _plain(paper.notes)),
      ('组会讨论${discussions.isEmpty ? '' : ' ${discussions.length}'}', _discussionTab(app, paper, discussions)),
      ('附件 ${atts.length}', _attachmentsTab(atts, paper)),
      ('所在对比${comps.isEmpty ? '' : ' ${comps.length}'}', _comparisonsTab(app, comps)),
    ];
    return DefaultTabController(
      key: ValueKey(paper.uid),
      length: tabs.length,
      child: NestedScrollView(
        headerSliverBuilder: (context, _) => [
          SliverToBoxAdapter(child: _header(app, paper, pdfs, focus)),
          SliverToBoxAdapter(
            child: TabBar(isScrollable: true, tabAlignment: TabAlignment.start, tabs: [for (final x in tabs) Tab(text: x.$1)]),
          ),
        ],
        body: TabBarView(children: [for (final x in tabs) x.$2]),
      ),
    );
  }

  Widget _header(AppState app, Paper paper, List<Map<String, Object?>> pdfs, TextChunk? focus) {
    final th = Theme.of(context);
    final cs = th.colorScheme;
    final authors = paper.authors.length > 8 ? '${paper.authors.take(8).join('; ')} 等 ${paper.authors.length} 人' : paper.authors.join('; ');
    final venue = [
      paper.journal,
      if (paper.year != null) '${paper.year}',
      if (paper.volume.isNotEmpty) paper.issue.isEmpty ? paper.volume : '${paper.volume}(${paper.issue})',
      paper.pages,
    ].where((x) => x.isNotEmpty).join(' · ');
    final ref = PaperRef.of(paper);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectableText(paper.title, style: th.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          SelectableText(authors, style: th.textTheme.bodyMedium),
          _corrLine(app, paper),
          const SizedBox(height: 2),
          Text(venue, style: th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (paper.readnumRaw.isNotEmpty) Pill('ReadNum ${paper.readnumRaw}', color: cs.primary, icon: Icons.menu_book),
              if (paper.readnumRaw.isEmpty) Pill('未读', color: cs.outline),
              if (paper.label.isNotEmpty) Pill(paper.label, color: cs.tertiary, icon: Icons.label_outline),
              for (final g in paper.groups.take(4)) Pill(g, icon: Icons.folder_outlined),
              for (final g in paper.enTags.take(4)) Pill(g, icon: Icons.sell_outlined, color: cs.secondary),
              if (paper.noApi) Pill('不发送给 API', color: cs.error, icon: Icons.block),
              if (paper.doi.isNotEmpty) Pill('DOI ${paper.doi}', icon: Icons.link, color: cs.primary, onTap: () => openUrl('https://doi.org/${paper.doi}'), tooltip: '在浏览器打开'),
              for (final it in planItemsForPaper(app.db, paper.uid))
                Pill(
                  '${it.listName} · ${it.status}${it.due.isEmpty ? '' : ' · 截止 ${it.due.substring(5)}'}',
                  icon: Icons.view_kanban_outlined,
                  color: it.overdue ? cs.error : cs.tertiary,
                  tooltip: '阅读计划，点击打开',
                  onTap: () => app.go(NavPage.plan),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              OutlinedButton.icon(
                icon: const Icon(Icons.lightbulb_outline, size: 18),
                label: const Text('关联科研想法'),
                onPressed: () async {
                  await suite.openDesk('paper', paper.uid);
                },
              ),
              app.inBasket(paper.uid)
                  ? FilledButton.tonalIcon(onPressed: () => app.toggleBasket(paper.uid), icon: const Icon(Icons.check, size: 18), label: const Text('已在对比篮'))
                  : FilledButton.icon(onPressed: () => app.toggleBasket(paper.uid), icon: const Icon(Icons.add, size: 18), label: const Text('加入对比篮')),
              OutlinedButton.icon(onPressed: () => copyText(paper.tempCitation, what: '已复制 EndNote 临时引文'), icon: const Icon(Icons.format_quote, size: 18), label: Text(paper.tempCitation)),
              if (pdfs.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: () => openPdf(context, asStr(pdfs.first['abs_path']), title: paper.shortName),
                  icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
                  label: const Text('读 PDF'),
                ),
              OutlinedButton.icon(
                onPressed: () => addToPlanDialog(context, [paper.uid]),
                icon: const Icon(Icons.playlist_add, size: 18),
                label: const Text('加入阅读计划'),
              ),
              OutlinedButton.icon(
                onPressed: () => generateWordList(context, WordListScope.paper(paper)),
                icon: const Icon(Icons.translate, size: 18),
                label: const Text('生词表'),
              ),
              MenuAnchor(
                builder: (context, ctl, _) => OutlinedButton.icon(
                  onPressed: () => ctl.isOpen ? ctl.close() : ctl.open(),
                  icon: const Icon(Icons.hub_outlined, size: 18),
                  label: const Text('联动'),
                ),
                menuChildren: [
                  MenuItemButton(
                    leadingIcon: const Icon(Icons.forum_outlined),
                    onPressed: () => openUrl(linkTo('researchnote', 'paper', {...ref.linkParams, if (paper.title.isNotEmpty) 'title': paper.title})),
                    child: const Text('在 ResearchNote 里看讨论'),
                  ),
                  MenuItemButton(
                    leadingIcon: const Icon(Icons.record_voice_over_outlined),
                    onPressed: () => openUrl(linkTo('hydrospeak', 'paper', {if (paper.enlId != null) 'enl': '${paper.enlId}', if (paper.doi.isNotEmpty) 'doi': paper.doi})),
                    child: const Text('在 HydroSpeak 精读'),
                  ),
                  MenuItemButton(
                    leadingIcon: const Icon(Icons.contact_support_outlined),
                    onPressed: app.hub == null ? null : () => _askQuestion(app, paper),
                    child: Text(app.canSend('researchnote', 'question') ? '记成要问的问题（ResearchNote 待问）' : '记成要问的问题（需要 ResearchNote 1.4）'),
                  ),
                  MenuItemButton(
                    leadingIcon: const Icon(Icons.event_note_outlined),
                    onPressed: app.canSend('reviewme', 'review_note')
                        ? () {
                            app.sendToReview('读了：${paper.shortName}', '${paper.title}\n${paper.tempCitation}', refs: [ref], link: linkTo(linkAppId, 'paper', ref.linkParams));
                            toast('已记入今天的复盘');
                          }
                        : null,
                    child: Text(app.canSend('reviewme', 'review_note') ? '记入今天的复盘' : '记入今天的复盘（ReviewMe 未开启联动）'),
                  ),
                  MenuItemButton(
                    leadingIcon: const Icon(Icons.link),
                    onPressed: () => copyText(linkTo(linkAppId, 'paper', ref.linkParams), what: '已复制 LitDesk 链接'),
                    child: const Text('复制这篇的链接'),
                  ),
                ],
              ),
              MenuAnchor(
                builder: (context, ctl, _) => IconButton(onPressed: () => ctl.isOpen ? ctl.close() : ctl.open(), icon: const Icon(Icons.more_horiz), tooltip: '更多'),
                menuChildren: [
                  CheckboxMenuButton(
                    value: paper.noApi,
                    onChanged: (v) => app.setNoApi(paper.uid, v == true),
                    child: const Text('不发送给 API（大模型功能跳过这篇）'),
                  ),
                ],
              ),
            ],
          ),
          if (focus != null) ...[const SizedBox(height: 10), _focusCard(app, paper, focus, pdfs)],
        ],
      ),
    );
  }

  /// 通讯作者和识别依据；可以人工指定，或恢复自动识别。
  Widget _corrLine(AppState app, Paper paper) {
    final th = Theme.of(context);
    final cs = th.colorScheme;
    final c = paperCorr(app.db, paper.uid);
    final small = th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant);
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        children: [
          Icon(Icons.mail_outline, size: 14, color: cs.onSurfaceVariant),
          const SizedBox(width: 4),
          Flexible(
            child: Tooltip(
              message: c.evidence.isEmpty ? '' : '依据：${c.evidence}',
              child: Text(
                c.found ? '通讯作者：${c.names.join('; ')}（${basisNames[c.basis] ?? c.basis}）' : '通讯作者：没有识别出来',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: small,
              ),
            ),
          ),
          TextButton(
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 6)),
            onPressed: paper.authors.isEmpty ? null : () => _pickCorr(app, paper, c),
            child: const Text('指定'),
          ),
        ],
      ),
    );
  }

  Future<void> _pickCorr(AppState app, Paper paper, CorrResult cur) async {
    final chosen = <String>{...cur.names.where(paper.authors.contains)};
    // (恢复自动识别, 指定的作者)
    final r = await showDialog<(bool, List<String>)>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setState) => AlertDialog(
          title: const Text('指定通讯作者'),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  cur.found ? '现在：${cur.names.join('; ')}（${basisNames[cur.basis] ?? cur.basis}）' : '自动识别没有找到通讯作者。',
                  style: Theme.of(c).textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 360),
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final a in paper.authors)
                        CheckboxListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          value: chosen.contains(a),
                          onChanged: (v) => setState(() => v == true ? chosen.add(a) : chosen.remove(a)),
                          title: Text(a),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            if (cur.basis == 'user') TextButton(onPressed: () => Navigator.pop(c, (true, <String>[])), child: const Text('恢复自动识别')),
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
            FilledButton(
              onPressed: chosen.isEmpty ? null : () => Navigator.pop(c, (false, [for (final a in paper.authors) if (chosen.contains(a)) a])),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (r == null) return;
    final (auto, names) = r;
    await app.setPaperCorr(paper.uid, auto ? null : names);
    toast(auto ? '已恢复自动识别' : '已指定通讯作者，作者统计里会按这个算');
  }

  /// 读文献时想到的问题，发到 ResearchNote 的待问，下次和这个人开会时会带出来。
  Future<void> _askQuestion(AppState app, Paper paper) async {
    final q = TextEditingController();
    final person = TextEditingController(text: asStr(asMap(app.settings.data['linkage'])['question_person']));
    final note = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('记成要问的问题'),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('问题进 ResearchNote 的待问，关联这篇文献；下次和这个人开会时会带出来。', style: Theme.of(c).textTheme.bodySmall),
              const SizedBox(height: 8),
              TextField(controller: q, autofocus: true, minLines: 2, maxLines: 4, decoration: const InputDecoration(labelText: '问题')),
              const SizedBox(height: 8),
              TextField(controller: person, decoration: const InputDecoration(labelText: '问谁（可空）', hintText: '比如：导师、师兄的名字')),
              const SizedBox(height: 8),
              TextField(controller: note, minLines: 1, maxLines: 3, decoration: const InputDecoration(labelText: '补充（可空）', hintText: '在第几页、我的理解是什么')),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('发给 ResearchNote')),
        ],
      ),
    );
    final question = q.text.trim(), who = person.text.trim(), extra = note.text.trim();
    q.dispose();
    person.dispose();
    note.dispose();
    if (ok != true || question.isEmpty) return;
    try {
      final ref = PaperRef.of(paper);
      app.sendQuestion(
        question,
        person: who,
        refs: [ref],
        link: linkTo(linkAppId, 'paper', ref.linkParams),
        note: [if (extra.isNotEmpty) extra, '文献：${paper.tempCitation} ${paper.title}'].join('\n'),
      );
      if (who.isNotEmpty) app.setSetting('linkage', 'question_person', who);
      toast(app.canSend('researchnote', 'question') ? '已发到 ResearchNote 的待问' : '已放进联动目录，新版 ResearchNote 打开时会收进待问');
    } catch (e) {
      toast('发送失败：$e', error: true);
    }
  }

  Widget _focusCard(AppState app, Paper paper, TextChunk c, List<Map<String, Object?>> pdfs) {
    final cs = Theme.of(context).colorScheme;
    final pdf = c.kind == 'pdf' ? pdfs.where((a) => p.basename(asStr(a['rel_path'])) == p.basename(c.file) || c.file.isEmpty).firstOrNull ?? pdfs.firstOrNull : null;
    return Card(
      color: cs.tertiaryContainer.withValues(alpha: 0.35),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.format_quote, size: 18, color: cs.tertiary),
                const SizedBox(width: 6),
                Expanded(child: Text('依据所在原文：${c.label}', style: const TextStyle(fontWeight: FontWeight.w600))),
                if (pdf != null)
                  TextButton.icon(
                    onPressed: () => openPdf(context, asStr(pdf['abs_path']), page: c.page ?? 1, title: paper.shortName),
                    icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
                    label: Text(c.page == null ? '打开 PDF' : '打开 PDF 第 ${c.page} 页'),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            HighlightText(c.text, findSpans(c.text, widget.highlight), selectable: true),
          ],
        ),
      ),
    );
  }

  Widget _mdTab(Map<String, Object?>? att) {
    if (att == null) return const EmptyHint(icon: Icons.notes, title: '没有 md 要点', body: '在 EndNote 里给这篇文献附上 md 文件后同步一次即可。');
    final path = asStr(att['abs_path']);
    String text;
    try {
      text = readMdFile(path);
    } catch (e) {
      return EmptyHint(icon: Icons.error_outline, title: 'md 文件读不出来', body: '$e');
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
      children: [
        Text(p.basename(path), style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.outline)),
        MarkdownView(text, baseDir: p.dirname(path), highlight: widget.highlight),
      ],
    );
  }

  Widget _abstractTab(AppState app, Paper paper, PaperTexts t) {
    final th = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
      children: [
        if (paper.abstract.isEmpty) const Text('EndNote 里没有摘要。'),
        if (paper.abstract.isNotEmpty) HighlightText(paper.abstract, findSpans(paper.abstract, widget.highlight), selectable: true, style: th.textTheme.bodyMedium?.copyWith(height: 1.55)),
        const SizedBox(height: 16),
        SectionTitle(
          '中文摘要',
          trailing: t.zhAbstract.isEmpty && paper.abstract.isNotEmpty && !hasCjk(paper.abstract)
              ? (translating
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : TextButton.icon(onPressed: () => _translate(app, paper), icon: const Icon(Icons.translate, size: 18), label: const Text('用大模型翻译')))
              : null,
        ),
        if (t.zhAbstract.isNotEmpty) ...[
          SelectableText(t.zhAbstract, style: th.textTheme.bodyMedium?.copyWith(height: 1.6)),
          const SizedBox(height: 4),
          Text('来源：${t.zhSource}', style: th.textTheme.bodySmall?.copyWith(color: th.colorScheme.outline)),
        ] else
          Text('还没有中文摘要。', style: th.textTheme.bodySmall),
        if (paper.keywords.isNotEmpty) ...[
          const SectionTitle('关键词'),
          Wrap(spacing: 6, runSpacing: 4, children: [for (final k in paper.keywords) Chip(label: Text(k), visualDensity: VisualDensity.compact)]),
        ],
      ],
    );
  }

  Future<void> _translate(AppState app, Paper paper) async {
    setState(() => translating = true);
    try {
      await translateAbstract(app.db, (s, u) => app.llm.run(s, u, json: false), paper);
      app.compare.invalidate();
      toast('已翻译');
    } catch (e) {
      toast('$e', error: true);
    } finally {
      if (mounted) setState(() => translating = false);
    }
  }

  Widget _plain(String text) => ListView(padding: const EdgeInsets.all(20), children: [SelectableText(text)]);

  Widget _discussionTab(AppState app, Paper paper, List<Map<String, dynamic>> ds) {
    if (ds.isEmpty) {
      return EmptyHint(
        icon: Icons.forum_outlined,
        title: app.rn.count == 0 ? '还没有读到 ResearchNote 的讨论记录' : 'ResearchNote 里还没有讨论过这篇',
        body: app.rn.count == 0 ? 'ResearchNote 开启联动后，会把讨论记录写进联动目录，这里自动显示。' : null,
      );
    }
    final th = Theme.of(context);
    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: ds.length,
      separatorBuilder: (_, _) => const Divider(height: 20),
      itemBuilder: (_, i) {
        final d = ds[i];
        final meta = [
          asStr(d['date']),
          asStr(d['kind']),
          if (asStr(d['status']).isNotEmpty) asStr(d['status']),
          if (asStr(d['meeting']).isNotEmpty) asStr(d['meeting']),
          if (asStr(d['speaker']).isNotEmpty) asStr(d['speaker']),
        ].join(' · ');
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(meta, style: th.textTheme.bodySmall?.copyWith(color: th.colorScheme.primary)),
            const SizedBox(height: 4),
            SelectableText(asStr(d['text'])),
            if (asStr(d['rationale']).isNotEmpty) Text('理由：${asStr(d['rationale'])}', style: th.textTheme.bodySmall),
            for (final a in asList(d['answers'])) Padding(padding: const EdgeInsets.only(left: 12, top: 2), child: Text('↳ $a', style: th.textTheme.bodySmall)),
          ],
        );
      },
    );
  }

  Widget _attachmentsTab(List<Map<String, Object?>> atts, Paper paper) {
    if (atts.isEmpty) return const EmptyHint(icon: Icons.attach_file, title: '没有附件');
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        for (final a in atts)
          ListTile(
            leading: Icon(a['kind'] == 'pdf' ? Icons.picture_as_pdf_outlined : a['kind'] == 'md' ? Icons.notes : Icons.insert_drive_file_outlined),
            title: Text(p.basename(asStr(a['rel_path'])), maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(_attStatus(a)),
            trailing: a['present'] == 1
                ? Wrap(
                    children: [
                      if (a['kind'] == 'pdf') IconButton(tooltip: '在 LitDesk 里读', icon: const Icon(Icons.chrome_reader_mode_outlined), onPressed: () => openPdf(context, asStr(a['abs_path']), title: paper.shortName)),
                      IconButton(tooltip: '用系统程序打开', icon: const Icon(Icons.open_in_new), onPressed: () => openUrl(Uri.file(asStr(a['abs_path'])).toString())),
                      IconButton(tooltip: '打开所在文件夹', icon: const Icon(Icons.folder_open), onPressed: () => openUrl(Uri.directory(p.dirname(asStr(a['abs_path']))).toString())),
                    ],
                  )
                : null,
          ),
      ],
    );
  }

  String _attStatus(Map<String, Object?> a) {
    if (a['present'] != 1) return '文件不在';
    final info = asMap(a['info']);
    final st = asStr(a['status']);
    if (a['kind'] == 'md') {
      return switch (st) {
        'ok' => '已读入：${asStr(info['format']) == 'early' ? '早期格式' : '当前格式'}，${info['chunks'] ?? 0} 段',
        'empty' => 'md 是空的',
        'unreadable' => '读不出来：${info['error'] ?? ''}',
        _ => '还没读入',
      };
    }
    if (a['kind'] == 'pdf') {
      return switch (st) {
        'ok' => '已提取正文，${info['pages'] ?? '?'} 页',
        'no_text_layer' => '扫描版，没有文字层',
        'not_indexed' => '有 md 要点，正文没有提取（设置里可改）',
        '' => '还没提取正文',
        _ => st,
      };
    }
    return '';
  }

  Widget _comparisonsTab(AppState app, List<dynamic> comps) {
    if (comps.isEmpty) return const EmptyHint(icon: Icons.table_chart_outlined, title: '还没有放进任何对比');
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        for (final s in comps)
          ListTile(
            leading: const Icon(Icons.table_chart_outlined),
            title: Text(s.name),
            subtitle: Text('${s.n} 篇 · ${s.dims} 个栏目 · ${s.updated.substring(0, 10)}'),
            onTap: () {
              Navigator.of(context).popUntil((r) => r.isFirst);
              app.openComparison(s.id);
            },
          ),
      ],
    );
  }
}
