import '../models/models.dart';

class HeatmapDay {
  final DateTime date;
  final int focusMinutes;
  final int scheduledMinutes;
  final int focusSessions;

  const HeatmapDay({
    required this.date,
    required this.focusMinutes,
    required this.scheduledMinutes,
    required this.focusSessions,
  });

  int get totalScoreMinutes => focusMinutes + (scheduledMinutes ~/ 4);

  /// Intensity level 0..4 for GitHub-style heatmap coloring.
  int get level {
    if (focusMinutes <= 0 && scheduledMinutes <= 0) return 0;
    if (focusMinutes >= 180) return 4;
    if (focusMinutes >= 90) return 3;
    if (focusMinutes >= 30) return 2;
    return 1;
  }
}

class HeatmapSummary {
  final List<HeatmapDay> days;
  final int currentStreakDays;
  final int longestStreakDays;
  final int activeDaysLast30;
  final double avgFocusMinsPerActiveDay;

  const HeatmapSummary({
    required this.days,
    required this.currentStreakDays,
    required this.longestStreakDays,
    required this.activeDaysLast30,
    required this.avgFocusMinsPerActiveDay,
  });
}

class WeeklyComparison {
  final double thisWeekFocusHours;
  final double lastWeekFocusHours;
  final double thisWeekScheduledHours;
  final double lastWeekScheduledHours;
  final int thisWeekSessions;
  final int lastWeekSessions;
  final int completedTasksCount;
  final int openTasksCount;
  final double deepWorkRatioPct;

  const WeeklyComparison({
    required this.thisWeekFocusHours,
    required this.lastWeekFocusHours,
    required this.thisWeekScheduledHours,
    required this.lastWeekScheduledHours,
    required this.thisWeekSessions,
    required this.lastWeekSessions,
    required this.completedTasksCount,
    required this.openTasksCount,
    required this.deepWorkRatioPct,
  });

  double get focusDeltaHours => thisWeekFocusHours - lastWeekFocusHours;

  double? get focusDeltaPct {
    if (lastWeekFocusHours <= 0.01) return thisWeekFocusHours > 0 ? 100.0 : 0.0;
    return ((thisWeekFocusHours - lastWeekFocusHours) / lastWeekFocusHours) * 100.0;
  }

  double get scheduledDeltaHours => thisWeekScheduledHours - lastWeekScheduledHours;
}

class PlannedVsActualRow {
  final String category;
  final double plannedHours;
  final double actualHours;

  const PlannedVsActualRow({
    required this.category,
    required this.plannedHours,
    required this.actualHours,
  });

  double get executionPct {
    if (plannedHours <= 0.01) return actualHours > 0 ? 100.0 : 0.0;
    return (actualHours / plannedHours) * 100.0;
  }
}

class RhythmStats {
  /// Monday (1) .. Sunday (7) -> total hours (focus + scheduled)
  final Map<int, double> weekdayHours;
  /// Time-of-day bucket label -> scheduled hours
  final Map<String, double> timeOfDayHours;
  final String peakDayLabel;
  final String peakWindowLabel;
  final double avgSessionMins;

  const RhythmStats({
    required this.weekdayHours,
    required this.timeOfDayHours,
    required this.peakDayLabel,
    required this.peakWindowLabel,
    required this.avgSessionMins,
  });
}

class AnalyticsEngine {
  static const List<String> weekdayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  static DateTime _dayOnly(DateTime d) => DateTime(d.year, d.month, d.day);

