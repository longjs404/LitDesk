import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'util.dart';

/// 只读读取 EndNote 20/21 的 .enl 文献库（与 LitDesk 1.0 的规则一致）。
///
/// 已核实的事实（基于用户的 EndNote 21 库 DailyRead.enl）：
///  * .enl 是 SQLite 3 数据库；题录在 refs 表，附件在 file_res 表（路径相对于 <库名>.Data/PDF）。
///  * 部分列使用 EndNote 私有排序规则（ENCI_Base、ENCIN_zh_CN），读取时注册同名排序规则才能打开相关表。
///  * refs 表上有触发器调用 EndNote 私有函数，外部程序改写 refs 不安全——本模块从不写入。
///  * 分组成员（groups.members）是小端 uint32 数组：[头, 数量, 记录号...]；Tags 在 tag_groups / tag_members。
/// 读取方式：先把 .enl 复制成快照，再只读打开快照，不长时间占用原库。EndNote 开着也可以。

class EndNoteException implements Exception {
  EndNoteException(this.message);

  final String message;

  @override
  String toString() => message;
}

const _builtinCollations = {'BINARY', 'NOCASE', 'RTRIM'};
const refsRequired = [
  'id', 'trash_state', 'reference_type', 'author', 'year', 'title', 'secondary_title', 'volume', 'number', 'pages', //
  'keywords', 'abstract', 'label', 'url', 'notes', 'electronic_resource_number', 'added_to_library',
  'record_last_updated',
];
const refsOptional = ['research_notes', 'rating', 'language', 'type_of_work', 'author_address'];

class EnRecord {
  EnRecord({
    required this.enlId,
    required this.trashed,
    required this.refType,
    required this.title,
    required this.authors,
    required this.year,
    required this.journal,
    required this.volume,
    required this.issue,
    required this.pages,
    required this.doi,
    required this.urls,
    required this.abstract,
    required this.keywords,
    required this.label,
    required this.notes,
    required this.readnumRaw,
    required this.rating,
    required this.addedAt,
    required this.updatedAt,
    this.doiRaw = '',
    this.authorAddress = '',
    this.researchNotes = '',
  });

  final int enlId;
  final bool trashed;
  final int refType;
  final String title;
  final List<String> authors;
  final int? year;
  final String journal, volume, issue, pages, doi, abstract, label, notes, readnumRaw;
  final List<String> urls, keywords;
  final int? rating, addedAt, updatedAt;
  final String doiRaw, authorAddress, researchNotes;
  final List<(String, int)> attachments = [];
  final List<String> groups = [];
  final List<String> tags = [];
}

class EnLibrary {
  EnLibrary(this.records, this.groups, this.tags);

  final Map<int, EnRecord> records;
  final List<Map<String, Object>> groups;
  final List<Map<String, String>> tags;
}

int _shim(String? a, String? b) => (a ?? '').toLowerCase().compareTo((b ?? '').toLowerCase());

Set<String> _customCollations(Database db) {
  final names = <String>{};
  for (final r in db.select('select sql from sqlite_master where sql is not null')) {
    for (final m in RegExp(r'COLLATE\s+([A-Za-z_][A-Za-z0-9_]*)', caseSensitive: false).allMatches(asStr(r['sql']))) {
      final n = m.group(1)!;
      if (!_builtinCollations.contains(n.toUpperCase())) names.add(n);
    }
  }
  return names;
}

void _registerCollations(Database db) {
  for (final n in _customCollations(db)) {
    db.createCollation(name: n, function: _shim);
  }
}

String _uri(String path, {bool immutable = false}) {
  final u = Uri.file(File(path).absolute.path).toString();
  return '$u?mode=ro${immutable ? '&immutable=1' : ''}';
}

