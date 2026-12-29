import 'dart:convert';
import 'package:intl/intl.dart';
import '../models/models.dart';
import '../ui/tempo_theme.dart';

/// A contiguous open time window on a specific calendar day.
class FreeSlot {
  final DateTime start;
  final DateTime end;
  const FreeSlot({required this.start, required this.end});

  int get minutes => end.difference(start).inMinutes;

  String get durationLabel {
    final m = minutes;
    if (m < 60) return '${m}m';
    final h = m ~/ 60;
    final rem = m % 60;
    return rem == 0 ? '${h}h' : '${h}h ${rem}m';
  }
}

/// Two overlapping events detected on the same day.
class ScheduleConflict {
  final DateTime day;
  final TempoEvent first;
  final TempoEvent second;
  final int overlapMinutes;
  const ScheduleConflict({
    required this.day,
    required this.first,
    required this.second,
    required this.overlapMinutes,
  });
}

/// Result of analyzing a user's schedule over a date range (typically 7 days).
class ScheduleAnalysis {
  final DateTime startDay;
  final int days;
  final int totalScheduledMinutes;
  final int totalFreeMinutes;
  final int deepWorkMinutes; // unbroken blocks >= 60m
  final int backToBackChains;
  final List<DateTime> overloadedDays; // > 8h scheduled
  final Map<String, int> minutesByCategory;
  final List<ScheduleConflict> conflicts;
  final FreeSlot? longestFreeSlotToday;
  final Map<String, List<FreeSlot>> freeSlotsByYmd;

  const ScheduleAnalysis({
    required this.startDay,
    required this.days,
    required this.totalScheduledMinutes,
    required this.totalFreeMinutes,
    required this.deepWorkMinutes,
    required this.backToBackChains,
    required this.overloadedDays,
    required this.minutesByCategory,
    required this.conflicts,
    required this.longestFreeSlotToday,
    required this.freeSlotsByYmd,
  });

  /// Percentage (0..100) of scheduled time spent in >= 60-minute focus blocks.
  int get deepWorkPercent {
    if (totalScheduledMinutes <= 0) return 0;
    return ((deepWorkMinutes * 100) / totalScheduledMinutes).round().clamp(0, 100);
  }
}

/// Pure-Dart engine for computing free slots between classes/events, detecting
/// schedule conflicts/overload, and exporting a complete AI planning snapshot.
class ScheduleAnalyzer {
  /// Returns all free windows >= [minMinutes] on [day] between [startHour]:00 and [endHour]:00.
  static List<FreeSlot> freeSlotsForDay({
    required List<TempoEvent> events,
    required DateTime day,
    Set<String> hiddenCategories = const {},
    int startHour = 8,
    int endHour = 22,
    int minMinutes = 30,
  }) {
    final dayStart = DateTime(day.year, day.month, day.day, startHour, 0);
    final dayEnd = DateTime(day.year, day.month, day.day, endHour, 0);
    if (!dayEnd.isAfter(dayStart)) return const [];

    final occs = CalendarGridHelper.occurrencesForDay(
      events,
      day,
      hiddenCategories: hiddenCategories,
    ).where((o) => !o.event.isAllDay).toList();

    // Clamp & merge busy intervals within [dayStart, dayEnd]
    final intervals = <(DateTime, DateTime)>[];
    for (final o in occs) {
      final s = o.startLocal.isBefore(dayStart) ? dayStart : o.startLocal;
      final e = o.endLocal.isAfter(dayEnd) ? dayEnd : o.endLocal;
      if (e.isAfter(s)) intervals.add((s, e));
    }
    intervals.sort((a, b) => a.$1.compareTo(b.$1));

    final merged = <(DateTime, DateTime)>[];
    for (final iv in intervals) {
      if (merged.isEmpty || iv.$1.isAfter(merged.last.$2)) {
        merged.add(iv);
      } else if (iv.$2.isAfter(merged.last.$2)) {
        merged[merged.length - 1] = (merged.last.$1, iv.$2);
      }
    }

    final slots = <FreeSlot>[];
    var cursor = dayStart;
    for (final busy in merged) {
      if (busy.$1.difference(cursor).inMinutes >= minMinutes) {
        slots.add(FreeSlot(start: cursor, end: busy.$1));
      }
      if (busy.$2.isAfter(cursor)) cursor = busy.$2;
    }
    if (dayEnd.difference(cursor).inMinutes >= minMinutes) {
      slots.add(FreeSlot(start: cursor, end: dayEnd));
    }
    return slots;
  }

