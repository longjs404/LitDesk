import 'dart:convert';

import '../csv.dart';
import '../db.dart';
import '../glossary.dart';
import '../linkage.dart';
import '../pdf_text.dart';
import '../util.dart';
import '../xlsx.dart';
import 'dictionary.dart';
import 'select.dart';

/// 生词表：从一篇或几篇文献里挑生词，存在 LitDesk 里，可以导出，也可以发给 HydroSpeak 进单词本（电脑和手机都能学）。
///
/// 词表 id（HydroSpeak 用它认出是同一本单词本，再发一次就是更新）：
///   单篇 `paper-<EndNote 记录号>`（没有记录号时 `paper-<uid>`）、对比 `compare-<id>`、文献组 `set-<id>`、
///   临时勾选的几篇 `pick-<短哈希>`。

const maxItemsPerEntry = 300;

class WordListScope {
  const WordListScope._(this.kind, this.uids, {this.compareId, this.setId, this.name = ''});

  factory WordListScope.paper(Paper p) => WordListScope._('paper', [p.uid], name: p.shortName);

  factory WordListScope.compare(int id, String name, List<String> uids) => WordListScope._('compare', uids, compareId: id, name: name);

  factory WordListScope.set(int id, String name, List<String> uids) => WordListScope._('set', uids, setId: id, name: name);

  factory WordListScope.pick(List<String> uids, {String name = ''}) => WordListScope._('pick', uids, name: name);

  static WordListScope fromJson(Map<String, dynamic> m) => WordListScope._(
    asStr(m['kind']),
    strList(m['uids']),
    compareId: asInt(m['compare_id']),
    setId: asInt(m['set_id']),
    name: asStr(m['name']),
  );

  final String kind, name;
  final List<String> uids;
  final int? compareId, setId;

  Map<String, Object?> toJson() => {
    'kind': kind,
    'uids': uids,
    if (compareId != null) 'compare_id': compareId,
    if (setId != null) 'set_id': setId,
    if (name.isNotEmpty) 'name': name,
  };

  String listId(LitDb db) {
    switch (kind) {
      case 'paper':
        final p = paperByUid(db, uids.first);
        return p?.enlId != null ? 'paper-${p!.enlId}' : 'paper-${uids.first}';
      case 'compare':
        return 'compare-$compareId';
      case 'set':
        return 'set-$setId';
      default:
        return 'pick-${sha1Hex(([...uids]..sort()).join(',')).substring(0, 10)}';
    }
  }

  /// 单词本的名字（HydroSpeak 里显示）。
  String listName(LitDb db) {
    switch (kind) {
      case 'paper':
        final p = paperByUid(db, uids.first);
        if (p == null) return '文献生词';
        return '${p.shortName} · ${clip(p.title, 40)}';
      case 'compare':
        return '对比：$name';
      case 'set':
        return '文献组：$name';
      default:
        return name.isNotEmpty ? name : '${uids.length} 篇文献的生词';
    }
  }

  String get kindName => const {'paper': '单篇', 'compare': '对比', 'set': '文献组', 'pick': '勾选的文献'}[kind] ?? kind;
}

/// HydroSpeak 写的 hydrospeak/words.json：标为认识的词（挑词时跳过）和正在学的词（标出来）。
class HydroWords {
  const HydroWords(this.known, this.learning, {this.updated = ''});

  static const empty = HydroWords({}, {});

  final Set<String> known, learning;
  final String updated;

  static HydroWords read(LinkHub? hub) {
    if (hub == null) return empty;
    final m = hub.readJson('hydrospeak/words.json');
    if (m == null || m['format'] != 'hydrospeak-words' || asInt(m['version']) != 1) return empty;
    return HydroWords(
      {for (final w in strList(m['known'])) w.trim().toLowerCase()},
      {for (final w in strList(m['learning'])) w.trim().toLowerCase()},
      updated: asStr(m['updated']),
    );
  }
}

/// 挑词用的资源：词典 + HydroSpeak 术语表 + LitDesk 术语表里的英文写法。
class WordResources {
  WordResources(this.dic, this.glossary);

  final OfflineDictionary dic;
  final List<Map<String, dynamic>> glossary;

  WordSelector selector(LitDb db) {
    final extra = <(String, String)>[];
    final v = Vocab(db.db);
    for (final t in v.terms.values) {
      if (hasCjk(t.term)) {
        for (final a in t.aliases) {
          if (!hasCjk(a) && a.length >= 4 && a.contains(RegExp('[a-z]'))) extra.add((a, t.term));
        }
      }
    }
    return WordSelector(dic, glossary, extraTerms: extra);
  }
}

