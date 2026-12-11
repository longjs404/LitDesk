import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../core/compare/model.dart';
import '../../core/db.dart';
import '../common.dart';
import '../paper_detail.dart';
import '../theme.dart';
import 'controller.dart';
import 'dialogs.dart';
import 'grid.dart';

const _cellPad = 8.0;
const _footer = 18.0;
const _maxLines = 9;

double colWidthOf(Dimension d) => switch (d.key) {
  'period' => 150,
  'scale' => 170,
  'area' || 'data' => 220,
  'metrics' => 250,
  'question' || 'finding' || 'limit' || 'method' || 'novelty' || 'rn' => 270,
  'zh_abstract' || 'en_abstract' || 'summary' || 'results' || 'discussion' || 'background' || 'notes' => 340,
  _ => 240,
};

/// 对比表：行是文献、列是栏目（可以转置）。每格显示来源；点一格在右边看依据和修改。
class TableTab extends StatelessWidget {
  const TableTab({super.key, required this.ctl});

  final CompareController ctl;

  @override
  Widget build(BuildContext context) {
    final c = ctl.c;
    if (c.uids.isEmpty) {
      return EmptyHint(
        icon: Icons.playlist_add,
        title: '这个对比里还没有文献',
        action: FilledButton.icon(onPressed: () => addPapersDialog(context, ctl), icon: const Icon(Icons.add), label: const Text('添加文献')),
      );
    }
    if (c.dims.isEmpty) {
      return EmptyHint(
        icon: Icons.view_column_outlined,
        title: '还没有栏目',
        action: FilledButton.icon(onPressed: () => addDimDialog(context, ctl), icon: const Icon(Icons.add), label: const Text('添加栏目')),
      );
    }
    final th = Theme.of(context);
    final style = th.textTheme.bodySmall!.copyWith(fontSize: 12.5, height: 1.42);
    final scaler = MediaQuery.textScalerOf(context);
    double textH(String s, double width) {
      if (s.isEmpty) return 18;
      final tp = TextPainter(text: TextSpan(text: s, style: style), textDirection: TextDirection.ltr, maxLines: _maxLines, textScaler: scaler, ellipsis: '…')
        ..layout(maxWidth: max(40, width - 2 * _cellPad));
      return tp.height;
    }

    final t = ctl.transposed;
    final papers = ctl.papers;
    final dims = c.dims;
    // 行和列各是什么
    final nRows = t ? dims.length : papers.length;
    final nCols = t ? papers.length : dims.length;
    double colW(int i) => t ? 290 : colWidthOf(dims[i]);
    final heights = List<double>.generate(nRows, (r) {
      var h = t ? 64.0 : 86.0; // 行头需要的高度
      for (var col = 0; col < nCols; col++) {
        final uid = t ? papers[col].uid : papers[r].uid;
        final key = t ? dims[r].key : dims[col].key;
        final v = c.cellOrNull(uid, key)?.value ?? '';
        h = max(h, _cellPad * 2 + textH(v, colW(col)) + 4 + _footer);
      }
      return min(h, 300);
    });

    final grid = StickyGridFrame(
      ctl: ctl,
      rows: nRows,
      cols: nCols,
      colWidth: colW,
      rowHeight: (r) => heights[r],
      firstColWidth: t ? 170 : 230,
      header: (i) => t ? _PaperHeader(ctl: ctl, paper: papers[i], horizontal: true) : _DimHeader(ctl: ctl, dim: dims[i]),
      rowHeader: (r) => t ? _DimHeader(ctl: ctl, dim: dims[r], vertical: true) : _PaperHeader(ctl: ctl, paper: papers[r]),
      cell: (r, col) {
        final uid = t ? papers[col].uid : papers[r].uid;
        final key = t ? dims[r].key : dims[col].key;
        return _CellView(
          cell: c.cellOrNull(uid, key) ?? Cell(),
          style: style,
          selected: ctl.selected == (uid, key),
          onTap: () => ctl.select(uid, key),
        );
      },
    );
    return Row(
      children: [
        Expanded(child: grid),
        if (ctl.selected != null) ...[
          const VerticalDivider(width: 1),
          SizedBox(width: 400, child: CellPanel(key: ValueKey(ctl.selected), ctl: ctl, uid: ctl.selected!.$1, dimKey: ctl.selected!.$2)),
        ],
      ],
    );
  }
}

