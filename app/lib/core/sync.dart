import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' show Row;

import 'authors.dart';
import 'db.dart';
import 'endnote.dart';
import 'mdnotes.dart';
import 'pdf_text.dart';
import 'tokenize.dart';
import 'util.dart';

/// EndNote → 本地索引的同步。对 EndNote 只读；所有写入都在 LitDesk 自己的数据库里。
///
/// 文献身份的匹配（不只依赖 ReadNum）：
///  1. EndNote 记录号（refs.id，自增且不复用）是首选的对应依据；
///  2. 记录号相同而 DOI、标题都对不上时，视为“同号不同文”，旧条目脱钩保留、另行匹配；
///  3. 新出现的记录先尝试认领脱钩的旧条目：DOI 唯一匹配 → 标题+年份+第一作者指纹唯一匹配；多个候选时不猜。

class LibrarySettings {
  LibrarySettings({
    required this.enlPath,
    this.dataDir = '',
    this.readnumField = 'custom_3',
    this.labelField = 'label',
    this.notesField = 'notes',
    this.mdPatterns = const ['markdown.md', '*.md'],
    this.pdfMode = 'fallback',
  });

  final String enlPath, dataDir, readnumField, labelField, notesField, pdfMode;
  final List<String> mdPatterns;
}

typedef Progress = void Function(String stage, int done, int total, [String detail]);
typedef PdfExtractor = Future<PdfExtract> Function(String path);

String fingerprint(String title, int? year, String firstAuthor) =>
    '${normKey(title)}|${year ?? ''}|${normKey(firstAuthor.split(',').first)}';

bool _sameIdentity(Map<String, Object?> row, EnRecord rec) {
  final doi = asStr(row['doi']);
  if (doi.isNotEmpty && rec.doi.isNotEmpty) return doi == rec.doi || titleSim(asStr(row['title']), rec.title) >= 0.6;
  if (asStr(row['title']).isEmpty && rec.title.isEmpty) return true;
  return titleSim(asStr(row['title']), rec.title) >= 0.6;
}

RegExp _glob(String pattern) => RegExp(
  '^${RegExp.escape(pattern.toLowerCase()).replaceAll(r'\*', '.*').replaceAll(r'\?', '.')}\$',
);

String _uuid() {
  final r = Random.secure();
  return List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
}

class SyncIssue {
  SyncIssue(this.kind, this.severity, this.uid, this.detail);

  final String kind, severity;
  final String? uid;
  final Map<String, Object?> detail;
}

class SyncResult {
  final Map<String, Object?> stats = {};
  final List<SyncIssue> issues = [];
}

class Syncer {
  Syncer(this.db, this.lib, {this.snapshotPath, Progress? progress, PdfExtractor? pdf, PdfEdgeReader? pdfEdge, this.shouldStop})
    : progress = progress ?? ((_, _, _, [_ = '']) {}),
      pdf = pdf ?? ((path) => extractPdf(path)),
      pdfEdge = pdfEdge ?? ((path) => pdfEdgeText(path));

  final LitDb db;
  final LibrarySettings lib;
  final String? snapshotPath;
  final Progress progress;
  final PdfExtractor pdf;
  final PdfEdgeReader pdfEdge;
  final bool Function()? shouldStop;
  final result = SyncResult();
  final Set<String> changed = {};
  final Map<int, String> _uidOf = {};

  /// 这次同步发生的事（给联动目录的活动记录用）：(paper_added | paper_read | note, uid)。第一次同步不记。
  final List<(String, String)> events = [];
  bool _firstSync = false;

  void issue(String kind, String severity, String? uid, Map<String, Object?> detail) =>
      result.issues.add(SyncIssue(kind, severity, uid, detail));

