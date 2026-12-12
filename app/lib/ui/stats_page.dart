import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/author_groups.dart';
import '../core/authors.dart';
import '../core/insights.dart';
import '../core/pdf_text.dart';
import '../core/xlsx.dart';
import 'charts.dart';
import 'common.dart';
import 'compare/dialogs.dart' show saveBytes;

/// 统计：阅读看板、作者（第一作者、通讯作者、全部作者、同名归并）、数据与方法。只读本机索引，不调用模型。
class StatsPage extends StatefulWidget {
  const StatsPage({super.key});

  @override
  State<StatsPage> createState() => _StatsPageState();
}

const _statsTabs = ['reading', 'authors', 'terms'];

class _StatsPageState extends State<StatsPage> with SingleTickerProviderStateMixin {
  late final TabController tabs = TabController(length: 3, vsync: this);

  @override
  void dispose() {
    tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final want = app.statsTab;
    if (want != null) {
      final i = _statsTabs.indexOf(want);
      if (i >= 0 && tabs.index != i) tabs.index = i;
      app.statsTab = null;
    }
    if (app.papers.isEmpty) return const EmptyHint(icon: Icons.insights_outlined, title: '同步文献库后这里显示统计');
    return Column(
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: TabBar(
            controller: tabs,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: const [
              Tab(text: '阅读看板'),
              Tab(text: '作者'),
              Tab(text: '数据与方法'),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: TabBarView(controller: tabs, children: const [_ReadingTab(), AuthorsTab(), _TermsTab()]),
        ),
      ],
    );
  }
}

// ==================================================================== 阅读看板
class _ReadingTab extends StatelessWidget {
  const _ReadingTab();

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final th = Theme.of(context);
    final cs = th.colorScheme;
    final s = readingStats(app.db);
    String shortMonth(String m) => m.substring(2).replaceFirst('-', '/');
    final readColor = cs.primary;
    final restColor = cs.outlineVariant;
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 32),
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            StatTile('${s.papers}', '文献库'),
            StatTile('${s.read}', '已读', hint: 'EndNote 里给了 ReadNum 的文献'),
            StatTile('${s.unread}', '未读'),
            StatTile('${s.thisYear}', '今年读完', hint: ReadingStats.note),
            StatTile(s.pace.toStringAsFixed(1), '近 6 个月每月读完', hint: ReadingStats.note),
            if (s.firstReadnum != null) StatTile('${s.firstReadnum}–${s.latestReadnum}', 'ReadNum 范围'),
          ],
        ),
        const SectionTitle('每月读完', padding: EdgeInsets.fromLTRB(0, 22, 0, 4)),
        Text('${ReadingStats.note}点柱子看那个月读完的文献。', style: th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
        const SizedBox(height: 8),
        BarChart(
          labels: [for (final m in s.months) shortMonth(m)],
          series: [s.readByMonth],
          colors: [readColor],
          names: const ['读完'],
          onTap: (i) => _monthDialog(context, app, s.months[i]),
        ),
        const SectionTitle('每月加入文献库', padding: EdgeInsets.fromLTRB(0, 22, 0, 8)),
        BarChart(labels: [for (final m in s.months) shortMonth(m)], series: [s.addedByMonth], colors: [cs.tertiary], names: const ['加入']),
        const SectionTitle('发表年份', padding: EdgeInsets.fromLTRB(0, 22, 0, 8)),
        BarChart(
          labels: [for (final y in s.years) '$y'],
          series: [
            s.yearRead,
            [for (var i = 0; i < s.years.length; i++) s.yearAll[i] - s.yearRead[i]],
          ],
          colors: [readColor, restColor],
          names: const ['已读', '未读'],
        ),
        const SizedBox(height: 18),
        LayoutBuilder(
          builder: (context, box) {
            final wide = box.maxWidth > 900;
            final journals = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SectionTitle('读得最多的期刊'),
                RankBars(rows: s.journals, color: readColor, onTap: (j) => app.openSearch(j)),
              ],
            );
            final labels = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SectionTitle('已读文献的标签'),
                RankBars(rows: s.labels, color: cs.tertiary, onTap: (l) => app.openSearch(l)),
              ],
            );
            return wide
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: journals),
                      const SizedBox(width: 32),
                      Expanded(child: labels),
                    ],
                  )
                : Column(children: [journals, const SizedBox(height: 12), labels]);
          },
        ),
        if (s.topics.isNotEmpty && s.quarters.isNotEmpty) ...[
          const SectionTitle('主题随阅读时间的变化（按季度）', padding: EdgeInsets.fromLTRB(0, 22, 0, 6)),
          _TopicGrid(s.quarters, s.topics),
        ],
        if (s.recent.isNotEmpty) ...[
          const SectionTitle('最近读完', padding: EdgeInsets.fromLTRB(0, 22, 0, 6)),
          for (final (uid, rn, title, month) in s.recent)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: SizedBox(
                width: 70,
                child: Text(rn, style: th.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600)),
              ),
              title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: Text(month ?? '', style: th.textTheme.bodySmall),
              onTap: () => app.openPaper(uid),
            ),
        ],
      ],
    );
  }

  Future<void> _monthDialog(BuildContext context, AppState app, String month) => showDialog<void>(
    context: context,
    builder: (c) {
      final rows = readingMonth(app.db, month);
      return AlertDialog(
        title: Text('$month 读完的文献（${rows.length} 篇）'),
        content: SizedBox(
          width: 640,
          height: 420,
          child: ListView(
            children: [
              for (final (uid, rn, title) in rows)
                ListTile(
                  dense: true,
                  leading: SizedBox(width: 70, child: Text(rn)),
                  title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
                  onTap: () {
                    Navigator.pop(c);
                    app.openPaper(uid);
                  },
                ),
            ],
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('关闭'))],
      );
    },
  );
}

