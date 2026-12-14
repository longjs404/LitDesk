import 'dart:convert';

import 'dictionary.dart';

/// 挑生词：在论文正文里找出值得学的专业术语和难词，配上中文释义和美式音标。
///
/// 规则与 HydroSpeak Hub 的 vocab.py 的 select() 相同（同一份词典、同一张术语表、同样的难度档），
/// 输出字段就是 LinkHub 收件箱 vocab 条目里 items 的字段，HydroSpeak 收到后直接进单词本。

final tokenRe = RegExp(r"[A-Za-z][A-Za-z'’\-]*[A-Za-z]|[A-Za-z]");
const maxTermWords = 6;

/// 难度档：(词频排名阈值, 视为“简单”的考试标签)。标签位：中考 1、高考 2、四级 4、六级 8、考研 16。
const levels = {1: (4000, 1 | 2), 2: (6000, 1 | 2 | 4), 3: (10000, 1 | 2 | 4 | 8 | 16)};
const levelNames = {1: '多标一些（排名 4000 以后、高考以外的词）', 2: '适中（排名 6000 以后、四级以外的词）', 3: '只标难词（排名 10000 以后、考研以外的词）'};

const _ligatures = {'ﬁ': 'fi', 'ﬂ': 'fl', 'ﬀ': 'ff', 'ﬃ': 'ffi', 'ﬄ': 'ffl', 'ﬅ': 'st', '’': "'"};

final stopWords = '''a an the of in on at to for from by with and or but as is are was were be been being this that these those it
its their there here which who whom whose what when where why how than then so such not no nor into onto over under between
among within without about above below after before during through across per via also both each either neither all any
some more most less least much many few several other another same different can could may might must shall should will
would do does did done has have had having we our us you your he she they them his her i me my mine et al fig figs eq eqs
table tab doi http https www vol pp ref refs see fig. e.g i.e ie eg etc thus hence however therefore whereas while although
since because if whether only very well just yet still even further furthermore moreover respectively namely mainly
mostly largely generally usually often relatively approximately around up down out off again one two three four five six
seven eight nine ten first second third new used using use based shown show shows showed found find suggest suggests
indicate indicates indicated respectively compared'''.split(RegExp(r'\s+')).toSet();
const extraStop = {'et', 'al', 'fig', 'figs', 'eq', 'eqs', 'km', 'mm', 'cm', 'yr', 'kg', 'doi', 'http', 'https', 'www'};

String cleanToken(String t) {
  var s = t;
  _ligatures.forEach((a, b) => s = s.replaceAll(a, b));
  return s;
}

String _strip(String w) => w.replaceAll(RegExp(r"^['\-]+|['\-]+$"), '');

/// 比较用的形式：小写、去掉常见复数词尾（与术语表匹配用）。
String normWord(String word) {
  final w = _strip(cleanToken(word).toLowerCase());
  if (w.length > 4 && w.endsWith('ies')) return '${w.substring(0, w.length - 3)}y';
  if (w.length > 4 && w.endsWith('s') && !(w.endsWith('ss') || w.endsWith('us') || w.endsWith('is') || w.endsWith('ys'))) {
    return w.substring(0, w.length - 1);
  }
  return w;
}

/// 词典释义里偶尔有转义残留（\r），去掉。
String cleanZh(String zh) => zh.replaceAll(r'\r', '').replaceAll(r'\n', '；').trim();

bool isHard(DictEntry info, int level) {
  final (threshold, easy) = levels[level] ?? levels[2]!;
  return info.rank > threshold && (info.tags & easy) == 0;
}

class GlossTerm {
  GlossTerm(this.text, this.zh, this.ipa, this.note, {this.personal = false});

  final String text, zh, ipa, note;
  final bool personal;
}

/// 术语表：[{en, zh, note, rel}]（HydroSpeak 的 glossary.json 格式）。
List<Map<String, dynamic>> parseGlossaryJson(String text) =>
    [for (final t in (jsonDecode(text) as Map<String, dynamic>)['terms'] as List) Map<String, dynamic>.from(t as Map)];