  Future<SyncResult> run({bool full = false}) async {
    db.exec('insert into sync_runs(started) values(?)', [nowIso()]);
    final runId = db.db.lastInsertRowId;
    try {
      if (lib.enlPath.trim().isEmpty) throw EndNoteException('还没有设置 EndNote 文献库路径。');
      progress('读取 EndNote 文献库', 0, 1);
      final snapPath = snapshotPath ?? p.join(p.dirname(db.path), 'snapshots', 'endnote_snapshot.sqlite');
      final snap = await takeSnapshot(lib.enlPath, snapPath);
      final sdb = openSnapshot(snapPath);
      EnLibrary data;
      try {
        data = readLibrary(sdb, readnumField: lib.readnumField, labelField: lib.labelField, notesField: lib.notesField);
      } finally {
        sdb.close();
      }
      result.stats['snapshot_method'] = snap.method;
      result.stats['snapshot_attempts'] = snap.attempts;
      db.tx(() => _papers(data));
      db.tx(() => _attachments(data));
      await _index(full);
      if (!(shouldStop?.call() ?? false)) {
        progress('识别通讯作者', 0, 1);
        result.stats['corr'] = await detectCorr(
          db,
          pdfEdge: lib.pdfMode == 'off' ? null : pdfEdge,
          progress: (done, total, detail) => progress('识别通讯作者', done, total, detail),
          shouldStop: shouldStop,
        );
      }
      db.tx(() {
        db.exec('delete from issues');
        for (final i in result.issues) {
          db.exec('insert into issues(kind, severity, paper_uid, detail) values(?,?,?,?)', [
            i.kind,
            i.severity,
            i.uid,
            jsonStr(i.detail),
          ]);
        }
      });
      result.stats['issues'] = result.issues.length;
      db.setMeta('library', {
        'groups': data.groups,
        'tags': data.tags,
        'enl_path': lib.enlPath,
        'enl_mtime': snap.mtime,
        'enl_size': snap.size,
        'synced_at': nowIso(),
      });
      db.exec('update sync_runs set finished=?, ok=1, method=?, stats=? where id=?', [
        nowIso(),
        snap.method,
        jsonStr(result.stats),
        runId,
      ]);
      return result;
    } catch (e) {
      db.exec('update sync_runs set finished=?, ok=0, error=? where id=?', [nowIso(), '$e', runId]);
      rethrow;
    }
  }

