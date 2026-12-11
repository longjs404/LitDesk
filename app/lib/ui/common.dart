import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

/// 带高亮的文字：spans 是 text 里要高亮的位置。
class HighlightText extends StatelessWidget {
  const HighlightText(this.text, this.spans, {super.key, this.style, this.maxLines, this.selectable = false});

  final String text;
  final List<(int, int)> spans;
  final TextStyle? style;
  final int? maxLines;
  final bool selectable;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hl = TextStyle(backgroundColor: cs.tertiaryContainer, color: cs.onTertiaryContainer, fontWeight: FontWeight.w600);
    final parts = <TextSpan>[];
    var at = 0;
    // 同一处有长短两个写法（ERA5 和 ERA5-Land）时合并成一段，按最长的高亮
    final sorted = [...spans]..sort((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : b.$2 - a.$2);
    final merged = <(int, int)>[];
    for (final (s, e) in sorted) {
      if (merged.isNotEmpty && s <= merged.last.$2) {
        if (e > merged.last.$2) merged[merged.length - 1] = (merged.last.$1, e);
      } else {
        merged.add((s, e));
      }
    }
    for (final (s, e) in merged) {
      if (s < at || s >= text.length) continue;
      final end = e.clamp(s, text.length);
      if (s > at) parts.add(TextSpan(text: text.substring(at, s)));
      parts.add(TextSpan(text: text.substring(s, end), style: hl));
      at = end;
    }
    if (at < text.length) parts.add(TextSpan(text: text.substring(at)));
    final span = TextSpan(style: style ?? DefaultTextStyle.of(context).style, children: parts);
    if (selectable) return SelectableText.rich(span, maxLines: maxLines);
    return Text.rich(span, maxLines: maxLines, overflow: maxLines == null ? null : TextOverflow.ellipsis);
  }
}

/// 在文字里找关键词的位置（不分大小写）。
List<(int, int)> findSpans(String text, Iterable<String> words) {
  final low = text.toLowerCase();
  final out = <(int, int)>[];
  for (final w in words) {
    final q = w.trim().toLowerCase();
    if (q.isEmpty) continue;
    var i = low.indexOf(q);
    while (i >= 0) {
      out.add((i, i + q.length));
      i = low.indexOf(q, i + q.length);
    }
  }
  return out;
}

class Pill extends StatelessWidget {
  const Pill(this.text, {super.key, this.color, this.icon, this.tooltip, this.onTap});

  final String text;
  final Color? color;
  final IconData? icon;
  final String? tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.secondary;
    Widget w = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(color: c.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(4)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[Icon(icon, size: 12, color: c), const SizedBox(width: 3)],
          Text(text, style: TextStyle(fontSize: 11, color: c, fontWeight: FontWeight.w500)),
        ],
      ),
    );
    if (onTap != null) w = InkWell(onTap: onTap, borderRadius: BorderRadius.circular(4), child: w);
    if (tooltip != null) w = Tooltip(message: tooltip!, child: w);
    return w;
  }
}

/// 文献标签：颜色只用在小圆点上表示是哪一篇，文字用正文颜色，保证对比度。
class PaperPill extends StatelessWidget {
  const PaperPill(this.text, {super.key, required this.color, this.tooltip});

  final String text;
  final Color color;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    Widget w = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(color: cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(4)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 7, height: 7, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 4),
          Text(text, style: TextStyle(fontSize: 11, color: cs.onSurface, fontWeight: FontWeight.w500)),
        ],
      ),
    );
    if (tooltip != null) w = Tooltip(message: tooltip!, child: w);
    return w;
  }
}

class EmptyHint extends StatelessWidget {
  const EmptyHint({super.key, required this.icon, required this.title, this.body, this.action});