class StickyGridFrame extends StatelessWidget {
  const StickyGridFrame({
    super.key,
    required this.ctl,
    required this.rows,
    required this.cols,
    required this.colWidth,
    required this.rowHeight,
    required this.firstColWidth,
    required this.header,
    required this.rowHeader,
    required this.cell,
  });

  final CompareController ctl;
  final int rows, cols;
  final double Function(int) colWidth;
  final double Function(int) rowHeight;
  final double firstColWidth;
  final Widget Function(int) header;
  final Widget Function(int) rowHeader;
  final Widget Function(int, int) cell;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return StickyGrid(
      rows: rows,
      cols: cols,
      colWidth: colWidth,
      rowHeight: rowHeight,
      headerHeight: 52,
      firstColWidth: firstColWidth,
      corner: Container(
        color: cs.surfaceContainerHigh,
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          children: [
            Text(ctl.transposed ? '栏目 \\ 文献' : '文献 \\ 栏目', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            const Spacer(),
            IconButton(
              tooltip: ctl.transposed ? '行是文献、列是栏目' : '行是栏目、列是文献（转置）',
              icon: const Icon(Icons.swap_horiz, size: 18),
              onPressed: () => ctl.setTransposed(!ctl.transposed),
            ),
          ],
        ),
      ),
      header: header,
      rowHeader: rowHeader,
      cell: cell,
    );
  }
}

class _CellView extends StatelessWidget {
  const _CellView({required this.cell, required this.style, required this.selected, required this.onTap});

  final Cell cell;
  final TextStyle style;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final sc = statusColor(cell.status, cs);
    final bg = selected
        ? cs.primaryContainer.withValues(alpha: 0.55)
        : cell.status == CellStatus.manual
        ? const Color(0xFF2E7D32).withValues(alpha: 0.05)
        : cell.status == CellStatus.llm
        ? const Color(0xFF8E44AD).withValues(alpha: 0.04)
        : null;
    return Material(
      color: bg ?? Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            border: Border(
              right: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.7)),
              bottom: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.7)),
            ),
          ),
          padding: const EdgeInsets.all(_cellPad),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  cell.isEmpty ? (cell.error.isNotEmpty ? '出错了' : '—') : cell.value,
                  maxLines: _maxLines,
                  overflow: TextOverflow.ellipsis,
                  style: cell.isEmpty ? style.copyWith(color: cs.outline) : style,
                ),
              ),
              const SizedBox(height: 4),
              SizedBox(
                height: _footer,
                child: Row(
                  children: [
                    if (!cell.isEmpty) ...[
                      Container(width: 7, height: 7, decoration: BoxDecoration(color: sc, shape: BoxShape.circle)),
                      const SizedBox(width: 4),
                      Text(statusText(cell.status), style: TextStyle(fontSize: 10.5, color: sc)),
                    ],
                    if (cell.status == CellStatus.llm && cell.verified != null) ...[
                      const SizedBox(width: 6),
                      Tooltip(
                        message: cell.verified! ? '摘录在原文里核对到了' : '模型给的摘录在原文里没找到，请核实',
                        child: Icon(cell.verified! ? Icons.verified_outlined : Icons.report_gmailerrorred, size: 13, color: cell.verified! ? const Color(0xFF2E7D32) : const Color(0xFFE67E22)),
                      ),
                    ],
                    const Spacer(),
                    if (cell.evidence.isNotEmpty) Text('依据 ${cell.evidence.length}', style: TextStyle(fontSize: 10.5, color: cs.outline)),
                    if (cell.error.isNotEmpty) Tooltip(message: cell.error, child: Icon(Icons.error_outline, size: 13, color: cs.error)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PaperHeader extends StatelessWidget {
  const _PaperHeader({required this.ctl, required this.paper, this.horizontal = false});

  final CompareController ctl;
  final Paper paper;
  final bool horizontal;

  @override
  Widget build(BuildContext context) {
    final th = Theme.of(context);
    final cs = th.colorScheme;
    final i = ctl.indexOf(paper.uid);
    return Container(
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        border: Border(bottom: BorderSide(color: cs.outlineVariant), right: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.7))),
      ),
      padding: const EdgeInsets.fromLTRB(8, 6, 2, 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 6,
            height: horizontal ? 36 : 40,
            margin: const EdgeInsets.only(right: 6, top: 2),
            decoration: BoxDecoration(color: seriesColorOf(context, i), borderRadius: BorderRadius.circular(3)),
          ),
          Expanded(
            child: InkWell(
              onTap: () => showPaperDialog(context, paper.uid),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(paper.shortName, style: th.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700, color: cs.primary)),
                  Text(
                    paper.title,
                    maxLines: horizontal ? 1 : 3,
                    overflow: TextOverflow.ellipsis,
                    style: th.textTheme.bodySmall?.copyWith(height: 1.3),
                  ),
                ],
              ),
            ),
          ),
          MenuAnchor(
            builder: (context, m, _) => IconButton(
              iconSize: 16,
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.more_vert),
              onPressed: () => m.isOpen ? m.close() : m.open(),
            ),
            menuChildren: [
              MenuItemButton(leadingIcon: const Icon(Icons.article_outlined), onPressed: () => showPaperDialog(context, paper.uid), child: const Text('看这篇文献')),
              MenuItemButton(leadingIcon: const Icon(Icons.refresh), onPressed: () => ctl.refill(uids: {paper.uid}), child: const Text('这一篇重新自动提取')),
              MenuItemButton(leadingIcon: const Icon(Icons.arrow_upward), onPressed: () => ctl.movePaper(paper.uid, -1), child: Text(horizontal ? '左移' : '上移')),
              MenuItemButton(leadingIcon: const Icon(Icons.arrow_downward), onPressed: () => ctl.movePaper(paper.uid, 1), child: Text(horizontal ? '右移' : '下移')),
              MenuItemButton(leadingIcon: const Icon(Icons.remove_circle_outline), onPressed: () => ctl.removePaper(paper.uid), child: const Text('从对比中移除')),
            ],
          ),
        ],
      ),
    );
  }
}

