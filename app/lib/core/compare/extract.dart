import 'dart:math';

import '../glossary.dart';
import '../tokenize.dart';
import '../util.dart';
import 'texts.dart';

/// 不调用模型的规则提取：研究时段、时空分辨率、评价指标数值、趋势，以及词表术语。

class Found {
  Found(this.text, this.chunk, this.start, this.end, {this.sentence = ''});

  final String text;
  final TextChunk chunk;
  final int start, end;
  final String sentence;
}

/// 取出命中位置所在的句子。
String sentenceAt(String text, int start, int end) {
  var a = start, b = end;
  final stops = RegExp(r'[。！？!?；;\n]');
  while (a > 0 && !stops.hasMatch(text[a - 1]) && !(text[a - 1] == '.' && a < text.length && text[a] == ' ')) {
    a--;
  }
  while (b < text.length && !stops.hasMatch(text[b]) && !(text[b] == '.' && (b + 1 >= text.length || text[b + 1] == ' '))) {
    b++;
  }
  if (b < text.length) b++;
  return text.substring(a, b).trim();
}

// ------------------------------------------------------------------ 研究时段
final periodRe = RegExp(r'((?:19|20)\d{2})\s*(?:–|—|-|~|～|至|到|to|and)\s*((?:19|20)\d{2})');

class Period {
  Period(this.start, this.end, this.count, this.found);

  final int start, end;
  int count;
  final List<Found> found;

  String get label => '$start–$end';
}

List<Period> extractPeriods(PaperTexts t) {
  final byKey = <String, Period>{};
  for (final c in t.scanChunks) {
    for (final m in periodRe.allMatches(c.text)) {
      final a = int.parse(m.group(1)!), b = int.parse(m.group(2)!);
      if (a >= b || b - a > 200) continue;
      // “2010 to 2020 年雨量站”算；参考文献里的“2019–2020”这类出版年份不在扫描范围
      final k = '$a-$b';
      final per = byKey.putIfAbsent(k, () => Period(a, b, 0, []));
      per.count++;
      per.found.add(Found(m.group(0)!, c, m.start, m.end, sentence: sentenceAt(c.text, m.start, m.end)));
    }
  }
  final list = byKey.values.toList()..sort((x, y) => y.count != x.count ? y.count - x.count : (y.end - y.start) - (x.end - x.start));
  return list;
}

// ------------------------------------------------------------------ 时空分辨率
final resRe = RegExp(
  r'(?<![\d.,])(?<!\d\s)(\d+(?:\.\d+)?\s*(?:°|º|degrees?|km|公里|千米|m(?![a-z²])|arc-?min(?:ute)?s?)(?:\s*[×x]\s*\d+(?:\.\d+)?\s*(?:°|º|km|m))?)(?!\s*[NSEWnsew](?![a-z]))(?!\s*[–—-]\s*\d)',
  caseSensitive: false,
);
const timeWords = [
  ('hourly', '逐时'), ('sub-daily', '次日'), ('daily', '逐日'), ('monthly', '逐月'), ('annual', '逐年'), //
  ('逐时', '逐时'), ('逐日', '逐日'), ('日尺度', '逐日'), ('逐月', '逐月'), ('月尺度', '逐月'), ('年尺度', '逐年'),
];

class Resolution {
  Resolution(this.spatial, this.temporal, this.found);

  final List<String> spatial;
  final List<String> temporal;
  final List<Found> found;

  String get label => [...spatial, ...temporal].join('，');
}

/// 分辨率写法统一：公里、千米写成 km，数字和 km、m 之间空一格，度数不空格。
String _resDisplay(String v) {
  var s = v.replaceAll('公里', 'km').replaceAll('千米', 'km').replaceAll('º', '°').toLowerCase();
  s = s.replaceAllMapped(RegExp(r'^(\d+(?:\.\d+)?)\s*degrees?$'), (m) => '${m[1]}°');
  s = s.replaceAllMapped(RegExp(r'(\d)(km|m)\b'), (m) => '${m[1]} ${m[2]}');
  s = s.replaceAllMapped(RegExp(r'(\d)[×x](\d)'), (m) => '${m[1]} × ${m[2]}');
  return s;
}

