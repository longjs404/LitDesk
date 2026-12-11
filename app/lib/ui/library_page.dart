import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/db.dart';
import '../core/util.dart';
import 'common.dart';
import 'paper_detail.dart';

Future<void> pickEndNoteLibrary(AppState app) async {
  final f = await FilePicker.pickFile(dialogTitle: '选择 EndNote 文献库（.enl）', type: FileType.custom, allowedExtensions: ['enl']);
  final path = f?.path;
  if (path == null) return;
  app.setSetting('library', 'enl_path', path);
  await app.runSync();
}

class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key});

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  final filter = TextEditingController();
  String group = '', tag = '', read = 'all', sort = 'readnum';

  @override
  void dispose() {
    filter.dispose();
    super.dispose();
  }

  List<Paper> _filtered(AppState app) {
    final q = normalize(filter.text.trim());
    final out = [
      for (final x in app.papers)
        if ((group.isEmpty || x.groups.contains(group)) &&
            (tag.isEmpty || x.enTags.contains(tag)) &&
            (read == 'all' || (read == 'read') == (x.readnum != null)) &&
            (q.isEmpty || normalize('${x.title} ${x.authors.join(' ')} ${x.journal} ${x.doi} ${x.readnumRaw} ${x.year ?? ''} ${x.label}').contains(q)))
          x,
    ];
    int cmpNum(int? a, int? b) => (b ?? -1).compareTo(a ?? -1);
    switch (sort) {
      case 'year':
        out.sort((a, b) => cmpNum(a.year, b.year));
      case 'added':
        out.sort((a, b) => cmpNum(a.addedAt, b.addedAt));
      case 'title':
        out.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
      default:
        out.sort((a, b) => cmpNum(a.readnum, b.readnum));
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    if (app.papers.isEmpty) {
      if (app.sync.running) return const EmptyHint(icon: Icons.sync, title: '正在读取 EndNote 文献库…');
      return EmptyHint(
        icon: Icons.library_books_outlined,
        title: app.libraryConfigured ? '还没有读到文献' : '先选择 EndNote 文献库',
        body: app.libraryConfigured
            ? '文献库：${app.settings.librarySettings.enlPath}${app.libraryExists ? '' : '（找不到这个文件）'}'
            : 'LitDesk 只读打开 .enl，不会修改 EndNote 里的任何内容。',
        action: Wrap(
          spacing: 8,
          children: [
            FilledButton.icon(onPressed: () => pickEndNoteLibrary(app), icon: const Icon(Icons.folder_open), label: const Text('选择 .enl 文件')),
            if (app.libraryExists) OutlinedButton.icon(onPressed: () => app.runSync(), icon: const Icon(Icons.sync), label: const Text('同步')),
          ],
        ),
      );
    }
    final list = _filtered(app);
    final groups = {for (final x in app.papers) ...x.groups}.toList()..sort();
    final tags = {for (final x in app.papers) ...x.enTags}.toList()..sort();
    final cs = Theme.of(context).colorScheme;
    return Row(
      children: [
        SizedBox(
          width: 470,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
                child: TextField(
                  controller: filter,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.filter_list),
                    hintText: '按标题、作者、期刊、DOI、ReadNum 筛选',
                    suffixIcon: filter.text.isEmpty ? null : IconButton(icon: const Icon(Icons.clear), onPressed: () => setState(filter.clear)),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _drop('阅读', read, {'all': '全部', 'read': '已读', 'unread': '未读'}, (v) => setState(() => read = v)),
                    if (groups.isNotEmpty) _drop('分组', group, {'': '全部分组', for (final g in groups) g: g}, (v) => setState(() => group = v)),
                    if (tags.isNotEmpty) _drop('标签', tag, {'': '全部标签', for (final t in tags) t: t}, (v) => setState(() => tag = v)),
                    _drop('排序', sort, {'readnum': '按 ReadNum 排序', 'year': '按年份排序', 'added': '按加入时间排序', 'title': '按标题排序'}, (v) => setState(() => sort = v)),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 8, 4),
                child: Row(
                  children: [
                    Text(list.length == app.papers.length ? '共 ${list.length} 篇' : '筛选出 ${list.length} 篇（共 ${app.papers.length}）', style: Theme.of(context).textTheme.bodySmall),
                    const Spacer(),
                    if (list.length != app.papers.length && list.isNotEmpty && list.length <= 60)
                      TextButton(onPressed: () => app.addToBasket(list.map((x) => x.uid)), child: const Text('全部加入对比篮')),
                  ],
                ),
              ),
              const Divider(),
              Expanded(
                child: ListView.builder(
                  itemCount: list.length,
                  itemBuilder: (_, i) => _PaperRow(paper: list[i], selected: list[i].uid == app.selectedUid),
                ),
              ),
            ],
          ),
        ),
        VerticalDivider(width: 1, color: cs.outlineVariant),
        Expanded(
          child: app.selectedUid == null
              ? const EmptyHint(icon: Icons.article_outlined, title: '选一篇文献看详情', body: '勾选左侧的方框把文献放进对比篮，再到“对比”里新建横向对比。')
              : PaperDetail(key: ValueKey(app.selectedUid), uid: app.selectedUid!),
        ),
      ],
    );
  }

  Widget _drop(String label, String value, Map<String, String> items, ValueChanged<String> onChanged) => DropdownButton<String>(
    value: items.containsKey(value) ? value : items.keys.first,
    isDense: true,
    underline: const SizedBox.shrink(),
    items: [for (final e in items.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
    onChanged: (v) => onChanged(v ?? items.keys.first),
  );
}

class _PaperRow extends StatelessWidget {
  const _PaperRow({required this.paper, required this.selected});

  final Paper paper;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final app = context.read<AppState>();
    final th = Theme.of(context);
    final cs = th.colorScheme;
    final kinds = app.attachmentKinds[paper.uid] ?? const {};
    final nd = app.rn.discussionsOf(paper).length;
    return Material(
      color: selected ? cs.primaryContainer.withValues(alpha: 0.45) : Colors.transparent,
      child: InkWell(
        onTap: () => app.openPaper(paper.uid),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 6, 12, 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Checkbox(value: app.inBasket(paper.uid), onChanged: (_) => app.toggleBasket(paper.uid)),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(paper.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: th.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500, height: 1.25)),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        if (paper.readnumRaw.isNotEmpty) ...[Text(paper.readnumRaw, style: TextStyle(fontSize: 11, color: cs.primary, fontWeight: FontWeight.w600)), const SizedBox(width: 6)],
                        Expanded(
                          child: Text(
                            [paper.shortName, paper.journal].where((x) => x.isNotEmpty).join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                          ),
                        ),
                        if (kinds.contains('md')) Tooltip(message: '有 md 要点', child: Icon(Icons.notes, size: 15, color: cs.secondary)),
                        if (kinds.contains('pdf')) Tooltip(message: '有 PDF', child: Icon(Icons.picture_as_pdf_outlined, size: 15, color: cs.secondary)),
                        if (nd > 0) ...[const SizedBox(width: 2), Pill('讨论 $nd', icon: Icons.forum_outlined, color: cs.tertiary)],
                      ],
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