  /// Analyzes [days] consecutive days starting from [startDay].
  static ScheduleAnalysis analyzeRange({
    required List<TempoEvent> events,
    required DateTime startDay,
    int days = 7,
    Set<String> hiddenCategories = const {},
    int startHour = 8,
    int endHour = 22,
    int minFreeMinutes = 30,
  }) {
    final base = DateTime(startDay.year, startDay.month, startDay.day);
    int totalSched = 0;
    int totalFree = 0;
    int deepWork = 0;
    int backToBack = 0;
    final overloaded = <DateTime>[];
    final byCat = <String, int>{};
    final conflicts = <ScheduleConflict>[];
    final freeByYmd = <String, List<FreeSlot>>{};

    for (var i = 0; i < days; i++) {
      final d = base.add(Duration(days: i));
      final ymd = formatYmd(d);
      final occs = CalendarGridHelper.occurrencesForDay(
        events,
        d,
        hiddenCategories: hiddenCategories,
      ).where((o) => !o.event.isAllDay).toList()
        ..sort((a, b) => a.startLocal.compareTo(b.startLocal));

      int daySched = 0;
      for (var j = 0; j < occs.length; j++) {
        final cur = occs[j];
        final dur = cur.endLocal.difference(cur.startLocal).inMinutes.clamp(0, 1440).toInt();
        daySched += dur;
        totalSched += dur;
        if (dur >= 60) deepWork += dur;
        byCat[cur.event.category] = (byCat[cur.event.category] ?? 0) + dur;

        if (j + 1 < occs.length) {
          final next = occs[j + 1];
          final gap = next.startLocal.difference(cur.endLocal).inMinutes;
          if (gap < 0) {
            conflicts.add(ScheduleConflict(
              day: d,
              first: cur.event,
              second: next.event,
              overlapMinutes: -gap,
            ));
          } else if (gap <= 5) {
            backToBack++;
          }
        }
      }

      if (daySched > 8 * 60) overloaded.add(d);

      final slots = freeSlotsForDay(
        events: events,
        day: d,
        hiddenCategories: hiddenCategories,
        startHour: startHour,
        endHour: endHour,
        minMinutes: minFreeMinutes,
      );
      freeByYmd[ymd] = slots;
      for (final s in slots) {
        totalFree += s.minutes;
      }
    }

    final todaySlots = freeByYmd[formatYmd(base)] ?? const <FreeSlot>[];
    FreeSlot? longestToday;
    for (final s in todaySlots) {
      if (longestToday == null || s.minutes > longestToday.minutes) {
        longestToday = s;
      }
    }

    return ScheduleAnalysis(
      startDay: base,
      days: days,
      totalScheduledMinutes: totalSched,
      totalFreeMinutes: totalFree,
      deepWorkMinutes: deepWork,
      backToBackChains: backToBack,
      overloadedDays: overloaded,
      minutesByCategory: byCat,
      conflicts: conflicts,
      longestFreeSlotToday: longestToday,
      freeSlotsByYmd: freeByYmd,
    );
  }

  /// Builds a clean, self-contained JSON snapshot of all tasks, upcoming events,
  /// and free slots so the user can paste it directly into any AI assistant
  /// (even offline!) to get a scheduled plan back.
  static String buildAiPlanningSnapshot({
    required List<TempoEvent> events,
    required List<TempoTask> tasks,
    required DateTime now,
    int days = 7,
  }) {
    final startDay = DateTime(now.year, now.month, now.day);
    final analysis = analyzeRange(events: events, startDay: startDay, days: days);
    final fmtTime = DateFormat('HH:mm');

    final openTasks = tasks.where((t) => !t.done).toList()
      ..sort((a, b) {
        if (a.mit != b.mit) return a.mit ? -1 : 1;
        return a.priority.compareTo(b.priority);
      });

    final upcomingEvents = <Map<String, dynamic>>[];
    for (var i = 0; i < days; i++) {
      final d = startDay.add(Duration(days: i));
      final occs = CalendarGridHelper.occurrencesForDay(events, d);
      for (final o in occs) {
        upcomingEvents.add({
          'id': o.event.id,
          'title': o.event.title,
          'date': formatYmd(d),
          'start': o.event.isAllDay ? 'ALL_DAY' : fmtTime.format(o.startLocal),
          'end': o.event.isAllDay ? 'ALL_DAY' : fmtTime.format(o.endLocal),
          'category': o.event.category,
          'recurrence': o.event.recurrence,
          'reminder_mins': o.event.reminderMins,
          'reminder_mode': o.event.reminderMode,
        });
      }
    }

    final freeSlotsJson = <String, List<Map<String, dynamic>>>{};
    analysis.freeSlotsByYmd.forEach((ymd, list) {
      freeSlotsJson[ymd] = [
        for (final s in list)
          {
            'start': fmtTime.format(s.start),
            'end': fmtTime.format(s.end),
            'minutes': s.minutes,
          },
      ];
    });

    final payload = {
      'generated_at': now.toIso8601String(),
      'window_days': days,
      'summary': {
        'scheduled_hours': double.parse((analysis.totalScheduledMinutes / 60.0).toStringAsFixed(1)),
        'free_hours': double.parse((analysis.totalFreeMinutes / 60.0).toStringAsFixed(1)),
        'deep_work_percent': analysis.deepWorkPercent,
        'conflicts_count': analysis.conflicts.length,
        'open_tasks_count': openTasks.length,
      },
      'open_tasks': [
        for (final t in openTasks)
          {
            'id': t.id,
            'title': t.title,
            'priority': t.priority,
            'duration_mins': t.durationMins,
            'category': t.category,
            'mit': t.mit,
            'recurrence': t.recurrence,
            if (t.notes.isNotEmpty) 'notes': t.notes,
          },
      ],
      'upcoming_events': upcomingEvents,
      'free_slots': freeSlotsJson,
    };

    const encoder = JsonEncoder.withIndent('  ');
    return 'Here is my current Tempo Calendar snapshot (all open tasks, next $days days of events, and free slots). '
        'Please schedule my open tasks into my free slots and give me a single `apply_schedule_plan` curl command to update my calendar:\n\n'
        '```json\n${encoder.convert(payload)}\n```';
  }
}
