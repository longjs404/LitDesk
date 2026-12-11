import '../db.dart';
import '../search.dart';
import '../util.dart';

/// 一篇文献可供对比的全部文字：md 各栏目、摘要、Notes、PDF 正文片段。

class TextChunk {
  TextChunk({required this.id, required this.kind, required this.section, required this.loc, required this.text});

  final int id;
  final String kind; // md_ai / md_note / abstract / notes / pdf / meta
  final String section;
  final Map<String, dynamic> loc;
  final String text;

  String get label => locatorLabel(kind, section, loc);
  int? get page => asInt(loc['page']);
  String get heading => asStr(loc['heading']);
  String get file => asStr(loc['file']);
}

class PaperTexts {
  PaperTexts(this.paper, this.chunks, {this.zhAbstract = '', this.zhSource = ''});

  final Paper paper;
  final List<TextChunk> chunks;

  /// 中文摘要（md 的摘要栏目或本机保存的译文）
  String zhAbstract;
  String zhSource;

  Iterable<TextChunk> get md => chunks.where((c) => c.kind == 'md_ai' || c.kind == 'md_note');
  Iterable<TextChunk> get pdf => chunks.where((c) => c.kind == 'pdf');
  bool get hasMd => md.isNotEmpty;

  List<TextChunk> section(String key) => [for (final c in md) if (c.section == key) c];

  /// md 某栏目的全文（带小标题）。
  String sectionText(String key) {
    final parts = <String>[];
    String? last;
    for (final c in section(key)) {
      final path = c.heading.split(' > ');
      final sub = path.length > 1 ? path.last : '';
      if (sub.isNotEmpty && sub != last) parts.add('**$sub**');
      last = sub;
      parts.add(c.text);
    }
    return parts.join('\n\n');
  }

  /// 参与规则提取和术语统计的文字：md、摘要、Notes；没有 md 时再加 PDF 正文。
  List<TextChunk> get scanChunks => [
    for (final c in chunks)
      if (c.kind != 'meta' && c.section != 'refs' && c.section != 'basic' && (c.kind != 'pdf' || !hasMd)) c,
  ];
}

PaperTexts loadPaperTexts(LitDb db, Paper p) {
  final rows = db.select(
    "select id, source_kind, section, locator, text from chunks where paper_uid=? order by "
    "case source_kind when 'md_ai' then 0 when 'md_note' then 1 when 'abstract' then 2 when 'notes' then 3 when 'pdf' then 4 else 5 end, ord",
    [p.uid],
  );
  final chunks = [
    for (final r in rows)
      TextChunk(
        id: r['id'] as int,
        kind: asStr(r['source_kind']),
        section: asStr(r['section']),
        loc: asMap(r['locator']),
        text: asStr(r['text']),
      ),
  ];
  final t = PaperTexts(p, chunks);
  // 中文摘要：当前格式 md 的“摘要”栏目就是原文摘要的翻译；没有就看本机译文
  final mdAbs = [for (final c in t.md) if (c.section == 'abstract' && c.kind == 'md_ai') c.text].join('\n\n');
  if (mdAbs.isNotEmpty) {
    t.zhAbstract = mdAbs;
    t.zhSource = 'md 要点的摘要栏目';
  } else if (p.abstract.isNotEmpty && hasCjk(p.abstract) && RegExp(r'[一-鿿]{20,}').hasMatch(p.abstract)) {
    t.zhAbstract = p.abstract;
    t.zhSource = '原文即中文';
  } else if (p.abstract.isNotEmpty) {
    final tr = db.select('select dst, model from translations where hash=?', [sha1Hex(p.abstract)]);
    if (tr.isNotEmpty) {
      t.zhAbstract = asStr(tr.first['dst']);
      t.zhSource = '${asStr(tr.first['model'])} 翻译';
    }
  }
  return t;
}