  /// Builds an 84-day (12-week) Monday-aligned heatmap ending on the week containing [now].
  static HeatmapSummary computeHeatmap(
    List<TempoEvent> events,
    List<FocusLog> logs, {
    DateTime? nowOverride,
    int weeks = 12,
  }) {
    final now = nowOverride ?? DateTime.now();
    final today = _dayOnly(now);
    final totalDays = weeks * 7;
    // Align end to Sunday of current week or today; keep exact [totalDays] ending on today for clarity
    final startDay = DateTime(today.year, today.month, today.day - (totalDays - 1));

    final focusByDay = <String, int>{};
    final sessionsByDay = <String, int>{};
    final allFocusDays = <DateTime>{};

    for (final l in logs) {
      if (l.deleted) continue;
      final d = _dayOnly(l.loggedDate);
      allFocusDays.add(d);
      final key = formatYmd(d);
      focusByDay[key] = (focusByDay[key] ?? 0) + l.minutes;
      sessionsByDay[key] = (sessionsByDay[key] ?? 0) + 1;
    }

    final schedByDay = <String, int>{};
    final windowEnd = DateTime(today.year, today.month, today.day + 1);
    for (final ev in events) {
      if (ev.deleted) continue;
      for (final occ in ev.expandOccurrences(startDay, windowEnd)) {
        final s = occ.startAt.toLocal();
        final e = occ.endAt.toLocal();
        final mins = e.difference(s).inMinutes.clamp(0, 1440);
        final key = formatYmd(_dayOnly(s));
        schedByDay[key] = (schedByDay[key] ?? 0) + mins;
      }
    }

    final days = <HeatmapDay>[];
    var activeLast30 = 0;
    var activeTotal = 0;
    var focusMinsTotal = 0;
    final cutoff30 = DateTime(today.year, today.month, today.day - 29);

    for (var i = 0; i < totalDays; i++) {
      final d = DateTime(startDay.year, startDay.month, startDay.day + i);
      final key = formatYmd(d);
      final fm = focusByDay[key] ?? 0;
      final sm = schedByDay[key] ?? 0;
      final sc = sessionsByDay[key] ?? 0;
      if (fm > 0) {
        activeTotal++;
        focusMinsTotal += fm;
        if (!d.isBefore(cutoff30)) activeLast30++;
      }
      days.add(HeatmapDay(date: d, focusMinutes: fm, scheduledMinutes: sm, focusSessions: sc));
    }

    // Current streak: consecutive days ending today (or yesterday if today not logged yet)
    var currentStreak = 0;
    var cursor = allFocusDays.contains(today)
        ? today
        : DateTime(today.year, today.month, today.day - 1);
    while (allFocusDays.contains(cursor)) {
      currentStreak++;
      cursor = DateTime(cursor.year, cursor.month, cursor.day - 1);
    }

    // Longest streak across all logged focus dates
    final sortedDates = allFocusDays.toList()..sort();
    var longest = 0;
    var run = 0;
    DateTime? prev;
    for (final d in sortedDates) {
      if (prev != null && d.difference(prev).inDays == 1) {
        run++;
      } else {
        run = 1;
      }
      if (run > longest) longest = run;
      prev = d;
    }

    return HeatmapSummary(
      days: days,
      currentStreakDays: currentStreak,
      longestStreakDays: longest,
      activeDaysLast30: activeLast30,
      avgFocusMinsPerActiveDay: activeTotal > 0 ? focusMinsTotal / activeTotal : 0.0,
    );
  }

