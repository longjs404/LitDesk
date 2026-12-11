import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:litdesk/core/compare/export.dart';
import 'package:litdesk/core/compare/llm_tasks.dart';
import 'package:litdesk/core/compare/model.dart';
import 'package:litdesk/core/compare/service.dart';
import 'package:litdesk/core/compare/store.dart';
import 'package:litdesk/core/db.dart';
import 'package:litdesk/core/llm/client.dart';
import 'package:pdfrx/pdfrx.dart';

import 'support/lib_env.dart';

void main() {
  late Directory tmp;
  late LitDb db;
  late CompareService svc;
  late String imerg, permafrost, lsm, cnn, glacier, swat;

  setUpAll(() async {
    await pdfrxInitialize(tmpPath: '${Directory.systemTemp.path}/litdesk_pdfrx_test');
  });
  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('litdesk_cmp_');
    db = await syncedLibrary(tmp);
    svc = CompareService(db);
    imerg = uidByTitle(db, 'Evaluation of IMERG');
    permafrost = uidByTitle(db, 'Permafrost degradation');
    lsm = uidByTitle(db, 'Development of a land surface');
    cnn = uidByTitle(db, 'Deep learning downscaling');
    glacier = uidByTitle(db, 'Glacier runoff');
    swat = uidByTitle(db, 'Comparison of satellite');
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  List<Dimension> template(String name) => [for (final k in dimTemplates[name]!) presetDim(k)];

  test('离线填表：每格有值和依据', () {
    final c = svc.create('降水与冻土', [imerg, permafrost, lsm, cnn, glacier], template('实证/模拟研究'));
    expect(c.id, isNotNull);
    String v(String uid, String key) => c.cell(uid, key).value;
    expect(v(imerg, 'period'), contains('2001–2018'));
    expect(v(imerg, 'metrics'), allOf(contains('CC 0.62'), contains('KGE 0.55')));
    expect(v(imerg, 'data'), contains('卫星降水（IMERG'), reason: '规范词后面括注原文写法');
    expect(v(imerg, 'area'), contains('青藏高原'));
    expect(v(permafrost, 'area'), contains('黄河源区'));
    expect(v(permafrost, 'metrics'), allOf(contains('NSE 0.78'), contains('趋势 0.6 mm/10a')));
    expect(v(lsm, 'question'), contains('冻土方案'), reason: '早期格式的 Research Objective(s) 当作研究问题');
    expect(v(lsm, 'metrics'), contains('NSE 0.71→0.82'));
    expect(v(cnn, 'scale'), allOf(startsWith('1 km'), contains('0.1°'), contains('逐日')), reason: '降尺度目标分辨率出现最多，排在前面');
    expect(v(glacier, 'finding'), isNotEmpty, reason: '没有 md 的用摘要最后两句');
    expect(c.cell(glacier, 'finding').evidence.first.kind, 'abstract');
    expect(v(glacier, 'period'), contains('2000–2020'), reason: '从 PDF 正文里找到');
    expect(c.cell(imerg, 'limit').evidence.first.label, contains('研究不足'));
    for (final uid in c.uids) {
      for (final d in c.dims) {
        final cell = c.cell(uid, d.key);
        if (!cell.isEmpty) expect(cell.evidence, isNotEmpty, reason: '$uid ${d.key} 要有依据');
      }
    }
    // 保存后重新读出来一样
    final back = loadComparison(db, c.id!)!;
    expect(back.cell(imerg, 'period').value, v(imerg, 'period'));
    expect(back.dims.map((d) => d.key), c.dims.map((d) => d.key));
  });

  test('术语异同、指标数值、原话对照', () {
    final c = svc.create('降水产品', [imerg, cnn, swat], template('降水/遥感产品评估'));
    final m = svc.terms(c);
    final shared = {for (final r in m.shared) r.term.term};
    expect(shared, contains('降水'));
    Set<String> who(String term) => m.rows.firstWhere((r) => r.term.term == term).counts.keys.toSet();
    expect(who('卫星降水'), {imerg, swat}, reason: 'IMERG、TRMM、CMORPH 都归到卫星降水；CNN 那篇用的是再分析');
    expect(who('再分析'), {imerg, cnn});
    expect(m.partial().map((r) => r.term.term), containsAll(['卫星降水', '再分析']));
    expect({for (final r in m.uniqueTo(cnn)) r.term.term}, contains('卷积神经网络'));
    expect({for (final r in m.uniqueTo(swat)) r.term.term}, contains('分布式水文模型'));
    final nums = svc.numbers(c);
    expect(nums[swat]!.representative['NSE']!.value, 0.74);
    expect(nums[cnn]!.representative['RMSE']!.display, '2.4 mm/day');
    expect(nums[imerg]!.periods.first.label, '2001–2018');
    final k = svc.kwicOf(c, 'IMERG');
    expect(k.rows[imerg], isNotEmpty);
    expect(k.rows[swat]!.first.sentence, contains('IMERG'));
    expect(k.rows[cnn], isEmpty);
    final k2 = svc.kwicOf(c, '卫星降水');
    expect(k2.rows[swat]!.any((l) => l.sentence.contains('CMORPH')), isTrue, reason: '规范词连同义词一起找');
    expect(svc.kwicOf(c, 'IMERG', synonyms: true).rows[swat]!.length, greaterThanOrEqualTo(k.rows[swat]!.length));
    // 自定义栏目：按栏目名找最相关的一句
    svc.addDim(c, Dimension(key: customKey('极端降水'), name: '极端降水', kind: DimKind.custom));
    expect(c.cell(cnn, customKey('极端降水')).value, contains('极端降水'));
  });

  test('大模型补全：摘录逐条核对，编造的摘录标出来；手动改过的不覆盖', () async {
    final c = svc.create('测试', [imerg, permafrost], [presetDim('method'), presetDim('finding')]);
    svc.setCell(c, permafrost, 'finding', '我自己写的结论');
    final prompts = <String>[];
    Future<LlmReply> run(String system, String user) async {
      prompts.add(user);
      final sids = RegExp(r'<source id="(S\d+)"').allMatches(user).map((m) => m.group(1)!).toList();
      final isImerg = user.contains('IMERG');
      return LlmReply(
        jsonEncode({
          'method': {
            'value': isImerg ? '点对格网比较' : 'Budyko 归因',
            'sources': [sids.first],
            'quote': isImerg ? '这句话原文里没有' : '',
          },
          'finding': {'value': '原文未说明', 'sources': []},
        }),
        'mock',
        'mock-1',
      );
    }

    // 找一条真实存在的摘录给 permafrost
    final ctx = svc.fillContext(c);
    final pf = ctx.papers.firstWhere((p) => p.paper.uid == permafrost);
    final src = pf.sources.firstWhere((s) => s.text.length > 40);
    final realQuote = src.text.substring(0, 30);
    Future<LlmReply> run2(String s, String u) async {
      final r = await run(s, u);
      if (u.contains('IMERG')) return r;
      final m = jsonDecode(r.text) as Map<String, dynamic>;
      m['method'] = {'value': 'Budyko 归因', 'sources': [src.sid], 'quote': realQuote};
      return LlmReply(jsonEncode(m), r.provider, r.model);
    }

    final preview = svc.fillPreview(c, c.dims);
    expect(preview.papers, 2);
    expect(preview.chars, greaterThan(100));
    final n = await svc.llmFill(c, c.dims, run2);
    expect(n, 2);
    expect(c.cell(imerg, 'method').status, CellStatus.llm);
    expect(c.cell(imerg, 'method').verified, isFalse, reason: '编造的摘录核对不到');
    expect(c.cell(permafrost, 'method').verified, isTrue);
    expect(c.cell(permafrost, 'finding').value, '我自己写的结论', reason: '手动改过的格子不覆盖');
    expect(c.cell(imerg, 'finding').value, isNotEmpty, reason: '模型说原文未说明时保留离线摘录');
    expect(prompts.first, contains('<paper key="P1"'));
    expect(historyOf(db, comparisonId: c.id).first.what, '大模型补全之前');
  });

  test('“不发送给 API”的文献不进入发送内容', () {
    db.exec('update papers set no_api=1 where uid=?', [imerg]);
    svc.invalidate();
    final c = svc.create('测试', [imerg, permafrost], [presetDim('method')]);
    final ctx = svc.fillContext(c);
    expect(ctx.usable.map((p) => p.paper.uid), [permafrost]);
    expect(ctx.warnings.single, contains('不发送给 API'));
  });

  test('归纳异同：一致之处要引用每一篇的来源', () async {
    final c = svc.create('测试', [imerg, swat], [presetDim('data'), presetDim('finding')]);
    final ctx = svc.synthesisContext(c);
    final s1 = ctx.papers[0].sources.first, s2 = ctx.papers[1].sources.first;
    final syn = await svc.llmSynthesis(c, (s, u) async {
      return LlmReply(
        jsonEncode({
          'consensus': [
            {'text': '都用了 IMERG', 'papers': ['P1', 'P2'], 'sources': [s1.sid, s2.sid], 'quotes': [s1.text.substring(0, 15)]},
            {'text': '只引了一篇', 'papers': ['P1', 'P2'], 'sources': [s1.sid], 'quotes': []},
          ],
          'disagreements': [],
          'unique': [
            {'paper': 'P2', 'text': '用 SWAT', 'sources': [s1.sid], 'quote': 'x'},
          ],
          'gaps': [
            {'text': '都没做偏差订正', 'papers': ['P1', 'P2'], 'basis': 'inference'},
          ],
        }),
        'mock',
        'm',
      );
    });
    final cons = syn['consensus'] as List;
    expect((cons[0] as Map)['check']['ok'], isTrue);
    expect((cons[1] as Map)['check']['ok'], isFalse);
    expect(((syn['unique'] as List).first as Map)['check']['problems'], contains('引用了别的文献的来源'));
    expect(loadComparison(db, c.id!)!.extra['synthesis'], isNotNull);
    final md = comparisonMarkdown(loadComparison(db, c.id!)!, papersByUids(db, c.uids));
    expect(md, contains('## 异同归纳'));
    expect(md, contains('#'));
  });

  test('导出 Markdown 和 Excel；快照恢复', () {
    final c = svc.create('导出测试', [imerg, permafrost], template('快速浏览'));
    final papers = papersByUids(db, c.uids);
    final md = comparisonMarkdown(c, papers);
    expect(md, contains('{Zhang, 2021 #1}'), reason: 'EndNote 临时引文');
    expect(md, contains('| 文献 | 研究问题 |'));
    final bytes = comparisonXlsx(c, papers, terms: svc.terms(c), numbers: svc.numbers(c));
    final arc = ZipDecoder().decodeBytes(bytes);
    expect(arc.findFile('xl/worksheets/sheet1.xml'), isNotNull);
    expect(arc.findFile('xl/worksheets/sheet3.xml'), isNotNull);
    final ss = utf8.decode(arc.findFile('xl/sharedStrings.xml')!.content as List<int>);
    expect(ss, contains('研究问题'));
    // 删栏目前存快照，恢复后栏目回来
    snapshotComparison(db, c.id!, '删除栏目之前');
    svc.removeDim(c, 'question');
    saveComparison(db, c);
    expect(loadComparison(db, c.id!)!.dims.any((d) => d.key == 'question'), isFalse);
    restoreSnapshot(db, historyOf(db, comparisonId: c.id).firstWhere((h) => h.what == '删除栏目之前').id);
    expect(loadComparison(db, c.id!)!.dims.any((d) => d.key == 'question'), isTrue);
    // 删除整个对比后也能恢复
    deleteComparison(db, c.id!);
    expect(loadComparison(db, c.id!), isNull);
    restoreSnapshot(db, historyOf(db).firstWhere((h) => h.what == '删除对比').id);
    expect(loadComparison(db, c.id!)!.name, '导出测试');
  });

  test('核对摘录：规整空白标点，省略号分段，长摘录允许少量出入', () {
    expect(quoteFound('NSE of 0.78', 'with a Nash-Sutcliffe efficiency (NSE) of 0.78.'), isTrue);
    expect(quoteFound('冬季基流 每十年增加', '发现冬季基流每十年增加 0.6 mm'), isTrue);
    expect(quoteFound('完全编造的句子', '发现冬季基流每十年增加'), isFalse);
    const text = 'We show that winter baseflow increased by 0.6 mm per decade, driven by permafrost thaw.';
    expect(quoteFound('winter base flow increased by 0.6 mm per decade', text), isTrue, reason: '空格不同');
    expect(quoteFound('winter baseflow increasd by 0.6 mm per decade', text), isTrue, reason: '一个错字');
    expect(quoteFound('winter baseflow increased … driven by permafrost thaw', text), isTrue, reason: '省略号两段都在原文');
    expect(quoteFound('winter baseflow increased … driven by glacier melt', text), isFalse, reason: '后一段原文没有');
    expect(quoteFound('winter baseflow increased by 0.6 mm per decade over the whole basin since 1980', text), isFalse,
        reason: '摘录比原文多出一截，不能算核对到');
  });
}
