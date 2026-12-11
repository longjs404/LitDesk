import 'dart:convert';
import 'dart:io';

import 'package:enough_convert/enough_convert.dart';

import 'util.dart';

/// 解析文献要点 Markdown（markdown.md），与 LitDesk 1.0 的规则一致。
///
/// 同时支持两种格式：
///  * 早期手写模板：Main Info / Summary / Research Objective(s) / Method(s) / Evaluation / Conclusion / ...
///  * 当前 AI 整理格式：文章基本信息 / 科学问题 / 摘要 / Highlight / 研究亮点 / 研究不足 / 结果 / 讨论 / 数据和方法 / ...
/// 按标题切成带“栏目键 + 标题路径 + 行号范围”的片段，供检索、对比和来源定位使用。

final _fenceRe = RegExp(r'^\s{0,3}(`{3,}|~{3,})');
final _headingRe = RegExp(r'^(#{1,6})[ \t]+(.*?)[ \t]*#*[ \t]*$');
final _hintRe = RegExp(r'^\s*([*_])(?!\1)(.+?)(?<!\1)\1\s*$');
final _placeholderRe = RegExp(r'^\s*(?:[-*+]|\d+[.)、])?\s*(?:pass|none|n/?a|无|暂无|x|-|—)?\s*$', caseSensitive: false);
final _imageRe = RegExp(r'^\s*(?:[-*+]\s*)?!\[[^\]]*\]\([^)]*\)\s*$');
final _skipLineRe = RegExp(r'^\s*(\[toc\]|-{3,}|\*{3,}|_{3,}|<!--.*-->|\*（早期笔记未记录）\*)\s*$', caseSensitive: false);
final _tailNoteRe = RegExp(r'^\*\*(补充说明|备注)\*\*');
const convertedMark = 'md-format-converter';
const _knownHints = [
  '写完笔记之后最后填，概述文章的内容，以后查阅笔记的时候先看这一段。',
  '作者的研究目标是什么？',
  '研究的背景以及问题陈述：作者需要解决的问题是什么？',
  '作者解决问题的方法/算法是什么？',
  '作者如何评估自己的方法？',
  '作者给出了哪些结论？',
  '一些有意思的图',
  '不在以上列表中，但需要特别记录的笔记。',
  '列出相关性高的文献，以便之后可以继续track下去。',
  '早期笔记的 Summary，为阅读时自己写的概述',
];

/// 栏目键 → 显示名
const sectionNames = {
  'basic': '基本信息',
  'question': '科学问题',
  'abstract': '摘要（原文翻译）',
  'summary': '我的总结',
  'highlight': '要点',
  'overview': '文章总结',
  'novelty': '研究亮点',
  'limits': '研究不足',
  'background': '研究背景',
  'aim': '研究目的',
  'results': '结果',
  'discussion': '讨论',
  'conclusion': '结论',
  'figures': '图表',
  'area': '研究区域',
  'data': '数据',
  'method': '方法',
  'data_method': '数据和方法',
  'refs': '参考文献',
  'extra': '补充说明',
  'other': '其它',
};

/// (规整后标题的正则, 栏目键)；两种格式的标题都在这里
final _headingMap = <(RegExp, String)>[
  for (final (p, k) in const [
    (r'文章基本信息|基本信息|main info', 'basic'),
    (r'科学问题|scientific questions?', 'question'),
    (r'摘要|abstract', 'abstract'),
    (r'summary|我的总结', 'summary'),
    (r'highlights?|key points?|要点', 'highlight'),
    (r'文章总结|广泛认可的观点|广泛认可的方法', 'overview'),
    (r'研究亮点|创新点', 'novelty'),
    (r'研究不足|局限性?|limitations?', 'limits'),
    (r'研究背景与目的|研究背景|background( problem statement)?|problem statement|前言|引言|introduction', 'background'),
    (r'研究目的|research objectives?|objectives?', 'aim'),
    (r'结果|results?|evaluation|main', 'results'),
    (r'讨论|discussions?', 'discussion'),
    (r'结论.*|conclusions?', 'conclusion'),
    (r'图表|figures?', 'figures'),
    (r'研究区域介绍|研究区域?|study area', 'area'),
    (r'数据介绍|数据|data', 'data'),
    (r'方法介绍|方法|研究方法|methods?|methodology', 'method'),
    (r'数据和方法|数据与方法', 'data_method'),
    (r'参考文献|references?', 'refs'),
    (r'补充说明|备注|notes?|早期笔记 notes', 'extra'),
  ])
    (RegExp('^(?:$p)\$'), k),
];
const _earlyKeys = {
  'main info', 'summary', 'research objectives', 'research objective', 'background problem statement', 'methods', //
  'method', 'evaluation', 'conclusion', 'figure', 'notes', 'references',
};
const _currentKeys = {'文章基本信息', '科学问题', '摘要', '文章总结', '研究亮点', '研究不足', '研究背景与目的', '结果', '讨论', '图表', '数据和方法'};