  // ------------------------------------------------------------------ 题录
  void _papers(EnLibrary data) {
    final records = data.records;
    final existing = <int, Map<String, Object?>>{
      for (final r in db.select('select * from papers where enl_id is not null')) r['enl_id'] as int: Map.of(r),
    };
    final gone = {
      for (final e in existing.entries)
        if (!records.containsKey(e.key)) e.key: e.value,
    };
    final orphans = <Map<String, Object?>>[
      for (final r in db.select('select * from papers where enl_id is null')) Map.of(r),
      ...gone.values,
    ];
    final adopted = <String>{};
    final now = nowIso();
    _firstSync = (db.select('select count(*) as n from papers').first['n'] as int) == 0;
    var nNew = 0, nUpd = 0, nRelinked = 0;
    // 先找出所有“同号不同文”的旧条目，再统一认领：两篇文献的记录号互换时也能各自对上
    for (final rec in records.values) {
      final row = existing[rec.enlId];
      if (row != null && !_sameIdentity(row, rec)) {
        db.exec("update papers set status='missing', enl_id=NULL where uid=?", [row['uid']]);
        orphans.add(row);
        existing.remove(rec.enlId);
        issue('identity_changed', 'warn', asStr(row['uid']), {
          'enl_id': rec.enlId,
          'old_title': row['title'],
          'new_title': rec.title,
        });
      }
    }
    for (final rec in records.values) {
      final first = rec.authors.isEmpty ? '' : rec.authors.first;
      final fp = fingerprint(rec.title, rec.year, first);
      final (num, note) = parseReadnum(rec.readnumRaw);
      final row = existing[rec.enlId];
      String? uid = row == null ? null : asStr(row['uid']);
      if (uid == null) {
        var cands = [for (final o in orphans) if (rec.doi.isNotEmpty && asStr(o['doi']) == rec.doi) o];
        if (cands.isEmpty && normKey(rec.title).isNotEmpty) {
          cands = [for (final o in orphans) if (asStr(o['fingerprint']) == fp) o];
        }
        if (cands.length == 1) {
          uid = asStr(cands.first['uid']);
          orphans.remove(cands.first);
          adopted.add(uid);
          nRelinked++;
          issue('relinked', 'info', uid, {
            'enl_id': rec.enlId,
            'title': rec.title,
            'by': rec.doi.isNotEmpty && asStr(cands.first['doi']) == rec.doi ? 'DOI' : '标题+年份+作者',
          });
        } else if (cands.length > 1) {
          issue('ambiguous_match', 'warn', null, {
            'enl_id': rec.enlId,
            'title': rec.title,
            'candidates': [for (final c in cands.take(5)) c['title']],
          });
        }
      }
      final fields = <String, Object?>{
        'enl_id': rec.enlId,
        'status': rec.trashed ? 'trashed' : 'active',
        'readnum': num,
        'readnum_raw': rec.readnumRaw,
        'readnum_note': note,
        'ref_type': rec.refType,
        'title': rec.title,
        'authors': jsonStr(rec.authors),
        'first_author': first,
        'year': rec.year,
        'journal': rec.journal,
        'volume': rec.volume,
        'issue': rec.issue,
        'pages': rec.pages,
        'doi': rec.doi,
        'urls': jsonStr(rec.urls),
        'abstract': rec.abstract,
        'keywords': jsonStr(rec.keywords),
        'label': rec.label,
        'notes': rec.notes,
        'notes_kind': classifyNotes(rec.notes),
        'rating': rec.rating,
        'groups': jsonStr(rec.groups),
        'en_tags': jsonStr(rec.tags),
        'added_at': rec.addedAt,
        'updated_at': rec.updatedAt,
        'fingerprint': fp,
        'author_address': rec.authorAddress,
      };
      fields['meta_hash'] = sha1Hex(jsonStr(fields));
      if (uid == null) {
        uid = _uuid();
        final cols = ['uid', 'first_seen', 'last_seen', ...fields.keys];
        db.exec('insert into papers(${cols.join(',')}) values(${List.filled(cols.length, '?').join(',')})', [
          uid,
          now,
          now,
          ...fields.values,
        ]);
        nNew++;
        changed.add(uid);
        if (!_firstSync && !rec.trashed) {
          events.add(('paper_added', uid));
          if (num != null) events.add(('paper_read', uid));
        }
      } else {
        final oldHash = row == null ? '' : asStr(row['meta_hash']);
        if (oldHash != fields['meta_hash']) {
          db.exec('update papers set ${fields.keys.map((k) => '$k=?').join(',')}, last_seen=? where uid=?', [
            ...fields.values,
            now,
            uid,
          ]);
          nUpd++;
          changed.add(uid);
          if (!_firstSync && !rec.trashed && row != null && row['readnum'] == null && num != null) events.add(('paper_read', uid));
        } else {
          db.exec('update papers set last_seen=? where uid=?', [now, uid]);
        }
      }
      _uidOf[rec.enlId] = uid;
      if (rec.readnumRaw.isNotEmpty && num == null && !rec.trashed) {
        issue('readnum_unparsed', 'warn', uid, {'readnum_raw': rec.readnumRaw, 'title': rec.title});
      }
    }
    final dup = <int, List<Row>>{};
    for (final r in db.select("select uid, readnum, title from papers where status='active' and readnum is not null")) {
      dup.putIfAbsent(r['readnum'] as int, () => []).add(r);
    }
    for (final e in dup.entries) {
      if (e.value.length > 1) {
        issue('readnum_duplicate', 'warn', asStr(e.value.first['uid']), {
          'readnum': e.key,
          'titles': [for (final r in e.value.take(5)) r['title']],
        });
      }
    }
    var removed = 0;
    for (final r in gone.values) {
      if (adopted.contains(asStr(r['uid']))) continue;
      removed++;
      db.exec("update papers set status='missing', enl_id=NULL where uid=?", [r['uid']]);
      _dropChunks("paper_uid=? and source_kind not in ('ai')", [r['uid']]);
    }
    result.stats.addAll({
      'records': records.length,
      'active': records.values.where((r) => !r.trashed).length,
      'trashed': records.values.where((r) => r.trashed).length,
      'new': nNew,
      'updated': nUpd,
      'relinked': nRelinked,
      'removed': removed,
    });
  }

