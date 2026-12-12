import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/compare/model.dart';
import '../../core/compare/store.dart';
import '../../core/db.dart';
import '../../core/wordlist/lists.dart';
import '../common.dart';
import '../plan_page.dart' show addToPlanDialog;
import '../words_page.dart' show generateWordList;
import 'controller.dart';
import 'workspace.dart';

class CompareHomePage extends StatelessWidget {
  const CompareHomePage({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final id = app.openComparisonId;
    if (id != null) return CompareWorkspace(key: ValueKey('cmp-$id'), id: id, tab: app.openComparisonTab);
    return const _CompareHome();
  }
}

class _CompareHome extends StatefulWidget {
  const _CompareHome();

  @override
  State<_CompareHome> createState() => _CompareHomeState();
}

class _CompareHomeState extends State<_CompareHome> {
  final name = TextEditingController();
  String template = dimTemplates.keys.first;

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  String _autoName(List<Paper> ps) => ps.length <= 2 ? ps.map((p) => p.shortName).join(' 与 ') : '${ps.take(2).map((p) => p.shortName).join('、')} 等 ${ps.length} 篇';

  void _create(AppState app) {
    final ps = papersByUids(app.db, app.basket);
    if (ps.isEmpty) return;
    final c = app.compare.create(name.text.trim().isEmpty ? _autoName(ps) : name.text.trim(), [for (final p in ps) p.uid], [for (final k in dimTemplates[template]!) presetDim(k)]);
    app.comparisonChanged(c);
    name.clear();
    app.clearBasket();
    app.openComparison(c.id);
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final th = Theme.of(context);
    final cs = th.colorScheme;
    final basket = papersByUids(app.db, app.basket);
    final saved = listComparisons(app.db);
    final sets = listPaperSets(app.db);
    final existing = {for (final s in saved) s.id};
    final deleted = [
      for (final h in historyOf(app.db))
        if (h.what == '删除对比' && !existing.contains(h.comparisonId)) h,
    ];
    return ListView(
      padding: const EdgeInsets.fromLTRB(28, 20, 28, 40),
      children: [
        Text('横向对比', style: th.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        Text('把几篇文献放在一起比：每格内容都标明出处，可以改；术语、指标和原句都能并排看；大模型的归纳逐条核对原文。', style: th.textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant)),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('新建对比', style: th.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextField(controller: name, decoration: InputDecoration(labelText: '名称（可不填）', hintText: basket.isEmpty ? '例如：青藏高原降水产品评估' : _autoName(basket))),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text('栏目模板', style: th.textTheme.labelLarge),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final e in dimTemplates.entries)
                      Tooltip(
                        message: e.value.map((k) => presetDim(k).name).join('、'),
                        child: ChoiceChip(label: Text(e.key), selected: template == e.key, onSelected: (_) => setState(() => template = e.key)),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Text('包含：${dimTemplates[template]!.map((k) => presetDim(k).name).join('、')}。建好后随时可以加减栏目、加自定义栏目。', style: th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Text('对比篮（${basket.length} 篇）', style: th.textTheme.labelLarge),
                    const Spacer(),
                    if (sets.isNotEmpty)
                      MenuAnchor(
                        builder: (context, m, _) => TextButton.icon(onPressed: () => m.isOpen ? m.close() : m.open(), icon: const Icon(Icons.bookmarks_outlined, size: 18), label: const Text('放入文献组')),
                        menuChildren: [for (final s in sets) MenuItemButton(onPressed: () => app.addToBasket(s.$3), child: Text('${s.$2}（${s.$3.length} 篇）'))],
                      ),
                    if (basket.isNotEmpty) TextButton(onPressed: app.clearBasket, child: const Text('清空')),
                  ],
                ),
                const SizedBox(height: 4),
                if (basket.isEmpty)
                  Text('对比篮是空的。在“文献库”或“检索”里勾选文献，或者放入一个文献组。', style: th.textTheme.bodySmall?.copyWith(color: cs.outline))
                else
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final p in basket)
                        Tooltip(
                          message: p.title,
                          child: InputChip(label: Text(p.shortName), onDeleted: () => app.toggleBasket(p.uid)),
                        ),
                    ],
                  ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    FilledButton.icon(
                      onPressed: basket.isEmpty ? null : () => _create(app),
                      icon: const Icon(Icons.table_chart_outlined),
                      label: Text(basket.isEmpty ? '新建对比' : '用这 ${basket.length} 篇新建对比'),
                    ),
                    const SizedBox(width: 12),
                    if (basket.length == 1) Text('一篇也能建，之后再加文献。', style: th.textTheme.bodySmall),
                  ],
                ),
              ],
            ),
          ),
        ),
        SectionTitle('已保存的对比（${saved.length}）', padding: const EdgeInsets.fromLTRB(0, 24, 0, 8)),
        if (saved.isEmpty) Text('还没有。', style: th.textTheme.bodySmall),
        for (final s in saved)
          Card(
            margin: const EdgeInsets.only(bottom: 6),
            child: ListTile(
              leading: ComparisonDots(n: s.n),
              title: Text(s.name, style: const TextStyle(fontWeight: FontWeight.w500)),
              subtitle: Text('${s.n} 篇 · ${s.dims} 个栏目 · ${ago(s.updated)}更新'),
              onTap: () => app.openComparison(s.id),
              trailing: MenuAnchor(
                builder: (context, m, _) => IconButton(icon: const Icon(Icons.more_vert), onPressed: () => m.isOpen ? m.close() : m.open()),
                menuChildren: [
                  MenuItemButton(leadingIcon: const Icon(Icons.open_in_new), onPressed: () => app.openComparison(s.id), child: const Text('打开')),
                  MenuItemButton(
                    leadingIcon: const Icon(Icons.copy_all),
                    onPressed: () {
                      final c = loadComparison(app.db, s.id)!;
                      c.id = null;
                      c.name = '${c.name}（副本）';
                      saveComparison(app.db, c);
                      setState(() {});
                    },
                    child: const Text('复制一份'),
                  ),
                  MenuItemButton(
                    leadingIcon: Icon(Icons.delete_outline, color: cs.error),
                    onPressed: () async {
                      if (await confirm(context, '删除对比', '删除“${s.name}”？删除前会存一份快照，可以在下面恢复。', ok: '删除', danger: true)) {
                        deleteComparison(app.db, s.id);
                        setState(() {});
                      }
                    },
                    child: const Text('删除'),
                  ),
                ],
              ),
            ),
          ),
        if (sets.isNotEmpty) ...[
          SectionTitle('文献组（${sets.length}）', padding: const EdgeInsets.fromLTRB(0, 24, 0, 8)),
          for (final s in sets)
            ListTile(
              leading: const Icon(Icons.bookmarks_outlined),
              title: Text(s.$2),
              subtitle: Text('${s.$3.length} 篇'),
              trailing: Wrap(
                children: [
                  TextButton(onPressed: () => app.addToBasket(s.$3), child: const Text('放进对比篮')),
                  TextButton(onPressed: () => generateWordList(context, WordListScope.set(s.$1, s.$2, s.$3)), child: const Text('生词表')),
                  TextButton(onPressed: () => addToPlanDialog(context, s.$3), child: const Text('加入计划')),
                  IconButton(
                    tooltip: '删除文献组',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () async {
                      if (await confirm(context, '删除文献组', '删除“${s.$2}”？文献本身不受影响。', ok: '删除', danger: true)) {
                        deletePaperSet(app.db, s.$1);
                        setState(() {});
                      }
                    },
                  ),
                ],
              ),
            ),
        ],
        if (deleted.isNotEmpty) ...[
          SectionTitle('最近删除的对比', padding: const EdgeInsets.fromLTRB(0, 24, 0, 8)),
          for (final h in deleted.take(10))
            ListTile(
              leading: const Icon(Icons.restore_from_trash_outlined),
              title: Text(h.name),
              subtitle: Text('删除于 ${shortDate(h.at)}'),
              trailing: TextButton(
                onPressed: () {
                  final id = restoreSnapshot(app.db, h.id);
                  app.openComparison(id);
                },
                child: const Text('恢复'),
              ),
            ),
        ],
      ],
    );
  }
}