class _DimHeader extends StatelessWidget {
  const _DimHeader({required this.ctl, required this.dim, this.vertical = false});

  final CompareController ctl;
  final Dimension dim;
  final bool vertical;

  @override
  Widget build(BuildContext context) {
    final th = Theme.of(context);
    final cs = th.colorScheme;
    final icon = switch (dim.kind) {
      DimKind.md => Icons.notes,
      DimKind.field => Icons.article_outlined,
      DimKind.smart => Icons.auto_awesome_outlined,
      DimKind.custom => Icons.edit_note,
      DimKind.discussion => Icons.forum_outlined,
    };
    final how = switch (dim.kind) {
      DimKind.md => '取自 md 要点',
      DimKind.field => '取自 EndNote 字段',
      DimKind.smart => '按术语表和规则提取',
      DimKind.custom => '自定义栏目：按栏目名找最相关的句子',
      DimKind.discussion => '取自 ResearchNote',
    };
    return Container(
      decoration: BoxDecoration(
        color: cs.surfaceContainerHigh,
        border: Border(right: BorderSide(color: cs.outlineVariant), bottom: vertical ? BorderSide(color: cs.outlineVariant) : BorderSide.none),
      ),
      padding: const EdgeInsets.fromLTRB(8, 4, 0, 4),
      child: Row(
        crossAxisAlignment: vertical ? CrossAxisAlignment.start : CrossAxisAlignment.center,
        children: [
          Icon(icon, size: 15, color: cs.secondary),
          const SizedBox(width: 6),
          Expanded(
            child: Tooltip(
              message: '${dim.hint.isEmpty ? dim.name : dim.hint}\n$how',
              child: Text(dim.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: th.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600)),
            ),
          ),
          MenuAnchor(
            builder: (context, m, _) => IconButton(
              iconSize: 16,
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.more_vert),
              onPressed: () => m.isOpen ? m.close() : m.open(),
            ),
            menuChildren: [
              MenuItemButton(leadingIcon: const Icon(Icons.edit_outlined), onPressed: () => renameDimDialog(context, ctl, dim), child: const Text('改名和说明')),
              MenuItemButton(leadingIcon: const Icon(Icons.refresh), onPressed: () => ctl.refill(keys: {dim.key}), child: const Text('这一栏重新自动提取')),
              MenuItemButton(leadingIcon: const Icon(Icons.auto_awesome), onPressed: () => llmFillDialog(context, ctl, only: {dim.key}), child: const Text('这一栏用大模型补全')),
              MenuItemButton(leadingIcon: Icon(vertical ? Icons.arrow_upward : Icons.arrow_back), onPressed: () => ctl.moveDim(dim.key, -1), child: Text(vertical ? '上移' : '左移')),
              MenuItemButton(leadingIcon: Icon(vertical ? Icons.arrow_downward : Icons.arrow_forward), onPressed: () => ctl.moveDim(dim.key, 1), child: Text(vertical ? '下移' : '右移')),
              MenuItemButton(leadingIcon: const Icon(Icons.delete_outline), onPressed: () => ctl.removeDim(dim.key), child: const Text('删除这一栏')),
            ],
          ),
        ],
      ),
    );
  }
}

