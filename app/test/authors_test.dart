import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:litdesk/core/author_groups.dart';
import 'package:litdesk/core/authors.dart';
import 'package:litdesk/core/db.dart';
import 'package:litdesk/core/sync.dart';
import 'package:litdesk/core/xlsx.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import 'support/fixture_lib.dart';
import 'support/lib_env.dart';

void _addPapers(LitDb db, List<(List<String>, String, int)> rows) {
  for (var i = 0; i < rows.length; i++) {
    final (authors, journal, year) = rows[i];
    db.exec(
      "insert into papers(uid, enl_id, title, authors, first_author, year, journal, status) values(?,?,?,?,?,?,?, 'active')",
      ['T$i', 9000 + i, 'Paper $i', jsonEncode(authors), authors.first, year, journal],
    );
  }
}

void main() {
  late Directory tmp;
  setUpAll(() async {
    await pdfrxInitialize(tmpPath: '${Directory.systemTemp.path}/litdesk_pdfrx_test');
  });
  setUp(() => tmp = Directory.systemTemp.createTempSync('litdesk_authors_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  group('姓名', () {
    test('各种写法归到同一个键', () {
      expect(nameKey('Chen, Deliang'), nameKey('Deliang Chen'));
      expect(nameKey('DeLiang CHEN'), nameKey('Chen, Deliang'));
      expect(nameKey('Chen, De-Liang'), nameKey('Chen, Deliang'));
      expect(nameKey('YAO Tandong'), nameKey('Yao, Tandong'));
      expect(nameKey('Zhang Fei'), nameKey('Zhang, Fei'));
      expect(nameKey('Müller, Jörg'), 'muller|jorg');
      expect(nameKey('张 伟'), '张伟');
      expect(parseName('L. I. U. Yingshi').surname, 'Liu');
      expect(parseName('TanDong YAO').display, 'Yao, TanDong');
    });

    test('名字对齐规则（全拼与缩写）', () {
      bool same(String x, String y) {
        final a = parseName(x), b = parseName(y);
        final py = isPinyinSurname(nameLetters(a.surname));
        return formsCompatible([nameTokens(a.given, py)], [nameTokens(b.given, py)], py);
      }

      expect(same('Chen, Deliang', 'Chen, D.-L.'), isTrue);
      expect(same('Chen, Deliang', 'Chen, De-Liang'), isTrue);
      expect(same('Huijun Wang', 'Wang, H. J.'), isTrue);
      expect(same('Immerzeel, Walter', 'Immerzeel, W. W.'), isTrue);
      expect(same('Wang, LEI', 'Wang, L.'), isTrue);
      expect(same('Chen, Deliang', 'Chen, D. M.'), isFalse);
      expect(same('Li, Xin', 'Li, X. N.'), isFalse);
      expect(same('Wang, Lei', 'Wang, Leiming'), isFalse);
      expect(same('Immerzeel, Walter W.', 'Immerzeel, Walter J.'), isFalse);
    });
  });

  group('通讯作者识别', () {
    const authors = ['Ma, Qiang', 'Jin, Hui-Jun', 'Wang, Lei', 'Wang, Hao'];

    test('作者地址字段', () {
      var r = corrFromAddress('Ma, Q (corresponding author), Chinese Acad Sci, Lanzhou 730000, Peoples R China.', authors);
      expect(r.names, ['Ma, Qiang']);
      expect(r.basis, 'endnote');
      expect(r.evidence, startsWith('Ma, Q (corresponding author)'));
      // 邮箱前缀对得上姓名（同姓两人时靠名字区分）
      r = corrFromAddress('Lanzhou Univ.\nwanglei@lzu.edu.cn', authors);
      expect(r.names, ['Wang, Lei']);
      expect(r.basis, 'endnote_email');
      expect(corrFromAddress('Chinese Acad Sci, Lanzhou', authors).found, isFalse);
    });

    test('md 要点', () {
      final r = corrFromMd('- **期刊**：Journal\n- **通讯作者**：Jin Hui-Jun（兰州大学）\n', authors);
      expect(r.names, ['Jin, Hui-Jun']);
      expect(r.basis, 'md');
      // 名单里对不上的名字原样保留
      expect(corrFromMd('通讯作者：王某某、李某', authors).names, ['王某某', '李某']);
    });

    test('PDF 首尾页：常见写法', () {
      var r = corrFromPdf('Abstract text.\n*Corresponding author: Lei Wang (wanglei@itpcas.ac.cn)\nReceived 1 May 2020', '', authors);
      expect(r.names, ['Wang, Lei']);
      expect(r.basis, 'pdf');
      r = corrFromPdf('', 'Correspondence and requests for materials should be addressed to H.-J.J.', authors);
      expect(r.names, ['Jin, Hui-Jun']);
      // “可向通讯作者索取数据”不是署名
      r = corrFromPdf('Data are available from the corresponding author upon reasonable request.', '', authors);
      expect(r.found, isFalse);
      // 同姓两人：看旁边的名字
      r = corrFromPdf('Correspondence to: Hao Wang, Institute', '', authors);
      expect(r.names, ['Wang, Hao']);
      r = corrFromPdf('通讯作者：马强', '', ['马强', '金会军']);
      expect(r.names, ['马强']);
    });

    test('同步时识别，人工指定不被覆盖，恢复后重新识别', () async {
      final db = await syncedLibrary(tmp);
      final u1 = uidByTitle(db, 'Permafrost degradation');
      final c = paperCorr(db, u1);
      expect(c.names, ['Ma, Qiang']);
      expect(c.basis, 'endnote');
      setManualCorr(db, u1, ['Jin, Hui-Jun']);
      await Syncer(db, LibrarySettings(enlPath: p.join(tmp.path, 'lib', 'Test.enl'))).run();
      expect(paperCorr(db, u1).names, ['Jin, Hui-Jun']);
      expect(paperCorr(db, u1).basis, 'user');
      setManualCorr(db, u1, null);
      await detectCorr(db);
      expect(paperCorr(db, u1).names, ['Ma, Qiang']);
      db.close();
    });

    test('PDF 结果按文件签名缓存', () async {
      final db = LitDb.memory();
      _addPapers(db, [
        (['Wang, Lei', 'Zhou, Jing'], 'J', 2020),
      ]);
      db.exec("insert into attachments(id, paper_uid, rel_path, kind, pos, abs_path, present, size, mtime) "
          "values(1, 'T0', 'a.pdf', 'pdf', 0, '/x/a.pdf', 1, 10, 20)");
      var reads = 0;
      Future<(String, String)> edge(String path) async {
        reads++;
        return ('Corresponding author: J. Zhou', '');
      }

      await detectCorr(db, pdfEdge: edge);
      await detectCorr(db, pdfEdge: edge);
      expect(reads, 1);
      expect(paperCorr(db, 'T0').names, ['Zhou, Jing']);
      expect(paperCorr(db, 'T0').basis, 'pdf');
      db.exec('update attachments set mtime=21');
      await detectCorr(db, pdfEdge: edge);
      expect(reads, 2);
    });
  });

  group('作者汇总与同名归并', () {
    test('第一作者、通讯作者、全部作者，合并与撤销', () async {
      final db = await syncedLibrary(tmp);
      final u1 = uidByTitle(db, 'Permafrost degradation');
      var s = authorSummary(db);
      final ma = s.byKey(nameKey('Ma, Qiang'))!;
      expect(ma.first, [u1]);
      expect(ma.corr, [u1]);
      expect(ma.all, [u1]);
      expect(s.corrKnown, 1);
      expect(authorSummary(db, scope: 'read').papers.length, lessThan(s.papers.length));
      final ka = nameKey('Jin, Hui-Jun'), kb = nameKey('Wang, Lei');
      mergeAuthors(db, ka, kb, '测试合并');
      s = authorSummary(db);
      final m = s.byKey(kb)!;
      expect(m.name, '测试合并');
      expect(m.merged, [ka]);
      expect(m.all.length, 3);
      unmergeAuthor(db, ka);
      expect(authorSummary(db).byKey(kb)!.all.length, 2);
      final sheets = authorSheets(authorSummary(db));
      expect(sheets.map((x) => x.$1), ['第一作者', '通讯作者', '全部作者', '每篇文献的通讯作者']);
      final bytes = buildXlsx([for (final (name, head, rows) in sheets) Sheet(name, head, rows)]);
      expect(bytes.sublist(0, 2), [0x50, 0x4b]);
      db.close();
    });

    test('疑似同一人分组、保存的决定', () {
      final db = LitDb.memory();
      _addPapers(db, [
        (['Chen, Deliang', 'Yao, Tandong', 'Immerzeel, Walter W.'], 'Journal of Climate', 2019),
        (['Chen, D.', 'Yao, T.', 'Wang, Lei'], 'Journal of Climate', 2020),
        (['Chen, D. L.', 'Yao, Tandong'], 'Hydrology and Earth System Sciences', 2021),
        (['Chen, Dong', 'Smith, John'], 'Water Resources Research', 2010),
        (['Immerzeel, W. W.', 'Yao, Tandong'], 'Nature', 2020),
        (['Immerzeel, Walter J.', 'Smith, John'], 'Science', 2005),
        (['Wang, L.', 'Wang, Lei'], 'Nature', 2022), // 同一篇里出现两次：一定是两个人
      ]);
      var s = authorSummary(db);
      var groups = buildAuthorGroups(s, loadDistinct(db));
      final chen = groups.firstWhere((g) => g.suggestName == 'Chen, Deliang');
      final names = {for (final m in chen.members) m.name: m};
      expect(names.keys, containsAll(['Chen, Deliang', 'Chen, D. L.']));
      expect(names.containsKey('Chen, Dong'), isFalse);
      final dl = names['Chen, D. L.']!;
      expect(dl.nSharedCoauthors, greaterThanOrEqualTo(1));
      expect(dl.sharedCoauthors, contains('Yao, Tandong'));
      final dOnly = groups.expand((g) => g.members).firstWhere((m) => m.name == 'Chen, D.');
      expect(dOnly.also.isNotEmpty || names.containsKey('Chen, D.'), isTrue);
      final imm = groups.firstWhere((g) => g.suggestName == 'Immerzeel, Walter W.');
      expect(imm.members.map((m) => m.name), isNot(contains('Immerzeel, Walter J.')));
      expect(
        groups.where((g) => g.suggestName == 'Wang, Lei').expand((g) => g.members).any((m) => m.name == 'Wang, L.'),
        isFalse,
      );

      final kFull = nameKey('Chen, Deliang'), kDl = nameKey('Chen, D. L.');
      final others = [for (final m in chen.members) if (m.key != kFull && m.key != kDl) m.key];
      final r = resolveAuthors(db, merge: [kFull, kDl], to: kFull, name: 'Chen, Deliang', reject: others);
      expect(r.merged, 1);
      s = authorSummary(db);
      final merged = s.byKey(kFull)!;
      expect(merged.merged, contains(kDl));
      expect(merged.all.length, 2);
      groups = buildAuthorGroups(s, loadDistinct(db));
      for (final g in groups) {
        final ks = {for (final m in g.members) m.key};
        expect(ks.contains(kFull) && ks.intersection(others.toSet()).isNotEmpty, isFalse);
      }
      final dec = authorDecisions(db);
      expect(dec.merged.first.$3.first.$2, 'Chen, D. L.');
      expect(dec.distinct.length, others.length);
      if (dec.distinct.isNotEmpty) {
        final x = dec.distinct.first;
        undistinct(db, x.$1, x.$3);
        expect(loadDistinct(db).length, others.length - 1);
      }
      // 都不是同一人：组内两两记下
      resolveAuthors(db, merge: [], to: '', reject: [for (final m in imm.members) m.key]);
      expect(buildAuthorGroups(authorSummary(db), loadDistinct(db)).any((g) => g.suggestName == 'Immerzeel, Walter W.'), isFalse);
      expect(() => resolveAuthors(db, merge: [kFull, 'x|y'], to: 'nope'), throwsArgumentError);
    });
  });

  test('fixture 库的 enl 路径', () {
    // makeLibrary 的输出文件名和上面重新同步用的一致
    final enl = makeLibrary(p.join(tmp.path, 'lib2'));
    expect(p.basename(enl), 'Test.enl');
  });
}
