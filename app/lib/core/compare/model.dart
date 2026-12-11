import '../util.dart';

/// 横向对比的数据结构：一组文献 × 若干栏目（维度），每一格有值、来源依据和状态。

/// 栏目的取值方式。
enum DimKind {
  md, // md 要点的某个栏目（科学问题、研究不足……），原文照录
  field, // 题录字段（年份、期刊、Notes、摘要……）
  smart, // 按规则从多处提取（研究区、数据、方法、时段、分辨率、指标、结论、不足）
  custom, // 自定义栏目：离线时按栏目名找最相关的一句，可让大模型补全
  discussion, // ResearchNote 里对这篇的讨论
}

class Dimension {
  Dimension({required this.key, required this.name, this.hint = '', required this.kind, this.source = ''});

  factory Dimension.fromJson(Map<String, dynamic> m) => Dimension(
    key: asStr(m['key']),
    name: asStr(m['name']),
    hint: asStr(m['hint']),
    kind: DimKind.values.firstWhere((k) => k.name == m['kind'], orElse: () => DimKind.custom),
    source: asStr(m['source']),
  );

  final String key;
  String name;
  String hint;
  final DimKind kind;

  /// md 栏目键 / 题录字段名 / 规则名
  final String source;

  Map<String, dynamic> toJson() => {'key': key, 'name': name, 'hint': hint, 'kind': kind.name, 'source': source};

  Dimension copy() => Dimension(key: key, name: name, hint: hint, kind: kind, source: source);
}

/// 一条依据：出自哪里、原文是什么。
class Evidence {
  Evidence({required this.kind, required this.label, this.quote = '', this.chunkId, this.page, this.file = '', this.verified});

  factory Evidence.fromJson(Map<String, dynamic> m) => Evidence(
    kind: asStr(m['kind']),
    label: asStr(m['label']),
    quote: asStr(m['quote']),
    chunkId: asInt(m['chunk']),
    page: asInt(m['page']),
    file: asStr(m['file']),
    verified: m['verified'] as bool?,
  );

  final String kind; // md_ai / md_note / abstract / notes / pdf / meta / rule / translation / rn
  final String label;
  final String quote;
  final int? chunkId;
  final int? page;
  final String file;

  /// 大模型给的摘录是否在原文里核对到（null = 不适用）
  final bool? verified;

  Map<String, dynamic> toJson() => {
    'kind': kind,
    'label': label,
    if (quote.isNotEmpty) 'quote': quote,
    if (chunkId != null) 'chunk': chunkId,
    if (page != null) 'page': page,
    if (file.isNotEmpty) 'file': file,
    if (verified != null) 'verified': verified,
  };
}

/// 格子的来历。
enum CellStatus {
  empty, // 没找到
  auto, // 离线规则填的（原文摘录或规则提取）
  llm, // 大模型填的
  manual, // 手动改过
}

class Cell {
  Cell({this.value = '', this.status = CellStatus.empty, List<Evidence>? evidence, this.model = '', this.error = '', this.verified, this.note = ''})
    : evidence = evidence ?? [];

  factory Cell.fromJson(Map<String, dynamic> m) => Cell(
    value: asStr(m['value']),
    status: CellStatus.values.firstWhere((s) => s.name == m['status'], orElse: () => CellStatus.auto),
    evidence: [for (final e in asList(m['evidence'])) Evidence.fromJson(asMap(e))],
    model: asStr(m['model']),
    error: asStr(m['error']),
    verified: m['verified'] as bool?,
    note: asStr(m['note']),
  );

  String value;
  CellStatus status;
  List<Evidence> evidence;
  String model;
  String error;

  /// 大模型填的格子：摘录是否核对到原文
  bool? verified;

  /// 规则提取的说明（如“规则匹配：2001–2018 出现 3 次”）
  String note;

  bool get isEmpty => value.trim().isEmpty;

  Map<String, dynamic> toJson() => {
    'value': value,
    'status': status.name,
    if (evidence.isNotEmpty) 'evidence': [for (final e in evidence) e.toJson()],
    if (model.isNotEmpty) 'model': model,
    if (error.isNotEmpty) 'error': error,
    if (verified != null) 'verified': verified,
    if (note.isNotEmpty) 'note': note,
  };
}

