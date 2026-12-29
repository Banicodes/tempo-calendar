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
  String localTzName = 'UTC';

  static const _focusChannelId = 'tempo_focus';
  static const _eventChannelId = 'tempo_event_reminders';
  static const _pomoEndId = 0x3fffffff; // Reserved single ID for Pomodoro end notification
  static const _maxEventId = 0x3ffffffe; // 0..0x3ffffffe reserved for event reminders
  static const _horizonDays = 30;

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
          description: 'Upcoming scheduled calendar reminders',
          importance: Importance.max,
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

  Future<void> showNow({required String title, required String body}) async {
    if (!_initialized) return;
    try {
      const details = NotificationDetails(
        android: AndroidNotificationDetails(
          _focusChannelId,
          'Tempo Focus Alerts',
          channelDescription: 'Focus timer completions and instant alerts',
          importance: Importance.high,
          priority: Priority.high,
        ),
        linux: LinuxNotificationDetails(),
      );
      await _plugin.show(_instantId(), title, body, details);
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

  Future<void> cancelAll() {
    _syncGen++;
    return _enqueue(() async {
      if (!_initialized) return;
      try {
        await _plugin.cancelAll();
      } catch (_) {}
    });
  }

  Future<void> syncEventReminders(List<TempoEvent> events, {int minutesBefore = 10}) {
    final gen = ++_syncGen;
    return _enqueue(() async {
      if (!_initialized || !Platform.isAndroid) return;
      if (gen != _syncGen) return;

      final now = DateTime.now();
      final horizon = now.add(const Duration(days: _horizonDays));
      final expanded = <({TempoEvent occ, String key})>[];

      for (final ev in events) {
        if (ev.deleted) continue;
        final occs = ev.expandOccurrences(now, horizon.add(Duration(minutes: minutesBefore)), maxCount: 64);
        for (final occ in occs) {
          final fireAt = occ.startAt.toLocal().subtract(Duration(minutes: minutesBefore));
          if (fireAt.isAfter(now) && fireAt.isBefore(horizon)) {
            final key = ev.recurrence.trim().toLowerCase() == 'none' ? ev.id : '${ev.id}:${occ.startAt.toIso8601String()}';
            expanded.add((occ: occ, key: key));
          }
        }
      }
      expanded.sort((a, b) => a.occ.startAt.compareTo(b.occ.startAt));

      final capped = expanded.take(64).toList();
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
        await _scheduleOccurrence(item.occ, item.key, minutesBefore: minutesBefore, expectedGen: gen);
      }
    });
  }

  Future<void> _scheduleOccurrence(TempoEvent ev, String key, {int minutesBefore = 10, int? expectedGen}) async {
    if (!_initialized || !Platform.isAndroid) return;
    if (expectedGen != null && expectedGen != _syncGen) return;
    final fireAt = ev.startAt.toLocal().subtract(Duration(minutes: minutesBefore));
    final now = DateTime.now();
    if (!fireAt.isAfter(now) || !fireAt.isBefore(now.add(const Duration(days: _horizonDays)))) {
      return;
    }

    final scheduled = tz.TZDateTime.from(fireAt, tz.local);
    final id = stableEventId(key);
    const details = NotificationDetails(
      android: AndroidNotificationDetails(
        _eventChannelId,
        'Tempo Event Reminders',
        channelDescription: 'Upcoming scheduled calendar reminders',
        importance: Importance.max,
        priority: Priority.high,
      ),
    );
    final body = 'Starts in $minutesBefore min${ev.location.isNotEmpty ? " · ${ev.location}" : ""}';
    try {
      await _plugin.zonedSchedule(
        id,
        'Upcoming: ${ev.title}',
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
          'Upcoming: ${ev.title}',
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
