import 'dart:math';

import 'package:material_ui/material_ui.dart';

/// 简单的柱状图（可堆叠）：细柱、柱顶圆角、柱间留缝，悬停显示数值，网格线和坐标轴放淡。
/// series 是若干组数（每组一个颜色），同一位置的几组数从下往上叠起来。
class BarChart extends StatelessWidget {
  const BarChart({
    super.key,
    required this.labels,
    required this.series,
    required this.colors,
    this.names = const [],
    this.height = 150,
    this.unit = '篇',
    this.onTap,
    this.labelEvery,
  });

  final List<String> labels;
  final List<List<num>> series;
  final List<Color> colors;
  final List<String> names;
  final double height;
  final String unit;
  final void Function(int index)? onTap;

  /// 每隔几根柱子写一个横轴标签（默认按宽度自动算）
  final int? labelEvery;

  @override
  Widget build(BuildContext context) {
    final th = Theme.of(context);
    final cs = th.colorScheme;
    final n = labels.length;
    if (n == 0) return SizedBox(height: height, child: Center(child: Text('没有数据', style: th.textTheme.bodySmall)));
    final totals = [for (var i = 0; i < n; i++) series.fold<num>(0, (a, s) => a + (i < s.length ? s[i] : 0))];
    final maxV = max<num>(1, totals.reduce(max));
    final axis = th.textTheme.labelSmall?.copyWith(color: cs.onSurfaceVariant, fontSize: 10);
    return LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth - 28;
        final slot = w / n;
        final barW = (slot * 0.7).clamp(2.0, 22.0);
        final every = labelEvery ?? max(1, (52 / slot).ceil());
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: height,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: 28,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Padding(padding: const EdgeInsets.only(right: 4), child: Text('$maxV', style: axis)),
                        Padding(padding: const EdgeInsets.only(right: 4), child: Text('0', style: axis)),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Stack(
                      children: [
                        // 网格线：顶部和一半处，放淡
                        Positioned.fill(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.35)),
                              Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.35)),
                              Divider(height: 1, color: cs.outlineVariant),
                            ],
                          ),
                        ),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            for (var i = 0; i < n; i++)
                              SizedBox(
                                width: slot,
                                child: Tooltip(
                                  message: [
                                    labels[i],
                                    for (var k = 0; k < series.length; k++)
                                      if (i < series[k].length) '${k < names.length ? '${names[k]}：' : ''}${series[k][i]} $unit',
                                  ].join('\n'),
                                  child: InkWell(
                                    onTap: onTap == null || totals[i] == 0 ? null : () => onTap!(i),
                                    child: Container(
                                      color: Colors.transparent,
                                      alignment: Alignment.bottomCenter,
                                      child: _stack(i, maxV, barW),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 2),
            Padding(
              padding: const EdgeInsets.only(left: 28),
              child: SizedBox(
                height: 14,
                child: Stack(
                  children: [
                    for (var i = 0; i < n; i += every)
                      Positioned(
                        left: (i * slot + slot / 2 - 26).clamp(0.0, max(0.0, w - 52)),
                        width: 52,
                        child: Text(labels[i], style: axis, textAlign: TextAlign.center, maxLines: 1, overflow: TextOverflow.clip),
                      ),
                  ],
                ),
              ),
            ),
            if (names.length >= 2) ...[const SizedBox(height: 6), ChartLegend(names: names, colors: colors)],
          ],
        );
      },
    );
  }

  Widget _stack(int i, num maxV, double barW) {
    final parts = <Widget>[];
    final ks = [for (var k = 0; k < series.length; k++) if (i < series[k].length && series[k][i] > 0) k];
    for (var j = 0; j < ks.length; j++) {
      final k = ks[j];
      final h = max(2.0, (series[k][i] / maxV) * (height - 4));
      final top = j == ks.length - 1;
      parts.insert(
        0,
        Container(
          width: barW,
          height: h,
          margin: EdgeInsets.only(top: j == 0 ? 0 : 2),
          decoration: BoxDecoration(
            color: colors[k % colors.length],
            borderRadius: top ? const BorderRadius.vertical(top: Radius.circular(4)) : BorderRadius.zero,
          ),
        ),
      );
    }
    return Column(mainAxisSize: MainAxisSize.min, children: parts);
  }
}

