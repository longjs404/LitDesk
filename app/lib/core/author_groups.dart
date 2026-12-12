import 'authors.dart';

/// 疑似同一人的作者写法：按姓分组、对齐名字的全拼与缩写、用共同合作者和期刊作旁证。
///
/// 不同期刊对名字的缩写规则不同：同一个人可能写成 Chen, Deliang / Chen, D. / Chen, D. L. / Chen, De-Liang。
/// 这里只把“名字对得上”的写法放在一组，并给出旁证，是否合并由用户决定。
/// 用户的决定（合并、或“不是同一人”）存进数据库（author_alias、author_distinct），下次直接生效，不会再问。

// 拼音音节按“声母 + 韵母”规则生成，只用于判断一个名字能否拆成两个音节（Deliang → De + Liang → D. L.）。
const _initials = ['b', 'p', 'm', 'f', 'd', 't', 'n', 'l', 'g', 'k', 'h', 'j', 'q', 'x', 'r', 'z', 'c', 's', 'y', 'w', //
  'zh', 'ch', 'sh', ''];
const _finals = ['a', 'o', 'e', 'i', 'u', 'v', 'ai', 'ei', 'ui', 'ao', 'ou', 'iu', 'ie', 've', 'ue', 'er', 'an', 'en', //
  'in', 'un', 'vn', 'ang', 'eng', 'ing', 'ong', 'ia', 'iao', 'ian', 'iang', 'iong', 'ua', 'uai', 'uan', 'uang', 'uo'];
final syllables = {for (final i in _initials) for (final f in _finals) '$i$f'};

const levelNames = {'high': '把握较大', 'mid': '有一定旁证', 'low': '只是名字对得上'};
const _levelRank = {'high': 2, 'mid': 1, 'low': 0};

/// 把一个词拆成拼音音节的所有方式（最多 maxParts 段）。
List<List<String>> pinyinSplits(String word, [int maxParts = 3]) {
  if (word.isEmpty) return [[]];
  if (maxParts == 0) return [];
  final out = <List<String>>[];
  for (var n = 1; n <= 6 && n <= word.length; n++) {
    final head = word.substring(0, n);
    if (syllables.contains(head)) {
      for (final rest in pinyinSplits(word.substring(n), maxParts - 1)) {
        out.add([head, ...rest]);
      }
    }
  }
  return out;
}

bool isPinyinWord(String word) => pinyinSplits(word).any((s) => s.length <= 3);

bool isPinyinSurname(String surnameLetters) =>
    pinyinSurnames.contains(surnameLetters) || pinyinSplits(surnameLetters, 1).any((s) => s.length == 1);

/// 名字里的一段：全拼（full）或首字母。
typedef NameTok = (bool full, String w);

bool _isUpper(String s) => s.toUpperCase() == s && s.toLowerCase() != s;

/// 名字 → 若干段。'D.-L.' → I d, I l；'DeLiang' → F de, F liang；'DL' → I d, I l。
List<NameTok> nameTokens(String given, bool pinyin) {
  final out = <NameTok>[];
  for (final part in given.split(RegExp(r'[\s.\-‐–,]+'))) {
    final letters = nameLetters(part);
    if (letters.isEmpty) continue;
    if (letters.length == 1) {
      out.add((false, letters));
    } else if (_isUpper(part) && letters.length <= 4 && !(pinyin && letters.length >= 3 && isPinyinWord(letters))) {
      for (final c in letters.split('')) {
        out.add((false, c));
      }
    } else {
      final camel = [for (final m in RegExp(r'[A-Z][a-z]+').allMatches(part)) m[0]!];
      if (camel.length >= 2 && camel.join() == part) {
        for (final c in camel) {
          out.add((true, nameLetters(c)));
        }
      } else {
        out.add((true, letters));
      }
    }
  }
  return out;
}

/// 全拼的拼音名字可以展开成音节（deliang → de liang），用来和 'D. L.' 对齐。
List<List<NameTok>> nameExpansions(List<NameTok> toks, bool pinyin, [int cap = 8]) {
  final opts = <List<List<NameTok>>>[];
  for (final t in toks) {
    final alt = <List<NameTok>>[
      [t],
    ];
    if (pinyin && t.$1) {
      for (final s in pinyinSplits(t.$2)) {
        if (s.length >= 2 && s.length <= 3) alt.add([for (final x in s) (true, x)]);
      }
    }
    opts.add(alt);
  }
  // 与 itertools.product 同序：最后一段变化最快
  final out = <List<NameTok>>[];
  void walk(int i, List<NameTok> acc) {
    if (out.length >= cap) return;
    if (i == opts.length) {
      out.add(List.of(acc));
      return;
    }
    for (final part in opts[i]) {
      walk(i + 1, [...acc, ...part]);
      if (out.length >= cap) return;
    }
  }

  walk(0, []);
  return out;
}

final _expCache = <String, List<List<NameTok>>>{};

