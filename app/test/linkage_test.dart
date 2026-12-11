import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:litdesk/core/compare/model.dart';
import 'package:litdesk/core/compare/service.dart';
import 'package:litdesk/core/db.dart';
import 'package:litdesk/core/glossary.dart';
import 'package:litdesk/core/import_v1.dart';
import 'package:litdesk/core/linkage.dart';
import 'package:litdesk/core/compare/store.dart';
import 'package:litdesk/core/llm/service.dart';
import 'package:litdesk/core/secrets.dart';
import 'package:litdesk/core/settings.dart';
import 'package:litdesk/core/sync.dart';
import 'package:litdesk/core/util.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';
import 'package:sqlite3/sqlite3.dart';

import 'support/env.dart';
import 'support/fixture_lib.dart';
import 'support/lib_env.dart';

void main() {
  late Directory tmp;
  late LitDb db;
  late LinkHub hub;

  setUpAll(() async {
    await pdfrxInitialize(tmpPath: '${Directory.systemTemp.path}/litdesk_pdfrx_test');
  });
  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('litdesk_link_');
    db = await syncedLibrary(tmp);
    hub = LinkHub(p.join(tmp.path, 'LinkHub'));
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  test('写文献目录、登记、读别的软件的登记', () {
    hub.register('2.0.0');
    final n = hub.writeLibrary(db, enlPath: 'D:/x.enl');
    expect(n, 7, reason: '回收站里的不写');
    final lib = hub.readJson('litdesk/library.json')!;
    expect(lib['format'], 'litdesk-library');
    final imerg = (lib['papers'] as List).cast<Map>().firstWhere((x) => asStr(x['title']).startsWith('Evaluation of IMERG'));
    expect(imerg['has_pdf'], isTrue);
    expect(imerg['has_md'], isTrue);
    expect(imerg['read'], isTrue);
    expect(imerg['citation'], '{Zhang, 2021 #1}');
    expect(imerg['link'], startsWith('litdesk://paper?doi='));
    hub.writeJson('apps/researchnote.json', {
      'format': 'linkhub-app', 'version': 1, 'app': 'researchnote', 'scheme': 'researchnote', 'accepts': ['note', 'comparison'],
    });
    expect(hub.apps().keys, containsAll(['litdesk', 'researchnote']));
    expect(hub.accepts('researchnote', 'comparison'), isTrue);
    expect(hub.accepts('hydrospeak', 'sentence'), isFalse, reason: '没登记的软件不显示发送按钮');
  });

  test('活动记录按 id 合并，按月分文件', () {
    final d1 = DateTime(2026, 11, 30, 21), d2 = DateTime(2026, 12, 11, 9), d3 = DateTime(2026, 12, 11, 10);
    hub.recordActivity([
      Activity(id: 'read-a', kind: 'paper_read', title: 'A', time: d1),
      Activity(id: 'read-b', kind: 'paper_read', title: 'B', time: d2),
    ]);
    hub.recordActivity([Activity(id: 'read-b', kind: 'paper_read', title: 'B 改名', time: d3), Activity(id: 'note-c', kind: 'note', title: 'C', time: d3)]);
    final dec = hub.activityOf('litdesk', '2026-12');
    expect(dec['2026-12-11']!.map((x) => x['title']), ['B 改名', 'C']);
    expect(hub.activityOf('litdesk', '2026-11')['2026-11-30']!.single['id'], 'read-a');
    expect(asStr(dec['2026-12-11']!.first['time']), matches(RegExp(r'^2026-12-11T10:00:00[+-]\d\d:\d\d$')));
  });

  test('收件箱：发出去、收进来、处理完移走、坏文件放 failed', () {
    final uid = uidByTitle(db, 'Evaluation of IMERG');
    final ref = PaperRef.of(papersByUids(db, [uid]).single);
    final path = hub.send(to: 'researchnote', kind: 'comparison', title: '降水产品对比', text: '| a | b |', refs: [ref], link: 'litdesk://compare?id=3');
    final sent = jsonDecode(File(path).readAsStringSync()) as Map;
    expect(sent['format'], 'linkhub-item');
    expect(sent['from'], 'litdesk');
    expect((sent['refs'] as List).single['enl_id'], 1);
    expect(p.basename(path), matches(RegExp(r'^\d{8}-\d{6}-litdesk-[0-9a-f]{6}\.json$')));

    // ResearchNote 发来一条“打开这篇文献”
    final inbox = Directory(p.join(hub.dir, 'inbox', 'litdesk'))..createSync(recursive: true);
    File(p.join(inbox.path, '20261211-120000-researchnote-abcdef.json')).writeAsStringSync(jsonEncode({
      'format': 'linkhub-item', 'version': 1, 'id': 'abcdef123456', 'from': 'researchnote', 'to': 'litdesk', 'kind': 'paper',
      'title': '组会上提到的文献', 'refs': [{'doi': 'HTTPS://doi.org/${ref.doi.toUpperCase()}'}], 'extra': {'action': 'open'},
    }));
    File(p.join(inbox.path, 'broken.json')).writeAsStringSync('{not json');
    final items = hub.pending();
    expect(items.single.from, 'researchnote');
    final r = items.single.refs.single;
    expect(findPaperUid(db, doi: r.doi, enlId: r.enlId, title: r.title), uid, reason: 'DOI 大小写和前缀不同也能对上');
    hub.done(items.single);
    expect(hub.pending(), isEmpty);
    expect(File(p.join(inbox.path, 'done', '20261211-120000-researchnote-abcdef.json')).existsSync(), isTrue);
    expect(File(p.join(inbox.path, 'failed', 'broken.error.txt')).existsSync(), isTrue);
  });

  test('读 ResearchNote 的讨论记录，对比表里“组会讨论”一栏自动填上', () {
    final imerg = uidByTitle(db, 'Evaluation of IMERG');
    final glacier = uidByTitle(db, 'Glacier runoff');
    final pi = papersByUids(db, [imerg]).single, pg = papersByUids(db, [glacier]).single;
    hub.writeJson('researchnote/papers.json', {
      'format': 'researchnote-papers',
      'version': 1,
      'papers': [
        {
          'title': pi.title, 'doi': 'https://doi.org/${pi.doi}', 'endnote_record': '',
          'discussions': [
            {'date': '2026-11-02', 'kind': '想法', 'text': 'IMERG 在高海拔低估明显', 'meeting': '组会'},
            {'date': '2026-12-01', 'kind': '待办', 'text': '补 ERA5-Land 对比', 'status': '进行中'},
          ],
        },
        {'title': 'Glacier runoff contribution', 'endnote_record': '${pg.enlId}', 'discussions': [{'date': '2026-10-01', 'kind': '问题', 'text': '冰川模型参数怎么率定'}]},
      ],
    });
    final rn = hub.researchNote();
    expect(rn.count, 2);
    expect(rn.discussionsOf(pi).first['text'], '补 ERA5-Land 对比', reason: '新的在前');
    expect(rn.discussionsOf(pg).single['kind'], '问题', reason: '没有 DOI 时按 EndNote 记录号对应');
    final svc = CompareService(db, discussions: rn.discussionsOf);
    final c = svc.create('讨论', [imerg, glacier], [presetDim('rn')]);
    expect(c.cell(imerg, 'rn').value, contains('补 ERA5-Land 对比'));
    expect(c.cell(imerg, 'rn').evidence.single.label, 'ResearchNote');
  });

  test('链接解析与生成', () {
    final r = parseLink('litdesk://paper?doi=10.1000%2Fabc&enl=12')!;
    expect(r.action, 'paper');
    expect(r.params['doi'], '10.1000/abc');
    expect(r.enlId, 12);
    expect(parseLink('researchnote://paper?doi=x'), isNull);
    expect(parseLink('LitDesk://Compare?id=3')!.action, 'compare');
    final link = linkTo('reviewme', 'review', {'period': 'day', 'date': '2026-12-11'});
    expect(link, 'reviewme://review?period=day&date=2026-12-11');
    expect(Uri.parse(linkTo('hydrospeak', 'paper', {'title': 'A b/c'})).queryParameters['title'], 'A b/c');
  });

  test('同步时记下新加、读完、新写要点，第一次同步不记', () async {
    final root = p.join(tmp.path, 'lib2');
    final recs = fixtureRecords();
    final enl = makeLibrary(root, records: recs);
    final db2 = LitDb.open(p.join(tmp.path, 'home2', 'litdesk.db'));
    seedGlossary(db2.db, loadSeedTables());
    final s1 = Syncer(db2, LibrarySettings(enlPath: enl));
    await s1.run();
    expect(s1.events, isEmpty);
    recs[6]['custom_3'] = '10400';
    recs.add({...recs[6], 'title': 'A brand new paper on snow drought', 'custom_3': '', 'md': 'none', 'pdf': false});
    makeLibrary(root, records: recs);
    final s2 = Syncer(db2, LibrarySettings(enlPath: enl));
    await s2.run();
    final ev = {for (final (k, uid) in s2.events) '$k:${papersByUids(db2, [uid]).single.title.substring(0, 12)}'};
    expect(ev, {'paper_read:An unread pa', 'paper_added:A brand new '}, reason: 'md 文件重写了但内容没变，不算新写要点');
    // 改一篇的要点内容
    recs[0]['md_sections'] = {...(recs[0]['md_sections'] as Map), '结论': '新的结论：IMERG 需要按海拔订正。'};
    makeLibrary(root, records: recs);
    final s3 = Syncer(db2, LibrarySettings(enlPath: enl));
    await s3.run();
    expect([for (final (k, uid) in s3.events) '$k:${papersByUids(db2, [uid]).single.title.substring(0, 12)}'], ['note:Evaluation o']);
    db2.close();
  });

  test('导入 1.0：文献组、矩阵、译文、不发送标记；重复导入跳过', () {
    final v1 = p.join(tmp.path, 'v1', 'litdesk.db');
    Directory(p.dirname(v1)).createSync(recursive: true);
    final src = sqlite3.open(v1);
    src.execute('''
      create table papers(uid text primary key, enl_id integer, status text, title text, doi text, no_api integer default 0);
      create table translations(text_hash text, lang text, text text, model text, created text, primary key(text_hash, lang));
      create table paper_sets(id integer primary key autoincrement, name text unique, uids text, created text);
      create table matrices(id integer primary key autoincrement, name text, fields text, uids text, cells text, mode text, created text, updated text);
    ''');
    final imerg = papersByUids(db, [uidByTitle(db, 'Evaluation of IMERG')]).single;
    final swat = papersByUids(db, [uidByTitle(db, 'Comparison of satellite')]).single;
    src.execute("insert into papers values('old1', ${imerg.enlId}, 'active', ?, ?, 1)", [imerg.title, imerg.doi]);
    src.execute("insert into papers values('old2', 999, 'active', ?, '', 0)", [swat.title]);
    src.execute("insert into papers values('old3', 555, 'active', 'A paper deleted from EndNote', '', 0)");
    final glacier = papersByUids(db, [uidByTitle(db, 'Glacier runoff')]).single;
    src.execute("insert into translations values(?, 'zh', '冰川融水贡献的中文摘要', 'deepseek-chat', '2026-01-01')", [sha1Hex(glacier.abstract)]);
    src.execute('''insert into paper_sets(name, uids, created) values('降水产品', '["old1","old2","old3"]', '2026-01-01')''');
    src.execute('insert into matrices(name, fields, uids, cells, mode, created, updated) values(?,?,?,?,?,?,?)', [
      '高原降水',
      jsonEncode([{'key': 'data', 'name': '数据'}, {'key': 'c_偏差', 'name': '偏差', 'hint': '系统偏差', 'custom': true}]),
      jsonEncode(['old1', 'old2', 'old3']),
      jsonEncode({
        'old1': {'data': {'value': 'IMERG、ERA5', 'source': 'md 要点·数据', 'mode': 'rule'}, 'c_偏差': {'value': '低估 20%', 'source': '摘要', 'quote': 'underestimates', 'mode': 'llm', 'model': 'deepseek-chat', 'verified': true}},
        'old2': {'data': {'value': '我改过的', 'mode': 'manual'}},
      }),
      '', '2026-01-01', '2026-01-02',
    ]);
    src.close();

    final res = importV1(db, v1);
    expect(res.matched, 2);
    expect(res.sets, 1);
    expect(res.comparisons, 1);
    expect(res.translations, 1);
    expect(res.noApi, 1);
    expect(res.notes.single, contains('1 篇文献没对上'));
    expect(papersByUids(db, [imerg.uid]).single.noApi, isTrue);
    expect(listPaperSets(db).single.$3, [imerg.uid, swat.uid]);
    final c = loadComparison(db, listComparisons(db).single.id)!;
    expect(c.dims.map((d) => d.kind), [DimKind.smart, DimKind.custom]);
    expect(c.cell(imerg.uid, 'c_偏差').status, CellStatus.llm);
    expect(c.cell(imerg.uid, 'c_偏差').verified, isTrue);
    expect(c.cell(swat.uid, 'data').status, CellStatus.manual);
    expect(c.cell(imerg.uid, 'data').evidence.single.label, 'md 要点·数据');
    final svc = CompareService(db);
    expect(svc.texts(glacier).zhAbstract, '冰川融水贡献的中文摘要', reason: '1.0 的摘要译文能直接用');

    final again = importV1(db, v1);
    expect(again.comparisons, 0);
    expect(again.skipped, 1);
    expect(listComparisons(db).length, 1);
  });

  test('粘贴 ResearchNote 连接码导入大模型设置', () async {
    final home = Directory(p.join(tmp.path, 'home3'))..createSync();
    final settings = Settings.load(home.path);
    final secrets = MemorySecrets();
    final llm = LlmService(settings, secrets);
    final payload = {
      'v': 1,
      'a': {
        'llm': {
          'order': ['dashscope', 'deepseek'],
          'providers': {
            'deepseek': {'enabled': true, 'base_url': '', 'model': 'deepseek-chat', 'label': '', 'key': 'sk-test'},
            'nonexistent': {'enabled': true},
          },
        },
      },
    };
    final code = 'RN1.${base64Url.encode(ZLibCodec(level: 9).encode(utf8.encode(jsonEncode(payload)))).replaceAll('=', '')}';
    expect(await llm.importConnectionCode(code), 1);
    expect(settings.enabledProviders.single.id, 'deepseek');
    expect(await llm.apiKey('deepseek'), 'sk-test');
    expect(settings.llmOrder.take(2), ['dashscope', 'deepseek']);
    expect(Settings.load(home.path).provider('deepseek').model, 'deepseek-chat', reason: '已经存盘');
    expect(() => parseResearchNoteCode('abc'), throwsFormatException);
  });
}
