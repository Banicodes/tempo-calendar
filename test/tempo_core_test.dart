import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo_calendar/services/auth_sync_service.dart';
import 'package:tempo_calendar/models/models.dart';
import 'package:tempo_calendar/services/notification_service.dart';
import 'package:tempo_calendar/services/analytics_engine.dart';
import 'package:tempo_calendar/services/auto_scheduler.dart';
import 'package:tempo_calendar/services/forest_store.dart';
import 'package:tempo_calendar/services/goals_store.dart';
import 'package:tempo_calendar/services/ultra_os_store.dart';
import 'package:tempo_calendar/services/universe_store.dart';
import 'package:tempo_calendar/services/productivity_store.dart';
import 'package:tempo_calendar/services/report_engine.dart';
import 'package:tempo_calendar/main.dart';
import 'package:tempo_calendar/ui/tempo_theme.dart';
import 'package:tempo_calendar/services/quick_add_parser.dart';
import 'package:tempo_calendar/services/ics_codec.dart';
import 'package:tempo_calendar/services/schedule_analyzer.dart';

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

    test('CalendarGridHelper.snapMinutes snaps to 15-min increments and clamps bounds', () {
      expect(CalendarGridHelper.snapMinutes(0), 0);
      expect(CalendarGridHelper.snapMinutes(7), 0);
      expect(CalendarGridHelper.snapMinutes(8), 15);
      expect(CalendarGridHelper.snapMinutes(68), 75);
      expect(CalendarGridHelper.snapMinutes(-40), 0);
      expect(CalendarGridHelper.snapMinutes(25 * 60), 24 * 60 - 15);
    });

    test('CalendarGridHelper.findNextUp detects active, upcoming, and ignores past or hidden events', () {
      final now = DateTime(2027, 1, 4, 10, 15);
      final past = TempoEvent(
        id: 'p1',
        title: 'Early Standup',
        startAt: DateTime(2027, 1, 4, 8, 0).toUtc(),
        endAt: DateTime(2027, 1, 4, 9, 0).toUtc(),
        tz: 'UTC',
        category: 'meeting',
        updatedAt: now.toUtc(),
      );
      final active = TempoEvent(
        id: 'a1',
        title: 'Deep Work',
        startAt: DateTime(2027, 1, 4, 10, 0).toUtc(),
        endAt: DateTime(2027, 1, 4, 11, 0).toUtc(),
        tz: 'UTC',
        category: 'focus',
        updatedAt: now.toUtc(),
      );
      final upcoming = TempoEvent(
        id: 'u1',
        title: 'Design Sync',
        startAt: DateTime(2027, 1, 4, 11, 30).toUtc(),
        endAt: DateTime(2027, 1, 4, 12, 30).toUtc(),
        tz: 'UTC',
        category: 'work',
        updatedAt: now.toUtc(),
      );

      // Active event takes priority
      final r1 = CalendarGridHelper.findNextUp([past, active, upcoming], now);
      expect(r1, isNotNull);
      expect(r1!.isNow, isTrue);
      expect(r1.occurrence.event.id, 'a1');
      expect(r1.badgeText, '45m left');

      // Hiding active category surfaces upcoming
      final r2 = CalendarGridHelper.findNextUp([past, active, upcoming], now, hiddenCategories: {'focus'});
      expect(r2, isNotNull);
      expect(r2!.isNow, isFalse);
      expect(r2.occurrence.event.id, 'u1');
      expect(r2.badgeText, 'in 1h 15m');

      // Only past event returns null
      expect(CalendarGridHelper.findNextUp([past], now), isNull);
    });
  });

  group('v4.3.0 Security, Bug Fixes & New Engines', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      TempoColorStore.instance.resetInMemoryForTest();
    });

    test('isValidSupabaseUrl rejects userInfo credentials and accepts IPv6 loopback', () {
      expect(isValidSupabaseUrl('https://user:pass@example.supabase.co'), isFalse);
      expect(isValidSupabaseUrl('http://[::1]:54321'), isTrue);
      expect(isValidSupabaseUrl('http://example.com'), isFalse);
      expect(isValidSupabaseUrl('https://sgygeocmeefmbygwktmw.supabase.co'), isTrue);
    });

    test('TempoColorStore.parseHexColor rejects signed ints and scopes overrides by userId', () async {
      expect(TempoColorStore.parseHexColor('+12345'), isNull);
      expect(TempoColorStore.parseHexColor('-12345'), isNull);
      expect(TempoColorStore.parseHexColor('#FF3366'), const Color(0xFFFF3366));
      expect(TempoColorStore.parseHexColor('#0f8'), const Color(0xFF00FF88));

      await TempoColorStore.instance.load(force: true, userId: 'user-a');
      await TempoColorStore.instance.setEventColor('ev-1', const Color(0xFF10B981));
      expect(TempoColorStore.instance.eventColorOverride('ev-1'), const Color(0xFF10B981));

      await TempoColorStore.instance.load(force: true, userId: 'user-b');
      expect(TempoColorStore.instance.eventColorOverride('ev-1'), isNull);
    });

    test('CalendarGridHelper.occurrencesForDay renders overnight and multi-day events on subsequent days', () {
      final day1 = DateTime(2026, 6, 15, 22, 0);
      final day2 = DateTime(2026, 6, 16, 2, 0);
      final ev = TempoEvent(
        id: 'overnight-1',
        title: 'Late Night Deploy',
        startAt: day1.toUtc(),
        endAt: day2.toUtc(),
        tz: 'UTC',
        updatedAt: day1.toUtc(),
      );
      final occsDay1 = CalendarGridHelper.occurrencesForDay([ev], DateTime(2026, 6, 15));
      final occsDay2 = CalendarGridHelper.occurrencesForDay([ev], DateTime(2026, 6, 16));
      expect(occsDay1.length, 1);
      expect(occsDay1.first.startMinutes, 22 * 60);
      expect(occsDay2.length, 1);
      expect(occsDay2.first.startMinutes, 0);
      expect(occsDay2.first.endMinutes, 120);
    });

    test('TempoQuickParser extracts date, time, duration, category, hex color, location, priority, recurrence', () {
      final ref = DateTime(2026, 12, 29, 9, 0);
      final parsed = TempoQuickParser.parse(
        'Deep Work tomorrow 4pm 90m #focus #8B5CF6 @Desk !P1',
        referenceLocal: ref,
      );
      expect(parsed.title, 'Deep Work');
      expect(parsed.startLocal, DateTime(2026, 12, 30, 16, 0));
      expect(parsed.endLocal, DateTime(2026, 12, 30, 17, 30));
      expect(parsed.durationMins, 90);
      expect(parsed.category, 'focus');
      expect(parsed.colorHex, '#8B5CF6');
      expect(parsed.location, 'Desk');
      expect(parsed.priority, 'P1');

      final range = TempoQuickParser.parse('Sync 10:30am-11:15am daily', referenceLocal: ref);
      expect(range.startLocal, DateTime(2026, 12, 29, 10, 30));
      expect(range.endLocal, DateTime(2026, 12, 29, 11, 15));
      expect(range.recurrence, 'daily');
    });

    test('TempoIcsCodec exports RFC 5545 VCALENDAR with events, RRULE, COLOR, and focus logs', () {
      final ev = TempoEvent(
        id: 'ics-1',
        title: 'Build, Test; Ship',
        startAt: DateTime.utc(2026, 12, 29, 10, 0),
        endAt: DateTime.utc(2026, 12, 29, 11, 30),
        tz: 'UTC',
        category: 'work',
        colorHex: '#0EA5E9',
        recurrence: 'weekly',
        updatedAt: DateTime.utc(2026, 12, 29, 9, 0),
      );
      final log = FocusLog(
        id: 'fl-1',
        title: 'Algorithm Drill',
        loggedDate: DateTime(2026, 12, 29),
        minutes: 45,
        category: 'study',
        updatedAt: DateTime.utc(2026, 12, 29, 12, 0),
      );
      final ics = TempoIcsCodec.exportCalendar(events: [ev], focusLogs: [log], includeFocusLogs: true);
      expect(ics, contains('BEGIN:VCALENDAR'));
      expect(ics, contains(r'SUMMARY:Build\, Test\; Ship'));
      expect(ics, contains('COLOR:#0EA5E9'));
      expect(ics, contains('RRULE:FREQ=WEEKLY'));
      expect(ics, contains('[Focus 45m] Algorithm Drill'));
      expect(ics, contains('END:VCALENDAR'));
    });

    test('AuthSyncService.splitEvent divides a 90m block into two 40m sessions with 10m break and preserves colorHex', () async {
      final service = AuthSyncService();
      await service.initLocal(supabaseReady: false);
      final start = DateTime(2026, 12, 29, 14, 0);
      final id = await service.addEvent(
        title: 'System Design',
        startLocal: start,
        endLocal: start.add(const Duration(minutes: 90)),
        category: 'study',
        colorHex: '#EC4899',
      );
      final ev = service.events.firstWhere((e) => e.id == id);
      final part2Id = await service.splitEvent(ev, breakMins: 10);
      expect(part2Id, isNotNull);
      expect(service.events.length, 2);
      final p1 = service.events.firstWhere((e) => e.id == id);
      final p2 = service.events.firstWhere((e) => e.id == part2Id);
      expect(p1.title, 'System Design (Part 1)');
      expect(p2.title, 'System Design (Part 2)');
      expect(p1.endAt.difference(p1.startAt).inMinutes, 40);
      expect(p2.startAt.difference(p1.endAt).inMinutes, 10);
      expect(p2.endAt.difference(p2.startAt).inMinutes, 40);
      expect(p2.colorHex, '#EC4899');
    });

    test('TempoEvent defaults to 30m notification reminder and supports alarm mode, all-day, and completion', () {
      final now = DateTime.utc(2026, 12, 29, 10, 0);
      final ev = TempoEvent(
        id: 'rem-1',
        title: 'Flight Check-in',
        startAt: now,
        endAt: now.add(const Duration(minutes: 45)),
        tz: 'UTC',
        reminderMins: 30,
        reminderMode: 'alarm',
        isAllDay: true,
        completed: true,
        updatedAt: now,
      );
      final json = ev.toJson();
      expect(json['reminder_mins'], 30);
      expect(json['reminder_mode'], 'alarm');
      expect(json['is_all_day'], isTrue);
      expect(json['completed'], isTrue);
      final roundTrip = TempoEvent.fromJson(json);
      expect(roundTrip.reminderMins, 30);
      expect(roundTrip.reminderMode, 'alarm');
      expect(roundTrip.isAllDay, isTrue);
      expect(roundTrip.completed, isTrue);
    });

    test('CalendarGridHelper supports weekdays & monthly recurrence and nextQuarterHour rounding', () {
      expect(CalendarGridHelper.nextQuarterHour(DateTime(2026, 12, 29, 14, 7)), DateTime(2026, 12, 29, 14, 15));
      expect(CalendarGridHelper.nextQuarterHour(DateTime(2026, 12, 29, 14, 15)), DateTime(2026, 12, 29, 14, 30));
      expect(CalendarGridHelper.nextQuarterHour(DateTime(2026, 12, 29, 14, 46)), DateTime(2026, 12, 29, 15, 0));

      final mon = DateTime(2026, 6, 1, 9, 0); // Monday
      final weekdayEv = TempoEvent(
        id: 'wd-1',
        title: 'Standup',
        startAt: mon.toUtc(),
        endAt: mon.add(const Duration(minutes: 15)).toUtc(),
        tz: 'UTC',
        recurrence: 'weekdays',
        updatedAt: mon.toUtc(),
      );
      expect(CalendarGridHelper.occurrencesForDay([weekdayEv], DateTime(2026, 6, 5)).length, 1); // Fri
      expect(CalendarGridHelper.occurrencesForDay([weekdayEv], DateTime(2026, 6, 6)), isEmpty); // Sat
      expect(CalendarGridHelper.occurrencesForDay([weekdayEv], DateTime(2026, 6, 7)), isEmpty); // Sun
    });

    test('AuthSyncService.duplicateEvent & findNextFreeSlot work without overlapping busy blocks', () async {
      final service = AuthSyncService();
      await service.initLocal(supabaseReady: false);
      final futureDay = DateTime(2027, 1, 15);
      final id = await service.addEvent(
        title: 'Morning Block',
        startLocal: DateTime(2027, 1, 15, 9, 0),
        endLocal: DateTime(2027, 1, 15, 10, 0),
        reminderMins: 15,
        reminderMode: 'alarm',
      );
      final orig = service.events.firstWhere((e) => e.id == id);
      final copyId = await service.duplicateEvent(orig);
      final copy = service.events.firstWhere((e) => e.id == copyId);
      expect(copy.title, 'Morning Block (Copy)');
      expect(copy.reminderMode, 'alarm');
      expect(copy.reminderMins, 15);

      final slot = service.findNextFreeSlot(futureDay, durationMins: 30, bufferMins: 0);
      // 9-10 and 10-11 are occupied -> next free slot is 11:00
      expect(slot.hour, 11);
      expect(slot.minute, 0);
    });

    test('ScheduleAnalyzer finds free slots between classes, detects conflicts, and exports AI snapshot', () {
      final day = DateTime(2026, 12, 30);
      final ev1 = TempoEvent(
        id: 'c1',
        title: 'Morning Class',
        startAt: DateTime(2026, 12, 30, 9, 0).toUtc(),
        endAt: DateTime(2026, 12, 30, 10, 30).toUtc(),
        category: 'study',
        tz: 'UTC',
        updatedAt: day,
      );
      final ev2 = TempoEvent(
        id: 'c2',
        title: 'Lab Overlap',
        startAt: DateTime(2026, 12, 30, 10, 0).toUtc(),
        endAt: DateTime(2026, 12, 30, 11, 30).toUtc(),
        category: 'study',
        tz: 'UTC',
        updatedAt: day,
      );
      final ev3 = TempoEvent(
        id: 'c3',
        title: 'Evening Seminar',
        startAt: DateTime(2026, 12, 30, 15, 0).toUtc(),
        endAt: DateTime(2026, 12, 30, 16, 0).toUtc(),
        category: 'work',
        tz: 'UTC',
        updatedAt: day,
      );

      final slots = ScheduleAnalyzer.freeSlotsForDay(events: [ev1, ev2, ev3], day: day);
      // 08:00-09:00 (60m), 11:30-15:00 (210m), 16:00-22:00 (360m)
      expect(slots.length, 3);
      expect(slots[0].minutes, 60);
      expect(slots[1].minutes, 210);
      expect(slots[2].minutes, 360);

      final analysis = ScheduleAnalyzer.analyzeRange(events: [ev1, ev2, ev3], startDay: day, days: 1);
      expect(analysis.conflicts.length, 1);
      expect(analysis.conflicts.first.overlapMinutes, 30);
      expect(analysis.longestFreeSlotToday?.minutes, 360);
      expect(analysis.deepWorkPercent, 100);

      final snap = ScheduleAnalyzer.buildAiPlanningSnapshot(
        events: [ev1, ev2, ev3],
        tasks: [TempoTask(id: 't1', title: 'Finish Assignment', durationMins: 45, priority: 'P1', mit: true, createdAt: day, updatedAt: day)],
        now: day,
        days: 1,
      );
      expect(snap.contains('Finish Assignment'), isTrue);
      expect(snap.contains('apply_schedule_plan'), isTrue);
      expect(snap.contains('free_slots'), isTrue);
    });

    test('TempoColorStore cloud sync merges custom categories, overrides presets, honors deletes, and fires hooks', () async {
      TempoColorStore.instance.resetInMemoryForTest();
      final upserted = <String>[];
      final deleted = <String>[];
      TempoColorStore.instance.onCloudUpsertCategory = (cat) async => upserted.add('${cat.id}:${TempoColorStore.toHex(cat.color)}');
      TempoColorStore.instance.onCloudDeleteCategory = (id) async => deleted.add(id);

      // Empty cloud list preserves default presets
      await TempoColorStore.instance.applyCloudCategories(const []);
      expect(TempoColorStore.instance.categories.length, TempoColorStore.defaultPresets.length);

      // Cloud rows add custom categories, recolor a preset, and hide a soft-deleted preset
      await TempoColorStore.instance.applyCloudCategories([
        {'id': 'health', 'label': 'Health & Walk', 'color_hex': '#10B981', 'deleted': false},
        {'id': 'study', 'label': 'Academics', 'color_hex': '#2563EB', 'deleted': false},
        {'id': 'meeting', 'label': 'Meeting', 'color_hex': '#F59E0B', 'deleted': true},
      ]);
      expect(TempoColorStore.instance.labelForCategory('health'), 'Health & Walk');
      expect(TempoColorStore.toHex(TempoColorStore.instance.colorForCategory('study')), '#2563EB');
      expect(TempoColorStore.instance.categories.any((c) => c.id == 'meeting'), isFalse);

      // Local mutations invoke cloud hooks
      await TempoColorStore.instance.addOrUpdateCategory('Meals', const Color(0xFFF59E0B));
      expect(upserted, contains('meals:#F59E0B'));
      await TempoColorStore.instance.deleteCategory('meals');
      expect(deleted, contains('meals'));
    });

    test('v4.4.0 Programmable ReportEngine filters by course code, custom/upcoming dates, combined source, and exports Markdown', () {
      final now = DateTime(2026, 12, 29, 10, 0);
      final events = [
        TempoEvent(
          id: 'e1',
          title: 'COL2016: Computer Architecture',
          startAt: DateTime(2027, 1, 4, 9, 30).toUtc(),
          endAt: DateTime(2027, 1, 4, 10, 50).toUtc(),
          tz: 'Asia/Kolkata',
          category: 'study',
          colorHex: '#6366F1',
          updatedAt: now.toUtc(),
        ),
        TempoEvent(
          id: 'e2',
          title: 'SBL1100: Intro to Biology',
          startAt: DateTime(2027, 1, 5, 8, 0).toUtc(),
          endAt: DateTime(2027, 1, 5, 8, 50).toUtc(),
          tz: 'Asia/Kolkata',
          category: 'study',
          updatedAt: now.toUtc(),
        ),
      ];
      final tasks = [
        TempoTask(
          id: 't1',
          title: 'COL2016 Lab 1',
          durationMins: 90,
          category: 'study',
          priority: 'P1',
          done: false,
          createdAt: now.toUtc(),
          updatedAt: now.toUtc(),
        ),
        TempoTask(
          id: 't2',
          title: 'Buy groceries',
          durationMins: 30,
          category: 'personal',
          priority: 'P3',
          done: true,
          createdAt: now.toUtc(),
          updatedAt: now.toUtc(),
        ),
      ];

      final cfg = ReportConfig(
        id: 'r1',
        title: 'COL2016 Tracker',
        source: 'combined',
        groupBy: 'source',
        metric: 'minutes',
        rangeMode: 'custom',
        startDate: '2026-12-29',
        endDate: '2027-01-10',
        chartType: 'list',
        titleQuery: 'COL2016',
        statusFilter: 'open',
        colorHex: '#0EA5E9',
        updatedAt: now.toUtc(),
      );

      final rt = ReportConfig.fromJson(cfg.toJson());
      expect(rt.rangeMode, 'custom');
      expect(rt.startDate, '2026-12-29');
      expect(rt.endDate, '2027-01-10');
      expect(rt.chartType, 'list');
      expect(rt.titleQuery, 'COL2016');
      expect(rt.statusFilter, 'open');
      expect(rt.colorHex, '#0EA5E9');

      final res = ReportEngine.computeFull(cfg, events, tasks, const [], nowOverride: now);
      expect(res.items.length, 2);
      expect(res.totalValue, 170.0);
      expect(res.unitLabel, 'm');
      final md = ReportEngine.toMarkdown(cfg, res);
      expect(md, contains('COL2016: Computer Architecture'));
      expect(md, contains('COL2016 Lab 1'));
      expect(md, isNot(contains('SBL1100')));
    });

    test('v4.4.0 FocusLog copyWith, manual backfilled dates, and mode grouping in ReportEngine', () {
      final now = DateTime(2026, 12, 29, 10, 0);
      final base = FocusLog(
        id: 'fl-1',
        title: 'COL2016 Lab 1',
        loggedDate: DateTime(2026, 12, 28),
        minutes: 45,
        category: 'study',
        mode: 'manual',
        pomodoros: 2,
        updatedAt: now.toUtc(),
      );
      final edited = base.copyWith(minutes: 60, mode: 'stopwatch');
      expect(edited.id, 'fl-1');
      expect(edited.minutes, 60);
      expect(edited.mode, 'stopwatch');
      expect(edited.category, 'study');

      final roundTrip = FocusLog.fromJson(edited.toJson());
      expect(roundTrip.minutes, 60);
      expect(roundTrip.mode, 'stopwatch');
      expect(roundTrip.loggedDate, DateTime(2026, 12, 28));

      final logs = [
        base,
        FocusLog(
          id: 'fl-2',
          title: 'COL2016 Reading',
          loggedDate: DateTime(2026, 12, 29),
          minutes: 30,
          category: 'study',
          mode: 'pomodoro',
          pomodoros: 1,
          updatedAt: now.toUtc(),
        ),
      ];
      final cfg = ReportConfig(
        id: 'rep-focus-mode',
        title: 'Focus by Mode',
        source: 'focus_logs',
        groupBy: 'mode',
        metric: 'minutes',
        rangeMode: 'past',
        rangeDays: 7,
        titleQuery: 'COL2016',
        updatedAt: now.toUtc(),
      );
      final res = ReportEngine.computeFull(cfg, const [], const [], logs, nowOverride: now);
      expect(res.items.length, 2);
      expect(res.totalValue, closeTo(75.0, 0.01));
      expect(res.buckets.firstWhere((b) => b.label.toLowerCase() == 'manual').value, closeTo(45.0, 0.01));
      expect(res.buckets.firstWhere((b) => b.label.toLowerCase() == 'pomodoro').value, closeTo(30.0, 0.01));
    });

    test('v4.5.0 AnalyticsEngine computes 12-week heatmap, streaks, WoW delta, Planned vs Actual, rhythm, and CSV/MD export', () {
      final now = DateTime(2026, 12, 29, 10, 0);
      final events = [
        TempoEvent(
          id: 'ae1',
          title: 'COL2016 Lecture',
          startAt: DateTime(2026, 12, 29, 9, 0).toUtc(),
          endAt: DateTime(2026, 12, 29, 11, 0).toUtc(),
          tz: 'Asia/Kolkata',
          category: 'study',
          updatedAt: now.toUtc(),
        ),
      ];
      final tasks = [
        TempoTask(
          id: 'at1',
          title: 'Daily CP Problem',
          durationMins: 60,
          category: 'study',
          priority: 'P1',
          recurrence: 'daily',
          streak: 4,
          done: true,
          createdAt: now.toUtc(),
          updatedAt: now.toUtc(),
        ),
      ];
      final logs = [
        FocusLog(id: 'al1', title: 'COL2016', loggedDate: DateTime(2026, 12, 29), minutes: 90, category: 'study', mode: 'pomodoro', pomodoros: 3, updatedAt: now.toUtc()),
        FocusLog(id: 'al2', title: 'COL2016', loggedDate: DateTime(2026, 12, 28), minutes: 60, category: 'study', mode: 'manual', pomodoros: 2, updatedAt: now.toUtc()),
        FocusLog(id: 'al3', title: 'Old Session', loggedDate: DateTime(2026, 12, 20), minutes: 30, category: 'focus', mode: 'stopwatch', pomodoros: 1, updatedAt: now.toUtc()),
      ];

      final hm = AnalyticsEngine.computeHeatmap(events, logs, nowOverride: now);
      expect(hm.days.length, 84);
      expect(hm.currentStreakDays, 2);
      expect(hm.longestStreakDays, 2);
      expect(hm.activeDaysLast30, 3);

      final wow = AnalyticsEngine.computeWeeklyComparison(events, tasks, logs, nowOverride: now);
      expect(wow.thisWeekFocusHours, closeTo(2.5, 0.01));
      expect(wow.lastWeekFocusHours, closeTo(0.5, 0.01));
      expect(wow.focusDeltaHours, closeTo(2.0, 0.01));
      expect(wow.completedTasksCount, 1);

      final pva = AnalyticsEngine.computePlannedVsActual(events, tasks, logs, days: 7, nowOverride: now);
      final studyRow = pva.firstWhere((r) => r.category == 'study');
      expect(studyRow.plannedHours, closeTo(3.0, 0.01)); // 2h event + 1h task
      expect(studyRow.actualHours, closeTo(2.5, 0.01)); // 90m + 60m

      final rhythm = AnalyticsEngine.computeRhythm(events, logs, days: 30, nowOverride: now);
      expect(rhythm.avgSessionMins, closeTo(60.0, 0.01));
      expect(rhythm.peakDayLabel, isNot('—'));

      final csv = AnalyticsEngine.exportCsv(events: events, tasks: tasks, logs: logs);
      expect(csv, contains('focus_log,2026-12-29,COL2016,study,90,pomodoro'));
      expect(csv, contains('event,'));
      expect(csv, contains('task,'));

      final md = AnalyticsEngine.exportExecutiveMarkdown(
        events: events,
        tasks: tasks,
        logs: logs,
        weeklyGoalHours: 14,
        nowOverride: now,
      );
      expect(md, contains('# Tempo Productivity Report (2026-12-29)'));
      expect(md, contains('Planned vs. Actual (7d)'));
    });
  });

  group('v5.0.0 Focus Forest & Productivity OS stores', () {
    test('ForestStore has 68 unique Forest-inspired species across 5 categories, coin math, unlock/equip, and withered trees', () async {
      expect(ForestStore.catalog.length, 68);
      expect(ForestStore.catalog.map((s) => s.category).toSet(), containsAll(['classic', 'flowers', 'exotic', 'fantasy', 'seasonal']));
      expect(ForestStore.catalog.any((s) => s.id == 'wisteria'), isTrue);
      expect(ForestStore.catalog.any((s) => s.id == 'starburst'), isTrue);
      expect(ForestStore.catalog.any((s) => s.id == 'treehouse'), isTrue);
      expect(ForestStore.catalog.any((s) => s.id == 'choco_cake'), isTrue);
      final ids = ForestStore.catalog.map((s) => s.id).toSet();
      expect(ids.length, 68);

      expect(ForestStore.coinsForMinutes(0), 0);
      expect(ForestStore.coinsForMinutes(25), 35); // round(30)+5
      expect(ForestStore.coinsForMinutes(60), 97); // round(72)+25

      final store = ForestStore.instance;
      store.coins = 200;
      store.unlockedIds = {'oak', 'pine'};
      store.activeSpeciesId = 'oak';
      store.plantedTrees = [];

      final unlockedBirch = await store.unlockSpecies('birch'); // cost 120
      expect(unlockedBirch, isTrue);
      expect(store.coins, 80);
      expect(store.activeSpeciesId, 'birch');

      final unlockedWorldtree = await store.unlockSpecies('worldtree'); // cost 1800
      expect(unlockedWorldtree, isFalse);

      final healthy = await store.plantTree(title: 'OS Study', minutes: 45, category: 'study');
      expect(healthy.withered, isFalse);
      expect(healthy.coinsEarned, ForestStore.coinsForMinutes(45));

      // v7.2.0 Day / Week / Month / Year period bounds, stepping, labels & health filters
      final dec29 = DateTime(2026, 12, 29, 14, 0); // Tuesday
      final sampleTrees = [
        PlantedTree(id: 't1', speciesId: 'oak', title: 'Today Grown', category: 'study', minutes: 45, plantedAt: DateTime(2026, 12, 29, 10, 0), withered: false, coinsEarned: 66),
        PlantedTree(id: 't2', speciesId: 'sakura', title: 'Today Withered', category: 'study', minutes: 10, plantedAt: DateTime(2026, 12, 29, 11, 0), withered: true, coinsEarned: 0),
        PlantedTree(id: 't3', speciesId: 'pine', title: 'Prev Week Grown', category: 'focus', minutes: 60, plantedAt: DateTime(2026, 12, 22, 9, 0), withered: false, coinsEarned: 97),
        PlantedTree(id: 't4', speciesId: 'maple', title: 'Prev Month Grown', category: 'focus', minutes: 30, plantedAt: DateTime(2026, 11, 15, 9, 0), withered: false, coinsEarned: 41),
        PlantedTree(id: 't5', speciesId: 'wisteria', title: 'Prev Year Grown', category: 'study', minutes: 50, plantedAt: DateTime(2025, 6, 10, 9, 0), withered: false, coinsEarned: 72),
      ];
      expect(ForestStore.filterTrees(sampleTrees, period: ForestPeriod.day, anchor: dec29).length, 2);
      expect(ForestStore.filterTrees(sampleTrees, period: ForestPeriod.day, anchor: dec29, health: ForestHealthFilter.healthy).length, 1);
      expect(ForestStore.filterTrees(sampleTrees, period: ForestPeriod.day, anchor: dec29, health: ForestHealthFilter.withered).single.id, 't2');
      expect(ForestStore.filterTrees(sampleTrees, period: ForestPeriod.week, anchor: dec29).length, 2);
      final prevWeek = ForestStore.stepAnchor(ForestPeriod.week, dec29, -1);
      expect(ForestStore.filterTrees(sampleTrees, period: ForestPeriod.week, anchor: prevWeek).single.id, 't3');
      expect(ForestStore.filterTrees(sampleTrees, period: ForestPeriod.month, anchor: dec29).length, 3);
      final prevMonth = ForestStore.stepAnchor(ForestPeriod.month, dec29, -1);
      expect(ForestStore.filterTrees(sampleTrees, period: ForestPeriod.month, anchor: prevMonth).single.id, 't4');
      expect(ForestStore.filterTrees(sampleTrees, period: ForestPeriod.year, anchor: dec29).length, 4);
      final prevYear = ForestStore.stepAnchor(ForestPeriod.year, dec29, -1);
      expect(ForestStore.filterTrees(sampleTrees, period: ForestPeriod.year, anchor: prevYear).single.id, 't5');
      expect(ForestStore.filterTrees(sampleTrees, period: ForestPeriod.all, anchor: dec29).length, 5);
      expect(ForestStore.periodLabel(ForestPeriod.day, dec29, nowOverride: dec29), 'Today · Dec 29');
      expect(ForestStore.periodLabel(ForestPeriod.week, dec29, nowOverride: dec29), 'Dec 28, 2026 – Jan 3, 2027');
      expect(ForestStore.periodLabel(ForestPeriod.month, dec29, nowOverride: dec29), 'December 2026');
      expect(ForestStore.periodLabel(ForestPeriod.year, dec29, nowOverride: dec29), '2026');
      expect(ForestStore.isCurrentPeriod(ForestPeriod.week, dec29, nowOverride: dec29), isTrue);
      expect(ForestStore.isCurrentPeriod(ForestPeriod.week, prevWeek, nowOverride: dec29), isFalse);
      expect(store.healthyTreesCount, 1);

      final withered = await store.plantTree(title: 'Interrupted', minutes: 10, withered: true);
      expect(withered.withered, isTrue);
      expect(withered.coinsEarned, 0);
      expect(store.witheredTreesCount, 1);

      final combined = store.combinedForest([
        FocusLog(
          id: 'hist-1',
          title: 'Legacy Math Sprint',
          category: 'study',
          mode: 'pomodoro',
          minutes: 30,
          pomodoros: 1,
          loggedDate: DateTime(2026, 12, 20),
          updatedAt: DateTime(2026, 12, 20),
          deleted: false,
        ),
      ]);
      expect(combined.length, 3);
      expect(combined.any((t) => t.title == 'Legacy Math Sprint'), isTrue);
    });

    test('ProductivityStore countdowns, templates, workload, and reflections', () async {
      final now = DateTime(2026, 12, 29);
      final cd = TempoCountdown(
        id: 'c1',
        title: 'Midterm Exam',
        targetDate: DateTime(2027, 1, 12),
      );
      expect(cd.daysRemaining(now: now), 14);
      expect(cd.formattedRemaining(now: now), '14d left');
      expect(cd.formattedRemaining(now: now, inWeeks: true), '2.0w');
      final cdRt = TempoCountdown.fromJson(cd.toJson());
      expect(cdRt.title, 'Midterm Exam');
      expect(cdRt.daysRemaining(now: now), 14);

      expect(ProductivityStore.builtInTemplates.length, 3);
      final store = ProductivityStore.instance;
      store.dailyCapacityHours = 6.0;
      store.reflections = [];
      await store.logReflection(sessionTitle: 'Algo', minutes: 50, quality: 5, energyAfter: 'energized');
      await store.logReflection(sessionTitle: 'Notes', minutes: 30, quality: 3, energyAfter: 'steady');
      expect(store.averageSessionQuality, closeTo(4.0, 0.01));

      final ev = TempoEvent(
        id: 'e1',
        title: 'Lecture',
        startAt: DateTime(2026, 12, 29, 9, 0),
        endAt: DateTime(2026, 12, 29, 13, 0),
        tz: 'Asia/Kolkata',
        isAllDay: false,
        category: 'study',
        notes: '',
        recurrence: 'none',
        updatedAt: DateTime(2026, 12, 29),
        deleted: false,
      );
      final tk = TempoTask(
        id: 't1',
        title: 'Lab',
        durationMins: 180,
        category: 'study',
        priority: 'P1',
        done: false,
        recurrence: 'none',
        notes: '',
        createdAt: DateTime(2026, 12, 29),
        updatedAt: DateTime(2026, 12, 29),
        deleted: false,
      );
      final snap = store.computeWorkloadForDay(now, [ev], [tk]);
      expect(snap.scheduledHours, closeTo(4.0, 0.01));
      expect(snap.openTasksHours, closeTo(3.0, 0.01));
      expect(snap.isOverbooked, isTrue);
    });
  });

  group('v5.1.0 AutoScheduler & Goals/XP/Habits', () {
    test('AutoScheduler finds free gaps and slots P1 tasks before P3 with buffer', () {
      final day = DateTime(2026, 12, 30);
      final ev = TempoEvent(
        id: 'ev-block',
        title: 'Morning Lecture',
        startAt: DateTime(2026, 12, 30, 9, 0),
        endAt: DateTime(2026, 12, 30, 11, 0),
        tz: 'Asia/Kolkata',
        isAllDay: false,
        category: 'study',
        notes: '',
        recurrence: 'none',
        updatedAt: day,
        deleted: false,
      );
      final p3 = TempoTask(
        id: 't-low',
        title: 'Clean Inbox',
        durationMins: 30,
        category: 'personal',
        priority: 'P3',
        done: false,
        recurrence: 'none',
        notes: '',
        createdAt: day,
        updatedAt: day,
        deleted: false,
      );
      final p1 = TempoTask(
        id: 't-hi',
        title: 'COL2016 Assignment',
        durationMins: 45,
        category: 'study',
        priority: 'P1',
        done: false,
        recurrence: 'none',
        notes: '',
        createdAt: day,
        updatedAt: day,
        deleted: false,
      );

      final res = AutoScheduler.planDay(
        day: day,
        events: [ev],
        tasks: [p3, p1],
        workStartHour: 8,
        workEndHour: 13,
        bufferMinutes: 10,
        nowOverride: DateTime(2026, 12, 30, 7, 0),
      );
      expect(res.proposals.length, 2);
      expect(res.proposals.first.task.title, 'COL2016 Assignment');
      expect(res.proposals.first.startLocal.hour, 8);
      expect(res.proposals.first.startLocal.minute, 0);
      expect(res.proposals.last.task.title, 'Clean Inbox');
      expect(res.proposals.last.startLocal.hour, 11);
    });

    test('GoalsStore computes RPG XP levels, auto-tracks weekly goal hours, and toggles habit dates', () async {
      final now = DateTime(2026, 12, 29);
      final log = FocusLog(
        id: 'l-xp',
        title: 'COL2016 Lab Prep',
        category: 'study',
        mode: 'pomodoro',
        minutes: 120,
        pomodoros: 4,
        loggedDate: now,
        updatedAt: now,
        deleted: false,
      );
      final task = TempoTask(
        id: 't-xp',
        title: 'Daily Reading',
        durationMins: 30,
        category: 'study',
        priority: 'P2',
        done: true,
        recurrence: 'daily',
        notes: '',
        createdAt: now,
        updatedAt: now,
        deleted: false,
      );
      final xp = GoalsStore.computeXp(logs: [log], tasks: [task], healthyTrees: 4);
      expect(xp.totalXp, 120 * 2 + 35 + 4 * 25); // 375 XP
      expect(xp.level, 2);

      final goal = TempoGoal(
        id: 'g1',
        title: 'Master OS',
        category: 'study',
        keywordFilter: 'COL2016',
        targetHoursPerWeek: 5.0,
        createdAt: now,
      );
      expect(goal.weeklyLoggedHours([log], nowOverride: now), closeTo(2.0, 0.01));

      await GoalsStore.instance.toggleHabitDate('t-xp', now);
      expect(GoalsStore.instance.isHabitChecked('t-xp', now), isTrue);
      await GoalsStore.instance.toggleHabitDate('t-xp', now);
      expect(GoalsStore.instance.isHabitChecked('t-xp', now), isFalse);
    });
  });

  group('v6.0.0 Tempo Universe engines & stores', () {
    test('FSRS FlashCard stability grows on Good/Easy and shrinks on Again', () {
      final now = DateTime(2026, 12, 29, 10, 0);
      final card = FlashCard(
        id: 'fc-1',
        deck: 'OS',
        front: 'What is thrashing?',
        back: 'Excessive paging reducing CPU utilization.',
        dueAt: now,
      );
      expect(card.isDue(now: now), isTrue);
      final good1 = card.reviewed(3, now: now);
      expect(good1.reps, 1);
      expect(good1.stabilityDays, 3.0);
      expect(good1.dueAt.isAfter(now.add(const Duration(days: 2))), isTrue);

      final easy2 = good1.reviewed(4, now: now);
      expect(easy2.stabilityDays, greaterThan(good1.stabilityDays));

      final again = easy2.reviewed(1, now: now);
      expect(again.lapses, 1);
      expect(again.stabilityDays, lessThan(easy2.stabilityDays));
    });

    test('Retrospective Syllabus ranks redder and older topics higher', () {
      final now = DateTime(2026, 12, 29);
      const redOld = SyllabusTopic(
        id: 's1',
        course: 'Algo',
        title: 'Dynamic Programming',
        weightage: 20,
        logs: [RevisionLog(dateYmd: '2026-12-20', confidence: 'red')],
      );
      const greenNew = SyllabusTopic(
        id: 's2',
        course: 'Algo',
        title: 'Binary Search',
        weightage: 10,
        logs: [RevisionLog(dateYmd: '2026-12-29', confidence: 'green')],
      );
      expect(redOld.urgencyScore(now: now), greaterThan(greenNew.urgencyScore(now: now)));
    });

    test('WorldClockZone converts UTC to IST (+330) and scores work hours accurately', () {
      const ist = WorldClockZone(id: 'z-ist', label: 'IST', city: 'Hyderabad', utcOffsetMinutes: 330);
      expect(ist.offsetBadge, 'UTC+5:30');
      final utcNoon = DateTime.utc(2026, 12, 29, 12, 0);
      final local = ist.convertUtc(utcNoon);
      expect(local.hour, 17);
      expect(local.minute, 30);
      expect(ist.hourScore(10), 1.0);
      expect(ist.hourScore(20), 0.5);
      expect(ist.hourScore(3), 0.0);
    });

    test('Focus Pulse grades deep work sessions and Fragmentation Diagnostic measures Swiss-cheese gaps', () {
      final now = DateTime(2026, 12, 29, 10, 0);
      final logs = [
        FocusLog(
          id: 'fl1',
          title: 'Deep Compiler Lab',
          minutes: 60,
          category: 'study',
          mode: 'pomodoro',
          pomodoros: 2,
          loggedDate: now,
          updatedAt: now,
          deleted: false,
        ),
      ];
      final pulse = UniverseEngines.computeFocusPulse(logs, days: 7, nowOverride: now);
      expect(pulse.grade, 'A+');
      expect(pulse.pulseScore, closeTo(100.0, 0.01));

      final events = [
        TempoEvent(
          id: 'ev-m1',
          title: 'Team Standup',
          startAt: DateTime(2026, 12, 29, 10, 0).toUtc(),
          endAt: DateTime(2026, 12, 29, 11, 0).toUtc(),
          tz: 'UTC',
          category: 'work',
          location: '',
          notes: '',
          recurrence: 'none',
          isAllDay: false,
          completed: false,
          updatedAt: now,
          deleted: false,
        ),
        TempoEvent(
          id: 'ev-m2',
          title: 'Design Sync',
          startAt: DateTime(2026, 12, 29, 12, 0).toUtc(),
          endAt: DateTime(2026, 12, 29, 13, 0).toUtc(),
          tz: 'UTC',
          category: 'work',
          location: '',
          notes: '',
          recurrence: 'none',
          isAllDay: false,
          completed: false,
          updatedAt: now,
          deleted: false,
        ),
      ];
      final frag = UniverseEngines.computeFragmentation(day: now, events: events);
      expect(frag.deepBlocksCount, 1); // 13:00-18:00 (5h)
      expect(frag.deepFocusMins, 300);
      expect(frag.fragmentedMins, 120); // 09:00-10:00 (60m) + 11:00-12:00 (60m)
      expect(frag.meetingTransitions, 2);
      expect(frag.estimatedSwitchCostMins, 30);
    });

    test('Spiciness Breaker, Interstitial Journal tags, Rewards Shop, Shields, Contacts & Forest Biomes', () async {
      SharedPreferences.setMockInitialValues({});
      final steps1 = UniverseEngines.breakDownTaskOffline('Study OS chapter', 1);
      final steps5 = UniverseEngines.breakDownTaskOffline('Study OS chapter', 5);
      expect(steps1.length, 2);
      expect(steps5.length, greaterThan(steps1.length));

      expect(JournalEntry.extractTags('Done with #os and #DSA-lab!'), containsAll(['os', 'dsa-lab']));

      final u = UniverseStore.instance;
      await u.addJournalEntry('Wrapped up #quant sprint', kind: 'win');
      expect(u.journalEntries.first.tags, contains('quant'));

      await u.toggleGridCell('2026-12-29|10:00', u.subjects.first.id);
      expect(u.studyGridCells['2026-12-29|10:00'], u.subjects.first.id);

      final claimed = await u.claimReward(u.rewards.first.id, 1000);
      expect(claimed, isTrue);
      expect(u.spentXp, greaterThanOrEqualTo(u.rewards.first.costXp));

      final boughtShield = await u.buyStreakShield(1000);
      expect(boughtShield, isTrue);
      expect(u.streakShields, 2);

      await u.setPauseMode(true);
      expect(u.pauseModeActive, isTrue);

      await u.addContact('Mentor Arjun', cadenceDays: 7);
      expect(u.contacts.any((c) => c.name == 'Mentor Arjun'), isTrue);

      final trophies = UniverseEngines.evaluateTrophies(
        logs: const [],
        tasks: const [],
        healthyTrees: 1,
        journalCount: 1,
        flashcardsReviewed: 0,
      );
      expect(trophies.firstWhere((t) => t.id == 'first_seed').unlocked, isTrue);

      // Forest Island Biomes unlock & equip
      final fs = ForestStore.instance;
      fs.coins = 500;
      final unlockedBiome = await fs.unlockBiome('kyoto');
      expect(unlockedBiome, isTrue);
      expect(fs.activeBiomeId, 'kyoto');
    });
  });

  group('v7.0.0 Tempo Ultra OS engines & portability', () {
    test('Weekly Time Budgets compute logged hours, pace state, and remaining deficit', () {
      final wed = DateTime(2026, 12, 30, 14, 0); // Wednesday (weekday 3 -> 3/7 = 42.8%)
      final logs = [
        FocusLog(
          id: 'b1',
          title: 'OS Study',
          minutes: 360, // 6.0h
          category: 'study',
          mode: 'pomodoro',
          pomodoros: 12,
          loggedDate: wed,
          updatedAt: wed,
          deleted: false,
        ),
        FocusLog(
          id: 'b2',
          title: 'Deep Work',
          minutes: 60, // 1.0h
          category: 'focus',
          mode: 'pomodoro',
          pomodoros: 2,
          loggedDate: wed,
          updatedAt: wed,
          deleted: false,
        ),
      ];
      const budgets = [
        CategoryBudget(id: 'cb1', category: 'study', targetHoursPerWeek: 10.0),
        CategoryBudget(id: 'cb2', category: 'focus', targetHoursPerWeek: 10.0),
      ];
      final res = UltraEngines.evaluateWeeklyBudgets(budgets: budgets, logs: logs, nowOverride: wed);
      expect(res.first.loggedHours, closeTo(6.0, 0.01));
      expect(res.first.paceState, 'ahead');
      expect(res.last.loggedHours, closeTo(1.0, 0.01));
      expect(res.last.paceState, 'behind');
      expect(res.last.remainingHours, closeTo(9.0, 0.01));
    });

    test('D-Day Exam Pacer calculates readiness % and required daily topics/cards/hours', () {
      final now = DateTime(2026, 12, 29);
      const topics = [
        SyllabusTopic(id: 't1', course: 'OS', title: 'Scheduling', logs: [RevisionLog(dateYmd: '2026-12-28', confidence: 'green')]),
        SyllabusTopic(id: 't2', course: 'OS', title: 'Deadlocks', logs: [RevisionLog(dateYmd: '2026-12-27', confidence: 'amber')]),
        SyllabusTopic(id: 't3', course: 'OS', title: 'Paging', logs: [RevisionLog(dateYmd: '2026-12-20', confidence: 'red')]),
      ];
      final cards = [
        FlashCard(id: 'c1', deck: 'OS', front: 'Q1', back: 'A1', dueAt: now),
        FlashCard(id: 'c2', deck: 'OS', front: 'Q2', back: 'A2', dueAt: now),
      ];
      final rep = UltraEngines.computeExamPacer(
        examTitle: 'OS Final',
        targetDate: now.add(const Duration(days: 5)),
        topics: topics,
        flashcards: cards,
        nowOverride: now,
      );
      expect(rep.daysRemaining, 5);
      expect(rep.greenTopics, 1);
      expect(rep.amberTopics, 1);
      expect(rep.redOrUntouchedTopics, 1);
      expect(rep.readinessPct, closeTo((1.0 + 0.55 + 0.15) / 3 * 100, 0.5));
      expect(rep.dueFlashcards, 2);
      expect(rep.recommendedDailyHours, greaterThanOrEqualTo(0.5));
    });

    test('BatchScheduleParser parses events, tasks, syllabus topics, and cloze flashcards in one paste', () {
      const sample = '''
Mon 10:00 OS Lecture 90m #study
- Solve 5 DP problems 45m P1 #focus
Syllabus: Algo :: Network Flow
Card: OS :: What is {{c1::thrashing}}? :: Excessive paging
''';
      final parsed = BatchScheduleParser.parse(sample, nowOverride: DateTime(2026, 12, 29, 9, 0));
      expect(parsed.length, 4);
      expect(parsed[0].kind, BatchItemKind.event);
      expect(parsed[0].durationMins, 90);
      expect(parsed[0].secondary, 'study');
      expect(parsed[1].kind, BatchItemKind.task);
      expect(parsed[1].extra, 'P1');
      expect(parsed[1].durationMins, 45);
      expect(parsed[2].kind, BatchItemKind.syllabus);
      expect(parsed[2].secondary, 'Algo');
      expect(parsed[3].kind, BatchItemKind.flashcard);
      expect(ClozeHelper.hasCloze(parsed[3].title), isTrue);
      expect(ClozeHelper.maskedFront(parsed[3].title), 'What is [ ... ]?');
      expect(ClozeHelper.revealedText(parsed[3].title), 'What is 【thrashing】?');
    });

    test('UniverseBackupCodec exports with SHA-256, rejects tampered JSON, and restores cleanly', () async {
      SharedPreferences.setMockInitialValues({'tempo_forest_coins_v1': 777, 'tempo_v7_mit_wip_limit': 4});
      final summary = await UniverseBackupCodec.exportAllTempoPrefs();
      expect(summary.keyCount, greaterThanOrEqualTo(2));
      expect(summary.sha256Short.length, 12);

      // Tamper with payload -> must throw FormatException
      final tampered = summary.jsonPayload.replaceFirst('777', '999');
      expect(() => UniverseBackupCodec.restoreTempoPrefs(tampered), throwsFormatException);

      // Valid restore into fresh SharedPreferences
      SharedPreferences.setMockInitialValues({});
      final restored = await UniverseBackupCodec.restoreTempoPrefs(summary.jsonPayload);
      expect(restored, summary.keyCount);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('tempo_forest_coins_v1'), 777);
      expect(prefs.getInt('tempo_v7_mit_wip_limit'), 4);
    });

    test('UltraOsStore manages MIT WIP board and custom Focus Playlists', () async {
      SharedPreferences.setMockInitialValues({});
      final store = UltraOsStore.instance;
      await store.toggleMit('task-1');
      expect(store.isMit('task-1'), isTrue);
      await store.setWipLimit(4);
      expect(store.wipLimit, 4);
      await store.addCustomPlaylist('Morning Quant Warmup', const [
        PlaylistStep(id: 'cs1', title: 'Probability Drill', durationMinutes: 20),
      ]);
      expect(store.allPlaylists.any((p) => p.name == 'Morning Quant Warmup'), isTrue);
    });
  });
}