List<List<NameTok>> _exp(List<NameTok> toks, bool pinyin) {
  final key = '${pinyin ? 1 : 0}${toks.map((t) => '${t.$1 ? 'F' : 'I'}${t.$2}').join(' ')}';
  if (_expCache.length > 50000) _expCache.clear();
  return _expCache.putIfAbsent(key, () => nameExpansions(toks, pinyin));
}

bool _tokOk(NameTok a, NameTok b) => a.$1 && b.$1 ? a.$2 == b.$2 : a.$2[0] == b.$2[0];

bool seqCompatible(List<NameTok> a, List<NameTok> b, bool pinyin) {
  final (short, long) = a.length <= b.length ? (a, b) : (b, a);
  if (short.isEmpty) return false;
  for (var i = 0; i < short.length; i++) {
    if (!_tokOk(short[i], long[i])) return false;
  }
  if (long.length > short.length) {
    final last = short.last;
    // 拼音全名本身是完整的：Deliang 不会再多出一个中间名 M.；西文名可以省略中间名（Walter ≈ Walter W.）
    if (last.$1 && pinyin && isPinyinWord(last.$2)) return false;
  }
  return true;
}

bool formsCompatible(List<List<NameTok>> fa, List<List<NameTok>> fb, bool pinyin) {
  for (final x in fa) {
    for (final y in fb) {
      for (final ex in _exp(x, pinyin)) {
        for (final ey in _exp(y, pinyin)) {
          if (seqCompatible(ex, ey, pinyin)) return true;
        }
      }
    }
  }
  return false;
}

(String, String) _pair(String a, String b) => a.compareTo(b) < 0 ? (a, b) : (b, a);

bool _yearsClose(List<int> ya, List<int> yb) {
  if (ya.isEmpty || yb.isEmpty) return false;
  int mn(List<int> l) => l.reduce((x, y) => x < y ? x : y);
  int mx(List<int> l) => l.reduce((x, y) => x > y ? x : y);
  return mn(ya) - 3 <= mx(yb) && mn(yb) - 3 <= mx(ya);
}

class GroupMember {
  GroupMember({
    required this.key,
    required this.name,
    required this.variants,
    required this.count,
    required this.first,
    required this.corr,
    required this.papers,
    required this.years,
    required this.journals,
    required this.sharedCoauthors,
    required this.nSharedCoauthors,
    required this.nSharedJournals,
    required this.level,
    required this.also,
  });

  final String key, name, level;
  final List<String> variants, papers, journals, sharedCoauthors, also;
  final int count, first, corr, nSharedCoauthors, nSharedJournals;
  final (int, int)? years;
  bool checked = false;

  String get levelName => levelNames[level]!;
}

class AuthorGroup {
  AuthorGroup(this.id, this.surname, this.members, this.level);

  final String id, surname, level;
  final List<GroupMember> members;

  String get suggestKey => members.first.key;
  String get suggestName => members.first.name;
  int get total => members.fold(0, (a, m) => a + m.count);
  String get levelName => levelNames[level]!;
}

class _Info {
  _Info(this.a, this.forms, this.full, this.ntok, this.raw);

  final AuthorStat a;
  final List<List<NameTok>> forms;
  final int full, ntok;
  final List<String> raw;
}

