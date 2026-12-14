import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/db.dart';
import '../core/wordlist/lists.dart';
import '../core/wordlist/select.dart';
import 'common.dart';
import 'compare/dialogs.dart' show saveBytes, safeFileName;

/// 生成生词表：选难度和类型，挑完保存，然后打开生词页。返回 list_id。
Future<String?> generateWordList(BuildContext context, WordListScope scope) async {
  final app = context.read<AppState>();
  final opts = await showDialog<(int, bool, bool, bool)>(context: context, builder: (_) => _WordListOptions(scope: scope));
  if (opts == null || !context.mounted) return null;
  final (level, terms, words, skipKnown) = opts;
  final w = await runWithProgress<WordList>(context, '挑生词', (report, stopped) async {
    report('正在读词典…', null);
    final res = await app.wordResources();
    final known = skipKnown ? app.hydroWords.known : <String>{};
    return buildWordList(
      app.db,
      res,
      scope,
      level: level,
      terms: terms,
      words: words,
      known: known,
      progress: (d, t, title) => report('第 ${d + 1} / $t 篇：$title', t == 0 ? null : d / t),
      stopped: stopped,
    );
  }, cancellable: true);
  if (w == null) return null;
  if (w.items.isEmpty) {
    toast('没有挑出生词：这几篇可能没有 PDF 正文，或者生词都已经认识了', error: true);
    return null;
  }
  saveWordList(app.db, w);
  app.openWordList(w.listId);
  return w.listId;
}

class _WordListOptions extends StatefulWidget {
  const _WordListOptions({required this.scope});

  final WordListScope scope;

  @override
  State<_WordListOptions> createState() => _WordListOptionsState();
}

class _WordListOptionsState extends State<_WordListOptions> {
  int level = 2;
  bool terms = true, words = true, skipKnown = true;

  @override
  Widget build(BuildContext context) {
    final app = context.read<AppState>();
    final th = Theme.of(context);
    final known = app.hydroWords.known.length;
    return AlertDialog(
      title: Text('生成生词表：${widget.scope.kindName}${widget.scope.uids.length > 1 ? '（${widget.scope.uids.length} 篇）' : ''}'),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('从 PDF 正文里挑出水文气象术语和难词，配中文释义、美式音标和原句。没有 PDF 正文的用摘要和 md 要点。', style: th.textTheme.bodySmall),
            const SizedBox(height: 12),
            Text('难度', style: th.textTheme.labelLarge),
            RadioGroup<int>(
              groupValue: level,
              onChanged: (v) => setState(() => level = v ?? level),
              child: Column(
                children: [for (final e in levelNames.entries) RadioListTile<int>(dense: true, contentPadding: EdgeInsets.zero, value: e.key, title: Text(e.value))],
              ),
            ),
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: terms,
              onChanged: (v) => setState(() => terms = v == true),
              title: const Text('专业术语（术语表里的词，含多词术语）'),
            ),
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: words,
              onChanged: (v) => setState(() => words = v == true),
              title: const Text('难词（按词频和考试词表判断）'),
            ),
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: skipKnown,
              onChanged: known == 0 ? null : (v) => setState(() => skipKnown = v == true),
              title: Text(known == 0 ? '跳过 HydroSpeak 里标为认识的词（还没读到 HydroSpeak 的词汇状态）' : '跳过 HydroSpeak 里标为认识的 $known 个词'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(onPressed: terms || words ? () => Navigator.pop(context, (level, terms, words, skipKnown && known > 0)) : null, child: const Text('开始挑词')),
      ],
    );
  }
}

/// 生词页：左边是生成过的生词表，右边是词条，可以勾掉不要的词再发给 HydroSpeak。
class WordsPage extends StatefulWidget {
  const WordsPage({super.key});

  @override
  State<WordsPage> createState() => _WordsPageState();
}

class _WordsPageState extends State<WordsPage> {
  String? current;
  WordList? list;
  final Set<String> excluded = {};
  String kind = 'all';
  final filter = TextEditingController();

  @override
  void dispose() {
    filter.dispose();
    super.dispose();
  }

