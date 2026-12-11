import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import 'core/authors.dart';
import 'core/compare/export.dart';
import 'core/compare/model.dart';
import 'core/compare/service.dart';
import 'core/compare/store.dart';
import 'core/db.dart';
import 'core/glossary.dart';
import 'core/linkage.dart';
import 'core/llm/client.dart';
import 'core/llm/service.dart';
import 'core/paths.dart';
import 'core/plan.dart';
import 'core/reviewme.dart';
import 'core/secrets.dart';
import 'core/settings.dart';
import 'core/sync.dart';
import 'core/util.dart';
import 'core/wordlist/dictionary.dart';
import 'core/wordlist/lists.dart';
import 'core/wordlist/select.dart';
import 'local_model_manager.dart';
import 'platform/links.dart';
import 'ui/common.dart';
import 'version.dart';

/// 读内置术语表（assets/glossary/*.csv）。
Future<List<SeedTable>> loadBundledGlossary() async {
  final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
  final names = manifest.listAssets().where((a) => a.startsWith('assets/glossary/') && a.endsWith('.csv')).toList()..sort();
  return [for (final n in names) SeedTable(p.basenameWithoutExtension(n), await rootBundle.loadString(n))];
}

enum NavPage { library, search, compare, plan, stats, words, settings }

class SyncStatus {
  const SyncStatus({this.running = false, this.stage = '', this.done = 0, this.total = 0, this.detail = ''});

  final bool running;
  final String stage, detail;
  final int done, total;

  double? get fraction => total > 0 ? (done / total).clamp(0, 1).toDouble() : null;
}

class AppState extends ChangeNotifier {
  AppState._(this.paths, this.settings, this.secrets, this.db) {
    local = LocalModelManager(settings, p.join(paths.home, 'models'));
    llm = LlmService(settings, secrets, local: local);
    compare = CompareService(db, discussions: (p) => rn.discussionsOf(p));
  }

  final AppPaths paths;
  final Settings settings;
  final Secrets secrets;
  final LitDb db;
  late final LlmService llm;
  late final CompareService compare;
  late final LocalModelManager local;

  static Future<AppState> create({AppPaths? at}) async {
    final paths = at ?? await AppPaths.resolve();
    Pdfrx.cacheDirectoryPath = paths.pdfrxCacheDir;
    await pdfrxFlutterInitialize();
    final settings = Settings.load(paths.home);
    final db = LitDb.open(paths.dbPath);
    seedGlossary(db.db, await loadBundledGlossary());
    final s = AppState._(paths, settings, DeviceSecrets(paths.home), db);
    s.reloadPapers();
    s._loadRn();
    return s;
  }

  // ---------------------------------------------------------------- 导航
  NavPage page = NavPage.library;
  String? selectedUid;
  int? openComparisonId;
  String? openComparisonTab;
  String? pendingSearch;
  String? statsTab;
  String? openWordListId;

  void go(NavPage p) {
    page = p;
    notifyListeners();
  }

  void openPaper(String uid) {
    selectedUid = uid;
    page = NavPage.library;
    notifyListeners();
  }

  void openComparison(int? id, {String? tab}) {
    openComparisonId = id;
    openComparisonTab = tab;
    page = NavPage.compare;
    notifyListeners();
  }

  void openSearch(String q) {
    pendingSearch = q;
    page = NavPage.search;
    notifyListeners();
  }

  void openStats([String? tab]) {
    statsTab = tab;
    page = NavPage.stats;
    notifyListeners();
  }

  void openWordList(String? listId) {
    openWordListId = listId;
    page = NavPage.words;
    notifyListeners();
  }

  // ---------------------------------------------------------------- 文献
  List<Paper> papers = [];
  Map<String, Set<String>> attachmentKinds = {}; // uid → {md, pdf}
  Map<String, dynamic> libraryMeta = {};