  /// Compares last 7 days vs prior 7 days.
  static WeeklyComparison computeWeeklyComparison(
    List<TempoEvent> events,
    List<TempoTask> tasks,
    List<FocusLog> logs, {
    DateTime? nowOverride,
  }) {
    final now = nowOverride ?? DateTime.now();
    final today = _dayOnly(now);
    final thisStart = DateTime(today.year, today.month, today.day - 6);
    final lastStart = DateTime(today.year, today.month, today.day - 13);
    final thisEnd = DateTime(today.year, today.month, today.day + 1);

    var thisFocusMins = 0;
    var lastFocusMins = 0;
    var thisSessions = 0;
    var lastSessions = 0;
    var deepWorkFocusMins = 0;

    for (final l in logs) {
      if (l.deleted) continue;
      final d = _dayOnly(l.loggedDate);
      if (!d.isBefore(thisStart) && d.isBefore(thisEnd)) {
        thisFocusMins += l.minutes;
        thisSessions++;
        final cat = l.category.trim().toLowerCase();
        if (cat == 'focus' || cat == 'study' || cat == 'work' || cat == 'deep_work') {
          deepWorkFocusMins += l.minutes;
        }
      } else if (!d.isBefore(lastStart) && d.isBefore(thisStart)) {
        lastFocusMins += l.minutes;
        lastSessions++;
      }
    }

    var thisSchedMins = 0;
    var lastSchedMins = 0;
    var deepWorkSchedMins = 0;

    for (final ev in events) {
      if (ev.deleted) continue;
      for (final occ in ev.expandOccurrences(lastStart, thisEnd)) {
        final s = occ.startAt.toLocal();
        final e = occ.endAt.toLocal();
        final mins = e.difference(s).inMinutes.clamp(0, 1440);
        if (!s.isBefore(thisStart) && s.isBefore(thisEnd)) {
          thisSchedMins += mins;
          final cat = ev.category.trim().toLowerCase();
          if (cat == 'focus' || cat == 'study' || cat == 'work') {
            deepWorkSchedMins += mins;
          }
        } else if (!s.isBefore(lastStart) && s.isBefore(thisStart)) {
          lastSchedMins += mins;
        }
      }
    }

    final totalTrackedThisWeek = thisFocusMins + thisSchedMins;
    final deepRatio = totalTrackedThisWeek > 0
        ? ((deepWorkFocusMins + deepWorkSchedMins) / totalTrackedThisWeek) * 100.0
        : 0.0;

    final completed = tasks.where((t) => !t.deleted && t.done).length;
    final open = tasks.where((t) => !t.deleted && !t.done).length;

    return WeeklyComparison(
      thisWeekFocusHours: thisFocusMins / 60.0,
      lastWeekFocusHours: lastFocusMins / 60.0,
      thisWeekScheduledHours: thisSchedMins / 60.0,
      lastWeekScheduledHours: lastSchedMins / 60.0,
      thisWeekSessions: thisSessions,
      lastWeekSessions: lastSessions,
      completedTasksCount: completed,
      openTasksCount: open,
      deepWorkRatioPct: deepRatio.clamp(0.0, 100.0),
    );
  }

  /// Compares Planned (scheduled events + task durations) vs Actual (focus logs) per category.
  static List<PlannedVsActualRow> computePlannedVsActual(
    List<TempoEvent> events,
    List<TempoTask> tasks,
    List<FocusLog> logs, {
    int days = 7,
    DateTime? nowOverride,
  }) {
    final now = nowOverride ?? DateTime.now();
    final today = _dayOnly(now);
    final start = DateTime(today.year, today.month, today.day - (days - 1));
    final end = DateTime(today.year, today.month, today.day + 1);

    final planned = <String, double>{};
    final actual = <String, double>{};

    for (final ev in events) {
      if (ev.deleted) continue;
      final cat = ev.category.trim().toLowerCase();
      for (final occ in ev.expandOccurrences(start, end)) {
        final hrs = occ.endAt.difference(occ.startAt).inMinutes / 60.0;
        if (hrs > 0) planned[cat] = (planned[cat] ?? 0) + hrs;
      }
    }

    for (final t in tasks) {
      if (t.deleted) continue;
      final createdLocal = _dayOnly(t.createdAt.toLocal());
      if (!createdLocal.isBefore(start) && createdLocal.isBefore(end)) {
        final cat = t.category.trim().toLowerCase();
        planned[cat] = (planned[cat] ?? 0) + (t.durationMins / 60.0);
      }
    }

    for (final l in logs) {
      if (l.deleted) continue;
      final d = _dayOnly(l.loggedDate);
      if (!d.isBefore(start) && d.isBefore(end)) {
        final cat = l.category.trim().toLowerCase();
        actual[cat] = (actual[cat] ?? 0) + (l.minutes / 60.0);
      }
    }

    final allCats = {...planned.keys, ...actual.keys};
    final rows = [
      for (final c in allCats)
        PlannedVsActualRow(
          category: c,
          plannedHours: planned[c] ?? 0.0,
          actualHours: actual[c] ?? 0.0,
        ),
    ]..sort((a, b) => (b.plannedHours + b.actualHours).compareTo(a.plannedHours + a.actualHours));

    return rows;
  }

