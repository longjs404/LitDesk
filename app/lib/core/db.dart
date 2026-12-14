import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'util.dart';

/// LitDesk 自己的数据库（litdesk.db）。EndNote 只读，所有写入都在这里。
const schemaVersion = 2;

const _schema = '''
create table if not exists meta(key text primary key, value text);
create table if not exists papers(
  uid text primary key, enl_id integer, status text not null default 'active',
  title text not null default '', authors text not null default '[]', first_author text not null default '',
  year integer, journal text not null default '', volume text not null default '', issue text not null default '',
  pages text not null default '', doi text not null default '', urls text not null default '[]',
  abstract text not null default '', keywords text not null default '[]', label text not null default '',
  notes text not null default '', notes_kind text not null default '', readnum integer,
  readnum_raw text not null default '', readnum_note text not null default '', rating integer, ref_type integer,
  groups text not null default '[]', en_tags text not null default '[]', author_address text not null default '',
  text_source text not null default '', md_kind text not null default '', no_api integer not null default 0,
  added_at integer, updated_at integer, fingerprint text not null default '', meta_hash text not null default '',
  first_seen text, last_seen text
);
create index if not exists papers_enl on papers(enl_id);
create index if not exists papers_doi on papers(doi);
create table if not exists attachments(
  id integer primary key, paper_uid text not null, rel_path text not null, kind text not null, pos integer,
  abs_path text not null default '', present integer not null default 0, size integer, mtime integer,
  status text not null default '', info text not null default '{}', indexed_sig text not null default '',
  unique(paper_uid, rel_path)
);
create table if not exists chunks(
  id integer primary key, paper_uid text not null, source_kind text not null, source_ref text not null default '',
  section text not null default '', ord integer not null default 0, locator text not null default '{}',
  text text not null, text_hash text not null default ''
);
create index if not exists chunks_paper on chunks(paper_uid, source_kind);
create virtual table if not exists chunks_fts using fts5(body, tokenize='porter unicode61 remove_diacritics 2');
create table if not exists vocab(
  id integer primary key, term text not null unique, kind text not null default '主题', parent_id integer,
  origin text not null default 'user', tbl text not null default ''
);
create table if not exists vocab_alias(alias text not null, vocab_id integer not null, primary key(alias, vocab_id));
create table if not exists issues(
  id integer primary key, kind text not null, severity text not null default 'info', paper_uid text,
  detail text not null default '{}'
);
create table if not exists sync_runs(
  id integer primary key, started text, finished text, ok integer, method text, stats text, error text
);
create table if not exists translations(
  hash text primary key, src text not null, dst text not null, model text not null default '', created text
);
create table if not exists comparisons(
  id integer primary key, name text not null, uids text not null default '[]', dims text not null default '[]',
  cells text not null default '{}', extra text not null default '{}', note text not null default '',
  created text, updated text, origin text not null default ''
);
create table if not exists paper_sets(id integer primary key, name text not null unique, uids text not null, created text);
create table if not exists comparison_history(
  id integer primary key, comparison_id integer not null, at text not null, what text not null, snapshot text not null
);
create table if not exists paper_corr(
  paper_uid text primary key, names text not null default '[]', basis text not null default '',
  evidence text not null default '', updated text
);
create table if not exists corr_cache(
  attachment_id integer primary key, sig text not null default '', names text not null default '[]',
  evidence text not null default ''
);
create table if not exists author_alias(alias_key text primary key, canonical_key text not null, canonical_name text not null default '');
create table if not exists author_distinct(a text not null, b text not null, created text, primary key(a, b));
create table if not exists plan_lists(id integer primary key, name text not null unique, ord integer not null default 0, created text);
create table if not exists plan_items(
  id integer primary key, list_id integer not null, paper_uid text not null, status text not null default '待读',
  priority integer not null default 2, due text not null default '', note text not null default '',
  ord integer not null default 0, added text, started text not null default '', finished text not null default '',
  reviewme_sent text not null default '', unique(list_id, paper_uid)
);
create index if not exists plan_items_paper on plan_items(paper_uid);
create table if not exists word_lists(
  list_id text primary key, name text not null, scope text not null default '{}', level integer not null default 2,
  items text not null default '[]', refs text not null default '[]', stats text not null default '{}',
  created text, updated text, sent text not null default ''
);
''';

class LitDb {
  LitDb._(this.db, this.path);

  final Database db;
  final String path;

  static LitDb open(String path) {
    Directory(p.dirname(path)).createSync(recursive: true);
    final db = sqlite3.open(path);
    db.execute('pragma journal_mode=wal');
    db.execute('pragma busy_timeout=5000');
    db.execute('pragma foreign_keys=off');
    db.execute(_schema);
    _migrate(db);
    db.execute(
      "insert into meta(key, value) values('schema', ?) on conflict(key) do update set value=excluded.value",
      ['$schemaVersion'],
    );
    return LitDb._(db, path);
  }

  static LitDb memory() {
    final db = sqlite3.openInMemory();
    db.execute(_schema);
    _migrate(db);
    return LitDb._(db, ':memory:');
  }