/// 一篇文献的正文段落：先用同步时抽好的 PDF 正文；没有就现读 PDF；再没有就用 EndNote 摘要和 md 要点里的英文。
Future<(List<Para>, String)> paperParas(LitDb db, String uid, {Future<PdfExtract> Function(String path)? pdf}) async {
  final rows = db.select("select text, locator from chunks where paper_uid=? and source_kind='pdf' order by source_ref, ord", [uid]);
  if (rows.isNotEmpty) {
    return ([for (var i = 0; i < rows.length; i++) Para(asStr(rows[i]['text']), page: asInt(asMap(rows[i]['locator'])['page']) ?? 0, i: i)], 'pdf');
  }
  for (final a in db.select("select abs_path from attachments where paper_uid=? and kind='pdf' and present=1 order by pos", [uid])) {
    final ex = await (pdf ?? extractPdf)(asStr(a['abs_path']));
    if (ex.status == 'ok' && ex.chunks.isNotEmpty) {
      return ([for (var i = 0; i < ex.chunks.length; i++) Para(ex.chunks[i].text, page: ex.chunks[i].page, i: i)], 'pdf');
    }
  }
  final out = <Para>[];
  final p = paperByUid(db, uid);
  if (p != null && p.title.isNotEmpty) out.add(Para(p.title, i: 0));
  if (p != null && p.abstract.isNotEmpty) out.add(Para(p.abstract, i: out.length));
  for (final r in db.select(
    "select text from chunks where paper_uid=? and source_kind in ('md_ai','md_note') and section != 'refs' order by source_ref, ord",
    [uid],
  )) {
    out.add(Para(asStr(r['text']), i: out.length));
  }
  return (out, out.length > 1 ? 'md' : 'title');
}

class WordList {
  WordList({
    required this.listId,
    required this.name,
    required this.scope,
    required this.level,
    required this.items,
    required this.refs,
    this.stats = const {},
    this.created = '',
    this.updated = '',
    this.sent = '',
  });

  final String listId;
  String name;
  final WordListScope scope;
  final int level;
  final List<WordItem> items;
  final List<PaperRef> refs;
  final Map<String, Object?> stats;
  final String created, updated;
  String sent;

  int get terms => items.where((i) => i.kind == 'term').length;

  int get words => items.length - terms;

  static WordList fromRow(Map<String, Object?> r) => WordList(
    listId: asStr(r['list_id']),
    name: asStr(r['name']),
    scope: WordListScope.fromJson(asMap(r['scope'])),
    level: asInt(r['level']) ?? 2,
    items: [for (final m in asList(r['items'])) WordItem.fromJson(Map<String, dynamic>.from(m as Map))],
    refs: [for (final m in asList(r['refs'])) PaperRef.fromJson(m as Map)],
    stats: asMap(r['stats']),
    created: asStr(r['created']),
    updated: asStr(r['updated']),
    sent: asStr(r['sent']),
  );
}

/// 生成生词表（不保存）。perPaper 里每篇最多 300 个词；known 里的词跳过。
Future<WordList> buildWordList(
  LitDb db,
  WordResources res,
  WordListScope scope, {
  int level = 2,
  bool terms = true,
  bool words = true,
  Set<String> known = const {},
  Future<PdfExtract> Function(String path)? pdf,
  void Function(int done, int total, String title)? progress,
  bool Function()? stopped,
}) async {
  final sel = res.selector(db);
  final papers = papersByUids(db, scope.uids);
  final per = <List<WordItem>>[];
  final sources = <String, int>{};
  for (var i = 0; i < papers.length; i++) {
    if (stopped?.call() ?? false) break;
    progress?.call(i, papers.length, papers[i].shortName);
    final (paras, src) = await paperParas(db, papers[i].uid, pdf: pdf);
    sources[src] = (sources[src] ?? 0) + 1;
    per.add(sel.select(paras, level: level, terms: terms, words: words, known: known));
  }
  final items = WordSelector.merge(per);
  return WordList(
    listId: scope.listId(db),
    name: scope.listName(db),
    scope: scope,
    level: level,
    items: items,
    refs: [for (final p in papers.take(per.length)) PaperRef.of(p)],
    stats: {'sources': sources, 'papers': per.length, 'terms': terms, 'words': words, 'skipped_known': known.length},
  );
}

