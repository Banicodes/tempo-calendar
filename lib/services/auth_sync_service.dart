import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../models/models.dart';
import 'notification_service.dart';

class AuthSyncService extends ChangeNotifier {
  final _uuid = const Uuid();
  bool onlineEnabled = false;
  RealtimeChannel? _channel;

  List<TempoEvent> events = [];
  List<TempoTask> tasks = [];
  List<FocusLog> focusLogs = [];
  List<ReportConfig> reports = [
    const ReportConfig(id: 'r1', title: 'Scheduled Hours (7d)', source: 'events', groupBy: 'category', metric: 'hours', rangeDays: 7),
    const ReportConfig(id: 'r2', title: 'Logged Focus (30d)', source: 'focus_logs', groupBy: 'category', metric: 'hours', rangeDays: 30),
    const ReportConfig(id: 'r3', title: 'Tasks by Priority', source: 'tasks', groupBy: 'priority', metric: 'count', rangeDays: 0),
  ];

  User? get currentUser => onlineEnabled ? Supabase.instance.client.auth.currentUser : null;
  String? get userId => currentUser?.id;
  bool get isSignedIn => currentUser != null;

  Future<void> init({required bool supabaseReady}) async {
    onlineEnabled = supabaseReady;
    await _loadLocalCache();
    if (onlineEnabled) {
      Supabase.instance.client.auth.onAuthStateChange.listen((data) {
        if (data.session != null) {
          _startRealtimeAndFetch();
        } else {
          _channel?.unsubscribe();
          _channel = null;
        }
        notifyListeners();
      });
      if (isSignedIn) {
        await _startRealtimeAndFetch();
      }
    }
  }

  Future<void> signInWithGoogle() async {
    if (!onlineEnabled) throw Exception('Supabase URL/key not configured in build.');
    await Supabase.instance.client.auth.signInWithOAuth(
      OAuthProvider.google,
      redirectTo: kIsWeb ? null : 'app.tempo.calendar://login-callback',
      authScreenLaunchMode: LaunchMode.externalApplication,
    );
  }

  Future<void> signInWithEmail(String email, String password) async {
    if (!onlineEnabled) throw Exception('Supabase URL/key not configured in build.');
    await Supabase.instance.client.auth.signInWithPassword(email: email, password: password);
  }

  Future<void> signUpWithEmail(String email, String password) async {
    if (!onlineEnabled) throw Exception('Supabase URL/key not configured in build.');
    await Supabase.instance.client.auth.signUp(email: email, password: password);
  }

  Future<void> signOut() async {
    if (!onlineEnabled) return;
    await _channel?.unsubscribe();
    _channel = null;
    await Supabase.instance.client.auth.signOut();
    notifyListeners();
  }

  Future<void> _startRealtimeAndFetch() async {
    final client = Supabase.instance.client;
    await _pullAll();
    await _channel?.unsubscribe();
    _channel = client
        .channel('tempo-user-$userId')
        .onPostgresChanges(event: PostgresChangeEvent.all, schema: 'public', table: 'tempo_events', callback: (_) => _pullAll())
        .onPostgresChanges(event: PostgresChangeEvent.all, schema: 'public', table: 'tempo_tasks', callback: (_) => _pullAll())
        .onPostgresChanges(event: PostgresChangeEvent.all, schema: 'public', table: 'tempo_focus_logs', callback: (_) => _pullAll())
        .onPostgresChanges(event: PostgresChangeEvent.all, schema: 'public', table: 'tempo_reports', callback: (_) => _pullAll())
        .subscribe();
  }

  Future<void> _pullAll() async {
    if (!isSignedIn) return;
    final client = Supabase.instance.client;
    final evRows = await client.from('tempo_events').select().eq('deleted', false).order('start_at');
    final tkRows = await client.from('tempo_tasks').select().eq('deleted', false).order('updated_at', ascending: false);
    final lgRows = await client.from('tempo_focus_logs').select().eq('deleted', false).order('logged_date', ascending: false);
    final rpRows = await client.from('tempo_reports').select().eq('deleted', false);

    events = (evRows as List).map((e) => TempoEvent.fromJson(e)).toList();
    tasks = (tkRows as List).map((e) => TempoTask.fromJson(e)).toList();
    focusLogs = (lgRows as List).map((e) => FocusLog.fromJson(e)).toList();
    if ((rpRows as List).isNotEmpty) {
      reports = rpRows.map((e) => ReportConfig.fromJson(e)).toList();
    }

    for (final ev in events) {
      await NotificationService.instance.scheduleEventReminder(ev);
    }
    await _saveLocalCache();
    notifyListeners();
  }

