import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:litdesk/core/db.dart';
import 'package:litdesk/core/endnote.dart';
import 'package:litdesk/core/glossary.dart';
import 'package:litdesk/core/mdnotes.dart';
import 'package:litdesk/core/search.dart';
import 'package:litdesk/core/sync.dart';
import 'package:litdesk/core/tokenize.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import 'support/fixture_lib.dart';
import 'support/env.dart';

void main() {
  late Directory tmp;
  setUpAll(() async {
    await pdfrxInitialize(tmpPath: '${Directory.systemTemp.path}/litdesk_pdfrx_test');
  });
  setUp(() => tmp = Directory.systemTemp.createTempSync('litdesk_core_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  group('分词与术语', () {
    test('中文切二字组，英文原样', () {
      expect(toIndexText('冻土退化 Permafrost'), contains('冻土 土退 退化'));
      expect(toIndexText('冻土退化 Permafrost'), contains('permafrost'));
      expect(ftsPhrase('多年冻土'), '"多年 年冻 冻土"');
      expect(ftsPhrase('NSE'), '"nse"');
    });
    test('variantRegex 容忍词尾', () {
      expect(variantRegex('glacier').hasMatch('glaciers retreat'), isTrue);
      expect(variantRegex('ET').hasMatch('meteorology'), isFalse);
    });
    test('句子切分', () {
      expect(splitSentences('NSE is 0.78. The model works! 中文句子。第二句'), hasLength(4));
    });
  });

  group('md 要点', () {
    test('两种格式都能识别栏目', () {
      final recs = fixtureRecords();
      final cur = parseMd(mdFor(recs[0]));
      expect(cur.format, 'current');
      expect(cur.kind, 'md_ai');
      expect(cur.paperNum, 10301);
      expect(cur.doi, '10.0000/test.2021.001');
      final secs = {for (final c in cur.chunks) c.section};
      expect(secs, containsAll(['question', 'abstract', 'limits', 'results', 'data', 'method', 'area', 'conclusion']));
      expect(cur.chunks.where((c) => c.section == 'data').single.heading, '数据和方法 > 数据介绍');
      final early = parseMd(mdFor(recs[2]));
      expect(early.format, 'early');
      expect(early.kind, 'md_note');
      expect({for (final c in early.chunks) c.section}, containsAll(['summary', 'aim', 'method', 'results', 'conclusion', 'extra']));
      // 模板提示语不进入片段
      expect(early.chunks.any((c) => c.text.contains('写完笔记之后最后填')), isFalse);
    });
    test('GBK 编码的 md 也能读', () {
      final f = File(p.join(tmp.path, 'gbk.md'))..writeAsBytesSync(gbkBytes('# 科学问题\n\n冻土'));
      expect(readMdFile(f.path), contains('冻土'));
    });
  });

  group('读 EndNote 库', () {
    test('题录、附件、分组、Tags、回收站', () async {
      final enl = makeLibrary(p.join(tmp.path, 'lib'));
      final snap = p.join(tmp.path, 'snap.sqlite');
      final info = await takeSnapshot(enl, snap);
      expect(info.method, 'backup');
      final db = openSnapshot(snap);
      final lib = readLibrary(db);
      db.close();
      expect(lib.records.length, 8);
      final r1 = lib.records[1]!;
      expect(r1.authors, ['Zhang, Wei', 'Liu, Xin', 'Chen, Deliang']);
      expect(r1.readnumRaw, '10301');
      expect(r1.attachments.map((a) => a.$1), ['0001/markdown.md', '0001/paper.pdf']);
      expect(r1.groups, ['frozen']);
      expect(lib.records[2]!.doi, '10.0000/test.2019.002', reason: '去掉 https://doi.org/ 前缀');
      expect(lib.records[2]!.tags, ['read again']);
      expect(lib.records[8]!.trashed, isTrue);
      expect(parseReadnum('10002-粗'), (10002, '粗'));
    });
    test('库被别的连接锁住时改用直接复制', () async {
      final enl = makeLibrary(p.join(tmp.path, 'lib'));
      final lock = openSqliteForLock(enl);
      final info = await takeSnapshot(enl, p.join(tmp.path, 'snap.sqlite'), timeout: const Duration(milliseconds: 400));
      lock();
      expect(info.method, isNot('backup'));
      expect(info.attempts, isNotEmpty);
    });
  });

  group('同步与检索', () {
    test('同步建立索引；md 优先，没有 md 的抽 PDF', () async {
      final enl = makeLibrary(p.join(tmp.path, 'lib'));
      final db = LitDb.open(p.join(tmp.path, 'home', 'litdesk.db'));
      seedGlossary(db.db, loadSeedTables());
      final res = await Syncer(db, LibrarySettings(enlPath: enl)).run();
      expect(res.stats['active'], 7);
      expect(res.stats['new'], 8);
      final papers = {for (final r in db.select('select * from papers')) Paper.fromRow(r).title: Paper.fromRow(r)};
      final glacier = papers.values.firstWhere((x) => x.title.startsWith('Glacier runoff'));
      expect(glacier.textSource, 'pdf', reason: '没有 md 的文献抽 PDF 正文');
      final imerg = papers.values.firstWhere((x) => x.title.startsWith('Evaluation of IMERG'));
      expect(imerg.textSource, 'md', reason: '有 md 时默认不抽 PDF');
      expect(imerg.mdKind, 'ai');
      final pdfChunks = db.select("select text, locator from chunks where source_kind='pdf' and paper_uid=?", [glacier.uid]);
      expect(pdfChunks, isNotEmpty);
      expect(pdfChunks.any((r) => '${r['text']}'.contains('should not be indexed')), isFalse, reason: '参考文献之后不进索引');
      final kinds = {for (final r in db.select('select kind from issues')) r['kind']};
      expect(kinds, containsAll(['attachment_missing', 'unlinked_files']));
      // 第二次同步：没有变化
      final again = await Syncer(db, LibrarySettings(enlPath: enl)).run();
      expect(again.stats['new'], 0);
      expect(again.stats['updated'], 0);
      expect(again.stats['pdf_extracted_this_run'], 0);

      // 检索：中文术语展开成英文同义词
      final r = search(db, '冻土退化 基流');
      expect(r.hits, isNotEmpty);
      expect(r.hits.first.paper.title, contains('Permafrost degradation'));
      final r2 = search(db, '降水产品 青藏高原');
      expect(r2.hits.map((h) => h.paper.title).first, contains('IMERG'));
      expect(search(db, 'xyzzy不存在的词').notes.first, contains('未找到'));
      db.close();
    });
    test('库重建后记录号变化，标签跟着 DOI 走', () async {
      final enl = makeLibrary(p.join(tmp.path, 'lib'));
      final db = LitDb.open(p.join(tmp.path, 'home', 'litdesk.db'));
      await Syncer(db, LibrarySettings(enlPath: enl)).run();
      final before = {for (final r in db.select('select uid, doi from papers where doi != ""')) r['doi']: r['uid']};
      final recs = fixtureRecords().reversed.toList();
      makeLibrary(p.join(tmp.path, 'lib'), records: recs);
      final res = await Syncer(db, LibrarySettings(enlPath: enl)).run();
      expect(res.stats['relinked'], greaterThan(0));
      final after = {for (final r in db.select("select uid, doi from papers where doi != '' and status='active'")) r['doi']: r['uid']};
      for (final d in before.keys) {
        expect(after[d], before[d], reason: d.toString());
      }
      db.close();
    });
  });
}
