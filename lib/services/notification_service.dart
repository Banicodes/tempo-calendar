import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;
import '../models/models.dart';

class NotificationService {
  NotificationService._();
  static final instance = NotificationService._();

  final _plugin = FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  int _syncGen = 0;
  int _instantCounter = 0;
  Future<void> _queue = Future.value();
  final List<Timer> _linuxTimers = [];
  String localTzName = 'UTC';

  static const _focusChannelId = 'tempo_focus';
  static const _eventChannelId = 'tempo_event_reminders';
  static const _alarmChannelId = 'tempo_event_alarms';
  static const _pomoEndId = 0x3fffffff; // Reserved single ID for Pomodoro end notification
  static const _maxEventId = 0x3ffffffe; // 0..0x3ffffffe reserved for event reminders
  static const _horizonDays = 30;

  /// Standard reminder lead-time presets (Google Calendar style, 30m default).
  static const List<int?> reminderPresets = [null, 0, 5, 10, 15, 30, 60, 1440];

  static String formatReminderLabel(int? mins) {
    if (mins == null) return 'None';
    if (mins == 0) return 'At start';
    if (mins < 60) return '$mins min before';
    if (mins == 60) return '1 hour before';
    if (mins < 1440) return '${mins ~/ 60}h before';
    return '1 day before';
  }

  Future<void> _enqueue(Future<void> Function() task) {
    final next = _queue.then((_) => task()).catchError((_) {});
    _queue = next;
    return next;
  }

  int stableEventId(String key) {
    final digest = sha256.convert(utf8.encode(key)).bytes;
    final val = (digest[0] << 24) | (digest[1] << 16) | (digest[2] << 8) | digest[3];
    return val & _maxEventId;
  }

  int _instantId() {
    _instantCounter = (_instantCounter + 1) & 0x3fff;
    final tsPart = (DateTime.now().millisecondsSinceEpoch & 0xffff) << 14;
    return 0x40000000 | ((tsPart | _instantCounter) & 0x3fffffff);
  }

  String? _extractZoneFromPath(String path) {
    final idx = path.indexOf('zoneinfo/');
    if (idx == -1) return null;
    var zone = path.substring(idx + 'zoneinfo/'.length).trim();
    if (zone.startsWith('posix/')) zone = zone.substring('posix/'.length);
    if (zone.startsWith('right/')) zone = zone.substring('right/'.length);
    return zone.isEmpty ? null : zone;
  }

  String? _detectLinuxTimezone() {
    final candidates = <String>[];
    final envTz = Platform.environment['TZ']?.trim();
    if (envTz != null && envTz.isNotEmpty) {
      final raw = envTz.startsWith(':') ? envTz.substring(1).trim() : envTz;
      if (raw.startsWith('/')) {
        final fromPath = _extractZoneFromPath(raw);
        if (fromPath != null) candidates.add(fromPath);
      } else if (raw.isNotEmpty) {
        candidates.add(raw);
      }
    }
    try {
      final resolved = Link('/etc/localtime').resolveSymbolicLinksSync();
      final zone = _extractZoneFromPath(resolved);
      if (zone != null) candidates.add(zone);
    } catch (_) {}
    try {
      final f = File('/etc/timezone');
      if (f.existsSync()) {
        final t = f.readAsStringSync().trim();
        if (t.isNotEmpty) candidates.add(t);
      }
    } catch (_) {}

    for (final c in candidates) {
      try {
        tz.getLocation(c);
        return c;
      } catch (_) {}
    }
    return null;
  }

  Future<void> init() async {
    if (_initialized) return;
    tz_data.initializeTimeZones();
    try {
      String? detected;
      if (Platform.isLinux) {
        detected = _detectLinuxTimezone();
      } else {
        detected = await FlutterTimezone.getLocalTimezone();
      }
      if (detected != null && detected.isNotEmpty) {
        tz.setLocalLocation(tz.getLocation(detected));
        localTzName = detected;
      } else {
        localTzName = tz.local.name;
      }
    } catch (_) {
      localTzName = tz.local.name;
    }

    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    const linuxInit = LinuxInitializationSettings(defaultActionName: 'Open Tempo');
    const initSettings = InitializationSettings(android: androidInit, linux: linuxInit);

    try {
      await _plugin.initialize(initSettings);
      if (Platform.isAndroid) {
        final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
        await android?.createNotificationChannel(const AndroidNotificationChannel(
          _focusChannelId,
          'Tempo Focus Alerts',
          description: 'Focus timer completions and instant alerts',
          importance: Importance.high,
        ));
        await android?.createNotificationChannel(const AndroidNotificationChannel(
          _eventChannelId,
          'Tempo Event Reminders',
          description: 'Upcoming scheduled calendar reminders (default 30 min before)',
          importance: Importance.high,
        ));
        await android?.createNotificationChannel(const AndroidNotificationChannel(
          _alarmChannelId,
          'Tempo Event Alarms',
          description: 'High-priority full-screen alarm alerts for critical events',
          importance: Importance.max,
          playSound: true,
          enableVibration: true,
          audioAttributesUsage: AudioAttributesUsage.alarm,
        ));
      }
      _initialized = true;
    } catch (_) {}

    if (_initialized && Platform.isAndroid) {
      try {
        final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
        await android?.requestNotificationsPermission();
      } catch (_) {}
    }
  }