  // ------------------------------------------------------------------ 附件
  void _attachments(EnLibrary data) {
    final dataDir = dataDirFor(lib.enlPath, lib.dataDir);
    final pdfRoot = p.join(dataDir, 'PDF');
    result.stats['data_dir'] = dataDir;
    final rootOk = Directory(pdfRoot).existsSync();
    if (!rootOk) issue('data_dir_missing', 'error', null, {'path': pdfRoot});
    final seenPaths = <String, List<String>>{};
    final referencedDirs = <String>{};
    var nMissing = 0;
    for (final rec in data.records.values) {
      final uid = _uidOf[rec.enlId]!;
      for (final (rel, _) in rec.attachments) {
        final parts = rel.replaceAll('\\', '/').split('/');
        if (parts.length > 1) referencedDirs.add(parts.first.toLowerCase());
      }
      if (rec.trashed) continue;
      final keep = <String>[];
      for (final (rel, pos) in rec.attachments) {
        final low = rel.toLowerCase();
        final kind = (low.endsWith('.md') || low.endsWith('.markdown'))
            ? 'md'
            : low.endsWith('.pdf')
            ? 'pdf'
            : 'other';
        final abs = resolveAttachment(pdfRoot, rel);
        if (abs == null) {
          issue('path_invalid', 'warn', uid, {'rel_path': rel, 'title': rec.title});
          continue;
        }
        seenPaths.putIfAbsent(rel.replaceAll('\\', '/').toLowerCase(), () => []).add(uid);
        var present = false;
        int? size, mtime, ctime;
        try {
          final f = File(abs);
          if (f.existsSync()) {
            final st = f.statSync();
            present = true;
            size = st.size;
            mtime = st.modified.millisecondsSinceEpoch;
            // Windows 上 changed 是文件的创建时间：md 笔记的创建时间近似“读完的时间”（阅读看板用）
            final c = st.changed.millisecondsSinceEpoch;
            ctime = c > 0 && c < mtime ? c : mtime;
          }
        } catch (_) {}
        if (!present && rootOk) {
          nMissing++;
          issue('attachment_missing', 'warn', uid, {
            'rel_path': rel,
            'file_kind': kind,
            'title': rec.title,
            'readnum': rec.readnumRaw,
          });
        }
        db.exec(
          'insert into attachments(paper_uid, rel_path, kind, pos, abs_path, present, size, mtime, ctime, status) '
          'values(?,?,?,?,?,?,?,?,?,?) on conflict(paper_uid, rel_path) do update set kind=excluded.kind, '
          'pos=excluded.pos, abs_path=excluded.abs_path, present=excluded.present, size=excluded.size, '
          'mtime=excluded.mtime, ctime=coalesce(min(attachments.ctime, excluded.ctime), excluded.ctime, attachments.ctime), '
          "status=case when excluded.present=0 then 'missing' else status end",
          [uid, rel, kind, pos, abs, present ? 1 : 0, size, mtime, ctime, present ? '' : 'missing'],
        );
        keep.add(rel);
      }
      for (final r in db.select('select id, rel_path from attachments where paper_uid=?', [uid])) {
        if (!keep.contains(asStr(r['rel_path']))) {
          _dropChunks("source_ref=? and source_kind in ('md_ai','md_note','pdf')", ['${r['id']}']);
          db.exec('delete from attachments where id=?', [r['id']]);
        }
      }
    }
    for (final e in seenPaths.entries) {
      if (e.value.toSet().length > 1) {
        issue('path_shared', 'warn', e.value.first, {'rel_path': e.key, 'n_records': e.value.toSet().length});
      }
    }
    if (rootOk) {
      final unlinked = <Map<String, Object>>[];
      try {
        for (final d in Directory(pdfRoot).listSync().whereType<Directory>()) {
          if (referencedDirs.contains(p.basename(d.path).toLowerCase())) continue;
          final files = [
            for (final f in d.listSync().whereType<File>())
              if (['.md', '.pdf'].contains(p.extension(f.path).toLowerCase())) p.basename(f.path),
          ];
          if (files.isNotEmpty) unlinked.add({'folder': p.basename(d.path), 'files': files.take(3).toList()});
        }
      } catch (_) {}
      if (unlinked.isNotEmpty) {
        issue('unlinked_files', 'info', null, {'count': unlinked.length, 'examples': unlinked.take(30).toList()});
      }
    }
    result.stats['attachments_missing'] = nMissing;
  }

