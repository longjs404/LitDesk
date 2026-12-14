import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:litdesk/core/db.dart';
import 'package:litdesk/core/linkage.dart';
import 'package:litdesk/core/llm/client.dart';
import 'package:litdesk/core/llm/local_model.dart';
import 'package:litdesk/core/llm/service.dart';
import 'package:litdesk/core/plan.dart';
import 'package:litdesk/core/reviewme.dart';
import 'package:litdesk/core/secrets.dart';
import 'package:litdesk/core/settings.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import 'support/lib_env.dart';

class FakeLocal implements LocalRunner {
  FakeLocal({this.ready = true, this.fail = false});

  @override
  bool ready;
  final bool fail;
  final calls = <(String, String, bool)>[];

  @override
  String get label => '本地模型（测试）';

  @override
  String get modelName => 'fake-2b';

  @override
  Future<String> chat(String system, String user, {required bool json, required int maxTokens, required double temperature}) async {
    calls.add((system, user, json));
    if (fail) throw StateError('模型文件坏了');
    return json ? '{"ok": true}' : '本地回答';
  }
}

Map<String, dynamic> readItem(String path) => jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;

void main() {
  late Directory tmp;
  late LitDb db;

  setUpAll(() async {
    await pdfrxInitialize(tmpPath: '${Directory.systemTemp.path}/litdesk_pdfrx_test');
  });
  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('litdesk_plan_');
    db = await syncedLibrary(tmp);
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  group('阅读计划', () {
    test('加入、去重、拖动排序、改状态记时间、到期提醒', () {
      final glacier = uidByTitle(db, 'Glacier runoff');
      final aerosol = uidByTitle(db, 'An unread paper');
      expect(planLists(db).single.name, defaultPlanList);
      expect(addToPlan(db, [glacier, aerosol, glacier]), (2, 0), reason: '同一篇只加一次');
      expect(addToPlan(db, [glacier]), (0, 1));
      expect(() => addToPlan(db, [glacier], due: '12/01'), throwsArgumentError);
      var items = planItems(db);
      expect([for (final it in items) it.uid], [glacier, aerosol]);
      final g = items[0], a = items[1];

      movePlanItem(db, a.id, '待读', beforeId: g.id);
      expect([for (final it in planItems(db, status: '待读')) it.uid], [aerosol, glacier]);

      movePlanItem(db, g.id, '在读');
      final g2 = planItem(db, g.id)!;
      expect(g2.status, '在读');
      expect(g2.started, isNotEmpty, reason: '开始读的时间');
      expect(g2.finished, isEmpty);

      updatePlanItem(db, a.id, priority: 1, due: '2026-12-01', note: '看气溶胶对降水的影响');
      items = planItems(db, today: DateTime(2026, 12, 11));
      final a2 = items.firstWhere((it) => it.id == a.id);
      expect((a2.priority, a2.priorityName, a2.due, a2.note), (1, '高', '2026-12-01', '看气溶胶对降水的影响'));
      expect(a2.overdue, isTrue);
      expect(a2.shortName, contains('2024'));

      final agenda = planAgenda(db, today: DateTime(2026, 12, 11));
      expect([for (final it in agenda) it.uid], [glacier, aerosol], reason: '在读的排最前，其次是过期的');

      updatePlanItem(db, g.id, status: '已读');
      expect(planItem(db, g.id)!.finished, isNotEmpty);
      final l = planLists(db).single;
      expect((l.count, l.todo, l.doing, l.done), (2, 1, 0, 1));
      removePlanItem(db, a.id);
      expect(planItems(db).length, 1);
    });

    test('清单：新建、重名、移到别的清单、删完留一个默认清单', () {
      final glacier = uidByTitle(db, 'Glacier runoff');
      final imerg = uidByTitle(db, 'Evaluation of IMERG');
      final second = createPlanList(db, '开题要读');
      final first = ensureDefaultList(db);
      expect(planLists(db).first.name, defaultPlanList, reason: '先建别的清单时也先有默认清单');
      expect(() => createPlanList(db, '开题要读'), throwsArgumentError);
      expect(() => createPlanList(db, '  '), throwsArgumentError);
      addToPlan(db, [glacier]);
      addToPlan(db, [glacier, imerg], listId: second);
      final inFirst = planItems(db, listId: first).single;
      expect(() => updatePlanItem(db, inFirst.id, listId: second), throwsArgumentError, reason: '目标清单里已经有这篇');
      renamePlanList(db, second, '开题');
      expect(planLists(db).map((l) => l.name), [defaultPlanList, '开题']);
      expect(planItemsForPaper(db, glacier).map((it) => it.listName), [defaultPlanList, '开题']);
      deletePlanList(db, first);
      expect(planLists(db).single.name, '开题');
      deletePlanList(db, second);
      expect(planLists(db).single.name, defaultPlanList, reason: '全删了会重建默认清单');
      expect(planItems(db), isEmpty);
    });

    test('同步后有 ReadNum 的自动标为已读', () {
      final glacier = uidByTitle(db, 'Glacier runoff');
      final imerg = uidByTitle(db, 'Evaluation of IMERG');
      addToPlan(db, [glacier, imerg], status: '在读');
      expect(syncPlanWithReadnum(db), 1);
      final byUid = {for (final it in planItems(db)) it.uid: it};
      expect(byUid[imerg]!.status, '已读');
      expect(byUid[imerg]!.finished, isNotEmpty);
      expect(byUid[glacier]!.status, '在读');
      expect(syncPlanWithReadnum(db), 0, reason: '第二次没有可改的');
    });
  });

  group('联动格式', () {
    test('发给 ReviewMe 的待办、发给 ResearchNote 的问题符合联动协议', () {
      final hub = LinkHub(p.join(tmp.path, 'LinkHub'));
      final glacier = uidByTitle(db, 'Glacier runoff');
      addToPlan(db, [glacier], due: '2026-12-20', note: '看冰川径流怎么分割');
      final it = planItems(db).single;
      final m = readItem(sendPlanTaskTo(hub, db, it, period: 'week', goal: '开题报告'));
      expect((m['format'], m['version'], m['from'], m['to'], m['kind']), ('linkhub-item', 1, 'litdesk', 'reviewme', 'task'));
      expect(m['title'], startsWith('读：'));
      expect(m['text'], contains('看冰川径流怎么分割'));
      expect(m['extra'], {'due': '2026-12-20', 'period': 'week', 'goal': '开题报告'});
      expect((m['refs'] as List).single['title'], startsWith('Glacier runoff'));
      expect(m['link'], startsWith('litdesk://paper?'));
      expect(planItem(db, it.id)!.reviewmeSent, isNotEmpty, reason: '记下发送时间');
      expect(readItem(sendPlanTaskTo(hub, db, it, period: 'decade'))['extra']['period'], 'week', reason: '不认识的周期按周');

      final paper = papersByUids(db, [glacier]).single;
      final q = readItem(hub.sendQuestion('冰川融水比例是怎么估的？', person: '导师', refs: [PaperRef.of(paper)], note: '第 5 页'));
      expect((q['to'], q['kind'], q['title'], q['text']), ('researchnote', 'question', '冰川融水比例是怎么估的？', '第 5 页'));
      expect(q['extra'], {'person': '导师'});
      expect((q['refs'] as List).single['doi'], paper.doi);
    });

    test('读 ReviewMe 的 plan.json；格式不对就当没有', () {
      final hub = LinkHub(p.join(tmp.path, 'LinkHub'));
      expect(ReviewMePlan.read(hub), isNull);
      expect(ReviewMePlan.read(null), isNull);
      hub.writeJson('reviewme/plan.json', {
        'format': 'reviewme-plan',
        'version': 1,
        'updated': '2026-12-11T20:00:00+08:00',
        'goals': [
          {'title': '完成开题报告', 'horizon': 'month', 'area': '科研', 'progress': 0.4, 'due': '2026-12-31', 'link': 'reviewme://goal?id=g1'},
        ],
        'week': {
          'period': 'week',
          'start': '2026-12-07',
          'end': '2026-12-13',
          'done': 3,
          'total': 5,
          'items': [
            {'title': '读两篇冰川文献', 'goal': '完成开题报告', 'due': '2026-12-12', 'done': false, 'today': true, 'link': ''},
          ],
        },
        'habits': [
          {'name': '英语听力', 'today': true, 'week_count': 4, 'week_target': 5, 'streak': 6},
        ],
      });
      final plan = ReviewMePlan.read(hub)!;
      expect((plan.start, plan.end, plan.done, plan.total), ('2026-12-07', '2026-12-13', 3, 5));
      expect((plan.goals.single.title, plan.goals.single.progress, ReviewMePlan.horizonNames[plan.goals.single.horizon]), ('完成开题报告', 0.4, '本月'));
      expect((plan.week.single.today, plan.week.single.done), (true, false));
      expect((plan.habits.single.weekCount, plan.habits.single.streak), (4, 6));
      hub.writeJson('reviewme/plan.json', {'format': 'reviewme-plan', 'version': 2});
      expect(ReviewMePlan.read(hub), isNull, reason: '版本不认识');
    });
  });

  group('本地模型', () {
    test('没有可用的大模型时用本地模型；都失败时把原因都报出来', () async {
      final home = Directory(p.join(tmp.path, 'home_llm'))..createSync();
      final settings = Settings.load(home.path);
      final secrets = MemorySecrets();
      final local = FakeLocal();
      final llm = LlmService(settings, secrets, local: local);
      expect((llm.configured, llm.onlyLocal), (true, true));
      final r = await llm.run('你是助手', '总结一下', json: true);
      expect((r.text, r.provider, r.model), ('{"ok": true}', '本地模型（测试）', 'fake-2b'));
      expect(local.calls.single.$3, isTrue, reason: '要 JSON 时告诉本地模型');

      // 服务商报错时换本地模型
      settings.saveProvider(ProviderConfig(id: 'deepseek', enabled: true));
      await secrets.set('llm.deepseek', 'sk-test');
      final failing = LlmService(settings, secrets, local: local, client: MockClient((_) async => http.Response('{"error":{"message":"余额不足"}}', 402)));
      expect(failing.onlyLocal, isFalse);
      final r2 = await failing.run('s', 'u', json: false);
      expect((r2.text, r2.provider), ('本地回答', '本地模型（测试）'));

      final broken = LlmService(settings, secrets, local: FakeLocal(fail: true), client: MockClient((_) async => http.Response('bad gateway', 502)));
      await expectLater(
        broken.run('s', 'u'),
        throwsA(isA<LlmException>().having((e) => e.message, 'message', allOf(contains('DeepSeek'), contains('模型文件坏了')))),
      );

      settings.saveProvider(ProviderConfig(id: 'deepseek', enabled: false));
      final none = LlmService(settings, secrets, local: FakeLocal(ready: false));
      expect(none.configured, isFalse);
      await expectLater(none.run('s', 'u'), throwsA(isA<LlmException>().having((e) => e.message, 'message', contains('本地模型'))));
    });

    test('长提示词留头尾；镜像顺序；认 GGUF 文件头；模型清单', () {
      expect(fitPrompt('短文本', 100), '短文本');
      final long = 'H' * 5000 + 'T' * 5000;
      final out = fitPrompt(long, 4000);
      expect(out.length, 4000);
      expect(out, startsWith('HHHH'));
      expect(out, endsWith('T' * 600));
      expect(out, contains('内容过长'));

      expect(mirrorList(''), ['https://hf-mirror.com', 'https://huggingface.co']);
      expect(mirrorList('https://hf-mirror.com/'), ['https://hf-mirror.com', 'https://huggingface.co']);
      expect(mirrorList(' https://my.mirror/ '), ['https://my.mirror', 'https://hf-mirror.com', 'https://huggingface.co']);

      final good = File(p.join(tmp.path, 'a.gguf'))..writeAsBytesSync([...ascii.encode('GGUF'), 3, 0, 0, 0]);
      final bad = File(p.join(tmp.path, 'b.gguf'))..writeAsStringSync('<html>');
      expect((looksLikeGguf(good), looksLikeGguf(bad), looksLikeGguf(File(p.join(tmp.path, 'none')))), (true, false, false));

      expect(localModelById('nope').id, localModels.first.id, reason: '设置里的型号不认识时用默认');
      for (final m in localModels) {
        expect(m.sources, isNotEmpty);
        expect(m.sources.every((s) => s.$2.endsWith('.gguf') && s.$1.contains('/')), isTrue);
        expect(m.fileName, '${m.id}.gguf');
      }
    });

    test('下载：第一个地址没有就换下一个，断了能续传，不是 GGUF 的不要', () async {
      final body = [...ascii.encode('GGUF'), for (var i = 0; i < 200000; i++) i % 251];
      final hits = <String>[];
      var cutOnce = true;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        hits.add('${req.uri.path} ${req.headers.value(HttpHeaders.rangeHeader) ?? ''}'.trim());
        final res = req.response;
        if (req.uri.path.contains('/first/')) {
          res.statusCode = 404;
        } else if (req.uri.path.contains('/html/')) {
          res.headers.contentType = ContentType.html;
          res.write('<html>login</html>');
        } else {
          final range = req.headers.value(HttpHeaders.rangeHeader);
          final from = range == null ? 0 : int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)![1]!);
          if (from > 0) {
            res.statusCode = 206;
            res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $from-${body.length - 1}/${body.length}');
          }
          res.contentLength = body.length - from;
          if (cutOnce && from == 0) {
            // 第一次只给一半就断开
            cutOnce = false;
            final sock = await res.detachSocket();
            sock.add(body.sublist(0, 100000));
            await sock.flush();
            sock.destroy();
            return;
          }
          res.add(body.sublist(from));
        }
        await res.close();
      });
      addTearDown(() => server.close(force: true));
      final base = 'http://127.0.0.1:${server.port}';
      const spec = LocalModelSpec(id: 't', name: 'T', sizeMb: 1, sources: [('first/repo', 'a.gguf'), ('second/repo', 'b.gguf')], note: '');
      final dest = p.join(tmp.path, 'models', spec.fileName);
      final dl = ModelDownloader(mirrors: [base]);
      // 第一次：first 404，second 断在一半 → 报错，留下 .part
      await expectLater(dl.download(spec, dest, (_) {}), throwsException);
      expect(File('$dest.part').lengthSync(), 100000);
      // 第二次：从断点续传
      DownloadProgress? last;
      await dl.download(spec, dest, (x) => last = x);
      expect(File(dest).readAsBytesSync(), body);
      expect(File('$dest.part').existsSync(), isFalse);
      expect(hits.where((h) => h.contains('bytes=100000-')), isNotEmpty, reason: '续传带 Range');
      expect(last!.done, body.length);
      // 已经下载好的不再下载
      final n = hits.length;
      await dl.download(spec, dest, (_) {});
      expect(hits.length, n);

      const html = LocalModelSpec(id: 'h', name: 'H', sizeMb: 1, sources: [('html/repo', 'x.gguf')], note: '');
      final hdest = p.join(tmp.path, 'models', html.fileName);
      await expectLater(dl.download(html, hdest, (_) {}), throwsA(predicate((e) => '$e'.contains('GGUF'))));
      expect(File(hdest).existsSync(), isFalse);
    });
  });
}