void saveWordList(LitDb db, WordList w) {
  final now = nowIso();
  db.exec(
    'insert into word_lists(list_id, name, scope, level, items, refs, stats, created, updated, sent) values(?,?,?,?,?,?,?,?,?,?) '
    'on conflict(list_id) do update set name=excluded.name, scope=excluded.scope, level=excluded.level, items=excluded.items, '
    'refs=excluded.refs, stats=excluded.stats, updated=excluded.updated',
    [
      w.listId,
      w.name,
      jsonEncode(w.scope.toJson()),
      w.level,
      jsonEncode([for (final i in w.items) i.toStore()]),
      jsonEncode([for (final r in w.refs) r.toJson()]),
      jsonEncode(w.stats),
      now,
      now,
      w.sent,
    ],
  );
}

WordList? loadWordList(LitDb db, String listId) {
  final r = db.select('select * from word_lists where list_id=?', [listId]);
  return r.isEmpty ? null : WordList.fromRow(r.first);
}

/// 已保存的生词表（不含词条，列表页用）：(list_id, 名字, 范围, 词数, 更新时间, 发送时间)
List<(String, String, WordListScope, int, String, String)> listWordLists(LitDb db) => [
  for (final r in db.select(
    'select list_id, name, scope, json_array_length(items) n, updated, sent from word_lists order by updated desc',
  ))
    (asStr(r['list_id']), asStr(r['name']), WordListScope.fromJson(asMap(r['scope'])), asInt(r['n']) ?? 0, asStr(r['updated']), asStr(r['sent'])),
];

void deleteWordList(LitDb db, String listId) => db.exec('delete from word_lists where list_id=?', [listId]);

/// 发给 HydroSpeak：每条最多 300 个词，多了拆成几条同 list_id 的条目。返回写出的条目文件。
List<String> sendWordList(LinkHub hub, LitDb db, WordList w, {List<WordItem>? only}) {
  // HydroSpeak 用“单词本|key”做词条编号：空的和带竖线的 key 它会跳过，这里先去掉
  final items = [for (final i in only ?? w.items) if (i.key.trim().isNotEmpty && !i.key.contains('|')) i];
  final link = switch (w.scope.kind) {
    'paper' => linkTo(linkAppId, 'paper', w.refs.isEmpty ? {} : w.refs.first.linkParams),
    'compare' => linkTo(linkAppId, 'compare', {'id': '${w.scope.compareId}'}),
    _ => '',
  };
  final out = <String>[];
  final parts = (items.length / maxItemsPerEntry).ceil().clamp(1, 1000);
  for (var k = 0; k < parts; k++) {
    final part = items.skip(k * maxItemsPerEntry).take(maxItemsPerEntry).toList();
    out.add(hub.send(
      to: 'hydrospeak',
      kind: 'vocab',
      title: '生词表：${w.name}${parts > 1 ? '（${k + 1}/$parts）' : ''}',
      refs: w.refs,
      link: link,
      extra: {
        'list_id': w.listId,
        'list': w.name,
        'level': w.level,
        'items': [for (final i in part) i.toJson()],
      },
    ));
  }
  w.sent = nowIso();
  db.exec('update word_lists set sent=? where list_id=?', [w.sent, w.listId]);
  return out;
}

String hydroWordbookLink(String listId) => linkTo('hydrospeak', 'wordbook', {'list': listId, 'from': linkAppId});

const _kindNames = {'term': '术语', 'word': '难词', 'phrase': '搭配'};

List<String> get wordListHeader => ['词', '类型', '中文', '音标', '次数', '页码', '例句', '文献', '词频排名'];

List<List<Object?>> wordListRows(WordList w, {List<WordItem>? only}) => [
  for (final i in only ?? w.items)
    [
      i.text,
      _kindNames[i.kind] ?? i.kind,
      i.zh,
      i.ipa,
      i.count,
      i.page == 0 ? '' : i.page,
      i.example,
      i.ref < w.refs.length ? w.refs[i.ref].citation : '',
      i.rank == 0 ? '' : i.rank,
    ],
];

String wordListCsv(WordList w, {List<WordItem>? only}) => toCsv([
  wordListHeader,
  for (final r in wordListRows(w, only: only)) [for (final c in r) c == null ? '' : '$c'],
]);

List<int> wordListXlsx(WordList w, {List<WordItem>? only}) => buildXlsx([
  Sheet('生词表', wordListHeader, wordListRows(w, only: only), widths: {0: 22, 2: 30, 3: 22, 6: 80, 7: 22}),
]);
