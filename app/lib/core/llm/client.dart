import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../util.dart';
import 'providers.dart';

class LlmException implements Exception {
  LlmException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一家服务商在本机的设置（与 ResearchNote 的字段相同）。
class ProviderConfig {
  ProviderConfig({required this.id, this.enabled = false, this.baseUrl = '', this.model = '', this.label = ''});

  factory ProviderConfig.fromJson(String id, Map<String, dynamic> m) => ProviderConfig(
    id: id,
    enabled: m['enabled'] == true,
    baseUrl: asStr(m['base_url']),
    model: asStr(m['model']),
    label: asStr(m['label']),
  );

  final String id;
  bool enabled;
  String baseUrl;
  String model;
  String label;

  ProviderSpec get spec => providerById(id)!;

  String get effectiveBase => baseUrl.trim().isNotEmpty ? baseUrl.trim() : spec.baseUrl;
  String get effectiveModel => model.trim().isNotEmpty ? model.trim() : spec.model;
  String get effectiveLabel => label.trim().isNotEmpty ? label.trim() : spec.label;

  Map<String, dynamic> toJson() => {'enabled': enabled, 'base_url': baseUrl, 'model': model, 'label': label};
}

class LlmReply {
  LlmReply(this.text, this.provider, this.model);

  final String text;
  final String provider;
  final String model;
}

/// 一家服务商的一个客户端。
class LlmClient {
  LlmClient({
    required this.spec,
    required this.label,
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    http.Client? client,
    this.timeout = const Duration(seconds: 180),
  }) : _http = client ?? http.Client();

  final ProviderSpec spec;
  final String label, baseUrl, apiKey, model;
  final Duration timeout;
  final http.Client _http;

  String get _base => baseUrl.trim().replaceAll(RegExp(r'/+$'), '');

  Map<String, String> get _headers => spec.protocol == LlmProtocol.anthropic
      ? {'x-api-key': apiKey, 'anthropic-version': '2023-06-01', 'Content-Type': 'application/json'}
      : {if (apiKey.isNotEmpty) 'Authorization': 'Bearer $apiKey', 'Content-Type': 'application/json'};

  Future<http.Response> _send(Future<http.Response> Function() fn) async {
    try {
      return await fn().timeout(timeout);
    } on TimeoutException {
      throw LlmException('$label 响应超时');
    } on SocketException catch (e) {
      throw LlmException('$label 连不上：${e.message}');
    } on HandshakeException catch (e) {
      throw LlmException('$label 连不上：${e.message}');
    } on http.ClientException catch (e) {
      throw LlmException('$label 连不上：${e.message}');
    }
  }

  static String _errorDetail(String body) {
    try {
      final m = asMap(jsonDecode(body));
      final err = m['error'];
      if (err is Map) return asStr(err['message']);
      return asStr(m['message'] ?? m['detail'] ?? err);
    } catch (_) {
      return body.length > 200 ? body.substring(0, 200) : body;
    }
  }

  static String _stripThinking(String s) => s.replaceAll(RegExp(r'<think>[\s\S]*?</think>'), '').trim();