void _remove(String path) {
  for (final s in ['', '-journal', '-wal', '-shm']) {
    try {
      final f = File('$path$s');
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }
}

/// 按字节复制。不用 File.copy：Windows 上它走系统的 CopyFile，源文件被 EndNote 以写方式打开时会报“正被占用”。
void _rawCopy(String src, String dst) {
  final input = File(src).openSync();
  final out = File(dst).openSync(mode: FileMode.write);
  try {
    final buf = Uint8List(1 << 20);
    while (true) {
      final n = input.readIntoSync(buf);
      if (n <= 0) break;
      out.writeFromSync(buf, 0, n);
    }
  } finally {
    input.closeSync();
    out.closeSync();
  }
}

/// 打开副本做完整性检查。副本旁边若带着未完成事务的日志，SQLite 会在这一步把它回滚到一致状态。
void _checkCopy(String tmp) {
  final db = sqlite3.open(tmp);
  try {
    _registerCollations(db);
    final ok = asStr(db.select('pragma quick_check').first.values.first);
    if (ok != 'ok') throw EndNoteException('完整性检查未通过：$ok');
  } finally {
    db.close();
  }
}

Future<void> _snapBackup(String enl, String tmp, Duration timeout) async {
  final src = sqlite3.open(_uri(enl), uri: true);
  final dst = sqlite3.open(tmp);
  try {
    final done = Completer<void>();
    final sub = src.backup(dst, nPage: -1).listen(null, onError: (Object e) {
      if (!done.isCompleted) done.completeError(e);
    }, onDone: () {
      if (!done.isCompleted) done.complete();
    });
    try {
      await done.future.timeout(timeout);
    } on TimeoutException {
      await sub.cancel();
      throw EndNoteException('database is locked（库正被别的程序占用）');
    }
  } finally {
    dst.close();
    src.close();
  }
}

(int, int) _stat(String path) {
  final s = File(path).statSync();
  return (s.size, s.modified.millisecondsSinceEpoch);
}

Future<void> _snapCopy(String enl, String tmp) async {
  Object? last;
  for (var attempt = 0; attempt < 3; attempt++) {
    _remove(tmp);
    final before = _stat(enl);
    _rawCopy(enl, tmp);
    for (final s in ['-journal', '-wal', '-shm']) {
      if (File('$enl$s').existsSync()) {
        try {
          _rawCopy('$enl$s', '$tmp$s');
        } catch (_) {}
      }
    }
    if (_stat(enl) != before) {
      last = EndNoteException('复制过程中库文件发生了变化');
      await Future<void>.delayed(const Duration(milliseconds: 600));
      continue;
    }
    try {
      _checkCopy(tmp);
      return;
    } catch (e) {
      last = e;
      await Future<void>.delayed(const Duration(milliseconds: 600));
    }
  }
  throw last ?? EndNoteException('复制失败');
}

Future<void> _snapImmutable(String enl, String tmp) async {
  final src = sqlite3.open(_uri(enl, immutable: true), uri: true);
  final dst = sqlite3.open(tmp);
  try {
    await src.backup(dst, nPage: -1).drain<void>();
  } finally {
    dst.close();
    src.close();
  }
  _checkCopy(tmp);
}

const snapshotMethodNames = {'backup': '只读快照', 'copy': '直接复制（库正被占用）', 'immutable': '免锁读取（库正被占用）'};

class SnapshotInfo {
  SnapshotInfo(this.method, this.size, this.mtime, this.attempts);

  final String method;
  final int size;
  final int mtime;
  final List<String> attempts;
}

/// 把 .enl 一致性地复制到 dest，不需要关闭 EndNote。依次尝试三种方式，前一种失败才用后一种；任何方式都不写原库。
Future<SnapshotInfo> takeSnapshot(String enlPath, String dest, {Duration timeout = const Duration(milliseconds: 2500)}) async {
  final f = File(enlPath);
  if (!f.existsSync()) throw EndNoteException('找不到文献库文件：$enlPath');
  List<int> head;
  try {
    final raf = f.openSync();
    head = raf.readSync(16);
    raf.closeSync();
  } catch (e) {
    throw EndNoteException('无法打开文献库文件（$e）。如果 EndNote 正开着这个库，请关闭后重试。');
  }
  if (String.fromCharCodes(head.take(15)) != 'SQLite format 3') {
    throw EndNoteException('这个 .enl 不是 SQLite 格式，可能是旧版 EndNote 的库，本软件无法读取。');
  }
  Directory(p.dirname(dest)).createSync(recursive: true);
  final tmp = '$dest.tmp';
  final attempts = <String>[];
  for (final (method, fn) in <(String, Future<void> Function())>[
    ('backup', () => _snapBackup(enlPath, tmp, timeout)),
    ('copy', () => _snapCopy(enlPath, tmp)),
    ('immutable', () => _snapImmutable(enlPath, tmp)),
  ]) {
    _remove(tmp);
    try {
      await fn();
    } catch (e) {
      attempts.add('${snapshotMethodNames[method]}：$e');
      continue;
    }
    _remove(dest);
    File(tmp).renameSync(dest);
    _remove(tmp);
    final st = f.statSync();
    return SnapshotInfo(method, st.size, st.modified.millisecondsSinceEpoch, attempts);
  }
  _remove(tmp);
  throw EndNoteException('三种读取方式都没有成功（${attempts.join('；')}）。请关闭 EndNote 后重试。');
}

Database openSnapshot(String path) {
  final db = sqlite3.open(_uri(path), uri: true);
  _registerCollations(db);
  return db;
}

class SchemaCheck {
  SchemaCheck(this.problems, this.tables, this.refsColumns);

  final List<String> problems;
  final Set<String> tables;
  final Set<String> refsColumns;

  bool get ok => problems.isEmpty;
  bool get hasGroups => tables.contains('groups');
  bool get hasTags => tables.contains('tag_groups') && tables.contains('tag_members');
}

SchemaCheck checkSchema(Database db, List<String> extraFields) {
  final tables = {for (final r in db.select("select name from sqlite_master where type='table'")) asStr(r['name'])};
  final problems = <String>[];
  var cols = <String>{};
  if (!tables.contains('refs')) {
    problems.add('缺少 refs 表');
  } else {
    cols = {for (final r in db.select('pragma table_info(refs)')) asStr(r['name'])};
    final miss = [for (final c in [...refsRequired, ...extraFields]) if (!cols.contains(c)) c];
    if (miss.isNotEmpty) problems.add('refs 表缺少列：${miss.join(', ')}');
  }
  if (!tables.contains('file_res')) problems.add('缺少 file_res 表（附件）');
  return SchemaCheck(problems, tables, cols);
}

List<String> _lines(Object? v) => [
  for (final s in asStr(v).split(RegExp(r'[\r\n]+'))) if (s.trim().isNotEmpty) s.trim(),
];

String _text(Object? v) => asStr(v).replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim();

String cleanDoi(String v, [List<String> urls = const []]) {
  var s = v.trim().replaceFirst(RegExp(r'^(https?://(dx\.)?doi\.org/|doi:\s*)', caseSensitive: false), '').trim();
  s = s.toLowerCase();
  if (s.isEmpty) {
    for (final u in urls) {
      final m = RegExp(r'doi\.org/(10\.\d{4,9}/\S+)', caseSensitive: false).firstMatch(u);
      if (m != null) return m.group(1)!.toLowerCase().replaceFirst(RegExp(r'[.,;]+$'), '');
    }
  }
  return s;
}

List<String> splitKeywords(String v) {
  final out = <String>[];
  final seen = <String>{};
  for (final part in v.split(RegExp(r'[\r\n;；]+'))) {
    final commas = RegExp(r'[,，、]').allMatches(part).length;
    for (final k0 in commas >= 1 ? part.split(RegExp(r'[,，、]')) : [part]) {
      final k = k0.trim();
      if (k.isNotEmpty && seen.add(k.toLowerCase())) out.add(k);
    }
  }
  return out;
}

String _blobText(Object? v) {
  if (v is List<int>) return String.fromCharCodes(v);
  return asStr(v);
}

(String, String, String, List<String>) _specName(Object? blob) {
  final s = _blobText(blob);
  String unescape(String x) => x
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&amp;', '&');
  final name = RegExp(r'<name>(.*?)</name>', dotAll: true).firstMatch(s)?.group(1);
  final gid = RegExp(r'<id>(.*?)</id>', dotAll: true).firstMatch(s)?.group(1) ?? '';
  final color = RegExp(r'<rule>COLOR;([0-9a-fA-F]{6})</rule>').firstMatch(s)?.group(1) ?? '';
  final members = [for (final m in RegExp(r'<member>(.*?)</member>').allMatches(s)) m.group(1)!];
  return (name == null ? '' : unescape(name), gid, color, members);
}

List<int> _decodeMembers(Object? blob, Set<int> valid) {
  if (blob is! List<int> || blob.isEmpty || blob.length % 4 != 0) return const [];
  final bd = ByteData.sublistView(Uint8List.fromList(blob));
  final arr = [for (var i = 0; i < blob.length; i += 4) bd.getUint32(i, Endian.little)];
  final ids = (arr.length >= 2 && arr[1] == arr.length - 2) ? arr.sublist(2) : arr;
  return [for (final i in ids) if (valid.contains(i)) i];
}

final _fieldNameRe = RegExp(r'^[a-z][a-z0-9_]*$');

EnLibrary readLibrary(
  Database db, {
  String readnumField = 'custom_3',
  String labelField = 'label',
  String notesField = 'notes',
}) {
  for (final f in [readnumField, labelField, notesField]) {
    if (!_fieldNameRe.hasMatch(f)) throw EndNoteException('字段名不合法：$f');
  }
  final schema = checkSchema(db, [readnumField, labelField, notesField]);
  if (!schema.ok) throw EndNoteException('文献库结构与预期不符，已停止读取：${schema.problems.join('；')}');
  final opt = [for (final c in refsOptional) if (schema.refsColumns.contains(c)) c];
  final sel = <String>{...refsRequired, ...opt, readnumField, labelField, notesField}.join(', ');
  final records = <int, EnRecord>{};
  for (final r in db.select('select $sel from refs')) {
    final urls = _lines(r['url']);
    final ym = RegExp(r'(1[5-9]|20)\d{2}').firstMatch(asStr(r['year']));
    final id = r['id'] as int;
    records[id] = EnRecord(
      enlId: id,
      trashed: (asInt(r['trash_state']) ?? 0) != 0,
      refType: asInt(r['reference_type']) ?? 0,
      title: _text(r['title']).replaceAll('\n', ' '),
      authors: _lines(r['author']),
      year: ym == null ? null : int.parse(ym.group(0)!),
      journal: _text(r['secondary_title']).replaceAll('\n', ' '),
      volume: _text(r['volume']),
      issue: _text(r['number']),
      pages: _text(r['pages']),
      doi: cleanDoi(asStr(r['electronic_resource_number']), urls),
      urls: urls,
      abstract: _text(r['abstract']),
      keywords: splitKeywords(asStr(r['keywords'])),
      label: _text(r[labelField]),
      notes: _text(r[notesField]),
      researchNotes: opt.contains('research_notes') ? _text(r['research_notes']) : '',
      readnumRaw: _text(r[readnumField]),
      rating: opt.contains('rating') ? asInt(r['rating']) : null,
      addedAt: asInt(r['added_to_library']),
      updatedAt: asInt(r['record_last_updated']),
      doiRaw: asStr(r['electronic_resource_number']).replaceAll(RegExp(r'[\r\n]'), ' '),
      authorAddress: opt.contains('author_address') ? _text(r['author_address']) : '',
    );
  }
  for (final r in db.select('select refs_id, file_path, file_pos from file_res order by refs_id, file_pos')) {
    final rec = records[r['refs_id']];
    if (rec != null && asStr(r['file_path']).isNotEmpty) {
      rec.attachments.add((asStr(r['file_path']), asInt(r['file_pos']) ?? 0));
    }
  }
  final valid = records.keys.toSet();
  final groups = <Map<String, Object>>[];
  final tags = <String, Map<String, String>>{};
  if (schema.hasGroups) {
    final setOf = <String, String>{};
    try {
      for (final r in db.select('select value from misc where code=17')) {
        final (sname, _, _, members) = _specName(r['value']);
        for (final m in members) {
          setOf[m] = sname;
        }
      }
    } catch (_) {}
    for (final r in db.select('select spec, members from groups')) {
      final (name, gid, _, _) = _specName(r['spec']);
      final ids = _decodeMembers(r['members'], valid);
      if (name.isEmpty) continue;
      final full = setOf.containsKey(gid) ? '${setOf[gid]} / $name' : name;
      groups.add({'name': full, 'count': ids.length});
      for (final i in ids) {
        records[i]!.groups.add(full);
      }
    }
  }
  if (schema.hasTags) {
    for (final r in db.select('select group_id, spec from tag_groups')) {
      final (name, _, color, _) = _specName(r['spec']);
      tags['${r['group_id']}'] = {'name': name, 'color': color};
    }
    for (final r in db.select('select rowid, tag_ids from tag_members')) {
      final rec = records[r['rowid']];
      if (rec == null) continue;
      for (final t in asStr(r['tag_ids']).split(RegExp(r'\s+'))) {
        if (tags.containsKey(t)) rec.tags.add(tags[t]!['name']!);
      }
    }
  }
  return EnLibrary(records, groups, tags.values.toList());
}

final _readnumRe = RegExp(r'^\s*(\d{1,9})\s*(?:[-—–_:：\s]\s*(.+?))?\s*$');

/// '10028-需要再精读' → (10028, '需要再精读')；无法解析返回 (null, '')。
(int?, String) parseReadnum(String raw) {
  final m = _readnumRe.firstMatch(raw);
  if (m == null) return (null, '');
  return (int.parse(m.group(1)!), (m.group(2) ?? '').trim());
}

final _importNoiseRe = RegExp(
  r'^(times cited|cited reference count|isi document delivery|export date|using smart source parsing)',
  caseSensitive: false,
);

/// 区分用户自己写的笔记与数据库导入时带来的杂项。user | import | other | ''
String classifyNotes(String notes) {
  final s = notes.trim();
  if (s.isEmpty) return '';
  if (hasCjk(s)) return 'user';
  if (_importNoiseRe.hasMatch(s) || RegExp(r'\b(Times Cited|Cited Reference Count)\b').hasMatch(s)) return 'import';
  if (RegExp(r'\beng\b.*\b(19|20)\d{2}/\d{2}/\d{2}\b').hasMatch(s)) return 'import';
  return 'other';
}

String dataDirFor(String enlPath, [String override = '']) {
  if (override.trim().isNotEmpty) return override.trim();
  return p.setExtension(enlPath, '.Data');
}

/// 附件相对路径 → 绝对路径；拒绝越出 PDF 目录的路径。绝对路径（链接型附件）原样返回。
String? resolveAttachment(String pdfRoot, String rel0) {
  var rel = rel0.trim().replaceFirst(RegExp(r'^internal-pdf://'), '');
  if (RegExp(r'^(file:///|[A-Za-z]:[\\/]|/)').hasMatch(rel)) return rel.replaceFirst(RegExp(r'^file:///'), '');
  rel = rel.replaceAll('\\', '/');
  final root = p.normalize(p.absolute(pdfRoot));
  final full = p.normalize(p.join(root, rel));
  if (!p.isWithin(root, full)) return null;
  return full;
}