class _TopicGrid extends StatelessWidget {
  const _TopicGrid(this.quarters, this.topics);

  final List<String> quarters;
  final List<(String, int, List<int>)> topics;

  @override
  Widget build(BuildContext context) {
    final th = Theme.of(context);
    final cs = th.colorScheme;
    final mx = topics.expand((t) => t.$3).fold(1, (a, b) => a > b ? a : b);
    final head = th.textTheme.labelSmall?.copyWith(color: cs.onSurfaceVariant);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(width: 150, child: Text('主题（已读篇数）', style: head)),
              for (final q in quarters)
                SizedBox(
                  width: 54,
                  child: Text(q, style: head, textAlign: TextAlign.center),
                ),
            ],
          ),
          const SizedBox(height: 4),
          for (final (term, n, counts) in topics)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 1),
              child: Row(
                children: [
                  SizedBox(
                    width: 150,
                    child: Text('$term（$n）', maxLines: 1, overflow: TextOverflow.ellipsis, style: th.textTheme.bodySmall),
                  ),
                  for (var i = 0; i < quarters.length; i++)
                    Tooltip(
                      message: '$term · ${quarters[i]}：${counts[i]} 篇',
                      child: Container(
                        width: 52,
                        height: 20,
                        margin: const EdgeInsets.symmetric(horizontal: 1),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: counts[i] == 0 ? cs.surfaceContainerLow : cs.primary.withValues(alpha: 0.15 + 0.75 * counts[i] / mx),
                          borderRadius: BorderRadius.circular(3),
                        ),
                        child: Text(
                          counts[i] == 0 ? '' : '${counts[i]}',
                          style: TextStyle(fontSize: 11, color: counts[i] / mx > 0.5 ? cs.onPrimary : cs.onSurface),
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

// ==================================================================== 作者
class AuthorsTab extends StatefulWidget {
  const AuthorsTab({super.key});

  @override
  State<AuthorsTab> createState() => _AuthorsTabState();
}

class _AuthorsTabState extends State<AuthorsTab> {
  String scope = 'all';
  String view = 'first';
  final filter = TextEditingController();
  String? expanded;

  @override
  void dispose() {
    filter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final th = Theme.of(context);
    final cs = th.colorScheme;
    final s = authorSummary(app.db, scope: scope);
    final groups = view == 'groups' || view == 'first' ? buildAuthorGroups(s, loadDistinct(app.db)) : const <AuthorGroup>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 4),
          child: Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SegmentedButton<String>(
                segments: [
                  const ButtonSegment(value: 'first', label: Text('第一作者')),
                  const ButtonSegment(value: 'corr', label: Text('通讯作者')),
                  const ButtonSegment(value: 'all', label: Text('全部作者')),
                  ButtonSegment(value: 'groups', label: Text('同名待确认${groups.isEmpty && view != 'groups' ? '' : ' ${groups.length}'}')),
                  const ButtonSegment(value: 'decisions', label: Text('已合并与排除')),
                ],
                selected: {view},
                showSelectedIcon: false,
                onSelectionChanged: (v) => setState(() {
                  view = v.first;
                  expanded = null;
                }),
              ),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'all', label: Text('全部文献')),
                  ButtonSegment(value: 'read', label: Text('只看已读')),
                ],
                selected: {scope},
                showSelectedIcon: false,
                onSelectionChanged: (v) => setState(() => scope = v.first),
              ),
              OutlinedButton.icon(
                onPressed: () => saveBytes(
                  '作者汇总.xlsx',
                  buildXlsx([
                    for (final (name, head, rows) in authorSheets(s)) Sheet(name, head, rows, widths: const {0: 28, 2: 40, 3: 90}),
                  ]),
                  ' Excel',
                ),
                icon: const Icon(Icons.grid_on, size: 18),
                label: const Text('导出 Excel'),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 4, 24, 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '${s.papers.length} 篇文献，${s.authors.length} 位作者（同一人的不同写法已按姓名归并）。'
                  '通讯作者识别了 ${s.corrKnown} 篇：依次看 EndNote 作者地址、md 要点、PDF 首尾页，识别结果标明依据，可以在文献详情里改。',
                  style: th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                ),
              ),
              TextButton.icon(
                onPressed: () => _redetect(context, app),
                icon: const Icon(Icons.manage_search, size: 18),
                label: const Text('重新识别通讯作者'),
              ),
            ],
          ),
        ),
        if (view == 'first' || view == 'corr' || view == 'all')
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 6),
            child: SizedBox(
              width: 320,
              child: TextField(
                controller: filter,
                decoration: const InputDecoration(prefixIcon: Icon(Icons.search, size: 18), hintText: '按姓名筛选'),
                onChanged: (_) => setState(() {}),
              ),
            ),
          ),
        const Divider(height: 1),
        Expanded(
          child: switch (view) {
            'groups' => _groupsView(app, groups),
            'decisions' => _decisionsView(app),
            _ => _authorList(app, s),
          },
        ),
      ],
    );
  }

  Future<void> _redetect(BuildContext context, AppState app) async {
    final pdfMode = app.settings.librarySettings.pdfMode;
    final r = await runWithProgress<Map<String, int>>(
      context,
      '识别通讯作者',
      (report, stopped) => detectCorr(
        app.db,
        pdfEdge: pdfMode == 'off' ? null : (path) => pdfEdgeText(path),
        progress: (d, t, detail) => report('$d / $t  $detail', t == 0 ? null : d / t),
        shouldStop: stopped,
      ),
      cancellable: true,
    );
    if (r == null) return;
    setState(() {});
    toast(r.isEmpty ? '没有新识别出的通讯作者' : '识别完成：${[for (final e in r.entries) '${basisNames[e.key] ?? e.key} ${e.value} 篇'].join('，')}');
  }

  Widget _authorList(AppState app, AuthorSummary s) {
    final th = Theme.of(context);
    final cs = th.colorScheme;
    List<String> pick(AuthorStat a) => switch (view) {
      'corr' => a.corr,
      'all' => a.all,
      _ => a.first,
    };
    final q = foldLower(filter.text.trim());
    final rows =
        [
          for (final a in s.authors)
            if (pick(a).isNotEmpty && (q.isEmpty || foldLower('${a.name} ${a.variants.join(' ')}').contains(q))) a,
        ]..sort((a, b) {
          final d = pick(b).length - pick(a).length;
          return d != 0 ? d : a.name.compareTo(b.name);
        });
    if (rows.isEmpty) {
      return EmptyHint(
        icon: Icons.person_search_outlined,
        title: view == 'corr' ? '还没有识别出通讯作者' : '没有符合条件的作者',
        body: view == 'corr' ? '同步时会自动识别；PDF 正文设为“不提取”时只看作者地址字段和 md 要点。' : null,
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      itemCount: rows.length,
      itemBuilder: (context, i) {
        final a = rows[i];
        final uids = pick(a);
        final open = expanded == a.key;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(
              dense: true,
              leading: SizedBox(
                width: 34,
                child: Text(
                  '${i + 1}',
                  style: th.textTheme.bodySmall?.copyWith(color: cs.outline),
                  textAlign: TextAlign.right,
                ),
              ),
              title: Row(
                children: [
                  Flexible(
                    child: Text(
                      a.name,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (a.merged.isNotEmpty) ...[const SizedBox(width: 6), Pill('已合并 ${a.merged.length} 种写法', icon: Icons.merge_type)],
                ],
              ),
              subtitle: a.variants.length > 1
                  ? Text('库里的写法：${a.variants.join(' | ')}', maxLines: 1, overflow: TextOverflow.ellipsis)
                  : null,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('${uids.length} 篇', style: th.textTheme.titleSmall),
                  const SizedBox(width: 12),
                  Text(
                    '一作 ${a.first.length} · 通讯 ${a.corr.length} · 共 ${a.all.length}',
                    style: th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                  ),
                  Icon(open ? Icons.expand_less : Icons.expand_more),
                ],
              ),
              onTap: () => setState(() => expanded = open ? null : a.key),
            ),
            if (open)
              Padding(
                padding: const EdgeInsets.fromLTRB(62, 0, 12, 8),
                child: Column(
                  children: [
                    for (final u in ([...uids]..sort((x, y) => (s.papers[y]?.year ?? 0) - (s.papers[x]?.year ?? 0))))
                      if (s.papers[u] != null)
                        ListTile(
                          dense: true,
                          visualDensity: VisualDensity.compact,
                          leading: SizedBox(
                            width: 60,
                            child: Text(s.papers[u]!.readnum.isEmpty ? '未读' : s.papers[u]!.readnum, style: th.textTheme.bodySmall),
                          ),
                          title: Text(s.papers[u]!.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                            [
                              '${s.papers[u]!.year ?? ''}',
                              s.papers[u]!.journal,
                              if (s.papers[u]!.corr.isNotEmpty)
                                '通讯：${s.papers[u]!.corr.join('; ')}（${basisNames[s.papers[u]!.corrBasis] ?? ''}）',
                            ].where((x) => x.isNotEmpty).join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () => app.openPaper(u),
                        ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _groupsView(AppState app, List<AuthorGroup> groups) {
    if (groups.isEmpty) {
      return const EmptyHint(
        icon: Icons.verified_user_outlined,
        title: '没有待确认的同名写法',
        body: '同一个姓、名字的全拼和缩写能对上的写法（如 Chen, Deliang 和 Chen, D. L.）会列在这里，由你决定是否合并。',
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
      children: [
        Text('名字的全拼和缩写对得上的写法放在一组，旁证是共同合作者、相同期刊和相近年份。勾选是同一人的写法后合并；没勾的会记为“不是同一人”，以后不再提示。', style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 8),
        for (final g in groups) _GroupCard(key: ValueKey(g.id), group: g, onDone: () => setState(() {})),
      ],
    );
  }

  Widget _decisionsView(AppState app) {
    final th = Theme.of(context);
    final d = authorDecisions(app.db);
    if (d.merged.isEmpty && d.distinct.isEmpty) {
      return const EmptyHint(icon: Icons.history, title: '还没有合并或排除过作者写法');
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
      children: [
        if (d.merged.isNotEmpty) ...[
          const SectionTitle('已合并'),
          for (final (key, name, aliases) in d.merged)
            Card(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
                    for (final (ak, an) in aliases)
                      Row(
                        children: [
                          const Icon(Icons.subdirectory_arrow_right, size: 16),
                          const SizedBox(width: 4),
                          Expanded(child: Text(an, style: th.textTheme.bodySmall)),
                          TextButton(
                            onPressed: () {
                              unmergeAuthor(app.db, ak);
                              setState(() {});
                            },
                            child: const Text('拆开'),
                          ),
                        ],
                      ),
                    if (key.isEmpty) const SizedBox.shrink(),
                  ],
                ),
              ),
            ),
        ],
        if (d.distinct.isNotEmpty) ...[
          const SectionTitle('记为不是同一人', padding: EdgeInsets.fromLTRB(0, 18, 0, 6)),
          for (final (a, an, b, bn) in d.distinct)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text('$an  ≠  $bn'),
              trailing: TextButton(
                onPressed: () {
                  undistinct(app.db, a, b);
                  setState(() {});
                },
                child: const Text('撤销'),
              ),
            ),
        ],
      ],
    );
  }
}

class _GroupCard extends StatefulWidget {
  const _GroupCard({super.key, required this.group, required this.onDone});

  final AuthorGroup group;
  final VoidCallback onDone;

  @override
  State<_GroupCard> createState() => _GroupCardState();
}

class _GroupCardState extends State<_GroupCard> {
  late final Set<String> checked = {
    for (final m in widget.group.members)
      if (m.checked) m.key,
  };
  late String target = widget.group.suggestKey;

  @override
  Widget build(BuildContext context) {
    final app = context.read<AppState>();
    final g = widget.group;
    final th = Theme.of(context);
    final cs = th.colorScheme;
    final levelColor = switch (g.level) {
      'high' => const Color(0xFF2E7D32),
      'mid' => cs.tertiary,
      _ => cs.outline,
    };
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(g.suggestName, style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(width: 8),
                Pill(g.levelName, color: levelColor),
                const Spacer(),
                Text('共 ${g.total} 篇', style: th.textTheme.bodySmall),
              ],
            ),
            const SizedBox(height: 4),
            RadioGroup<String>(
              groupValue: target,
              onChanged: (v) => setState(() => target = v ?? target),
              child: Column(children: [_members(g, th, cs)]),
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              children: [
                FilledButton.tonal(
                  onPressed: checked.length < 2
                      ? null
                      : () {
                          final to = checked.contains(target) ? target : checked.first;
                          final name = g.members.firstWhere((m) => m.key == to).name;
                          try {
                            final r = resolveAuthors(
                              app.db,
                              merge: checked.toList(),
                              to: to,
                              name: name,
                              reject: [
                                for (final m in g.members)
                                  if (!checked.contains(m.key)) m.key,
                              ],
                            );
                            toast('已合并 ${r.merged + 1} 种写法为 $name');
                            widget.onDone();
                          } catch (e) {
                            toast('$e', error: true);
                          }
                        },
                  child: Text('合并勾选的 ${checked.length} 种写法'),
                ),
                TextButton(
                  onPressed: () {
                    resolveAuthors(app.db, merge: const [], to: '', reject: [for (final m in g.members) m.key]);
                    toast('已记为不是同一人');
                    widget.onDone();
                  },
                  child: const Text('都不是同一人'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _members(AuthorGroup g, ThemeData th, ColorScheme cs) => Column(
    children: [
      for (final m in g.members)
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Checkbox(
              value: checked.contains(m.key),
              onChanged: (v) => setState(() => v == true ? checked.add(m.key) : checked.remove(m.key)),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(m.name, style: const TextStyle(fontWeight: FontWeight.w500)),
                        Text(
                          '${m.count} 篇（一作 ${m.first}，通讯 ${m.corr}）${m.years == null ? '' : ' · ${m.years!.$1}–${m.years!.$2}'}',
                          style: th.textTheme.bodySmall,
                        ),
                        Pill(
                          m.levelName,
                          color: m.level == 'high'
                              ? const Color(0xFF2E7D32)
                              : m.level == 'mid'
                              ? cs.tertiary
                              : cs.outline,
                        ),
                      ],
                    ),
                    if (m.variants.length > 1) Text('写法：${m.variants.join(' | ')}', style: th.textTheme.bodySmall),
                    if (m.sharedCoauthors.isNotEmpty)
                      Text(
                        '共同合作者：${m.sharedCoauthors.join('；')}${m.nSharedCoauthors > m.sharedCoauthors.length ? ' 等 ${m.nSharedCoauthors} 人' : ''}',
                        style: th.textTheme.bodySmall,
                      ),
                    if (m.journals.isNotEmpty)
                      Text('期刊：${m.journals.join('；')}', style: th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                    if (m.also.isNotEmpty) Text('也可能是：${m.also.join('；')}', style: th.textTheme.bodySmall?.copyWith(color: cs.tertiary)),
                  ],
                ),
              ),
            ),
            Tooltip(
              message: '合并后用这个名字',
              child: Radio<String>(value: m.key),
            ),
          ],
        ),
    ],
  );
}

// ==================================================================== 数据与方法
class _TermsTab extends StatefulWidget {
  const _TermsTab();

  @override
  State<_TermsTab> createState() => _TermsTabState();
}

class _TermsTabState extends State<_TermsTab> {
  String kind = '数据', partner = '方法';

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final th = Theme.of(context);
    final cs = th.colorScheme;
    final tm = termMap(app.db, kind: kind, partnerKind: partner);
    final (y0, y1) = tm.years;
    final yearLabels = [for (var y = y0; y <= y1; y++) '$y'];
    const kinds = ['数据', '方法', '主题', '对象', '区域'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 6),
          child: Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SegmentedButton<String>(
                segments: [for (final k in kinds) ButtonSegment(value: k, label: Text(k))],
                selected: {kind},
                showSelectedIcon: false,
                onSelectionChanged: (v) => setState(() {
                  kind = v.first;
                  if (partner == kind) partner = kind == '方法' ? '数据' : '方法';
                }),
              ),
              Text('常一起出现的', style: th.textTheme.bodyMedium),
              DropdownButton<String>(
                value: partner,
                isDense: true,
                items: [
                  for (final k in kinds)
                    if (k != kind) DropdownMenuItem(value: k, child: Text(k)),
                ],
                onChanged: (v) => setState(() => partner = v!),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
          child: Text(
            '术语表里“$kind”类的词条（含同义写法）在 ${tm.papers} 篇文献的 md 要点、摘要和 PDF 正文里出现的篇数（不算参考文献），按发表年份 $y0–$y1 分布。点一行在检索里查看原文。',
            style: th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: tm.rows.isEmpty
              ? const EmptyHint(icon: Icons.dataset_outlined, title: '这一类术语在文献库里还没有出现', body: '可以在术语表里补充同义写法后重新同步。')
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                  itemCount: tm.rows.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, i) {
                    final r = tm.rows[i];
                    return InkWell(
                      onTap: () => app.openSearch(r.term),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 170,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(r.term, style: const TextStyle(fontWeight: FontWeight.w600)),
                                  Text(r.table, style: th.textTheme.labelSmall?.copyWith(color: cs.outline)),
                                ],
                              ),
                            ),
                            SizedBox(width: 70, child: Text('${r.n} 篇', style: th.textTheme.titleSmall)),
                            SizedBox(width: 70, child: Text('已读 ${r.nRead}', style: th.textTheme.bodySmall)),
                            SizedBox(width: 96, child: Text(r.first == null ? '' : '${r.first}–${r.last}', style: th.textTheme.bodySmall)),
                            Sparkbars(values: r.hist, labels: yearLabels, width: 180),
                            const SizedBox(width: 10),
                            SizedBox(
                              width: 64,
                              child: Tooltip(
                                message: '$y1 年及之前 5 年',
                                child: Text('近 5 年 ${r.recent}', style: th.textTheme.bodySmall),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                r.partners.map((x) => '${x.$1} ${x.$2}').join('、'),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                              ),
                            ),
                          ],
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