class MdChunk {
  MdChunk(this.section, this.heading, this.lineStart, this.lineEnd, this.text);

  final String section;
  final String heading;
  final int lineStart;
  final int lineEnd;
  final String text;
}

class MdDoc {
  String format = 'unknown'; // early | current | converted | unknown
  String kind = 'md_ai'; // md_ai（AI 整理）| md_note（手写笔记）
  int? paperNum;
  String title = '';
  String doi = '';
  final List<MdChunk> chunks = [];
  int nImages = 0;
}

String normHeading(String h) {
  var s = normalize(h);
  s = s.replaceAll('(optional)', '').replaceAll('(s)', 's');
  s = s.trim().replaceFirst(RegExp(r'^\d+[.)、]\s*'), '');
  return s.replaceAll(RegExp(r'[^0-9a-z一-鿿]+'), ' ').trim();
}

String? sectionOf(String heading) {
  final key = normHeading(heading);
  for (final (re, sec) in _headingMap) {
    if (re.hasMatch(key)) return sec;
  }
  return null;
}

bool isTemplateHint(String line) {
  final m = _hintRe.firstMatch(line);
  if (m == null) return false;
  final body = m.group(2)!.trim().replaceAll(RegExp(r'^[（(]+|[）)]+$'), '');
  for (final h in _knownHints) {
    if (body.contains(h)) return true;
    final a = body.length > 60 ? body.substring(0, 60) : body;
    final b = h.length > 60 ? h.substring(0, 60) : h;
    if (seqRatio(a, b) >= 0.75) return true;
  }
  return false;
}

/// 把一段正文按空行/列表项切成不超过 maxChars 的片段，返回 [(起始行号, 结束行号, 文本)]。
List<(int, int, String)> _splitLong(List<String> lines, int start, int maxChars) {
  final out = <(int, int, String)>[];
  var buf = <String>[];
  int? bufStart;
  var size = 0;
  void flush(int end) {
    final text = buf.join('\n').trim();
    if (text.isNotEmpty) out.add((bufStart!, end, text));
    buf = [];
    bufStart = null;
    size = 0;
  }

  final itemRe = RegExp(r'^\s{0,3}(?:[-*+]|\d+[.)、])\s+');
  for (var i = 0; i < lines.length; i++) {
    final ln = lines[i];
    final no = start + i;
    final boundary = ln.trim().isEmpty || itemRe.hasMatch(ln);
    if (buf.isNotEmpty && ((size + ln.length > maxChars && boundary) || _tailNoteRe.hasMatch(ln))) flush(no - 1);
    if (buf.isNotEmpty && size > maxChars * 1.6) flush(no - 1);
    if (ln.trim().isEmpty && buf.isEmpty) continue;
    bufStart ??= no;
    buf.add(ln);
    size += ln.length + 1;
  }
  flush(start + lines.length - 1);
  return out;
}