  final IconData icon;
  final String title;
  final String? body;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 40, color: t.colorScheme.outline),
              const SizedBox(height: 12),
              Text(title, style: t.textTheme.titleMedium, textAlign: TextAlign.center),
              if (body != null) ...[
                const SizedBox(height: 6),
                Text(body!, style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant), textAlign: TextAlign.center),
              ],
              if (action != null) ...[const SizedBox(height: 16), action!],
            ],
          ),
        ),
      ),
    );
  }
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key, this.trailing, this.padding = const EdgeInsets.fromLTRB(0, 12, 0, 6)});

  final String text;
  final Widget? trailing;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Padding(
    padding: padding,
    child: Row(
      children: [
        Expanded(child: Text(text, style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600))),
        ?trailing,
      ],
    ),
  );
}

final messengerKey = GlobalKey<ScaffoldMessengerState>();

void toast(String msg, {bool error = false}) {
  final m = messengerKey.currentState;
  if (m == null) return;
  m.hideCurrentSnackBar();
  m.showSnackBar(
    SnackBar(
      content: Text(msg),
      behavior: SnackBarBehavior.floating,
      width: 520,
      backgroundColor: error ? const Color(0xFFB3261E) : null,
      duration: Duration(seconds: error ? 6 : 3),
    ),
  );
}

Future<void> copyText(String text, {String what = '已复制'}) async {
  await Clipboard.setData(ClipboardData(text: text));
  toast(what);
}

Future<void> openUrl(String url) async {
  try {
    final ok = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    if (!ok) toast('没有打开：$url', error: true);
  } catch (e) {
    toast('没有打开：$e', error: true);
  }
}

Future<bool> confirm(BuildContext context, String title, String body, {String ok = '确定', bool danger = false}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 480), child: Text(body)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
        FilledButton(
          style: danger ? FilledButton.styleFrom(backgroundColor: Theme.of(c).colorScheme.error) : null,
          onPressed: () => Navigator.pop(c, true),
          child: Text(ok),
        ),
      ],
    ),
  );
  return r == true;
}

Future<String?> askText(BuildContext context, String title, {String initial = '', String hint = '', int maxLines = 1, String ok = '确定'}) {
  final ctl = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 460,
        child: TextField(
          controller: ctl,
          autofocus: true,
          maxLines: maxLines,
          minLines: 1,
          decoration: InputDecoration(hintText: hint),
          onSubmitted: maxLines == 1 ? (v) => Navigator.pop(c, v) : null,
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(c, ctl.text), child: Text(ok)),
      ],
    ),
  );
}

/// 防抖：连续调用时只执行最后一次。
class Debouncer {
  Debouncer(this.delay);

  final Duration delay;
  Timer? _t;

  void call(VoidCallback f) {
    _t?.cancel();
    _t = Timer(delay, f);
  }

  void dispose() => _t?.cancel();
}

/// 显示进度的对话框，返回 fn 的结果；出错时提示并返回 null。cancellable 时有“停止”按钮，fn 通过 stopped() 查看。
Future<T?> runWithProgress<T>(
  BuildContext context,
  String title,
  Future<T> Function(void Function(String msg, double? value) report, bool Function() stopped) fn, {
  bool cancellable = false,
}) async {
  final msg = ValueNotifier<(String, double?)>(('', null));
  var stop = false;
  var open = true;
  final nav = Navigator.of(context, rootNavigator: true);
  unawaited(
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (c) => PopScope(
        canPop: false,
        child: StatefulBuilder(
          builder: (c, setState) => AlertDialog(
            title: Text(title),
            content: SizedBox(
              width: 440,
              child: ValueListenableBuilder(
                valueListenable: msg,
                builder: (_, v, _) => Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [LinearProgressIndicator(value: v.$2), const SizedBox(height: 10), Text(v.$1, maxLines: 2, overflow: TextOverflow.ellipsis)],
                ),
              ),
            ),
            actions: [
              if (cancellable)
                TextButton(
                  onPressed: stop ? null : () => setState(() => stop = true),
                  child: Text(stop ? '正在停止…' : '停止'),
                ),
            ],
          ),
        ),
      ),
    ).then((_) => open = false),
  );
  try {
    return await fn((m, v) => msg.value = (m, v), () => stop);
  } catch (e) {
    toast('$e', error: true);
    return null;
  } finally {
    if (open) nav.pop();
  }
}
