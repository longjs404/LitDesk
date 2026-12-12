import 'dart:async';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:path/path.dart' as p;

/// 本地大模型：联网的大模型都用不了（没填、没网、额度用完）时，用本机的 Qwen3.5 兜底。
///
/// 模型文件是 GGUF，第一次启动时在后台下载到数据目录的 models 文件夹（先试 hf-mirror.com，再试 huggingface.co，
/// 断点续传）。推理用 llama.cpp（llamadart），在后台 isolate 里跑，有显卡时自动用显卡（Vulkan），不行就用 CPU。

class LocalModelSpec {
  const LocalModelSpec({
    required this.id,
    required this.name,
    required this.sizeMb,
    required this.sources,
    required this.note,
    this.contextSize = 16384,
  });

  final String id, name, note;
  final int sizeMb;

  /// (Hugging Face 仓库, 文件名)：按顺序试，前一个下不到就换下一个。
  final List<(String, String)> sources;
  final int contextSize;

  String get fileName => '$id.gguf';
}

const localModels = [
  LocalModelSpec(
    id: 'qwen3.5-4b-q4km',
    name: 'Qwen3.5-4B',
    sizeMb: 2800,
    sources: [('unsloth/Qwen3.5-4B-GGUF', 'Qwen3.5-4B-Q4_K_M.gguf'), ('bartowski/Qwen_Qwen3.5-4B-GGUF', 'Qwen_Qwen3.5-4B-Q4_K_M.gguf')],
    note: '默认。中英文都好，能读较长的文献片段。约 2.8 GB，运行时占 4 GB 左右内存。',
  ),
  LocalModelSpec(
    id: 'qwen3.5-2b-q4km',
    name: 'Qwen3.5-2B',
    sizeMb: 1300,
    sources: [('unsloth/Qwen3.5-2B-GGUF', 'Qwen3.5-2B-Q4_K_M.gguf'), ('lmstudio-community/Qwen3.5-2B-GGUF', 'Qwen3.5-2B-Q4_K_M.gguf')],
    note: '轻量。电脑内存小于 8 GB 时选它，归纳质量比 4B 差一些。约 1.3 GB。',
  ),
];

LocalModelSpec localModelById(String id) => localModels.firstWhere((m) => m.id == id, orElse: () => localModels.first);

List<String> mirrorList(String preferred) {
  final out = <String>[];
  for (final m in [preferred, 'https://hf-mirror.com', 'https://huggingface.co']) {
    final t = m.trim().replaceAll(RegExp(r'/+$'), '');
    if (t.isNotEmpty && !out.contains(t)) out.add(t);
  }
  return out;
}

class DownloadProgress {
  const DownloadProgress(this.done, this.total, this.speed, {this.source = ''});

  final int done, total;

  /// 字节/秒
  final double speed;
  final String source;

  double? get fraction => total > 0 ? (done / total).clamp(0, 1).toDouble() : null;

  String get text {
    String mb(num b) => (b / 1048576).toStringAsFixed(b > 100 * 1048576 ? 0 : 1);
    final sp = speed > 0 ? '，${mb(speed)} MB/s' : '';
    return total > 0 ? '${mb(done)} / ${mb(total)} MB（${((fraction ?? 0) * 100).toStringAsFixed(0)}%$sp）' : '${mb(done)} MB$sp';
  }
}

class DownloadCancelled implements Exception {
  @override
  String toString() => '已暂停下载';
}

/// GGUF 文件开头四个字节是 “GGUF”。
bool looksLikeGguf(File f) {
  try {
    final r = f.openSync();
    try {
      final b = r.readSync(4);
      return b.length == 4 && String.fromCharCodes(b) == 'GGUF';
    } finally {
      r.closeSync();
    }
  } catch (_) {
    return false;
  }
}

/// 下载模型文件：断点续传（.part），镜像失败、文件名不对时自动换下一个地址。
class ModelDownloader {
  ModelDownloader({List<String>? mirrors, this.userAgent = 'LitDesk/2'}) : mirrors = mirrors ?? mirrorList('');

  final List<String> mirrors;
  final String userAgent;
  bool _cancelled = false;
  HttpClient? _client;

  void cancel() {
    _cancelled = true;
    _client?.close(force: true);
  }