  Future<void> requestExactAlarmsPermission() async {
    if (!_initialized || !Platform.isAndroid) return;
    try {
      final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      await android?.requestExactAlarmsPermission();
    } catch (_) {}
  }

  NotificationDetails _detailsForMode({required bool isAlarm}) {
    if (isAlarm) {
      return NotificationDetails(
        android: const AndroidNotificationDetails(
          _alarmChannelId,
          'Tempo Event Alarms',
          channelDescription: 'High-priority full-screen alarm alerts for critical events',
          importance: Importance.max,
          priority: Priority.max,
          category: AndroidNotificationCategory.alarm,
          audioAttributesUsage: AudioAttributesUsage.alarm,
          fullScreenIntent: true,
          autoCancel: false,
          playSound: true,
          enableVibration: true,
        ),
        linux: LinuxNotificationDetails(
          urgency: LinuxNotificationUrgency.critical,
          sound: ThemeLinuxSound('alarm-clock-elapsed'),
        ),
      );
    }
    return const NotificationDetails(
      android: AndroidNotificationDetails(
        _eventChannelId,
        'Tempo Event Reminders',
        channelDescription: 'Upcoming scheduled calendar reminders',
        importance: Importance.high,
        priority: Priority.high,
      ),
      linux: LinuxNotificationDetails(
        urgency: LinuxNotificationUrgency.normal,
      ),
    );
  }

  Future<void> showNow({required String title, required String body, bool asAlarm = false}) async {
    if (!_initialized) return;
    try {
      await _plugin.show(_instantId(), title, body, _detailsForMode(isAlarm: asAlarm));
    } catch (_) {}
  }

  Future<void> schedulePomodoroEnd(DateTime endAt, String title) {
    return _enqueue(() async {
      if (!_initialized || !Platform.isAndroid) return;
      if (!endAt.isAfter(DateTime.now())) return;
      final scheduled = tz.TZDateTime.from(endAt, tz.local);
      const details = NotificationDetails(
        android: AndroidNotificationDetails(
          _focusChannelId,
          'Tempo Focus Alerts',
          channelDescription: 'Focus timer completions and instant alerts',
          importance: Importance.high,
          priority: Priority.high,
        ),
      );
      try {
        await _plugin.zonedSchedule(
          _pomoEndId,
          'Focus session complete',
          '$title finished! Time for a break.',
          scheduled,
          details,
          androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
          uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
        );
      } catch (_) {
        try {
          await _plugin.zonedSchedule(
            _pomoEndId,
            'Focus session complete',
            '$title finished! Time for a break.',
            scheduled,
            details,
            androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
            uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
          );
        } catch (_) {}
      }
    });
  }

  Future<void> cancelPomodoroEnd() {
    return _enqueue(() async {
      if (!_initialized || !Platform.isAndroid) return;
      try {
        await _plugin.cancel(_pomoEndId);
      } catch (_) {}
    });
  }

  Future<void> cancelEventReminder(String eventId) {
    return _enqueue(() async {
      if (!_initialized || !Platform.isAndroid) return;
      try {
        await _plugin.cancel(stableEventId(eventId));
      } catch (_) {}
    });
  }

  void _clearLinuxTimers() {
    for (final t in _linuxTimers) {
      t.cancel();
    }
    _linuxTimers.clear();
  }

  Future<void> cancelAll() {
    _syncGen++;
    _clearLinuxTimers();
    return _enqueue(() async {
      if (!_initialized) return;
      try {
        await _plugin.cancelAll();
      } catch (_) {}
    });
  }

