import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/linkage.dart' show dateKey, linkTo;
import '../core/plan.dart';
import '../core/reviewme.dart';
import 'common.dart';

// ------------------------------------------------------------------ 加入计划
class _AddOpts {
  _AddOpts(this.listId, this.listName, this.status, this.priority, this.due, this.note);

  final int listId, priority;
  final String listName, status, due, note;
}

/// 把文献加入阅读计划：选清单、状态、优先级、截止日期。返回加入的篇数。
Future<int> addToPlanDialog(BuildContext context, List<String> uids, {int? listId}) async {
  if (uids.isEmpty) return 0;
  final app = context.read<AppState>();
  final r = await showDialog<_AddOpts>(
    context: context,
    builder: (_) => _AddToPlanDialog(count: uids.length, lists: planLists(app.db), initialList: listId),
  );
  if (r == null) return 0;
  try {
    final (added, skipped) = addToPlan(app.db, uids, listId: r.listId, status: r.status, priority: r.priority, due: r.due, note: r.note);
    app.planChanged();
    toast(skipped == 0 ? '已加入“${r.listName}”：$added 篇' : '已加入“${r.listName}”：$added 篇，另有 $skipped 篇本来就在这个清单里');
    return added;
  } catch (e) {
    toast('$e', error: true);
    return 0;
  }
}

/// 截止日期的几个快捷选项：今天、本周日、下周日、月底。
Map<String, String> quickDueDates([DateTime? now]) {
  final d = now ?? DateTime.now();
  final today = DateTime(d.year, d.month, d.day);
  final sunday = today.add(Duration(days: 7 - today.weekday));
  return {
    '今天': dateKey(today),
    '本周日': dateKey(sunday),
    '下周日': dateKey(sunday.add(const Duration(days: 7))),
    '月底': dateKey(DateTime(today.year, today.month + 1, 0)),
  };
}

Future<String?> pickDueDate(BuildContext context, String current) async {
  final now = DateTime.now();
  final first = DateTime(now.year - 2), last = DateTime(now.year + 5, 12, 31);
  var init = DateTime.tryParse(current) ?? now;
  if (init.isBefore(first) || init.isAfter(last)) init = now;
  final d = await showDatePicker(context: context, initialDate: init, firstDate: first, lastDate: last, helpText: '截止日期');
  return d == null ? null : dateKey(d);
}

class _AddToPlanDialog extends StatefulWidget {
  const _AddToPlanDialog({required this.count, required this.lists, this.initialList});

  final int count;
  final List<PlanList> lists;
  final int? initialList;

  @override
  State<_AddToPlanDialog> createState() => _AddToPlanDialogState();
}

class _AddToPlanDialogState extends State<_AddToPlanDialog> {
  late int listId = widget.lists.any((l) => l.id == widget.initialList) ? widget.initialList! : widget.lists.first.id;
  String status = '待读';
  int priority = 2;
  String due = '';
  final note = TextEditingController();

