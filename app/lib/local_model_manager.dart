import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'core/llm/local_model.dart';
import 'core/llm/service.dart';
import 'core/settings.dart';
import 'core/util.dart';

/// 本地模型的下载、加载和兜底调用。设置在 settings.json 的 local_model 里。
class LocalModelManager extends ChangeNotifier implements LocalRunner {
  LocalModelManager(this.settings, this.modelsDir);

  final Settings settings;
  final String modelsDir;
  LocalLlm? _llm;
  ModelDownloader? _dl;
  DownloadProgress? progress;
  String error = '';
  bool? _installed;
  DateTime _lastNotify = DateTime(2000);

  Map<String, dynamic> get cfg => settings.localModel;

  bool get enabled => cfg['enabled'] != false;

  bool get autoInstall => cfg['auto_install'] == true;

  bool get useGpu => cfg['gpu'] != false;

  String get mirror => asStr(cfg['mirror']);

  LocalModelSpec get spec => localModelById(asStr(cfg['model']));

  String get path => p.join(modelsDir, spec.fileName);

  bool get downloading => _dl != null;

  bool get installed => _installed ??= File(path).existsSync() && looksLikeGguf(File(path));

  /// 已经下载了一部分（暂停或中断过），再点下载会接着下
  int get partialBytes {
    final f = File('$path.part');
    return f.existsSync() ? f.lengthSync() : 0;
  }

  String get device => _llm?.device ?? '';

  @override
  bool get ready => enabled && installed && !downloading;

  @override
  String get label => '本地模型（${spec.name}）';

  @override
  String get modelName => spec.name;

  LocalLlm get _engine => _llm ??= LocalLlm(path, spec, useGpu: useGpu);

  @override
  Future<String> chat(String system, String user, {required bool json, required int maxTokens, required double temperature}) =>
      _engine.chat(system, user, json: json, maxTokens: maxTokens, temperature: temperature);

  void _set(String key, Object? value) {
    settings.setIn('local_model', key, value);
    notifyListeners();
  }

  void setEnabled(bool v) => _set('enabled', v);

  void setAutoInstall(bool v) => _set('auto_install', v);

  void setMirror(String v) => _set('mirror', v.trim());

  Future<void> setGpu(bool v) async {
    await _release();
    _set('gpu', v);
  }

  Future<void> switchModel(String id) async {
    if (id == spec.id) return;
    cancel();
    await _release();
    _installed = null;
    _set('model', id);
  }

  Future<void> _release() async {
    final l = _llm;
    _llm = null;
    if (l != null) await l.unload();
  }

  /// 第一次启动时自动在后台下载（设置里可关）。
  void maybeAutoInstall() {
    if (enabled && autoInstall && !installed && !downloading) unawaited(download());
  }

  Future<bool> download() async {
    if (downloading) return false;
    final dl = ModelDownloader(mirrors: mirrorList(mirror));
    _dl = dl;
    error = '';
    progress = DownloadProgress(partialBytes, spec.sizeMb * 1048576, 0);
    notifyListeners();
    try {
      await dl.download(spec, path, (pr) {
        progress = pr;
        final now = DateTime.now();
        if (now.difference(_lastNotify).inMilliseconds > 500) {
          _lastNotify = now;
          notifyListeners();
        }
      });
      _installed = null;
      return installed;
    } on DownloadCancelled {
      return false;
    } catch (e) {
      error = '$e';
      return false;
    } finally {
      _dl = null;
      progress = null;
      notifyListeners();
    }
  }

  void cancel() => _dl?.cancel();

  Future<void> delete() async {
    cancel();
    await _release();
    for (final f in [File(path), File('$path.part'), File('$path.part.src')]) {
      if (f.existsSync()) f.deleteSync();
    }
    _installed = null;
    notifyListeners();
  }

  /// 试一句：返回 (回答, 用的设备, 用时)。
  Future<(String, String, Duration)> test() async {
    final sw = Stopwatch()..start();
    final out = await chat('你是一个简洁的助手。', '用一句中文介绍青藏高原的冻土。', json: false, maxTokens: 80, temperature: 0.7);
    notifyListeners();
    return (out, device, sw.elapsed);
  }

  @override
  void dispose() {
    cancel();
    unawaited(_release());
    super.dispose();
  }
}
