import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/compare/export.dart';
import '../../core/compare/model.dart';
import '../../core/compare/store.dart';
import '../../core/db.dart';
import '../../core/util.dart';
import '../common.dart';
import 'controller.dart';

/// 文件名里不能有的字符换掉。
String safeFileName(String s) => s.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_').replaceAll(RegExp(r'_+'), '_');

Future<void> saveBytes(String fileName, List<int> bytes, String what) async {
  try {
    final uri = await FilePicker.saveFile(fileName: fileName, bytes: Uint8List.fromList(bytes), dialogTitle: '保存$what');
    if (uri != null) toast('已保存：${uri.scheme == 'file' ? uri.toFilePath() : uri}');
  } catch (e) {
    toast('保存失败：$e', error: true);
  }
}

Future<void> exportExcel(CompareController ctl) => saveBytes(
  '${safeFileName(ctl.c.name)}.xlsx',
  comparisonXlsx(ctl.c, ctl.papers, terms: ctl.terms, numbers: ctl.numbers),
  ' Excel',
);

Future<void> exportMarkdown(CompareController ctl) =>
    saveBytes('${safeFileName(ctl.c.name)}.md', utf8.encode(comparisonMarkdown(ctl.c, ctl.papers, transpose: ctl.transposed)), ' Markdown');

// ------------------------------------------------------------------ 添加文献
Future<void> addPapersDialog(BuildContext context, CompareController ctl) async {
  final app = context.read<AppState>();
  final picked = await showDialog<List<String>>(context: context, builder: (_) => _PickPapers(app: app, exclude: ctl.c.uids.toSet()));
  if (picked != null && picked.isNotEmpty) ctl.addPapers(picked);
}

class _PickPapers extends StatefulWidget {
  const _PickPapers({required this.app, required this.exclude});

  final AppState app;
  final Set<String> exclude;

  @override
  State<_PickPapers> createState() => _PickPapersState();
}

class _PickPapersState extends State<_PickPapers> {
  final filter = TextEditingController();
  late final Set<String> chosen = {for (final u in widget.app.basket) if (!widget.exclude.contains(u)) u};

  @override
  Widget build(BuildContext context) {
    final q = normalize(filter.text.trim());
    final list = [
      for (final p in widget.app.papers)
        if (!widget.exclude.contains(p.uid) && (q.isEmpty || normalize('${p.title} ${p.authors.join(' ')} ${p.journal} ${p.year ?? ''} ${p.readnumRaw}').contains(q))) p,
    ];
    list.sort((a, b) => (chosen.contains(b.uid) ? 1 : 0) - (chosen.contains(a.uid) ? 1 : 0));
    return AlertDialog(
      title: const Text('添加文献'),
      content: SizedBox(
        width: 640,
        height: 520,
        child: Column(
          children: [
            TextField(
              controller: filter,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(prefixIcon: Icon(Icons.filter_list), hintText: '按标题、作者、期刊、年份、ReadNum 筛选'),
            ),
            const SizedBox(height: 6),
            Expanded(
              child: ListView.builder(
                itemCount: list.length,
                itemBuilder: (_, i) {
                  final p = list[i];
                  return CheckboxListTile(
                    dense: true,
                    value: chosen.contains(p.uid),
                    onChanged: (v) => setState(() => v == true ? chosen.add(p.uid) : chosen.remove(p.uid)),
                    title: Text(p.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                    subtitle: Text('${p.shortName} · ${p.journal}${widget.app.inBasket(p.uid) ? ' · 在对比篮里' : ''}', maxLines: 1, overflow: TextOverflow.ellipsis),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(onPressed: chosen.isEmpty ? null : () => Navigator.pop(context, chosen.toList()), child: Text('添加 ${chosen.length} 篇')),
      ],
    );
  }
}

// ------------------------------------------------------------------ 添加栏目
Future<void> addDimDialog(BuildContext context, CompareController ctl) async {
  final have = {for (final d in ctl.c.dims) d.key};
  final chosen = <String>{};
  final name = TextEditingController(), hint = TextEditingController();
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, setState) => AlertDialog(
        title: const Text('添加栏目'),
        content: SizedBox(
          width: 620,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SectionTitle('常用栏目', padding: EdgeInsets.only(bottom: 6)),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final d in presetDims)
                      if (!have.contains(d.key))
                        Tooltip(
                          message: d.hint,
                          child: FilterChip(
                            label: Text(d.name),
                            selected: chosen.contains(d.key),
                            onSelected: (v) => setState(() => v ? chosen.add(d.key) : chosen.remove(d.key)),
                          ),
                        ),
                  ],
                ),
                const SectionTitle('自定义栏目'),
                Text('写一个想比较的方面，离线时按栏目名和说明在每篇文献里找最相关的一句，也可以再用大模型补全。', style: Theme.of(c).textTheme.bodySmall),
                const SizedBox(height: 8),
                TextField(controller: name, decoration: const InputDecoration(labelText: '栏目名，例如：偏差订正方法')),
                const SizedBox(height: 8),
                TextField(controller: hint, decoration: const InputDecoration(labelText: '说明（可不填），例如：用了什么方法订正降水产品的系统偏差')),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('添加')),
        ],
      ),
    ),
  );
  if (ok != true) return;
  for (final d in presetDims) {
    if (chosen.contains(d.key)) ctl.svc.addDim(ctl.c, d.copy());
  }
  final n = name.text.trim();
  if (n.isNotEmpty) ctl.svc.addDim(ctl.c, Dimension(key: customKey(n), name: n, hint: hint.text.trim(), kind: DimKind.custom));
  ctl.changed();
}

