import 'db.dart';
import 'linkage.dart';
import 'util.dart';

/// 阅读计划：把要读的文献排进清单，记下状态、优先级和截止日期。
///
/// 状态：待读 → 在读 → 已读，或搁置。看板和列表用的是同一份数据。
/// 阅读计划只存在 LitDesk 里，不改 EndNote（ReadNum 仍由你在 EndNote 里编号）。
/// 每一项可以发给 ReviewMe 成为本周待办（收件箱 task 条目），读完后在 ReviewMe 里勾掉。

const planStatuses = ['待读', '在读', '已读', '搁置'];
const planPriorities = {1: '高', 2: '中', 3: '低'};
const defaultPlanList = '待读清单';

class PlanList {
  PlanList(this.id, this.name, this.count, this.todo, this.doing, this.done);

  final int id;
  final String name;
  final int count, todo, doing, done;
}

class PlanItem {
  PlanItem.fromRow(Map<String, Object?> r, {DateTime? today})
    : id = r['id'] as int,
      listId = r['list_id'] as int,
      listName = asStr(r['list_name']),
      uid = asStr(r['paper_uid']),
      status = asStr(r['status']),
      priority = asInt(r['priority']) ?? 2,
      due = asStr(r['due']),
      note = asStr(r['note']),
      ord = asInt(r['ord']) ?? 0,
      added = asStr(r['added']),
      started = asStr(r['started']),
      finished = asStr(r['finished']),
      reviewmeSent = asStr(r['reviewme_sent']),
      title = asStr(r['title']),
      year = asInt(r['year']),
      readnum = asStr(r['readnum_raw']),
      firstAuthor = asStr(r['first_author']),
      journal = asStr(r['journal']),
      hasPdf = r['pdf_att'] != null,
      hasMd = r['md_att'] != null,
      _today = dateKey(today ?? DateTime.now());

  final int id, listId, priority, ord;
  final String listName, uid, status, due, note, added, started, finished, reviewmeSent;
  final String title, readnum, firstAuthor, journal;
  final int? year;
  final bool hasPdf, hasMd;
  final String _today;

  bool get open => status == '待读' || status == '在读';

  bool get overdue => due.isNotEmpty && due.compareTo(_today) < 0 && open;

  bool get dueToday => due == _today;

  String get priorityName => planPriorities[priority] ?? '中';

  String get shortName {
    final s = surnameOf(firstAuthor);
    final parts = [if (s.isNotEmpty) s, if (year != null) '$year'];
    return parts.isEmpty ? clip(title, 20) : parts.join(' ');
  }
}

int ensureDefaultList(LitDb db) {
  final r = db.select('select id from plan_lists order by ord, id limit 1');
  if (r.isNotEmpty) return r.first['id'] as int;
  db.exec('insert or ignore into plan_lists(name, ord, created) values(?, 0, ?)', [defaultPlanList, nowIso()]);
  return db.select('select id from plan_lists order by ord, id limit 1').first['id'] as int;
}

List<PlanList> planLists(LitDb db) {
  ensureDefaultList(db);
  return [
    for (final r in db.select(
      "select l.id, l.name, count(i.id) n, sum(i.status='待读') todo, sum(i.status='在读') doing, sum(i.status='已读') done "
      "from plan_lists l left join plan_items i on i.list_id=l.id and i.paper_uid in (select uid from papers where status='active') "
      'group by l.id order by l.ord, l.id',
    ))
      PlanList(r['id'] as int, asStr(r['name']), asInt(r['n']) ?? 0, asInt(r['todo']) ?? 0, asInt(r['doing']) ?? 0, asInt(r['done']) ?? 0),
  ];
}

int createPlanList(LitDb db, String name) {
  ensureDefaultList(db); // 第一个清单总是默认清单，新建的排在后面
  final n = name.trim();
  if (n.isEmpty) throw ArgumentError('请填写清单名称');
  if (db.select('select 1 from plan_lists where name=?', [n]).isNotEmpty) throw ArgumentError('已经有同名的清单');
  final ord = db.select('select coalesce(max(ord), 0) + 1 o from plan_lists').first['o'] as int;
  db.exec('insert into plan_lists(name, ord, created) values(?,?,?)', [n.length > 60 ? n.substring(0, 60) : n, ord, nowIso()]);
  return db.db.lastInsertRowId;
}

