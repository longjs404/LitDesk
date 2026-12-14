import 'package:pdfrx/pdfrx.dart';

import 'tokenize.dart';

/// PDF 正文抽取（PDFium，经 pdfrx）。按页切片，来源可定位到页码。
/// 扫描件（无文本层）不做 OCR，标记为 no_text_layer；“参考文献”标题之后的内容不进入索引。

final _refHeadRe = RegExp(
  r'^\s*(references|bibliography|literature cited|参考文献|references and notes)\s*$',
  caseSensitive: false,
);

class PdfChunk {
  PdfChunk(this.page, this.text);

  final int page;
  final String text;
}

class PdfExtract {
  String status = 'ok'; // ok | no_text_layer | unreadable
  int pages = 0;
  int chars = 0;
  bool truncatedAtReferences = false;
  String error = '';
  final List<PdfChunk> chunks = [];
}

String cleanPdfText(String s) {
  var t = s.replaceAll('\u00ad', '').replaceAll('\u0002', '').replaceAll('\ufb01', 'fi').replaceAll('\ufb02', 'fl');
  t = t.replaceAllMapped(RegExp(r'(\w)-\r?\n(\w)'), (m) => '${m[1]}${m[2]}');
  t = t.replaceAll(RegExp(r'[ \t]*\r?\n[ \t]*'), ' ');
  return t.replaceAll(RegExp(r'[ \t]{2,}'), ' ').trim();
}

Future<PdfExtract> extractPdf(String path, {int maxChars = 1200, int maxPages = 400}) async {
  final out = PdfExtract();
  PdfDocument doc;
  try {
    doc = await PdfDocument.openFile(path);
  } catch (e) {
    out.status = 'unreadable';
    out.error = '$e';
    return out;
  }
  try {
    out.pages = doc.pages.length;
    var stop = false;
    for (var i = 0; i < doc.pages.length && i < maxPages && !stop; i++) {
      String raw;
      try {
        raw = (await doc.pages[i].loadText())?.fullText ?? '';
      } catch (e) {
        out.error = '第 ${i + 1} 页读取失败：$e';
        continue;
      }
      final lines = raw.split(RegExp(r'\r?\n'));
      final kept = <String>[];
      for (final ln in lines) {
        if (_refHeadRe.hasMatch(ln.trim()) && i >= doc.pages.length * 0.4) {
          stop = out.truncatedAtReferences = true;
          break;
        }
        kept.add(ln);
      }
      final text = cleanPdfText(kept.join('\n'));
      if (text.length < 3) continue;
      final buf = <String>[];
      var size = 0;
      for (final s in splitSentences(text)) {
        if (buf.isNotEmpty && size + s.length > maxChars) {
          out.chunks.add(PdfChunk(i + 1, buf.join(' ')));
          buf.clear();
          size = 0;
        }
        buf.add(s);
        size += s.length + 1;
      }
      if (buf.isNotEmpty) out.chunks.add(PdfChunk(i + 1, buf.join(' ')));
    }
  } finally {
    await doc.dispose();
  }
  out.chars = out.chunks.fold(0, (a, c) => a + c.text.length);
  if (out.pages > 0 && out.chars < 200) {
    out.status = 'no_text_layer';
    out.chunks.clear();
  }
  return out;
}

/// PDF 首尾几页的原始文字（保留换行），用于识别通讯作者这类只出现在首页或末页的信息。读不了返回 ('', '')。
Future<(String, String)> pdfEdgeText(String path, {int headPages = 2, int tailPages = 2}) async {
  PdfDocument doc;
  try {
    doc = await PdfDocument.openFile(path);
  } catch (_) {
    return ('', '');
  }
  try {
    final n = doc.pages.length;
    Future<String> get(int i) async {
      try {
        return (await doc.pages[i].loadText())?.fullText ?? '';
      } catch (_) {
        return '';
      }
    }

    final head = [for (var i = 0; i < n && i < headPages; i++) await get(i)].join('\n');
    final start = n - tailPages > headPages ? n - tailPages : headPages;
    final tail = [for (var i = start; i < n; i++) await get(i)].join('\n');
    return (head, tail);
  } catch (_) {
    return ('', '');
  } finally {
    await doc.dispose();
  }
}
