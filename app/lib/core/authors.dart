import 'dart:convert';

import 'db.dart';
import 'util.dart';

/// 作者：姓名写法的规整与归并、通讯作者识别、作者汇总。
///
/// EndNote 题录里没有专门的“通讯作者”字段。这里按可靠程度依次从这些地方找：
///   user          用户在本软件里手工指定
///   endnote       EndNote 的 Author Address 字段里明确标了 (corresponding author) / (通讯作者)
///   md            md 要点“文章基本信息”里的“通讯作者”一行
///   pdf           PDF 首尾页里 “Correspondence to / Corresponding author / 通讯作者” 之类的语句（规则识别）
///   endnote_email Author Address 里的邮箱与某位作者的姓名对得上（把握最小）
/// 后四种都是识别结果，不是题录事实，界面上标明依据，可以人工改正。找不到就是“未识别”，不猜。

final _cjk = RegExp(r'[㐀-鿿豈-﫿]');
final emailRe = RegExp(r'[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}');
final _letterRe = RegExp(r'\p{L}', unicode: true);

const pinyinSurnames = {
  'wang', 'li', 'zhang', 'liu', 'chen', 'yang', 'huang', 'zhao', 'wu', 'zhou', 'xu', 'sun', 'ma', 'zhu', 'hu', 'guo', //
  'he', 'gao', 'lin', 'luo', 'zheng', 'liang', 'xie', 'song', 'tang', 'han', 'feng', 'deng', 'cao', 'peng', 'zeng', //
  'xiao', 'tian', 'dong', 'pan', 'yuan', 'jiang', 'cai', 'jia', 'ding', 'wei', 'xue', 'ye', 'yan', 'su', 'lu', 'du', //
  'dai', 'xia', 'zhong', 'ren', 'shi', 'yao', 'tan', 'liao', 'zou', 'xiong', 'jin', 'hao', 'kong', 'bai', 'cui', //
  'kang', 'mao', 'qiu', 'qin', 'gu', 'hou', 'shao', 'meng', 'long', 'wan', 'duan', 'qian', 'yin', 'chang', 'qiao', //
  'lai', 'gong', 'wen', 'pang', 'fan', 'lan', 'shen', 'niu', 'yu', 'fu', 'cheng', 'bao', 'ji', 'shu', 'qi', 'tao', //
  'ning', 'mu', 'nie', 'ouyang',
};

const basisNames = {
  'user': '人工指定',
  'endnote': 'EndNote 作者地址字段',
  'md': 'md 要点',
  'pdf': 'PDF 首尾页（规则识别）',
  'endnote_email': '作者地址里的邮箱（推测）',
};

bool _isCjk(String s) => _cjk.hasMatch(s);

const _fold = {
  'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', 'ā': 'a', 'ă': 'a', 'ą': 'a', 'ǎ': 'a', //
  'ç': 'c', 'ć': 'c', 'č': 'c', 'ĉ': 'c', 'ď': 'd', 'đ': 'd', 'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e', 'ē': 'e', //
  'ė': 'e', 'ę': 'e', 'ě': 'e', 'ğ': 'g', 'ģ': 'g', 'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i', 'ī': 'i', 'į': 'i', //
  'ı': 'i', 'ǐ': 'i', 'ķ': 'k', 'ł': 'l', 'ľ': 'l', 'ĺ': 'l', 'ļ': 'l', 'ñ': 'n', 'ń': 'n', 'ň': 'n', 'ņ': 'n', //
  'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', 'ø': 'o', 'ō': 'o', 'ő': 'o', 'ǒ': 'o', 'ŕ': 'r', 'ř': 'r', //
  'ś': 's', 'š': 's', 'ş': 's', 'ș': 's', 'ß': 'ss', 'ť': 't', 'ţ': 't', 'ț': 't', 'ù': 'u', 'ú': 'u', 'û': 'u', //
  'ü': 'u', 'ū': 'u', 'ů': 'u', 'ű': 'u', 'ų': 'u', 'ǔ': 'u', 'ǘ': 'u', 'ǚ': 'u', 'ǜ': 'u', 'ý': 'y', 'ÿ': 'y', //
  'ź': 'z', 'ż': 'z', 'ž': 'z', 'æ': 'ae', 'œ': 'oe', 'þ': 'th', 'ð': 'd',
};

/// 小写并去掉重音（Müller → muller），长度可能变（ß → ss）。
String foldLower(String s) {
  final b = StringBuffer();
  for (final ch in s.toLowerCase().split('')) {
    b.write(_fold[ch] ?? ch);
  }
  return b.toString();
}

/// 只留字母（小写、去重音）：'De-Liang' → 'deliang'。
String nameLetters(String s) => foldLower(s).split('').where((c) => _letterRe.hasMatch(c)).join();