  /// Syncs per-event reminders & alarms across Android (`zonedSchedule`) and Linux desktop timers.
  Future<void> syncEventReminders(List<TempoEvent> events) {
    final gen = ++_syncGen;
    return _enqueue(() async {
      if (!_initialized) return;
      if (gen != _syncGen) return;

      final now = DateTime.now();
      final horizon = now.add(const Duration(days: _horizonDays));
      final expanded = <({TempoEvent occ, String key, DateTime fireAt, int minsBefore, bool isAlarm})>[];

      for (final ev in events) {
        if (ev.deleted || ev.completed || ev.reminderMins == null) continue;
        final minsBefore = ev.reminderMins!.clamp(0, 10080);
        final isAlarm = ev.reminderMode == 'alarm';
        final occs = ev.expandOccurrences(now, horizon.add(Duration(minutes: minsBefore)), maxCount: 64);
        for (final occ in occs) {
          final fireAt = occ.startAt.toLocal().subtract(Duration(minutes: minsBefore));
          if (fireAt.isAfter(now) && fireAt.isBefore(horizon)) {
            final key = ev.recurrence.trim().toLowerCase() == 'none' ? ev.id : '${ev.id}:${occ.startAt.toIso8601String()}';
            expanded.add((occ: occ, key: key, fireAt: fireAt, minsBefore: minsBefore, isAlarm: isAlarm));
          }
        }
      }
      expanded.sort((a, b) => a.fireAt.compareTo(b.fireAt));

      final capped = expanded.take(64).toList();

      if (Platform.isLinux) {
        _clearLinuxTimers();
        final linuxHorizon = now.add(const Duration(hours: 24));
        for (final item in capped) {
          if (item.fireAt.isAfter(linuxHorizon)) break;
          final delay = item.fireAt.difference(DateTime.now());
          if (delay <= Duration.zero) continue;
          final timer = Timer(delay, () {
            if (gen != _syncGen) return;
            final prefix = item.isAlarm ? 'ALARM' : 'Reminder';
            final timing = item.minsBefore == 0 ? 'Starting now' : 'Starts in ${item.minsBefore} min';
            final body = '$timing${item.occ.location.isNotEmpty ? " · ${item.occ.location}" : ""}';
            unawaited(showNow(title: '$prefix: ${item.occ.title}', body: body, asAlarm: item.isAlarm));
          });
          _linuxTimers.add(timer);
        }
        return;
      }

      if (!Platform.isAndroid) return;

      final desiredIds = capped.map((e) => stableEventId(e.key)).toSet();

      try {
        final pending = await _plugin.pendingNotificationRequests();
        if (gen != _syncGen) return;
        for (final req in pending) {
          if (gen != _syncGen) return;
          if (req.id >= 0 && req.id <= _maxEventId && !desiredIds.contains(req.id)) {
            await _plugin.cancel(req.id);
          }
        }
      } catch (_) {}

      for (final item in capped) {
        if (gen != _syncGen) return;
        await _scheduleOccurrence(
          item.occ,
          item.key,
          minutesBefore: item.minsBefore,
          isAlarm: item.isAlarm,
          expectedGen: gen,
        );
      }
    });
  }

  Future<void> _scheduleOccurrence(
    TempoEvent ev,
    String key, {
    required int minutesBefore,
    required bool isAlarm,
    int? expectedGen,
  }) async {
    if (!_initialized || !Platform.isAndroid) return;
    if (expectedGen != null && expectedGen != _syncGen) return;
    final fireAt = ev.startAt.toLocal().subtract(Duration(minutes: minutesBefore));
    final now = DateTime.now();
    if (!fireAt.isAfter(now) || !fireAt.isBefore(now.add(const Duration(days: _horizonDays)))) {
      return;
    }

    final scheduled = tz.TZDateTime.from(fireAt, tz.local);
    final id = stableEventId(key);
    final details = _detailsForMode(isAlarm: isAlarm);
    final title = isAlarm ? 'ALARM: ${ev.title}' : 'Upcoming: ${ev.title}';
    final timing = minutesBefore == 0 ? 'Starting now' : 'Starts in $minutesBefore min';
    final body = '$timing${ev.location.isNotEmpty ? " · ${ev.location}" : ""}';
    try {
      await _plugin.zonedSchedule(
        id,
        title,
        body,
        scheduled,
        details,
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
        uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
      );
    } catch (_) {
      if (expectedGen != null && expectedGen != _syncGen) return;
      try {
        await _plugin.zonedSchedule(
          id,
          title,
          body,
          scheduled,
          details,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
        );
      } catch (_) {}
    }
  }
}