  // ------------------------------------------------------------------ 索引
  void _dropChunks(String where, List<Object?> args) {
    final ids = [for (final r in db.select('select id from chunks where $where', args)) r['id'] as int];
    for (var i = 0; i < ids.length; i += 500) {
      final part = ids.sublist(i, min(i + 500, ids.length));
      final q = List.filled(part.length, '?').join(',');
      db.exec('delete from chunks_fts where rowid in ($q)', part);
      db.exec('delete from chunks where id in ($q)', part);
    }
  }

  void _addChunk(String uid, String kind, String ref, String section, int ord, Map<String, Object?> loc, String text0,
      [String heading = '']) {
    final text = text0.trim();
    if (text.isEmpty) return;
    db.exec(
      'insert into chunks(paper_uid, source_kind, source_ref, section, ord, locator, text, text_hash) values(?,?,?,?,?,?,?,?)',
      [uid, kind, ref, section, ord, jsonStr(loc), text, sha1Hex('$heading\n$text')],
    );
    db.exec('insert into chunks_fts(rowid, body) values(?,?)', [db.db.lastInsertRowId, toIndexText('$heading\n$text')]);
  }

  void _indexFields(Paper pp) {
    _dropChunks("paper_uid=? and source_kind in ('meta','abstract','notes')", [pp.uid]);
    final meta = [
      pp.title,
      pp.authors.take(12).join('; '),
      [pp.journal, pp.year ?? ''].where((x) => '$x'.isNotEmpty).join(' '),
      if (pp.keywords.isNotEmpty) '关键词：${pp.keywords.join('; ')}',
      if (pp.label.isNotEmpty) 'Label：${pp.label}',
      if (pp.enTags.isNotEmpty) 'Tags：${pp.enTags.join('; ')}',
      if (pp.readnumRaw.isNotEmpty) 'ReadNum ${pp.readnumRaw}',
    ].where((x) => x.isNotEmpty).join('\n');
    _addChunk(pp.uid, 'meta', 'meta', 'basic', 0, {'field': '题录'}, meta);
    if (pp.abstract.isNotEmpty) _addChunk(pp.uid, 'abstract', 'abstract', 'abstract', 0, {'field': 'Abstract'}, pp.abstract);
    if (pp.notes.isNotEmpty && (pp.notesKind == 'user' || pp.notesKind == 'other')) {
      _addChunk(pp.uid, 'notes', 'notes', '', 0, {'field': 'Notes'}, pp.notes);
    }
  }