/// 全角字母数字转半角、连字转普通字母，不改大小写（近似 NFKC）。
String nfkcLite(String s) {
  final b = StringBuffer();
  for (final r in s.runes) {
    if (r >= 0xFF01 && r <= 0xFF5E) {
      b.writeCharCode(r - 0xFEE0);
    } else if (r == 0x3000) {
      b.write(' ');
    } else if (r == 0xFB01) {
      b.write('fi');
    } else if (r == 0xFB02) {
      b.write('fl');
    } else {
      b.writeCharCode(r);
    }
  }
  return b.toString();
}

bool _isUpper(String s) => s.toUpperCase() == s && s.toLowerCase() != s;

String _title(String s) => s.replaceAllMapped(
  RegExp(r'\p{L}+', unicode: true),
  (m) => m[0]!.substring(0, 1).toUpperCase() + m[0]!.substring(1).toLowerCase(),
);

class ParsedName {
  const ParsedName(this.surname, this.given, this.display);

  final String surname, given, display;
}

/// 原始写法 → (姓, 名, 规范显示)。中文姓名整体作为姓。
ParsedName parseName(String raw) {
  var s = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
  s = s.replaceAll(RegExp(r'^[,;，；]+|[,;，；]+$'), '').trim();
  if (s.isEmpty) return const ParsedName('', '', '');
  if (_isCjk(s)) {
    s = s.replaceAll(RegExp(r'[\s,，]+'), '');
    return ParsedName(s, '', s);
  }
  String surname, given;
  final comma = s.indexOf(',');
  if (comma >= 0) {
    surname = s.substring(0, comma).trim();
    given = s.substring(comma + 1).trim();
  } else {
    final toks = s.split(' ');
    var lead = 0;
    while (lead < toks.length - 1 && RegExp(r'^[A-Za-z]\.?$').hasMatch(toks[lead])) {
      lead++;
    }
    if (lead >= 2 && lead < toks.length) {
      // “L. I. U. Yingshi”：被拆开的大写姓
      surname = _title(toks.sublist(0, lead).map((t) => t.replaceAll('.', '')).join());
      given = toks.sublist(lead).join(' ');
    } else if (toks.length == 1) {
      surname = toks[0];
      given = '';
    } else if (_isUpper(toks.last) && toks.last.length > 1 && !_isUpper(toks.first)) {
      // “TanDong YAO”
      surname = toks.last;
      given = toks.sublist(0, toks.length - 1).join(' ');
    } else if (_isUpper(toks.first) && toks.first.length > 1 && !_isUpper(toks.last)) {
      // “YAO Tandong”
      surname = toks.first;
      given = toks.sublist(1).join(' ');
    } else if (pinyinSurnames.contains(toks.first.toLowerCase()) && !pinyinSurnames.contains(toks.last.toLowerCase())) {
      // “Zhang Fei”
      surname = toks.first;
      given = toks.sublist(1).join(' ');
    } else {
      // “Deliang Chen”
      surname = toks.last;
      given = toks.sublist(0, toks.length - 1).join(' ');
    }
  }
  if (_isUpper(surname) && surname.length > 1) surname = _title(surname);
  return ParsedName(surname, given, given.isEmpty ? surname : '$surname, $given');
}

/// 归并用的键：姓 + 去掉标点空格的名。'Chen, Deliang'、'Deliang Chen'、'DeLiang CHEN' 得到同一个键。
String nameKey(String raw) {
  final n = parseName(raw);
  if (n.surname.isEmpty) return '';
  if (_isCjk(n.surname)) return n.surname;
  return '${nameLetters(n.surname)}|${nameLetters(n.given)}';
}

/// (是否只有缩写, 各部分首字母)。'W. W.' → (true, 'ww')；'Walter W.' → (false, 'ww')；'PDA' → (true, 'pda')。
(bool, String) nameInitials(String given) {
  final toks = given.split(RegExp(r'[\s.\-]+')).where((t) => t.isNotEmpty).toList();
  if (toks.isEmpty) return (true, '');
  final single = toks.length == 1 && _isUpper(toks[0]) && toks[0].length <= 4;
  final only = toks.every((t) => t.length == 1) || single;
  if (single) return (only, toks[0].toLowerCase());
  return (only, toks.map((t) => t[0].toLowerCase()).join());
}