Resolution extractResolution(PaperTexts t) {
  final counts = <String, int>{};
  final found = <Found>[];
  final time = <String>[];
  final timeFound = <Found>[];
  for (final c in t.scanChunks) {
    for (final m in resRe.allMatches(c.text)) {
      final v = m.group(1)!.replaceAll(RegExp(r'\s+'), '');
      // 海拔（4500 m）、长度（10 cm）不是分辨率：只认“°”“km”，以及明确写了 resolution/分辨率 的“m”
      final ctx = c.text.substring(max(0, m.start - 40), min(c.text.length, m.end + 30)).toLowerCase();
      final isDeg = v.contains('°') || v.contains('º') || v.contains('degree') || v.contains('arc');
      final isKm = v.contains('km') || v.contains('公里') || v.contains('千米');
      final mentionsRes = RegExp(r'resolution|分辨率|grid|格网|网格').hasMatch(ctx);
      final spatialCtx = RegExp(r'downscal|降尺度|spatial|空间|pixel|像元|数据集|dataset|product|产品').hasMatch(ctx);
      if (!(isDeg || (isKm && (mentionsRes || spatialCtx || ctx.contains('（') || ctx.contains('('))) || mentionsRes)) continue;
      if (RegExp(r'海拔|elevation|altitude|above sea|距离|distance|buffer|缓冲|radius|半径|长度|length|area of|面积').hasMatch(ctx)) continue;
      final key = _resDisplay(v);
      counts[key] = (counts[key] ?? 0) + 1;
      found.add(Found(m.group(0)!, c, m.start, m.end, sentence: sentenceAt(c.text, m.start, m.end)));
    }
    final low = c.text.toLowerCase();
    for (final (en, zh) in timeWords) {
      final at = low.indexOf(en);
      if (at < 0 || time.contains(zh)) continue;
      time.add(zh);
      timeFound.add(Found(c.text.substring(at, at + en.length), c, at, at + en.length, sentence: sentenceAt(c.text, at, at + en.length)));
    }
  }
  final spatial = (counts.entries.toList()..sort((a, b) => b.value - a.value)).map((e) => e.key).take(3).toList();
  // 依据：先放空间分辨率的原句，没有的话放时间尺度的原句
  return Resolution(spatial, time.take(3).toList(), [...found, ...timeFound]);
}

// ------------------------------------------------------------------ 评价指标
class MetricDef {
  const MetricDef(this.key, this.pattern, {this.higherBetter});

  final String key;
  final String pattern;
  final bool? higherBetter;
}

const metricDefs = [
  MetricDef('NSE', r'NSE|Nash[\s–-]*Sutcliffe(?:\s+efficiency)?(?:\s+coefficient)?|纳什效率系数|纳什系数|纳什效率', higherBetter: true),
  MetricDef('KGE', r'KGE|Kling[\s–-]*Gupta(?:\s+efficiency)?', higherBetter: true),
  MetricDef('R²', r'R\s*\^?\s*2(?![\d.])|R²|coefficient of determination|决定系数', higherBetter: true),
  MetricDef('CC', r'CC|correlation coefficients?|Pearson(?:’s|\x27s)? (?:r|correlation)|相关系数', higherBetter: true),
  MetricDef('RMSE', r'RMSE|root[\s-]*mean[\s-]*squared?[\s-]*error|均方根误差', higherBetter: false),
  MetricDef('MAE', r'MAE|mean absolute error|平均绝对误差', higherBetter: false),
  MetricDef('Bias', r'PBIAS|relative bias|percent bias|bias|相对偏差|偏差'),
  MetricDef('POD', r'POD|probability of detection|命中率', higherBetter: true),
  MetricDef('FAR', r'FAR|false alarm ratio|空报率', higherBetter: false),
  MetricDef('CSI', r'CSI|critical success index|临界成功指数', higherBetter: true),
];

class MetricValue {
  MetricValue(this.metric, this.value, this.unit, this.raw, this.found, {this.from});

