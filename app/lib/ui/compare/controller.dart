import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../core/compare/analysis.dart';
import '../../core/compare/model.dart';
import '../../core/compare/service.dart';
import '../../core/compare/store.dart';
import '../../core/db.dart';
import '../../core/util.dart';

/// 一个打开着的对比：改动后自动保存，术语和数值按需重算。
class CompareController extends ChangeNotifier {
  CompareController(this.app, this.c) {
    _refreshPapers();
  }

  final AppState app;
  Comparison c;
  List<Paper> papers = [];
  (String, String)? selected; // (uid, 栏目 key)
  bool busy = false;

  CompareService get svc => app.compare;
  Map<String, dynamic> get view => c.extra.putIfAbsent('view', () => <String, dynamic>{}) as Map<String, dynamic>;
  bool get transposed => view['transposed'] == true;

  TermMatrix? _terms;
  Map<String, PaperNumbers>? _numbers;
  Timer? _linkTimer;

  TermMatrix get terms => _terms ??= svc.terms(c);
  Map<String, PaperNumbers> get numbers => _numbers ??= svc.numbers(c);

  Paper? paper(String uid) => papers.where((p) => p.uid == uid).firstOrNull;
  int indexOf(String uid) => c.uids.indexOf(uid);

  void _refreshPapers() {
    final by = {for (final p in papersByUids(app.db, c.uids)) p.uid: p};
    c.uids = [for (final u in c.uids) if (by.containsKey(u)) u];
    papers = [for (final u in c.uids) by[u]!];
  }

  /// 数据有变化：保存、清掉缓存、通知界面，稍后更新联动目录。
  void changed({bool data = true}) {
    if (data) {
      _terms = null;
      _numbers = null;
      _refreshPapers();
    }
    saveComparison(app.db, c);
    notifyListeners();
    _linkTimer?.cancel();
    _linkTimer = Timer(const Duration(seconds: 3), () => app.comparisonChanged(c));
  }

  void reload() {
    final fresh = loadComparison(app.db, c.id!);
    if (fresh != null) c = fresh;
    selected = null;
    changed();
  }

  void select(String uid, String key) {
    selected = (uid, key);
    notifyListeners();
  }

  void clearSelection() {
    selected = null;
    notifyListeners();
  }

  void setTransposed(bool v) {
    view['transposed'] = v;
    changed(data: false);
  }

  void rename(String name) {
    if (name.trim().isEmpty) return;
    c.name = name.trim();
    changed(data: false);
  }

  void addPapers(List<String> uids) {
    svc.addPapers(c, uids);
    changed();
  }

  void removePaper(String uid) {
    snapshotComparison(app.db, c.id!, '移除文献之前');
    svc.removePaper(c, uid);
    if (selected?.$1 == uid) selected = null;
    changed();
  }

  void addDim(Dimension d) {
    svc.addDim(c, d);
    changed();
  }

  void removeDim(String key) {
    snapshotComparison(app.db, c.id!, '删除栏目之前');
    svc.removeDim(c, key);
    if (selected?.$2 == key) selected = null;
    changed();
  }

  void moveDim(String key, int delta) {
    final i = c.dims.indexWhere((d) => d.key == key);
    final j = i + delta;
    if (i < 0 || j < 0 || j >= c.dims.length) return;
    final d = c.dims.removeAt(i);
    c.dims.insert(j, d);
    changed(data: false);
  }

  void renameDim(String key, String name, String hint) {
    final d = c.dims.firstWhere((d) => d.key == key);
    d.name = name.trim().isEmpty ? d.name : name.trim();
    d.hint = hint.trim();
    changed(data: false);
  }

  void movePaper(String uid, int delta) {
    final i = c.uids.indexOf(uid);
    final j = i + delta;
    if (i < 0 || j < 0 || j >= c.uids.length) return;
    c.uids.removeAt(i);
    c.uids.insert(j, uid);
    changed();
  }

  void setCell(String uid, String key, String value) {
    svc.setCell(c, uid, key, value);
    changed(data: false);
  }

  /// 重新自动提取（覆盖大模型和手动的内容之前先存快照）。
  void refill({Set<String>? keys, Set<String>? uids}) {
    snapshotComparison(app.db, c.id!, '重新自动提取之前');
    svc.fillOffline(c, overwrite: true, keys: keys, uids: uids);
    changed();
  }

  void applyTemplate(String name) {
    for (final k in dimTemplates[name] ?? const <String>[]) {
      if (!c.dims.any((d) => d.key == k)) svc.addDim(c, presetDim(k));
    }
    changed();
  }

  void setNote(String note) {
    if (c.note == note) return;
    c.note = note;
    changed(data: false);
  }

  int countStatus(CellStatus s) {
    var n = 0;
    for (final u in c.uids) {
      for (final d in c.dims) {
        if ((c.cellOrNull(u, d.key)?.status ?? CellStatus.empty) == s) n++;
      }
    }
    return n;
  }

  int get unverified {
    var n = 0;
    for (final u in c.uids) {
      for (final d in c.dims) {
        final x = c.cellOrNull(u, d.key);
        if (x != null && x.status == CellStatus.llm && x.verified == false) n++;
      }
    }
    return n;
  }

  String paperLabel(String uid) => paper(uid)?.shortName ?? uid;

  @override
  void dispose() {
    if (_linkTimer?.isActive ?? false) {
      _linkTimer!.cancel();
      app.comparisonChanged(c);
    }
    super.dispose();
  }
}

String shortDate(String iso) => iso.length >= 16 ? iso.substring(0, 16).replaceFirst('T', ' ') : iso;

String ago(String iso) {
  final t = DateTime.tryParse(iso);
  if (t == null) return iso;
  final d = DateTime.now().difference(t.toLocal());
  if (d.inMinutes < 1) return '刚刚';
  if (d.inHours < 1) return '${d.inMinutes} 分钟前';
  if (d.inDays < 1) return '${d.inHours} 小时前';
  if (d.inDays < 30) return '${d.inDays} 天前';
  return shortDate(iso).substring(0, 10);
}

String plainOneLine(String s) => clip(s.replaceAll(RegExp(r'\s+'), ' '), 200);
