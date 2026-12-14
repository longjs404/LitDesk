import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/compare/model.dart';
import '../../core/compare/store.dart';
import '../../core/linkage.dart';
import '../../core/wordlist/lists.dart';
import '../common.dart';
import '../plan_page.dart' show addToPlanDialog;
import '../theme.dart';
import '../words_page.dart' show generateWordList;
import 'controller.dart';
import 'dialogs.dart';
import 'synthesis_tab.dart';
import 'table_tab.dart';
import 'tabs.dart';

const workspaceTabs = ['table', 'side', 'terms', 'numbers', 'kwic', 'synthesis'];

class CompareWorkspace extends StatefulWidget {
  const CompareWorkspace({super.key, required this.id, this.tab});

  final int id;
  final String? tab;

  @override
  State<CompareWorkspace> createState() => _CompareWorkspaceState();
}

class _CompareWorkspaceState extends State<CompareWorkspace> with SingleTickerProviderStateMixin {
  CompareController? ctl;
  late final TabController tabs = TabController(length: workspaceTabs.length, vsync: this, initialIndex: _tabIndex(widget.tab));
  final kwicQuery = ValueNotifier<String>('');

  static int _tabIndex(String? t) => t == null ? 0 : workspaceTabs.indexOf(t).clamp(0, workspaceTabs.length - 1);

  @override
  void initState() {
    super.initState();
    final app = context.read<AppState>();
    final c = loadComparison(app.db, widget.id);
    if (c != null) ctl = CompareController(app, c);
  }

  @override
  void didUpdateWidget(CompareWorkspace old) {
    super.didUpdateWidget(old);
    if (widget.tab != null && widget.tab != old.tab) tabs.index = _tabIndex(widget.tab);
  }

