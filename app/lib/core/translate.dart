import 'db.dart';
import 'llm/client.dart';
import 'util.dart';

typedef PlainAsk = Future<LlmReply> Function(String system, String user);

const _system = '你是水文气象和地球科学领域的学术翻译。把用户给的英文摘要译成准确、通顺的中文学术语言。'
    '专业术语用规范译法；数据集、模型、指标和地名的英文名称（如 ERA5、IMERG、SWAT、NSE）保留原文。只输出译文，不加说明。';

/// 翻译摘要并存进译文缓存（按原文哈希，和 1.0 的缓存通用）。
Future<String> translateAbstract(LitDb db, PlainAsk ask, Paper p) async {
  if (p.noApi) throw LlmException('这篇文献设置了“不发送给 API”');
  if (p.abstract.trim().isEmpty) throw LlmException('这篇文献没有摘要');
  final r = await ask(_system, p.abstract.trim());
  final zh = r.text.trim();
  if (zh.isEmpty) throw LlmException('大模型没有返回译文');
  db.exec('insert or replace into translations(hash, src, dst, model, created) values(?,?,?,?,?)', [
    sha1Hex(p.abstract),
    p.abstract,
    zh,
    '${r.provider} ${r.model}',
    nowIso(),
  ]);
  return zh;
}