  Future<void> _index(bool full) async {
    final papers = [for (final r in db.select("select * from papers where status='active'")) Paper.fromRow(r)];
    final patterns = [for (final x in lib.mdPatterns.isEmpty ? ['*.md'] : lib.mdPatterns) _glob(x)];
    var nMd = 0, nPdf = 0, nPdfNew = 0;
    db.tx(() => _dropChunks("paper_uid in (select uid from papers where status!='active') and source_kind != 'ai'", []));
    final todoPdf = <(Paper, Map<String, Object?>, String)>[];
    db.exec('begin');
    try {
      for (var n = 0; n < papers.length; n++) {
        final pp = papers[n];
        if (full ||
            changed.contains(pp.uid) ||
            db.select("select 1 from chunks where paper_uid=? and source_kind='meta'", [pp.uid]).isEmpty) {
          _indexFields(pp);
        }
        final atts = [for (final r in db.select('select * from attachments where paper_uid=? order by pos', [pp.uid])) Map.of(r)];
        int rank(Map<String, Object?> a) {
          final name = p.basename(asStr(a['rel_path']).replaceAll('\\', '/')).toLowerCase();
          for (var i = 0; i < patterns.length; i++) {
            if (patterns[i].hasMatch(name)) return i;
          }
          return -1;
        }

        final mds = [for (final a in atts) if (a['kind'] == 'md' && rank(a) >= 0) a]..sort((a, b) => rank(a) - rank(b));
        var mdOk = 0;
        final kinds = <String>{};
        if (mds.where((a) => a['present'] == 1).length > 1) {
          issue('md_multiple', 'info', pp.uid, {'files': [for (final a in mds) a['rel_path']], 'title': pp.title});
        }
        for (final a in mds) {
          if (a['present'] != 1) continue;
          final sig = '${a['size']}:${a['mtime']}';
          var info = asMap(a['info']);
          if (full || asStr(a['indexed_sig']) != sig) {
            final before = asStr(info['text_sha1']);
            info = _indexMd(pp, a);
            // 只有内容真的变了才算“新写或更新了要点”（同步盘改了修改时间不算）
            if (!full && !_firstSync && info['status'] == 'ok' && info['text_sha1'] != before) events.add(('note', pp.uid));
            db.exec('update attachments set status=?, info=?, indexed_sig=? where id=?', [
              info['status'],
              jsonStr(info),
              sig,
              a['id'],
            ]);
          }
          if (info['status'] == 'ok') {
            mdOk++;
            kinds.add(asStr(info['kind']).isEmpty ? 'md_ai' : asStr(info['kind']));
            _checkMd(pp, a, info);
          }
        }
        nMd += mdOk;
        final wantPdf = lib.pdfMode == 'all' || (lib.pdfMode == 'fallback' && mdOk == 0);
        var pdfOk = 0;
        for (final a in atts.where((a) => a['kind'] == 'pdf')) {
          if (a['present'] != 1) continue;
          if (!wantPdf) {
            if (asStr(a['indexed_sig']).isNotEmpty) {
              _dropChunks("source_ref=? and source_kind='pdf'", ['${a['id']}']);
              db.exec("update attachments set status='not_indexed', indexed_sig='' where id=?", [a['id']]);
            } else if (a['status'] != 'not_indexed') {
              db.exec("update attachments set status='not_indexed' where id=?", [a['id']]);
            }
            continue;
          }
          final sig = '${a['size']}:${a['mtime']}';
          if (full || asStr(a['indexed_sig']) != sig) {
            todoPdf.add((pp, a, sig));
          } else if (a['status'] == 'ok') {
            pdfOk++;
          }
        }
        nPdf += pdfOk;
        _setSource(pp, mdOk, pdfOk, kinds);
        if (n % 50 == 0) {
          progress('建立索引', n, papers.length);
          db.exec('commit');
          await Future<void>.delayed(Duration.zero);
          db.exec('begin');
        }
      }
      db.exec('commit');
    } catch (_) {
      db.exec('rollback');
      rethrow;
    }
    // PDF 正文：逐篇抽取（PDFium 在后台线程里算），每篇写一次库
    for (var i = 0; i < todoPdf.length; i++) {
      if (shouldStop?.call() ?? false) break;
      final (pp, a, sig) = todoPdf[i];
      progress('抽取 PDF 正文', i, todoPdf.length, p.basename(asStr(a['rel_path'])));
      final doc = await pdf(asStr(a['abs_path']));
      nPdfNew++;
      db.tx(() {
        _dropChunks("source_ref=? and source_kind='pdf'", ['${a['id']}']);
        if (doc.status == 'ok') {
          for (var k = 0; k < doc.chunks.length; k++) {
            final c = doc.chunks[k];
            _addChunk(pp.uid, 'pdf', '${a['id']}', '', k, {'page': c.page, 'file': a['rel_path']}, c.text);
          }
          nPdf++;
        } else if (doc.status == 'no_text_layer') {
          issue('pdf_no_text', 'info', pp.uid, {'rel_path': a['rel_path'], 'title': pp.title, 'pages': doc.pages});
        } else {
          issue('attachment_unreadable', 'warn', pp.uid, {'rel_path': a['rel_path'], 'error': doc.error, 'title': pp.title});
        }
        db.exec('update attachments set status=?, info=?, indexed_sig=? where id=?', [
          doc.status,
          jsonStr({
            'status': doc.status,
            'pages': doc.pages,
            'chars': doc.chars,
            'truncated_at_references': doc.truncatedAtReferences,
            'error': doc.error,
          }),
          sig,
          a['id'],
        ]);
        final src = asStr(db.select('select text_source from papers where uid=?', [pp.uid]).first['text_source']);
        if (doc.status == 'ok' && !src.contains('pdf')) {
          final next = (src.isEmpty || src == 'none') ? 'pdf' : '$src+pdf';
          db.exec('update papers set text_source=? where uid=?', [next, pp.uid]);
        }
      });
    }
    result.stats.addAll({
      'md_indexed': nMd,
      'pdf_indexed': nPdf,
      'pdf_extracted_this_run': nPdfNew,
      'chunks': db.select('select count(*) n from chunks').first['n'],
    });
  }