  Future<void> addEvent({
    required String title,
    required DateTime startLocal,
    required DateTime endLocal,
    String category = 'focus',
    String location = '',
  }) async {
    final ev = TempoEvent(
      id: _uuid.v4(),
      title: title,
      startAt: startLocal.toUtc(),
      endAt: endLocal.toUtc(),
      tz: NotificationService.instance.localTzName,
      category: category,
      location: location,
      updatedAt: DateTime.now().toUtc(),
    );
    events = [...events, ev]..sort((a, b) => a.startAt.compareTo(b.startAt));
    await NotificationService.instance.scheduleEventReminder(ev);
    await _saveLocalCache();
    notifyListeners();
    if (isSignedIn) {
      await Supabase.instance.client.from('tempo_events').upsert(ev.toJson(userId: userId));
    }
  }

  Future<void> addTask(String title, {int mins = 30, String priority = 'P2', String recurrence = 'none'}) async {
    final t = TempoTask(
      id: _uuid.v4(),
      title: title,
      durationMins: mins,
      priority: priority,
      recurrence: recurrence,
      updatedAt: DateTime.now().toUtc(),
    );
    tasks = [t, ...tasks];
    await _saveLocalCache();
    notifyListeners();
    if (isSignedIn) {
      await Supabase.instance.client.from('tempo_tasks').upsert(t.toJson(userId: userId));
    }
  }

  Future<void> toggleTask(TempoTask t) async {
    final nextDone = !t.done;
    final updated = t.copyWith(done: nextDone, streak: nextDone ? t.streak + 1 : t.streak);
    tasks = tasks.map((x) => x.id == t.id ? updated : x).toList();
    await _saveLocalCache();
    notifyListeners();
    if (isSignedIn) {
      await Supabase.instance.client.from('tempo_tasks').upsert(updated.toJson(userId: userId));
    }
  }

  Future<void> logFocus(String title, int minutes, {String category = 'focus', int pomodoros = 1}) async {
    final log = FocusLog(
      id: _uuid.v4(),
      title: title,
      loggedDate: DateTime.now(),
      minutes: minutes,
      category: category,
      pomodoros: pomodoros,
    );
    focusLogs = [log, ...focusLogs];
    await _saveLocalCache();
    notifyListeners();
    await NotificationService.instance.showNow(title: 'Focus logged', body: '$minutes min · $title');
    if (isSignedIn) {
      await Supabase.instance.client.from('tempo_focus_logs').upsert(log.toJson(userId: userId));
    }
  }

  Future<void> addReport(ReportConfig cfg) async {
    reports = [cfg, ...reports];
    await _saveLocalCache();
    notifyListeners();
    if (isSignedIn) {
      await Supabase.instance.client.from('tempo_reports').upsert(cfg.toJson(userId: userId));
    }
  }


  // ---------- Revocable Personal AI Token (SHA-256 hashed in Supabase) ----------
  Future<String> generateAiToken({String label = 'Gemini Chat'}) async {
    if (!isSignedIn) throw Exception('Sign in first to generate an AI token.');
    final rng = Random.secure();
    final bytes = List<int>.generate(24, (_) => rng.nextInt(256));
    final rawToken = 'tempo_${base64UrlEncode(bytes).replaceAll('=', '')}';
    final hash = sha256.convert(utf8.encode(rawToken)).toString();
    await Supabase.instance.client.from('tempo_api_tokens').insert({
      'user_id': userId,
      'label': label,
      'token_hash': hash,
    });
    return rawToken;
  }

  Future<void> revokeAllAiTokens() async {
    if (!isSignedIn) return;
    await Supabase.instance.client.from('tempo_api_tokens').update({'revoked': true}).eq('user_id', userId!);
  }

  Future<void> _saveLocalCache() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('tempo_cache_v4', jsonEncode({
      'events': events.map((e) => e.toJson()).toList(),
      'tasks': tasks.map((t) => t.toJson()).toList(),
      'focus_logs': focusLogs.map((l) => l.toJson()).toList(),
      'reports': reports.map((r) => r.toJson()).toList(),
    }));
  }

  Future<void> _loadLocalCache() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('tempo_cache_v4');
    if (raw == null) return;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      events = (map['events'] as List? ?? []).map((e) => TempoEvent.fromJson(e)).toList();
      tasks = (map['tasks'] as List? ?? []).map((e) => TempoTask.fromJson(e)).toList();
      focusLogs = (map['focus_logs'] as List? ?? []).map((e) => FocusLog.fromJson(e)).toList();
      final rList = map['reports'] as List? ?? [];
      if (rList.isNotEmpty) reports = rList.map((e) => ReportConfig.fromJson(e)).toList();
    } catch (_) {}
  }
}