/// 多词术语的最长匹配。
class TermIndex {
  TermIndex(List<Map<String, dynamic>> glossary, {List<(String, String)> extra = const [], List<(String, String)> personal = const []}) {
    for (final g in glossary) {
      if (g['rel'] == true) continue; // 只是相关说法的别名不当译名用
      _add('${g['en'] ?? ''}', '${g['zh'] ?? ''}', '', '${g['note'] ?? ''}');
    }
    // LitDesk 术语表里的英文写法（中文规范名作释义）：只补充 HydroSpeak 术语表里没有的
    for (final (en, zh) in extra) {
      final k = _key(en);
      if (k.isNotEmpty && !terms.containsKey(k)) _add(en, zh, '', '');
    }
    for (final (en, zh) in personal) {
      _add(en, zh, '', '', personal: true);
    }
    maxLen = terms.keys.fold(1, (a, k) => k.split(' ').length > a ? k.split(' ').length : a);
  }

  final Map<String, GlossTerm> terms = {};
  int maxLen = 1;

  static String _key(String text) => [for (final m in tokenRe.allMatches(text)) normWord(m[0]!)].join(' ');

  void _add(String text, String zh, String ipa, String note, {bool personal = false}) {
    final k = _key(text);
    if (k.isEmpty || (zh.isEmpty && !personal)) return;
    final cur = terms[k];
    if (cur == null || personal) {
      terms[k] = GlossTerm(text.trim(), zh.isNotEmpty ? zh : (cur?.zh ?? ''), ipa.isNotEmpty ? ipa : (cur?.ipa ?? ''), note, personal: personal);
    }
  }

  /// 从第 i 个词开始的最长术语：(词数, 术语)；joinable(j) 表示第 j 和 j+1 个词之间只隔空格或连字符。
  (int, GlossTerm?) match(List<String> normed, int i, bool Function(int) joinable) {
    var top = normed.length - i;
    if (maxLen < top) top = maxLen;
    if (maxTermWords < top) top = maxTermWords;
    for (var n = top; n >= 1; n--) {
      if (n > 1) {
        var ok = true;
        for (var j = i; j < i + n - 1; j++) {
          if (!joinable(j)) {
            ok = false;
            break;
          }
        }
        if (!ok) continue;
      }
      final t = terms[normed.sublist(i, i + n).join(' ')];
      if (t != null) return (n, t);
    }
    return (0, null);
  }
}

/// 术语里至少有一个词不简单（或词典里没有）才值得标注；basin、rainfall 这类基础词不标。
bool termIsHard(String text, OfflineDictionary dic, int level) {
  for (final m in tokenRe.allMatches(text)) {
    final info = dic.lookup(m[0]!);
    if (info == null || isHard(info, level)) return true;
  }
  return false;
}

String termIpa(String text, OfflineDictionary dic) {
  final parts = <String>[];
  for (final m in tokenRe.allMatches(text)) {
    final e = dic.lookup(m[0]!);
    if (e == null || e.ipa.isEmpty) return '';
    parts.add(e.ipa);
  }
  return parts.join(' ');
}

String sentenceAt(String text, int pos) {
  var start = -1;
  for (final d in ['. ', '? ', '! ']) {
    final k = pos <= 0 ? -1 : text.lastIndexOf(d, pos - 1);
    if (k > start) start = k;
  }
  start = start < 0 ? 0 : start + 2;
  final ends = [for (final d in ['. ', '? ', '! ']) text.indexOf(d, pos)].where((x) => x >= 0).toList();
  final end = ends.isEmpty ? text.length : ends.reduce((a, b) => a < b ? a : b) + 1;
  final s = text.substring(start, end < start ? start : end).trim();
  return s.length <= 400 ? s : '${s.substring(0, 400)}…';
}

/// 例句好坏，越小越好：长度适中的完整句子最好；混进标题、作者列表、摘要/引言标题、邮箱网址的最差。
int exampleScore(String s) {
  var score = 0;
  final n = s.length;
  if (n < 40) score += 3;
  if (n > 260) score += 3 + (n - 260) ~/ 100;
  if (_frontMatterRe.hasMatch(s)) score += 4;
  if (_contactRe.hasMatch(s)) score += 5;
  final words = _wordRe.allMatches(s).length;
  if (words > 0 && ','.allMatches(s).length / words > 0.2) score += 3;
  if (!_sentenceEndRe.hasMatch(s)) score += 1;
  if (_lowerStartRe.hasMatch(s)) score += 1;
  return score;
}

final _frontMatterRe = RegExp(r'\b(Abstract|Keywords?|Introduction|Received|Accepted|Correspondence|Copyright|Highlights)\b');
final _contactRe = RegExp(r'@|https?://|doi\.org|©');
final _wordRe = RegExp('[A-Za-z]+');
final _sentenceEndRe = RegExp(r'[.?!]["”’)]?$');
final _lowerStartRe = RegExp('^[a-z]');

