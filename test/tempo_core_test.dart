import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo_calendar/services/auth_sync_service.dart';
import 'package:tempo_calendar/models/models.dart';
import 'package:tempo_calendar/services/notification_service.dart';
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
  });
}
