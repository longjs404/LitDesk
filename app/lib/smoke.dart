import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'app_state.dart';
import 'core/compare/export.dart';
import 'core/compare/model.dart';
import 'core/linkage.dart';
import 'core/paths.dart';
import 'core/pdf_text.dart';
import 'version.dart';

/// 打包后的冒烟测试（CI 用）：LitDesk.exe --smoke-test=结果文件。
/// 在临时文件夹里检查数据库、术语表、密钥存储、PDF 文字提取（pdfium）、Excel 导出和联动目录，都正常就写 ok。
Future<void> runSmokeTest(String outPath) async {
  final lines = <String>['version=$appVersion'];
  final tmp = Directory.systemTemp.createTempSync('litdesk_smoke_');
  try {
    final state = await AppState.create(at: AppPaths(p.join(tmp.path, 'home')));
    lines.add('db=${state.db.select('select count(*) as n from vocab').first['n']} terms');
    await state.secrets.set('smoke.key', 'v1');
    lines.add('secret=${await state.secrets.get('smoke.key')}');
    await state.secrets.set('smoke.key', '');
    final pdf = File(p.join(tmp.path, 'smoke.pdf'))..writeAsBytesSync(minimalPdf('LitDesk smoke test'));
    final ext = await extractPdf(pdf.path);
    final pdfText = ext.chunks.map((c) => c.text).join(' ');
    lines.add('pdf=${pdfText.contains('smoke test')} (${ext.status}, ${ext.pages} 页, "${pdfText.length > 60 ? pdfText.substring(0, 60) : pdfText}"${ext.error.isEmpty ? '' : ', ${ext.error}'})');
    final c = Comparison(name: 'smoke', uids: const [], dims: [presetDim('question')]);
    lines.add('xlsx=${comparisonXlsx(c, const []).length > 1000}');
    state.db.setMeta('smoke', {'at': DateTime.now().toIso8601String()});
    lines.add('meta=${state.db.getMeta('smoke').containsKey('at')}');
    final hub = LinkHub(p.join(tmp.path, 'LinkHub'))..register(appVersion);
    lines.add('linkhub=${hub.apps().containsKey('litdesk')}');
    lines.add('data=${state.paths.home}');
    state.db.close();
    lines.add('ok');
  } catch (e, st) {
    lines.add('error=$e\n$st');
  }
  File(outPath).writeAsStringSync(lines.join('\n'));
  try {
    tmp.deleteSync(recursive: true);
  } catch (_) {}
  exit(0);
}

/// 一页几行英文的最小 PDF（交叉引用表的偏移按实际字节算）。正文少于 200 字时会被当成扫描件，所以写几行。
List<int> minimalPdf(String text) {
  String esc(String t) => t.replaceAll(r'\', r'\\').replaceAll('(', r'\(').replaceAll(')', r'\)');
  final lines = [
    '$text.',
    'Satellite and reanalysis precipitation products are widely used over the Tibetan Plateau.',
    'Their accuracy remains uncertain at high elevation, where rain gauges are sparse.',
    'This page only checks that the bundled PDF engine can read a text layer.',
  ];
  final stream = 'BT /F1 11 Tf 14 TL 50 740 Td ${[for (final l in lines) '(${esc(l)}) Tj T*'].join(' ')} ET';
  final objs = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>',
    '<< /Length ${stream.length} >>\nstream\n$stream\nendstream',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>',
  ];
  final b = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (var i = 0; i < objs.length; i++) {
    offsets.add(latin1.encode(b.toString()).length);
    b.write('${i + 1} 0 obj\n${objs[i]}\nendobj\n');
  }
  final xref = latin1.encode(b.toString()).length;
  b.write('xref\n0 ${objs.length + 1}\n0000000000 65535 f \n');
  for (final o in offsets) {
    b.write('${o.toString().padLeft(10, '0')} 00000 n \n');
  }
  b.write('trailer\n<< /Size ${objs.length + 1} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n');
  return latin1.encode(b.toString());
}