  /// Computes weekday distribution and time-of-day peak windows over the last [days] days.
  static RhythmStats computeRhythm(
    List<TempoEvent> events,
    List<FocusLog> logs, {
    int days = 30,
    DateTime? nowOverride,
  }) {
    final now = nowOverride ?? DateTime.now();
    final today = _dayOnly(now);
    final start = DateTime(today.year, today.month, today.day - (days - 1));
    final end = DateTime(today.year, today.month, today.day + 1);

    final byWeekday = {for (var i = 1; i <= 7; i++) i: 0.0};
    final byWindow = <String, double>{
      'Early (5–9)': 0.0,
      'Morning (9–12)': 0.0,
      'Afternoon (12–17)': 0.0,
      'Evening (17–21)': 0.0,
      'Night (21–5)': 0.0,
    };

    var sessionCount = 0;
    var sessionMinsSum = 0;

    for (final l in logs) {
      if (l.deleted) continue;
      final d = _dayOnly(l.loggedDate);
      if (!d.isBefore(start) && d.isBefore(end)) {
        byWeekday[d.weekday] = (byWeekday[d.weekday] ?? 0) + (l.minutes / 60.0);
        sessionCount++;
        sessionMinsSum += l.minutes;
      }
    }

    for (final ev in events) {
      if (ev.deleted) continue;
      for (final occ in ev.expandOccurrences(start, end)) {
        final s = occ.startAt.toLocal();
        final hrs = occ.endAt.difference(occ.startAt).inMinutes / 60.0;
        if (hrs <= 0) continue;
        byWeekday[s.weekday] = (byWeekday[s.weekday] ?? 0) + hrs;
        final h = s.hour;
        if (h >= 5 && h < 9) {
          byWindow['Early (5–9)'] = byWindow['Early (5–9)']! + hrs;
        } else if (h >= 9 && h < 12) {
          byWindow['Morning (9–12)'] = byWindow['Morning (9–12)']! + hrs;
        } else if (h >= 12 && h < 17) {
          byWindow['Afternoon (12–17)'] = byWindow['Afternoon (12–17)']! + hrs;
        } else if (h >= 17 && h < 21) {
          byWindow['Evening (17–21)'] = byWindow['Evening (17–21)']! + hrs;
        } else {
          byWindow['Night (21–5)'] = byWindow['Night (21–5)']! + hrs;
        }
      }
    }

    var bestDay = 1;
    var bestDayHrs = -1.0;
    for (final e in byWeekday.entries) {
      if (e.value > bestDayHrs) {
        bestDayHrs = e.value;
        bestDay = e.key;
      }
    }

    var bestWindow = 'Morning (9–12)';
    var bestWinHrs = -1.0;
    for (final e in byWindow.entries) {
      if (e.value > bestWinHrs) {
        bestWinHrs = e.value;
        bestWindow = e.key;
      }
    }

    return RhythmStats(
      weekdayHours: byWeekday,
      timeOfDayHours: byWindow,
      peakDayLabel: bestDayHrs > 0 ? weekdayNames[bestDay - 1] : '—',
      peakWindowLabel: bestWinHrs > 0 ? bestWindow : '—',
      avgSessionMins: sessionCount > 0 ? sessionMinsSum / sessionCount : 0.0,
    );
  }

