import 'util.dart';

/// 中英文混合文本的索引与查询处理（与 LitDesk 1.0 相同的规则）。
///
/// 索引：英文交给 SQLite FTS5 的 porter 分词（词干归并）；中文连续串切成相邻二字组，
/// 不依赖分词词典，专业术语（冻土、径流、降水再循环）不会被切错。
/// 查询：识别词表中的术语并展开中英文同义词，其余部分切成“概念组”。

const cjkClass = r'㐀-䶿一-鿿豈-﫿';
final cjkRun = RegExp('[$cjkClass]+');
final _cjkFull = RegExp('^[$cjkClass]+\$');
final tokenRe = RegExp('[0-9a-zÀ-ɏ]+|[$cjkClass]+');

const _stopEn = {
  'a', 'an', 'the', 'of', 'and', 'or', 'in', 'on', 'at', 'to', 'for', 'from', 'by', 'with', 'without', 'about', //
  'into', 'over', 'under', 'between', 'among', 'is', 'are', 'was', 'were', 'be', 'been', 'being', 'do', 'does',
  'did', 'has', 'have', 'had', 'can', 'could', 'should', 'would', 'may', 'might', 'will', 'shall', 'this', 'that',
  'these', 'those', 'it', 'its', 'their', 'there', 'which', 'what', 'who', 'whom', 'whose', 'where', 'when', 'why',
  'how', 'whether', 'not', 'no', 'than', 'then', 'as', 'if', 'so', 'such', 'also', 'any', 'some', 'all', 'both',
  'each', 'more', 'most', 'other', 'only', 'same', 'very', 's', 't', 'paper', 'papers', 'study', 'studies',
  'research', 'article', 'articles', 'literature', 'find', 'finds', 'found', 'show', 'shows', 'showed', 'shown',
  'use', 'used', 'uses', 'using', 'based',
};
const _weakEn = {
  'effect', 'effects', 'impact', 'impacts', 'influence', 'influences', 'role', 'change', 'changes', 'analysis',
  'relationship', 'relation', 'related', 'method', 'methods', 'model', 'models', 'result', 'results', 'condition',
  'conditions', 'conclusion', 'evidence',
};
const _stopZh = [
  '有哪些', '哪些', '什么', '如何', '是否', '怎样', '怎么', '为什么', '以及', '关于', '研究', '论文', '文献', '文章', '发现', //
  '认为', '表明', '提出', '讨论', '使用', '采用', '这个', '那个', '一个', '之间', '条件下', '情况下', '成立', '有关', '相关',
  '可以', '能够', '存在', '进行', '通过', '对于', '我想', '知道', '想要', '的', '了', '吗', '呢',
];
const weakZh = {
  '影响', '作用', '变化', '关系', '分析', '特征', '机制', '原因', '方法', '问题', '结果', '情况', '过程', '贡献', '结论', '条件', //
  '反例', '证据', '观点',
};
final _stopZhRe = RegExp((List.of(_stopZh)..sort((a, b) => b.length - a.length)).map(RegExp.escape).join('|'));

List<String> _bigrams(String run) {
  if (run.length == 1) return [run];
  return [for (var i = 0; i < run.length - 1; i++) run.substring(i, i + 2)];
}

/// 写入 FTS 的文本：中文串替换为空格分隔的二字组，其余保持原样（由 FTS5 自行分词和取词干）。
String toIndexText(String s) =>
    normalize(s).replaceAllMapped(cjkRun, (m) => ' ${_bigrams(m.group(0)!).join(' ')} ');

/// 把一个检索词（可含中英文）转成 FTS5 短语表达式。
String? ftsPhrase(String variant) {
  final all = [for (final m in tokenRe.allMatches(normalize(variant))) m.group(0)!];
  final toks = <String>[];
  for (final t in all) {
    if (_cjkFull.hasMatch(t)) {
      if (t.length == 1 && toks.isEmpty && all.length == 1) return '"$t" *';
      toks.addAll(_bigrams(t));
    } else {
      toks.add(t);
    }
  }
  return toks.isEmpty ? null : '"${toks.join(' ')}"';
}

/// 在原文中定位某个检索词（用于高亮和“为什么匹配”）。英文按词边界并容忍常见词尾，中文按子串。
RegExp variantRegex(String variant) {
  final v = normalize(variant).trim();
  final parts = <String>[];
  for (final m in RegExp('[0-9a-zÀ-ɏ]+|[$cjkClass]+|[^0-9a-zÀ-ɏ$cjkClass]+').allMatches(v)) {
    final t = m.group(0)!;
    if (_cjkFull.hasMatch(t) || RegExp(r'^[0-9a-zÀ-ɏ]+$').hasMatch(t)) {
      parts.add(RegExp.escape(t));
    } else {
      parts.add(r'[\s\-–—_/]*');
    }
  }
  final body = parts.join();
  if (body.isEmpty) return RegExp(r'(?!x)x');
  final pre = RegExp(r'^[0-9a-z]').hasMatch(v) ? r'(?<![0-9a-z])' : '';
  final post = RegExp(r'[0-9a-z]$').hasMatch(v) ? r'(?:s|es|ed|ing|al|ic)?(?![0-9a-z])' : '';
  return RegExp(pre + body + post, caseSensitive: false);
}

/// 把查询中词表没有覆盖的部分切成 (词, 是否弱词) 列表。
List<(String, bool)> splitRemainder(String text) {
  final out = <(String, bool)>[];
  for (final m in tokenRe.allMatches(normalize(text))) {
    final t = m.group(0)!;
    if (_cjkFull.hasMatch(t)) {
      for (final seg in t.split(_stopZhRe)) {
        if (seg.length >= 2) out.add((seg, weakZh.contains(seg)));
      }
    } else if (!_stopEn.contains(t) && (t.length > 1 || RegExp(r'^\d+$').hasMatch(t))) {
      out.add((t, _weakEn.contains(t)));
    }
  }
  return out;
}

/// 把文字切成句子（中英文标点）。
List<String> splitSentences(String text) {
  final t = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (t.isEmpty) return const [];
  final out = <String>[];
  final re = RegExp(r'(?<=[。！？!?；;])\s*|(?<=[a-z0-9\)\]%][.])\s+(?=[A-Z(\[“"])');
  var last = 0;
  for (final m in re.allMatches(t)) {
    final s = t.substring(last, m.start).trim();
    if (s.isNotEmpty) out.add(s);
    last = m.end;
  }
  final tail = t.substring(last).trim();
  if (tail.isNotEmpty) out.add(tail);
  return out;
}