  Future<void> download(LocalModelSpec m, String dest, void Function(DownloadProgress) onProgress) async {
    _cancelled = false;
    await Directory(p.dirname(dest)).create(recursive: true);
    final out = File(dest);
    if (await out.exists() && looksLikeGguf(out)) return;
    // 上次下了一半的地址排在最前面，接着下
    final srcNote = File('$dest.part.src');
    final lastPath = await srcNote.exists() && await File('$dest.part').exists() ? await srcNote.readAsString() : '';
    final urls = <(String, String, Uri)>[
      for (final (repo, file) in m.sources)
        for (final base in mirrors) (base, repo, Uri.parse('$base/$repo/resolve/main/$file')),
    ];
    if (lastPath.isNotEmpty) {
      final again = [for (final u in urls) if (u.$3.path == lastPath) u];
      urls
        ..removeWhere((u) => u.$3.path == lastPath)
        ..insertAll(0, again);
    }
    final errors = <String>[];
    for (final (base, repo, url) in urls) {
      if (_cancelled) throw DownloadCancelled();
      try {
        await _fetch(url, out, (got, total, speed) => onProgress(DownloadProgress(got, total, speed, source: '${Uri.parse(base).host} · $repo')));
        if (!looksLikeGguf(out)) {
          await out.delete();
          throw const FormatException('下载到的不是 GGUF 模型文件');
        }
        return;
      } on DownloadCancelled {
        rethrow;
      } catch (e) {
        errors.add('${url.host}/$repo：$e');
      }
    }
    throw Exception('模型下载失败：\n${errors.join('\n')}');
  }

  Future<void> _fetch(Uri url, File dest, void Function(int got, int total, double speed) progress) async {
    final part = File('${dest.path}.part');
    final srcNote = File('${dest.path}.part.src');
    // .part 是同一个文件（同一路径，镜像不同也算）下了一半的才续传；别的文件的 .part 等这个地址确实能下时再覆盖
    final same = await part.exists() && await srcNote.exists() && await srcNote.readAsString() == url.path;
    var have = same ? await part.length() : 0;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20)
      ..findProxy = HttpClient.findProxyFromEnvironment
      ..userAgent = userAgent;
    _client = client;
    try {
      final req = await client.getUrl(url);
      if (have > 0) req.headers.set(HttpHeaders.rangeHeader, 'bytes=$have-');
      final resp = await req.close();
      if (resp.statusCode == 416 && have > 0) {
        await part.rename(dest.path);
        return;
      }
      if (resp.statusCode != 200 && resp.statusCode != 206) {
        await resp.drain<void>();
        throw HttpException('HTTP ${resp.statusCode}', uri: url);
      }
      if (resp.statusCode == 200) have = 0; // 服务器不支持续传：从头下载
      await srcNote.writeAsString(url.path);
      final total = resp.contentLength >= 0 ? have + resp.contentLength : -1;
      final sink = part.openWrite(mode: have > 0 ? FileMode.append : FileMode.write);
      var got = have;
      final sw = Stopwatch()..start();
      var swBytes = got;
      var speed = 0.0;
      var last = DateTime.now();
      try {
        await for (final chunk in resp.timeout(const Duration(seconds: 60))) {
          if (_cancelled) throw DownloadCancelled();
          sink.add(chunk);
          got += chunk.length;
          if (sw.elapsedMilliseconds > 1500) {
            speed = (got - swBytes) / (sw.elapsedMilliseconds / 1000);
            swBytes = got;
            sw.reset();
          }
          final now = DateTime.now();
          if (now.difference(last).inMilliseconds > 300) {
            last = now;
            progress(got, total, speed);
          }
        }
      } finally {
        await sink.flush();
        await sink.close();
      }
      if (total > 0 && got < total) throw HttpException('下载不完整（$got / $total）', uri: url);
      progress(got, total, 0);
      if (await dest.exists()) await dest.delete();
      await part.rename(dest.path);
      if (await srcNote.exists()) await srcNote.delete();
    } finally {
      client.close(force: true);
      _client = null;
    }
  }
}

/// 长提示词放不进上下文时截短：保留开头（任务说明和前面的文献）和结尾（输出要求），中间标明省略。
String fitPrompt(String text, int maxChars) {
  if (text.length <= maxChars) return text;
  const note = '\n\n……（内容过长，本地模型只读了前面和最后一部分）……\n\n';
  final tail = (maxChars * 0.15).floor().clamp(200, 3000);
  final head = maxChars - tail - note.length;
  if (head <= 0) return text.substring(0, maxChars);
  return text.substring(0, head) + note + text.substring(text.length - tail);
}