  /// Exports Focus Logs + Events + Tasks as RFC 4180 CSV.
  static String exportCsv({
    required List<TempoEvent> events,
    required List<TempoTask> tasks,
    required List<FocusLog> logs,
    bool includeEvents = true,
    bool includeTasks = true,
    bool includeFocusLogs = true,
  }) {
    String esc(String s) {
      final clean = s.replaceAll('\r', ' ').replaceAll('\n', ' ');
      if (clean.contains(',') || clean.contains('"')) {
        return '"${clean.replaceAll('"', '""')}"';
      }
      return clean;
    }

    final buf = StringBuffer();
    buf.writeln('type,date,title,category,minutes,status_or_mode,extra');
    if (includeFocusLogs) {
      for (final l in logs.where((x) => !x.deleted)) {
        buf.writeln(
          'focus_log,${formatYmd(l.loggedDate)},${esc(l.title)},${esc(l.category)},${l.minutes},${esc(l.mode)},pomodoros=${l.pomodoros}',
        );
      }
    }
    if (includeEvents) {
      for (final e in events.where((x) => !x.deleted)) {
        final s = e.startAt.toLocal();
        final mins = e.endAt.difference(e.startAt).inMinutes.clamp(0, 1440);
        buf.writeln(
          'event,${formatYmd(s)},${esc(e.title)},${esc(e.category)},$mins,${esc(e.recurrence)},${esc(e.location)}',
        );
      }
    }
    if (includeTasks) {
      for (final t in tasks.where((x) => !x.deleted)) {
        buf.writeln(
          'task,${formatYmd(t.createdAt.toLocal())},${esc(t.title)},${esc(t.category)},${t.durationMins},${t.done ? 'done' : 'open'},priority=${t.priority};streak=${t.streak}',
        );
      }
    }
    return buf.toString();
  }

  /// Generates a clean Markdown Executive Productivity Summary for Notion / Obsidian / AI.
  static String exportExecutiveMarkdown({
    required List<TempoEvent> events,
    required List<TempoTask> tasks,
    required List<FocusLog> logs,
    required double weeklyGoalHours,
    DateTime? nowOverride,
  }) {
    final now = nowOverride ?? DateTime.now();
    final hm = computeHeatmap(events, logs, nowOverride: now);
    final wow = computeWeeklyComparison(events, tasks, logs, nowOverride: now);
    final pva = computePlannedVsActual(events, tasks, logs, days: 7, nowOverride: now);
    final rhythm = computeRhythm(events, logs, days: 30, nowOverride: now);

    final buf = StringBuffer();
    buf.writeln('# Tempo Productivity Report (${formatYmd(now)})');
    buf.writeln();
    buf.writeln('## Weekly Momentum (Last 7 Days vs Prior 7 Days)');
    buf.writeln('- **Focus Logged:** ${wow.thisWeekFocusHours.toStringAsFixed(1)}h (Goal: ${weeklyGoalHours.toStringAsFixed(1)}h · Delta: ${wow.focusDeltaHours >= 0 ? '+' : ''}${wow.focusDeltaHours.toStringAsFixed(1)}h)');
    buf.writeln('- **Scheduled Time:** ${wow.thisWeekScheduledHours.toStringAsFixed(1)}h (${wow.scheduledDeltaHours >= 0 ? '+' : ''}${wow.scheduledDeltaHours.toStringAsFixed(1)}h WoW)');
    buf.writeln('- **Focus Sessions:** ${wow.thisWeekSessions} (Avg ${rhythm.avgSessionMins.round()}m/session)');
    buf.writeln('- **Deep Work Ratio:** ${wow.deepWorkRatioPct.round()}%');
    buf.writeln('- **Focus Streak:** ${hm.currentStreakDays}d current · ${hm.longestStreakDays}d longest · ${hm.activeDaysLast30}/30 active days');
    buf.writeln('- **Tasks:** ${wow.completedTasksCount} completed · ${wow.openTasksCount} open');
    buf.writeln('- **Peak Rhythm:** ${rhythm.peakDayLabel} · ${rhythm.peakWindowLabel}');
    if (pva.isNotEmpty) {
      buf.writeln();
      buf.writeln('## Planned vs. Actual (7d)');
      buf.writeln('| Category | Planned | Actual | Execution |');
      buf.writeln('|---|---:|---:|---:|');
      for (final r in pva) {
        buf.writeln(
          '| ${r.category} | ${r.plannedHours.toStringAsFixed(1)}h | ${r.actualHours.toStringAsFixed(1)}h | ${r.executionPct.round()}% |',
        );
      }
    }
    return buf.toString();
  }
}