void renamePlanList(LitDb db, int id, String name) {
  final n = name.trim();
  if (n.isEmpty) throw ArgumentError('清单名称不能为空');
  if (db.select('select 1 from plan_lists where name=? and id!=?', [n, id]).isNotEmpty) throw ArgumentError('已经有同名的清单');
  db.exec('update plan_lists set name=? where id=?', [n, id]);
}

void deletePlanList(LitDb db, int id) {
  db.tx(() {
    db.exec('delete from plan_items where list_id=?', [id]);
    db.exec('delete from plan_lists where id=?', [id]);
  });
  ensureDefaultList(db);
}

const _itemSql =
    'select i.*, l.name list_name, p.title, p.year, p.readnum_raw, p.first_author, p.journal, '
    "(select id from attachments a where a.paper_uid=p.uid and a.kind='pdf' and a.present=1 order by pos limit 1) pdf_att, "
    "(select id from attachments a where a.paper_uid=p.uid and a.kind='md' and a.present=1 order by pos limit 1) md_att "
    "from plan_items i join plan_lists l on l.id=i.list_id join papers p on p.uid=i.paper_uid where p.status='active'";

List<PlanItem> planItems(LitDb db, {int? listId, String status = '', DateTime? today}) {
  var sql = _itemSql;
  final args = <Object?>[];
  if (listId != null) {
    sql += ' and i.list_id=?';
    args.add(listId);
  }
  if (planStatuses.contains(status)) {
    sql += ' and i.status=?';
    args.add(status);
  }
  sql += " order by i.status, i.ord, i.priority, case when i.due='' then 1 else 0 end, i.due, i.id";
  return [for (final r in db.select(sql, args)) PlanItem.fromRow(r, today: today)];
}

PlanItem? planItem(LitDb db, int id) {
  final r = db.select('$_itemSql and i.id=?', [id]);
  return r.isEmpty ? null : PlanItem.fromRow(r.first);
}

List<PlanItem> planItemsForPaper(LitDb db, String uid) => [
  for (final r in db.select('$_itemSql and i.paper_uid=? order by l.ord', [uid])) PlanItem.fromRow(r),
];

String normDate(String s) {
  final t = s.trim();
  if (t.isEmpty) return '';
  final d = DateTime.tryParse(t.length >= 10 ? t.substring(0, 10) : t);
  if (d == null) throw ArgumentError('日期格式应为 2026-12-01');
  return dateKey(d);
}

/// 加入清单，返回 (加入篇数, 已在清单里跳过的篇数)。
(int, int) addToPlan(LitDb db, List<String> uids, {int? listId, String status = '待读', int priority = 2, String due = '', String note = ''}) {
  final lid = listId ?? ensureDefaultList(db);
  if (db.select('select 1 from plan_lists where id=?', [lid]).isEmpty) throw ArgumentError('清单不存在');
  final st = planStatuses.contains(status) ? status : '待读';
  final d = normDate(due);
  var added = 0, skipped = 0;
  db.tx(() {
    var base = db.select('select coalesce(max(ord), 0) o from plan_items where list_id=? and status=?', [lid, st]).first['o'] as int;
    for (final uid in uids.toSet()) {
      if (db.select('select 1 from papers where uid=?', [uid]).isEmpty) continue;
      if (db.select('select 1 from plan_items where list_id=? and paper_uid=?', [lid, uid]).isNotEmpty) {
        skipped++;
        continue;
      }
      base++;
      db.exec(
        'insert into plan_items(list_id, paper_uid, status, priority, due, note, ord, added, started) values(?,?,?,?,?,?,?,?,?)',
        [lid, uid, st, priority.clamp(1, 3), d, note.length > 1000 ? note.substring(0, 1000) : note, base, nowIso(), st == '在读' ? nowIso() : ''],
      );
      added++;
    }
  });
  return (added, skipped);
}