MdDoc parseMd(String raw, {int maxChars = 900}) {
  var text = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  if (text.startsWith('﻿')) text = text.substring(1);
  final lines = text.split('\n');
  final doc = MdDoc();
  final blocks = <(List<String>, String, int, List<String>)>[];
  final stack = <(int, String, String)>[];
  String? fence;
  (List<String>, String, int, List<String>)? cur;
  for (var i = 0; i < lines.length; i++) {
    final ln = lines[i];
    final no = i + 1;
    final fm = _fenceRe.firstMatch(ln);
    if (fm != null) {
      final ch = fm.group(1)![0];
      fence = (fence != null && ch == fence) ? null : (fence ?? ch);
    }
    final hm = (fence == null && fm == null) ? _headingRe.firstMatch(ln) : null;
    if (hm != null) {
      final level = hm.group(1)!.length, title = hm.group(2)!.trim();
      while (stack.isNotEmpty && stack.last.$1 >= level) {
        stack.removeLast();
      }
      final sec = sectionOf(title) ?? (stack.isNotEmpty ? stack.last.$3 : 'other');
      stack.add((level, title, sec));
      cur = ([for (final s in stack) s.$2], sec, no + 1, <String>[]);
      blocks.add(cur);
    } else if (cur != null) {
      cur.$4.add(ln);
    }
  }
  final top = [for (final b in blocks) if (b.$1.length == 1) normHeading(b.$1.first)];
  final early = top.where(_earlyKeys.contains).length;
  final current = top.where((k) => _currentKeys.contains(k) || k.startsWith('结论')).length;
  if (text.contains(convertedMark)) {
    doc.format = 'converted';
    doc.kind = 'md_note';
  } else if (current >= 3 && current >= early) {
    doc.format = 'current';
    doc.kind = 'md_ai';
  } else if (top.contains('main info') || early >= 3) {
    doc.format = 'early';
    doc.kind = 'md_note';
  }
  final num = RegExp(r'^#\s*paper\s*num\s*[:：]?\s*(\d+)', caseSensitive: false, multiLine: true).firstMatch(text);
  doc.paperNum = num == null ? null : int.tryParse(num.group(1)!);
  final tm = RegExp(r'\*\*\s*(?:标题|title)\s*[:：]?\s*\*\*\s*[:：]?\s*(.+)', caseSensitive: false).firstMatch(text);
  if (tm != null) {
    doc.title = tm.group(1)!.replaceFirst(RegExp(r'[（(][^（）()]*[一-鿿][^（）()]*[）)]\s*$'), '').trim();
  }
  final dm = RegExp(
    r'\*\*\s*DOI\s*\*\*\s*[:：]?\s*(?:https?://(?:dx\.)?doi\.org/)?(10\.\d{4,9}/[^\s|）)]+)',
    caseSensitive: false,
  ).firstMatch(text);
  if (dm != null) doc.doi = dm.group(1)!.toLowerCase().replaceFirst(RegExp(r'[.,;]+$'), '');

  for (final (path, sec, start, body) in blocks) {
    if (normHeading(path.first).startsWith('paper num')) continue;
    final kept = <String>[];
    var first = true;
    for (final ln in body) {
      if (_imageRe.hasMatch(ln)) {
        doc.nImages++;
        kept.add('');
        continue;
      }
      if (_skipLineRe.hasMatch(ln)) {
        kept.add('');
        continue;
      }
      if (first && ln.trim().isNotEmpty) {
        first = false;
        if (isTemplateHint(ln)) {
          kept.add('');
          continue;
        }
      }
      kept.add(ln);
    }
    if (kept.every(_placeholderRe.hasMatch)) continue;
    final heading = path.join(' > ');
    for (final (a, b, chunk) in _splitLong(kept, start, maxChars)) {
      final sec2 = _tailNoteRe.hasMatch(chunk) ? 'extra' : sec;
      doc.chunks.add(MdChunk(sec2, heading, a, b, chunk));
    }
  }
  if (blocks.isEmpty && text.trim().isNotEmpty) {
    for (final (a, b, chunk) in _splitLong(lines, 1, maxChars)) {
      doc.chunks.add(MdChunk('other', '', a, b, chunk));
    }
  }
  return doc;
}

/// 读 md 文件：UTF-8（含 BOM），读不了按 GBK 读。
String readMdFile(String path) => decodeText(File(path).readAsBytesSync());

String decodeText(List<int> raw) {
  var bytes = raw;
  if (bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) bytes = bytes.sublist(3);
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return const GbkCodec(allowInvalid: true).decode(bytes);
  }
}
