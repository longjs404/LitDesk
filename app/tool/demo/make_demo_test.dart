// 生成演示和截图用的数据（合成文献库、联动目录、两个对比、阅读计划、生词表、ReviewMe 本周计划）。
// 用法：LITDESK_DEMO=/tmp/litdesk_demo flutter test tool/demo/make_demo_test.dart
// 之后用 LITDESK2_HOME=$LITDESK_DEMO/home 启动应用。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:litdesk/core/compare/model.dart';
import 'package:litdesk/core/compare/service.dart';
import 'package:litdesk/core/compare/store.dart';
import 'package:litdesk/core/db.dart';
import 'package:litdesk/core/glossary.dart';
import 'package:litdesk/core/linkage.dart';
import 'package:litdesk/core/plan.dart';
import 'package:litdesk/core/sync.dart';
import 'package:litdesk/core/wordlist/dictionary.dart';
import 'package:litdesk/core/wordlist/lists.dart';
import 'package:litdesk/core/wordlist/select.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import '../../test/support/env.dart';
import '../../test/support/fixture_lib.dart';
import '../../test/support/lib_env.dart';

void main() {
  test('生成演示数据', () async {
    final out = Platform.environment['LITDESK_DEMO'] ?? p.join(Directory.systemTemp.path, 'litdesk_demo');
    if (Directory(out).existsSync()) Directory(out).deleteSync(recursive: true);
    await pdfrxInitialize(tmpPath: p.join(out, 'pdfrx'));
    final enl = makeLibrary(p.join(out, 'lib'));
    final home = p.join(out, 'home'), hubDir = p.join(out, 'LinkHub');
    Directory(home).createSync(recursive: true);
    File(p.join(home, 'settings.json')).writeAsStringSync(const JsonEncoder.withIndent('  ').convert({
      'library': {'enl_path': enl, 'pdf_mode': 'all'},
      'linkage': {'dir': hubDir, 'enabled': true, 'register_links': false},
      'ui': {'theme_mode': Platform.environment['LITDESK_DEMO_THEME'] ?? 'light'},
    }));
    final db = LitDb.open(p.join(home, 'litdesk2.db'));
    seedGlossary(db.db, loadSeedTables());
    await Syncer(db, LibrarySettings(enlPath: enl, pdfMode: 'all')).run();

    final imerg = uidByTitle(db, 'Evaluation of IMERG'), permafrost = uidByTitle(db, 'Permafrost degradation');
    final lsm = uidByTitle(db, 'Development of a land surface'), cnn = uidByTitle(db, 'Deep learning downscaling');
    final glacier = uidByTitle(db, 'Glacier runoff'), swat = uidByTitle(db, 'Comparison of satellite');
    final pi = papersByUids(db, [imerg]).single, pg = papersByUids(db, [glacier]).single;

    final hub = LinkHub(hubDir);
    hub.writeJson('researchnote/papers.json', {
      'format': 'researchnote-papers',
      'version': 1,
      'exported': '2026-12-10T21:30:00+08:00',
      'papers': [
        {
          'title': pi.title, 'doi': pi.doi, 'endnote_record': '${pi.enlId}',
          'discussions': [
            {'date': '2026-11-02', 'kind': '想法', 'text': 'IMERG 在高海拔低估明显，可能和地形遮挡有关', 'meeting': '组会', 'speaker': '导师'},
            {'date': '2026-12-01', 'kind': '待办', 'text': '补 ERA5-Land 对比', 'status': '进行中'},
          ],
        },
        {'title': pg.title, 'endnote_record': '${pg.enlId}', 'discussions': [{'date': '2026-10-01', 'kind': '问题', 'text': '冰川模型参数怎么率定'}]},
      ],
    });
    hub.writeJson('apps/researchnote.json', {'format': 'linkhub-app', 'version': 1, 'app': 'researchnote', 'app_version': '1.4.0', 'scheme': 'researchnote', 'accepts': ['note', 'comparison', 'question', 'action'], 'updated': '2026-12-10T21:30:00+08:00'});
    hub.writeJson('apps/hydrospeak.json', {'format': 'linkhub-app', 'version': 1, 'app': 'hydrospeak', 'app_version': '0.6.0', 'scheme': 'hydrospeak', 'accepts': ['sentence', 'vocab'], 'updated': '2026-12-10T21:30:00+08:00'});
    hub.writeJson('apps/reviewme.json', {'format': 'linkhub-app', 'version': 1, 'app': 'reviewme', 'app_version': '2.0.0', 'scheme': 'reviewme', 'accepts': ['review_note', 'signal', 'decision', 'task'], 'updated': '2026-12-10T21:30:00+08:00'});
    hub.writeJson('hydrospeak/words.json', {'format': 'hydrospeak-words', 'version': 1, 'updated': '2026-12-10T21:30:00+08:00', 'known': ['precipitation', 'runoff', 'basin'], 'learning': ['evapotranspiration', 'reanalysis']});
    final today = DateTime.now();
    String day(int d) => dateKey(today.add(Duration(days: d)));
    final monday = today.subtract(Duration(days: today.weekday - 1));
    hub.writeJson('reviewme/plan.json', {
      'format': 'reviewme-plan',
      'version': 1,
      'updated': isoLocal(today),
      'goals': [
        {'title': '完成开题报告', 'horizon': 'month', 'area': '科研', 'progress': 0.45, 'due': day(20), 'link': 'reviewme://goal?id=g1'},
        {'title': '投出第一篇论文', 'horizon': 'year', 'area': '科研', 'progress': 0.2, 'due': '', 'link': 'reviewme://goal?id=g2'},
        {'title': '英语口语能讲 10 分钟组会报告', 'horizon': 'quarter', 'area': '成长', 'progress': 0.6, 'due': '', 'link': 'reviewme://goal?id=g3'},
      ],
      'week': {
        'period': 'week',
        'start': dateKey(monday),
        'end': dateKey(monday.add(const Duration(days: 6))),
        'done': 3,
        'total': 6,
        'items': [
          {'title': '读完 IMERG 与 ERA5 评估那篇', 'goal': '完成开题报告', 'due': day(-1), 'done': true, 'today': false, 'link': ''},
          {'title': '整理降水产品对比表', 'goal': '完成开题报告', 'due': day(0), 'done': false, 'today': true, 'link': 'litdesk://compare?id=2'},
          {'title': '组会讲冻土退化与基流', 'goal': '完成开题报告', 'due': day(2), 'done': false, 'today': false, 'link': ''},
          {'title': '跑通 ERA5-Land 下载脚本', 'goal': '投出第一篇论文', 'due': day(1), 'done': true, 'today': false, 'link': ''},
          {'title': '口语练习三次', 'goal': '英语口语能讲 10 分钟组会报告', 'due': '', 'done': true, 'today': false, 'link': ''},
          {'title': '给师兄发数据需求', 'goal': '', 'due': day(3), 'done': false, 'today': false, 'link': ''},
        ],
      },
      'habits': [
        {'name': '每天读一篇文献', 'today': true, 'week_count': 4, 'week_target': 7, 'streak': 4},
        {'name': '英语听力 20 分钟', 'today': false, 'week_count': 3, 'week_target': 5, 'streak': 0},
      ],
    });

    final rn = hub.researchNote();
    final svc = CompareService(db, discussions: rn.discussionsOf);
    final dims = [for (final k in dimTemplates['实证/模拟研究']!) presetDim(k), presetDim('rn')];
    final c = svc.create('青藏高原降水与冻土', [imerg, permafrost, lsm, cnn, glacier, swat], dims);
    c.note = '几篇都在青藏高原做评估或模拟，时段集中在 2000 年以后。';
    saveComparison(db, c);
    svc.create('降水产品对比', [imerg, cnn, swat], [for (final k in dimTemplates['降水/遥感产品评估']!) presetDim(k)]);

    // 阅读计划
    final aerosol = uidByTitle(db, 'An unread paper');
    ensureDefaultList(db);
    final open = createPlanList(db, '开题要读');
    addToPlan(db, [glacier], status: '在读', priority: 1, due: day(2), note: '看冰川径流的分割方法，和我的流域对比');
    addToPlan(db, [aerosol], priority: 2, due: day(-2));
    addToPlan(db, [cnn, swat], priority: 3);
    addToPlan(db, [imerg, permafrost], listId: open, status: '在读');
    addToPlan(db, [lsm, glacier], listId: open, priority: 1, due: day(10), note: '开题报告第二章要用');
    syncPlanWithReadnum(db);
    final g = planItems(db).firstWhere((it) => it.uid == glacier);
    sendPlanTaskTo(hub, db, g, period: 'week', goal: '完成开题报告');

    // 生词表：对比“青藏高原降水与冻土”
    final dic = await OfflineDictionary.fromGzip(File('assets/wordlist/dict_en_zh.tsv.gz').readAsBytesSync());
    final glossary = parseGlossaryJson(File('assets/wordlist/glossary.json').readAsStringSync());
    final w = await buildWordList(db, WordResources(dic, glossary), WordListScope.compare(c.id!, c.name, c.uids), known: {'precipitation', 'runoff', 'basin'});
    saveWordList(db, w);
    final w2 = await buildWordList(db, WordResources(dic, glossary), WordListScope.paper(pi));
    saveWordList(db, w2);
    sendWordList(hub, db, w2);
    db.close();
    stdout.writeln('demo: $out');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