  final String metric;
  final double value;
  final double? from; // “从 0.71 提高到 0.82”里的 0.71
  final String unit;
  final String raw;
  final Found found;

  String get display {
    final v = _fmt(value);
    final u = unit.isEmpty ? '' : (unit == '%' ? '%' : ' $unit');
    return from != null ? '${_fmt(from!)}→$v$u' : '$v$u';
  }
}

String _fmt(double v) => v == v.roundToDouble() && v.abs() >= 10 ? v.toStringAsFixed(0) : '$v';

double? _num(String s) => double.tryParse(s.replaceAll('−', '-').replaceAll('＋', '+').replaceAll('+', ''));

final _unitRe = r'(%|mm\s*/\s*d(?:ay)?|mm\s*d-1|mm\s*/\s*(?:yr|year|a)|mm\s*/\s*decade|mm|°C|℃|K|m3/s|m³/s|W/m2)?';

List<MetricValue> extractMetrics(PaperTexts t) {
  final out = <MetricValue>[];
  final seen = <String>{};
  final num = r'([+\-−]?\d+(?:\.\d+)?)';
  for (final def in metricDefs) {
    final re = RegExp(
      '(?<![A-Za-z])(?:${def.pattern})(?![A-Za-z])(?:\\s*[（(][^）)]{1,12}[）)])?'
      '(?:\\s*(?:values?|scores?|值))?\\s*'
      '(?:=|:|：|为|是|of|is|was|were|reached|达到|约|about|around|approximately|of about|by|in)?\\s*'
      '(?:(?:increas(?:ed|ing)|improv(?:ed|ing)|rose|提高|增加|从)\\s*(?:from\\s*)?$num\\s*(?:to|到|提高到|增加到)\\s*)?'
      '$num\\s*$_unitRe',
      caseSensitive: def.key == 'CC' || def.key == 'FAR' || def.key == 'POD' || def.key == 'CSI' || def.key == 'MAE' ? true : false,
    );
    for (final c in t.scanChunks) {
      for (final m in re.allMatches(c.text)) {
        final v = _num(m.group(2)!);
        if (v == null) continue;
        final from = m.group(1) == null ? null : _num(m.group(1)!);
        var unit = (m.group(3) ?? '').replaceAll(RegExp(r'\s+'), '').replaceAll('℃', '°C');
        // 过滤：效率系数在 -10~1 之间；相关系数在 -1~1；“bias”后面跟年份之类的数字不算
        if (['NSE', 'KGE'].contains(def.key) && (v > 1 || v < -10)) continue;
        if (['CC', 'R²', 'POD', 'FAR', 'CSI'].contains(def.key) && (v.abs() > 1 || unit.isNotEmpty)) continue;
        if (def.key == 'Bias' && unit.isEmpty && v.abs() > 5) continue;
        if (v >= 1900 && v <= 2100 && v == v.roundToDouble()) continue;
        final key = '${def.key}|$v|${from ?? ''}|${c.id}';
        if (!seen.add(key)) continue;
        out.add(MetricValue(def.key, v, unit, m.group(0)!, Found(m.group(0)!, c, m.start, m.end, sentence: sentenceAt(c.text, m.start, m.end)), from: from));
      }
    }
  }
  return out;
}

// ------------------------------------------------------------------ 趋势
class TrendValue {
  TrendValue(this.value, this.unit, this.per, this.found);

  final double value;
  final String unit, per;
  final Found found;

  String get display => '${_fmt(value)} $unit/$per';
}

