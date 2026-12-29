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
    final DateTime? cutoff = cfg.rangeDays > 0
        ? DateTime(now.year, now.month, now.day - (cfg.rangeDays - 1))
        : null;
    final DateTime? upperBound = cfg.rangeDays > 0
        ? DateTime(now.year, now.month, now.day + 1)
        : null;

    final map = <String, double>{};

    if (cfg.source == 'events') {
      final rangeStart = cutoff ?? DateTime(2000);
      final rangeEnd = upperBound ?? DateTime(now.year + 1, now.month, now.day + 1);

      for (final e in events) {
        if (e.deleted) continue;
        final isNonRecurringAllTime = cfg.rangeDays <= 0 && e.recurrence.trim().toLowerCase() == 'none';
        final occs = isNonRecurringAllTime ? [e] : e.expandOccurrences(rangeStart, rangeEnd);
        for (final occ in occs) {
          final occStart = occ.startAt.toLocal();
          final occEnd = occ.endAt.toLocal();
          if (occEnd.isBefore(occStart)) continue;

          if (cfg.metric == 'count') {
            if (cutoff != null && occStart.isBefore(cutoff)) continue;
            if (upperBound != null && !occStart.isBefore(upperBound)) continue;
            final key = cfg.groupBy == 'weekday'
                ? weekdays[occStart.weekday - 1]
                : _norm(occ.category);
            map[key] = (map[key] ?? 0) + 1.0;
          } else {
            // Split multi-day/overnight events cleanly across local calendar days
            var cursor = cutoff != null && occStart.isBefore(cutoff) ? cutoff : occStart;
            final clippedEnd = upperBound != null && occEnd.isAfter(upperBound) ? upperBound : occEnd;
            if (!clippedEnd.isAfter(cursor)) continue;

            var safetyCounter = 0;
            while (cursor.isBefore(clippedEnd) && safetyCounter < 4000) {
              safetyCounter++;
              final nextMidnight = DateTime(cursor.year, cursor.month, cursor.day + 1);
              final segEnd = nextMidnight.isBefore(clippedEnd) ? nextMidnight : clippedEnd;
              if (!segEnd.isAfter(cursor)) break;
              final hrs = segEnd.difference(cursor).inSeconds / 3600.0;
              if (hrs > 0 && hrs.isFinite) {
                final key = cfg.groupBy == 'weekday'
                    ? weekdays[cursor.weekday - 1]
                    : _norm(occ.category);
                map[key] = (map[key] ?? 0) + hrs;
              }
              cursor = segEnd;
            }
          }
        }
      }
    } else if (cfg.source == 'focus_logs') {
      for (final l in focusLogs) {
        if (l.deleted) continue;
        final d = DateTime(l.loggedDate.year, l.loggedDate.month, l.loggedDate.day);
        if (cutoff != null && d.isBefore(cutoff)) continue;
        if (upperBound != null && !d.isBefore(upperBound)) continue;
        final String key;
        if (cfg.groupBy == 'weekday') {
          key = weekdays[d.weekday - 1];
        } else if (cfg.groupBy == 'mode') {
          key = _norm(l.mode);
        } else {
          key = _norm(l.category);
        }
        final val = cfg.metric == 'count' ? 1.0 : l.minutes.clamp(0, 1440) / 60.0;
        if (val > 0) map[key] = (map[key] ?? 0) + val;
      }
    } else if (cfg.source == 'tasks') {
      for (final t in tasks) {
        if (t.deleted) continue;
        final localCreated = t.createdAt.toLocal();
        if (cutoff != null && localCreated.isBefore(cutoff)) continue;
        if (upperBound != null && !localCreated.isBefore(upperBound)) continue;
        final String key;
        if (cfg.groupBy == 'priority') {
          key = _norm(t.priority);
        } else if (cfg.groupBy == 'status') {
          key = t.done ? 'Done' : 'Open';
        } else if (cfg.groupBy == 'weekday') {
          key = weekdays[localCreated.weekday - 1];
        } else {
          key = _norm(t.category);
        }
        final val = cfg.metric == 'hours' ? t.durationMins.clamp(0, 1440) / 60.0 : 1.0;
        if (val > 0) map[key] = (map[key] ?? 0) + val;
      }
    }

    final list = map.entries
        .where((e) => e.value.isFinite && e.value > 0)
        .map((e) => ReportBucket(e.key, double.parse(e.value.toStringAsFixed(2))))
        .where((b) => b.value > 0)
        .toList();

    if (cfg.groupBy == 'weekday') {
      list.sort((a, b) => weekdays.indexOf(a.label).compareTo(weekdays.indexOf(b.label)));
    } else {
      list.sort((a, b) => b.value.compareTo(a.value));
    }
    return list;
  }
}