/// 右侧：一格的完整内容、依据和修改。
class CellPanel extends StatefulWidget {
  const CellPanel({super.key, required this.ctl, required this.uid, required this.dimKey});

  final CompareController ctl;
  final String uid, dimKey;

  @override
  State<CellPanel> createState() => _CellPanelState();
}

class _CellPanelState extends State<CellPanel> {
  late final TextEditingController edit;

  Cell get cell => widget.ctl.c.cellOrNull(widget.uid, widget.dimKey) ?? Cell();

  @override
  void initState() {
    super.initState();
    edit = TextEditingController(text: cell.value);
  }

  @override
  void dispose() {
    edit.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ctl = widget.ctl;
    final th = Theme.of(context);
    final cs = th.colorScheme;
    final paper = ctl.paper(widget.uid);
    final dim = ctl.c.dims.where((d) => d.key == widget.dimKey).firstOrNull;
    if (paper == null || dim == null) return const SizedBox.shrink();
    final x = cell;
    final changed = edit.text != x.value;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          color: cs.surfaceContainerLow,
          padding: const EdgeInsets.fromLTRB(14, 8, 4, 8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(dim.name, style: th.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                    Text('${paper.shortName} · ${paper.title}', maxLines: 1, overflow: TextOverflow.ellipsis, style: th.textTheme.bodySmall),
                  ],
                ),
              ),
              IconButton(icon: const Icon(Icons.close), onPressed: ctl.clearSelection),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 20),
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  Pill(statusText(x.status), color: statusColor(x.status, cs)),
                  if (x.status == CellStatus.llm && x.verified != null)
                    Pill(x.verified! ? '摘录已核对' : '摘录没核对到', color: x.verified! ? const Color(0xFF2E7D32) : const Color(0xFFE67E22), icon: x.verified! ? Icons.verified_outlined : Icons.report_gmailerrorred),
                  if (x.model.isNotEmpty) Pill(x.model, icon: Icons.smart_toy_outlined, color: cs.outline),
                ],
              ),
              if (x.note.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(x.note, style: th.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant))),
              if (x.error.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text('出错：${x.error}', style: th.textTheme.bodySmall?.copyWith(color: cs.error))),
              const SizedBox(height: 10),
              TextField(
                controller: edit,
                minLines: 3,
                maxLines: 14,
                style: th.textTheme.bodyMedium?.copyWith(height: 1.45),
                decoration: const InputDecoration(hintText: '这一格的内容，可以直接改'),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  FilledButton(
                    onPressed: changed
                        ? () {
                            ctl.setCell(widget.uid, widget.dimKey, edit.text.trim());
                            setState(() {});
                          }
                        : null,
                    child: const Text('保存修改'),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: () {
                      ctl.refill(keys: {widget.dimKey}, uids: {widget.uid});
                      edit.text = cell.value;
                      setState(() {});
                    },
                    child: const Text('改回自动摘录'),
                  ),
                  const Spacer(),
                  IconButton(tooltip: '复制', icon: const Icon(Icons.copy, size: 18), onPressed: () => copyText(x.value)),
                ],
              ),
              SectionTitle('依据（${x.evidence.length}）'),
              if (x.evidence.isEmpty) Text('没有依据。手动填写的内容不需要依据；自动和大模型填写的格子都会列出出处。', style: th.textTheme.bodySmall),
              for (final e in x.evidence)
                Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: InkWell(
                    onTap: () => showPaperDialog(context, widget.uid, focusChunkId: e.chunkId, highlight: [if (e.quote.length <= 120) e.quote]),
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(child: Text(e.label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: cs.tertiary))),
                              if (e.verified != null) Icon(e.verified! ? Icons.check_circle_outline : Icons.help_outline, size: 15, color: e.verified! ? const Color(0xFF2E7D32) : const Color(0xFFE67E22)),
                              const SizedBox(width: 4),
                              Icon(Icons.open_in_new, size: 14, color: cs.outline),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(e.quote, style: th.textTheme.bodySmall?.copyWith(height: 1.45)),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