  @override
  void dispose() {
    note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final th = Theme.of(context);
    return AlertDialog(
      title: Text('加入阅读计划（${widget.count} 篇）'),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DropdownButtonFormField<int>(
              initialValue: listId,
              decoration: const InputDecoration(labelText: '清单'),
              items: [for (final l in widget.lists) DropdownMenuItem(value: l.id, child: Text('${l.name}（${l.count} 篇）'))],
              onChanged: (v) => setState(() => listId = v ?? listId),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                SizedBox(width: 64, child: Text('状态', style: th.textTheme.labelLarge)),
                SegmentedButton<String>(
                  segments: const [ButtonSegment(value: '待读', label: Text('待读')), ButtonSegment(value: '在读', label: Text('在读'))],
                  selected: {status},
                  showSelectedIcon: false,
                  onSelectionChanged: (s) => setState(() => status = s.first),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                SizedBox(width: 64, child: Text('优先级', style: th.textTheme.labelLarge)),
                SegmentedButton<int>(
                  segments: [for (final e in planPriorities.entries) ButtonSegment(value: e.key, label: Text(e.value))],
                  selected: {priority},
                  showSelectedIcon: false,
                  onSelectionChanged: (s) => setState(() => priority = s.first),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                SizedBox(width: 64, child: Text('截止', style: th.textTheme.labelLarge)),
                OutlinedButton.icon(
                  onPressed: () async {
                    final d = await pickDueDate(context, due);
                    if (d != null) setState(() => due = d);
                  },
                  icon: const Icon(Icons.event, size: 18),
                  label: Text(due.isEmpty ? '不设' : due),
                ),
                if (due.isNotEmpty) IconButton(onPressed: () => setState(() => due = ''), icon: const Icon(Icons.close, size: 18), tooltip: '不设截止日期'),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(left: 64, top: 4),
              child: Wrap(
                spacing: 6,
                children: [
                  for (final e in quickDueDates().entries) ActionChip(label: Text(e.key), onPressed: () => setState(() => due = e.value), visualDensity: VisualDensity.compact),
                ],
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: note,
              minLines: 1,
              maxLines: 3,
              decoration: const InputDecoration(labelText: '备注（可空）', hintText: '为什么读、读的时候重点看什么'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          onPressed: () {
            final l = widget.lists.firstWhere((x) => x.id == listId);
            Navigator.pop(context, _AddOpts(listId, l.name, status, priority, due, note.text.trim()));
          },
          child: const Text('加入'),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------------ 发给 ReviewMe
class _SendOpts {
  _SendOpts(this.ids, this.period, this.goal);

  final List<int> ids;
  final String period, goal;
}

class _SendToReviewMeDialog extends StatefulWidget {
  const _SendToReviewMeDialog({required this.items, required this.goals, this.preselect});

  final List<PlanItem> items;
  final List<String> goals;
  final Set<int>? preselect;

  @override
  State<_SendToReviewMeDialog> createState() => _SendToReviewMeDialogState();
}

class _SendToReviewMeDialogState extends State<_SendToReviewMeDialog> {
  late final Set<int> chosen =
      widget.preselect ??
      {
        for (final it in widget.items)
          if (it.reviewmeSent.isEmpty && (it.status == '在读' || it.overdue || _dueWithinWeek(it))) it.id,
      };
  String period = 'week';
  String goal = '';

  static bool _dueWithinWeek(PlanItem it) {
    if (it.due.isEmpty) return false;
    final week = dateKey(DateTime.now().add(const Duration(days: 7)));
    return it.due.compareTo(week) <= 0;
  }

  @override
  Widget build(BuildContext context) {
    final th = Theme.of(context);
    final cs = th.colorScheme;
    return AlertDialog(
      title: const Text('发给 ReviewMe 成为待办'),
      content: SizedBox(
        width: 560,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('每篇成为 ReviewMe 计划里的一项待办，截止日期一起带过去。在 ReviewMe 收件箱确认后加入计划，读完在那边勾掉。', style: th.textTheme.bodySmall),
            const SizedBox(height: 10),
            Row(
              children: [
                SizedBox(width: 64, child: Text('放进', style: th.textTheme.labelLarge)),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'day', label: Text('今天')),
                    ButtonSegment(value: 'week', label: Text('本周')),
                    ButtonSegment(value: 'month', label: Text('本月')),
                  ],
                  selected: {period},
                  showSelectedIcon: false,
                  onSelectionChanged: (s) => setState(() => period = s.first),
                ),
              ],
            ),
            if (widget.goals.isNotEmpty) ...[
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: goal,
                isExpanded: true,
                decoration: const InputDecoration(labelText: '归到 ReviewMe 的目标（可空）'),
                items: [
                  const DropdownMenuItem(value: '', child: Text('不归到目标')),
                  for (final g in widget.goals) DropdownMenuItem(value: g, child: Text(g, overflow: TextOverflow.ellipsis)),
                ],
                onChanged: (v) => setState(() => goal = v ?? ''),
              ),
            ],
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 340),
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final it in widget.items)
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: chosen.contains(it.id),
                      onChanged: (v) => setState(() => v == true ? chosen.add(it.id) : chosen.remove(it.id)),
                      title: Text('${it.shortName}  ${it.title}', maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                        [
                          it.status,
                          '优先级${it.priorityName}',
                          if (it.due.isNotEmpty) '截止 ${it.due}${it.overdue ? '（已过期）' : ''}',
                          if (it.reviewmeSent.isNotEmpty) '${it.reviewmeSent.substring(0, 10)} 发过',
                        ].join(' · '),
                        style: TextStyle(color: it.overdue ? cs.error : null),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          onPressed: chosen.isEmpty ? null : () => Navigator.pop(context, _SendOpts([for (final it in widget.items) if (chosen.contains(it.id)) it.id], period, goal)),
          child: Text('发送 ${chosen.length} 项'),
        ),
      ],
    );
  }
}

Future<void> _sendToReviewMe(BuildContext context, AppState app, List<PlanItem> items, {Set<int>? preselect}) async {
  if (app.hub == null) {
    toast('联动没有开启，到设置里打开联动后才能发给 ReviewMe', error: true);
    return;
  }
  if (items.isEmpty) {
    toast('没有待读或在读的文献');
    return;
  }
  final plan = app.reviewmePlan;
  final r = await showDialog<_SendOpts>(
    context: context,
    builder: (_) => _SendToReviewMeDialog(items: items, goals: [for (final g in plan?.goals ?? <RmGoal>[]) g.title], preselect: preselect),
  );
  if (r == null) return;
  var n = 0;
  try {
    for (final it in items) {
      if (!r.ids.contains(it.id)) continue;
      app.sendPlanTask(it, period: r.period, goal: r.goal);
      n++;
    }
    toast(
      app.canSend('reviewme', 'task')
          ? '已发给 ReviewMe：$n 项，在 ReviewMe 收件箱确认后进入计划'
          : '已放进联动目录：$n 项。ReviewMe 还没登记接收待办，新版 ReviewMe 打开时会导入',
    );
  } catch (e) {
    toast('发送失败（已发 $n 项）：$e', error: true);
  }
}

// ------------------------------------------------------------------ 挑文献
class _PickPapersDialog extends StatefulWidget {
  const _PickPapersDialog({required this.exclude});

  final Set<String> exclude;

  @override
  State<_PickPapersDialog> createState() => _PickPapersDialogState();
}

class _PickPapersDialogState extends State<_PickPapersDialog> {
  final q = TextEditingController();
  final Set<String> chosen = {};
  bool unreadOnly = true;

  @override
  void dispose() {
    q.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.read<AppState>();
    final words = q.text.trim().toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final hits = [
      for (final x in app.papers)
        if (!widget.exclude.contains(x.uid) &&
            (!unreadOnly || x.readnum == null) &&
            words.every((w) => '${x.title} ${x.authors.join(' ')} ${x.journal} ${x.year ?? ''} ${x.label}'.toLowerCase().contains(w)))
          x,
    ];
    final shown = hits.take(300).toList();
    return AlertDialog(
      title: const Text('挑选要加入计划的文献'),
      content: SizedBox(
        width: 640,
        height: 520,
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: q,
                    autofocus: true,
                    decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: '标题、作者、期刊、年份、标签', isDense: true),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                const SizedBox(width: 8),
                FilterChip(label: const Text('只看未读'), selected: unreadOnly, onSelected: (v) => setState(() => unreadOnly = v)),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Text('${hits.length} 篇${hits.length > shown.length ? '（显示前 ${shown.length} 篇）' : ''}，已选 ${chosen.length} 篇', style: Theme.of(context).textTheme.bodySmall),
                const Spacer(),
                TextButton(onPressed: shown.isEmpty ? null : () => setState(() => chosen.addAll(shown.map((x) => x.uid))), child: const Text('全选显示的')),
                TextButton(onPressed: chosen.isEmpty ? null : () => setState(chosen.clear), child: const Text('清空')),
              ],
            ),
            Expanded(
              child: ListView.builder(
                itemCount: shown.length,
                itemBuilder: (_, i) {
                  final x = shown[i];
                  return CheckboxListTile(
                    dense: true,
                    value: chosen.contains(x.uid),
                    onChanged: (v) => setState(() => v == true ? chosen.add(x.uid) : chosen.remove(x.uid)),
                    title: Text(x.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                      [x.shortName, if (x.journal.isNotEmpty) x.journal, if (x.readnumRaw.isNotEmpty) 'ReadNum ${x.readnumRaw}'].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(onPressed: chosen.isEmpty ? null : () => Navigator.pop(context, chosen.toList()), child: Text('下一步（${chosen.length} 篇）')),
      ],
    );
  }
}

// ------------------------------------------------------------------ 页面
/// 阅读计划：左边是清单和 ReviewMe 本周重点，右边是看板（待读、在读、已读、搁置），拖动卡片改状态和顺序。
class PlanPage extends StatefulWidget {
  const PlanPage({super.key});

  @override
  State<PlanPage> createState() => _PlanPageState();
}

class _PlanPageState extends State<PlanPage> {
  int? listId;
  final filter = TextEditingController();

  @override
  void dispose() {
    filter.dispose();
    super.dispose();
  }

  void _changed(AppState app) {
    app.planChanged();
    setState(() {});
  }

  Future<void> _newList(AppState app) async {
    final name = await askText(context, '新建清单', hint: '比如：开题要读、组会前读、综述第二章');
    if (name == null || name.trim().isEmpty) return;
    try {
      listId = createPlanList(app.db, name);
      _changed(app);
    } catch (e) {
      toast('$e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final th = Theme.of(context);
    final lists = planLists(app.db);
    if (!lists.any((l) => l.id == listId)) listId = lists.first.id;
    final cur = lists.firstWhere((l) => l.id == listId);
    final all = planItems(app.db, listId: listId);
    final words = filter.text.trim().toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final items = [
      for (final it in all)
        if (words.every((w) => '${it.title} ${it.firstAuthor} ${it.journal} ${it.year ?? ''} ${it.note}'.toLowerCase().contains(w))) it,
    ];
    final overdue = all.where((it) => it.overdue).length;
    final open = [for (final it in all) if (it.open) it];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: 280,
          child: ListView(
            padding: const EdgeInsets.only(bottom: 16),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 8, 4),
                child: Row(
                  children: [
                    Expanded(child: Text('阅读计划', style: th.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600))),
                    TextButton.icon(onPressed: () => _newList(app), icon: const Icon(Icons.add, size: 18), label: const Text('新建清单')),
                  ],
                ),
              ),
              for (final l in lists) _listTile(app, l, lists.length),
              const Divider(height: 24),
              _ReviewMePanel(plan: app.reviewmePlan, hubOn: app.hub != null),
            ],
          ),
        ),
        const VerticalDivider(width: 1),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(child: Text(cur.name, style: th.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600))),
                        SizedBox(
                          width: 240,
                          child: TextField(
                            controller: filter,
                            decoration: const InputDecoration(prefixIcon: Icon(Icons.filter_list, size: 18), hintText: '筛选卡片', isDense: true),
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(text: '待读 ${cur.todo} · 在读 ${cur.doing} · 已读 ${cur.done}'),
                          if (overdue > 0)
                            TextSpan(
                              text: ' · $overdue 篇过了截止日期',
                              style: TextStyle(color: th.colorScheme.error, fontWeight: FontWeight.w600),
                            ),
                          const TextSpan(text: '。拖动卡片改状态和顺序；EndNote 里给了 ReadNum 的文献，同步后自动移到已读。'),
                        ],
                      ),
                      style: th.textTheme.bodySmall?.copyWith(color: th.colorScheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        FilledButton.icon(
                          onPressed: () async {
                            final have = {for (final it in all) it.uid};
                            final uids = await showDialog<List<String>>(context: context, builder: (_) => _PickPapersDialog(exclude: have));
                            if (uids != null && uids.isNotEmpty && context.mounted) await addToPlanDialog(context, uids, listId: listId);
                          },
                          icon: const Icon(Icons.playlist_add, size: 18),
                          label: const Text('加入文献'),
                        ),
                        OutlinedButton.icon(
                          onPressed: app.basket.isEmpty ? null : () => addToPlanDialog(context, List.of(app.basket), listId: listId),
                          icon: const Icon(Icons.table_chart_outlined, size: 18),
                          label: Text(app.basket.isEmpty ? '对比篮是空的' : '加入对比篮里的 ${app.basket.length} 篇'),
                        ),
                        OutlinedButton.icon(
                          onPressed: app.hub == null || open.isEmpty ? null : () => _sendToReviewMe(context, app, open),
                          icon: const Icon(Icons.event_available_outlined, size: 18),
                          label: const Text('发给 ReviewMe 成为待办'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: all.isEmpty
                    ? EmptyHint(
                        icon: Icons.view_kanban_outlined,
                        title: '这个清单还是空的',
                        body: '点“加入文献”挑要读的文献，或者在文献详情里点“加入阅读计划”。',
                      )
                    : _Board(
                        items: items,
                        lists: lists,
                        onMove: (id, status, beforeId) {
                          try {
                            movePlanItem(app.db, id, status, beforeId: beforeId);
                            _changed(app);
                          } catch (e) {
                            toast('$e', error: true);
                          }
                        },
                        onChanged: () => _changed(app),
                        onSend: (it) => _sendToReviewMe(context, app, [it], preselect: {it.id}),
                      ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _listTile(AppState app, PlanList l, int nLists) => ListTile(
    dense: true,
    selected: l.id == listId,
    leading: const Icon(Icons.checklist, size: 20),
    title: Text(l.name, maxLines: 1, overflow: TextOverflow.ellipsis),
    subtitle: Text('待读 ${l.todo} · 在读 ${l.doing} · 已读 ${l.done}'),
    onTap: () => setState(() => listId = l.id),
    trailing: MenuAnchor(
      builder: (context, ctl, _) => IconButton(
        onPressed: () => ctl.isOpen ? ctl.close() : ctl.open(),
        icon: const Icon(Icons.more_vert, size: 18),
        tooltip: '清单操作',
      ),
      menuChildren: [
        MenuItemButton(
          leadingIcon: const Icon(Icons.edit_outlined),
          onPressed: () async {
            final name = await askText(context, '重命名清单', initial: l.name);
            if (name == null) return;
            try {
              renamePlanList(app.db, l.id, name);
              _changed(app);
            } catch (e) {
              toast('$e', error: true);
            }
          },
          child: const Text('重命名'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.delete_outline),
          onPressed: () async {
            final body = nLists == 1 ? '清空后会留下一个空的“$defaultPlanList”。' : '清单里的 ${l.count} 项一起删除，文献本身不受影响。';
            if (await confirm(context, '删除清单“${l.name}”', body, ok: '删除', danger: true)) {
              deletePlanList(app.db, l.id);
              _changed(app);
            }
          },
          child: const Text('删除'),
        ),
      ],
    ),
  );
}

class _Board extends StatelessWidget {
  const _Board({required this.items, required this.lists, required this.onMove, required this.onChanged, required this.onSend});

  final List<PlanItem> items;
  final List<PlanList> lists;
  final void Function(int id, String status, int? beforeId) onMove;
  final VoidCallback onChanged;
  final void Function(PlanItem) onSend;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final colWidth = ((box.maxWidth - 16) / planStatuses.length).clamp(220.0, 420.0);
      final board = Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final s in planStatuses)
            SizedBox(
              width: colWidth,
              child: _Column(
                status: s,
                items: [for (final it in items) if (it.status == s) it],
                width: colWidth,
                lists: lists,
                onMove: onMove,
                onChanged: onChanged,
                onSend: onSend,
              ),
            ),
        ],
      );
      final needed = colWidth * planStatuses.length + 16;
      return Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
        child: needed > box.maxWidth
            ? SingleChildScrollView(scrollDirection: Axis.horizontal, child: SizedBox(width: needed - 16, child: board))
            : board,
      );
    },
  );
}

