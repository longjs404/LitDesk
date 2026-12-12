import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:litdesk/core/db.dart';
import 'package:litdesk/core/insights.dart';
import 'package:litdesk/core/linkage.dart';
import 'package:litdesk/core/pdf_text.dart';
import 'package:litdesk/core/wordlist/dictionary.dart';
import 'package:litdesk/core/wordlist/lists.dart';
import 'package:litdesk/core/wordlist/select.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import 'support/lib_env.dart';

void main() {
  late OfflineDictionary dic;
  late List<Map<String, dynamic>> glossary;
  late Directory tmp;

  setUpAll(() async {
    await pdfrxInitialize(tmpPath: '${Directory.systemTemp.path}/litdesk_pdfrx_test');
    dic = OfflineDictionary.fromGzipSync(File('assets/wordlist/dict_en_zh.tsv.gz').readAsBytesSync());
    glossary = parseGlossaryJson(File('assets/wordlist/glossary.json').readAsStringSync());
  });
  setUp(() => tmp = Directory.systemTemp.createTempSync('litdesk_words_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  const paras = [
    Para(
      'Evapotranspiration over the Tibetan Plateau was estimated with eddy covariance. The runoff attenuated in the basin, '
      'and permafrost degradation accelerated. NASA data were used by Zhang.',
      page: 3,
    ),
    Para('Permafrost degradation increases winter baseflow; evapotranspiration is ubiquitous.', page: 4, i: 1),
  ];

  group('挑生词', () {
    test('术语按最长匹配，难词取原形，人名缩写和基础词不标', () {
      final items = WordSelector(dic, glossary).select(paras);
      final by = {for (final i in items) i.key: i};
      expect(by['evapotranspiration']!.kind, 'term');
      expect(by['evapotranspiration']!.zh, '蒸散发');
      expect(by['evapotranspiration']!.count, 2);
      expect(by['permafrost degradation']!.kind, 'term');
      expect(by['attenuate']!.kind, 'word');
      expect(by['attenuate']!.forms, ['attenuated']);
      expect(by['attenuate']!.page, 3);
      expect(by['attenuate']!.example, 'The runoff attenuated in the basin, and permafrost degradation accelerated.');
      expect(by['ubiquitous']!.page, 4);
      expect(by.keys, isNot(contains('basin')), reason: '高考词不标');
      expect(by.keys, isNot(contains('nasa')));
      expect(by.keys, isNot(contains('zhang')));
      // 顺序：按第一次出现的段落
      expect(items.indexWhere((i) => i.key == 'ubiquitous'), greaterThan(items.indexWhere((i) => i.key == 'attenuate')));
    });

    test('难度档和只要术语', () {
      final sel = WordSelector(dic, glossary);
      final l1 = sel.select(paras, level: 1).length, l3 = sel.select(paras, level: 3).length;
      expect(l1, greaterThanOrEqualTo(l3));
      expect(sel.select(paras, words: false).every((i) => i.kind == 'term'), isTrue);
      expect(sel.select(paras, terms: false).every((i) => i.kind == 'word'), isTrue);
    });

    test('跳过认识的词，LitDesk 术语表补充 HydroSpeak 术语表没有的', () {
      final sel = WordSelector(dic, glossary, extraTerms: [('glacier lake outburst', '冰湖溃决')]);
      final items = sel.select(
        [...paras, const Para('A glacier lake outburst flood happened.', i: 2)],
        known: {'attenuate', 'evapotranspiration'},
      );
      final keys = {for (final i in items) i.key};
      expect(keys, isNot(contains('attenuate')));
      expect(keys, isNot(contains('evapotranspiration')));
      expect(keys, contains('glacier lake outburst'));
    });

    test('例句挑完整的句子，不用混进标题、作者和摘要标题的那句', () {
      const header = 'Glacier contribution to streamflow under climate warming in the upper Indus basin Khan, Asif, Immerzeel, Walter Nature Communications (2022) Abstract Glaciers are a major water source.';
      const clean = 'Meltwater dominates late-summer streamflow in the upper Indus basin.';
      expect(exampleScore(clean), lessThan(exampleScore(header)));
      expect(exampleScore('Introduction Mountain hydrology depends strongly on snow.'), greaterThan(exampleScore('Mountain hydrology depends strongly on snow and glacier melt.')));
      final sel = WordSelector(dic, glossary);
      final items = sel.select([Para(header, page: 1), const Para(clean, page: 4)]);
      final sf = items.firstWhere((i) => i.key == 'streamflow', orElse: () => throw StateError('没挑出 streamflow：${items.map((i) => i.key)}'));
      expect((sf.example, sf.page, sf.count), (clean, 4, 2));
    });

    test('多篇合并：次数相加，别的文献的原句进 examples', () {
      final sel = WordSelector(dic, glossary);
      final a = sel.select([paras[0]]);
      final b = sel.select([const Para('Evapotranspiration was ubiquitous across sites.', page: 7)]);
      final c = sel.select([const Para('Evapotranspiration again.', page: 2)]);
      final m = WordSelector.merge([a, b, c]);
      final et = m.firstWhere((i) => i.key == 'evapotranspiration');
      expect(m.first.key, 'evapotranspiration', reason: '出现在三篇里的排最前');
      expect(et.count, 3);
      expect(et.ref, 0);
      expect(et.papers, {0, 1, 2});
      expect(et.examples.map((e) => e['ref']), [1, 2]);
      expect(et.toJson()['examples'], isA<List>());
      final back = WordItem.fromJson(jsonDecode(jsonEncode(et.toStore())) as Map<String, dynamic>);
      expect(back.papers, {0, 1, 2});
      expect(back.examples.length, 2);
    });
  });

  group('生词表', () {
    test('从文献库生成、保存、导出、发给 HydroSpeak（拆成每条 300 个词）', () async {
      final db = await syncedLibrary(tmp);
      final res = WordResources(dic, glossary);
      final uid = uidByTitle(db, 'Evaluation of IMERG');
      final paper = paperByUid(db, uid)!;
      final w = await buildWordList(db, res, WordListScope.paper(paper));
      expect(w.listId, 'paper-${paper.enlId}');
      expect(w.items, isNotEmpty);
      expect(w.refs.single.enlId, paper.enlId);
      saveWordList(db, w);
      expect(listWordLists(db).single.$4, w.items.length);
      final again = loadWordList(db, w.listId)!;
      expect(again.items.length, w.items.length);
      expect(again.items.first.key, w.items.first.key);
      expect(wordListCsv(w), startsWith('﻿词,类型,中文'));
      expect(wordListXlsx(w).sublist(0, 2), [0x50, 0x4b]);

      final hub = LinkHub(p.join(tmp.path, 'LinkHub'));
      final big = WordList(
        listId: 'pick-test',
        name: '测试',
        scope: WordListScope.pick([uid]),
        level: 2,
        items: [
          for (var i = 0; i < 650; i++)
            WordItem(key: 'w$i', kind: 'word', text: 'w$i', zh: '词', ipa: '', rank: 9000, forms: ['w$i'], count: 1, first: 0, page: 1, example: ''),
        ],
        refs: [PaperRef.of(paper)],
      );
      final files = sendWordList(hub, db, big);
      expect(files.length, 3);
      final items = [for (final f in files) jsonDecode(File(f).readAsStringSync()) as Map<String, dynamic>];
      expect(items.map((m) => (m['extra'] as Map)['list_id']).toSet(), {'pick-test'});
      expect(items.map((m) => ((m['extra'] as Map)['items'] as List).length), [300, 300, 50]);
      expect(items.first['kind'], 'vocab');
      expect(items.first['to'], 'hydrospeak');
      expect(((items.first['extra'] as Map)['items'] as List).first, containsPair('ref', 0));
      expect(hydroWordbookLink('paper-1'), 'hydrospeak://wordbook?list=paper-1&from=litdesk');

      // 真实生词表发出去的条目，逐项对照 HydroSpeak 收件的格式（hydrospeak 仓库 app/test/fixtures/linkhub_vocab/item1.json）
      final real = jsonDecode(File(sendWordList(hub, db, w).single).readAsStringSync()) as Map<String, dynamic>;
      final extra = real['extra'] as Map<String, dynamic>;
      expect(extra.keys.toSet(), {'list_id', 'list', 'level', 'items'});
      expect((extra['list_id'], extra['level']), (w.listId, w.level));
      final refs = real['refs'] as List;
      for (final it in (extra['items'] as List).cast<Map<String, dynamic>>()) {
        expect(it['key'], isA<String>().having((k) => k.isNotEmpty && !k.contains('|'), '非空、不带竖线', isTrue));
        expect(it['kind'], isIn(['term', 'word', 'phrase']));
        for (final k in ['text', 'zh', 'ipa', 'example']) {
          expect(it[k], isA<String>(), reason: k);
        }
        for (final k in ['rank', 'count', 'page', 'ref']) {
          expect(it[k], isA<int>(), reason: k);
        }
        expect(it['forms'], isA<List>().having((f) => f.every((x) => x is String), '都是字符串', isTrue));
        expect(it['count'] as int, greaterThan(0));
        expect(it['ref'] as int, lessThan(refs.length));
        if (it['kind'] == 'term') expect(it['rank'], 0, reason: '术语的 rank 写 0');
        for (final e in (it['examples'] as List?) ?? const []) {
          expect((e as Map).keys.toSet(), {'text', 'page', 'ref'});
        }
      }
      final bad = WordList(
        listId: 'pick-bad',
        name: '坏 key',
        scope: WordListScope.pick([uid]),
        level: 2,
        items: [
          for (final k in ['', 'a|b', 'ok'])
            WordItem(key: k, kind: 'word', text: k, zh: '', ipa: '', rank: 9000, forms: [k], count: 1, first: 0, page: 1, example: ''),
        ],
        refs: [PaperRef.of(paper)],
      );
      final sentBad = jsonDecode(File(sendWordList(hub, db, bad).single).readAsStringSync()) as Map<String, dynamic>;
      expect([for (final i in (sentBad['extra'] as Map)['items'] as List) (i as Map)['key']], ['ok']);
      db.close();
    });

    test('读 HydroSpeak 的 words.json；格式不对就当没有', () {
      final hub = LinkHub(p.join(tmp.path, 'LinkHub'));
      expect(HydroWords.read(hub).known, isEmpty);
      hub.writeJson('hydrospeak/words.json', {
        'format': 'hydrospeak-words', 'version': 1, 'known': ['Runoff', 'basin'], 'learning': ['evapotranspiration'],
      });
      final w = HydroWords.read(hub);
      expect(w.known, {'runoff', 'basin'});
      expect(w.learning, {'evapotranspiration'});
      hub.writeJson('hydrospeak/words.json', {'format': 'other', 'known': ['x']});
      expect(HydroWords.read(hub).known, isEmpty);
    });

    test('没有 PDF 正文时用摘要和 md', () async {
      final db = await syncedLibrary(tmp);
      final uid = uidByTitle(db, 'Permafrost degradation');
      db.exec("delete from chunks where paper_uid=? and source_kind='pdf'", [uid]);
      db.exec("update attachments set present=0 where paper_uid=? and kind='pdf'", [uid]);
      final (paras, src) = await paperParas(db, uid, pdf: (_) async => PdfExtract());
      expect(src, anyOf('md', 'title'));
      expect(paras.first.text, startsWith('Permafrost degradation'));
      db.close();
    });
  });

  group('阅读看板与数据方法', () {
    test('按月读完、年份分布、期刊、术语地图', () async {
      final db = await syncedLibrary(tmp);
      final s = readingStats(db);
      expect(s.papers, 7);
      expect(s.read, 5);
      expect(s.unread, 2);
      expect(s.withNotes, greaterThan(0));
      expect(s.months, isNotEmpty);
      expect(s.readByMonth.fold(0, (a, b) => a + b), s.withNotes);
      expect(s.years.last, 2024);
      expect(s.yearAll.fold(0, (a, b) => a + b), 7);
      expect(s.journals.first.$2, greaterThanOrEqualTo(1));
      expect(s.labels.first.$1, '降水产品');
      final month = s.months[s.readByMonth.indexWhere((n) => n > 0)];
      expect(readingMonth(db, month), isNotEmpty);
      final tm = termMap(db, kind: '数据', partnerKind: '方法');
      expect(tm.rows, isNotEmpty);
      final rean = tm.rows.firstWhere((r) => r.term == '再分析'); // 别名 ERA5、ERA5-Land
      expect(rean.n, greaterThanOrEqualTo(2));
      expect(rean.hist.length, tm.years.$2 - tm.years.$1 + 1);
      expect(rean.partners, isNotEmpty);
      // Andes 词干化后是 and：不能因此算作每篇都提到安第斯山
      expect(termMap(db, kind: '区域').rows.where((r) => r.term == '安第斯山'), isEmpty);
      db.close();
    });
  });
}