Future<void> renameDimDialog(BuildContext context, CompareController ctl, Dimension d) async {
  final name = TextEditingController(text: d.name), hint = TextEditingController(text: d.hint);
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('栏目名和说明'),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: name, decoration: const InputDecoration(labelText: '栏目名')),
            const SizedBox(height: 8),
            TextField(controller: hint, decoration: const InputDecoration(labelText: '说明（大模型补全时会看到）')),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('保存')),
      ],
    ),
  );
  if (ok == true) ctl.renameDim(d.key, name.text, hint.text);
}

// ------------------------------------------------------------------ 大模型补全
Future<void> llmFillDialog(BuildContext context, CompareController ctl, {Set<String>? only}) async {
  final app = context.read<AppState>();
  if (!app.llm.configured) {
    final go = await confirm(context, '还没有设置大模型', '在“设置 › 大模型”里启用一家服务商并填 API Key；也可以粘贴 ResearchNote 的连接码直接导入。', ok: '去设置');
    if (go) app.go(NavPage.settings);
    return;
  }
  final usable = [for (final d in ctl.c.dims) if (d.kind != DimKind.discussion && d.kind != DimKind.field) d];
  if (usable.isEmpty) {
    toast('这些栏目都直接取自 EndNote 或 ResearchNote，不需要大模型补全');
    return;
  }
  final chosen = <String>{...?only};
  if (chosen.isEmpty) chosen.addAll(usable.map((d) => d.key));
  final first = app.settings.enabledProviders.first;
  if (!context.mounted) return;
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, setState) {
        final dims = [for (final d in usable) if (chosen.contains(d.key)) d];
        final pv = ctl.svc.fillPreview(ctl.c, dims, maxChars: app.settings.maxCharsPerPaper);
        final th = Theme.of(c);
        return AlertDialog(
          title: const Text('用大模型补全对比表'),
          content: SizedBox(
            width: 600,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('逐篇把文献的要点、摘要、Notes（没有要点时用 PDF 正文）发给大模型，填写下面勾选的栏目。'
                      '每格都要求给出原文摘录，摘录会逐条和原文核对；手动改过的格子不会被覆盖。', style: th.textTheme.bodyMedium),
                  const SectionTitle('要填的栏目'),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final d in usable)
                        FilterChip(label: Text(d.name), selected: chosen.contains(d.key), onSelected: (v) => setState(() => v ? chosen.add(d.key) : chosen.remove(d.key))),
                    ],
                  ),
                  const SectionTitle('发送内容'),
                  Text('${pv.papers} 篇，每篇调用一次，合计约 ${pv.chars} 字（约 ${pv.tokens} tokens）。', style: th.textTheme.bodyMedium),
                  Text('先用 ${first.effectiveLabel}（${first.effectiveModel}），失败时自动换下一家。', style: th.textTheme.bodySmall),
                  for (final w in pv.warnings) Padding(padding: const EdgeInsets.only(top: 4), child: Text('· $w', style: th.textTheme.bodySmall?.copyWith(color: th.colorScheme.error))),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
            FilledButton(onPressed: chosen.isEmpty || pv.papers == 0 ? null : () => Navigator.pop(c, true), child: const Text('开始补全')),
          ],
        );
      },
    ),
  );
  if (ok != true || !context.mounted) return;
  final dims = [for (final d in usable) if (chosen.contains(d.key)) d];
  final n = await runWithProgress<int>(
    context,
    '大模型补全',
    (report, stopped) => ctl.svc.llmFill(
      ctl.c,
      dims,
      app.llmRunner,
      maxChars: app.settings.maxCharsPerPaper,
      shouldStop: stopped,
      progress: (d, t, title) => report(d >= t ? '整理结果…' : '第 ${d + 1}/$t 篇：$title', t == 0 ? null : d / t),
    ),
    cancellable: true,
  );
  ctl.changed();
  if (n != null) {
    final bad = ctl.unverified;
    toast('补全了 $n 篇${bad > 0 ? '；有 $bad 格的摘录没在原文里核对到，已用橙色标出' : ''}');
  }
}

// ------------------------------------------------------------------ 历史
Future<void> historyDialog(BuildContext context, CompareController ctl) async {
  final list = historyOf(ctl.app.db, comparisonId: ctl.c.id);
  await showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('修改记录'),
      content: SizedBox(
        width: 520,
        height: 420,
        child: list.isEmpty
            ? const Center(child: Text('还没有快照。大模型补全、删除栏目、重新提取之前都会自动存一份。'))
            : ListView(
                children: [
                  for (final h in list)
                    ListTile(
                      leading: const Icon(Icons.history),
                      title: Text(h.what),
                      subtitle: Text(shortDate(h.at)),
                      trailing: TextButton(
                        onPressed: () {
                          snapshotComparison(ctl.app.db, ctl.c.id!, '恢复快照之前');
                          restoreSnapshot(ctl.app.db, h.id);
                          ctl.reload();
                          Navigator.pop(c);
                          toast('已恢复到“${h.what}”时的样子');
                        },
                        child: const Text('恢复到这时'),
                      ),
                    ),
                ],
              ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('关闭'))],
    ),
  );
}

/// 新建对比用到的文献组名单。
List<(int, String, List<String>)> paperSetsOf(AppState app) => listPaperSets(app.db);

String papersLabel(List<Paper> papers) => papers.map((p) => p.shortName).take(4).join('、') + (papers.length > 4 ? ' 等 ${papers.length} 篇' : '');