  void reloadPapers() {
    papers = [for (final r in db.select("select * from papers where status='active' order by readnum desc, year desc, title")) Paper.fromRow(r)];
    attachmentKinds = {};
    for (final r in db.select('select paper_uid, kind from attachments where present=1')) {
      attachmentKinds.putIfAbsent(asStr(r['paper_uid']), () => {}).add(asStr(r['kind']));
    }
    libraryMeta = db.getMeta('library');
    compare.invalidate();
  }

  Paper? paper(String uid) {
    for (final x in papers) {
      if (x.uid == uid) return x;
    }
    final r = papersByUids(db, [uid]);
    return r.isEmpty ? null : r.first;
  }

  void setNoApi(String uid, bool v) {
    db.exec('update papers set no_api=? where uid=?', [v ? 1 : 0, uid]);
    reloadPapers();
    notifyListeners();
  }

  // ---------------------------------------------------------------- 对比篮
  final List<String> basket = [];

  bool inBasket(String uid) => basket.contains(uid);

  void toggleBasket(String uid) {
    basket.contains(uid) ? basket.remove(uid) : basket.add(uid);
    notifyListeners();
  }

  void addToBasket(Iterable<String> uids) {
    for (final u in uids) {
      if (!basket.contains(u)) basket.add(u);
    }
    notifyListeners();
  }

  void clearBasket() {
    basket.clear();
    notifyListeners();
  }

  // ---------------------------------------------------------------- 同步
  SyncStatus sync = const SyncStatus();
  String lastSyncError = '';
  Map<String, Object?> lastSyncStats = {};
  DateTime _lastNotify = DateTime(2000);

  bool get libraryConfigured => settings.librarySettings.enlPath.trim().isNotEmpty;
  bool get libraryExists => libraryConfigured && File(settings.librarySettings.enlPath).existsSync();

  Future<bool> runSync({bool full = false}) async {
    if (sync.running) return false;
    sync = const SyncStatus(running: true, stage: '准备');
    lastSyncError = '';
    notifyListeners();
    try {
      final s = Syncer(
        db,
        settings.librarySettings,
        snapshotPath: paths.snapshotPath,
        progress: (stage, done, total, [detail = '']) {
          sync = SyncStatus(running: true, stage: stage, done: done, total: total, detail: detail);
          final now = DateTime.now();
          if (now.difference(_lastNotify).inMilliseconds > 120) {
            _lastNotify = now;
            notifyListeners();
          }
        },
      );
      final r = await s.run(full: full);
      lastSyncStats = r.stats;
      syncPlanWithReadnum(db);
      reloadPapers();
      _afterSync(s);
      return true;
    } catch (e) {
      lastSyncError = '$e';
      return false;
    } finally {
      sync = const SyncStatus();
      notifyListeners();
    }
  }

  void _afterSync(Syncer s) {
    final h = hub;
    if (h == null) return;
    try {
      h.writeLibrary(db, enlPath: settings.librarySettings.enlPath);
      final today = dateKey(DateTime.now());
      final acts = <Activity>[];
      for (final (kind, uid) in s.events) {
        final x = paper(uid);
        if (x == null) continue;
        final ref = PaperRef.of(x);
        acts.add(Activity(
          id: kind == 'paper_read' ? 'read-$uid' : '$kind-$uid-$today',
          kind: kind,
          title: x.title,
          detail: kind == 'paper_read' ? 'ReadNum ${x.readnumRaw}' : '',
          refs: [ref],
          link: linkTo(linkAppId, 'paper', ref.linkParams),
        ));
      }
      if (acts.isNotEmpty) h.recordActivity(acts);
    } catch (e) {
      debugPrint('联动目录写入失败：$e');
    }
  }

  // ---------------------------------------------------------------- 联动
  RnIndex rn = RnIndex.empty;
  DateTime? _rnStamp;
  Timer? _timer;

  bool get linkageEnabled => settings.linkage['enabled'] != false;
  String get linkHubDir => asStr(settings.linkage['dir']).trim().isEmpty ? defaultLinkHubDir() : asStr(settings.linkage['dir']).trim();
  LinkHub? get hub => linkageEnabled ? LinkHub(linkHubDir) : null;

  bool canSend(String app, String kind) {
    final h = hub;
    return h != null && h.accepts(app, kind);
  }

