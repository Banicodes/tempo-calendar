import 'package:intl/intl.dart';
import '../models/models.dart';

class ReportBucket {
  final String label;
  final double value;
  const ReportBucket(this.label, this.value);
}

class ReportItem {
  final String title;
  final String subtitle;
  final String source; // 'events' | 'tasks' | 'focus_logs'
  final String category;
  final double minutes;
  final bool done;
  final String? priority;
  final DateTime whenLocal;
  final String? colorHex;

  const ReportItem({
    required this.title,
    required this.subtitle,
    required this.source,
    required this.category,
    required this.minutes,
    required this.done,
    required this.whenLocal,
    this.priority,
    this.colorHex,
  });
}

class ReportResult {
  final List<ReportBucket> buckets;
  final List<ReportItem> items;
  final double totalValue;
  final double avgValue;
  final double maxValue;
  final String unitLabel;

  const ReportResult({
    required this.buckets,
    required this.items,
    required this.totalValue,
    required this.avgValue,
    required this.maxValue,
    required this.unitLabel,
  });
}

class ReportEngine {
  static const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  static String _norm(String raw) => raw.trim().isEmpty ? 'Uncategorized' : raw.trim();

  static DateTime? _parseYmd(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final parts = raw.trim().split('-');
    if (parts.length != 3) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || m == null || d == null) return null;
    final dt = DateTime(y, m, d);
    if (dt.year != y || dt.month != m || dt.day != d) return null;
    return dt;
  }

  static List<String> _parseKeywords(String raw) {
    return raw
        .split(RegExp(r'[,;\n]+'))
        .map((s) => s.trim().toLowerCase())
        .where((s) => s.isNotEmpty)
        .toList();
  }

  static bool _matchesKeywords(List<String> keywords, List<String> fields) {
    if (keywords.isEmpty) return true;
    final hay = fields.join(' ').toLowerCase();
    return keywords.any(hay.contains);
  }

  static bool _matchesCategory(Set<String> allowedCats, String category) {
    if (allowedCats.isEmpty) return true;
    return allowedCats.contains(category.trim().toLowerCase());
  }

  static bool _matchesStatus(String statusFilter, bool isDone) {
    if (statusFilter == 'open') return !isDone;
    if (statusFilter == 'done') return isDone;
    return true;
  }

  static List<ReportBucket> compute(
    ReportConfig cfg,
    List<TempoEvent> events,
    List<TempoTask> tasks,
    List<FocusLog> focusLogs, {
    DateTime? nowOverride,
  }) =>
      computeFull(cfg, events, tasks, focusLogs, nowOverride: nowOverride).buckets;

  static ReportResult computeFull(
    ReportConfig cfg,
    List<TempoEvent> events,
    List<TempoTask> tasks,
    List<FocusLog> focusLogs, {
    DateTime? nowOverride,
  }) {
    final now = nowOverride ?? DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final mode = cfg.effectiveRangeMode;

    DateTime? cutoff;
    DateTime? upperBound;

    if (mode == 'upcoming') {
      final days = cfg.rangeDays <= 0 ? 7 : cfg.rangeDays;
      cutoff = today;
      upperBound = DateTime(today.year, today.month, today.day + days);
    } else if (mode == 'custom') {
      final s = _parseYmd(cfg.startDate);
      final e = _parseYmd(cfg.endDate);
      cutoff = s;
      upperBound = e != null ? DateTime(e.year, e.month, e.day + 1) : null;
      if (cutoff != null && upperBound != null && !upperBound.isAfter(cutoff)) {
        upperBound = DateTime(cutoff.year, cutoff.month, cutoff.day + 1);
      }
    } else if (mode == 'past' && cfg.rangeDays > 0) {
      cutoff = DateTime(today.year, today.month, today.day - (cfg.rangeDays - 1));
      upperBound = DateTime(today.year, today.month, today.day + 1);
    } else {
      cutoff = null;
      upperBound = null;
    }

    final keywords = _parseKeywords(cfg.titleQuery);
    final allowedCats = cfg.categories.map((c) => c.trim().toLowerCase()).where((c) => c.isNotEmpty).toSet();
    final allowedPrios = cfg.priorities.map((p) => p.trim().toUpperCase()).where((p) => p.isNotEmpty).toSet();
    final statusFilter = cfg.statusFilter.trim().toLowerCase();
    final src = cfg.source.trim().toLowerCase();
    final includeEvents = src == 'events' || src == 'combined';
    final includeTasks = src == 'tasks' || src == 'combined';
    final includeFocus = src == 'focus_logs' || src == 'combined';

    final map = <String, double>{};
    final items = <ReportItem>[];
    final timeFmt = DateFormat('MMM d · h:mm a');
    final dayFmt = DateFormat('MMM d');

    double metricValueFromMins(double mins) {
      if (cfg.metric == 'count') return 1.0;
      if (cfg.metric == 'minutes') return mins;
      return mins / 60.0;
    }

    if (includeEvents) {
      final rangeStart = cutoff ?? DateTime(2000);
      final rangeEnd = upperBound ?? DateTime(now.year + 1, now.month, now.day + 1);

      for (final e in events) {
        if (e.deleted) continue;
        if (!_matchesCategory(allowedCats, e.category)) continue;
        if (!_matchesStatus(statusFilter, e.completed)) continue;
        if (!_matchesKeywords(keywords, [e.title, e.notes, e.location, e.category])) continue;

        final isNonRecurringAllTime = mode == 'all' && e.recurrence.trim().toLowerCase() == 'none';
        final occs = isNonRecurringAllTime ? [e] : e.expandOccurrences(rangeStart, rangeEnd);
        for (final occ in occs) {
          final occStart = occ.startAt.toLocal();
          final occEnd = occ.endAt.toLocal();
          if (occEnd.isBefore(occStart)) continue;

          if (cutoff != null && !occEnd.isAfter(cutoff)) continue;
          if (upperBound != null && !occStart.isBefore(upperBound)) continue;

          final clippedStart = cutoff != null && occStart.isBefore(cutoff) ? cutoff : occStart;
          final clippedEnd = upperBound != null && occEnd.isAfter(upperBound) ? upperBound : occEnd;
          final clippedMins = clippedEnd.difference(clippedStart).inSeconds / 60.0;
          if (clippedMins <= 0 && cfg.metric != 'count') continue;

          items.add(ReportItem(
            title: occ.title,
            subtitle: '${timeFmt.format(occStart)} · ${clippedMins.round()}m${occ.notes.isNotEmpty ? ' · ${occ.notes}' : ''}',
            source: 'events',
            category: occ.category,
            minutes: clippedMins,
            done: occ.completed,
            whenLocal: occStart,
            colorHex: occ.colorHex,
          ));

          if (cfg.metric == 'count') {
            if (cutoff != null && occStart.isBefore(cutoff)) continue;
            if (upperBound != null && !occStart.isBefore(upperBound)) continue;
            final key = _bucketKeyForEvent(cfg.groupBy, occ, occStart, dayFmt);
            map[key] = (map[key] ?? 0) + 1.0;
          } else {
            // Split multi-day/overnight events cleanly across local calendar days
            var cursor = clippedStart;
            var safetyCounter = 0;
            while (cursor.isBefore(clippedEnd) && safetyCounter < 4000) {
              safetyCounter++;
              final nextMidnight = DateTime(cursor.year, cursor.month, cursor.day + 1);
              final segEnd = nextMidnight.isBefore(clippedEnd) ? nextMidnight : clippedEnd;
              if (!segEnd.isAfter(cursor)) break;
              final segMins = segEnd.difference(cursor).inSeconds / 60.0;
              final val = metricValueFromMins(segMins);
              if (val > 0 && val.isFinite) {
                final key = _bucketKeyForEvent(cfg.groupBy, occ, cursor, dayFmt);
                map[key] = (map[key] ?? 0) + val;
              }
              cursor = segEnd;
            }
          }
        }
      }
    }

    if (includeFocus) {
      for (final l in focusLogs) {
        if (l.deleted) continue;
        if (!_matchesCategory(allowedCats, l.category)) continue;
        if (!_matchesKeywords(keywords, [l.title, l.category, l.mode])) continue;
        final d = DateTime(l.loggedDate.year, l.loggedDate.month, l.loggedDate.day);
        if (cutoff != null && d.isBefore(cutoff)) continue;
        if (upperBound != null && !d.isBefore(upperBound)) continue;

        final mins = l.minutes.clamp(0, 1440).toDouble();
        items.add(ReportItem(
          title: l.title,
          subtitle: '${dayFmt.format(d)} · ${l.minutes}m · ${l.mode}',
          source: 'focus_logs',
          category: l.category,
          minutes: mins,
          done: true,
          whenLocal: d,
        ));

        final String key;
        if (cfg.groupBy == 'weekday') {
          key = weekdays[d.weekday - 1];
        } else if (cfg.groupBy == 'mode') {
          key = _norm(l.mode);
        } else if (cfg.groupBy == 'title') {
          key = _norm(l.title);
        } else if (cfg.groupBy == 'date') {
          key = dayFmt.format(d);
        } else if (cfg.groupBy == 'source') {
          key = 'Focus Logs';
        } else if (cfg.groupBy == 'status') {
          key = 'Done';
        } else {
          key = _norm(l.category);
        }
        final val = metricValueFromMins(mins);
        if (val > 0) map[key] = (map[key] ?? 0) + val;
      }
    }

    if (includeTasks) {
      for (final t in tasks) {
        if (t.deleted) continue;
        if (!_matchesCategory(allowedCats, t.category)) continue;
        if (allowedPrios.isNotEmpty && !allowedPrios.contains(t.priority.trim().toUpperCase())) continue;
        if (!_matchesStatus(statusFilter, t.done)) continue;
        if (!_matchesKeywords(keywords, [t.title, t.notes, t.category, t.priority])) continue;

        final localCreated = t.createdAt.toLocal();
        // For upcoming/all task lists, include open tasks even if created earlier
        final skipDateFilterForOpenUpcoming = mode == 'upcoming' && !t.done;
        if (!skipDateFilterForOpenUpcoming) {
          if (cutoff != null && localCreated.isBefore(cutoff)) continue;
          if (upperBound != null && !localCreated.isBefore(upperBound)) continue;
        }

        final mins = t.durationMins.clamp(0, 1440).toDouble();
        items.add(ReportItem(
          title: t.title,
          subtitle: '${t.priority} · ${t.durationMins}m · ${t.done ? 'Done' : 'Open'}${t.recurrence != 'none' ? ' · ${t.recurrence}' : ''}',
          source: 'tasks',
          category: t.category,
          minutes: mins,
          done: t.done,
          priority: t.priority,
          whenLocal: localCreated,
        ));

        final String key;
        if (cfg.groupBy == 'priority') {
          key = _norm(t.priority);
        } else if (cfg.groupBy == 'status') {
          key = t.done ? 'Done' : 'Open';
        } else if (cfg.groupBy == 'weekday') {
          key = weekdays[localCreated.weekday - 1];
        } else if (cfg.groupBy == 'title') {
          key = _norm(t.title);
        } else if (cfg.groupBy == 'date') {
          key = dayFmt.format(localCreated);
        } else if (cfg.groupBy == 'source') {
          key = 'Tasks';
        } else {
          key = _norm(t.category);
        }
        final val = metricValueFromMins(mins);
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
    } else if (cfg.groupBy != 'date') {
      list.sort((a, b) => b.value.compareTo(a.value));
    }

    items.sort((a, b) => a.whenLocal.compareTo(b.whenLocal));

    final total = list.fold<double>(0.0, (acc, b) => acc + b.value);
    final avg = list.isEmpty ? 0.0 : total / list.length;
    final maxV = list.isEmpty ? 0.0 : list.map((b) => b.value).reduce((a, b) => a > b ? a : b);
    final unit = cfg.metric == 'count' ? '' : (cfg.metric == 'minutes' ? 'm' : 'h');

    return ReportResult(
      buckets: list,
      items: items,
      totalValue: double.parse(total.toStringAsFixed(2)),
      avgValue: double.parse(avg.toStringAsFixed(2)),
      maxValue: double.parse(maxV.toStringAsFixed(2)),
      unitLabel: unit,
    );
  }

  static String _bucketKeyForEvent(String groupBy, TempoEvent occ, DateTime refLocal, DateFormat dayFmt) {
    switch (groupBy) {
      case 'weekday':
        return weekdays[refLocal.weekday - 1];
      case 'title':
        return _norm(occ.title);
      case 'date':
        return dayFmt.format(refLocal);
      case 'source':
        return 'Scheduled Events';
      case 'status':
        return occ.completed ? 'Done' : 'Scheduled';
      default:
        return _norm(occ.category);
    }
  }

  static String describeRange(ReportConfig cfg) {
    final m = cfg.effectiveRangeMode;
    if (m == 'upcoming') return 'Next ${cfg.rangeDays <= 0 ? 7 : cfg.rangeDays}d';
    if (m == 'custom') {
      final s = cfg.startDate ?? '…';
      final e = cfg.endDate ?? '…';
      return '$s → $e';
    }
    if (m == 'all') return 'All time';
    return 'Last ${cfg.rangeDays}d';
  }

  static String toMarkdown(ReportConfig cfg, ReportResult res) {
    final buf = StringBuffer();
    buf.writeln('# ${cfg.title}');
    buf.writeln('- Source: ${cfg.source} | Range: ${describeRange(cfg)} | Group: ${cfg.groupBy} | Metric: ${cfg.metric}');
    if (cfg.titleQuery.trim().isNotEmpty) buf.writeln('- Filter: ${cfg.titleQuery.trim()}');
    buf.writeln('- Total: ${res.totalValue}${res.unitLabel} | Avg: ${res.avgValue}${res.unitLabel} | Items: ${res.items.length}');
    buf.writeln();
    if (cfg.chartType == 'list') {
      for (final it in res.items) {
        buf.writeln('- [${it.done ? 'x' : ' '}] **${it.title}** — ${it.subtitle}');
      }
    } else {
      for (final b in res.buckets) {
        buf.writeln('- **${b.label}**: ${b.value}${res.unitLabel}');
      }
    }
    return buf.toString();
  }
}
