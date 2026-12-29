import 'dart:io';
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

  Future<void> init() async {
    if (_initialized) return;
    tz_data.initializeTimeZones();
    try {
      localTzName = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(localTzName));
    } catch (_) {
      localTzName = tz.local.name;
    }

    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    const linuxInit = LinuxInitializationSettings(defaultActionName: 'Open Tempo');
    const initSettings = InitializationSettings(android: androidInit, linux: linuxInit);

    await _plugin.initialize(initSettings);

    if (Platform.isAndroid) {
      await _plugin
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();
    }
    _initialized = true;
  }

  Future<void> showNow({required String title, required String body}) async {
    const details = NotificationDetails(
      android: AndroidNotificationDetails(
        'tempo_reminders',
        'Tempo Reminders',
        channelDescription: 'Focus timers and upcoming event alerts',
        importance: Importance.high,
        priority: Priority.high,
      ),
      linux: LinuxNotificationDetails(),
    );
    await _plugin.show(DateTime.now().millisecondsSinceEpoch ~/ 1000, title, body, details);
  }

  Future<void> scheduleEventReminder(TempoEvent ev, {int minutesBefore = 10}) async {
    if (ev.deleted) return;
    final fireAt = ev.startAt.toLocal().subtract(Duration(minutes: minutesBefore));
    if (fireAt.isBefore(DateTime.now())) return;
    if (!Platform.isAndroid) return;

    final scheduled = tz.TZDateTime.from(fireAt, tz.local);
    await _plugin.zonedSchedule(
      ev.id.hashCode & 0x7fffffff,
      'Upcoming: ${ev.title}',
      'Starts in $minutesBefore min${ev.location.isNotEmpty ? " · ${ev.location}" : ""}',
      scheduled,
      const NotificationDetails(
        android: AndroidNotificationDetails(
          'tempo_reminders',
          'Tempo Reminders',
          importance: Importance.max,
          priority: Priority.high,
        ),
      ),
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
    );
  }
}