class ChartLegend extends StatelessWidget {
  const ChartLegend({super.key, required this.names, required this.colors});

  final List<String> names;
  final List<Color> colors;

  @override
  Widget build(BuildContext context) {
    final st = Theme.of(context).textTheme.bodySmall;
    return Wrap(
      spacing: 14,
      runSpacing: 4,
      children: [
        for (var k = 0; k < names.length; k++)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(width: 10, height: 10, decoration: BoxDecoration(color: colors[k % colors.length], borderRadius: BorderRadius.circular(2))),
              const SizedBox(width: 5),
              Text(names[k], style: st),
            ],
          ),
      ],
    );
  }
}

/// 很小的柱状分布（一行表格里用）：只看形状，悬停看年份和篇数。
class Sparkbars extends StatelessWidget {
  const Sparkbars({super.key, required this.values, required this.labels, this.width = 160, this.height = 22, this.color});

  final List<int> values;
  final List<String> labels;
  final double width, height;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.primary;
    final mx = values.isEmpty ? 1 : max(1, values.reduce(max));
    final slot = values.isEmpty ? 1.0 : width / values.length;
    return SizedBox(
      width: width,
      height: height,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < values.length; i++)
            Tooltip(
              message: '${i < labels.length ? labels[i] : ''}：${values[i]} 篇',
              child: Container(
                width: slot,
                height: height,
                alignment: Alignment.bottomCenter,
                child: values[i] == 0
                    ? Container(width: max(1.0, slot - 1), height: 1, color: Theme.of(context).colorScheme.outlineVariant)
                    : Container(
                        width: max(1.0, slot - 1),
                        height: max(2.0, values[i] / mx * height),
                        decoration: BoxDecoration(color: c, borderRadius: const BorderRadius.vertical(top: Radius.circular(1.5))),
                      ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 一个大数字 + 说明（看板顶部的数字卡片）。
class StatTile extends StatelessWidget {
  const StatTile(this.value, this.label, {super.key, this.hint});

  final String value, label;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final th = Theme.of(context);
    Widget w = Container(
      constraints: const BoxConstraints(minWidth: 150),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      decoration: BoxDecoration(color: th.colorScheme.surfaceContainerLow, borderRadius: BorderRadius.circular(10)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(value, style: th.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: 2),
          Text(label, style: th.textTheme.bodySmall?.copyWith(color: th.colorScheme.onSurfaceVariant)),
        ],
      ),
    );
    if (hint != null) w = Tooltip(message: hint!, child: w);
    return w;
  }
}

/// 横向条形（期刊、标签排行）：名字、条、数字。
class RankBars extends StatelessWidget {
  const RankBars({super.key, required this.rows, this.color, this.onTap});

  final List<(String, int)> rows;
  final Color? color;
  final void Function(String name)? onTap;

  @override
  Widget build(BuildContext context) {
    final th = Theme.of(context);
    final c = color ?? th.colorScheme.primary;
    if (rows.isEmpty) return Text('没有数据', style: th.textTheme.bodySmall);
    final mx = rows.map((r) => r.$2).reduce(max);
    return Column(
      children: [
        for (final (name, n) in rows)
          InkWell(
            onTap: onTap == null ? null : () => onTap!(name),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  SizedBox(width: 200, child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: th.textTheme.bodySmall)),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FractionallySizedBox(
                        widthFactor: max(0.02, n / mx),
                        child: Container(
                          height: 10,
                          decoration: BoxDecoration(color: c, borderRadius: const BorderRadius.horizontal(right: Radius.circular(4))),
                        ),
                      ),
                    ),
                  ),
                  SizedBox(width: 36, child: Text('$n', textAlign: TextAlign.right, style: th.textTheme.bodySmall)),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