// ------------------------------------------------------------------ 在一段文字里找出提到了哪几位作者
List<String> matchAuthors(String fragment, List<String> authors) {
  final frag = nfkcLite(fragment);
  final low = foldLower(frag);
  final cleaned = low.replaceAll(RegExp(r'[^a-z\s,.\-()@]'), ' ');
  final bySurname = <String, List<(String, String, String)>>{};
  for (final a in authors) {
    final n = parseName(a);
    final key = _isCjk(n.surname) ? n.surname : nameLetters(n.surname);
    bySurname.putIfAbsent(key, () => []).add((a, n.surname, n.given));
  }
  final hits = <(int, String)>{};
  for (final e in bySurname.entries) {
    final key = e.key, group = e.value;
    if (key.isEmpty) continue;
    if (_isCjk(key)) {
      final i = frag.indexOf(key);
      if (i >= 0) hits.add((i, group.first.$1));
      continue;
    }
    if (key.length < 2) continue;
    final m = RegExp('(?<![a-z])${RegExp.escape(key)}(?![a-z])').firstMatch(cleaned);
    if (m == null) continue;
    if (group.length == 1) {
      hits.add((m.start, group.first.$1));
      continue;
    }
    // 同姓多人：看姓旁边的名或首字母
    final near = low.substring(m.start - 25 < 0 ? 0 : m.start - 25, m.end + 12 > low.length ? low.length : m.end + 12);
    for (final (a, _, gv) in group) {
      final ini = nameInitials(gv).$2;
      final g = nameLetters(gv);
      var ok = g.length > 2 && nameLetters(near).contains(g);
      if (!ok && ini.isNotEmpty) {
        final iniPat = ini.split('').map(RegExp.escape).join(r'[\s.\-]*');
        final k = RegExp.escape(key);
        ok = RegExp('(?<![a-z])$iniPat[\\s.]*$k|$k,?\\s*$iniPat(?![a-z])').hasMatch(near);
      }
      if (ok) hits.add((m.start, a));
    }
  }
  final sorted = hits.toList()..sort((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : a.$2.compareTo(b.$2));
  final out = <String>[];
  for (final h in sorted) {
    if (!out.contains(h.$2)) out.add(h.$2);
  }
  return out;
}

List<String> _byEmail(String text, List<String> authors) {
  final out = <String>[];
  for (final m in emailRe.allMatches(text)) {
    final local = nameLetters(m[0]!.split('@').first);
    final best = <(int, String)>[];
    for (final a in authors) {
      final n = parseName(a);
      if (_isCjk(n.surname)) continue;
      final s = nameLetters(n.surname), g = nameLetters(n.given);
      if (s.length >= 3 && local.contains(s)) {
        final strong = g.isNotEmpty &&
            (local.contains(g.substring(0, g.length < 3 ? g.length : 3)) || local.startsWith(g[0]) || local.endsWith(g[0]));
        best.add((strong ? 2 : 1, a));
      }
    }
    if (best.isEmpty) continue;
    final top = best.map((b) => b.$1).reduce((x, y) => x > y ? x : y);
    final cands = [for (final b in best) if (b.$1 == top) b.$2];
    if (cands.length == 1 && !out.contains(cands.first)) out.add(cands.first);
  }
  return out;
}

class CorrResult {
  const CorrResult(this.names, this.basis, this.evidence);

  static const none = CorrResult([], '', '');

  final List<String> names;
  final String basis, evidence;

  bool get found => names.isNotEmpty;
}

final _addrMarkRe = RegExp(r'[\(（]\s*(?:通讯作者|通信作者|corresponding author|reprint author)\s*[\)）]', caseSensitive: false);
final _pdfCues = [
  RegExp(r'correspondence\s+(?:and\s+requests\s+for\s+materials\s+)?should\s+be\s+addressed\s+to\s*:?\s*(.{3,220})',
      caseSensitive: false, dotAll: true),
  RegExp(r'correspondence\s+to\s*:?\s*(.{3,220})', caseSensitive: false, dotAll: true),
  RegExp(r'correspondence\s*:\s*(.{3,220})', caseSensitive: false, dotAll: true),
  RegExp(r'(?:\*|∗|⁎)?\s*corresponding\s+authors?\b\s*(?:at|:|\.|,)?\s*(.{0,260})', caseSensitive: false, dotAll: true),
  RegExp(r'通[讯信]\s*作\s*者\s*(?:简介)?\s*[:：]?\s*(.{2,80})', caseSensitive: false, dotAll: true),
  RegExp(r'(?:^|\n)\s*[*∗⁎✉]\s*e-?mails?\s*:?\s*(.{3,200})', caseSensitive: false, dotAll: true),
];
final _notNameRe = RegExp(r'^\s*,?\s*(?:up)?on\b|^\s*(?:for|to|is|was|will|can|may)\b', caseSensitive: false);
final _stopRe = RegExp(
  r'citation\b|received\b|accepted\b|abstract\b|key\s?words|key\s+points|©|copyright|funding|\beditor|https?://|\bdoi\b|'
  r'peer\s+review|reprints|supplementary|\bpublished\b',
  caseSensitive: false,
);

String _clip200(String s) => s.length <= 200 ? s : s.substring(0, 200);

/// EndNote 作者地址字段：明确标了通讯作者的那一行 → Reprint/Corresponding Address → 邮箱。
CorrResult corrFromAddress(String addr, List<String> authors) {
  for (final line in addr.split(RegExp(r'[\r\n]+'))) {
    final m = _addrMarkRe.firstMatch(line);
    if (m != null) {
      final names = matchAuthors(line.substring(0, m.start), authors);
      if (names.isNotEmpty) return CorrResult(names, 'endnote', _clip200(line.trim()));
    }
  }
  final m = RegExp(r'(?:reprint|corresponding)\s+address\s*:?\s*(.{3,120})', caseSensitive: false).firstMatch(addr);
  if (m != null) {
    final names = matchAuthors(m[1]!, authors);
    if (names.isNotEmpty) return CorrResult(names, 'endnote', _clip200(m[0]!.trim()));
  }
  final names = _byEmail(addr, authors);
  if (names.isNotEmpty) {
    return CorrResult(names, 'endnote_email', _clip200(emailRe.allMatches(addr).map((e) => e[0]).join('；')));
  }
  return CorrResult.none;
}

/// md 要点“文章基本信息”里的 **通讯作者**：一行。
CorrResult corrFromMd(String basicText, List<String> authors) {
  final m = RegExp(r'\*\*\s*通[讯信]作者\s*\*\*\s*[:：]\s*(.+)').firstMatch(basicText) ??
      RegExp(r'通[讯信]作者\s*[:：]\s*(.+)').firstMatch(basicText);
  if (m == null) return CorrResult.none;
  final frag = m[1]!.trim();
  var names = matchAuthors(frag, authors);
  if (names.isEmpty) {
    names = frag
        .replaceAll(RegExp(r'[（(].*?[）)]'), '')
        .split(RegExp(r'[,，、;；]'))
        .map((x) => x.trim().replaceAll(RegExp(r'[*＊]+$'), ''))
        .where((x) => x.isNotEmpty)
        .take(4)
        .toList();
  }
  return names.isEmpty ? CorrResult.none : CorrResult(names, 'md', _clip200(m[0]!.trim()));
}

/// Nature 一类期刊只写姓名缩写（“addressed to T.K.”）：用“名的首字母 + 姓的首字母”去对作者。
List<String> _byInitials(String fragment, List<String> authors) {
  final out = <String>[];
  for (final m in RegExp(r'(?<![A-Za-z])((?:[A-Z]\.\s?(?:-\s?)?){1,4}[A-Z])\.?(?![A-Za-z])').allMatches(fragment)) {
    final want = nameLetters(m[1]!);
    final cands = <String>[];
    for (final a in authors) {
      final n = parseName(a);
      if (_isCjk(n.surname) || n.given.isEmpty) continue;
      final (only, ini) = nameInitials(n.given);
      final givenIni = only
          ? ini
          : n.given.split(RegExp(r'[\s.\-]+')).where((t) => t.isNotEmpty).map((t) => t[0].toLowerCase()).join();
      final sl = nameLetters(n.surname);
      if (sl.isNotEmpty && givenIni + sl[0] == want) cands.add(a);
    }
    if (cands.length == 1 && !out.contains(cands.first)) out.add(cands.first);
  }
  return out;
}

List<String> _namesIn(String fragment, List<String> authors) {
  var names = matchAuthors(fragment, authors);
  final byMail = _byEmail(fragment, authors);
  if (byMail.isNotEmpty) {
    // 邮箱能确认的优先，用来区分同姓的作者
    final count = <String, int>{};
    for (final n in names) {
      final k = nameLetters(parseName(n).surname);
      count[k] = (count[k] ?? 0) + 1;
    }
    names = [for (final n in names) if (count[nameLetters(parseName(n).surname)] == 1 || byMail.contains(n)) n];
    for (final n in byMail) {
      if (!names.contains(n)) names.add(n);
    }
  }
  return names.isNotEmpty ? names : _byInitials(fragment, authors);
}

/// PDF 首页和末页的文字里找“Correspondence to / Corresponding author / 通讯作者”。
CorrResult corrFromPdf(String head, String tail, List<String> authors) {
  for (final text in [head, tail]) {
    final t = nfkcLite(text);
    for (var i = 0; i < _pdfCues.length; i++) {
      for (final m in _pdfCues[i].allMatches(t)) {
        var raw = m[1]!;
        if (i == 3) {
          // “corresponding author” 也常见于“可向通讯作者索取数据”这类句子
          if (_notNameRe.hasMatch(raw)) continue;
          if (raw.length > 140) raw = raw.substring(0, 140);
        }
        final stop = raw.length > 3 ? _stopRe.allMatches(raw, 3).firstOrNull : null;
        final frag = (stop != null ? raw.substring(0, stop.start) : raw).replaceAll(RegExp(r'\s+'), ' ');
        final names = _namesIn(frag, authors);
        if (names.isNotEmpty) {
          final whole = m[0]!;
          final cue = whole.substring(0, whole.length - m[1]!.length).replaceAll(RegExp(r'\s+'), ' ');
          return CorrResult(names, 'pdf', _clip200((cue + frag).trim()));
        }
      }
    }
  }
  return CorrResult.none;
}

// ------------------------------------------------------------------ 存取
CorrResult paperCorr(LitDb db, String uid) {
  final r = db.select('select names, basis, evidence from paper_corr where paper_uid=?', [uid]);
  if (r.isEmpty) return CorrResult.none;
  return CorrResult(strList(r.first['names']), asStr(r.first['basis']), asStr(r.first['evidence']));
}

/// 写入识别结果；人工指定的不会被识别结果覆盖。返回是否写入。
bool setCorr(LitDb db, String uid, List<String> names, String basis, [String evidence = '']) {
  final cur = db.select('select names, basis, evidence from paper_corr where paper_uid=?', [uid]);
  if (cur.isNotEmpty && cur.first['basis'] == 'user' && basis != 'user') return false;
  if (names.isEmpty && basis != 'user') {
    if (cur.isNotEmpty) db.exec('delete from paper_corr where paper_uid=?', [uid]);
    return false;
  }
  // 结果没变就不写（每次同步都会重新识别一遍，避免无谓的写入）
  if (cur.isNotEmpty &&
      cur.first['names'] == jsonEncode(names) &&
      cur.first['basis'] == basis &&
      cur.first['evidence'] == evidence) {
    return false;
  }
  db.exec(
    'insert into paper_corr(paper_uid, names, basis, evidence, updated) values(?,?,?,?,?) '
    'on conflict(paper_uid) do update set names=excluded.names, basis=excluded.basis, evidence=excluded.evidence, updated=excluded.updated',
    [uid, jsonEncode(names), basis, evidence, nowIso()],
  );
  return true;
}

/// names 为列表：人工指定（可以是空列表，表示“没有可识别的通讯作者”，以后不再自动识别）；null：恢复自动识别。
void setManualCorr(LitDb db, String uid, List<String>? names) {
  if (names == null) {
    db.exec('delete from paper_corr where paper_uid=?', [uid]);
  } else {
    setCorr(db, uid, [for (final n in names) if (n.trim().isNotEmpty) n.trim()].take(20).toList(), 'user', '人工指定');
  }
}

/// PDF 首尾页文字（head 是前两页，tail 是最后一页）。由调用方提供（打包里用 pdfrx 读）。
typedef PdfEdgeReader = Future<(String, String)> Function(String path);

/// 识别通讯作者。依次看：EndNote 作者地址字段 → md 要点的基本信息 → PDF 首尾页。
/// 人工指定的不动；PDF 的识别结果按“文件大小:修改时间:作者列表”缓存，文件不变就不重读。返回各依据的识别篇数。
Future<Map<String, int>> detectCorr(
  LitDb db, {
  PdfEdgeReader? pdfEdge,
  List<String>? uids,
  void Function(int done, int total, String detail)? progress,
  bool Function()? shouldStop,
}) async {
  const q = "select uid, authors, author_address from papers where status='active'";
  final rows = uids == null
      ? db.select(q).toList()
      : [for (final u in uids) ...db.select('$q and uid=?', [u])];
  final manual = {for (final r in db.select("select paper_uid from paper_corr where basis='user'")) asStr(r['paper_uid'])};
  final found = <String, int>{};
  for (var n = 0; n < rows.length; n++) {
    if (shouldStop?.call() ?? false) break;
    final p = rows[n];
    final uid = asStr(p['uid']);
    if (manual.contains(uid)) continue;
    final authors = strList(p['authors']);
    if (authors.isEmpty) {
      setCorr(db, uid, [], '');
      continue;
    }
    var r = corrFromAddress(asStr(p['author_address']), authors);
    if (r.basis != 'endnote') {
      final md = db.select(
        "select text from chunks where paper_uid=? and section='basic' and source_kind like 'md%' order by ord limit 3",
        [uid],
      );
      if (md.isNotEmpty) {
        final r2 = corrFromMd(md.map((x) => asStr(x['text'])).join('\n'), authors);
        if (r2.found) r = r2;
      }
    }
    if (r.basis != 'endnote' && r.basis != 'md' && pdfEdge != null) {
      final akey = sha1Hex(asStr(p['authors'])).substring(0, 8);
      for (final a in db.select(
        "select id, abs_path, rel_path, size, mtime from attachments where paper_uid=? and kind='pdf' and present=1 order by pos",
        [uid],
      )) {
        final sig = '${a['size']}:${a['mtime']}:$akey';
        final cached = db.select('select sig, names, evidence from corr_cache where attachment_id=?', [a['id']]);
        CorrResult c;
        if (cached.isNotEmpty && cached.first['sig'] == sig) {
          c = CorrResult(strList(cached.first['names']), 'pdf', asStr(cached.first['evidence']));
        } else {
          progress?.call(n, rows.length, asStr(a['rel_path']).replaceAll('\\', '/').split('/').last);
          var head = '', tail = '';
          try {
            (head, tail) = await pdfEdge(asStr(a['abs_path']));
          } catch (_) {}
          c = corrFromPdf(head, tail, authors);
          db.exec(
            'insert into corr_cache(attachment_id, sig, names, evidence) values(?,?,?,?) '
            'on conflict(attachment_id) do update set sig=excluded.sig, names=excluded.names, evidence=excluded.evidence',
            [a['id'], sig, jsonEncode(c.names), c.evidence],
          );
        }
        if (c.found) {
          r = CorrResult(c.names, 'pdf', c.evidence);
          break;
        }
      }
    }
    setCorr(db, uid, r.names, r.basis, r.evidence);
    if (r.found) found[r.basis] = (found[r.basis] ?? 0) + 1;
  }
  return found;
}

// ------------------------------------------------------------------ 汇总
class AuthorPaper {
  AuthorPaper({
    required this.uid,
    required this.readnum,
    required this.title,
    required this.year,
    required this.journal,
    required this.nAuthors,
    required this.corr,
    required this.corrBasis,
  });

  final String uid, readnum, title, journal, corrBasis;
  final int? year;
  final int nAuthors;
  final List<String> corr;
}

class AuthorStat {
  AuthorStat({required this.key, required this.name, required this.variants, required this.merged});

  final String key;
  String name;
  final List<String> variants;
  final List<String> merged;
  final List<String> first = [], corr = [], all = [];
}

class _Grp {
  final Map<String, int> variants = {};
  final List<String> first = [], corr = [], all = [];
}

class AuthorSummary {
  AuthorSummary(this.authors, this.papers, this.paperKeys, this.corrKnown);

  final List<AuthorStat> authors;
  final Map<String, AuthorPaper> papers;

  /// 每篇文献里出现的作者键（按作者顺序，已应用合并）。
  final Map<String, List<String>> paperKeys;
  final int corrKnown;

  AuthorStat? byKey(String key) {
    for (final a in authors) {
      if (a.key == key) return a;
    }
    return null;
  }
}

/// 作者汇总：每位作者作为第一作者、通讯作者、任意位置出现的文献。scope 为 read 时只算有 ReadNum 的。
AuthorSummary authorSummary(LitDb db, {String scope = 'all'}) {
  final where = "status='active'${scope == 'read' ? ' and readnum is not null' : ''}";
  final alias = <String, (String, String)>{
    for (final r in db.select('select alias_key, canonical_key, canonical_name from author_alias'))
      asStr(r['alias_key']): (asStr(r['canonical_key']), asStr(r['canonical_name'])),
  };
  final corr = <String, (List<String>, String)>{
    for (final r in db.select('select paper_uid, names, basis from paper_corr'))
      asStr(r['paper_uid']): (strList(r['names']), asStr(r['basis'])),
  };
  final groups = <String, _Grp>{};
  (String, _Grp)? group(String raw) {
    var k = nameKey(raw);
    if (k.isEmpty) return null;
    if (alias.containsKey(k)) k = alias[k]!.$1;
    final g = groups.putIfAbsent(k, _Grp.new);
    g.variants[raw] = (g.variants[raw] ?? 0) + 1;
    return (k, g);
  }

  final papers = <String, AuthorPaper>{};
  final pkeys = <String, List<String>>{};
  var nCorr = 0;
  for (final r in db.select('select uid, readnum_raw, title, year, journal, authors from papers where $where')) {
    final uid = asStr(r['uid']);
    final authors = strList(r['authors']);
    final (cnames, basis) = corr[uid] ?? (const <String>[], '');
    papers[uid] = AuthorPaper(
      uid: uid,
      readnum: asStr(r['readnum_raw']),
      title: asStr(r['title']),
      year: asInt(r['year']),
      journal: asStr(r['journal']),
      nAuthors: authors.length,
      corr: cnames,
      corrBasis: basis,
    );
    if (cnames.isNotEmpty) nCorr++;
    final seen = <String>{};
    for (var pos = 0; pos < authors.length; pos++) {
      final hit = group(authors[pos]);
      if (hit == null || seen.contains(hit.$1)) continue;
      final (key, g) = hit;
      seen.add(key);
      pkeys.putIfAbsent(uid, () => []).add(key);
      g.all.add(uid);
      if (pos == 0) g.first.add(uid);
    }
    final ckeys = <String>{};
    for (final raw in cnames) {
      final hit = group(raw);
      if (hit == null || ckeys.contains(hit.$1)) continue;
      final (key, g) = hit;
      ckeys.add(key);
      g.variants[raw] = g.variants[raw]! - 1; // 通讯作者名单里的写法不重复计入“出现次数”
      g.corr.add(uid);
      if (!seen.contains(key)) g.all.add(uid);
    }
  }
  final canonName = <String, String>{for (final v in alias.values) if (v.$2.isNotEmpty) v.$1: v.$2};
  final out = <AuthorStat>[];
  for (final e in groups.entries) {
    final g = e.value;
    var variants = {for (final v in g.variants.entries) if (v.value > 0) v.key: v.value};
    if (variants.isEmpty) variants = Map.of(g.variants);
    final best = variants.keys.reduce((a, b) {
      final ca = variants[a]!, cb = variants[b]!;
      if (ca != cb) return ca > cb ? a : b;
      return a.length >= b.length ? a : b;
    });
    final st = AuthorStat(
      key: e.key,
      name: canonName[e.key] ?? parseName(best).display,
      variants: (variants.keys.toList()..sort((a, b) => variants[b]! - variants[a]!)),
      merged: ([for (final a in alias.entries) if (a.value.$1 == e.key) a.key]..sort()),
    );
    st.first.addAll(g.first);
    st.corr.addAll(g.corr);
    st.all.addAll(g.all);
    out.add(st);
  }
  out.sort((a, b) => a.all.length != b.all.length ? b.all.length - a.all.length : a.name.compareTo(b.name));
  return AuthorSummary(out, papers, pkeys, nCorr);
}

// ------------------------------------------------------------------ 合并与“不是同一人”
void mergeAuthors(LitDb db, String fromKey, String toKey, [String toName = '']) {
  if (fromKey.isEmpty || toKey.isEmpty || fromKey == toKey) throw ArgumentError('请选择两个不同的作者');
  final r = db.select('select canonical_key from author_alias where alias_key=?', [toKey]);
  final to = r.isEmpty ? toKey : asStr(r.first['canonical_key']);
  if (to == fromKey) return;
  db.exec('update author_alias set canonical_key=?, canonical_name=? where canonical_key=?', [to, toName, fromKey]);
  db.exec(
    'insert into author_alias(alias_key, canonical_key, canonical_name) values(?,?,?) '
    'on conflict(alias_key) do update set canonical_key=excluded.canonical_key, canonical_name=excluded.canonical_name',
    [fromKey, to, toName],
  );
  if (toName.isNotEmpty) db.exec('update author_alias set canonical_name=? where canonical_key=?', [toName, to]);
}

void unmergeAuthor(LitDb db, String aliasKey) => db.exec('delete from author_alias where alias_key=?', [aliasKey]);

(String, String) _pair(String a, String b) => a.compareTo(b) < 0 ? (a, b) : (b, a);

Set<(String, String)> loadDistinct(LitDb db) => {
  for (final r in db.select('select a, b from author_distinct')) (asStr(r['a']), asStr(r['b'])),
};

int markDistinct(LitDb db, Iterable<(String, String)> pairs) {
  var n = 0;
  for (final (a, b) in pairs) {
    if (a.isEmpty || b.isEmpty || a == b) continue;
    final (x, y) = _pair(a, b);
    db.exec('insert or ignore into author_distinct(a, b, created) values(?,?,?)', [x, y, nowIso()]);
    n += db.db.updatedRows;
  }
  return n;
}

void undistinct(LitDb db, String a, String b) {
  final (x, y) = _pair(a, b);
  db.exec('delete from author_distinct where a=? and b=?', [x, y]);
}

/// merge 里的写法合并成 to；reject 里的写法记为“和 to 不是同一人”。merge 少于两个时，全部互相记为不是同一人。
({int merged, int distinct}) resolveAuthors(LitDb db, {required List<String> merge, required String to, String name = '', List<String> reject = const []}) {
  final m = merge.where((k) => k.isNotEmpty).toSet().toList();
  final rej = reject.where((k) => k.isNotEmpty && !m.contains(k)).toSet().toList();
  var merged = 0, distinct = 0;
  db.tx(() {
    if (m.length >= 2) {
      if (!m.contains(to)) throw ArgumentError('合并后的名字要从勾选的写法里选');
      for (final k in m) {
        if (k != to) {
          mergeAuthors(db, k, to, name);
          merged++;
        }
      }
      final r = db.select('select canonical_key from author_alias where alias_key=?', [to]);
      final canon = r.isEmpty ? to : asStr(r.first['canonical_key']);
      distinct = markDistinct(db, [for (final x in rej) (canon, x)]);
    } else {
      final keys = [...m, ...rej];
      distinct = markDistinct(db, [
        for (var i = 0; i < keys.length; i++)
          for (var j = i + 1; j < keys.length; j++) (keys[i], keys[j]),
      ]);
    }
  });
  return (merged: merged, distinct: distinct);
}

/// 所有写法键 → 库里最常见的写法（不受合并影响），用来显示已合并或已排除的条目。
Map<String, String> authorKeyNames(LitDb db) {
  final cnt = <String, Map<String, int>>{};
  for (final r in db.select("select authors from papers where status='active'")) {
    for (final raw in strList(r['authors'])) {
      final k = nameKey(raw);
      if (k.isEmpty) continue;
      final d = cnt.putIfAbsent(k, () => {});
      d[raw] = (d[raw] ?? 0) + 1;
    }
  }
  return {
    for (final e in cnt.entries)
      e.key: parseName(e.value.keys.reduce((a, b) {
        final ca = e.value[a]!, cb = e.value[b]!;
        if (ca != cb) return ca > cb ? a : b;
        return a.length >= b.length ? a : b;
      })).display,
  };
}

String showAuthorKey(String key, Map<String, String> names) {
  if (names.containsKey(key)) return names[key]!;
  final i = key.indexOf('|');
  if (i < 0) return _title(key);
  final sur = key.substring(0, i), giv = key.substring(i + 1);
  return giv.isEmpty ? _title(sur) : '${_title(sur)}, $giv';
}

class AuthorDecisions {
  AuthorDecisions(this.merged, this.distinct);

  /// [(规范键, 显示名, [(写法键, 显示名)])]
  final List<(String, String, List<(String, String)>)> merged;

  /// [(键 a, 名 a, 键 b, 名 b)]
  final List<(String, String, String, String)> distinct;
}

AuthorDecisions authorDecisions(LitDb db) {
  final names = authorKeyNames(db);
  final groups = <String, (String, List<(String, String)>)>{};
  for (final r in db.select('select alias_key, canonical_key, canonical_name from author_alias order by canonical_key')) {
    final ck = asStr(r['canonical_key']);
    final g = groups.putIfAbsent(ck, () => (asStr(r['canonical_name']).isEmpty ? showAuthorKey(ck, names) : asStr(r['canonical_name']), []));
    g.$2.add((asStr(r['alias_key']), showAuthorKey(asStr(r['alias_key']), names)));
  }
  final merged = [for (final e in groups.entries) (e.key, e.value.$1, e.value.$2)]
    ..sort((a, b) => a.$2.toLowerCase().compareTo(b.$2.toLowerCase()));
  final distinct = [
    for (final r in db.select('select a, b from author_distinct order by created desc'))
      (asStr(r['a']), showAuthorKey(asStr(r['a']), names), asStr(r['b']), showAuthorKey(asStr(r['b']), names)),
  ];
  return AuthorDecisions(merged, distinct);
}

/// 作者汇总导出为若干工作表：[(表名, 表头, 行)]。
List<(String, List<String>, List<List<Object?>>)> authorSheets(AuthorSummary s) {
  String refs(List<String> uids) {
    final ps = [for (final u in uids) s.papers[u]!]..sort((a, b) => a.readnum.compareTo(b.readnum));
    return ps.map((p) => '${p.readnum.isEmpty ? '—' : p.readnum} ${p.title}').join('；');
  }

  final sheets = <(String, List<String>, List<List<Object?>>)>[];
  for (final (title, pick) in <(String, List<String> Function(AuthorStat))>[
    ('第一作者', (a) => a.first),
    ('通讯作者', (a) => a.corr),
    ('全部作者', (a) => a.all),
  ]) {
    final rows = [
      for (final a in [...s.authors]..sort((x, y) {
        final d = pick(y).length - pick(x).length;
        return d != 0 ? d : x.name.compareTo(y.name);
      }))
        if (pick(a).isNotEmpty) [a.name, pick(a).length, a.variants.join(' | '), refs(pick(a))],
    ];
    sheets.add((title, ['作者', '篇数', '库里的写法', '文献（ReadNum 标题）'], rows));
  }
  final ps = s.papers.values.toList()..sort((a, b) => (a.readnum.isEmpty ? '~' : a.readnum).compareTo(b.readnum.isEmpty ? '~' : b.readnum));
  sheets.add((
    '每篇文献的通讯作者',
    ['ReadNum', '标题', '年份', '期刊', '作者数', '通讯作者', '识别依据'],
    [for (final p in ps) [p.readnum, p.title, p.year, p.journal, p.nAuthors, p.corr.join('; '), basisNames[p.corrBasis] ?? '']],
  ));
  return sheets;
}