  /// 旧库补列（create table if not exists 不会给已有的表加列）。
  static void _migrate(Database db) {
    final cols = {for (final r in db.select('pragma table_info(attachments)')) r['name'] as String};
    if (!cols.contains('ctime')) db.execute('alter table attachments add column ctime integer');
  }

  void close() => db.close();

  ResultSet select(String sql, [List<Object?> args = const []]) => db.select(sql, args);

  void exec(String sql, [List<Object?> args = const []]) => db.execute(sql, args);

  T tx<T>(T Function() fn) {
    db.execute('begin');
    try {
      final r = fn();
      db.execute('commit');
      return r;
    } catch (_) {
      db.execute('rollback');
      rethrow;
    }
  }

  Map<String, dynamic> getMeta(String key) {
    final r = db.select('select value from meta where key=?', [key]);
    return r.isEmpty ? <String, dynamic>{} : asMap(r.first['value']);
  }

  void setMeta(String key, Object value) => db.execute(
    'insert into meta(key, value) values(?, ?) on conflict(key) do update set value=excluded.value',
    [key, jsonStr(value)],
  );
}

/// 一篇文献（papers 表的一行，JSON 字段已解析）。
class Paper {
  Paper.fromRow(Row r)
    : uid = asStr(r['uid']),
      enlId = r['enl_id'] as int?,
      status = asStr(r['status']),
      title = asStr(r['title']),
      authors = strList(r['authors']),
      firstAuthor = asStr(r['first_author']),
      year = r['year'] as int?,
      journal = asStr(r['journal']),
      volume = asStr(r['volume']),
      issue = asStr(r['issue']),
      pages = asStr(r['pages']),
      doi = asStr(r['doi']),
      urls = strList(r['urls']),
      abstract = asStr(r['abstract']),
      keywords = strList(r['keywords']),
      label = asStr(r['label']),
      notes = asStr(r['notes']),
      notesKind = asStr(r['notes_kind']),
      readnum = r['readnum'] as int?,
      readnumRaw = asStr(r['readnum_raw']),
      readnumNote = asStr(r['readnum_note']),
      rating = r['rating'] as int?,
      groups = strList(r['groups']),
      enTags = strList(r['en_tags']),
      authorAddress = asStr(r['author_address']),
      textSource = asStr(r['text_source']),
      mdKind = asStr(r['md_kind']),
      noApi = (r['no_api'] as int? ?? 0) != 0,
      addedAt = r['added_at'] as int?;

  final String uid;
  final int? enlId;
  final String status;
  final String title;
  final List<String> authors;
  final String firstAuthor;
  final int? year;
  final String journal, volume, issue, pages, doi, abstract, label, notes, notesKind;
  final List<String> urls, keywords, groups, enTags;
  final int? readnum;
  final String readnumRaw, readnumNote;
  final int? rating;
  final String authorAddress, textSource, mdKind;
  final bool noApi;
  final int? addedAt;

  bool get hasUserNotes => notes.isNotEmpty && notesKind != 'import';

  /// 简短的显示名：第一作者姓 + 年份（如“Ma 2019”）。
  String get shortName {
    final s = surnameOf(firstAuthor);
    return [if (s.isNotEmpty) s, if (year != null) '$year'].join(' ').trim().isEmpty
        ? clip(title, 20)
        : [if (s.isNotEmpty) s, if (year != null) '$year'].join(' ');
  }

  /// EndNote 临时引文（粘到 Word 后用 Update Citations 转成正式引文）。
  String get tempCitation {
    final s = surnameOf(firstAuthor);
    return '{${s.isEmpty ? clip(title, 20) : s}, ${year ?? ''} #${enlId ?? ''}}';
  }

  Map<String, Object?> toBrief() => {
    'uid': uid,
    'enl_id': enlId,
    'title': title,
    'authors': authors,
    'year': year,
    'journal': journal,
    'doi': doi,
    'readnum': readnumRaw,
    'label': label,
  };
}

Paper? paperByUid(LitDb db, String uid) {
  final r = db.select('select * from papers where uid=?', [uid]);
  return r.isEmpty ? null : Paper.fromRow(r.first);
}

List<Paper> papersByUids(LitDb db, List<String> uids) {
  if (uids.isEmpty) return const [];
  final out = <String, Paper>{};
  for (var i = 0; i < uids.length; i += 500) {
    final part = uids.sublist(i, (i + 500).clamp(0, uids.length));
    for (final r in db.select('select * from papers where uid in (${List.filled(part.length, '?').join(',')})', part)) {
      out[asStr(r['uid'])] = Paper.fromRow(r);
    }
  }
  return [for (final u in uids) if (out[u] != null) out[u]!];
}

const sourceLabels = {
  'meta': '题录',
  'abstract': '摘要（EndNote）',
  'notes': '我的笔记（EndNote Notes）',
  'md_ai': 'AI 要点（markdown.md）',
  'md_note': '手写笔记（markdown.md）',
  'pdf': 'PDF 原文',
  'ai': '本软件生成的要点',
  'llm': '大模型',
  'manual': '手动填写',
  'rn': 'ResearchNote 讨论记录',
  'translation': '机器翻译',
};
