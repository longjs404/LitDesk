import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/endnote.dart';
import '../core/import_v1.dart';
import '../core/llm/client.dart';
import '../core/llm/providers.dart';
import '../core/paths.dart';
import '../core/util.dart';
import '../version.dart';
import 'common.dart';
import 'library_page.dart';

Future<String?> pickFolder(String title, {String? initial}) async {
  final uri = await FilePicker.pickDirectory(dialogTitle: title, initialDirectory: initial != null && Directory(initial).existsSync() ? initial : null);
  if (uri == null) return null;
  return uri.scheme == 'file' ? uri.toFilePath() : uri.toString();
}

const issueNames = {
  'attachment_missing': '附件文件不在',
  'unlinked_files': '附件文件夹里有没关联的文件',
  'md_mismatch': 'md 要点和题录对不上',
  'md_multiple': '一篇有多个 md',
  'md_empty': 'md 是空的',
  'readnum_duplicate': 'ReadNum 重复',
  'readnum_unparsed': 'ReadNum 认不出',
  'relinked': '记录号变了，已按 DOI 或标题重新对上',
  'identity_changed': '同一记录号换了文献',
  'ambiguous_match': '有多篇可能对应，没有自动对上',
  'path_invalid': '附件路径不在 PDF 文件夹里',
  'data_dir_missing': '找不到附件文件夹',
  'attachment_unreadable': '附件读不出来',
};

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final TextEditingController v1 = TextEditingController(text: AppPaths.v1DbCandidates().firstOrNull ?? '');

  @override
  void dispose() {
    v1.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final th = Theme.of(context);
    final cs = th.colorScheme;
    final lib = app.settings.librarySettings;
    final issues = app.db.select('select kind, severity, count(*) as n from issues group by kind, severity order by n desc');
    final dataDir = lib.enlPath.isEmpty ? '' : dataDirFor(lib.enlPath, lib.dataDir);
    return Align(
      alignment: Alignment.topLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 860),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(28, 20, 28, 40),
          children: [
            Text('设置', style: th.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600)),
            // ---------------------------------------------------------- 文献库
            const SectionTitle('EndNote 文献库', padding: EdgeInsets.fromLTRB(0, 20, 0, 6)),
            _row(
              '文献库',
              lib.enlPath.isEmpty ? '还没有选择' : lib.enlPath,
              warn: lib.enlPath.isNotEmpty && !app.libraryExists ? '找不到这个文件' : null,
              action: TextButton(onPressed: () => pickEndNoteLibrary(app), child: const Text('更改')),
            ),
            _row(
              '附件文件夹',
              dataDir.isEmpty ? '—' : '$dataDir${lib.dataDir.isEmpty ? '（按文献库位置自动推断）' : ''}',
              action: Wrap(
                children: [
                  TextButton(
                    onPressed: () async {
                      final d = await pickFolder('选择 EndNote 的 .Data 文件夹');
                      if (d != null) app.setSetting('library', 'data_dir', d);
                    },
                    child: const Text('更改'),
                  ),
                  if (lib.dataDir.isNotEmpty) TextButton(onPressed: () => app.setSetting('library', 'data_dir', ''), child: const Text('自动')),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text('PDF 正文', style: th.textTheme.labelLarge),
            const SizedBox(height: 4),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'fallback', label: Text('没有 md 要点时提取')),
                ButtonSegment(value: 'all', label: Text('全部提取')),
                ButtonSegment(value: 'off', label: Text('不提取')),
              ],
              selected: {lib.pdfMode},
              showSelectedIcon: false,
              onSelectionChanged: (s) => app.setSetting('library', 'pdf_mode', s.first),
            ),
            const SizedBox(height: 4),
            Text('PDF 正文用于检索、原话对照，以及没有 md 要点的文献的对比表。全部提取第一次会慢一些，之后只处理有变化的文件。', style: th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
            const SizedBox(height: 8),
            Row(
              children: [
                Text('ReadNum 所在字段', style: th.textTheme.bodyMedium),
                const SizedBox(width: 12),
                DropdownButton<String>(
                  value: lib.readnumField,
                  isDense: true,
                  items: [for (var i = 1; i <= 8; i++) DropdownMenuItem(value: 'custom_$i', child: Text('Custom $i'))],
                  onChanged: (v) => app.setSetting('library', 'readnum_field', v),
                ),
                const Spacer(),
                Text('启动时自动同步', style: th.textTheme.bodyMedium),
                Switch(value: app.settings.library['auto_sync'] != false, onChanged: (v) => app.setSetting('library', 'auto_sync', v)),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.icon(onPressed: app.sync.running || !app.libraryConfigured ? null : () => app.runSync(), icon: const Icon(Icons.sync, size: 18), label: const Text('立即同步')),
                OutlinedButton(
                  onPressed: app.sync.running || !app.libraryConfigured
                      ? null
                      : () async {
                          if (await confirm(context, '重建索引', '重新读一遍所有 md 和 PDF。文献、对比和设置都不受影响，只是要多花一些时间。', ok: '重建')) {
                            await app.runSync(full: true);
                          }
                        },
                  child: const Text('重建索引'),
                ),
                if (app.lastSyncStats.isNotEmpty)
                  Text(
                    '上次：${app.lastSyncStats['active'] ?? '?'} 篇，新增 ${app.lastSyncStats['new'] ?? 0}，更新 ${app.lastSyncStats['updated'] ?? 0}，'
                    'md ${app.lastSyncStats['md_indexed'] ?? 0} 篇，PDF ${app.lastSyncStats['pdf_indexed'] ?? 0} 篇',
                    style: th.textTheme.bodySmall,
                  ),
              ],
            ),
            if (issues.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text('同步时发现的问题', style: th.textTheme.labelLarge),
              const SizedBox(height: 4),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final r in issues)
                    ActionChip(
                      avatar: Icon(asStr(r['severity']) == 'error' ? Icons.error_outline : asStr(r['severity']) == 'warn' ? Icons.warning_amber : Icons.info_outline, size: 16),
                      label: Text('${issueNames[asStr(r['kind'])] ?? asStr(r['kind'])} ${r['n']}'),
                      onPressed: () => _issues(context, app, asStr(r['kind'])),
                    ),
                ],
              ),
            ],
            // ---------------------------------------------------------- 大模型
            SectionTitle(
              '大模型',
              padding: const EdgeInsets.fromLTRB(0, 28, 0, 6),
              trailing: TextButton.icon(onPressed: () => _importCode(context, app), icon: const Icon(Icons.qr_code_2, size: 18), label: const Text('粘贴 ResearchNote 连接码导入')),
            ),
            Text('按下面的顺序使用启用的服务商，前一家出错自动换下一家。API Key 存在系统的安全存储里，不写进设置文件。设了“不发送给 API”的文献不会发出去。',
                style: th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
            const SizedBox(height: 6),
            for (final id in app.settings.llmOrder)
              if (providerById(id) != null) _ProviderTile(key: ValueKey(id), id: id),
            const SizedBox(height: 6),
            Row(
              children: [
                Text('每篇最多发送', style: th.textTheme.bodyMedium),
                const SizedBox(width: 8),
                DropdownButton<int>(
                  value: const [4000, 8000, 12000, 20000].contains(app.settings.maxCharsPerPaper) ? app.settings.maxCharsPerPaper : 8000,
                  isDense: true,
                  items: [for (final n in const [4000, 8000, 12000, 20000]) DropdownMenuItem(value: n, child: Text('$n 字'))],
                  onChanged: (v) => app.setSetting('llm', 'max_chars_per_paper', v),
                ),
                const SizedBox(width: 24),
                Text('最大输出', style: th.textTheme.bodyMedium),
                const SizedBox(width: 8),
                DropdownButton<int>(
                  value: const [2048, 4096, 8192, 16384].contains(app.settings.maxTokens) ? app.settings.maxTokens : 4096,
                  isDense: true,
                  items: [for (final n in const [2048, 4096, 8192, 16384]) DropdownMenuItem(value: n, child: Text('$n tokens'))],
                  onChanged: (v) => app.setSetting('llm', 'max_tokens', v),
                ),
              ],
            ),
            // ---------------------------------------------------------- 联动
            const SectionTitle('联动 ResearchNote、HydroSpeak、ReviewMe', padding: EdgeInsets.fromLTRB(0, 28, 0, 6)),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('开启联动'),
              subtitle: const Text('几个软件通过同一个本机文件夹交换文献目录、讨论记录、活动和收件箱条目'),
              value: app.linkageEnabled,
              onChanged: (v) => app.setSetting('linkage', 'enabled', v),
            ),
            if (app.linkageEnabled) ...[
              _row(
                '联动目录',
                app.linkHubDir,
                action: Wrap(
                  children: [
                    TextButton(
                      onPressed: () async {
                        final d = await pickFolder('选择联动目录（几个软件设成同一个）', initial: app.linkHubDir);
                        if (d != null) app.setSetting('linkage', 'dir', d);
                      },
                      child: const Text('更改'),
                    ),
                    TextButton(
                      onPressed: () {
                        Directory(app.linkHubDir).createSync(recursive: true);
                        openUrl(Uri.directory(app.linkHubDir).toString());
                      },
                      child: const Text('打开'),
                    ),
                  ],
                ),
              ),
              Builder(
                builder: (context) {
                  final apps = app.hub?.apps() ?? const {};
                  return Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final a in const ['researchnote', 'hydrospeak', 'reviewme'])
                        Chip(
                          avatar: Icon(apps.containsKey(a) ? Icons.check_circle : Icons.radio_button_unchecked, size: 16, color: apps.containsKey(a) ? const Color(0xFF2E7D32) : cs.outline),
                          label: Text('${const {'researchnote': 'ResearchNote', 'hydrospeak': 'HydroSpeak', 'reviewme': 'ReviewMe'}[a]}${apps.containsKey(a) ? ' ${asStr(apps[a]!['app_version'])}' : '（还没有登记）'}'),
                        ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 4),
              Text(
                app.rn.count == 0 ? '还没有读到 ResearchNote 的讨论记录。' : '已读到 ResearchNote 的 ${app.rn.count} 篇文献的讨论记录${app.rn.exported.isEmpty ? '' : '（${app.rn.exported.substring(0, 16).replaceFirst('T', ' ')}）'}。',
                style: th.textTheme.bodySmall,
              ),
              if (Platform.isWindows)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('登记 litdesk:// 链接'),
                  subtitle: const Text('别的软件里点 litdesk:// 链接时打开 LitDesk 并定位到文献或对比'),
                  value: app.settings.linkage['register_links'] != false,
                  onChanged: (v) => app.setSetting('linkage', 'register_links', v),
                ),
            ],
            // ---------------------------------------------------------- 1.0
            const SectionTitle('导入 LitDesk 1.0 的数据', padding: EdgeInsets.fromLTRB(0, 28, 0, 6)),
            Text('导入 1.0 保存的文献组、文献矩阵（变成对比）、摘要译文和“不发送给 API”标记。1.0 的数据只读不改，可以重复导入。先同步一次文献库再导入。',
                style: th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(child: TextField(controller: v1, decoration: const InputDecoration(labelText: '1.0 的数据库 litdesk.db'))),
                TextButton(
                  onPressed: () async {
                    final f = await FilePicker.pickFile(dialogTitle: '选择 LitDesk 1.0 的 litdesk.db', type: FileType.custom, allowedExtensions: ['db']);
                    if (f?.path != null) setState(() => v1.text = f!.path!);
                  },
                  child: const Text('选择'),
                ),
                FilledButton.tonal(
                  onPressed: app.papers.isEmpty
                      ? null
                      : () {
                          try {
                            final r = importV1(app.db, v1.text.trim());
                            app.reloadPapers();
                            setState(() {});
                            showDialog<void>(
                              context: context,
                              builder: (c) => AlertDialog(
                                title: const Text('导入完成'),
                                content: Text([r.summary, ...r.notes].join('\n')),
                                actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('好'))],
                              ),
                            );
                          } catch (e) {
                            toast('$e', error: true);
                          }
                        },
                  child: const Text('导入'),
                ),
              ],
            ),
            // ---------------------------------------------------------- 外观与关于
            const SectionTitle('外观', padding: EdgeInsets.fromLTRB(0, 28, 0, 6)),
            SegmentedButton<String>(
              segments: const [ButtonSegment(value: 'system', label: Text('跟随系统')), ButtonSegment(value: 'light', label: Text('浅色')), ButtonSegment(value: 'dark', label: Text('深色'))],
              selected: {app.themeMode.isEmpty ? 'system' : app.themeMode},
              showSelectedIcon: false,
              onSelectionChanged: (s) => app.setSetting('ui', 'theme_mode', s.first),
            ),
            const SectionTitle('关于', padding: EdgeInsets.fromLTRB(0, 28, 0, 6)),
            _row('版本', 'LitDesk $appVersion${app.paths.portable ? '（免安装版）' : ''}'),
            _row('数据文件夹', app.paths.home, action: TextButton(onPressed: () => openUrl(Uri.directory(app.paths.home).toString()), child: const Text('打开'))),
          ],
        ),
      ),
    );
  }

  Widget _row(String label, String value, {Widget? action, String? warn}) {
    final th = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(width: 96, child: Text(label, style: th.textTheme.bodyMedium?.copyWith(color: th.colorScheme.onSurfaceVariant))),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(value),
                if (warn != null) Text(warn, style: TextStyle(color: th.colorScheme.error, fontSize: 12)),
              ],
            ),
          ),
          ?action,
        ],
      ),
    );
  }

  Future<void> _issues(BuildContext context, AppState app, String kind) async {
    final rows = app.db.select('select i.detail, p.title from issues i left join papers p on p.uid = i.paper_uid where i.kind=? limit 300', [kind]);
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(issueNames[kind] ?? kind),
        content: SizedBox(
          width: 640,
          height: 440,
          child: ListView(
            children: [
              for (final r in rows)
                ListTile(
                  dense: true,
                  title: Text(asStr(r['title']).isEmpty ? asStr(asMap(r['detail'])['title']) : asStr(r['title']), maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text(
                    asMap(r['detail']).entries.where((e) => e.key != 'title').map((e) => '${e.key}: ${e.value}').join('  '),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('关闭'))],
      ),
    );
  }

  Future<void> _importCode(BuildContext context, AppState app) async {
    final code = await askText(context, '粘贴 ResearchNote 连接码', hint: 'RN1.开头的一长串', maxLines: 4, ok: '导入');
    if (code == null || code.trim().isEmpty) return;
    try {
      final n = await app.llm.importConnectionCode(code);
      setState(() {});
      toast('导入了 $n 家服务商的设置');
    } catch (e) {
      toast('$e', error: true);
    }
  }
}

class _ProviderTile extends StatefulWidget {
  const _ProviderTile({super.key, required this.id});

  final String id;

  @override
  State<_ProviderTile> createState() => _ProviderTileState();
}

class _ProviderTileState extends State<_ProviderTile> {
  final key = TextEditingController(), base = TextEditingController(), model = TextEditingController();
  bool hasKey = false, testing = false;
  List<String> models = [];

  @override
  void initState() {
    super.initState();
    final app = context.read<AppState>();
    final c = app.settings.provider(widget.id);
    base.text = c.baseUrl;
    model.text = c.model;
    app.llm.apiKey(widget.id).then((k) {
      if (!mounted) return;
      setState(() {
        hasKey = k.isNotEmpty;
        key.text = k;
      });
    });
  }

  @override
  void dispose() {
    key.dispose();
    base.dispose();
    model.dispose();
    super.dispose();
  }

  void _save(AppState app, {bool? enabled}) {
    final c = app.settings.provider(widget.id);
    if (enabled != null) c.enabled = enabled;
    c.baseUrl = base.text.trim();
    c.model = model.text.trim();
    app.settings.saveProvider(c);
    app.settings.save();
    app.setSetting('llm', 'order', app.settings.llmOrder);
  }

  void _move(AppState app, int d) {
    final order = [...app.settings.llmOrder];
    final i = order.indexOf(widget.id), j = i + d;
    if (i < 0 || j < 0 || j >= order.length) return;
    order.removeAt(i);
    order.insert(j, widget.id);
    app.setSetting('llm', 'order', order);
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final c = app.settings.provider(widget.id);
    final spec = providerById(widget.id)!;
    final th = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      child: ExpansionTile(
        leading: Switch(value: c.enabled, onChanged: (v) => _save(app, enabled: v)),
        title: Text(c.effectiveLabel),
        subtitle: Text(
          '${c.effectiveModel.isEmpty ? '未选模型' : c.effectiveModel} · ${spec.needsKey ? (hasKey ? '已填 Key' : '未填 Key') : '不需要 Key'}${spec.note.isEmpty ? '' : ' · ${spec.note}'}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: th.textTheme.bodySmall,
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(tooltip: '往前', icon: const Icon(Icons.arrow_upward, size: 18), onPressed: () => _move(app, -1)),
            IconButton(tooltip: '往后', icon: const Icon(Icons.arrow_downward, size: 18), onPressed: () => _move(app, 1)),
          ],
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        children: [
          if (spec.needsKey)
            TextField(
              controller: key,
              obscureText: true,
              decoration: InputDecoration(labelText: spec.keyHint),
              onChanged: (v) async {
                await app.llm.setApiKey(widget.id, v);
                if (mounted) setState(() => hasKey = v.trim().isNotEmpty);
              },
            ),
          const SizedBox(height: 8),
          TextField(controller: base, decoration: InputDecoration(labelText: '接口地址', hintText: spec.baseUrl), onChanged: (_) => _save(app)),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(child: TextField(controller: model, decoration: InputDecoration(labelText: '模型', hintText: spec.model.isEmpty ? '点右边获取模型列表' : spec.model), onChanged: (_) => _save(app))),
              const SizedBox(width: 8),
              MenuAnchor(
                builder: (context, m, _) => TextButton(
                  onPressed: () async {
                    try {
                      final list = await app.llm.listModels(app.settings.provider(widget.id));
                      setState(() => models = list);
                      if (list.isEmpty) {
                        toast('没有拿到模型列表');
                      } else {
                        m.open();
                      }
                    } catch (e) {
                      toast('$e', error: true);
                    }
                  },
                  child: const Text('获取模型列表'),
                ),
                menuChildren: [
                  for (final x in models.take(60))
                    MenuItemButton(
                      onPressed: () {
                        model.text = x;
                        _save(app);
                      },
                      child: Text(x),
                    ),
                ],
              ),
              TextButton(
                onPressed: testing
                    ? null
                    : () async {
                        setState(() => testing = true);
                        try {
                          final r = await app.llm.test(app.settings.provider(widget.id));
                          toast('连上了：${clip(r, 40)}');
                        } on LlmException catch (e) {
                          toast(e.message, error: true);
                        } catch (e) {
                          toast('$e', error: true);
                        } finally {
                          if (mounted) setState(() => testing = false);
                        }
                      },
                child: Text(testing ? '测试中…' : '测试'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
