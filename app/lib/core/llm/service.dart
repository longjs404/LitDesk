import 'dart:convert';
import 'dart:io';

import 'package:longjs_linkhub/local_model.dart' as suite;
import 'package:http/http.dart' as http;

import '../secrets.dart';
import '../settings.dart';
import '../util.dart';
import 'client.dart';
import 'providers.dart';

/// 本地模型兜底：联网的服务商都用不了时才用（界面层提供，测试里可以换成假的）。
abstract class LocalRunner {
  /// 模型已经下载好、而且没有在设置里关掉
  bool get ready;

  String get label;

  String get modelName;

  Future<String> chat(String system, String user, {required bool json, required int maxTokens, required double temperature});
}

/// 大模型调用：按设置里的顺序试启用的服务商，前一家失败自动换下一家；都不行时用本地模型兜底。
/// API Key 存在系统的安全存储里。
class LlmService {
  LlmService(this.settings, this.secrets, {this.client, this.local});

  final Settings settings;
  final Secrets secrets;
  final http.Client? client;
  LocalRunner? local;

  static String _keyName(String id) => 'llm.$id';

  Future<String> apiKey(String id) => secrets.get(_keyName(id));
  Future<void> setApiKey(String id, String key) => secrets.set(_keyName(id), key.trim());

  bool get configured => settings.enabledProviders.isNotEmpty || (local?.ready ?? false) || suite.localEnabled;

  bool get onlyLocal => settings.enabledProviders.isEmpty && ((local?.ready ?? false) || suite.localEnabled);

  Future<LlmClient> clientFor(ProviderConfig c) async => LlmClient(
    spec: c.spec,
    label: c.effectiveLabel,
    baseUrl: c.effectiveBase,
    apiKey: await apiKey(c.id),
    model: c.effectiveModel,
    client: client,
  );

  Future<LlmReply> run(String system, String user, {bool? json}) async {
    final errors = <String>[];
    for (final c in settings.enabledProviders) {
      if (providerById(c.id) == null) continue;
      if (c.spec.needsKey && (await apiKey(c.id)).isEmpty) {
        errors.add('${c.effectiveLabel}：还没有填 API Key');
        continue;
      }
      try {
        final cl = await clientFor(c);
        final text = await cl.chat(system, user, temperature: settings.temperature, maxTokens: settings.maxTokens, json: json ?? settings.jsonMode);
        return LlmReply(text, c.effectiveLabel, c.effectiveModel);
      } on LlmException catch (e) {
        errors.add(e.message);
      } on SocketException catch (e) {
        errors.add('${c.effectiveLabel}：连不上（${e.message}）');
      } catch (e) {
        errors.add('${c.effectiveLabel}：$e');
      }
    }
    final lm = local;
    if (lm != null && lm.ready) {
      try {
        final text = await lm.chat(system, user, json: json ?? settings.jsonMode, maxTokens: settings.maxTokens, temperature: settings.temperature);
        return LlmReply(text, lm.label, lm.modelName);
      } catch (e) {
        errors.add('${lm.label}：$e');
      }
    }
    if (suite.localEnabled) {
      final localClient = LlmClient(
        spec: providerById('ollama')!, label: suite.localLabel,
        baseUrl: suite.localBase, apiKey: '', model: suite.localModel, client: client ?? suite.localClient(),
      );
      final text = await localClient.chat(system, user, temperature: settings.temperature,
          maxTokens: settings.maxTokens, json: json ?? settings.jsonMode);
      return LlmReply(text, suite.localLabel, suite.localModel);
    }
    throw LlmException(errors.isEmpty ? '还没有启用大模型服务商，请到设置里填写，或下载本地模型' : errors.join('\n'));
  }

  /// 测试一家服务商：发一句很短的话，返回模型的回答。
  Future<String> test(ProviderConfig c) async {
    final cl = await clientFor(c);
    return cl.chat('You are a connectivity test. Reply with the single word OK.', 'ping', maxTokens: 32, json: false);
  }

  Future<List<String>> listModels(ProviderConfig c) async => (await clientFor(c)).listModels();

  /// 粘贴 ResearchNote 连接码（RN1. 开头）导入大模型设置，返回导入的服务商数量。
  Future<int> importConnectionCode(String code) async {
    final llm = asMap(parseResearchNoteCode(code)['llm']);
    if (llm.isEmpty) throw const FormatException('这个连接码里没有大模型设置');
    var n = 0;
    for (final e in asMap(llm['providers']).entries) {
      if (providerById(e.key) == null) continue;
      final v = asMap(e.value);
      settings.saveProvider(ProviderConfig(
        id: e.key,
        enabled: v['enabled'] == true,
        baseUrl: asStr(v['base_url']),
        model: asStr(v['model']),
        label: asStr(v['label']),
      ));
      if (asStr(v['key']).isNotEmpty) await setApiKey(e.key, asStr(v['key']));
      n++;
    }
    final order = [for (final e in asList(llm['order'])) asStr(e)];
    if (order.isNotEmpty) {
      final known = [for (final id in order) if (providerById(id) != null) id];
      final rest = [for (final p in llmProviders) if (!known.contains(p.id)) p.id];
      settings.setIn('llm', 'order', [...known, ...rest]);
    }
    settings.save();
    return n;
  }
}

/// 解开 ResearchNote 连接码，返回其中应用附加设置（JSON 里的 a 键，例如 {'llm': …}）。
Map<String, dynamic> parseResearchNoteCode(String text) {
  final code = text.replaceAll(RegExp(r'\s'), '');
  if (!code.startsWith('RN1.')) throw const FormatException('这不是 ResearchNote 连接码（应以 RN1. 开头）');
  var body = code.substring(4);
  body += '=' * ((4 - body.length % 4) % 4);
  try {
    final m = jsonDecode(utf8.decode(ZLibCodec().decode(base64Url.decode(body))));
    return asMap(asMap(m)['a']);
  } catch (_) {
    throw const FormatException('连接码不完整，请重新复制');
  }
}