class _Column extends StatelessWidget {
  const _Column({
    required this.status,
    required this.items,
    required this.width,
    required this.lists,
    required this.onMove,
    required this.onChanged,
    required this.onSend,
  });

  final String status;
  final List<PlanItem> items;
  final double width;
  final List<PlanList> lists;
  final void Function(int id, String status, int? beforeId) onMove;
  final VoidCallback onChanged;
  final void Function(PlanItem) onSend;

  static const icons = {'待读': Icons.bookmark_border, '在读': Icons.auto_stories_outlined, '已读': Icons.task_alt, '搁置': Icons.pause_circle_outline};

  @override
  Widget build(BuildContext context) {
    final th = Theme.of(context);
    final cs = th.colorScheme;
    return DragTarget<int>(
      onWillAcceptWithDetails: (_) => true,
      onAcceptWithDetails: (d) => onMove(d.data, status, null),
      builder: (context, cand, _) => Container(
        margin: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          color: cand.isNotEmpty ? cs.primaryContainer.withValues(alpha: 0.35) : cs.surfaceContainerLow,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
              child: Row(
                children: [
                  Icon(icons[status], size: 18, color: cs.onSurfaceVariant),
                  const SizedBox(width: 6),
                  Text(status, style: th.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
                  const SizedBox(width: 6),
                  Text('${items.length}', style: th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
                children: [
                  for (final it in items)
                    _DropBefore(
                      item: it,
                      onDrop: (id) => onMove(id, status, it.id),
                      child: Draggable<int>(
                        data: it.id,
                        feedback: Material(
                          elevation: 6,
                          borderRadius: BorderRadius.circular(8),
                          child: SizedBox(width: width - 24, child: _Card(item: it, lists: lists, onChanged: onChanged, onSend: onSend, ghost: true)),
                        ),
                        childWhenDragging: Opacity(opacity: 0.35, child: _Card(item: it, lists: lists, onChanged: onChanged, onSend: onSend)),
                        child: _Card(item: it, lists: lists, onChanged: onChanged, onSend: onSend),
                      ),
                    ),
                  if (items.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 24),
                      child: Text('拖到这里', textAlign: TextAlign.center, style: th.textTheme.bodySmall?.copyWith(color: cs.outline)),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 卡片上方的落点：拖到某张卡片上，就放在它前面。
class _DropBefore extends StatelessWidget {
  const _DropBefore({required this.item, required this.onDrop, required this.child});

  final PlanItem item;
  final void Function(int id) onDrop;
  final Widget child;

  @override
  Widget build(BuildContext context) => DragTarget<int>(
    onWillAcceptWithDetails: (d) => d.data != item.id,
    onAcceptWithDetails: (d) => onDrop(d.data),
    builder: (context, cand, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          height: cand.isNotEmpty ? 4 : 0,
          margin: EdgeInsets.only(bottom: cand.isNotEmpty ? 4 : 0),
          decoration: BoxDecoration(color: Theme.of(context).colorScheme.primary, borderRadius: BorderRadius.circular(2)),
        ),
        child,
      ],
    ),
  );
}

class _Card extends StatelessWidget {
  const _Card({required this.item, required this.lists, required this.onChanged, required this.onSend, this.ghost = false});

  final PlanItem item;
  final List<PlanList> lists;
  final VoidCallback onChanged;
  final void Function(PlanItem) onSend;
  final bool ghost;

  void _update(BuildContext context, {String? status, int? priority, String? due, String? note, int? listId}) {
    try {
      updatePlanItem(context.read<AppState>().db, item.id, status: status, priority: priority, due: due, note: note, listId: listId);
      onChanged();
    } catch (e) {
      toast('$e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.read<AppState>();
    final th = Theme.of(context);
    final cs = th.colorScheme;
    final it = item;
    final prColor = switch (it.priority) {
      1 => cs.error,
      3 => cs.outline,
      _ => cs.secondary,
    };
    final dueColor = it.overdue
        ? cs.error
        : it.dueToday
        ? cs.tertiary
        : cs.secondary;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      color: cs.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: it.overdue ? cs.error.withValues(alpha: 0.6) : cs.outlineVariant),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: ghost ? null : () => app.openPaper(it.uid),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      [it.shortName, if (it.readnum.isNotEmpty) '#${it.readnum}'].join('  '),
                      style: th.textTheme.labelMedium?.copyWith(color: cs.onSurfaceVariant),
                    ),
                    const SizedBox(height: 2),
                    Text(it.title, maxLines: 3, overflow: TextOverflow.ellipsis, style: th.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500)),
                    if (it.journal.isNotEmpty)
                      Text(it.journal, maxLines: 1, overflow: TextOverflow.ellipsis, style: th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      children: [
                        Pill('优先级${it.priorityName}', color: prColor),
                        if (it.due.isNotEmpty)
                          Pill(
                            it.overdue
                                ? '过期 ${it.due.substring(5)}'
                                : it.dueToday
                                ? '今天截止'
                                : '截止 ${it.due.substring(5)}',
                            color: dueColor,
                            icon: Icons.event,
                          ),
                        if (!it.hasPdf) Pill('没有 PDF', color: cs.outline),
                        if (it.hasMd) Pill('有要点', color: cs.secondary, icon: Icons.notes),
                        if (it.reviewmeSent.isNotEmpty) Pill('已发 ReviewMe', color: cs.tertiary, icon: Icons.event_available, tooltip: '${it.reviewmeSent.substring(0, 10)} 发给 ReviewMe'),
                      ],
                    ),
                    if (it.note.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(it.note, maxLines: 3, overflow: TextOverflow.ellipsis, style: th.textTheme.bodySmall),
                    ],
                  ],
                ),
              ),
              if (!ghost) _menu(context, app),
            ],
          ),
        ),
      ),
    );
  }

  Widget _menu(BuildContext context, AppState app) {
    final it = item;
    final others = [for (final l in lists) if (l.id != it.listId) l];
    return MenuAnchor(
      builder: (context, ctl, _) => IconButton(
        visualDensity: VisualDensity.compact,
        onPressed: () => ctl.isOpen ? ctl.close() : ctl.open(),
        icon: const Icon(Icons.more_vert, size: 18),
        tooltip: '更多',
      ),
      menuChildren: [
        SubmenuButton(
          leadingIcon: const Icon(Icons.swap_horiz),
          menuChildren: [
            for (final s in planStatuses)
              if (s != it.status) MenuItemButton(onPressed: () => _update(context, status: s), child: Text(s)),
          ],
          child: const Text('改状态'),
        ),
        SubmenuButton(
          leadingIcon: const Icon(Icons.flag_outlined),
          menuChildren: [
            for (final e in planPriorities.entries)
              MenuItemButton(
                onPressed: e.key == it.priority ? null : () => _update(context, priority: e.key),
                child: Text('优先级${e.value}'),
              ),
          ],
          child: const Text('优先级'),
        ),
        SubmenuButton(
          leadingIcon: const Icon(Icons.event),
          menuChildren: [
            for (final e in quickDueDates().entries) MenuItemButton(onPressed: () => _update(context, due: e.value), child: Text('${e.key}（${e.value}）')),
            MenuItemButton(
              onPressed: () async {
                final d = await pickDueDate(context, it.due);
                if (d != null && context.mounted) _update(context, due: d);
              },
              child: const Text('选日期…'),
            ),
            if (it.due.isNotEmpty) MenuItemButton(onPressed: () => _update(context, due: ''), child: const Text('不设截止日期')),
          ],
          child: const Text('截止日期'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.edit_note),
          onPressed: () async {
            final n = await askText(context, '备注', initial: it.note, hint: '为什么读、读的时候重点看什么', maxLines: 4);
            if (n != null && context.mounted) _update(context, note: n.trim());
          },
          child: Text(it.note.isEmpty ? '写备注' : '改备注'),
        ),
        if (others.isNotEmpty)
          SubmenuButton(
            leadingIcon: const Icon(Icons.drive_file_move_outline),
            menuChildren: [for (final l in others) MenuItemButton(onPressed: () => _update(context, listId: l.id), child: Text(l.name))],
            child: const Text('移到别的清单'),
          ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.event_available_outlined),
          onPressed: app.hub == null || !it.open ? null : () => onSend(it),
          child: Text(it.reviewmeSent.isEmpty ? '发给 ReviewMe 成为待办' : '再发一次给 ReviewMe'),
        ),
        MenuItemButton(leadingIcon: const Icon(Icons.open_in_new), onPressed: () => app.openPaper(it.uid), child: const Text('打开文献')),
        MenuItemButton(
          leadingIcon: const Icon(Icons.remove_circle_outline),
          onPressed: () {
            removePlanItem(app.db, it.id);
            onChanged();
          },
          child: const Text('从清单移除'),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------------ ReviewMe 本周重点
class _ReviewMePanel extends StatelessWidget {
  const _ReviewMePanel({required this.plan, required this.hubOn});

  final ReviewMePlan? plan;
  final bool hubOn;

  @override
  Widget build(BuildContext context) {
    final th = Theme.of(context);
    final cs = th.colorScheme;
    final small = th.textTheme.bodySmall;
    final p = plan;
    final today = dateKey(DateTime.now());
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text('ReviewMe 本周', style: th.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600))),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: '在 ReviewMe 打开本周计划',
                onPressed: () => openUrl(linkTo('reviewme', 'plan', {'period': 'week', 'date': today})),
                icon: const Icon(Icons.open_in_new, size: 18),
              ),
            ],
          ),
          if (p == null)
            Text(hubOn ? 'ReviewMe 打开后会把本周计划和目标写到联动目录，这里就能看到。' : '联动没有开启，到设置里打开后这里显示 ReviewMe 的本周计划。', style: small)
          else ...[
            Text('${p.start.isEmpty ? '' : '${p.start.substring(5)} 至 ${p.end.length >= 10 ? p.end.substring(5) : p.end}，'}完成 ${p.done}/${p.total}', style: small),
            const SizedBox(height: 4),
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(value: p.total == 0 ? 0 : p.done / p.total, minHeight: 4),
            ),
            const SizedBox(height: 8),
            for (final t in p.week.take(10))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: InkWell(
                  onTap: t.link.isEmpty ? null : () => openUrl(t.link),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(t.done ? Icons.check_box : Icons.check_box_outline_blank, size: 16, color: t.done ? cs.primary : cs.outline),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          t.title + (t.today && !t.done ? '（今天）' : ''),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: small?.copyWith(
                            decoration: t.done ? TextDecoration.lineThrough : null,
                            color: t.done ? cs.outline : null,
                            fontWeight: t.today && !t.done ? FontWeight.w600 : null,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (p.week.length > 10) Text('还有 ${p.week.length - 10} 项', style: small?.copyWith(color: cs.outline)),
            if (p.goals.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text('目标', style: th.textTheme.labelLarge),
              const SizedBox(height: 4),
              for (final g in p.goals.take(6))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: InkWell(
                    onTap: g.link.isEmpty ? null : () => openUrl(g.link),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${ReviewMePlan.horizonNames[g.horizon] ?? g.horizon}${g.horizon.isEmpty ? '' : ' · '}${g.title}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: small,
                        ),
                        if (g.progress != null) ...[
                          const SizedBox(height: 2),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(2),
                            child: LinearProgressIndicator(value: g.progress!.clamp(0, 1).toDouble(), minHeight: 3, color: cs.tertiary),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
            ],
            if (p.habits.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text('习惯', style: th.textTheme.labelLarge),
              const SizedBox(height: 4),
              for (final h in p.habits.take(6))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Icon(h.today ? Icons.check_circle : Icons.radio_button_unchecked, size: 16, color: h.today ? cs.primary : cs.outline),
                      const SizedBox(width: 6),
                      Expanded(child: Text(h.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: small)),
                      Text(
                        '${h.weekTarget > 0 ? '${h.weekCount}/${h.weekTarget}' : '${h.weekCount}'}${h.streak > 1 ? ' · 连续 ${h.streak} 天' : ''}',
                        style: small?.copyWith(color: cs.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
            ],
            if (p.updated.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('ReviewMe 更新于 ${p.updated.replaceFirst('T', ' ').substring(0, p.updated.length >= 16 ? 16 : p.updated.length)}', style: small?.copyWith(color: cs.outline)),
            ],
          ],
        ],
      ),
    );
  }
}
