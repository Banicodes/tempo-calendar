import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo_calendar/services/auth_sync_service.dart';
import 'package:tempo_calendar/models/models.dart';
import 'package:tempo_calendar/services/notification_service.dart';
import 'package:tempo_calendar/services/report_engine.dart';
import 'package:tempo_calendar/main.dart';
import 'package:tempo_calendar/ui/tempo_theme.dart';

void main() {
  group('Models & Date Parsing', () {
    test('formatYmd pads year, month, and day', () {
      expect(formatYmd(DateTime(2026, 1, 5)), '2026-01-05');
      expect(formatYmd(DateTime(2026, 12, 29)), '2026-12-29');
    });

    test('FocusLog rejects impossible calendar dates like 2026-02-30', () {
      final valid = FocusLog.fromJson({
        'id': 'f1',
        'title': 'Deep Work',
        'logged_date': '2026-02-28',
        'minutes': 25,
        'updated_at': '2026-02-28T10:00:00Z',
      });
      expect(formatYmd(valid.loggedDate), '2026-02-28');

      expect(
        () => FocusLog.fromJson({
          'id': 'f2',
          'title': 'Bad Date',
          'logged_date': '2026-02-30',
          'minutes': 25,
          'updated_at': '2026-02-28T10:00:00Z',
        }),
        throwsFormatException,
      );

      expect(
        () => TempoEvent.fromJson({
          'id': 'e_bad',
          'title': 'Bad Timestamp',
          'start_at': 'not-a-date',
          'end_at': '2026-02-28T11:00:00Z',
        }),
        throwsFormatException,
      );

      expect(
        () => TempoEvent.fromJson({
          'id': 'e_rollover',
          'title': 'Feb 30 Rollover',
          'start_at': '2026-02-30T10:00:00Z',
          'end_at': '2026-03-03T11:00:00Z',
        }),
        throwsFormatException,
      );

      expect(
        () => ReportConfig.fromJson({
          'id': 'r_bad',
          'title': 'Bad Config',
          'config': 'not-a-map',
        }),
        throwsFormatException,
      );
    });

    test('TempoEvent.expandOccurrences expands daily and weekly recurring events', () {
      final start = DateTime(2026, 12, 1, 9, 0);
      final end = DateTime(2026, 12, 1, 10, 0);
      final daily = TempoEvent(
        id: 'e1',
        title: 'Standup',
        startAt: start.toUtc(),
        endAt: end.toUtc(),
        tz: 'UTC',
        recurrence: 'daily',
        updatedAt: DateTime.now().toUtc(),
      );

      final occs = daily.expandOccurrences(DateTime(2026, 12, 1), DateTime(2026, 12, 6));
      expect(occs.length, 5);

      final weekly = daily.copyWith(recurrence: 'weekly');
      final wOccs = weekly.expandOccurrences(DateTime(2026, 12, 1), DateTime(2026, 12, 22));
      expect(wOccs.length, 3);
    });
  });

  group('ReportEngine', () {
    test('splits overnight/multi-day events across local weekdays', () {
      final now = DateTime.now();
      // Pick yesterday 22:00 to today 02:00 (2h yesterday + 2h today)
      final startLocal = DateTime(now.year, now.month, now.day - 1, 22, 0);
      final endLocal = DateTime(now.year, now.month, now.day, 2, 0);
      final ev = TempoEvent(
        id: 'overnight',
        title: 'Night Shift',
        startAt: startLocal.toUtc(),
        endAt: endLocal.toUtc(),
        tz: 'UTC',
        category: 'work',
        updatedAt: now.toUtc(),
      );

      final cfg = ReportConfig(
        id: 'r1',
        title: 'Events by Weekday',
        source: 'events',
        groupBy: 'weekday',
        metric: 'hours',
        rangeDays: 7,
        updatedAt: now.toUtc(),
      );

      final buckets = ReportEngine.compute(cfg, [ev], const [], const []);
      final total = buckets.fold<double>(0, (sum, b) => sum + b.value);
      expect(total, closeTo(4.0, 0.01));
      expect(buckets.length, 2);
      expect(buckets[0].value, closeTo(2.0, 0.01));
      expect(buckets[1].value, closeTo(2.0, 0.01));
    });

    test('filters tasks by createdAt rather than updatedAt', () {
      final now = DateTime.now();
      final oldCreated = now.subtract(const Duration(days: 60)).toUtc();
      final task = TempoTask(
        id: 't1',
        title: 'Old Task Edited Today',
        priority: 'P1',
        createdAt: oldCreated,
        updatedAt: now.toUtc(),
      );

      final cfg = ReportConfig(
        id: 'r2',
        title: 'Recent Tasks (7d)',
        source: 'tasks',
        groupBy: 'priority',
        metric: 'count',
        rangeDays: 7,
        updatedAt: now.toUtc(),
      );

      final buckets = ReportEngine.compute(cfg, const [], [task], const []);
      expect(buckets, isEmpty);
    });

    test('groups focus_logs by mode', () {
      final now = DateTime.now();
      final logs = [
        FocusLog(
          id: 'l1',
          title: 'Coding',
          loggedDate: DateTime(now.year, now.month, now.day),
          minutes: 60,
          mode: 'pomodoro',
          updatedAt: now.toUtc(),
        ),
        FocusLog(
          id: 'l2',
          title: 'Reading',
          loggedDate: DateTime(now.year, now.month, now.day),
          minutes: 30,
          mode: 'stopwatch',
          updatedAt: now.toUtc(),
        ),
      ];

      final cfg = ReportConfig(
        id: 'r3',
        title: 'Focus by Mode',
        source: 'focus_logs',
        groupBy: 'mode',
        metric: 'hours',
        rangeDays: 7,
        updatedAt: now.toUtc(),
      );

      final buckets = ReportEngine.compute(cfg, const [], const [], logs);
      expect(buckets.length, 2);
      expect(buckets.first.label, 'pomodoro');
      expect(buckets.first.value, 1.0);
      expect(buckets.last.label, 'stopwatch');
      expect(buckets.last.value, 0.5);
    });
  });

  group('NotificationService', () {
    test('stableEventId is deterministic and never collides with Pomodoro ID', () {
      final id1 = NotificationService.instance.stableEventId('evt-123');
      final id2 = NotificationService.instance.stableEventId('evt-123');
      expect(id1, equals(id2));
      expect(id1, greaterThanOrEqualTo(0));
      expect(id1, lessThan(0x3fffffff));
    });
  });

  group('Audit Regression Tests', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('ReportEngine all-time (rangeDays=0) includes non-recurring events before 2000 and after now+1y', () {
      final cfg = ReportConfig(
        id: 'r_all',
        title: 'All Time Events',
        source: 'events',
        groupBy: 'category',
        metric: 'hours',
        rangeDays: 0,
        updatedAt: DateTime.utc(2026, 12, 29),
      );
      final ev1995 = TempoEvent(
        id: 'e1995',
        title: 'Legacy',
        startAt: DateTime.utc(1995, 5, 1, 10, 0),
        endAt: DateTime.utc(1995, 5, 1, 12, 0),
        tz: 'UTC',
        category: 'archive',
        updatedAt: DateTime.utc(1995, 5, 1),
      );
      final ev2035 = TempoEvent(
        id: 'e2035',
        title: 'Future',
        startAt: DateTime.utc(2035, 5, 1, 10, 0),
        endAt: DateTime.utc(2035, 5, 1, 13, 0),
        tz: 'UTC',
        category: 'future',
        updatedAt: DateTime.utc(2026, 12, 29),
      );
      final buckets = ReportEngine.compute(cfg, [ev1995, ev2035], const [], const []);
      expect(buckets.any((b) => b.label == 'archive' && b.value == 2.0), isTrue);
      expect(buckets.any((b) => b.label == 'future' && b.value == 3.0), isTrue);
    });

    test('AuthSyncService.restoreEvent clamps duration to <= 366 days', () async {
      final service = AuthSyncService();
      await service.initLocal(supabaseReady: false);
      final start = DateTime.utc(2026, 1, 1, 0, 0);
      final tooLong = TempoEvent(
        id: 'ev-long',
        title: 'Overlong',
        startAt: start,
        endAt: start.add(const Duration(days: 500)),
        tz: 'UTC',
        updatedAt: start,
      );
      await service.restoreEvent(tooLong);
      final restored = service.events.firstWhere((e) => e.id == 'ev-long');
      expect(restored.endAt.difference(restored.startAt).inDays, lessThanOrEqualTo(366));
    });

    test('AuthSyncService recurring task streak increments once per day and resets cleanly on uncheck', () async {
      final service = AuthSyncService();
      await service.initLocal(supabaseReady: false);
      await service.addTask('Daily Habit', recurrence: 'daily');
      final t0 = service.tasks.first;

      await service.toggleTask(t0);
      expect(service.tasks.first.done, isTrue);
      expect(service.tasks.first.streak, 1);
      expect(service.tasks.first.lastCompletedDate, isNotNull);

      await service.toggleTask(service.tasks.first);
      expect(service.tasks.first.done, isFalse);
      expect(service.tasks.first.streak, 0);
      expect(service.tasks.first.lastCompletedDate, isNull);
    });

    test('AuthSyncService.resetRecurringTasksIfNeeded zeroes broken daily streak after 2+ missed days', () async {
      final service = AuthSyncService();
      await service.initLocal(supabaseReady: false);
      final nowLocal = DateTime.now();
      final threeDaysAgo = DateTime(nowLocal.year, nowLocal.month, nowLocal.day - 3);
      service.tasks = [
        TempoTask(
          id: 't-daily',
          title: 'Stretch',
          recurrence: 'daily',
          done: true,
          streak: 5,
          lastCompletedDate: formatYmd(threeDaysAgo),
          createdAt: DateTime.now().toUtc(),
          updatedAt: DateTime.now().toUtc(),
        ),
      ];
      await service.resetRecurringTasksIfNeeded(pushRemote: false);
      expect(service.tasks.first.done, isFalse);
      expect(service.tasks.first.streak, 0);
    });

    test('resetRecurringTasksIfNeeded does not uncheck task completed on a future local date (timezone travel)', () async {
      final service = AuthSyncService();
      await service.initLocal(supabaseReady: false);
      final nowLocal = DateTime.now();
      final tomorrow = DateTime(nowLocal.year, nowLocal.month, nowLocal.day + 1);
      service.tasks = [
        TempoTask(
          id: 't-future',
          title: 'Travel Habit',
          recurrence: 'daily',
          done: true,
          streak: 3,
          lastCompletedDate: formatYmd(tomorrow),
          createdAt: DateTime.now().toUtc(),
          updatedAt: DateTime.now().toUtc(),
        ),
      ];
      await service.resetRecurringTasksIfNeeded(pushRemote: false);
      expect(service.tasks.first.done, isTrue);
      expect(service.tasks.first.streak, 3);
    });

    test('isValidSupabaseUrl rejects cleartext remote HTTP and accepts HTTPS/localhost', () {
      expect(isValidSupabaseUrl('https://abc.supabase.co'), isTrue);
      expect(isValidSupabaseUrl('http://127.0.0.1:54321'), isTrue);
      expect(isValidSupabaseUrl('http://localhost:54321'), isTrue);
      expect(isValidSupabaseUrl('http://evil.example.com'), isFalse);
      expect(isValidSupabaseUrl('not-a-url'), isFalse);
      expect(isValidSupabaseUrl(''), isFalse);
    });

    test('AuthSyncService.hasVisibleText rejects invisible Unicode fillers', () {
      expect(AuthSyncService.hasVisibleText('\u200B\uFEFF\u3164   '), isFalse);
      expect(AuthSyncService.hasVisibleText('🔥'), isTrue);
    });
  });

  group('TempoColors & CalendarGridHelper', () {
    test('TempoColorStore supports editable starter presets, custom categories, hex parsing, and per-event overrides', () async {
      SharedPreferences.setMockInitialValues({});
      final store = TempoColorStore.instance;
      store.resetInMemoryForTest();
      await store.load(force: true);

      // 5 clean public starter presets (no hardcoded personal courses)
      expect(store.categories.length, 5);
      expect(TempoColorStore.parseHexColor('#FF3366'), const Color(0xFFFF3366));
      expect(TempoColorStore.parseHexColor('0af'), const Color(0xFF00AAFF));
      expect(TempoColorStore.parseHexColor('not-hex'), isNull);
      expect(TempoColorStore.toHex(const Color(0xFFFF3366)), '#FF3366');

      // Add a custom category with a custom color
      final custom = await store.addOrUpdateCategory('Gym & Fitness', const Color(0xFF22C55E));
      expect(store.colorForCategory(custom.id), const Color(0xFF22C55E));
      expect(store.labelForCategory(custom.id), 'Gym & Fitness');

      // Per-event color override takes precedence over category color
      final now = DateTime.now().toUtc();
      final ev = TempoEvent(
        id: 'ev-custom-1',
        title: 'Leg Day',
        startAt: now,
        endAt: now.add(const Duration(hours: 1)),
        tz: 'UTC',
        category: custom.id,
        updatedAt: now,
      );
      expect(TempoColors.forEvent(ev), const Color(0xFF22C55E));
      await store.setEventColor(ev.id, const Color(0xFFE11D48));
      expect(TempoColors.forEvent(ev), const Color(0xFFE11D48));

      // Persists across reload
      store.resetInMemoryForTest();
      await store.load(force: true);
      expect(store.categories.any((c) => c.id == custom.id), isTrue);
      expect(TempoColors.forEvent(ev), const Color(0xFFE11D48));

      // Delete category & reset presets
      await store.deleteCategory(custom.id);
      expect(store.categories.any((c) => c.id == custom.id), isFalse);
      await store.resetToPresets();
      expect(store.categories.length, 5);
    });

    test('CalendarGridHelper.occurrencesForDay expands daily/weekly and honors hiddenCategories', () {
      final mon = DateTime(2027, 1, 4, 9, 30);
      final weekly = TempoEvent(
        id: 'w1',
        title: 'COL2016',
        startAt: mon.toUtc(),
        endAt: mon.add(const Duration(minutes: 80)).toUtc(),
        tz: 'Asia/Kolkata',
        category: 'study',
        recurrence: 'weekly',
        updatedAt: mon.toUtc(),
      );
      final daily = TempoEvent(
        id: 'd1',
        title: 'Morning Walk',
        startAt: DateTime(2027, 1, 4, 7, 0).toUtc(),
        endAt: DateTime(2027, 1, 4, 7, 30).toUtc(),
        tz: 'Asia/Kolkata',
        category: 'health',
        recurrence: 'daily',
        updatedAt: mon.toUtc(),
      );

      // Next Monday (2027-01-11) should have both
      final nextMon = CalendarGridHelper.occurrencesForDay([weekly, daily], DateTime(2027, 1, 11));
      expect(nextMon.length, 2);

      // Next Tuesday (2027-01-12) should only have daily
      final nextTue = CalendarGridHelper.occurrencesForDay([weekly, daily], DateTime(2027, 1, 12));
      expect(nextTue.length, 1);
      expect(nextTue.first.event.id, 'd1');

      // Filtering out 'study' hides weekly
      final filtered = CalendarGridHelper.occurrencesForDay(
        [weekly, daily],
        DateTime(2027, 1, 11),
        hiddenCategories: {'study'},
      );
      expect(filtered.length, 1);
      expect(filtered.first.event.id, 'd1');
    });

    test('CalendarGridHelper.layoutDayOccurrences assigns side-by-side columns for overlapping events', () {
      final day = DateTime(2027, 1, 4);
      EventOccurrence makeOcc(String id, int sh, int sm, int eh, int em) {
        final s = DateTime(day.year, day.month, day.day, sh, sm);
        final e = DateTime(day.year, day.month, day.day, eh, em);
        return EventOccurrence(
          event: TempoEvent(
            id: id,
            title: id,
            startAt: s.toUtc(),
            endAt: e.toUtc(),
            tz: 'UTC',
            updatedAt: s.toUtc(),
          ),
          startLocal: s,
          endLocal: e,
          day: day,
        );
      }

      final layout = CalendarGridHelper.layoutDayOccurrences([
        makeOcc('a', 9, 0, 10, 30),
        makeOcc('b', 9, 30, 11, 0),
        makeOcc('c', 13, 0, 14, 0),
      ]);
      expect(layout.length, 3);
      final a = layout.firstWhere((p) => p.occurrence.event.id == 'a');
      final b = layout.firstWhere((p) => p.occurrence.event.id == 'b');
      final c = layout.firstWhere((p) => p.occurrence.event.id == 'c');
      expect(a.colCount, 2);
      expect(b.colCount, 2);
      expect(a.col != b.col, isTrue);
      expect(c.colCount, 1);
      expect(c.col, 0);
    });
  });
}
