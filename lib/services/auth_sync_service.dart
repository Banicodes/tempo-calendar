import 'dart:async';
import 'dart:convert';
import 'dart:io';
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
  bool syncing = false;
  String? lastError;

  StreamSubscription<AuthState>? _authSub;
  RealtimeChannel? _channel;
  String? _subscribedUserId;
  String? _subscribingUserId;
  HttpServer? _oauthServer;
  Timer? _oauthDeadline;
  Timer? _debounceTimer;
  bool _flushingOutbox = false;
  bool _disposed = false;
  int _pullSeq = 0;

  List<TempoEvent> events = [];
  List<TempoTask> tasks = [];
  List<FocusLog> focusLogs = [];
  List<ReportConfig> _customReports = [];
  List<Map<String, dynamic>> _outbox = [];

  static final List<ReportConfig> _defaultReports = [
    ReportConfig(id: 'builtin-events-7d', title: 'Scheduled Hours (7d)', source: 'events', groupBy: 'category', metric: 'hours', rangeDays: 7, isBuiltIn: true, updatedAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)),
    ReportConfig(id: 'builtin-focus-30d', title: 'Logged Focus (30d)', source: 'focus_logs', groupBy: 'category', metric: 'hours', rangeDays: 30, isBuiltIn: true, updatedAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)),
    ReportConfig(id: 'builtin-tasks-prio', title: 'Tasks by Priority', source: 'tasks', groupBy: 'priority', metric: 'count', rangeDays: 0, isBuiltIn: true, updatedAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)),
  ];

  List<ReportConfig> get reports => [..._customReports, ..._defaultReports];

  User? get currentUser => onlineEnabled ? Supabase.instance.client.auth.currentUser : null;
  String? get userId => currentUser?.id;
  bool get isSignedIn => currentUser != null;

  String get _cacheKey => 'tempo_cache_v4_${userId ?? "local"}';
  String get _outboxKey => 'tempo_outbox_v4_${userId ?? "local"}';

  void clearError() {
    lastError = null;
    notifyListeners();
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _authSub?.cancel();
    _debounceTimer?.cancel();
    _oauthDeadline?.cancel();
    _oauthServer?.close(force: true);
    if (_channel != null && onlineEnabled) {
      Supabase.instance.client.removeChannel(_channel!);
    }
    super.dispose();
  }

  Future<void> init({required bool supabaseReady}) async {
    onlineEnabled = supabaseReady;
    await _loadLocalCache();
    if (onlineEnabled) {
      _authSub = Supabase.instance.client.auth.onAuthStateChange.listen(
        (data) async {
          if (data.event == AuthChangeEvent.signedIn) {
            lastError = null;
            await _loadLocalCache();
            await _startRealtimeAndFetch();
          } else if (data.event == AuthChangeEvent.signedOut) {
            await _teardownChannel();
            _clearMemoryState();
          }
          notifyListeners();
        },
        onError: (e) {
          lastError = 'Auth error: ${e is AuthException ? e.message : e}';
          notifyListeners();
        },
      );
      if (isSignedIn) {
        await _startRealtimeAndFetch();
      }
    }
  }

  void _clearMemoryState() {
    events = [];
    tasks = [];
    focusLogs = [];
    _customReports = [];
    _outbox = [];
    _pullSeq++;
  }

  Future<void> _teardownChannel() async {
    _debounceTimer?.cancel();
    final old = _channel;
    _channel = null;
    _subscribedUserId = null;
    _subscribingUserId = null;
    if (old != null && onlineEnabled) {
      try {
        await Supabase.instance.client.removeChannel(old);
      } catch (_) {}
    }
  }

  Future<void> signInWithGoogle() async {
    if (!onlineEnabled) throw Exception('Supabase URL/key not configured in build.');
    lastError = null;
    notifyListeners();

    if (!kIsWeb && Platform.isLinux) {
      await _oauthServer?.close(force: true);
      HttpServer server;
      try {
        server = await HttpServer.bind(InternetAddress.loopbackIPv4, 43821, shared: false);
      } on SocketException {
        throw Exception('Port 43821 is busy. Close any other Tempo window and try again.');
      }
      _oauthServer = server;
      const callbackUrl = 'http://127.0.0.1:43821/callback';
      _oauthDeadline?.cancel();
      final deadline = Timer(const Duration(minutes: 2), () {
        if (_oauthServer == server) {
          server.close(force: true);
          _oauthServer = null;
          lastError = 'Google sign-in timed out. Please try again.';
          notifyListeners();
        }
      });
      _oauthDeadline = deadline;

      Future(() async {
        try {
          await for (final req in server) {
            if (req.uri.path != '/callback') {
              req.response.statusCode = 404;
              await req.response.close();
              continue;
            }
            final hasError = req.uri.queryParameters.containsKey('error');
            final code = req.uri.queryParameters['code'];
            if (hasError || code == null || code.isEmpty) {
              final msg = req.uri.queryParameters['error_description'] ??
                  req.uri.queryParameters['error'] ??
                  'Missing authorization code.';
              req.response
                ..statusCode = 400
                ..headers.contentType = ContentType.html
                ..write('<h2>Sign-in failed</h2><p>Return to Tempo Calendar for details.</p>');
              await req.response.close();
              lastError = 'Google sign-in failed: $msg';
              notifyListeners();
              break;
            }
            try {
              await Supabase.instance.client.auth.getSessionFromUrl(req.requestedUri);
              req.response
                ..statusCode = 200
                ..headers.contentType = ContentType.html
                ..write('<h2>Signed in to Tempo Calendar</h2><p>You can close this tab and return to the app.</p>');
              await req.response.close();
            } catch (e) {
              req.response
                ..statusCode = 400
                ..headers.contentType = ContentType.html
                ..write('<h2>Sign-in exchange failed</h2><p>Return to Tempo Calendar and try again.</p>');
              await req.response.close();
              lastError = 'Google sign-in failed: ${e is AuthException ? e.message : e}';
              notifyListeners();
            }
            break;
          }
        } catch (e) {
          if (_oauthServer == server) {
            lastError = 'Google sign-in failed: $e';
            notifyListeners();
          }
        } finally {
          deadline.cancel();
          await server.close(force: true);
          if (_oauthServer == server) _oauthServer = null;
        }
      });

      try {
        final launched = await Supabase.instance.client.auth.signInWithOAuth(
          OAuthProvider.google,
          redirectTo: callbackUrl,
          authScreenLaunchMode: LaunchMode.externalApplication,
        );
        if (!launched) {
          deadline.cancel();
          await server.close(force: true);
          if (_oauthServer == server) _oauthServer = null;
          throw Exception('Could not open browser for Google sign-in.');
        }
      } catch (e) {
        deadline.cancel();
        await server.close(force: true);
        if (_oauthServer == server) _oauthServer = null;
        rethrow;
      }
      return;
    }

    final launched = await Supabase.instance.client.auth.signInWithOAuth(
      OAuthProvider.google,
      redirectTo: kIsWeb ? null : 'app.tempo.calendar://login-callback',
      authScreenLaunchMode: LaunchMode.externalApplication,
    );
    if (!launched) {
      throw Exception('Could not open browser for Google sign-in.');
    }
  }

  Future<void> signInWithEmail(String email, String password) async {
    if (!onlineEnabled) throw Exception('Supabase URL/key not configured in build.');
    lastError = null;
    await Supabase.instance.client.auth.signInWithPassword(email: email, password: password);
  }

  Future<bool> signUpWithEmail(String email, String password) async {
    if (!onlineEnabled) throw Exception('Supabase URL/key not configured in build.');
    lastError = null;
    final res = await Supabase.instance.client.auth.signUp(email: email, password: password);
    return res.session == null;
  }

  Future<void> signOut() async {
    if (!onlineEnabled) return;
    final prevCacheKey = _cacheKey;
    final prevOutboxKey = _outboxKey;
    await _oauthServer?.close(force: true);
    _oauthServer = null;
    await _teardownChannel();
    await NotificationService.instance.cancelAll();
    _clearMemoryState();
    lastError = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(prevCacheKey);
      await prefs.remove(prevOutboxKey);
    } catch (_) {}
    try {
      await Supabase.instance.client.auth.signOut();
    } catch (_) {
      try {
        await Supabase.instance.client.auth.signOut(scope: SignOutScope.local);
      } catch (_) {}
    }
    notifyListeners();
  }

  Future<void> _startRealtimeAndFetch() async {
    final uid = userId;
    if (!isSignedIn || uid == null) return;
    if (_subscribedUserId == uid || _subscribingUserId == uid) {
      await _pullAll();
      return;
    }
    _subscribingUserId = uid;
    try {
      await _teardownChannel();
      _subscribingUserId = uid;
      await _flushOutbox();
      await _pullAll();
      if (userId != uid) return;
      final client = Supabase.instance.client;
      final filter = PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'user_id', value: uid);
      _subscribedUserId = uid;
      _channel = client
          .channel('tempo-user-$uid')
          .onPostgresChanges(event: PostgresChangeEvent.all, schema: 'public', table: 'tempo_events', filter: filter, callback: (_) => _schedulePull())
          .onPostgresChanges(event: PostgresChangeEvent.all, schema: 'public', table: 'tempo_tasks', filter: filter, callback: (_) => _schedulePull())
          .onPostgresChanges(event: PostgresChangeEvent.all, schema: 'public', table: 'tempo_focus_logs', filter: filter, callback: (_) => _schedulePull())
          .onPostgresChanges(event: PostgresChangeEvent.all, schema: 'public', table: 'tempo_reports', filter: filter, callback: (_) => _schedulePull())
          .subscribe((status, [error]) {
            if (status == RealtimeSubscribeStatus.channelError || status == RealtimeSubscribeStatus.timedOut) {
              lastError = 'Realtime disconnected${error != null ? ": $error" : ""}. Tap Sync Now to refresh.';
              notifyListeners();
            } else if (status == RealtimeSubscribeStatus.subscribed) {
              _schedulePull();
            }
          });
    } finally {
      if (_subscribingUserId == uid) _subscribingUserId = null;
    }
  }

  void _schedulePull() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 350), _pullAll);
  }

  Future<void> refreshNow() async {
    await _flushOutbox();
    await _pullAll();
  }

  Future<void> _queueOp(String op, String table, String id, Map<String, dynamic> payload) async {
    _outbox.add({'op': op, 'table': table, 'id': id, 'payload': payload});
    await _saveLocalCache();
  }

  Future<void> _flushOutbox() async {
    if (!isSignedIn || _outbox.isEmpty || _flushingOutbox) return;
    _flushingOutbox = true;
    try {
      final client = Supabase.instance.client;
      final batch = List<Map<String, dynamic>>.from(_outbox);
      final remaining = <Map<String, dynamic>>[];
      for (final item in batch) {
        try {
          final table = item['table'] as String;
          final op = item['op'] as String;
          final id = item['id'] as String;
          final payload = Map<String, dynamic>.from(item['payload'] as Map);
          if (op == 'upsert') {
            payload['user_id'] = userId;
            await client.from(table).upsert(payload);
          } else if (op == 'delete') {
            await client.from(table).update({'deleted': true}).eq('id', id);
          }
        } catch (_) {
          remaining.add(item);
        }
      }
      final addedDuringFlush = _outbox.length > batch.length ? _outbox.sublist(batch.length) : <Map<String, dynamic>>[];
      _outbox = [...remaining, ...addedDuringFlush];
      await _saveLocalCache();
    } finally {
      _flushingOutbox = false;
    }
  }

  Future<void> _pullAll() async {
    final reqUser = userId;
    if (!isSignedIn || reqUser == null) return;
    final seq = ++_pullSeq;
    syncing = true;
    notifyListeners();
    try {
      await _flushOutbox();
      final client = Supabase.instance.client;
      final results = await Future.wait<dynamic>([
        client.from('tempo_events').select().eq('deleted', false).order('start_at'),
        client.from('tempo_tasks').select().eq('deleted', false).order('updated_at', ascending: false),
        client.from('tempo_focus_logs').select().eq('deleted', false).order('logged_date', ascending: false),
        client.from('tempo_reports').select().eq('deleted', false),
      ]);

      if (seq != _pullSeq || userId != reqUser) return;

      final pendingEventIds = _outbox.where((o) => o['table'] == 'tempo_events').map((o) => o['id']).toSet();
      final pendingTaskIds = _outbox.where((o) => o['table'] == 'tempo_tasks').map((o) => o['id']).toSet();
      final pendingLogIds = _outbox.where((o) => o['table'] == 'tempo_focus_logs').map((o) => o['id']).toSet();
      final pendingReportIds = _outbox.where((o) => o['table'] == 'tempo_reports').map((o) => o['id']).toSet();

      final serverEvents = (results[0] as List).map((e) => TempoEvent.fromJson(e)).where((e) => !pendingEventIds.contains(e.id)).toList();
      final localPendingEvents = events.where((e) => pendingEventIds.contains(e.id)).toList();
      events = [...serverEvents, ...localPendingEvents]..sort((a, b) => a.startAt.compareTo(b.startAt));

      final serverTasks = (results[1] as List).map((e) => TempoTask.fromJson(e)).where((t) => !pendingTaskIds.contains(t.id)).toList();
      final localPendingTasks = tasks.where((t) => pendingTaskIds.contains(t.id)).toList();
      tasks = [...localPendingTasks, ...serverTasks];

      final serverLogs = (results[2] as List).map((e) => FocusLog.fromJson(e)).where((l) => !pendingLogIds.contains(l.id)).toList();
      final localPendingLogs = focusLogs.where((l) => pendingLogIds.contains(l.id)).toList();
      focusLogs = [...localPendingLogs, ...serverLogs];

      final serverReports = (results[3] as List).map((e) => ReportConfig.fromJson(e)).where((r) => !pendingReportIds.contains(r.id)).toList();
      final localPendingReports = _customReports.where((r) => pendingReportIds.contains(r.id)).toList();
      _customReports = [...localPendingReports, ...serverReports];

      lastError = null;
      await NotificationService.instance.syncEventReminders(events);
      await _saveLocalCache();
    } catch (e) {
      if (seq == _pullSeq) lastError = 'Sync error: $e';
    } finally {
      if (seq == _pullSeq) {
        syncing = false;
        notifyListeners();
      }
    }
  }

  Future<TempoEvent> addEvent({
    required String title,
    required DateTime startLocal,
    required DateTime endLocal,
    String category = 'focus',
    String location = '',
  }) async {
    final safeEnd = endLocal.isAfter(startLocal) ? endLocal : startLocal.add(const Duration(minutes: 30));
    final ev = TempoEvent(
      id: _uuid.v4(),
      title: title,
      startAt: startLocal.toUtc(),
      endAt: safeEnd.toUtc(),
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
      try {
        await Supabase.instance.client.from('tempo_events').upsert(ev.toJson(userId: userId));
      } catch (e) {
        await _queueOp('upsert', 'tempo_events', ev.id, ev.toJson());
        lastError = 'Saved locally (will sync when online): $e';
        notifyListeners();
      }
    } else {
      await _queueOp('upsert', 'tempo_events', ev.id, ev.toJson());
    }
    return ev;
  }

  Future<void> updateEvent(TempoEvent updated) async {
    events = events.map((x) => x.id == updated.id ? updated : x).toList()
      ..sort((a, b) => a.startAt.compareTo(b.startAt));
    await NotificationService.instance.scheduleEventReminder(updated);
    await _saveLocalCache();
    notifyListeners();
    if (isSignedIn) {
      try {
        await Supabase.instance.client.from('tempo_events').upsert(updated.toJson(userId: userId));
      } catch (e) {
        await _queueOp('upsert', 'tempo_events', updated.id, updated.toJson());
        lastError = 'Saved locally (will sync when online): $e';
        notifyListeners();
      }
    } else {
      await _queueOp('upsert', 'tempo_events', updated.id, updated.toJson());
    }
  }

  Future<void> deleteEvent(TempoEvent ev) async {
    events = events.where((x) => x.id != ev.id).toList();
    await NotificationService.instance.cancelEventReminder(ev.id);
    await _saveLocalCache();
    notifyListeners();
    if (isSignedIn) {
      try {
        await Supabase.instance.client.from('tempo_events').update({'deleted': true}).eq('id', ev.id);
      } catch (e) {
        await _queueOp('delete', 'tempo_events', ev.id, {});
        lastError = 'Deleted locally (will sync when online): $e';
        notifyListeners();
      }
    } else {
      await _queueOp('delete', 'tempo_events', ev.id, {});
    }
  }

  Future<void> restoreEvent(TempoEvent ev) async {
    final restored = ev.copyWith(deleted: false);
    events = [...events, restored]..sort((a, b) => a.startAt.compareTo(b.startAt));
    await NotificationService.instance.scheduleEventReminder(restored);
    await _saveLocalCache();
    notifyListeners();
    if (isSignedIn) {
      try {
        await Supabase.instance.client.from('tempo_events').upsert(restored.toJson(userId: userId));
      } catch (_) {
        await _queueOp('upsert', 'tempo_events', restored.id, restored.toJson());
      }
    }
  }

  Future<TempoTask> addTask(String title, {int mins = 30, String priority = 'P2', String recurrence = 'none'}) async {
    final t = TempoTask(
      id: _uuid.v4(),
      title: title,
      durationMins: mins.clamp(1, 1440),
      priority: priority,
      recurrence: recurrence,
      updatedAt: DateTime.now().toUtc(),
    );
    tasks = [t, ...tasks];
    await _saveLocalCache();
    notifyListeners();
    if (isSignedIn) {
      try {
        await Supabase.instance.client.from('tempo_tasks').upsert(t.toJson(userId: userId));
      } catch (e) {
        await _queueOp('upsert', 'tempo_tasks', t.id, t.toJson());
        lastError = 'Saved locally (will sync when online): $e';
        notifyListeners();
      }
    } else {
      await _queueOp('upsert', 'tempo_tasks', t.id, t.toJson());
    }
    return t;
  }

  Future<void> updateTask(TempoTask updated) async {
    tasks = tasks.map((x) => x.id == updated.id ? updated : x).toList();
    await _saveLocalCache();
    notifyListeners();
    if (isSignedIn) {
      try {
        await Supabase.instance.client.from('tempo_tasks').upsert(updated.toJson(userId: userId));
      } catch (e) {
        await _queueOp('upsert', 'tempo_tasks', updated.id, updated.toJson());
        lastError = 'Saved locally (will sync when online): $e';
        notifyListeners();
      }
    } else {
      await _queueOp('upsert', 'tempo_tasks', updated.id, updated.toJson());
    }
  }

  Future<void> toggleTask(TempoTask t) async {
    final nextDone = !t.done;
    final updated = t.copyWith(done: nextDone, streak: nextDone ? t.streak + 1 : t.streak);
    await updateTask(updated);
  }

  Future<void> deleteTask(TempoTask t) async {
    tasks = tasks.where((x) => x.id != t.id).toList();
    await _saveLocalCache();
    notifyListeners();
    if (isSignedIn) {
      try {
        await Supabase.instance.client.from('tempo_tasks').update({'deleted': true}).eq('id', t.id);
      } catch (e) {
        await _queueOp('delete', 'tempo_tasks', t.id, {});
        lastError = 'Deleted locally (will sync when online): $e';
        notifyListeners();
      }
    } else {
      await _queueOp('delete', 'tempo_tasks', t.id, {});
    }
  }

  Future<void> restoreTask(TempoTask t) async {
    final restored = t.copyWith(deleted: false);
    tasks = [restored, ...tasks];
    await _saveLocalCache();
    notifyListeners();
    if (isSignedIn) {
      try {
        await Supabase.instance.client.from('tempo_tasks').upsert(restored.toJson(userId: userId));
      } catch (_) {
        await _queueOp('upsert', 'tempo_tasks', restored.id, restored.toJson());
      }
    }
  }

  Future<void> logFocus(String title, int minutes, {String category = 'focus', int pomodoros = 1}) async {
    final safeMins = minutes.clamp(1, 1440);
    final now = DateTime.now();
    final log = FocusLog(
      id: _uuid.v4(),
      title: title,
      loggedDate: DateTime(now.year, now.month, now.day),
      minutes: safeMins,
      category: category,
      pomodoros: pomodoros < 0 ? 0 : pomodoros,
      updatedAt: now.toUtc(),
    );
    focusLogs = [log, ...focusLogs];
    await _saveLocalCache();
    notifyListeners();
    await NotificationService.instance.showNow(title: 'Focus logged', body: '$safeMins min · $title');
    if (isSignedIn) {
      try {
        await Supabase.instance.client.from('tempo_focus_logs').upsert(log.toJson(userId: userId));
      } catch (e) {
        await _queueOp('upsert', 'tempo_focus_logs', log.id, log.toJson());
        lastError = 'Saved locally (will sync when online): $e';
        notifyListeners();
      }
    } else {
      await _queueOp('upsert', 'tempo_focus_logs', log.id, log.toJson());
    }
  }

  Future<void> addReport(ReportConfig cfg) async {
    if (cfg.isBuiltIn) return;
    _customReports = [cfg, ..._customReports];
    await _saveLocalCache();
    notifyListeners();
    if (isSignedIn) {
      try {
        await Supabase.instance.client.from('tempo_reports').upsert(cfg.toJson(userId: userId));
      } catch (e) {
        await _queueOp('upsert', 'tempo_reports', cfg.id, cfg.toJson());
        lastError = 'Saved locally (will sync when online): $e';
        notifyListeners();
      }
    } else {
      await _queueOp('upsert', 'tempo_reports', cfg.id, cfg.toJson());
    }
  }

  Future<void> deleteReport(ReportConfig cfg) async {
    if (cfg.isBuiltIn) return;
    _customReports = _customReports.where((x) => x.id != cfg.id).toList();
    await _saveLocalCache();
    notifyListeners();
    if (isSignedIn) {
      try {
        await Supabase.instance.client.from('tempo_reports').update({'deleted': true}).eq('id', cfg.id);
      } catch (e) {
        await _queueOp('delete', 'tempo_reports', cfg.id, {});
        lastError = 'Deleted locally (will sync when online): $e';
        notifyListeners();
      }
    } else {
      await _queueOp('delete', 'tempo_reports', cfg.id, {});
    }
  }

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
    await prefs.setString(_cacheKey, jsonEncode({
      'events': events.map((e) => e.toJson()).toList(),
      'tasks': tasks.map((t) => t.toJson()).toList(),
      'focus_logs': focusLogs.map((l) => l.toJson()).toList(),
      'reports': _customReports.map((r) => r.toJson()).toList(),
    }));
    await prefs.setString(_outboxKey, jsonEncode(_outbox));
  }

  Future<void> _loadLocalCache() async {
    events = [];
    tasks = [];
    focusLogs = [];
    _customReports = [];
    _outbox = [];
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_cacheKey);
    if (raw != null) {
      try {
        final map = jsonDecode(raw) as Map<String, dynamic>;
        events = (map['events'] as List? ?? []).map((e) => TempoEvent.fromJson(e)).toList();
        tasks = (map['tasks'] as List? ?? []).map((e) => TempoTask.fromJson(e)).toList();
        focusLogs = (map['focus_logs'] as List? ?? []).map((e) => FocusLog.fromJson(e)).toList();
        _customReports = (map['reports'] as List? ?? []).map((e) => ReportConfig.fromJson(e)).toList();
      } catch (_) {
        await prefs.remove(_cacheKey);
      }
    }
    final rawOut = prefs.getString(_outboxKey);
    if (rawOut != null) {
      try {
        _outbox = (jsonDecode(rawOut) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      } catch (_) {
        _outbox = [];
        await prefs.remove(_outboxKey);
      }
    }
  }
}
