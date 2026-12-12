import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import 'compare/model.dart';
import 'compare/store.dart';
import 'db.dart';
import 'util.dart';

/// LinkHub 联动目录：LitDesk、ResearchNote、HydroSpeak、ReviewMe 在同一台电脑上交换数据。
/// 协议见仓库 docs/LINKAGE.md。每个软件只写自己的文件夹和发给别人的收件箱条目。
const linkAppId = 'litdesk';
const linkAppNames = {'litdesk': 'LitDesk', 'researchnote': 'ResearchNote', 'hydrospeak': 'HydroSpeak', 'reviewme': 'ReviewMe'};

/// LitDesk 收件箱接受的条目。
const litdeskAccepts = ['paper'];

String defaultLinkHubDir() {
  final env = Platform.environment;
  final home = env['USERPROFILE'] ?? env['HOME'] ?? Directory.systemTemp.path;
  return p.join(home, 'Documents', 'LinkHub');
}

/// 带时区的本地时间：2026-12-11T12:06:00+08:00。
String isoLocal([DateTime? t]) {
  final d = (t ?? DateTime.now()).toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  final off = d.timeZoneOffset;
  final sign = off.isNegative ? '-' : '+';
  final m = off.inMinutes.abs();
  return '${d.year}-${two(d.month)}-${two(d.day)}T${two(d.hour)}:${two(d.minute)}:${two(d.second)}$sign${two(m ~/ 60)}:${two(m % 60)}';
}

