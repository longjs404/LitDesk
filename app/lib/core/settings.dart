import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'llm/client.dart';
import 'llm/providers.dart';
import 'sync.dart';
import 'util.dart';

/// 设置保存在数据目录的 settings.json；API 密钥不写进这里（见 secrets.dart）。
const defaultEnl = r'D:\desktop\PaperRead\DailyRead.enl';

Map<String, dynamic> defaultSettings() => {
  'library': {
    'enl_path': Platform.isWindows ? defaultEnl : '',
    'data_dir': '',
    'readnum_field': 'custom_3',
    'label_field': 'label',
    'notes_field': 'notes',
    'md_patterns': ['markdown.md', '*.md'],
    'pdf_mode': 'fallback',
    'auto_sync': true,
  },
  'llm': {
    'order': [for (final p in llmProviders) p.id],
    'providers': <String, dynamic>{},
    'temperature': 0.2,
    'max_tokens': 4096,
    'max_chars_per_paper': 8000,
    'json_mode': true,
  },
  'linkage': {
    'dir': '',
    'enabled': true,
    'register_links': true,
  },
  // 本地大模型：联网的大模型都用不了时兜底。Windows 上第一次启动时在后台自动下载
  'local_model': {
    'enabled': true,
    'model': 'qwen3.5-4b-q4km',
    'auto_install': Platform.isWindows,
    'mirror': '',
    'gpu': true,
  },
  'ui': {'theme_mode': 'system'},
};

Map<String, dynamic> _merge(Map<String, dynamic> base, Map<String, dynamic> over) {
  final out = Map<String, dynamic>.of(base);
  for (final e in over.entries) {
    if (e.value is Map && out[e.key] is Map) {
      out[e.key] = _merge(asMap(out[e.key]), asMap(e.value));
    } else {
      out[e.key] = e.value;
    }
  }
  return out;
}

class Settings {
  Settings(this.path, this.data);

  final String path;
  Map<String, dynamic> data;

  static Settings load(String home) {
    final path = p.join(home, 'settings.json');
    var data = defaultSettings();
    try {
      final f = File(path);
      if (f.existsSync()) data = _merge(data, asMap(jsonDecode(f.readAsStringSync())));
    } catch (_) {}
    return Settings(path, data);
  }

  void save() {
    final f = File(path);
    f.parent.createSync(recursive: true);
    final tmp = File('$path.tmp')..writeAsStringSync(const JsonEncoder.withIndent('  ').convert(data));
    tmp.renameSync(path);
  }

  Map<String, dynamic> get library => asMap(data['library']);
  Map<String, dynamic> get llm => asMap(data['llm']);
  Map<String, dynamic> get linkage => asMap(data['linkage']);
  Map<String, dynamic> get localModel => asMap(data['local_model']);

  void setIn(String section, String key, Object? value) {
    final m = asMap(data[section]);
    m[key] = value;
    data[section] = m;
    save();
  }

  LibrarySettings get librarySettings => LibrarySettings(
    enlPath: asStr(library['enl_path']),
    dataDir: asStr(library['data_dir']),
    readnumField: asStr(library['readnum_field']).isEmpty ? 'custom_3' : asStr(library['readnum_field']),
    labelField: asStr(library['label_field']).isEmpty ? 'label' : asStr(library['label_field']),
    notesField: asStr(library['notes_field']).isEmpty ? 'notes' : asStr(library['notes_field']),
    mdPatterns: strList(library['md_patterns']),
    pdfMode: asStr(library['pdf_mode']).isEmpty ? 'fallback' : asStr(library['pdf_mode']),
  );

  List<String> get llmOrder {
    final order = strList(llm['order']).where((id) => providerById(id) != null).toList();
    for (final p in llmProviders) {
      if (!order.contains(p.id)) order.add(p.id);
    }
    return order;
  }

  ProviderConfig provider(String id) => ProviderConfig.fromJson(id, asMap(asMap(llm['providers'])[id]));

  void saveProvider(ProviderConfig c) {
    final m = asMap(llm['providers']);
    m[c.id] = c.toJson();
    setIn('llm', 'providers', m);
  }

  List<ProviderConfig> get enabledProviders => [
    for (final id in llmOrder)
      if (provider(id).enabled) provider(id),
  ];

  int get maxCharsPerPaper => asInt(llm['max_chars_per_paper']) ?? 8000;
  int get maxTokens => asInt(llm['max_tokens']) ?? 4096;
  double get temperature => asDouble(llm['temperature']) ?? 0.2;
  bool get jsonMode => llm['json_mode'] != false;
}