  void _loadRn() {
    final h = hub;
    if (h == null) {
      rn = RnIndex.empty;
      return;
    }
    final f = File(p.join(h.dir, 'researchnote', 'papers.json'));
    final stamp = f.existsSync() ? f.lastModifiedSync() : null;
    if (stamp == _rnStamp) return;
    _rnStamp = stamp;
    rn = h.researchNote();
    compare.invalidate();
  }

  Future<void> startBackground() async {
    final h = hub;
    if (h != null) {
      try {
        h.register(appVersion);
      } catch (e) {
        debugPrint('联动目录登记失败：$e');
      }
    }
    if (Platform.isWindows && settings.linkage['register_links'] != false) registerUrlScheme();
    local.maybeAutoInstall();
    _timer = Timer.periodic(const Duration(seconds: 60), (_) => tick());
    tick();
    if (settings.library['auto_sync'] != false && libraryExists) await runSync();
  }

  /// 每分钟：看 ResearchNote 的讨论记录有没有更新，处理收件箱。
  void tick() {
    final old = rn;
    _loadRn();
    final h = hub;
    if (h != null) {
      for (final it in h.pending()) {
        if (it.kind == 'paper') {
          final r = it.refs.isEmpty ? null : it.refs.first;
          final uid = r == null ? null : findPaperUid(db, doi: r.doi, enlId: r.enlId, title: r.title);
          if (uid == null) {
            h.failed(it, '文献库里没有找到这篇文献');
            toast('${linkAppNames[it.from] ?? it.from} 发来的文献在文献库里没找到：${it.title}', error: true);
          } else {
            h.done(it);
            openPaper(uid);
            toast('已打开 ${linkAppNames[it.from] ?? it.from} 发来的文献');
          }
        } else {
          h.failed(it, 'LitDesk 不接收 ${it.kind} 类条目');
        }
      }
    }
    if (!identical(old, rn)) notifyListeners();
  }

  /// 处理 litdesk:// 链接。
  void handleLink(String url) {
    final r = parseLink(url);
    if (r == null) return;
    switch (r.action) {
      case 'paper':
        final uid = findPaperUid(db, doi: r.params['doi'] ?? '', enlId: r.enlId, title: r.params['title'] ?? '');
        uid == null ? toast('文献库里没有找到链接里的文献', error: true) : openPaper(uid);
      case 'compare':
        final id = int.tryParse(r.params['id'] ?? '');
        if (id != null && loadComparison(db, id) != null) {
          openComparison(id, tab: r.params['tab']);
        } else {
          toast('没有找到这个对比', error: true);
        }
      case 'search':
        openSearch(r.params['q'] ?? '');
      case 'plan':
        go(NavPage.plan);
      case 'stats':
        openStats(r.params['tab']);
      case 'words':
        openWordList(r.params['list']);
      default:
        toast('不认识的链接：$url', error: true);
    }
  }

  /// 对比有变化：更新联动目录里的对比清单和今天的活动。
  void comparisonChanged(Comparison c) {
    final h = hub;
    if (h == null || c.id == null) return;
    try {
      h.writeComparisons(db);
      h.recordActivity([
        Activity(
          id: 'cmp-${c.id}-${dateKey(DateTime.now())}',
          kind: 'comparison',
          title: c.name,
          detail: '${c.uids.length} 篇文献，${c.dims.length} 个栏目',
          refs: [for (final x in papersByUids(db, c.uids).take(12)) PaperRef.of(x)],
          link: linkTo(linkAppId, 'compare', {'id': '${c.id}'}),
        ),
      ]);
    } catch (e) {
      debugPrint('联动目录写入失败：$e');
    }
  }

  String sendComparisonToResearchNote(Comparison c) {
    final papers = papersByUids(db, c.uids);
    return hub!.send(
      to: 'researchnote',
      kind: 'comparison',
      title: c.name,
      text: comparisonMarkdown(c, papers),
      refs: [for (final x in papers) PaperRef.of(x)],
      link: linkTo(linkAppId, 'compare', {'id': '${c.id}'}),
      extra: {'compare_id': c.id, 'summary': comparisonSummary(c)},
    );
  }

