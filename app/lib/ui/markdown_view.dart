import 'dart:io';

import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'common.dart';

/// 轻量的 Markdown 显示（md 要点用）：标题、段落、列表、粗体斜体、代码、引用、表格、图片、链接。
class MarkdownView extends StatelessWidget {
  const MarkdownView(this.data, {super.key, this.baseDir, this.highlight = const []});

  final String data;
  final String? baseDir;
  final List<String> highlight;

  @override
  Widget build(BuildContext context) {
    final doc = md.Document(extensionSet: md.ExtensionSet.gitHubFlavored, encodeHtml: false);
    final nodes = doc.parseLines([for (final l in data.replaceAll('\r\n', '\n').split('\n')) if (l.trim().toLowerCase() != '[toc]') l]);
    final r = _Renderer(context, baseDir, highlight);
    return SelectionArea(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [for (final n in nodes) ...r.block(n, 0)]),
    );
  }
}

class _Renderer {
  _Renderer(this.context, this.baseDir, this.highlight)
    : theme = Theme.of(context),
      base = Theme.of(context).textTheme.bodyMedium!.copyWith(height: 1.55);

  final BuildContext context;
  final String? baseDir;
  final List<String> highlight;
  final ThemeData theme;
  final TextStyle base;

  TextStyle _heading(int level) {
    final t = theme.textTheme;
    final s = switch (level) {
      1 => t.titleLarge,
      2 => t.titleMedium,
      3 => t.titleSmall,
      _ => t.bodyMedium,
    };
    return (s ?? base).copyWith(fontWeight: FontWeight.w700, color: theme.colorScheme.primary);
  }