String dateKey(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
String monthKey(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}';

String cleanDoiKey(String doi) =>
    doi.trim().toLowerCase().replaceFirst(RegExp(r'^(https?://(dx\.)?doi\.org/|doi:\s*)'), '').trim();

String _rand(int n) {
  final r = Random.secure();
  return List.generate(n, (_) => r.nextInt(16).toRadixString(16)).join();
}

// ------------------------------------------------------------------ 文献引用
class PaperRef {
  PaperRef({this.doi = '', this.enlId, this.title = '', this.firstAuthor = '', this.year, this.journal = '', this.citation = ''});

  factory PaperRef.of(Paper p) => PaperRef(
    doi: p.doi,
    enlId: p.enlId,
    title: p.title,
    firstAuthor: surnameOf(p.firstAuthor),
    year: p.year,
    journal: p.journal,
    citation: p.tempCitation,
  );

  factory PaperRef.fromJson(Map m) => PaperRef(
    doi: asStr(m['doi']),
    enlId: asInt(m['enl_id']),
    title: asStr(m['title']),
    firstAuthor: asStr(m['first_author']),
    year: asInt(m['year']),
    journal: asStr(m['journal']),
    citation: asStr(m['citation']),
  );

  final String doi, title, firstAuthor, journal, citation;
  final int? enlId, year;

  Map<String, Object?> toJson() => {
    if (doi.isNotEmpty) 'doi': doi,
    if (enlId != null) 'enl_id': enlId,
    if (title.isNotEmpty) 'title': title,
    if (firstAuthor.isNotEmpty) 'first_author': firstAuthor,
    if (year != null) 'year': year,
    if (journal.isNotEmpty) 'journal': journal,
    if (citation.isNotEmpty) 'citation': citation,
  };

  /// 链接参数：有 DOI 用 DOI，再带记录号；都没有时带标题。
  Map<String, String> get linkParams => {
    if (doi.isNotEmpty) 'doi': doi,
    if (enlId != null) 'enl': '$enlId',
    if (doi.isEmpty && enlId == null && title.isNotEmpty) 'title': title,
  };
}

/// 协议第 4 节：先比 DOI，再比 EndNote 记录号，最后比规整后的标题。
String? findPaperUid(LitDb db, {String doi = '', int? enlId, String title = ''}) {
  final key = cleanDoiKey(doi);
  if (key.isNotEmpty) {
    for (final r in db.select("select uid, doi from papers where status='active' and doi != ''")) {
      if (cleanDoiKey(asStr(r['doi'])) == key) return asStr(r['uid']);
    }
  }
  if (enlId != null) {
    final r = db.select("select uid from papers where status='active' and enl_id=? limit 1", [enlId]);
    if (r.isNotEmpty) return asStr(r.first['uid']);
  }
  final t = normKey(title);
  if (t.length >= 8) {
    for (final r in db.select("select uid, title from papers where status='active'")) {
      if (normKey(asStr(r['title'])) == t) return asStr(r['uid']);
    }
  }
  return null;
}

// ------------------------------------------------------------------ 链接
/// 生成别的软件的链接，例如 linkTo('researchnote', 'paper', {'doi': …})。
String linkTo(String app, String action, [Map<String, String> params = const {}]) =>
    Uri(scheme: app, host: action, queryParameters: params.isEmpty ? null : params).toString();

class LinkRequest {
  LinkRequest(this.action, this.params);

  final String action; // paper | compare | search
  final Map<String, String> params;

  int? get enlId => int.tryParse(params['enl'] ?? '');
}

/// 解析 litdesk:// 链接；不是本软件的链接返回 null。
LinkRequest? parseLink(String raw) {
  final u = Uri.tryParse(raw.trim());
  if (u == null || u.scheme.toLowerCase() != linkAppId) return null;
  final action = u.host.isNotEmpty ? u.host : (u.pathSegments.isNotEmpty ? u.pathSegments.first : '');
  return LinkRequest(action.toLowerCase(), u.queryParameters);
}

// ------------------------------------------------------------------ 活动记录
class Activity {
  Activity({
    required this.id,
    required this.kind,
    required this.title,
    DateTime? time,
    this.detail = '',
    this.minutes,
    this.count = 1,
    this.refs = const [],
    this.link = '',
  }) : time = time ?? DateTime.now();

  final String id, kind, title, detail, link;
  final DateTime time;
  final int? minutes;
  final int count;
  final List<PaperRef> refs;

  Map<String, Object?> toJson() => {
    'id': id,
    'time': isoLocal(time),
    'kind': kind,
    'title': title,
    'detail': detail,
    'minutes': minutes,
    'count': count,
    'refs': [for (final r in refs) r.toJson()],
    'link': link,
  };
}

// ------------------------------------------------------------------ 收件箱
class InboxItem {
  InboxItem(this.path, this.data);

  final String path;
  final Map<String, dynamic> data;

  String get id => asStr(data['id']);
  String get from => asStr(data['from']);
  String get kind => asStr(data['kind']);
  String get title => asStr(data['title']);
  String get text => asStr(data['text']);
  String get link => asStr(data['link']);
  String get created => asStr(data['created']);
  Map<String, dynamic> get extra => asMap(data['extra']);
  List<PaperRef> get refs => [for (final r in asList(data['refs'])) if (r is Map) PaperRef.fromJson(r)];
}

// ------------------------------------------------------------------ ResearchNote 讨论记录
class RnIndex {
  RnIndex._(this.papers, this.exported);

  static final empty = RnIndex._(const [], '');

  final List<Map<String, dynamic>> papers;
  final String exported;
  final Map<String, Map<String, dynamic>> _byDoi = {}, _byTitle = {};
  final Map<int, Map<String, dynamic>> _byEnl = {};

  factory RnIndex.parse(Map<String, dynamic>? m) {
    if (m == null || m['format'] != 'researchnote-papers') return empty;
    final papers = [for (final x in asList(m['papers'])) if (x is Map) asMap(x)];
    final idx = RnIndex._(papers, asStr(m['exported']));
    for (final x in papers) {
      final doi = cleanDoiKey(asStr(x['doi']));
      if (doi.isNotEmpty) idx._byDoi[doi] = x;
      final enl = int.tryParse(asStr(x['endnote_record']).trim());
      if (enl != null) idx._byEnl[enl] = x;
      final t = normKey(asStr(x['title']));
      if (t.length >= 8) idx._byTitle[t] = x;
    }
    return idx;
  }

  int get count => papers.length;

  /// ResearchNote 里对应这篇文献的条目。
  Map<String, dynamic>? paperOf(Paper p) {
    final doi = cleanDoiKey(p.doi);
    if (doi.isNotEmpty && _byDoi.containsKey(doi)) return _byDoi[doi];
    if (p.enlId != null && _byEnl.containsKey(p.enlId)) return _byEnl[p.enlId];
    return _byTitle[normKey(p.title)];
  }

  /// 讨论记录，新的在前。
  List<Map<String, dynamic>> discussionsOf(Paper p) {
    final x = paperOf(p);
    if (x == null) return const [];
    final ds = [for (final d in asList(x['discussions'])) if (d is Map) asMap(d)];
    ds.sort((a, b) => asStr(b['date']).compareTo(asStr(a['date'])));
    return ds;
  }
}

// ------------------------------------------------------------------ 联动目录
class LinkHub {
  LinkHub(this.dir);

  final String dir;

  bool get exists => Directory(dir).existsSync();

  File _file(String rel) => File(p.joinAll([dir, ...rel.split('/')]));

  void writeJson(String rel, Object data) {
    final f = _file(rel);
    f.parent.createSync(recursive: true);
    final tmp = File('${f.path}.tmp');
    tmp.writeAsStringSync(jsonEncode(data));
    tmp.renameSync(f.path);
  }

  Map<String, dynamic>? readJson(String rel) => _readFile(_file(rel));

  static Map<String, dynamic>? _readFile(File f) {
    try {
      if (!f.existsSync()) return null;
      var s = f.readAsStringSync();
      if (s.startsWith('﻿')) s = s.substring(1);
      final m = jsonDecode(s);
      return m is Map ? asMap(m) : null;
    } catch (_) {
      return null;
    }
  }

  // ---------------------------------------------------------------- 登记
  void register(String appVersion) => writeJson('apps/$linkAppId.json', {
    'format': 'linkhub-app',
    'version': 1,
    'app': linkAppId,
    'name': 'LitDesk',
    'app_version': appVersion,
    'scheme': linkAppId,
    'updated': isoLocal(),
    'accepts': litdeskAccepts,
  });

  /// 已登记的软件：编号 → 登记内容。
  Map<String, Map<String, dynamic>> apps() {
    final out = <String, Map<String, dynamic>>{};
    final d = Directory(p.join(dir, 'apps'));
    if (!d.existsSync()) return out;
    for (final f in d.listSync().whereType<File>()) {
      if (!f.path.endsWith('.json')) continue;
      final m = _readFile(f);
      if (m == null || m['format'] != 'linkhub-app') continue;
      out[asStr(m['app'])] = m;
    }
    return out;
  }

  bool accepts(String app, String kind) => strList(apps()[app]?['accepts']).contains(kind);

  // ---------------------------------------------------------------- LitDesk 写出
  int writeLibrary(LitDb db, {String enlPath = ''}) {
    final pdf = <String>{}, md = <String>{};
    for (final r in db.select('select paper_uid, kind from attachments where present=1')) {
      (asStr(r['kind']) == 'md' ? md : pdf).add(asStr(r['paper_uid']));
    }
    final papers = [
      for (final r in db.select("select * from papers where status='active' order by enl_id")) Paper.fromRow(r),
    ];
    writeJson('litdesk/library.json', {
      'format': 'litdesk-library',
      'version': 1,
      'updated': isoLocal(),
      'enl_path': enlPath,
      'papers': [
        for (final x in papers)
          {
            'uid': x.uid,
            'enl_id': x.enlId,
            'doi': x.doi,
            'title': x.title,
            'authors': x.authors,
            'year': x.year,
            'journal': x.journal,
            'readnum': x.readnumRaw,
            'read': x.readnum != null,
            'label': x.label,
            'citation': x.tempCitation,
            'has_pdf': pdf.contains(x.uid),
            'has_md': md.contains(x.uid),
            'link': linkTo(linkAppId, 'paper', PaperRef.of(x).linkParams),
          },
      ],
    });
    return papers.length;
  }

  void writeComparisons(LitDb db) {
    final items = <Map<String, Object?>>[];
    for (final s in listComparisons(db)) {
      final c = loadComparison(db, s.id);
      if (c == null) continue;
      items.add({
        'id': c.id,
        'name': c.name,
        'updated': c.updated,
        'papers': [for (final x in papersByUids(db, c.uids)) PaperRef.of(x).toJson()],
        'summary_md': comparisonSummary(c),
        'link': linkTo(linkAppId, 'compare', {'id': '${c.id}'}),
      });
    }
    writeJson('litdesk/comparisons.json', {'format': 'litdesk-comparisons', 'version': 1, 'updated': isoLocal(), 'items': items});
  }

  /// 按 id 合并写进当月的活动记录。
  void recordActivity(List<Activity> items) {
    final byMonth = <String, List<Activity>>{};
    for (final a in items) {
      byMonth.putIfAbsent(monthKey(a.time.toLocal()), () => []).add(a);
    }
    for (final e in byMonth.entries) {
      final rel = 'activity/$linkAppId/${e.key}.json';
      final old = readJson(rel);
      final days = <String, List<Map<String, dynamic>>>{
        if (old != null && old['format'] == 'linkhub-activity')
          for (final d in asMap(old['days']).entries) d.key: [for (final x in asList(d.value)) if (x is Map) asMap(x)],
      };
      for (final a in e.value) {
        final list = days.putIfAbsent(dateKey(a.time.toLocal()), () => []);
        list.removeWhere((x) => x['id'] == a.id);
        list.add(asMap(a.toJson()));
        list.sort((x, y) => asStr(x['time']).compareTo(asStr(y['time'])));
      }
      final keys = days.keys.toList()..sort();
      writeJson(rel, {
        'format': 'linkhub-activity',
        'version': 1,
        'app': linkAppId,
        'month': e.key,
        'updated': isoLocal(),
        'days': {for (final k in keys) k: days[k]},
      });
    }
  }

  /// 读某个软件某月的活动。
  Map<String, List<Map<String, dynamic>>> activityOf(String app, String month) {
    final m = readJson('activity/$app/$month.json');
    if (m == null || m['format'] != 'linkhub-activity') return {};
    return {for (final d in asMap(m['days']).entries) d.key: [for (final x in asList(d.value)) if (x is Map) asMap(x)]};
  }

  // ---------------------------------------------------------------- 收件箱
  /// 发一条给别的软件，返回写出的文件路径。
  /// 一个要问的问题发到 ResearchNote 的待问（person 是要问的人，可空）。
  String sendQuestion(String question, {String person = '', List<PaperRef> refs = const [], String link = '', String note = ''}) => send(
    to: 'researchnote',
    kind: 'question',
    title: question,
    text: note,
    refs: refs,
    link: link,
    extra: {'person': person},
  );

  String send({
    required String to,
    required String kind,
    required String title,
    String text = '',
    List<PaperRef> refs = const [],
    String link = '',
    Map<String, Object?> extra = const {},
    DateTime? now,
  }) {
    final t = (now ?? DateTime.now()).toLocal();
    final id = _rand(12);
    String two(int v) => v.toString().padLeft(2, '0');
    final stamp = '${t.year}${two(t.month)}${two(t.day)}-${two(t.hour)}${two(t.minute)}${two(t.second)}';
    final name = '$stamp-$linkAppId-${id.substring(0, 6)}.json';
    writeJson('inbox/$to/$name', {
      'format': 'linkhub-item',
      'version': 1,
      'id': id,
      'from': linkAppId,
      'to': to,
      'created': isoLocal(t),
      'kind': kind,
      'title': title,
      'text': text,
      'refs': [for (final r in refs) r.toJson()],
      'link': link,
      'extra': extra,
    });
    return p.join(dir, 'inbox', to, name);
  }

  Directory get _inbox => Directory(p.join(dir, 'inbox', linkAppId));

  /// 发给 LitDesk 的条目；格式不对的直接移到 failed。
  List<InboxItem> pending() {
    final d = _inbox;
    if (!d.existsSync()) return const [];
    final files = d.listSync().whereType<File>().where((f) => f.path.endsWith('.json')).toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    final out = <InboxItem>[];
    for (final f in files) {
      final m = _readFile(f);
      if (m == null || m['format'] != 'linkhub-item' || asInt(m['version']) != 1) {
        _move(f, 'failed', error: '不是 LinkHub 条目或版本不认识');
        continue;
      }
      out.add(InboxItem(f.path, m));
    }
    return out;
  }

  void done(InboxItem it) {
    _move(File(it.path), 'done');
    _cleanDone();
  }

  void failed(InboxItem it, String error) => _move(File(it.path), 'failed', error: error);

  void _move(File f, String sub, {String? error}) {
    if (!f.existsSync()) return;
    final target = Directory(p.join(f.parent.path, sub))..createSync(recursive: true);
    final dest = p.join(target.path, p.basename(f.path));
    try {
      f.renameSync(dest);
    } catch (_) {
      f.copySync(dest);
      f.deleteSync();
    }
    if (error != null) File('${p.withoutExtension(dest)}.error.txt').writeAsStringSync(error);
  }

  void _cleanDone() {
    final d = Directory(p.join(_inbox.path, 'done'));
    if (!d.existsSync()) return;
    final limit = DateTime.now().subtract(const Duration(days: 30));
    for (final f in d.listSync().whereType<File>()) {
      try {
        if (f.lastModifiedSync().isBefore(limit)) f.deleteSync();
      } catch (_) {}
    }
  }

  // ---------------------------------------------------------------- 读别的软件
  RnIndex researchNote() => RnIndex.parse(readJson('researchnote/papers.json'));
}

/// 对比的简短结论：我的小结 + 大模型归纳里的一致之处和分歧（用于联动目录和发给 ResearchNote）。
String comparisonSummary(Comparison c, {int maxItems = 4}) {
  final b = StringBuffer();
  if (c.note.trim().isNotEmpty) b.writeln(c.note.trim());
  final syn = asMap(c.extra['synthesis']);
  void part(String key, String title) {
    final items = [for (final x in asList(syn[key])) if (x is Map) asStr(x['text'])].where((t) => t.isNotEmpty).take(maxItems).toList();
    if (items.isEmpty) return;
    if (b.isNotEmpty) b.writeln();
    b.writeln('$title：');
    for (final t in items) {
      b.writeln('- $t');
    }
  }

  part('consensus', '一致之处');
  part('disagreements', '分歧');
  part('gaps', '共同的不足');
  return b.toString().trim();
}
