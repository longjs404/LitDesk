import 'package:material_ui/material_ui.dart';

/// 表头和第一列都固定的表格：横向滚动时第一列不动，纵向滚动时表头不动。行高由调用方按内容算好。
class StickyGrid extends StatefulWidget {
  const StickyGrid({
    super.key,
    required this.rows,
    required this.cols,
    required this.colWidth,
    required this.rowHeight,
    required this.headerHeight,
    required this.firstColWidth,
    required this.corner,
    required this.header,
    required this.rowHeader,
    required this.cell,
  });

  final int rows, cols;
  final double Function(int c) colWidth;
  final double Function(int r) rowHeight;
  final double headerHeight, firstColWidth;
  final Widget corner;
  final Widget Function(int c) header;
  final Widget Function(int r) rowHeader;
  final Widget Function(int r, int c) cell;

  @override
  State<StickyGrid> createState() => _StickyGridState();
}

class _StickyGridState extends State<StickyGrid> {
  final hHead = ScrollController(), hBody = ScrollController(), vFirst = ScrollController(), vBody = ScrollController();
  bool _syncing = false;

  @override
  void initState() {
    super.initState();
    hBody.addListener(() => _sync(hBody, hHead));
    hHead.addListener(() => _sync(hHead, hBody));
    vBody.addListener(() => _sync(vBody, vFirst));
    vFirst.addListener(() => _sync(vFirst, vBody));
  }

  void _sync(ScrollController from, ScrollController to) {
    if (_syncing || !from.hasClients || !to.hasClients) return;
    final target = from.offset.clamp(0.0, to.position.maxScrollExtent);
    if ((to.offset - target).abs() < 0.5) return;
    _syncing = true;
    to.jumpTo(target);
    _syncing = false;
  }

  @override
  void dispose() {
    for (final c in [hHead, hBody, vFirst, vBody]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final w = widget;
    var total = 0.0;
    for (var c = 0; c < w.cols; c++) {
      total += w.colWidth(c);
    }
    final noBars = ScrollConfiguration.of(context).copyWith(scrollbars: false);
    final line = Theme.of(context).colorScheme.outlineVariant;
    return Column(
      children: [
        SizedBox(
          height: w.headerHeight,
          child: Row(
            children: [
              Container(
                width: w.firstColWidth,
                decoration: BoxDecoration(border: Border(right: BorderSide(color: line))),
                child: w.corner,
              ),
              Expanded(
                child: ScrollConfiguration(
                  behavior: noBars,
                  child: SingleChildScrollView(
                    controller: hHead,
                    scrollDirection: Axis.horizontal,
                    child: Row(children: [for (var c = 0; c < w.cols; c++) SizedBox(width: w.colWidth(c), height: w.headerHeight, child: w.header(c))]),
                  ),
                ),
              ),
            ],
          ),
        ),
        Divider(height: 1, thickness: 1, color: line),
        Expanded(
          child: Row(
            children: [
              Container(
                width: w.firstColWidth,
                decoration: BoxDecoration(border: Border(right: BorderSide(color: line))),
                child: ScrollConfiguration(
                  behavior: noBars,
                  child: ListView.builder(
                    controller: vFirst,
                    itemCount: w.rows,
                    itemBuilder: (_, r) => SizedBox(height: w.rowHeight(r), child: w.rowHeader(r)),
                  ),
                ),
              ),
              Expanded(
                child: Scrollbar(
                  controller: vBody,
                  thumbVisibility: true,
                  notificationPredicate: (n) => n.depth == 1 && n.metrics.axis == Axis.vertical,
                  child: Scrollbar(
                    controller: hBody,
                    thumbVisibility: true,
                    notificationPredicate: (n) => n.depth == 0 && n.metrics.axis == Axis.horizontal,
                    child: ScrollConfiguration(
                      behavior: noBars,
                      child: SingleChildScrollView(
                        controller: hBody,
                        scrollDirection: Axis.horizontal,
                        child: SizedBox(
                          width: total,
                          child: ListView.builder(
                            controller: vBody,
                            itemCount: w.rows,
                            itemBuilder: (_, r) => SizedBox(
                              height: w.rowHeight(r),
                              child: Row(children: [for (var c = 0; c < w.cols; c++) SizedBox(width: w.colWidth(c), child: w.cell(r, c))]),
                            ),
                          ),
                        ),
                      ),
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