/// s 来自 authorSummary（已经应用过用户的合并）。返回疑似同一人的分组，把握大的在前。
List<AuthorGroup> buildAuthorGroups(AuthorSummary s, Set<(String, String)> distinct, {int limit = 600}) {
  final names = {for (final a in s.authors) a.key: a.name};
  final co = <String, Set<String>>{}, jour = <String, Set<String>>{}, years = <String, List<int>>{};
  final together = <(String, String)>{};
  for (final e in s.paperKeys.entries) {
    final p = s.papers[e.key];
    final j = (p?.journal ?? '').toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
    final y = p?.year;
    final ks = e.value.toSet().toList();
    for (final k in ks) {
      co.putIfAbsent(k, () => {}).addAll(ks.where((x) => x != k));
      if (j.isNotEmpty) jour.putIfAbsent(k, () => {}).add(j);
      if (y != null && y > 0) years.putIfAbsent(k, () => []).add(y);
    }
    if (ks.length <= 60) {
      for (var i = 0; i < ks.length; i++) {
        for (var k = i + 1; k < ks.length; k++) {
          together.add(_pair(ks[i], ks[k]));
        }
      }
    }
  }

  // 名字首字母不同的写法不可能对上：按 (姓, 名的首字母) 分组
  final bySurname = <String, List<AuthorStat>>{};
  for (final a in s.authors) {
    final i = a.key.indexOf('|');
    if (i < 0) continue;
    final giv = a.key.substring(i + 1);
    if (giv.isEmpty) continue;
    bySurname.putIfAbsent('${a.key.substring(0, i)}|${giv[0]}', () => []).add(a);
  }

  final out = <AuthorGroup>[];
  for (final entry in bySurname.entries) {
    final group = entry.value;
    if (group.length < 2) continue;
    final sur = entry.key.split('|').first;
    final py = isPinyinSurname(sur);
    final info = <String, _Info>{};
    for (final a in group) {
      final fs = <List<NameTok>>[];
      for (final v in a.variants.take(4)) {
        final t = nameTokens(parseName(v).given, py);
        if (t.isNotEmpty && !fs.any((f) => _sameToks(f, t))) fs.add(t);
      }
      if (fs.isEmpty) continue;
      final full = fs.map((t) => t.where((x) => x.$1).fold(0, (n, x) => n + x.$2.length)).reduce((x, y) => x > y ? x : y);
      final ntok = fs.map((t) => t.length).reduce((x, y) => x > y ? x : y);
      info[a.key] = _Info(a, fs, full, ntok, [a.key, ...a.merged]);
    }
    if (info.length < 2) continue;

    final cache = <(String, String), bool>{};
    bool ok(String x, String y) => cache.putIfAbsent(_pair(x, y), () {
      final ix = info[x]!, iy = info[y]!;
      final bad = together.contains(_pair(x, y)) || ix.raw.any((p) => iy.raw.any((q) => distinct.contains(_pair(p, q))));
      return !bad && formsCompatible(ix.forms, iy.forms, py);
    });

    (Set<String>, Set<String>, bool) evidence(String x, List<String> members) {
      final others = members.where((m) => m != x).toList();
      final pool = <String>{for (final m in others) ...?co[m]};
      final shared = (co[x] ?? <String>{}).intersection(pool).difference(members.toSet());
      final jpool = <String>{for (final m in others) ...?jour[m]};
      final sj = (jour[x] ?? <String>{}).intersection(jpool);
      final yr = _yearsClose(years[x] ?? const [], [for (final m in others) ...?years[m]]);
      return (shared, sj, yr);
    }

    int score(String x, List<String> members) {
      final (s0, j, y) = evidence(x, members);
      return 3 * s0.length + j.length + (y ? 1 : 0);
    }

    final order = info.keys.toList()
      ..sort((a, b) {
        final ia = info[a]!, ib = info[b]!;
        if (ia.full != ib.full) return ib.full - ia.full;
        if (ia.ntok != ib.ntok) return ib.ntok - ia.ntok;
        if (ia.a.all.length != ib.a.all.length) return ib.a.all.length - ia.a.all.length;
        return a.compareTo(b);
      });
    final clusters = <List<String>>[];
    final alts = <String, List<String>>{};
    for (final k in order) {
      final cands = [for (final c in clusters) if (c.every((m) => ok(k, m))) c];
      if (cands.isEmpty) {
        clusters.add([k]);
        continue;
      }
      // 稳定排序：得分相同时保持原有先后
      final scored = [for (var i = 0; i < cands.length; i++) (i, score(k, [...cands[i], k]))]
        ..sort((a, b) => a.$2 != b.$2 ? b.$2 - a.$2 : a.$1 - b.$1);
      final sorted = [for (final x in scored) cands[x.$1]];
      sorted.first.add(k);
      alts[k] = [for (final c in sorted.skip(1).take(2)) c.first];
    }
    for (final c in clusters) {
      if (c.length < 2) continue;
      final members = <GroupMember>[];
      for (final k in c) {
        final a = info[k]!.a;
        final (shared, sj, yr) = evidence(k, c);
        final level = shared.length >= 2 || (shared.isNotEmpty && sj.isNotEmpty)
            ? 'high'
            : shared.isNotEmpty || (sj.isNotEmpty && yr)
            ? 'mid'
            : 'low';
        final ys = years[k] ?? const <int>[];
        members.add(GroupMember(
          key: k,
          name: a.name,
          variants: a.variants.take(5).toList(),
          count: a.all.length,
          first: a.first.length,
          corr: a.corr.length,
          papers: a.all.take(40).toList(),
          years: ys.isEmpty ? null : (ys.reduce((x, y) => x < y ? x : y), ys.reduce((x, y) => x > y ? x : y)),
          journals: ((jour[k] ?? <String>{}).toList()..sort()).take(4).toList(),
          sharedCoauthors: ([for (final x in shared) names[x] ?? x]..sort()).take(6).toList(),
          nSharedCoauthors: shared.length,
          nSharedJournals: sj.length,
          level: level,
          also: [for (final x in alts[k] ?? const <String>[]) names[x] ?? x],
        ));
      }
      final anchor = members.first;
      for (final m in members) {
        m.checked = identical(m, anchor) || m.level == 'high' || (m.level == 'mid' && m.also.isEmpty);
      }
      var best = anchor;
      var bestRank = -1;
      for (final m in members) {
        final r = identical(m, anchor) ? -1 : _levelRank[m.level]!;
        if (r > bestRank) {
          best = m;
          bestRank = r;
        }
      }
      out.add(AuthorGroup((c.toList()..sort()).join('|'), sur, members, best.level));
    }
  }
  final idx = [for (var i = 0; i < out.length; i++) i]
    ..sort((a, b) {
      final la = _levelRank[out[a].level]!, lb = _levelRank[out[b].level]!;
      if (la != lb) return lb - la;
      final ta = out[a].total, tb = out[b].total;
      if (ta != tb) return tb - ta;
      return a - b;
    });
  return [for (final i in idx.take(limit)) out[i]];
}

bool _sameToks(List<NameTok> a, List<NameTok> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