  void _setSource(Paper pp, int mdOk, int pdfOk, Set<String> kinds) {
    final src = [if (mdOk > 0) 'md', if (pdfOk > 0) 'pdf'].join('+');
    final mdKind = kinds.length > 1 ? 'mixed' : (kinds.isEmpty ? '' : kinds.first.replaceFirst('md_', ''));
    final s = src.isEmpty ? 'none' : src;
    if (s != pp.textSource || mdKind != pp.mdKind) {
      db.exec('update papers set text_source=?, md_kind=? where uid=?', [s, mdKind, pp.uid]);
    }
  }

  Map<String, Object?> _indexMd(Paper pp, Map<String, Object?> a) {
    _dropChunks("source_ref=? and source_kind in ('md_ai','md_note')", ['${a['id']}']);
    MdDoc doc;
    try {
      doc = parseMd(readMdFile(asStr(a['abs_path'])));
    } catch (e) {
      issue('attachment_unreadable', 'warn', pp.uid, {'rel_path': a['rel_path'], 'error': '$e', 'title': pp.title});
      return {'status': 'unreadable', 'error': '$e'};
    }
    if (doc.chunks.isEmpty) {
      issue('md_empty', 'info', pp.uid, {'rel_path': a['rel_path'], 'title': pp.title});
      return {'status': 'empty', 'format': doc.format};
    }
    for (var i = 0; i < doc.chunks.length; i++) {
      final c = doc.chunks[i];
      _addChunk(pp.uid, doc.kind, '${a['id']}', c.section, i, {
        'heading': c.heading,
        'lines': [c.lineStart, c.lineEnd],
        'file': a['rel_path'],
      }, c.text, c.heading);
    }
    return {
      'status': 'ok',
      'format': doc.format,
      'kind': doc.kind,
      'paper_num': doc.paperNum,
      'title': doc.title,
      'doi': doc.doi,
      'chunks': doc.chunks.length,
      'images': doc.nImages,
      'text_sha1': sha1Hex(doc.chunks.map((c) => c.text).join('\n')),
    };
  }

  /// 核对 md 是否挂对了文献：编号、DOI、标题三者任一明显对不上就提示。
  void _checkMd(Paper pp, Map<String, Object?> a, Map<String, dynamic> info) {
    final why = <String>[];
    final num = asInt(info['paper_num']);
    if (num != null && pp.readnum != null && num != pp.readnum) {
      why.add('md 里的 Paper Num 是 $num，EndNote 的 ReadNum 是 ${pp.readnumRaw}');
    }
    final doi = asStr(info['doi']);
    if (doi.isNotEmpty && pp.doi.isNotEmpty && doi != pp.doi) why.add('md 里的 DOI 是 $doi，EndNote 的 DOI 是 ${pp.doi}');
    final t = asStr(info['title']);
    if (t.isNotEmpty && pp.title.isNotEmpty && RegExp('[a-z]', caseSensitive: false).hasMatch(t) && titleSim(t, pp.title) < 0.5) {
      why.add('md 里的标题与 EndNote 标题差别较大');
    }
    if (why.isNotEmpty) {
      issue('md_mismatch', 'warn', pp.uid, {'rel_path': a['rel_path'], 'reasons': why, 'title': pp.title, 'md_title': t});
    }
  }
}
