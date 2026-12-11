import 'package:material_ui/material_ui.dart';

import '../core/compare/model.dart';

/// 与 ResearchNote、HydroSpeak 同一套配色，LitDesk 用偏青的蓝。
const brandColor = Color(0xFF1B6E8F);

ThemeData buildTheme(Brightness b) {
  final scheme = ColorScheme.fromSeed(seedColor: brandColor, brightness: b);
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    fontFamilyFallback: const ['Microsoft YaHei UI', 'Microsoft YaHei', 'PingFang SC', 'Noto Sans CJK SC', 'sans-serif'],
    visualDensity: VisualDensity.compact,
    cardTheme: const CardThemeData(margin: EdgeInsets.zero, clipBehavior: Clip.antiAlias),
    inputDecorationTheme: const InputDecorationTheme(border: OutlineInputBorder(), isDense: true),
    listTileTheme: const ListTileThemeData(contentPadding: EdgeInsets.symmetric(horizontal: 12), dense: true),
    tooltipTheme: const TooltipThemeData(waitDuration: Duration(milliseconds: 400)),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant.withValues(alpha: 0.6), space: 1),
  );
}

/// 格子来源的颜色：自动摘录灰蓝、大模型紫、手动绿。
Color statusColor(CellStatus s, ColorScheme cs) => switch (s) {
  CellStatus.auto => cs.secondary,
  CellStatus.llm => const Color(0xFF8E44AD),
  CellStatus.manual => const Color(0xFF2E7D32),
  CellStatus.empty => cs.outline,
};

String statusText(CellStatus s) => switch (s) {
  CellStatus.auto => '自动摘录',
  CellStatus.llm => '大模型',
  CellStatus.manual => '手动',
  CellStatus.empty => '空',
};

/// 分类色（按固定顺序给对比里的第 1、2、3… 篇文献，浅色和深色模式各一套，都核对过色盲可分辨）。
/// 第 9 篇起用中性灰，靠文字标签区分。
const _seriesLight = [
  Color(0xFF257DE0),
  Color(0xFFF47230),
  Color(0xFF00B894),
  Color(0xFFF2A600),
  Color(0xFFEE7FAC),
  Color(0xFF008A17),
  Color(0xFF6A4CE2),
  Color(0xFFEC4647),
];
const _seriesDark = [
  Color(0xFF338CED),
  Color(0xFFE76624),
  Color(0xFF00A888),
  Color(0xFFD28E05),
  Color(0xFFE24D8B),
  Color(0xFF0AAC23),
  Color(0xFF9887EF),
  Color(0xFFEB6263),
];

Color seriesColor(int i, [Brightness b = Brightness.light]) {
  if (i < 0 || i >= _seriesLight.length) return b == Brightness.dark ? const Color(0xFF8A8A8A) : const Color(0xFF9E9E9E);
  return b == Brightness.dark ? _seriesDark[i] : _seriesLight[i];
}

Color seriesColorOf(BuildContext context, int i) => seriesColor(i, Theme.of(context).brightness);