void updatePlanItem(LitDb db, int id, {String? status, int? priority, String? due, String? note, int? listId}) {
  final r = db.select('select * from plan_items where id=?', [id]);
  if (r.isEmpty) throw ArgumentError('没有这一项');
  final cur = r.first;
  final sets = <String>[];
  final args = <Object?>[];
  if (status != null && planStatuses.contains(status) && status != cur['status']) {
    sets.add('status=?');
    args.add(status);
    if (status == '在读' && asStr(cur['started']).isEmpty) {
      sets.add('started=?');
      args.add(nowIso());
    }
    if (status == '已读') {
      sets.add('finished=?');
      args.add(nowIso());
    }
  }
  if (priority != null && planPriorities.containsKey(priority)) {
    sets.add('priority=?');
    args.add(priority);
  }
  if (due != null) {
    sets.add('due=?');
    args.add(normDate(due));
  }
  if (note != null) {
    sets.add('note=?');
    args.add(note.length > 1000 ? note.substring(0, 1000) : note);
  }
  if (listId != null && listId != cur['list_id']) {
    if (db.select('select 1 from plan_items where list_id=? and paper_uid=?', [listId, cur['paper_uid']]).isNotEmpty) {
      throw ArgumentError('目标清单里已经有这篇文献');
    }
    sets.add('list_id=?');
    args.add(listId);
  }
  if (sets.isEmpty) return;
  db.exec('update plan_items set ${sets.join(', ')} where id=?', [...args, id]);
}

/// 看板拖动：放到 status 列、beforeId 这一项的前面（没有就放到最后）。
void movePlanItem(LitDb db, int id, String status, {int? beforeId}) {
  final r = db.select('select list_id from plan_items where id=?', [id]);
  if (r.isEmpty) throw ArgumentError('没有这一项');
  final col = [
    for (final x in db.select('select id from plan_items where list_id=? and status=? and id!=? order by ord, id', [r.first['list_id'], status, id]))
      x['id'] as int,
  ];
  final pos = beforeId != null && col.contains(beforeId) ? col.indexOf(beforeId) : col.length;
  col.insert(pos, id);
  db.tx(() {
    for (var k = 0; k < col.length; k++) {
      db.exec('update plan_items set ord=? where id=?', [k + 1, col[k]]);
    }
  });
  updatePlanItem(db, id, status: status);
}

void removePlanItem(LitDb db, int id) => db.exec('delete from plan_items where id=?', [id]);

void markPlanSent(LitDb db, int id) => db.exec('update plan_items set reviewme_sent=? where id=?', [nowIso(), id]);

/// 首页用：在读的、过期和最近到期的、高优先级的待读。
List<PlanItem> planAgenda(LitDb db, {int limit = 12, DateTime? today}) {
  final rows = [for (final r in db.select("$_itemSql and i.status in ('在读','待读')")) PlanItem.fromRow(r, today: today)];
  int cmp(PlanItem a, PlanItem b) {
    int b2i(bool v) => v ? 0 : 1;
    final keys = [
      (b2i(a.status == '在读'), b2i(b.status == '在读')),
      (b2i(a.overdue), b2i(b.overdue)),
      (a.due.isEmpty ? 1 : 0, b.due.isEmpty ? 1 : 0),
    ];
    for (final (x, y) in keys) {
      if (x != y) return x - y;
    }
    final d = (a.due.isEmpty ? '9999' : a.due).compareTo(b.due.isEmpty ? '9999' : b.due);
    if (d != 0) return d;
    if (a.priority != b.priority) return a.priority - b.priority;
    return a.ord - b.ord;
  }

  rows.sort(cmp);
  return rows.take(limit).toList();
}

/// 已读的文献同步后自动标为“已读”（EndNote 里给了 ReadNum）。返回改动的项数。
int syncPlanWithReadnum(LitDb db) {
  final ids = [
    for (final r in db.select(
      "select i.id from plan_items i join papers p on p.uid=i.paper_uid where p.readnum is not null and i.status in ('待读','在读')",
    ))
      r['id'] as int,
  ];
  for (final id in ids) {
    updatePlanItem(db, id, status: '已读');
  }
  return ids.length;
}

/// 一项发给 ReviewMe 成为待办（收件箱 task 条目），记下发送时间。返回收件箱文件路径。
String sendPlanTaskTo(LinkHub hub, LitDb db, PlanItem it, {String period = 'week', String goal = ''}) {
  final found = papersByUids(db, [it.uid]);
  final x = found.isEmpty ? null : found.first;
  final ref = x == null ? null : PaperRef.of(x);
  final out = hub.send(
    to: 'reviewme',
    kind: 'task',
    title: '读：${it.shortName} ${clip(it.title, 40)}',
    text: [if (it.note.isNotEmpty) it.note, if (x != null) x.tempCitation].join('\n'),
    refs: [?ref],
    link: ref == null ? '' : linkTo(linkAppId, 'paper', ref.linkParams),
    extra: {'due': it.due, 'period': const {'day', 'week', 'month'}.contains(period) ? period : 'week', 'goal': goal},
  );
  markPlanSent(db, it.id);
  return out;
}