  /// 发一次对话。JSON 模式下遇到空回答（DeepSeek 偶发、推理模型用完额度）自动重试：先去掉 JSON 模式，再把上限翻倍。
  Future<String> chat(String system, String user, {double temperature = 0.2, int maxTokens = 4096, bool json = true}) async {
    if (model.trim().isEmpty) throw LlmException('$label 还没有选模型');
    if (spec.protocol == LlmProtocol.anthropic) return _anthropic(system, user, temperature, maxTokens);
    Future<String?> once({required bool withJson, required int tokens, bool plain = false}) async {
      final temp = temperature > spec.maxTemperature ? spec.maxTemperature : temperature;
      final body = {
        'model': model.trim(),
        'messages': [
          {'role': 'system', 'content': system},
          {'role': 'user', 'content': user},
        ],
        if (!plain && spec.sendTemperature) 'temperature': temp,
        if (!plain) spec.tokenParam: tokens,
        'stream': false,
        if (!plain) ...spec.extra,
        if (withJson) 'response_format': {'type': 'json_object'},
      };
      final r = await _send(() => _http.post(Uri.parse('$_base/chat/completions'), headers: _headers, body: jsonEncode(body)));
      final text = utf8.decode(r.bodyBytes, allowMalformed: true);
      if (r.statusCode == 400 && !plain) return null;
      if (r.statusCode != 200) {
        final d = _errorDetail(text);
        throw LlmException('$label 返回 ${r.statusCode}${d.isEmpty ? '' : '：$d'}');
      }
      final choices = asList(asMap(jsonDecode(text))['choices']);
      if (choices.isEmpty) return '';
      return _stripThinking(asStr(asMap(asMap(choices.first)['message'])['content']).trim());
    }

    var out = await once(withJson: json, tokens: maxTokens) ?? await once(withJson: false, tokens: maxTokens, plain: true) ?? ''; // 不支持 JSON 模式或额外参数：去掉再试
    if (out.isEmpty && json) out = await once(withJson: false, tokens: maxTokens) ?? '';
    if (out.isEmpty) out = await once(withJson: false, tokens: maxTokens * 2) ?? '';
    if (out.isEmpty) throw LlmException('$label 返回了空内容（推理模型可能用完了输出额度，可以在设置里调大最大输出长度）');
    return out;
  }

  Future<String> _anthropic(String system, String user, double temperature, int maxTokens) async {
    final r = await _send(
      () => _http.post(
        Uri.parse('$_base/v1/messages'),
        headers: _headers,
        body: jsonEncode({
          'model': model.trim(),
          'max_tokens': maxTokens,
          'system': system,
          'messages': [
            {'role': 'user', 'content': user},
          ],
          'temperature': temperature > 1 ? 1.0 : temperature,
        }),
      ),
    );
    final text = utf8.decode(r.bodyBytes, allowMalformed: true);
    if (r.statusCode != 200) throw LlmException('$label 返回 ${r.statusCode}：${_errorDetail(text)}');
    final parts = asList(asMap(jsonDecode(text))['content']);
    final out = parts.where((p) => asMap(p)['type'] == 'text').map((p) => asStr(asMap(p)['text'])).join().trim();
    if (out.isEmpty) throw LlmException('$label 返回了空内容');
    return out;
  }

  Future<List<String>> listModels() async {
    final url = spec.protocol == LlmProtocol.anthropic ? '$_base/v1/models' : '$_base/models';
    final r = await _send(() => _http.get(Uri.parse(url), headers: _headers));
    final text = utf8.decode(r.bodyBytes, allowMalformed: true);
    if (r.statusCode != 200) throw LlmException('$label 返回 ${r.statusCode}：${_errorDetail(text)}');
    final data = asList(asMap(jsonDecode(text))['data']);
    return [for (final m in data) asStr(asMap(m)['id'])].where((s) => s.isNotEmpty).toList()..sort();
  }

  void close() => _http.close();
}

/// 从模型回答里取出 JSON 对象（容忍 ```json 包裹、前后多余文字）。
Map<String, dynamic> extractJson(String text) {
  var t = text.trim();
  final fence = RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(t);
  if (fence != null) t = fence.group(1)!.trim();
  try {
    final d = jsonDecode(t);
    if (d is Map) return asMap(d);
  } catch (_) {}
  final a = t.indexOf('{'), b = t.lastIndexOf('}');
  if (a >= 0 && b > a) {
    try {
      final d = jsonDecode(t.substring(a, b + 1));
      if (d is Map) return asMap(d);
    } catch (_) {}
  }
  throw LlmException('模型没有返回 JSON。原始输出开头：${clip(text, 200)}');
}

/// 估计 token 数（中文约 1.1 个/字，其余约 3.6 字符/个）。
int estimateTokens(String text) {
  final cjk = RegExp(r'[㐀-鿿]').allMatches(text).length;
  return (cjk * 1.1 + (text.length - cjk) / 3.6).round();
}
