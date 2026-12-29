import '../models/models.dart';

class ReportBucket {
  final String label;
  final double value;
  const ReportBucket(this.label, this.value);
}

class ReportEngine {
  static const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  static String _norm(String raw) => raw.trim().isEmpty ? 'Uncategorized' : raw.trim();

  static List<ReportBucket> compute(
    ReportConfig cfg,
    List<TempoEvent> events,
    List<TempoTask> tasks,
    List<FocusLog> focusLogs,
  ) {
    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);
    final DateTime? cutoff = cfg.rangeDays > 0
        ? todayStart.subtract(Duration(days: cfg.rangeDays - 1))
        : null;
    final DateTime? upperBound = cfg.rangeDays > 0
        ? todayStart.add(Duration(days: cfg.rangeDays + 1))
        : null;

    final map = <String, double>{};

    if (cfg.source == 'events') {
      for (final e in events) {
        if (e.deleted) continue;
        final localStart = e.startAt.toLocal();
        if (cutoff != null && localStart.isBefore(cutoff)) continue;
        if (upperBound != null && localStart.isAfter(upperBound)) continue;
        final key = cfg.groupBy == 'weekday'
            ? weekdays[localStart.weekday - 1]
            : _norm(e.category);
        final val = cfg.metric == 'count' ? 1.0 : e.durationHours;
        map[key] = (map[key] ?? 0) + (val.isFinite && val >= 0 ? val : 0.0);
      }
    } else if (cfg.source == 'focus_logs') {
      for (final l in focusLogs) {
        if (l.deleted) continue;
        final d = DateTime(l.loggedDate.year, l.loggedDate.month, l.loggedDate.day);
        if (cutoff != null && d.isBefore(cutoff)) continue;
        final key = cfg.groupBy == 'weekday'
            ? weekdays[d.weekday - 1]
            : _norm(l.category);
        final val = cfg.metric == 'count' ? 1.0 : l.minutes.clamp(0, 1440) / 60.0;
        map[key] = (map[key] ?? 0) + val;
      }
    } else if (cfg.source == 'tasks') {
      for (final t in tasks) {
        if (t.deleted) continue;
        if (cutoff != null && t.updatedAt.toLocal().isBefore(cutoff)) continue;
        final String key;
        if (cfg.groupBy == 'priority') {
          key = _norm(t.priority);
        } else if (cfg.groupBy == 'status') {
          key = t.done ? 'Done' : 'Open';
        } else {
          key = _norm(t.category);
        }
        final val = cfg.metric == 'hours' ? t.durationMins.clamp(0, 1440) / 60.0 : 1.0;
        map[key] = (map[key] ?? 0) + val;
      }
    }

    final list = map.entries.map((e) {
      final safe = e.value.isFinite && e.value >= 0 ? e.value : 0.0;
      return ReportBucket(e.key, double.parse(safe.toStringAsFixed(2)));
    }).toList();

    if (cfg.groupBy == 'weekday') {
      list.sort((a, b) => weekdays.indexOf(a.label).compareTo(weekdays.indexOf(b.label)));
    } else {
      list.sort((a, b) => b.value.compareTo(a.value));
    }
    return list;
  }
}