  List<Widget> block(md.Node n, int depth) {
    if (n is md.Text) return [_para(n.text)];
    if (n is! md.Element) return const [];
    final tag = n.tag;
    final kids = n.children ?? const <md.Node>[];
    switch (tag) {
      case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
        final level = int.parse(tag.substring(1));
        return [
          Padding(
            padding: EdgeInsets.only(top: level <= 2 ? 14 : 10, bottom: 4),
            child: Text.rich(TextSpan(style: _heading(level), children: inline(kids, _heading(level)))),
          ),
        ];
      case 'p':
        final imgs = kids.whereType<md.Element>().where((e) => e.tag == 'img').toList();
        if (imgs.isNotEmpty && kids.length == imgs.length) return [for (final i in imgs) _image(i)];
        return [Padding(padding: const EdgeInsets.only(bottom: 6), child: Text.rich(TextSpan(style: base, children: inline(kids, base))))];
      case 'ul' || 'ol':
        var i = 0;
        return [
          Padding(
            padding: EdgeInsets.only(left: depth == 0 ? 4 : 16, bottom: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final li in kids.whereType<md.Element>())
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(width: 22, child: Text(tag == 'ol' ? '${++i}.' : '•', style: base)),
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: _li(li, depth))),
                    ],
                  ),
              ],
            ),
          ),
        ];
      case 'blockquote':
        return [
          Container(
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.only(left: 10),
            decoration: BoxDecoration(border: Border(left: BorderSide(color: theme.colorScheme.outlineVariant, width: 3))),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [for (final k in kids) ...block(k, depth)]),
          ),
        ];
      case 'pre':
        return [
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.all(8),
            color: theme.colorScheme.surfaceContainerHighest,
            child: Text(n.textContent, style: base.copyWith(fontFamily: 'monospace', fontSize: 12)),
          ),
        ];
      case 'hr':
        return [const Divider(height: 16)];
      case 'table':
        return [_table(n)];
      default:
        return [Text.rich(TextSpan(style: base, children: inline(kids, base)))];
    }
  }

  List<Widget> _li(md.Element li, int depth) {
    final out = <Widget>[];
    final inl = <md.Node>[];
    void flush() {
      if (inl.isEmpty) return;
      out.add(Text.rich(TextSpan(style: base, children: inline([...inl], base))));
      inl.clear();
    }

    for (final k in li.children ?? const <md.Node>[]) {
      if (k is md.Element && const {'ul', 'ol', 'p', 'pre', 'blockquote', 'table'}.contains(k.tag)) {
        flush();
        out.addAll(k.tag == 'p' ? [Text.rich(TextSpan(style: base, children: inline(k.children ?? const [], base)))] : block(k, depth + 1));
      } else {
        inl.add(k);
      }
    }
    flush();
    return out;
  }

  Widget _para(String text) => Text.rich(TextSpan(style: base, children: _hl(text, base)));

  List<InlineSpan> inline(List<md.Node> nodes, TextStyle style) {
    final out = <InlineSpan>[];
    for (final n in nodes) {
      if (n is md.Text) {
        out.addAll(_hl(n.text, style));
      } else if (n is md.Element) {
        final kids = n.children ?? const <md.Node>[];
        switch (n.tag) {
          case 'strong':
            out.addAll(inline(kids, style.copyWith(fontWeight: FontWeight.w700)));
          case 'em':
            out.addAll(inline(kids, style.copyWith(fontStyle: FontStyle.italic)));
          case 'del':
            out.addAll(inline(kids, style.copyWith(decoration: TextDecoration.lineThrough)));
          case 'code':
            out.add(TextSpan(text: n.textContent, style: style.copyWith(fontFamily: 'monospace', backgroundColor: theme.colorScheme.surfaceContainerHighest)));
          case 'br':
            out.add(const TextSpan(text: '\n'));
          case 'a':
            final href = n.attributes['href'] ?? '';
            out.add(
              WidgetSpan(
                alignment: PlaceholderAlignment.baseline,
                baseline: TextBaseline.alphabetic,
                child: InkWell(
                  onTap: href.isEmpty ? null : () => openUrl(href),
                  child: Text(n.textContent, style: style.copyWith(color: theme.colorScheme.primary, decoration: TextDecoration.underline)),
                ),
              ),
            );
          case 'img':
            out.add(WidgetSpan(child: _image(n)));
          default:
            out.addAll(inline(kids, style));
        }
      }
    }
    return out;
  }

  List<InlineSpan> _hl(String text, TextStyle style) {
    if (highlight.isEmpty) return [TextSpan(text: text, style: style)];
    final spans = findSpans(text, highlight)..sort((a, b) => a.$1 - b.$1);
    if (spans.isEmpty) return [TextSpan(text: text, style: style)];
    final out = <InlineSpan>[];
    var at = 0;
    final hl = style.copyWith(backgroundColor: theme.colorScheme.tertiaryContainer, color: theme.colorScheme.onTertiaryContainer);
    for (final (s, e) in spans) {
      if (s < at) continue;
      if (s > at) out.add(TextSpan(text: text.substring(at, s), style: style));
      out.add(TextSpan(text: text.substring(s, e), style: hl));
      at = e;
    }
    if (at < text.length) out.add(TextSpan(text: text.substring(at), style: style));
    return out;
  }

  Widget _image(md.Element e) {
    final src = Uri.decodeFull(e.attributes['src'] ?? '');
    final alt = e.attributes['alt'] ?? '';
    if (src.startsWith('http')) {
      return Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Text('［网络图片：$alt］', style: base.copyWith(color: theme.colorScheme.outline)));
    }
    final path = p.isAbsolute(src) || baseDir == null ? src : p.normalize(p.join(baseDir!, src));
    final f = File(path);
    if (!f.existsSync()) {
      return Text('［图片不在：${p.basename(src)}］', style: base.copyWith(color: theme.colorScheme.outline));
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: ConstrainedBox(constraints: const BoxConstraints(maxHeight: 420), child: Image.file(f, fit: BoxFit.contain)),
    );
  }

  Widget _table(md.Element t) {
    final rows = <List<md.Element>>[];
    for (final part in (t.children ?? const <md.Node>[]).whereType<md.Element>()) {
      for (final tr in (part.children ?? const <md.Node>[]).whereType<md.Element>()) {
        rows.add((tr.children ?? const <md.Node>[]).whereType<md.Element>().toList());
      }
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    final n = rows.map((r) => r.length).reduce((a, b) => a > b ? a : b);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          border: TableBorder.all(color: theme.colorScheme.outlineVariant),
          children: [
            for (var i = 0; i < rows.length; i++)
              TableRow(
                decoration: i == 0 ? BoxDecoration(color: theme.colorScheme.surfaceContainerHighest) : null,
                children: [
                  for (var j = 0; j < n; j++)
                    Padding(
                      padding: const EdgeInsets.all(6),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 320),
                        child: j < rows[i].length
                            ? Text.rich(TextSpan(style: base.copyWith(fontWeight: i == 0 ? FontWeight.w600 : null), children: inline(rows[i][j].children ?? const [], base)))
                            : const SizedBox.shrink(),
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
