// 生成演示和截图用的数据（合成文献库、联动目录、两个对比）。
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
import 'package:litdesk/core/sync.dart';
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
    hub.writeJson('apps/researchnote.json', {'format': 'linkhub-app', 'version': 1, 'app': 'researchnote', 'app_version': '1.3.0', 'scheme': 'researchnote', 'accepts': ['note', 'comparison'], 'updated': '2026-12-10T21:30:00+08:00'});
    hub.writeJson('apps/hydrospeak.json', {'format': 'linkhub-app', 'version': 1, 'app': 'hydrospeak', 'app_version': '0.5.0', 'scheme': 'hydrospeak', 'accepts': ['sentence'], 'updated': '2026-12-10T21:30:00+08:00'});
    hub.writeJson('apps/reviewme.json', {'format': 'linkhub-app', 'version': 1, 'app': 'reviewme', 'app_version': '2.0.0', 'scheme': 'reviewme', 'accepts': ['review_note', 'signal', 'decision'], 'updated': '2026-12-10T21:30:00+08:00'});

    final rn = hub.researchNote();
    final svc = CompareService(db, discussions: rn.discussionsOf);
    final dims = [for (final k in dimTemplates['实证/模拟研究']!) presetDim(k), presetDim('rn')];
    final c = svc.create('青藏高原降水与冻土', [imerg, permafrost, lsm, cnn, glacier, swat], dims);
    c.note = '几篇都在青藏高原做评估或模拟，时段集中在 2000 年以后。';
    saveComparison(db, c);
    svc.create('降水产品对比', [imerg, cnn, swat], [for (final k in dimTemplates['降水/遥感产品评估']!) presetDim(k)]);
    db.close();
    stdout.writeln('demo: $out');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
