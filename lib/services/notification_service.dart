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
  String localTzName = 'UTC';

  static const _focusChannelId = 'tempo_focus';
  static const _eventChannelId = 'tempo_event_reminders';

  int stableEventId(String eventId) {
    final digest = sha256.convert(utf8.encode(eventId)).bytes;
    final val = (digest[0] << 24) | (digest[1] << 16) | (digest[2] << 8) | digest[3];
    // Reserve 0..0x3fffffff for scheduled event reminders
    return val & 0x3fffffff;
  }

  int _instantId() {
    // Reserve 0x40000000..0x7fffffff for instant alerts
    return 0x40000000 | (DateTime.now().millisecondsSinceEpoch & 0x3fffffff);
  }

  String? _detectLinuxTimezone() {
    final envTz = Platform.environment['TZ'];
    if (envTz != null && envTz.isNotEmpty && !envTz.startsWith(':')) return envTz.trim();
    try {
      final f = File('/etc/timezone');
      if (f.existsSync()) {
        final t = f.readAsStringSync().trim();
        if (t.isNotEmpty) return t;
      }
    } catch (_) {}
    try {
      final resolved = Link('/etc/localtime').resolveSymbolicLinksSync();
      final idx = resolved.indexOf('zoneinfo/');
      if (idx != -1) return resolved.substring(idx + 'zoneinfo/'.length);
    } catch (_) {}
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
        await android?.requestNotificationsPermission();
        await android?.requestExactAlarmsPermission();
      }
      _initialized = true;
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

  Future<void> cancelEventReminder(String eventId) async {
    if (!_initialized || !Platform.isAndroid) return;
    try {
      await _plugin.cancel(stableEventId(eventId));
    } catch (_) {}
  }

  Future<void> cancelAll() async {
    if (!_initialized) return;
    try {
      await _plugin.cancelAll();
    } catch (_) {}
  }

  Future<void> syncEventReminders(List<TempoEvent> events, {int minutesBefore = 10}) async {
    if (!_initialized || !Platform.isAndroid) return;
    final now = DateTime.now();
    final horizon = now.add(const Duration(days: 7));
    final upcoming = events
        .where((ev) => !ev.deleted)
        .where((ev) {
          final fireAt = ev.startAt.toLocal().subtract(Duration(minutes: minutesBefore));
          return fireAt.isAfter(now) && fireAt.isBefore(horizon);
        })
        .toList()
      ..sort((a, b) => a.startAt.compareTo(b.startAt));

    final capped = upcoming.take(64).toList();
    final desiredIds = capped.map((e) => stableEventId(e.id)).toSet();

    try {
      final pending = await _plugin.pendingNotificationRequests();
      for (final req in pending) {
        if (req.id <= 0x3fffffff && !desiredIds.contains(req.id)) {
          await _plugin.cancel(req.id);
        }
      }
    } catch (_) {}

    for (final ev in capped) {
      await scheduleEventReminder(ev, minutesBefore: minutesBefore);
    }
  }

  Future<void> scheduleEventReminder(TempoEvent ev, {int minutesBefore = 10}) async {
    if (!_initialized || ev.deleted || !Platform.isAndroid) return;
    final fireAt = ev.startAt.toLocal().subtract(Duration(minutes: minutesBefore));
    final now = DateTime.now();
    if (fireAt.isBefore(now) || fireAt.isAfter(now.add(const Duration(days: 7)))) return;

    final scheduled = tz.TZDateTime.from(fireAt, tz.local);
    final id = stableEventId(ev.id);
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
