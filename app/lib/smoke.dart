import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'app_state.dart';
import 'core/authors.dart';
import 'core/compare/export.dart';
import 'core/compare/model.dart';
import 'core/linkage.dart';
import 'core/llm/local_model.dart';
import 'core/paths.dart';
import 'core/pdf_text.dart';
import 'core/plan.dart';
import 'core/wordlist/select.dart';
import 'version.dart';

/// 打包后的冒烟测试（CI 用）：LitDesk.exe --smoke-test=结果文件。
/// 在临时文件夹里检查数据库、术语表、密钥存储、PDF 文字提取（pdfium）、Excel 导出、联动目录、
/// 生词表词典、阅读计划和作者统计，都正常就写 ok。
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
    final edges = await pdfEdgeText(pdf.path);
    lines.add('pdf_edges=${edges.$1.contains('smoke test')}');
    final hub = LinkHub(p.join(tmp.path, 'LinkHub'))..register(appVersion);
    lines.add('linkhub=${hub.apps().containsKey('litdesk')}');
    // 生词表：词典和术语表从安装包资源里读
    final res = await state.wordResources();
    final sel = res.selector(state.db);
    final words = sel.select([
      Para('Evapotranspiration over the Tibetan Plateau was estimated with eddy covariance towers, which attenuate the bias of reanalysis.', page: 1),
    ]);
    final eva = res.dic.lookup('evapotranspiration');
    lines.add('words=${res.dic.length} entries, ${res.glossary.length} terms, picked ${words.map((w) => w.text).join('|')}');
    lines.add('dict=${eva != null && eva.zh.isNotEmpty}');
    if (words.isEmpty || eva == null) throw StateError('生词表挑不出词');
    lines.add('plan=${planLists(state.db).single.name}');
    lines.add('authors=${parseName('Zhang, San-Feng').display}|${authorSummary(state.db).authors.length}');
    lines.add('local_model=${state.local.spec.id} installed=${state.local.installed}');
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

/// 本地模型实测（CI 用）：LitDesk.exe --model-test=结果文件 [--model=qwen3.5-2b-q4km] [--model-dir=目录] [--mirror=https://huggingface.co]。
/// 用和软件里一样的下载器和推理代码：下载模型（已经有就跳过），让它按 JSON 格式概括一句英文，报告设备、用时和输出。
Future<void> runModelTest(String outPath, List<String> args) async {
  String arg(String name, String def) {
    final a = args.where((x) => x.startsWith('--$name=')).firstOrNull;
    return a == null ? def : a.substring(name.length + 3);
  }

  final lines = <String>['version=$appVersion'];
  void flush() => File(outPath).writeAsStringSync(lines.join('\n'));
  // 进行到哪一步写在旁边的 .stage 文件里（打包后的程序没有控制台；万一进程崩溃，CI 能看到停在哪）
  void stage(String s) {
    try {
      File('$outPath.stage').writeAsStringSync('${DateTime.now().toIso8601String()} $s');
    } catch (_) {}
  }

  final spec = localModelById(arg('model', 'qwen3.5-2b-q4km'));
  final dir = arg('model-dir', p.join(Directory.systemTemp.path, 'litdesk_models'));
  final dest = p.join(dir, spec.fileName);
  lines.add('model=${spec.id}');
  final sw = Stopwatch()..start();
  try {
    var lastPct = -1;
    await ModelDownloader(mirrors: mirrorList(arg('mirror', ''))).download(spec, dest, (x) {
      final pct = x.fraction == null ? -1 : (x.fraction! * 100).floor();
      if (pct ~/ 5 != lastPct ~/ 5) {
        lastPct = pct;
        stage('下载 ${x.text}');
      }
    });
    lines.add('download=ok ${(File(dest).lengthSync() / 1048576).round()} MB ${sw.elapsed.inSeconds}s');
  } catch (e) {
    lines.add('download=failed $e');
    flush();
    exit(0);
  }
  final llm = LocalLlm(dest, spec, useGpu: arg('gpu', 'true') != 'false');
  try {
    stage('加载模型并生成（JSON）');
    sw.reset();
    final out = await llm.chat(
      '你是水文气象领域的科研助手。只输出 JSON。',
      '用一句中文概括下面这句话，输出 {"summary": "…", "keywords": ["…"]}。\n'
          'Glacier melt contributes about 30% of summer runoff in the upper Indus basin, and its share is projected to decline after mid-century.',
      json: true,
      maxTokens: 256,
      temperature: 0.2,
    );
    lines.add('device=${llm.device}');
    lines.add('seconds=${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)}');
    lines.add('output=${out.replaceAll('\n', ' ')}');
    final m = jsonDecode(out);
    final ok = m is Map && '${m['summary'] ?? ''}'.trim().isNotEmpty;
    lines.add('json=$ok');
    stage('生成（普通文本）');
    sw.reset();
    final plain = await llm.chat('You are a helpful assistant.', 'Translate into Chinese: evapotranspiration', json: false, maxTokens: 64, temperature: 0.2);
    lines.add('plain=${plain.replaceAll('\n', ' ')} (${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)}s)');
    if (ok && plain.trim().isNotEmpty) lines.add('ok');
  } catch (e, st) {
    lines.add('error=$e\n$st');
  } finally {
    await llm.unload();
  }
  flush();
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
