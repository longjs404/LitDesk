import 'linkage.dart';
import 'util.dart';

/// ReviewMe 写的 reviewme/plan.json：当前目标、本周计划和习惯（只读，在阅读计划页显示“本周重点”）。

class RmGoal {
  RmGoal(this.title, this.horizon, this.progress, this.due, this.link);

  final String title, horizon, due, link;
  final double? progress;
}

class RmTask {
  RmTask(this.title, this.goal, this.due, this.done, this.today, this.link);

  final String title, goal, due, link;
  final bool done, today;
}

class RmHabit {
  RmHabit(this.name, this.today, this.weekCount, this.weekTarget, this.streak);

  final String name;
  final bool today;
  final int weekCount, weekTarget, streak;
}

class ReviewMePlan {
  ReviewMePlan({
    required this.updated,
    required this.period,
    required this.start,
    required this.end,
    required this.done,
    required this.total,
    required this.goals,
    required this.week,
    required this.habits,
  });

  final String updated, period, start, end;
  final int done, total;
  final List<RmGoal> goals;
  final List<RmTask> week;
  final List<RmHabit> habits;

  static const horizonNames = {'week': '本周', 'month': '本月', 'quarter': '本季', 'year': '今年', '3y': '三年', '5y': '五年', '10y': '十年'};

  /// 读不到或格式不认识返回 null。
  static ReviewMePlan? read(LinkHub? hub) {
    if (hub == null) return null;
    final m = hub.readJson('reviewme/plan.json');
    if (m == null || m['format'] != 'reviewme-plan' || asInt(m['version']) != 1) return null;
    final week = asMap(m['week']);
    return ReviewMePlan(
      updated: asStr(m['updated']),
      period: asStr(week['period']),
      start: asStr(week['start']),
      end: asStr(week['end']),
      done: asInt(week['done']) ?? 0,
      total: asInt(week['total']) ?? 0,
      goals: [
        for (final g in asList(m['goals']))
          RmGoal(asStr(asMap(g)['title']), asStr(asMap(g)['horizon']), asDouble(asMap(g)['progress']), asStr(asMap(g)['due']), asStr(asMap(g)['link'])),
      ],
      week: [
        for (final t in asList(week['items']))
          RmTask(
            asStr(asMap(t)['title']),
            asStr(asMap(t)['goal']),
            asStr(asMap(t)['due']),
            asMap(t)['done'] == true,
            asMap(t)['today'] == true,
            asStr(asMap(t)['link']),
          ),
      ],
      habits: [
        for (final h in asList(m['habits']))
          RmHabit(
            asStr(asMap(h)['name']),
            asMap(h)['today'] == true,
            asInt(asMap(h)['week_count']) ?? 0,
            asInt(asMap(h)['week_target']) ?? 0,
            asInt(asMap(h)['streak']) ?? 0,
          ),
      ],
    );
  }
}