  @override
  void dispose() {
    ctl?.dispose();
    tabs.dispose();
    kwicQuery.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final c0 = ctl;
    if (c0 == null) {
      return EmptyHint(
        icon: Icons.help_outline,
        title: '这个对比不在了',
        action: TextButton(onPressed: () => app.openComparison(null), child: const Text('返回')),
      );
    }
    return ChangeNotifierProvider<CompareController>.value(
      value: c0,
      child: Consumer<CompareController>(
        builder: (context, ctl, _) {
          final th = Theme.of(context);
          final cs = th.colorScheme;
          final missing = [for (final u in app.basket) if (!ctl.c.uids.contains(u)) u];
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 12, 0),
                child: Row(
                  children: [
                    IconButton(tooltip: '返回对比列表', icon: const Icon(Icons.arrow_back), onPressed: () => app.openComparison(null)),
                    Expanded(
                      child: InkWell(
                        onTap: () async {
                          final n = await askText(context, '对比名称', initial: ctl.c.name);
                          if (n != null) ctl.rename(n);
                        },
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(ctl.c.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: th.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
                            Text(
                              '${ctl.papers.length} 篇 · ${ctl.c.dims.length} 个栏目 · 自动摘录 ${ctl.countStatus(CellStatus.auto)} 格 · 大模型 ${ctl.countStatus(CellStatus.llm)} 格'
                              '${ctl.unverified > 0 ? '（${ctl.unverified} 格摘录没核对到）' : ''} · 手动 ${ctl.countStatus(CellStatus.manual)} 格 · ${ago(ctl.c.updated)}保存',
                              style: th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                            ),
                          ],
                        ),
                      ),
                    ),
                    OutlinedButton.icon(onPressed: () => addPapersDialog(context, ctl), icon: const Icon(Icons.post_add, size: 18), label: const Text('文献')),
                    const SizedBox(width: 6),
                    OutlinedButton.icon(onPressed: () => addDimDialog(context, ctl), icon: const Icon(Icons.view_column_outlined, size: 18), label: const Text('栏目')),
                    const SizedBox(width: 6),
                    FilledButton.icon(onPressed: () => llmFillDialog(context, ctl), icon: const Icon(Icons.auto_awesome, size: 18), label: const Text('大模型补全')),
                    const SizedBox(width: 6),
                    MenuAnchor(
                      builder: (context, m, _) => OutlinedButton.icon(
                        onPressed: () => m.isOpen ? m.close() : m.open(),
                        icon: const Icon(Icons.ios_share, size: 18),
                        label: const Text('导出'),
                      ),
                      menuChildren: [
                        MenuItemButton(leadingIcon: const Icon(Icons.grid_on), onPressed: () => exportExcel(ctl), child: const Text('Excel（对比表、术语异同、指标）')),
                        MenuItemButton(leadingIcon: const Icon(Icons.description_outlined), onPressed: () => exportMarkdown(ctl), child: const Text('Markdown（带 EndNote 临时引文）')),
                        MenuItemButton(
                          leadingIcon: const Icon(Icons.forum_outlined),
                          onPressed: app.canSend('researchnote', 'comparison')
                              ? () {
                                  app.sendComparisonToResearchNote(ctl.c);
                                  toast('已发到 ResearchNote 收件箱，手机上也能看');
                                }
                              : null,
                          child: Text(app.canSend('researchnote', 'comparison') ? '发到 ResearchNote' : '发到 ResearchNote（未开启联动）'),
                        ),
                        MenuItemButton(
                          leadingIcon: const Icon(Icons.link),
                          onPressed: () => copyText(linkTo(linkAppId, 'compare', {'id': '${ctl.c.id}'}), what: '已复制对比链接'),
                          child: const Text('复制这个对比的链接'),
                        ),
                      ],
                    ),
                    MenuAnchor(
                      builder: (context, m, _) => IconButton(icon: const Icon(Icons.more_vert), onPressed: () => m.isOpen ? m.close() : m.open()),
                      menuChildren: [
                        SubmenuButton(
                          leadingIcon: const Icon(Icons.dashboard_customize_outlined),
                          menuChildren: [for (final t in dimTemplates.keys) MenuItemButton(onPressed: () => ctl.applyTemplate(t), child: Text(t))],
                          child: const Text('加入模板里的栏目'),
                        ),
                        MenuItemButton(leadingIcon: const Icon(Icons.refresh), onPressed: () => ctl.refill(), child: const Text('全部重新自动提取')),
                        MenuItemButton(
                          leadingIcon: const Icon(Icons.translate),
                          onPressed: ctl.c.uids.isEmpty ? null : () => generateWordList(context, WordListScope.compare(ctl.c.id!, ctl.c.name, ctl.c.uids)),
                          child: const Text('生成生词表（发给 HydroSpeak）'),
                        ),
                        MenuItemButton(
                          leadingIcon: const Icon(Icons.playlist_add),
                          onPressed: ctl.c.uids.isEmpty ? null : () => addToPlanDialog(context, ctl.c.uids),
                          child: const Text('这些文献加入阅读计划'),
                        ),
                        MenuItemButton(leadingIcon: const Icon(Icons.history), onPressed: () => historyDialog(context, ctl), child: const Text('修改记录与恢复')),
                        MenuItemButton(
                          leadingIcon: const Icon(Icons.bookmark_add_outlined),
                          onPressed: () async {
                            final n = await askText(context, '存为文献组', initial: ctl.c.name);
                            if (n != null && n.trim().isNotEmpty) {
                              savePaperSet(app.db, n, ctl.c.uids);
                              toast('已存为文献组“${n.trim()}”');
                            }
                          },
                          child: const Text('这些文献存为文献组'),
                        ),
                        MenuItemButton(
                          leadingIcon: Icon(Icons.delete_outline, color: cs.error),
                          onPressed: () async {
                            if (await confirm(context, '删除对比', '删除“${ctl.c.name}”？删除前会存一份快照，在对比列表下方可以恢复。', ok: '删除', danger: true)) {
                              deleteComparison(app.db, ctl.c.id!);
                              app.openComparison(null);
                            }
                          },
                          child: const Text('删除这个对比'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (missing.isNotEmpty)
                Container(
                  margin: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  decoration: BoxDecoration(color: cs.secondaryContainer.withValues(alpha: 0.5), borderRadius: BorderRadius.circular(6)),
                  child: Row(
                    children: [
                      Icon(Icons.shopping_basket_outlined, size: 18, color: cs.secondary),
                      const SizedBox(width: 8),
                      Expanded(child: Text('对比篮里还有 ${missing.length} 篇不在这个对比里')),
                      TextButton(onPressed: () => ctl.addPapers(missing), child: const Text('加进来')),
                    ],
                  ),
                ),
              TabBar(
                controller: tabs,
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                tabs: const [
                  Tab(icon: Icon(Icons.table_chart_outlined, size: 18), text: '对比表', iconMargin: EdgeInsets.zero),
                  Tab(icon: Icon(Icons.view_week_outlined, size: 18), text: '并排阅读', iconMargin: EdgeInsets.zero),
                  Tab(icon: Icon(Icons.category_outlined, size: 18), text: '术语异同', iconMargin: EdgeInsets.zero),
                  Tab(icon: Icon(Icons.bar_chart, size: 18), text: '指标与数值', iconMargin: EdgeInsets.zero),
                  Tab(icon: Icon(Icons.format_quote, size: 18), text: '原话对照', iconMargin: EdgeInsets.zero),
                  Tab(icon: Icon(Icons.auto_awesome_outlined, size: 18), text: '异同归纳', iconMargin: EdgeInsets.zero),
                ],
              ),
              const Divider(),
              Expanded(
                child: TabBarView(
                  controller: tabs,
                  physics: const NeverScrollableScrollPhysics(),
                  children: [
                    TableTab(ctl: ctl),
                    SideBySideTab(ctl: ctl),
                    TermsTab(
                      ctl: ctl,
                      onKwic: (t) {
                        kwicQuery.value = t;
                        tabs.animateTo(workspaceTabs.indexOf('kwic'));
                      },
                    ),
                    NumbersTab(ctl: ctl),
                    KwicTab(ctl: ctl, query: kwicQuery),
                    SynthesisTab(ctl: ctl),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 列表里的一行对比（颜色点是前几篇文献的颜色）。
class ComparisonDots extends StatelessWidget {
  const ComparisonDots({super.key, required this.n});

  final int n;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 80,
    child: Wrap(
    spacing: 0,
    runSpacing: 2,
    children: [
      for (var i = 0; i < n.clamp(0, 8); i++)
        Container(margin: const EdgeInsets.only(right: 2), width: 8, height: 8, decoration: BoxDecoration(color: seriesColorOf(context, i), shape: BoxShape.circle)),
    ],
    ),
  );
}