class Tok {
  Tok(this.text, this.start, this.end, this.initial);

  final String text;
  final int start, end;
  final bool initial;
}

/// [(原词, 起点, 终点, 是否句首)]。
List<Tok> tokenize(String text) {
  final out = <Tok>[];
  for (final m in tokenRe.allMatches(text)) {
    final before = text.substring(0, m.start).trimRight();
    final initial = before.isEmpty || '.!?:;(["“'.contains(before[before.length - 1]);
    out.add(Tok(m[0]!, m.start, m.end, initial));
  }
  return out;
}

bool _isUpper(String s) => s.toUpperCase() == s && s.toLowerCase() != s;

/// 单个词是否算“难词”：是的话返回词典信息（含原形 lemma）。
DictEntry? wordKey(String token, bool initial, OfflineDictionary dic, int level, Set<String> known) {
  final raw = cleanToken(token);
  final low = raw.toLowerCase();
  if (raw.length < 4 || raw.contains("'") || stopWords.contains(low) || extraStop.contains(low)) return null;
  if (_isUpper(raw) || RegExp(r'\d').hasMatch(raw)) return null; // 缩写、编号
  if (_isUpper(raw[0]) && !initial) return null; // 句中大写：人名、地名、机构
  final info = dic.lookup(raw);
  if (info == null || info.zh.isEmpty) return null;
  if (known.contains(info.lemma) || known.contains(info.word)) return null;
  return isHard(info, level) ? info : null;
}

/// 一段正文：text、PDF 页码（来自 md 或摘要时为 0）、段落序号。
class Para {
  const Para(this.text, {this.page = 0, this.i = 0});

  final String text;
  final int page, i;
}

/// 一个生词。字段与 LinkHub vocab 条目的 items 一致。
class WordItem {
  WordItem({
    required this.key,
    required this.kind,
    required this.text,
    required this.zh,
    required this.ipa,
    required this.rank,
    required this.forms,
    required this.count,
    required this.first,
    required this.page,
    required this.example,
    this.ref = 0,
    this.note = '',
  });

  final String key, kind, text, zh, ipa;
  final int rank;
  final List<String> forms;
  int count;
  final int first;

  /// 例句和它所在的页（同一个词出现多次时换成更像完整句子的那句）
  int page;
  String example;
  int ref;
  String note;

  /// 其他文献或其他位置的原句：{text, page, ref}
  final List<Map<String, Object>> examples = [];

  /// 出现在几篇文献里（合并多篇时用）
  final Set<int> papers = {};

  Map<String, Object?> toJson() => {
    'key': key,
    'kind': kind,
    'text': text,
    'zh': zh,
    'ipa': ipa,
    'rank': rank,
    'forms': forms,
    'count': count,
    'example': example,
    'page': page,
    'ref': ref,
    if (note.isNotEmpty) 'note': note,
    if (examples.isNotEmpty) 'examples': examples,
  };

  static WordItem fromJson(Map<String, dynamic> m) {
    final it = WordItem(
      key: '${m['key'] ?? ''}',
      kind: '${m['kind'] ?? 'word'}',
      text: '${m['text'] ?? ''}',
      zh: '${m['zh'] ?? ''}',
      ipa: '${m['ipa'] ?? ''}',
      rank: (m['rank'] as num?)?.toInt() ?? 0,
      forms: [for (final f in (m['forms'] as List?) ?? const []) '$f'],
      count: (m['count'] as num?)?.toInt() ?? 1,
      first: (m['first'] as num?)?.toInt() ?? 0,
      page: (m['page'] as num?)?.toInt() ?? 0,
      example: '${m['example'] ?? ''}',
      ref: (m['ref'] as num?)?.toInt() ?? 0,
      note: '${m['note'] ?? ''}',
    );
    for (final e in (m['examples'] as List?) ?? const []) {
      if (e is Map) it.examples.add({'text': '${e['text'] ?? ''}', 'page': (e['page'] as num?)?.toInt() ?? 0, 'ref': (e['ref'] as num?)?.toInt() ?? 0});
    }
    for (final x in (m['papers'] as List?) ?? const []) {
      if (x is num) it.papers.add(x.toInt());
    }
    if (it.papers.isEmpty) it.papers.add(it.ref);
    return it;
  }

  /// 存进 LitDesk 数据库时多存几项（第一次出现的段落、出现在哪几篇）。
  Map<String, Object?> toStore() => {...toJson(), 'first': first, 'papers': papers.toList()..sort()};
}