/// 用 llama.cpp 跑本地 GGUF 模型。同一时间只跑一个请求；闲置 10 分钟自动释放内存。
class LocalLlm {
  LocalLlm(this.path, this.spec, {this.useGpu = true});

  final String path;
  final LocalModelSpec spec;
  final bool useGpu;
  LlamaEngine? _engine;
  String device = '';
  Future<void>? _loading;
  Future<void> _queue = Future.value();
  Timer? _idle;

  bool get installed => File(path).existsSync();

  bool get loaded => _engine != null;

  String get label => '本地模型（${spec.name}）';

  Future<void> _ensureLoaded() async {
    if (_engine != null) return;
    _loading ??= _load().whenComplete(() => _loading = null);
    await _loading;
  }

  Future<void> _load() async {
    if (!installed) throw StateError('本地模型还没有下载');
    if (useGpu) {
      // 先试显卡；驱动或运行库有问题时（加载或第一次推理报错）退回 CPU
      try {
        await _open(ComputeDevice.auto);
        await _generate('Reply with OK.', '', maxTokens: 8, temperature: 0);
        device = await _describe();
        return;
      } catch (_) {
        await unload();
      }
    }
    await _open(ComputeDevice.cpu);
    device = 'CPU';
  }

  Future<void> _open(ComputeDevice dev) async {
    _engine = await LlamaEngine.load(
      LlamaModel(ModelSource.path(path)),
      params: ModelParams(contextSize: spec.contextSize, device: dev),
    );
  }

  Future<String> _describe() async {
    final e = _engine;
    if (e == null) return '';
    try {
      final layers = await e.getResolvedGpuLayers();
      final name = await e.getBackendName();
      if (layers != null && layers > 0) return '显卡（$name，$layers 层）';
      return 'CPU';
    } catch (_) {
      return '自动';
    }
  }

  /// 一问一答。json 为 true 时用语法约束保证输出是一个 JSON 对象。
  Future<String> chat(String system, String user, {bool json = false, int maxTokens = 2048, double temperature = 0.7}) {
    final done = Completer<String>();
    _queue = _queue.then((_) async {
      try {
        _idle?.cancel();
        await _ensureLoaded();
        done.complete(await _generate(user, system, maxTokens: maxTokens, temperature: temperature, json: json));
      } catch (e, st) {
        done.completeError(e, st);
      } finally {
        _idle = Timer(const Duration(minutes: 10), () => unload());
      }
    });
    return done.future;
  }

  Future<String> _generate(String user, String system, {required int maxTokens, required double temperature, bool json = false}) async {
    final engine = _engine;
    if (engine == null) throw StateError('本地模型没有加载');
    final ctx = spec.contextSize;
    final outTokens = maxTokens.clamp(16, ctx ~/ 3);
    // 汉字大约 1 个 token，英文大约 4 个字符 1 个 token；先按字数粗截，再按实际 token 数细调
    var prompt = fitPrompt(user, (ctx - outTokens - 512) * 2);
    for (var k = 0; k < 4; k++) {
      final n = await engine.getTokenCount('$system\n$prompt');
      if (n + outTokens + 64 <= ctx) break;
      prompt = fitPrompt(prompt, (prompt.length * (ctx - outTokens - 64) / n * 0.92).floor());
    }
    final buf = StringBuffer();
    await for (final chunk in engine.create(
      [
        if (system.isNotEmpty) LlamaChatMessage.fromText(role: LlamaChatRole.system, text: system),
        LlamaChatMessage.fromText(role: LlamaChatRole.user, text: prompt),
      ],
      // Qwen3.5 非思考模式的推荐采样参数
      params: GenerationParams(maxTokens: outTokens, temp: temperature, topK: 20, topP: 0.8, presencePenalty: json ? 0 : 1.5),
      enableThinking: false,
      responseFormat: json ? const {'type': 'json_object'} : null,
    )) {
      buf.write(chunk.text);
    }
    return buf.toString().replaceAll(RegExp(r'<think>[\s\S]*?</think>'), '').trim();
  }

  Future<void> unload() async {
    _idle?.cancel();
    final e = _engine;
    _engine = null;
    if (e != null) await e.dispose();
  }
}
