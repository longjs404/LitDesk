import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// 通用小工具：JSON 取值、时间、哈希、规整文本。

Map<String, dynamic> asMap(Object? v) {
  if (v is Map<String, dynamic>) return v;
  if (v is Map) return v.map((k, e) => MapEntry('$k', e));
  if (v is String && v.trim().startsWith('{')) {
    try {
      return asMap(jsonDecode(v));
    } catch (_) {}
  }
  return <String, dynamic>{};
}

List<dynamic> asList(Object? v) {
  if (v is List) return v;
  if (v is String && v.trim().startsWith('[')) {
    try {
      final d = jsonDecode(v);
      if (d is List) return d;
    } catch (_) {}
  }
  return const [];
}

String asStr(Object? v) => v == null ? '' : (v is String ? v : '$v');

int? asInt(Object? v) {
  if (v == null) return null;
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse('$v'.trim());
}

double? asDouble(Object? v) {
  if (v == null) return null;
  if (v is num) return v.toDouble();
  return double.tryParse('$v'.trim());
}

List<String> strList(Object? v) => [for (final e in asList(v)) asStr(e)];

String nowIso() => DateTime.now().toIso8601String().substring(0, 19);

String sha1Hex(String s) => sha1.convert(utf8.encode(s)).toString();

String jsonStr(Object? v) => jsonEncode(v);

/// 近似 NFKC：全角 ASCII 转半角、全角空格转空格、上标 ²³ 转数字，再转小写（逐字对应，长度不变）。
String normalize(String s) {
  if (s.isEmpty) return s;
  final b = StringBuffer();
  for (final r in s.runes) {
    if (r >= 0xFF01 && r <= 0xFF5E) {
      b.writeCharCode(r - 0xFEE0);
    } else if (r == 0x3000) {
      b.write(' ');
    } else if (r == 0x00B2) {
      b.write('2');
    } else if (r == 0x00B3) {
      b.write('3');
    } else {
      b.writeCharCode(r);
    }
  }
  return b.toString().toLowerCase();
}

final _cjkRe = RegExp(r'[㐀-䶿一-鿿豈-﫿]');

bool hasCjk(String s) => _cjkRe.hasMatch(s);

/// 去掉标点空白后只留字母数字和汉字，用于比较标题、指纹。
String normKey(String s) => normalize(s).replaceAll(RegExp(r'[^0-9a-z一-鿿]+'), '');

/// 两段文字的相似度（0~1），近似 difflib.SequenceMatcher.ratio：2*LCS 子序列长度/(总长)。
double seqRatio(String a, String b) {
  if (a.isEmpty && b.isEmpty) return 1;
  if (a.isEmpty || b.isEmpty) return 0;
  // 长文本只比较前 400 个字符，避免 O(n*m) 太慢
  final x = a.length > 400 ? a.substring(0, 400) : a;
  final y = b.length > 400 ? b.substring(0, 400) : b;
  var prev = List<int>.filled(y.length + 1, 0);
  var cur = List<int>.filled(y.length + 1, 0);
  for (var i = 1; i <= x.length; i++) {
    for (var j = 1; j <= y.length; j++) {
      cur[j] = x.codeUnitAt(i - 1) == y.codeUnitAt(j - 1) ? prev[j - 1] + 1 : max(prev[j], cur[j - 1]);
    }
    final t = prev;
    prev = cur;
    cur = t;
  }
  return 2 * prev[y.length] / (x.length + y.length);
}

/// 最长公共子串长度（引文核对用）。
int longestCommonSubstring(String a, String b) => longestCommonSubstringAt(a, b).$1;

/// 最长公共片段：返回（长度，在 a 中的结束位置）。
(int, int) longestCommonSubstringAt(String a, String b) {
  if (a.isEmpty || b.isEmpty) return (0, 0);
  var best = 0, bestEnd = 0;
  var prev = List<int>.filled(b.length + 1, 0);
  var cur = List<int>.filled(b.length + 1, 0);
  for (var i = 1; i <= a.length; i++) {
    final ca = a.codeUnitAt(i - 1);
    for (var j = 1; j <= b.length; j++) {
      if (ca == b.codeUnitAt(j - 1)) {
        final v = prev[j - 1] + 1;
        cur[j] = v;
        if (v > best) {
          best = v;
          bestEnd = i;
        }
      } else {
        cur[j] = 0;
      }
    }
    final t = prev;
    prev = cur;
    cur = t;
  }
  return (best, bestEnd);
}

/// a 中有多少字符能在 b 里找到（反复取最长公共片段，片段短于 minLen 不算）。
int coveredChars(String a, String b, {int minLen = 6}) {
  if (a.length < minLen) return 0;
  final (len, end) = longestCommonSubstringAt(a, b);
  if (len < minLen) return 0;
  final start = end - len;
  return len + coveredChars(a.substring(0, start), b, minLen: minLen) + coveredChars(a.substring(end), b, minLen: minLen);
}

/// 标题相似度：短标题完整包含在长标题里算完全相同，否则看序列相似度。
double titleSim(String a, String b) {
  final x = normKey(a), y = normKey(b);
  if (x.isEmpty || y.isEmpty) return 0;
  final short = x.length <= y.length ? x : y;
  final long = x.length <= y.length ? y : x;
  if (short.length >= 15 && long.contains(short)) return 1;
  return seqRatio(x, y);
}

String clip(String s, int n) => s.length <= n ? s : '${s.substring(0, n)}…';

String plural(int n, String unit) => '$n $unit';

/// 第一作者的姓（“Chen, Deliang” → “Chen”；“Deliang Chen” → “Chen”）。
String surnameOf(String author) {
  final a = author.trim();
  if (a.isEmpty) return '';
  if (a.contains(',')) return a.split(',').first.trim();
  if (hasCjk(a)) return a;
  final parts = a.split(RegExp(r'\s+'));
  return parts.last;
}
