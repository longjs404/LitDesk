import '../db.dart';
import '../glossary.dart';
import '../llm/client.dart';
import '../util.dart';
import 'analysis.dart';
import 'extract.dart';
import 'fill.dart';
import 'llm_tasks.dart';
import 'model.dart';
import 'store.dart';
import 'texts.dart';

typedef LlmRunner = Future<LlmReply> Function(String system, String user);
typedef DiscussionLookup = List<Map<String, dynamic>> Function(Paper p);

/// 对比工作台的业务层：新建、离线填表、分析、调用大模型。界面和测试都走这里。
class CompareService {
  CompareService(this.db, {this.discussions});

  final LitDb db;
  DiscussionLookup? discussions;
  Vocab? _vocab;
  OfflineFiller? _filler;
  final Map<String, PaperTexts> _texts = {};

  Vocab get vocab => _vocab ??= Vocab(db.db);
  OfflineFiller get filler => _filler ??= OfflineFiller(vocab);
  TermScanner get scanner => filler.scanner;

  /// 同步或改了词表之后调用，丢掉缓存。
  void invalidate() {
    _vocab = null;
    _filler = null;
    _texts.clear();
  }

  PaperTexts texts(Paper p) => _texts.putIfAbsent(p.uid, () => loadPaperTexts(db, p));

  List<Paper> papersOf(Comparison c) => papersByUids(db, c.uids);

  List<PaperTexts> textsOf(Comparison c) => [for (final p in papersOf(c)) texts(p)];

  Comparison create(String name, List<String> uids, List<Dimension> dims) {
    final c = Comparison(name: name, uids: [...uids], dims: dims);
    fillOffline(c);
    saveComparison(db, c);
    return c;
  }

  /// 离线填表。默认只填空格子和离线填的格子，不覆盖手动改过的和大模型填的。
  void fillOffline(Comparison c, {bool overwrite = false, Set<String>? keys, Set<String>? uids}) {
    for (final p in papersOf(c)) {
      if (uids != null && !uids.contains(p.uid)) continue;
      final t = texts(p);
      for (final d in c.dims) {
        if (keys != null && !keys.contains(d.key)) continue;
        final old = c.cellOrNull(p.uid, d.key);
        if (!overwrite && old != null && (old.status == CellStatus.manual || old.status == CellStatus.llm)) continue;
        c.cells.putIfAbsent(p.uid, () => {})[d.key] = filler.fill(t, d, discussions: discussions?.call(p) ?? const []);
      }
    }
  }

  void addPapers(Comparison c, List<String> uids) {
    final add = [for (final u in uids) if (!c.uids.contains(u)) u];
    c.uids.addAll(add);
    fillOffline(c, uids: add.toSet());
  }

  void removePaper(Comparison c, String uid) {
    c.uids.remove(uid);
    c.cells.remove(uid);
  }

  void addDim(Comparison c, Dimension d) {
    if (c.dims.any((x) => x.key == d.key)) return;
    c.dims.add(d);
    fillOffline(c, keys: {d.key});
  }

  void removeDim(Comparison c, String key) {
    c.dims.removeWhere((d) => d.key == key);
    for (final m in c.cells.values) {
      m.remove(key);
    }
  }

  void setCell(Comparison c, String uid, String key, String value) {
    final cell = c.cell(uid, key);
    if (cell.value == value) return;
    cell.value = value;
    cell.status = value.trim().isEmpty ? CellStatus.empty : CellStatus.manual;
    cell.verified = null;
  }

  TermMatrix terms(Comparison c, {Set<String>? kinds}) => termMatrix(textsOf(c), scanner, kinds: kinds);

  Map<String, PaperNumbers> numbers(Comparison c) => {for (final t in textsOf(c)) t.paper.uid: numbersOf(t)};

  KwicResult kwicOf(Comparison c, String query, {bool withPdf = true, bool? synonyms}) =>
      kwic(textsOf(c), query, vocab, withPdf: withPdf, synonyms: synonyms);