class WordSelector {
  WordSelector(this.dic, List<Map<String, dynamic>> glossary, {List<(String, String)> extraTerms = const []})
    : index = TermIndex(glossary, extra: extraTerms);

  final OfflineDictionary dic;
  final TermIndex index;

  /// 论文段落 → 生词列表（按第一次出现的位置排序）。
  List<WordItem> select(
    List<Para> paras, {
    int level = 2,
    bool terms = true,
    bool words = true,
    Set<String> known = const {},
    int maxItems = 300,
  }) {
    final found = <String, WordItem>{};
    void record(String key, String kind, String text, String zh, String ipa, int rank, String surface, Para p, int pos) {
      final it = found[key];
      if (it == null) {
        found[key] = WordItem(
          key: key,
          kind: kind,
          text: text,
          zh: cleanZh(zh),
          ipa: ipa,
          rank: rank,
          forms: [surface],
          count: 1,
          first: p.i,
          page: p.page,
          example: sentenceAt(p.text, pos),
        );
        return;
      }
      it.count++;
      if (!it.forms.contains(surface) && it.forms.length < 8) it.forms.add(surface);
      if (it.count <= 12) {
        final cand = sentenceAt(p.text, pos);
        if (cand != it.example && exampleScore(cand) < exampleScore(it.example)) {
          it.example = cand;
          it.page = p.page;
        }
      }
    }

    for (final p in paras) {
      final text = p.text;
      final toks = tokenize(text);
      final normed = [for (final t in toks) normWord(t.text)];
      bool joinable(int j) {
        final gap = text.substring(toks[j].end, toks[j + 1].start);
        return gap.replaceAll(RegExp(r'[ \-‐–]'), '').isEmpty && gap.length <= 3;
      }

      var i = 0;
      while (i < toks.length) {
        if (terms) {
          final (n, term) = index.match(normed, i, joinable);
          if (n > 0 && term != null) {
            final key = term.text.toLowerCase();
            if (!known.contains(key) && (term.personal || termIsHard(term.text, dic, level))) {
              final surface = text.substring(toks[i].start, toks[i + n - 1].end);
              record(key, 'term', term.text, term.zh, term.ipa.isNotEmpty ? term.ipa : termIpa(term.text, dic), 0, surface, p, toks[i].start);
            }
            i += n;
            continue;
          }
        }
        if (words) {
          final info = wordKey(toks[i].text, toks[i].initial, dic, level, known);
          if (info != null) record(info.lemma, 'word', info.lemma, info.zh, info.ipa, info.rank, toks[i].text, p, toks[i].start);
        }
        i++;
      }
    }
    final items = found.values.toList()..sort((a, b) => a.first != b.first ? a.first - b.first : a.key.compareTo(b.key));
    return items.length > maxItems ? items.sublist(0, maxItems) : items;
  }

  /// 多篇文献的生词合并成一张表：同一个词只留一条，次数相加，别的文献里的原句放进 examples（最多 3 句）。
  /// 单篇时保持第一次出现的顺序；多篇时出现在越多篇里的越靠前。
  static List<WordItem> merge(List<List<WordItem>> perPaper) {
    final out = <String, WordItem>{};
    for (var r = 0; r < perPaper.length; r++) {
      for (final it in perPaper[r]) {
        final cur = out[it.key];
        if (cur == null) {
          it.ref = r;
          it.papers.add(r);
          out[it.key] = it;
          continue;
        }
        cur.count += it.count;
        cur.papers.add(r);
        for (final f in it.forms) {
          if (!cur.forms.contains(f) && cur.forms.length < 8) cur.forms.add(f);
        }
        if (it.example.isNotEmpty && it.example != cur.example) {
          if (exampleScore(it.example) < exampleScore(cur.example)) {
            // 这篇的原句更好：换成主例句，原来的放进 examples
            if (cur.example.isNotEmpty && cur.examples.length < 3) cur.examples.add({'text': cur.example, 'page': cur.page, 'ref': cur.ref});
            cur.example = it.example;
            cur.page = it.page;
            cur.ref = r;
          } else if (cur.examples.length < 3) {
            cur.examples.add({'text': it.example, 'page': it.page, 'ref': r});
          }
        }
      }
    }
    final items = out.values.toList();
    if (perPaper.length > 1) {
      items.sort((a, b) {
        if (a.papers.length != b.papers.length) return b.papers.length - a.papers.length;
        if (a.count != b.count) return b.count - a.count;
        return a.key.compareTo(b.key);
      });
    }
    return items;
  }
}