/// 预置栏目。
final presetDims = <Dimension>[
  Dimension(key: 'question', name: '研究问题', hint: '论文要回答的科学问题', kind: DimKind.md, source: 'question'),
  Dimension(key: 'area', name: '研究区', hint: '研究区域、流域或站点', kind: DimKind.smart, source: 'area'),
  Dimension(key: 'data', name: '数据', hint: '观测、再分析、遥感、模式数据', kind: DimKind.smart, source: 'data'),
  Dimension(key: 'method', name: '方法/模型', hint: '主要方法、模型或算法', kind: DimKind.smart, source: 'method'),
  Dimension(key: 'period', name: '研究时段', hint: '数据覆盖的年份', kind: DimKind.smart, source: 'period'),
  Dimension(key: 'scale', name: '时空分辨率', hint: '空间分辨率与时间尺度', kind: DimKind.smart, source: 'scale'),
  Dimension(key: 'metrics', name: '评价指标与数值', hint: 'NSE、KGE、R²、CC、RMSE、偏差、趋势等', kind: DimKind.smart, source: 'metrics'),
  Dimension(key: 'finding', name: '主要结论', hint: '最重要的一两条结论', kind: DimKind.smart, source: 'finding'),
  Dimension(key: 'novelty', name: '创新点', hint: '研究亮点', kind: DimKind.md, source: 'novelty'),
  Dimension(key: 'limit', name: '不足与不确定性', hint: '作者承认的局限或不确定性', kind: DimKind.smart, source: 'limit'),
  Dimension(key: 'zh_abstract', name: '摘要（中文）', hint: 'md 要点的摘要栏目或翻译', kind: DimKind.field, source: 'zh_abstract'),
  Dimension(key: 'en_abstract', name: '摘要（原文）', hint: 'EndNote 的 Abstract 字段', kind: DimKind.field, source: 'abstract'),
  Dimension(key: 'notes', name: '我的笔记', hint: 'EndNote 的 Notes 字段', kind: DimKind.field, source: 'notes'),
  Dimension(key: 'summary', name: '我的总结', hint: '早期笔记的 Summary', kind: DimKind.md, source: 'summary'),
  Dimension(key: 'results', name: '结果', hint: 'md 要点的结果栏目', kind: DimKind.md, source: 'results'),
  Dimension(key: 'discussion', name: '讨论', hint: 'md 要点的讨论栏目', kind: DimKind.md, source: 'discussion'),
  Dimension(key: 'background', name: '研究背景', hint: 'md 要点的背景栏目', kind: DimKind.md, source: 'background'),
  Dimension(key: 'meta', name: '题录', hint: '年份、期刊、第一作者、Label', kind: DimKind.field, source: 'meta'),
  Dimension(key: 'rn', name: '组会讨论', hint: 'ResearchNote 里讨论过这篇的记录', kind: DimKind.discussion, source: 'rn'),
];

Dimension presetDim(String key) => presetDims.firstWhere((d) => d.key == key).copy();

/// 栏目模板：一组常用栏目。
const dimTemplates = <String, List<String>>{
  '实证/模拟研究': ['question', 'area', 'data', 'method', 'period', 'scale', 'metrics', 'finding', 'limit'],
  '降水/遥感产品评估': ['area', 'data', 'period', 'scale', 'metrics', 'finding', 'limit'],
  '方法/模型开发': ['question', 'method', 'data', 'metrics', 'novelty', 'limit'],
  '快速浏览': ['question', 'zh_abstract', 'finding', 'notes'],
  '综述写作': ['question', 'finding', 'novelty', 'limit', 'notes'],
};

String customKey(String name) => 'c_${sha1Hex(name).substring(0, 8)}';

class Comparison {
  Comparison({
    this.id,
    required this.name,
    required this.uids,
    required this.dims,
    Map<String, Map<String, Cell>>? cells,
    Map<String, dynamic>? extra,
    this.note = '',
    this.created = '',
    this.updated = '',
  }) : cells = cells ?? {},
       extra = extra ?? {};

  int? id;
  String name;
  List<String> uids;
  List<Dimension> dims;
  Map<String, Map<String, Cell>> cells;

  /// 其它保存内容：synthesis（归纳结果）、view（显示选项）等
  Map<String, dynamic> extra;

  /// 我写的对比小结
  String note;
  String created, updated;

  Cell cell(String uid, String key) => cells.putIfAbsent(uid, () => {}).putIfAbsent(key, () => Cell());

  Cell? cellOrNull(String uid, String key) => cells[uid]?[key];

  Map<String, dynamic> cellsJson() => {
    for (final e in cells.entries) e.key: {for (final c in e.value.entries) c.key: c.value.toJson()},
  };

  static Map<String, Map<String, Cell>> cellsFromJson(Map<String, dynamic> m) => {
    for (final e in m.entries) e.key: {for (final c in asMap(e.value).entries) c.key: Cell.fromJson(asMap(c.value))},
  };

  Map<String, dynamic> toJson() => {
    'name': name,
    'uids': uids,
    'dims': [for (final d in dims) d.toJson()],
    'cells': cellsJson(),
    'extra': extra,
    'note': note,
  };
}