  // ------------------------------------------------------------------ 大模型
  LlmContext fillContext(Comparison c, {Set<String>? uids, int maxChars = 8000}) =>
      buildContext([for (final t in textsOf(c)) if (uids == null || uids.contains(t.paper.uid)) t], maxChars: maxChars);

  LlmPreview fillPreview(Comparison c, List<Dimension> dims, {Set<String>? uids, int maxChars = 8000}) {
    final ctx = fillContext(c, uids: uids, maxChars: maxChars);
    return previewOf(ctx, (p) => fillPrompt(dims, p!));
  }

  /// 逐篇让大模型补全所选栏目。已经手动改过的格子不覆盖。返回成功的篇数。
  Future<int> llmFill(
    Comparison c,
    List<Dimension> dims,
    LlmRunner run, {
    Set<String>? uids,
    int maxChars = 8000,
    void Function(int done, int total, String title)? progress,
    bool Function()? shouldStop,
  }) async {
    if (c.id != null) {
      saveComparison(db, c);
      snapshotComparison(db, c.id!, '大模型补全之前');
    }
    final ctx = fillContext(c, uids: uids, maxChars: maxChars);
    final todo = ctx.usable;
    var ok = 0;
    for (var i = 0; i < todo.length; i++) {
      if (shouldStop?.call() ?? false) break;
      final p = todo[i];
      progress?.call(i, todo.length, p.paper.title);
      try {
        final reply = await run(systemPrompt, fillPrompt(dims, p));
        final cells = parseFill(extractJson(reply.text), dims, p, '${reply.provider} ${reply.model}');
        for (final e in cells.entries) {
          final old = c.cellOrNull(p.paper.uid, e.key);
          if (old != null && old.status == CellStatus.manual) continue;
          // 模型说“原文未说明”时，保留离线摘录（如果有）
          if (e.value.status == CellStatus.empty && old != null && !old.isEmpty) {
            old.note = [old.note, '大模型：$notStated'].where((x) => x.isNotEmpty).join('；');
            continue;
          }
          c.cells.putIfAbsent(p.paper.uid, () => {})[e.key] = e.value;
        }
        ok++;
      } catch (e) {
        for (final d in dims) {
          c.cell(p.paper.uid, d.key).error = '$e';
        }
      }
      if (c.id != null) saveComparison(db, c);
    }
    progress?.call(todo.length, todo.length, '');
    return ok;
  }

  LlmContext synthesisContext(Comparison c, {int maxChars = 6000}) => buildContext(textsOf(c), maxChars: maxChars);

  LlmPreview synthesisPreview(Comparison c, {String focus = '', int maxChars = 6000}) {
    final ctx = synthesisContext(c, maxChars: maxChars);
    return previewOf(ctx, (_) => synthesisPrompt(ctx, c.dims, focus: focus), perPaper: false);
  }

  /// 让大模型归纳一致、分歧、各自独有和共同的不足，逐条核对后存进对比。
  Future<Map<String, dynamic>> llmSynthesis(Comparison c, LlmRunner run, {String focus = '', int maxChars = 6000}) async {
    final ctx = synthesisContext(c, maxChars: maxChars);
    if (ctx.usable.length < 2) throw LlmException('至少要有两篇能发送的文献才能归纳异同');
    final reply = await run(systemPrompt, synthesisPrompt(ctx, c.dims, focus: focus));
    final checked = checkSynthesis(extractJson(reply.text), ctx);
    final archived = archiveSynthesis(checked, ctx, '${reply.provider} ${reply.model}', focus);
    if (c.id != null) snapshotComparison(db, c.id!, '归纳之前');
    c.extra['synthesis'] = archived;
    if (c.id != null) saveComparison(db, c);
    return archived;
  }
}

/// 归纳结果里 P1、P2 对应的文献。
Map<String, String> synthesisPaperKeys(Map<String, dynamic> syn) => {for (final e in asMap(syn['papers']).entries) e.key: asStr(e.value)};
