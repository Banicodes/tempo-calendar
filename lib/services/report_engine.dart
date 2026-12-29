import '../models/models.dart';

class ReportBucket {
  final String label;
  final double value;
  const ReportBucket(this.label, this.value);
}

class ReportEngine {
  static List<ReportBucket> compute(
    ReportConfig cfg,
    List<TempoEvent> events,
    List<TempoTask> tasks,
    List<FocusLog> logs,
  ) {
    final cutoff = cfg.rangeDays > 0
        ? DateTime.now().subtract(Duration(days: cfg.rangeDays))
        : DateTime(2000);
    final acc = <String, double>{};
    const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

    if (cfg.source == 'events') {
      for (final e in events) {
        if (e.startAt.toLocal().isBefore(cutoff)) continue;
        final key = cfg.groupBy == 'weekday'
            ? weekdays[e.startAt.toLocal().weekday - 1]
            : e.category;
        acc[key] = (acc[key] ?? 0) + (cfg.metric == 'count' ? 1 : e.durationHours);
      }
    } else if (cfg.source == 'focus_logs') {
      for (final l in logs) {
        if (l.loggedDate.isBefore(cutoff)) continue;
        final key = cfg.groupBy == 'weekday'
            ? weekdays[l.loggedDate.weekday - 1]
            : l.category;
        acc[key] = (acc[key] ?? 0) + (cfg.metric == 'count' ? 1 : l.minutes / 60.0);
      }
    } else if (cfg.source == 'tasks') {
      for (final t in tasks) {
        final key = cfg.groupBy == 'status'
            ? (t.done ? 'Done' : 'Pending')
            : cfg.groupBy == 'priority'
                ? t.priority
                : t.category;
        acc[key] = (acc[key] ?? 0) + 1;
      }
    }

    final list = acc.entries.map((e) => ReportBucket(e.key, double.parse(e.value.toStringAsFixed(2)))).toList();
    list.sort((a, b) => b.value.compareTo(a.value));
    return list;
  }
}