List<TrendValue> extractTrends(PaperTexts t) {
  final out = <TrendValue>[];
  final seen = <String>{};
  final en = RegExp(
    r'([+\-−]?\d+(?:\.\d+)?)\s*(mm|°C|℃|K|%|m)\s*(?:/|per|\s)\s*(decade|10\s*(?:a|yr|years?)|yr|year|a)\b',
    caseSensitive: false,
  );
  final zh = RegExp(r'每(十|10)年(增加|减少|上升|下降|升高|降低)(?:约)?\s*([\d.]+)\s*(mm|°C|℃|%)');
  for (final c in t.scanChunks) {
    for (final m in en.allMatches(c.text)) {
      final v = _num(m.group(1)!);
      if (v == null) continue;
      var per = m.group(3)!.toLowerCase();
      per = per.startsWith('dec') || per.startsWith('10') ? '10a' : 'a';
      final tv = TrendValue(v, m.group(2)!.replaceAll('℃', '°C'), per, Found(m.group(0)!, c, m.start, m.end, sentence: sentenceAt(c.text, m.start, m.end)));
      if (seen.add(tv.display)) out.add(tv);
    }
    for (final m in zh.allMatches(c.text)) {
      final v = _num(m.group(3)!);
      if (v == null) continue;
      final sign = (m.group(2) == '减少' || m.group(2) == '下降' || m.group(2) == '降低') ? -1 : 1;
      final tv = TrendValue(sign * v, m.group(4)!.replaceAll('℃', '°C'), '10a', Found(m.group(0)!, c, m.start, m.end, sentence: sentenceAt(c.text, m.start, m.end)));
      if (seen.add(tv.display)) out.add(tv);
    }
  }
  return out;
}

// ------------------------------------------------------------------ 词表术语
class TermHit {
  TermHit(this.term, this.count, this.found);

  final Term term;
  int count;
  final List<Found> found;

  /// 原文里实际出现的写法（例如“再分析”在原文里写的是 ERA5）
  final Set<String> surfaces = {};

  /// 显示用：规范词，后面括注原文写法，如“再分析（ERA5、ERA5-Land）”。
  String get display {
    final other = [for (final s in surfaces) if (normalize(s) != normalize(term.term)) s];
    return other.isEmpty ? term.term : '${term.term}（${other.take(3).join('、')}）';
  }
}

class _VariantMatcher {
  _VariantMatcher(this.term, this.variants) : res = [for (final v in variants) (normalize(v), variantRegex(v))];

  final Term term;
  final List<String> variants;
  final List<(String, RegExp)> res;
}

/// 词表匹配器（缓存，避免每次重建 365 个术语的正则）。
class TermScanner {
  TermScanner(this.vocab)
    : _matchers = [
        for (final t in vocab.terms.values)
          _VariantMatcher(t, [t.term, ...t.aliases.where((a) => !isShortAbbr(a))]),
      ];

  final Vocab vocab;
  final List<_VariantMatcher> _matchers;

  /// 一篇文献里出现了哪些术语（可只看某些类别），按出现次数排序。
  List<TermHit> scan(PaperTexts t, {Set<String>? kinds, int maxFoundPerTerm = 3, bool dropParents = true}) {
    final hits = <int, TermHit>{};
    final normTexts = [for (final c in t.scanChunks) (c, normalize(c.text))];
    for (final m in _matchers) {
      if (kinds != null && !kinds.contains(m.term.kind)) continue;
      for (final (c, hay) in normTexts) {
        for (final (plain, re) in m.res) {
          if (plain.length < 2 || !hay.contains(plain.split(RegExp(r'[\s\-–—_/]+')).first)) continue;
          for (final x in re.allMatches(hay)) {
            final h = hits.putIfAbsent(m.term.id, () => TermHit(m.term, 0, []));
            h.count++;
            if (h.surfaces.length < 6) {
              final surface = c.text.substring(x.start, min(x.end, c.text.length)).trim();
              if (!h.surfaces.any((e) => normalize(e) == normalize(surface))) h.surfaces.add(surface);
            }
            if (h.found.length < maxFoundPerTerm) {
              h.found.add(Found(c.text.substring(x.start, min(x.end, c.text.length)), c, x.start, x.end, sentence: sentenceAt(c.text, x.start, x.end)));
            }
          }
        }
      }
    }
    final list = hits.values.toList()..sort((a, b) => b.count != a.count ? b.count - a.count : a.term.term.compareTo(b.term.term));
    if (!dropParents) return list;
    // 去掉被更具体的术语包含的上位概念（同时有“冻土”和“多年冻土”时只留后者）
    final names = [for (final h in list) h.term.term];
    return [
      for (final h in list)
        if (!names.any((n) => n != h.term.term && n.contains(h.term.term) && hasCjk(n))) h,
    ];
  }
}