  String sendToReview(String title, String text, {List<PaperRef> refs = const [], String link = ''}) => hub!.send(
    to: 'reviewme',
    kind: 'review_note',
    title: title,
    text: text,
    refs: refs,
    link: link,
    extra: {'date': dateKey(DateTime.now()), 'period': 'day'},
  );

  String sendSentence(String sentence, Paper paper, {String section = '', String note = ''}) {
    final ref = PaperRef.of(paper);
    return hub!.send(
      to: 'hydrospeak',
      kind: 'sentence',
      title: paper.title,
      text: sentence,
      refs: [ref],
      link: linkTo(linkAppId, 'paper', ref.linkParams),
      extra: {'section': section, 'note': note},
    );
  }

  /// 一个问题发到 ResearchNote 的待问（下次和这个人开会时会带出来）。
  String sendQuestion(String question, {String person = '', List<PaperRef> refs = const [], String link = '', String note = ''}) => hub!.send(
    to: 'researchnote',
    kind: 'question',
    title: question,
    text: note,
    refs: refs,
    link: link,
    extra: {'person': person},
  );

  /// 阅读计划的一项发给 ReviewMe 成为待办（先进 ReviewMe 的收件箱，确认后加入计划）。
  String sendPlanTask(PlanItem it, {String period = 'week', String goal = ''}) {
    final x = paper(it.uid);
    final ref = x == null ? null : PaperRef.of(x);
    final out = hub!.send(
      to: 'reviewme',
      kind: 'task',
      title: '读：${it.shortName} ${clip(it.title, 40)}',
      text: [if (it.note.isNotEmpty) it.note, if (x != null) x.tempCitation].join('\n'),
      refs: [?ref],
      link: ref == null ? '' : linkTo(linkAppId, 'paper', ref.linkParams),
      extra: {'due': it.due, 'period': period, 'goal': goal},
    );
    markPlanSent(db, it.id);
    notifyListeners();
    return out;
  }

  ReviewMePlan? get reviewmePlan => ReviewMePlan.read(hub);

  // ---------------------------------------------------------------- 作者
  /// 人工指定或恢复自动识别（names 为 null）一篇文献的通讯作者。
  Future<void> setPaperCorr(String uid, List<String>? names) async {
    setManualCorr(db, uid, names);
    if (names == null) await detectCorr(db, uids: [uid]);
    notifyListeners();
  }

  // ---------------------------------------------------------------- 生词表
  WordResources? _words;
  Future<WordResources>? _wordsLoading;

  /// 词典（约 2 MB，压缩）和术语表第一次用到时才读。
  Future<WordResources> wordResources() async {
    if (_words != null) return _words!;
    _wordsLoading ??= () async {
      final bytes = (await rootBundle.load('assets/wordlist/dict_en_zh.tsv.gz')).buffer.asUint8List();
      final dic = await OfflineDictionary.fromGzip(bytes);
      final gl = parseGlossaryJson(await rootBundle.loadString('assets/wordlist/glossary.json'));
      return _words = WordResources(dic, gl);
    }();
    return _wordsLoading!;
  }

  HydroWords get hydroWords => HydroWords.read(hub);

  List<String> sendWords(WordList w, {List<WordItem>? only}) {
    final out = sendWordList(hub!, db, w, only: only);
    notifyListeners();
    return out;
  }

  // ---------------------------------------------------------------- 大模型
  LlmRunner get llmRunner => (system, user) => llm.run(system, user);

  Future<LlmReply> ask(String system, String user) => llm.run(system, user);

  // ---------------------------------------------------------------- 设置
  String get themeMode => asStr(asMap(settings.data['ui'])['theme_mode']);

  void setSetting(String section, String key, Object? value) {
    settings.setIn(section, key, value);
    settings.save();
    if (section == 'linkage') {
      _rnStamp = null;
      _loadRn();
      if (key == 'dir' || key == 'enabled') hub?.register(appVersion);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    local.dispose();
    db.close();
    super.dispose();
  }
}