  void _open(AppState app, String? id) {
    current = id;
    list = id == null ? null : loadWordList(app.db, id);
    excluded.clear();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final want = app.openWordListId;
    if (want != null) {
      _open(app, want);
      app.openWordListId = null;
    }
    final lists = listWordLists(app.db);
    if (current == null && lists.isNotEmpty) _open(app, lists.first.$1);
    if (current != null && !lists.any((x) => x.$1 == current)) _open(app, lists.isEmpty ? null : lists.first.$1);
    final th = Theme.of(context);
    final cs = th.colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: 300,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                child: Text('生词表', style: th.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text('在文献详情、对比里点“生词表”，或者用对比篮里的文献生成。发给 HydroSpeak 后电脑和手机都能学。', style: th.textTheme.bodySmall),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: FilledButton.tonalIcon(
                  onPressed: app.basket.isEmpty ? null : () => generateWordList(context, WordListScope.pick(List.of(app.basket), name: '对比篮里的 ${app.basket.length} 篇文献')),
                  icon: const Icon(Icons.playlist_add, size: 18),
                  label: Text(app.basket.isEmpty ? '对比篮是空的' : '用对比篮里的 ${app.basket.length} 篇生成'),
                ),
              ),
              const SizedBox(height: 8),
              const Divider(height: 1),
              Expanded(
                child: lists.isEmpty
                    ? const EmptyHint(icon: Icons.translate, title: '还没有生成过生词表')
                    : ListView(
                        children: [
                          for (final (id, name, scope, n, updated, sent) in lists)
                            ListTile(
                              selected: id == current,
                              title: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
                              subtitle: Text('${scope.kindName} · $n 个词 · ${updated.length >= 10 ? updated.substring(0, 10) : updated}${sent.isEmpty ? '' : ' · 已发'}'),
                              onTap: () => setState(() => _open(app, id)),
                            ),
                        ],
                      ),
              ),
            ],
          ),
        ),
        const VerticalDivider(width: 1),
        Expanded(child: list == null ? const EmptyHint(icon: Icons.menu_book_outlined, title: '选一张生词表') : _detail(app, list!, th, cs)),
      ],
    );
  }

  Widget _detail(AppState app, WordList w, ThemeData th, ColorScheme cs) {
    final learning = app.hydroWords.learning;
    final q = filter.text.trim().toLowerCase();
    final items = [
      for (final i in w.items)
        if ((kind == 'all' || i.kind == kind) && (q.isEmpty || '${i.text} ${i.zh}'.toLowerCase().contains(q))) i,
    ];
    final chosen = [for (final i in w.items) if (!excluded.contains(i.key)) i];
    final hubOk = app.hub != null;
    final accepts = app.canSend('hydrospeak', 'vocab');
    final sources = asMapSafe(w.stats['sources']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(w.name, style: th.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text(
                '${w.scope.kindName} · ${w.refs.length} 篇文献 · 术语 ${w.terms} 个、难词 ${w.words} 个 · 难度 ${w.level} · 词表 id ${w.listId}'
                '${sources.isEmpty ? '' : ' · 正文来源：${sources.entries.map((e) => '${const {'pdf': 'PDF', 'md': '摘要和 md', 'title': '只有标题'}[e.key] ?? e.key} ${e.value} 篇').join('，')}'}'
                '${w.sent.isEmpty ? '' : ' · ${w.sent.replaceFirst('T', ' ').substring(0, 16)} 发给了 HydroSpeak'}',
                style: th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: !hubOk || chosen.isEmpty
                        ? null
                        : () {
                            try {
                              final files = app.sendWords(w, only: excluded.isEmpty ? null : chosen);
                              setState(() => _open(app, w.listId));
                              toast('已发给 HydroSpeak：${chosen.length} 个词${files.length > 1 ? '（分 ${files.length} 条）' : ''}。HydroSpeak 电脑版或 Hub 导入后，手机同步就能学');
                            } catch (e) {
                              toast('发送失败：$e', error: true);
                            }
                          },
                    icon: const Icon(Icons.send, size: 18),
                    label: Text('发给 HydroSpeak（${chosen.length} 个词）'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => openUrl(hydroWordbookLink(w.listId)),
                    icon: const Icon(Icons.open_in_new, size: 18),
                    label: const Text('在 HydroSpeak 打开'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _regenerate(app, w),
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('重新生成'),
                  ),
                  MenuAnchor(
                    builder: (context, ctl, _) => OutlinedButton.icon(
                      onPressed: () => ctl.isOpen ? ctl.close() : ctl.open(),
                      icon: const Icon(Icons.download, size: 18),
                      label: const Text('导出'),
                    ),
                    menuChildren: [
                      MenuItemButton(
                        leadingIcon: const Icon(Icons.grid_on),
                        onPressed: () => saveBytes('${safeFileName(w.name)}.xlsx', wordListXlsx(w, only: chosen), ' Excel'),
                        child: const Text('Excel'),
                      ),
                      MenuItemButton(
                        leadingIcon: const Icon(Icons.table_rows_outlined),
                        onPressed: () => saveBytes('${safeFileName(w.name)}.csv', utf8.encode(wordListCsv(w, only: chosen)), ' CSV'),
                        child: const Text('CSV（Anki 等可导入）'),
                      ),
                    ],
                  ),
                  TextButton(
                    onPressed: () async {
                      if (await confirm(context, '删除生词表', '只删除 LitDesk 里的这张表，已经发给 HydroSpeak 的单词本不受影响。', ok: '删除', danger: true)) {
                        deleteWordList(app.db, w.listId);
                        setState(() => _open(app, null));
                      }
                    },
                    child: const Text('删除'),
                  ),
                ],
              ),
              if (!hubOk)
                Padding(padding: const EdgeInsets.only(top: 6), child: Text('联动没有开启，到设置里打开联动后才能发给 HydroSpeak。', style: TextStyle(color: cs.error, fontSize: 12)))
              else if (!accepts)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    'HydroSpeak 还没在联动目录登记接收生词表（需要新版 HydroSpeak 或 Hub）。现在发也可以，条目会留在收件箱里，等 HydroSpeak 打开时导入。',
                    style: th.textTheme.bodySmall?.copyWith(color: cs.tertiary),
                  ),
                ),
              const SizedBox(height: 8),
              Row(
                children: [
                  SegmentedButton<String>(
                    segments: const [ButtonSegment(value: 'all', label: Text('全部')), ButtonSegment(value: 'term', label: Text('术语')), ButtonSegment(value: 'word', label: Text('难词'))],
                    selected: {kind},
                    showSelectedIcon: false,
                    onSelectionChanged: (v) => setState(() => kind = v.first),
                  ),
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 240,
                    child: TextField(
                      controller: filter,
                      decoration: const InputDecoration(prefixIcon: Icon(Icons.search, size: 18), hintText: '查词或中文'),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const Spacer(),
                  Text('勾掉的词不发送、不导出', style: th.textTheme.bodySmall),
                ],
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(8, 2, 16, 24),
            itemCount: items.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, i) {
              final it = items[i];
              final ref = it.ref < w.refs.length ? w.refs[it.ref] : null;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Checkbox(
                    value: !excluded.contains(it.key),
                    onChanged: (v) => setState(() => v == true ? excluded.remove(it.key) : excluded.add(it.key)),
                  ),
                  SizedBox(
                    width: 210,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(it.text, style: const TextStyle(fontWeight: FontWeight.w600)),
                              Pill(it.kind == 'term' ? '术语' : '难词', color: it.kind == 'term' ? cs.primary : cs.tertiary),
                              if (learning.contains(it.key)) Pill('在学', color: const Color(0xFF2E7D32), tooltip: 'HydroSpeak 里正在复习这个词'),
                            ],
                          ),
                          if (it.ipa.isNotEmpty) Text('/${it.ipa}/', style: th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                        ],
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 220,
                    child: Padding(padding: const EdgeInsets.only(top: 8), child: Text(it.zh, maxLines: 3, overflow: TextOverflow.ellipsis, style: th.textTheme.bodySmall)),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          HighlightText(it.example, findSpans(it.example, it.forms), style: th.textTheme.bodySmall, maxLines: 3),
                          const SizedBox(height: 2),
                          Text(
                            [
                              '${it.count} 次',
                              if (it.papers.length > 1) '${it.papers.length} 篇文献',
                              if (it.page > 0) '第 ${it.page} 页',
                              if (ref != null) ref.citation,
                            ].join(' · '),
                            style: th.textTheme.labelSmall?.copyWith(color: cs.outline),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Future<void> _regenerate(AppState app, WordList w) async {
    final scope = w.scope;
    // 对比和文献组的文献可能变了：按最新的文献重新取
    final fresh = switch (scope.kind) {
      'paper' => paperByUid(app.db, scope.uids.first) == null ? null : WordListScope.paper(paperByUid(app.db, scope.uids.first)!),
      _ => scope,
    };
    if (fresh == null) {
      toast('这篇文献不在文献库里了', error: true);
      return;
    }
    await generateWordList(context, fresh);
    if (mounted) setState(() => _open(app, w.listId));
  }
}

Map<String, Object?> asMapSafe(Object? v) => v is Map ? {for (final e in v.entries) '${e.key}': e.value} : const {};
