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
import '../ui/tempo_theme.dart';

class AuthSyncService extends ChangeNotifier {
  static const _uuid = Uuid();
  static const _cachePrefix = 'tempo_cache_v4_';
  static const _outboxPrefix = 'tempo_outbox_v4_';
  static const _validPriorities = {'P1', 'P2', 'P3', 'P4'};
  static const _validRecurrences = {'none', 'daily', 'weekdays', 'weekly', 'monthly'};
  static final _invisibleRe = RegExp(r'[\u0000-\u001F\u007F\u00A0\u200B-\u200F\u2028-\u202F\u2060\u2800\u3164\uFEFF\s]+');
  static const _pageSize = 1000;
  static const _maxPages = 20;

  bool onlineEnabled = false;
  bool syncing = false;
  bool realtimeConnected = false;
  String? lastError;

  List<TempoEvent> events = [];
  List<TempoTask> tasks = [];
  List<FocusLog> focusLogs = [];
  List<ReportConfig> customReports = [];

  final List<Map<String, dynamic>> _outbox = [];
  RealtimeChannel? _channel;
  StreamSubscription<AuthState>? _authSub;
  Timer? _rtDebounce;
  Timer? _reconnectTimer;
  int _reconnectAttempt = 0;
  Future<void>? _flushFuture;
  bool _flushRequestedAgain = false;
  Future<void>? _pullFuture;
  bool _pullRequestedAgain = false;
  Future<void> _saveQueue = Future.value();
  bool _disposed = false;
  bool _subscribing = false;
  String? _subscribedUserId;
  int _stateEpoch = 0;
  int _mutationVersion = 0;
  String? _inFlightOpId;
  final Map<String, DateTime> _lastOwnUpsertAt = {};
  HttpServer? _oauthServer;
  Timer? _oauthDeadline;
  bool _oauthInFlight = false;
  String? _lastSignedInUserId;

  int get pendingOutboxCount => _outbox.length;

  /// Truncates by Unicode code points (never splits UTF-16 emoji surrogate pairs)
  /// and strips NUL bytes so client limits match Postgres char_length().
  static String _clamp(String s, int maxCodePoints) {
    final cleaned = s.replaceAll('\u0000', '').trim();
    final runes = cleaned.runes;
    if (runes.length <= maxCodePoints) return cleaned;
    return String.fromCharCodes(runes.take(maxCodePoints));
  }

  static bool hasVisibleText(String s) => s.replaceAll(_invisibleRe, '').isNotEmpty;

  static String _clampNonEmpty(String s, int maxCodePoints, String fallback) {
    final c = _clamp(s, maxCodePoints);
    return hasVisibleText(c) ? c : fallback;
  }

  static String _normRecurrence(String raw) {
    final r = raw.trim().toLowerCase();
    return _validRecurrences.contains(r) ? r : 'none';
  }

  bool get isSignedIn =>
      onlineEnabled && Supabase.instance.client.auth.currentSession != null;

  String? get userEmail =>
      onlineEnabled ? Supabase.instance.client.auth.currentUser?.email : null;

  String? get userId =>
      onlineEnabled ? Supabase.instance.client.auth.currentUser?.id : null;

  String _cacheKeyFor(String? uid) => '$_cachePrefix${uid ?? 'local'}';
  String _outboxKeyFor(String? uid) => '$_outboxPrefix${uid ?? 'local'}';
  String get _cacheKey => _cacheKeyFor(userId);
  String get _outboxKey => _outboxKeyFor(userId);

  List<ReportConfig> get allReports => [
        ReportConfig(
          id: 'builtin_upcoming_7d',
          title: 'Upcoming 7 Days (Scheduled)',
          source: 'events',
          groupBy: 'title',
          metric: 'hours',
          rangeDays: 7,
          rangeMode: 'upcoming',
          chartType: 'summary',
          isBuiltIn: true,
          updatedAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        ),
        ReportConfig(
          id: 'builtin_hours_cat',
          title: 'Hours by Category (7d)',
          source: 'events',
          groupBy: 'category',
          metric: 'hours',
          rangeDays: 7,
          isBuiltIn: true,
          updatedAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        ),
        ReportConfig(
          id: 'builtin_focus_day',
          title: 'Focus Hours by Weekday (30d)',
          source: 'focus_logs',
          groupBy: 'weekday',
          metric: 'hours',
          rangeDays: 30,
          isBuiltIn: true,
          updatedAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        ),
        ReportConfig(
          id: 'builtin_tasks_prio',
          title: 'Tasks by Priority (All)',
          source: 'tasks',
          groupBy: 'priority',
          metric: 'count',
          rangeDays: 0,
          isBuiltIn: true,
          updatedAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        ),
        ...customReports.where((r) => !r.deleted),
      ];

  /// Fast local-only initialization run before `runApp()` so startup never blocks on network.
  Future<void> initLocal({required bool supabaseReady}) async {
    onlineEnabled = supabaseReady;
    _lastSignedInUserId = userId;
    await _loadLocalCache();
    await TempoColorStore.instance.load(force: true, userId: userId);
    _bindCategoryCloudHooks();
    await resetRecurringTasksIfNeeded(pushRemote: false);
    unawaited(NotificationService.instance.syncEventReminders(events));
  }

  /// Starts auth listeners, realtime subscription, and initial cloud sync after UI renders.
  Future<void> startOnline() async {
    if (_disposed || !onlineEnabled) return;
    _authSub?.cancel();
    _authSub = Supabase.instance.client.auth.onAuthStateChange.listen((data) async {
      if (_disposed) return;
      final ev = data.event;
      if (ev == AuthChangeEvent.signedIn) {
        final newUid = userId;
        _lastSignedInUserId = newUid;
        await _loadLocalCache();
        await TempoColorStore.instance.load(force: true, userId: newUid);
        if (_disposed || userId != newUid) return;
        await _migrateLocalOfflineDataIfAny();
        if (_disposed || userId != newUid) return;
        await resetRecurringTasksIfNeeded();
        if (_disposed || userId != newUid) return;
        await _startRealtimeAndFetch();
      } else if (ev == AuthChangeEvent.tokenRefreshed) {
        if (isSignedIn && !realtimeConnected) {
          await _startRealtimeAndFetch();
        }
      } else if (ev == AuthChangeEvent.signedOut) {
        if (isSignedIn) return;
        final prevUid = _lastSignedInUserId;
        _lastSignedInUserId = null;
        _cancelReconnect();
        _oauthDeadline?.cancel();
        _oauthDeadline = null;
        final prevServer = _oauthServer;
        _oauthServer = null;
        await prevServer?.close(force: true);
        await _teardownChannel();
        if (_disposed || isSignedIn) return;
        _clearMemoryState();
        if (prevUid != null) {
          await _clearUserCacheOnDisk(prevUid);
        }
        await NotificationService.instance.cancelAll();
        if (_disposed || isSignedIn) return;
        await _loadLocalCache();
        if (!_disposed && !isSignedIn) {
          unawaited(NotificationService.instance.syncEventReminders(events));
          notifyListeners();
        }
      }
    }, onError: (Object err) {
      if (_disposed) return;
      lastError = 'Authentication error. Please try signing in again.';
      notifyListeners();
    });

    if (isSignedIn) {
      await _migrateLocalOfflineDataIfAny();
      await resetRecurringTasksIfNeeded();
      await _startRealtimeAndFetch();
    }
  }

  void _clearMemoryState() {
    _stateEpoch++;
    _mutationVersion++;
    events = [];
    tasks = [];
    focusLogs = [];
    customReports = [];
    _outbox.clear();
    _lastOwnUpsertAt.clear();
    _inFlightOpId = null;
    lastError = null;
    realtimeConnected = false;
  }

  void _cancelReconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _reconnectAttempt = 0;
  }

  void _scheduleReconnect() {
    if (_disposed || !isSignedIn || _reconnectTimer != null) return;
    final delaySecs = min(60, 2 << _reconnectAttempt.clamp(0, 5));
    _reconnectAttempt++;
    _reconnectTimer = Timer(Duration(seconds: delaySecs), () {
      _reconnectTimer = null;
      if (_disposed || !isSignedIn) return;
      unawaited(_startRealtimeAndFetch());
    });
  }

  Future<void> _teardownChannel({bool clearSubscribing = true}) async {
    _rtDebounce?.cancel();
    _rtDebounce = null;
    _subscribedUserId = null;
    realtimeConnected = false;
    if (clearSubscribing) _subscribing = false;
    final ch = _channel;
    _channel = null;
    if (ch != null && onlineEnabled) {
      await Supabase.instance.client.removeChannel(ch).catchError((_) => '');
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelReconnect();
    _oauthDeadline?.cancel();
    _oauthDeadline = null;
    final srv = _oauthServer;
    _oauthServer = null;
    unawaited(srv?.close(force: true));
    _authSub?.cancel();
    _rtDebounce?.cancel();
    final ch = _channel;
    _channel = null;
    if (ch != null && onlineEnabled) {
      unawaited(Supabase.instance.client.removeChannel(ch).catchError((_) => ''));
    }
    super.dispose();
  }

  /// Migrates any items created while in offline-only mode (`tempo_cache_v4_local`)
  /// into the newly signed-in user's account so offline work is never orphaned.
  Future<void> _migrateLocalOfflineDataIfAny() async {
    final uid = userId;
    if (uid == null) return;
    final prefs = await SharedPreferences.getInstance();
    if (_disposed || userId != uid) return;
    final localCacheRaw = prefs.getString(_cacheKeyFor(null));
    if (localCacheRaw == null || localCacheRaw.isEmpty) return;

    Map<String, dynamic> decoded;
    try {
      final raw = jsonDecode(localCacheRaw);
      if (raw is! Map<String, dynamic>) return;
      decoded = raw;
    } catch (_) {
      return;
    }

    final localEvents = _safeDecodeList(decoded['events'], TempoEvent.fromJson);
    final localTasks = _safeDecodeList(decoded['tasks'], TempoTask.fromJson);
    final localLogs = _safeDecodeList(decoded['focusLogs'], FocusLog.fromJson);
    final localReports = _safeDecodeList(decoded['customReports'], ReportConfig.fromJson);

    final hasAny = localEvents.isNotEmpty || localTasks.isNotEmpty || localLogs.isNotEmpty || localReports.isNotEmpty;
    if (!hasAny) {
      await prefs.remove(_cacheKeyFor(null));
      await prefs.remove(_outboxKeyFor(null));
      return;
    }

    final existingEventIds = events.map((e) => e.id).toSet();
    final existingTaskIds = tasks.map((t) => t.id).toSet();
    final existingLogIds = focusLogs.map((l) => l.id).toSet();
    final existingReportIds = customReports.map((r) => r.id).toSet();

    for (final e in localEvents) {
      if (!e.deleted && !existingEventIds.contains(e.id)) {
        events.add(e);
        _queueOp('upsert', 'tempo_events', e.id, e.toJson(userId: uid), isNew: true, clientUpdatedAt: e.updatedAt);
      }
    }
    for (final t in localTasks) {
      if (!t.deleted && !existingTaskIds.contains(t.id)) {
        tasks.add(t);
        _queueOp('upsert', 'tempo_tasks', t.id, t.toJson(userId: uid), isNew: true, clientUpdatedAt: t.updatedAt);
      }
    }
    for (final l in localLogs) {
      if (!l.deleted && !existingLogIds.contains(l.id)) {
        focusLogs.add(l);
        _queueOp('upsert', 'tempo_focus_logs', l.id, l.toJson(userId: uid), isNew: true, clientUpdatedAt: l.updatedAt);
      }
    }
    for (final r in localReports) {
      if (!r.deleted && !existingReportIds.contains(r.id)) {
        customReports.add(r);
        _queueOp('upsert', 'tempo_reports', r.id, r.toJson(userId: uid), isNew: true, clientUpdatedAt: r.updatedAt);
      }
    }

    final saved = await _saveLocalCache();
    if (!saved || _disposed || userId != uid) return;
    await prefs.remove(_cacheKeyFor(null));
    await prefs.remove(_outboxKeyFor(null));
  }

  /// Signs in with Google via OAuth 2.0 PKCE.
  /// On Linux, uses a hardened local loopback HTTP server on 127.0.0.1:43821.
  Future<void> signInWithGoogle() async {
    if (!onlineEnabled) return;
    if (_oauthInFlight) return;
    lastError = null;
    notifyListeners();

    if (Platform.isLinux) {
      _oauthInFlight = true;
      HttpServer? server;
      try {
        _oauthDeadline?.cancel();
        _oauthDeadline = null;
        final prevServer = _oauthServer;
        _oauthServer = null;
        await prevServer?.close(force: true);
        if (_disposed) return;

        try {
          server = await HttpServer.bind(InternetAddress.loopbackIPv4, 43821, shared: false);
        } catch (e) {
          lastError = 'Port 43821 is busy. Close other Tempo instances and retry.';
          notifyListeners();
          return;
        }
        if (_disposed) {
          await server.close(force: true);
          return;
        }
        _oauthServer = server;
        final callbackUrl = 'http://127.0.0.1:${server.port}/callback';

        final deadline = Timer(const Duration(minutes: 2), () {
          if (_oauthServer == server) {
            _oauthServer = null;
            unawaited(server?.close(force: true));
            if (!_disposed && !isSignedIn) {
              lastError = 'Google sign-in timed out. Please try again.';
              notifyListeners();
            }
          }
        });
        _oauthDeadline = deadline;

        await Supabase.instance.client.auth.signInWithOAuth(
          OAuthProvider.google,
          redirectTo: callbackUrl,
          authScreenLaunchMode: LaunchMode.externalApplication,
        );

        unawaited(() async {
          try {
            await for (final req in server!) {
              if (_oauthServer != server || _disposed) {
                req.response.headers
                  ..set('Cache-Control', 'no-store')
                  ..set('X-Content-Type-Options', 'nosniff');
                req.response.statusCode = HttpStatus.serviceUnavailable;
                await req.response.close().catchError((_) {});
                break;
              }
              req.response.headers
                ..set('Cache-Control', 'no-store')
                ..set('X-Content-Type-Options', 'nosniff');

              final hostName = (req.headers.host ?? '').toLowerCase();
              final hostPort = req.headers.port;
              final validHost = (hostName == '127.0.0.1' || hostName == 'localhost') && hostPort == server.port;
              if (req.method != 'GET' || !validHost || req.uri.path != '/callback') {
                req.response.statusCode = HttpStatus.notFound;
                await req.response.close().catchError((_) {});
                continue;
              }

              final errParam = req.uri.queryParameters['error'];
              final code = req.uri.queryParameters['code'];
              if (errParam != null && errParam.isNotEmpty) {
                // Ignore stray/forged requests without aborting if error is not a real OAuth cancel,
                // and NEVER reflect raw untrusted query params into UI text.
                req.response.statusCode = HttpStatus.badRequest;
                req.response.headers.contentType = ContentType.html;
                req.response.write('<html><body style="font-family:sans-serif;text-align:center;padding:48px"><h2>Sign-in cancelled</h2><p>You can close this tab and try again in Tempo Calendar.</p></body></html>');
                await req.response.close().catchError((_) {});
                if (_oauthServer == server && !_disposed && errParam == 'access_denied') {
                  lastError = 'Google sign-in was cancelled.';
                  notifyListeners();
                  break;
                }
                continue;
              }

              if (code == null || code.isEmpty) {
                // Stray hit on /callback without a code — ignore without aborting the real OAuth callback!
                req.response.statusCode = HttpStatus.badRequest;
                await req.response.close().catchError((_) {});
                continue;
              }

              try {
                await Supabase.instance.client.auth.getSessionFromUrl(req.requestedUri);
              } catch (_) {
                // Invalid or replayed code — reject this request but keep listening until real callback or timeout
                req.response.statusCode = HttpStatus.badRequest;
                req.response.headers.contentType = ContentType.html;
                req.response.write('<html><body style="font-family:sans-serif;text-align:center;padding:48px"><h2>Sign-in could not be verified</h2><p>Please retry from Tempo Calendar.</p></body></html>');
                await req.response.close().catchError((_) {});
                continue;
              }

              if (_oauthServer != server || _disposed) {
                // Sign-out or timeout happened while exchange was in flight
                req.response.statusCode = HttpStatus.gone;
                await req.response.close().catchError((_) {});
                if (!_disposed && isSignedIn) {
                  unawaited(Supabase.instance.client.auth.signOut().catchError((_) {}));
                }
                break;
              }

              req.response.headers.contentType = ContentType.html;
              req.response.write(
                '<html><body style="font-family:sans-serif;text-align:center;padding:48px">'
                '<h2>Signed in to Tempo Calendar</h2>'
                '<p>You can close this tab and return to the app.</p>'
                '</body></html>',
              );
              await req.response.close().catchError((_) {});
              break;
            }
          } catch (_) {
            if (_oauthServer == server && !_disposed && !isSignedIn) {
              lastError = 'Google sign-in failed. Please try again.';
              notifyListeners();
            }
          } finally {
            deadline.cancel();
            if (_oauthDeadline == deadline) _oauthDeadline = null;
            if (_oauthServer == server) _oauthServer = null;
            await server?.close(force: true);
          }
        }());
      } catch (e) {
        if (_oauthServer == server) {
          _oauthDeadline?.cancel();
          _oauthDeadline = null;
          _oauthServer = null;
          await server?.close(force: true);
        }
        lastError = 'Could not launch Google sign-in.';
        notifyListeners();
      } finally {
        _oauthInFlight = false;
      }
      return;
    }

    // Android: deep-link callback app.tempo.calendar://login-callback
    try {
      await Supabase.instance.client.auth.signInWithOAuth(
        OAuthProvider.google,
        redirectTo: 'app.tempo.calendar://login-callback',
        authScreenLaunchMode: LaunchMode.externalApplication,
      );
    } catch (_) {
      lastError = 'Google sign-in failed. Please try again.';
      notifyListeners();
    }
  }

  Future<void> signInWithEmail(String email, String password) async {
    if (!onlineEnabled) return;
    lastError = null;
    await Supabase.instance.client.auth.signInWithPassword(email: email.trim(), password: password);
  }

  void clearError() {
    if (lastError != null) {
      lastError = null;
      notifyListeners();
    }
  }

  Future<bool> signUpWithEmail(String email, String password) async {
    if (!onlineEnabled) return false;
    lastError = null;
    final res = await Supabase.instance.client.auth.signUp(email: email.trim(), password: password);
    return res.session == null;
  }

  /// Attempts to flush pending outbox changes before signing out.
  /// Returns `false` (without signing out) if unsynced changes remain and `force == false`.
  Future<bool> signOut({bool force = false}) async {
    if (!onlineEnabled) return true;
    final prevUid = userId;

    if (!force && _outbox.isNotEmpty) {
      final deadline = DateTime.now().add(const Duration(seconds: 6));
      while (_outbox.isNotEmpty && DateTime.now().isBefore(deadline)) {
        final remaining = deadline.difference(DateTime.now());
        if (remaining <= Duration.zero) break;
        final beforeLen = _outbox.length;
        try {
          await _flushOutbox().timeout(remaining);
        } catch (_) {
          break;
        }
        if (_outbox.isEmpty || (_flushFuture == null && !_flushRequestedAgain && _outbox.length >= beforeLen)) {
          break;
        }
      }
      if (_outbox.isNotEmpty) {
        return false;
      }
    }

    _cancelReconnect();
    _oauthDeadline?.cancel();
    _oauthDeadline = null;
    final prevServer = _oauthServer;
    _oauthServer = null;
    await prevServer?.close(force: true);
    await _teardownChannel();
    await NotificationService.instance.cancelAll();
    try {
      await Supabase.instance.client.auth.signOut();
    } catch (_) {
      try {
        await Supabase.instance.client.auth.signOut(scope: SignOutScope.local);
      } catch (_) {}
    } finally {
      if (!isSignedIn) {
        _lastSignedInUserId = null;
        _clearMemoryState();
        if (prevUid != null) {
          await _clearUserCacheOnDisk(prevUid);
        }
        // Reload local offline cache so tapping "Continue Offline" never overwrites earlier local items!
        await _loadLocalCache();
        await TempoColorStore.instance.load(force: true, userId: null);
        if (!_disposed && !isSignedIn) {
          unawaited(NotificationService.instance.syncEventReminders(events));
          notifyListeners();
        }
      }
    }
    return !isSignedIn;
  }

  Future<void> _startRealtimeAndFetch() async {
    final uid = userId;
    if (_disposed || !isSignedIn || uid == null) return;
    if (_subscribing) return;
    if (_channel != null && _subscribedUserId == uid && realtimeConnected) {
      await _pullAll();
      return;
    }

    _subscribing = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    try {
      await _teardownChannel(clearSubscribing: false);
      if (_disposed || !isSignedIn || userId != uid) return;

      final client = Supabase.instance.client;
      final filter = PostgresChangeFilter(
        type: PostgresChangeFilterType.eq,
        column: 'user_id',
        value: uid,
      );

      void onDbChange(PostgresChangePayload _) {
        if (_disposed || userId != uid) return;
        _rtDebounce?.cancel();
        _rtDebounce = Timer(const Duration(milliseconds: 350), () {
          if (!_disposed && userId == uid) unawaited(_pullAll());
        });
      }

      final ch = client
          .channel('tempo_sync_$uid')
          .onPostgresChanges(event: PostgresChangeEvent.all, schema: 'public', table: 'tempo_events', filter: filter, callback: onDbChange)
          .onPostgresChanges(event: PostgresChangeEvent.all, schema: 'public', table: 'tempo_tasks', filter: filter, callback: onDbChange)
          .onPostgresChanges(event: PostgresChangeEvent.all, schema: 'public', table: 'tempo_focus_logs', filter: filter, callback: onDbChange)
          .onPostgresChanges(event: PostgresChangeEvent.all, schema: 'public', table: 'tempo_reports', filter: filter, callback: onDbChange)
          .onPostgresChanges(event: PostgresChangeEvent.all, schema: 'public', table: 'tempo_categories', filter: filter, callback: onDbChange);

      _channel = ch;
      _subscribedUserId = uid;

      // Subscribe first so no change between initial pull and subscribe completion is missed!
      ch.subscribe((status, [error]) {
        if (_disposed || _channel != ch) return;
        if (status == RealtimeSubscribeStatus.subscribed) {
          realtimeConnected = true;
          _reconnectAttempt = 0;
          if (!_disposed) notifyListeners();
          unawaited(_pullAll());
        } else if (status == RealtimeSubscribeStatus.channelError ||
            status == RealtimeSubscribeStatus.timedOut ||
            status == RealtimeSubscribeStatus.closed) {
          realtimeConnected = false;
          _subscribedUserId = null;
          _channel = null;
          unawaited(client.removeChannel(ch).catchError((_) => ''));
          if (!_disposed) notifyListeners();
          _scheduleReconnect();
        }
      });

      // Also kick off immediate pull so data loads without waiting for WebSocket handshake
      await _pullAll();
    } finally {
      _subscribing = false;
    }
  }

  Future<void> refreshNow() async {
    await resetRecurringTasksIfNeeded();
    if (!isSignedIn) {
      unawaited(NotificationService.instance.syncEventReminders(events));
      notifyListeners();
      return;
    }
    if (_channel == null || _subscribedUserId != userId || !realtimeConnected) {
      await _startRealtimeAndFetch();
    } else {
      await _pullAll();
    }
  }

  Future<void> _flushOutbox() async {
    if (_flushFuture != null) {
      _flushRequestedAgain = true;
      await _flushFuture;
      return;
    }
    if (_disposed || !isSignedIn || _outbox.isEmpty) return;

    final reqUser = userId;
    final epoch = _stateEpoch;
    if (reqUser == null) return;

    final completer = Completer<void>();
    _flushFuture = completer.future;

    try {
      final client = Supabase.instance.client;
      while (!_disposed && isSignedIn && userId == reqUser && _stateEpoch == epoch && _outbox.isNotEmpty) {
        final item = Map<String, dynamic>.from(_outbox.first);
        final rawOpId = item['opId'];
        final String? opId = rawOpId is String && rawOpId.isNotEmpty ? rawOpId : null;
        _inFlightOpId = opId;

        try {
          final table = item['table'];
          final op = item['op'];
          final id = item['id'];
          if (table is! String || op is! String || id is! String || opId == null) {
            // Malformed queued op — discard without bricking queue
            _removeOpById(opId, fallbackFirst: true);
            await _saveLocalCache();
            continue;
          }

          if (op == 'upsert') {
            final rawPayload = item['payload'];
            if (rawPayload is! Map) {
              _removeOpById(opId);
              await _saveLocalCache();
              continue;
            }
            final payload = Map<String, dynamic>.from(rawPayload);
            payload['user_id'] = reqUser;
            final isNew = item['isNew'] == true;
            final rawClientUpd = item['clientUpdatedAt'];
            if (rawClientUpd != null && rawClientUpd is! String) {
              _removeOpById(opId, fallbackFirst: true);
              await _saveLocalCache();
              continue;
            }
            final String? clientUpdStr = rawClientUpd as String?;
            final clientUpd = clientUpdStr != null ? DateTime.tryParse(clientUpdStr)?.toUtc() : null;

            if (!isNew) {
              // Check server state to prevent stale offline edits from clobbering newer edits or reviving tombstones
              final remote = await client
                  .from(table)
                  .select('updated_at, deleted')
                  .eq('id', id)
                  .eq('user_id', reqUser)
                  .maybeSingle();
              if (_disposed || userId != reqUser || _stateEpoch != epoch) return;
              if (remote == null || remote['deleted'] == true) {
                // Row was already deleted on server — NEVER revive it!
                _removeOpById(opId);
                await _saveLocalCache();
                continue;
              }
              final remoteUpd = DateTime.tryParse((remote['updated_at'] ?? '').toString())?.toUtc();
              if (clientUpd != null && remoteUpd != null && remoteUpd.isAfter(clientUpd)) {
                _removeOpById(opId);
                await _saveLocalCache();
                continue;
              }
              // Atomic UPDATE WHERE deleted = false so a concurrent delete can NEVER be revived
              final updateBody = Map<String, dynamic>.from(payload)..remove('id')..remove('user_id');
              await client
                  .from(table)
                  .update(updateBody)
                  .eq('id', id)
                  .eq('user_id', reqUser)
                  .eq('deleted', false);
            } else {
              await client.from(table).upsert(payload);
            }
            if (_disposed || userId != reqUser || _stateEpoch != epoch) return;
            _lastOwnUpsertAt['$table:$id'] = DateTime.now().toUtc();
            _removeOpById(opId);
            await _saveLocalCache();
          } else if (op == 'delete') {
            final rawDeletedAt = item['deletedAt'];
            if (rawDeletedAt != null && rawDeletedAt is! String) {
              _removeOpById(opId, fallbackFirst: true);
              await _saveLocalCache();
              continue;
            }
            final deletedAtStr = (rawDeletedAt is String && rawDeletedAt.isNotEmpty)
                ? rawDeletedAt
                : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true).toIso8601String();
            final deletedAt = DateTime.tryParse(deletedAtStr)?.toUtc();
            final ownUpsertAt = _lastOwnUpsertAt['$table:$id'];
            final afterOwnUpsert = item['afterOwnUpsert'] == true;
            final recentlyUpsertedBySelf = afterOwnUpsert || (ownUpsertAt != null &&
                DateTime.now().toUtc().difference(ownUpsertAt).abs().inSeconds <= 60);

            if (deletedAt != null && !recentlyUpsertedBySelf) {
              final remote = await client
                  .from(table)
                  .select('updated_at, deleted')
                  .eq('id', id)
                  .eq('user_id', reqUser)
                  .maybeSingle();
              if (_disposed || userId != reqUser || _stateEpoch != epoch) return;
              if (remote != null) {
                final remoteUpd = DateTime.tryParse((remote['updated_at'] ?? '').toString())?.toUtc();
                if (remoteUpd != null && remoteUpd.isAfter(deletedAt)) {
                  // Remote row was edited on another device more recently than this offline delete
                  _removeOpById(opId);
                  await _saveLocalCache();
                  continue;
                }
              }
            }

            await client
                .from(table)
                .update({'deleted': true, 'updated_at': deletedAtStr})
                .eq('id', id)
                .eq('user_id', reqUser);
            if (_disposed || userId != reqUser || _stateEpoch != epoch) return;
            _lastOwnUpsertAt.remove('$table:$id');
            _removeOpById(opId);
            await _saveLocalCache();
          } else {
            _removeOpById(opId);
            await _saveLocalCache();
          }
        } on PostgrestException catch (e) {
          if (_disposed || userId != reqUser || _stateEpoch != epoch) return;
          const permanentCodes = {
            '23514', '22001', '22P02', 'P0001',
            '23502', '23503', '42501', '42703', 'PGRST204',
          };
          if (permanentCodes.contains(e.code)) {
            _removeOpById(opId, fallbackFirst: true);
            await _saveLocalCache();
            lastError = 'Dropped invalid queued change: ${e.message}';
            notifyListeners();
          } else {
            lastError = 'Sync paused (will retry): ${e.message}';
            notifyListeners();
            break;
          }
        } on TypeError catch (_) {
          if (_disposed || userId != reqUser || _stateEpoch != epoch) return;
          _removeOpById(opId, fallbackFirst: true);
          await _saveLocalCache();
          lastError = 'Dropped corrupt queued change.';
          notifyListeners();
        } on FormatException catch (_) {
          if (_disposed || userId != reqUser || _stateEpoch != epoch) return;
          _removeOpById(opId, fallbackFirst: true);
          await _saveLocalCache();
          lastError = 'Dropped malformed queued change.';
          notifyListeners();
        } catch (_) {
          if (_disposed || userId != reqUser || _stateEpoch != epoch) return;
          lastError = 'Sync paused (offline — will retry when connected)';
          notifyListeners();
          break;
        }
      }
    } finally {
      _inFlightOpId = null;
      _flushFuture = null;
      completer.complete();
    }

    if (_flushRequestedAgain) {
      _flushRequestedAgain = false;
      if (!_disposed && isSignedIn && _outbox.isNotEmpty) {
        unawaited(_flushOutbox());
      }
    }
  }

  Future<List<Map<String, dynamic>>> _fetchAllPages(
    String table, {
    required String orderCol,
    required bool ascending,
    required String reqUser,
  }) async {
    final client = Supabase.instance.client;
    final rows = <Map<String, dynamic>>[];
    for (int page = 0; page < _maxPages; page++) {
      final from = page * _pageSize;
      final to = from + _pageSize - 1;
      final batch = await client
          .from(table)
          .select()
          .eq('user_id', reqUser)
          .eq('deleted', false)
          .order(orderCol, ascending: ascending)
          .order('id', ascending: true)
          .range(from, to);
      for (final r in (batch as List)) {
        if (r is Map) rows.add(Map<String, dynamic>.from(r));
      }
      if (batch.length < _pageSize) break;
    }
    return rows;
  }

  Future<void> _pullAll() async {
    if (_pullFuture != null) {
      _pullRequestedAgain = true;
      await _pullFuture;
      return;
    }
    if (_disposed || !isSignedIn) return;
    final reqUser = userId;
    final epoch = _stateEpoch;
    if (reqUser == null) return;

    final completer = Completer<void>();
    _pullFuture = completer.future;
    syncing = true;
    notifyListeners();
    try {
      int attempts = 0;
      do {
        _pullRequestedAgain = false;
        attempts++;
        await _flushOutbox();
        if (_disposed || userId != reqUser || _stateEpoch != epoch) return;

        final startMutVer = _mutationVersion;
        final results = await Future.wait([
          _fetchAllPages('tempo_events', orderCol: 'start_at', ascending: true, reqUser: reqUser),
          _fetchAllPages('tempo_tasks', orderCol: 'updated_at', ascending: false, reqUser: reqUser),
          _fetchAllPages('tempo_focus_logs', orderCol: 'logged_date', ascending: false, reqUser: reqUser),
          _fetchAllPages('tempo_reports', orderCol: 'updated_at', ascending: false, reqUser: reqUser),
        ]);
        if (_disposed || userId != reqUser || _stateEpoch != epoch) return;
        if (_mutationVersion != startMutVer) {
          if (attempts < 4) _pullRequestedAgain = true;
          continue;
        }

        // Preserve any items still pending in _outbox (including writes queued while pull was in flight!)
        final pendingEventIds = _pendingIds('tempo_events');
        final pendingTaskIds = _pendingIds('tempo_tasks');
        final pendingLogIds = _pendingIds('tempo_focus_logs');
        final pendingReportIds = _pendingIds('tempo_reports');

        final serverEvents = _safeDecodeList(results[0], TempoEvent.fromJson)
            .where((e) => !pendingEventIds.contains(e.id));
        events = [...serverEvents, ...events.where((e) => pendingEventIds.contains(e.id))]
          ..sort((a, b) => a.startAt.compareTo(b.startAt));

        final serverTasks = _safeDecodeList(results[1], TempoTask.fromJson)
            .where((t) => !pendingTaskIds.contains(t.id));
        tasks = [...serverTasks, ...tasks.where((t) => pendingTaskIds.contains(t.id))];

        final serverLogs = _safeDecodeList(results[2], FocusLog.fromJson)
            .where((l) => !pendingLogIds.contains(l.id));
        focusLogs = [...serverLogs, ...focusLogs.where((l) => pendingLogIds.contains(l.id))];

        final serverReports = _safeDecodeList(results[3], ReportConfig.fromJson)
            .where((r) => !pendingReportIds.contains(r.id));
        customReports = [...serverReports, ...customReports.where((r) => pendingReportIds.contains(r.id))];

        await _pullCategories(reqUser);
        await resetRecurringTasksIfNeeded(pushRemote: true);
        await _saveLocalCache();
        if (_outbox.isEmpty && (lastError == null || !lastError!.startsWith('Dropped'))) {
          lastError = null;
        }
        unawaited(NotificationService.instance.syncEventReminders(events));
      } while (_pullRequestedAgain && !_disposed && isSignedIn && userId == reqUser && _stateEpoch == epoch && attempts < 4);
    } catch (e) {
      if (!_disposed && userId == reqUser && _stateEpoch == epoch) {
        lastError = 'Sync offline (using local cache): $e';
      }
    } finally {
      _pullFuture = null;
      _pullRequestedAgain = false;
      completer.complete();
      if (!_disposed) {
        syncing = false;
        notifyListeners();
      }
    }
  }

  void _bindCategoryCloudHooks() {
    TempoColorStore.instance.onCloudUpsertCategory = (cat) async {
      final uid = userId;
      if (_disposed || !isSignedIn || uid == null) return;
      try {
        await Supabase.instance.client.from('tempo_categories').upsert(
          {
            'user_id': uid,
            'id': cat.id,
            'label': cat.label,
            'color_hex': TempoColorStore.toHex(cat.color),
            'deleted': false,
          },
          onConflict: 'user_id,id',
        );
      } catch (_) {}
    };
    TempoColorStore.instance.onCloudDeleteCategory = (id) async {
      final uid = userId;
      if (_disposed || !isSignedIn || uid == null) return;
      try {
        await Supabase.instance.client.from('tempo_categories').upsert(
          {
            'user_id': uid,
            'id': id,
            'label': id,
            'color_hex': '#4F46E5',
            'deleted': true,
          },
          onConflict: 'user_id,id',
        );
      } catch (_) {}
    };
    TempoColorStore.instance.onCloudResetCategories = (presets, deletedIds) async {
      final uid = userId;
      if (_disposed || !isSignedIn || uid == null) return;
      try {
        final rows = <Map<String, dynamic>>[
          for (final p in presets)
            {
              'user_id': uid,
              'id': p.id,
              'label': p.label,
              'color_hex': TempoColorStore.toHex(p.color),
              'deleted': false,
            },
          for (final id in deletedIds)
            {
              'user_id': uid,
              'id': id,
              'label': id,
              'color_hex': '#4F46E5',
              'deleted': true,
            },
        ];
        if (rows.isNotEmpty) {
          await Supabase.instance.client.from('tempo_categories').upsert(rows, onConflict: 'user_id,id');
        }
      } catch (_) {}
    };
  }

  Future<void> _pullCategories(String reqUser) async {
    if (_disposed || !isSignedIn || userId != reqUser) return;
    try {
      final raw = await Supabase.instance.client
          .from('tempo_categories')
          .select('id, label, color_hex, deleted')
          .eq('user_id', reqUser)
          .order('id', ascending: true);
      final rows = (raw as List).whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
      if (!_disposed && userId == reqUser) {
        await TempoColorStore.instance.applyCloudCategories(rows);
      }
    } catch (_) {
      // Gracefully ignore if tempo_categories table is not yet migrated on an older backend
    }
  }

  Set<String> _pendingIds(String table) =>
      _outbox.where((o) => o['table'] == table && o['id'] is String).map((o) => o['id'] as String).toSet();

  String _queueOp(
    String op,
    String table,
    String id,
    Map<String, dynamic> payload, {
    bool isNew = false,
    DateTime? clientUpdatedAt,
    DateTime? deletedAt,
    bool afterOwnUpsert = false,
  }) {
    final opId = _uuid.v4();
    _outbox.add({
      'opId': opId,
      'op': op,
      'table': table,
      'id': id,
      'payload': payload,
      'isNew': isNew,
      if (clientUpdatedAt != null) 'clientUpdatedAt': clientUpdatedAt.toUtc().toIso8601String(),
      if (deletedAt != null) 'deletedAt': deletedAt.toUtc().toIso8601String(),
      if (afterOwnUpsert) 'afterOwnUpsert': true,
    });
    return opId;
  }

  void _removeOpById(String? opId, {bool fallbackFirst = false}) {
    if (opId != null) {
      _outbox.removeWhere((o) => o['opId'] == opId);
    } else if (fallbackFirst && _outbox.isNotEmpty) {
      _outbox.removeAt(0);
    }
  }

  /// Queue-first write: persists op to outbox BEFORE sending so app kill mid-request never loses data,
  /// and removes ONLY that specific opId on success.
  Future<void> _enqueueUpsert(String table, String id, Map<String, dynamic> payload, {required bool isNew, required DateTime updatedAt}) async {
    _mutationVersion++;
    if (isSignedIn && userId != null) {
      payload['user_id'] = userId;
      _queueOp('upsert', table, id, payload, isNew: isNew, clientUpdatedAt: updatedAt);
    }
    await _saveLocalCache();
    if (isSignedIn) {
      unawaited(_flushOutbox());
    }
  }

  Future<void> _enqueueDelete(String table, String id) async {
    _mutationVersion++;
    final now = DateTime.now().toUtc();
    if (isSignedIn && userId != null) {
      final hasInFlightUpsert = _inFlightOpId != null &&
          _outbox.any((o) => o['table'] == table && o['id'] == id && o['op'] == 'upsert' && o['opId'] == _inFlightOpId);
      // Drop any not-yet-in-flight upserts for this same record so they don't needlessly race with delete
      _outbox.removeWhere((o) => o['table'] == table && o['id'] == id && o['op'] == 'upsert' && o['opId'] != _inFlightOpId);
      _queueOp('delete', table, id, const {}, deletedAt: now, afterOwnUpsert: hasInFlightUpsert);
    }
    await _saveLocalCache();
    if (isSignedIn) {
      unawaited(_flushOutbox());
    }
  }

  /// Resets recurring daily/weekly tasks when a new day or week has started.
  Future<void> resetRecurringTasksIfNeeded({bool pushRemote = true}) async {
    final nowLocal = DateTime.now();
    final today = DateTime(nowLocal.year, nowLocal.month, nowLocal.day);
    final startOfWeek = DateTime(today.year, today.month, today.day - (today.weekday - 1));
    bool changed = false;

    for (int i = 0; i < tasks.length; i++) {
      final t = tasks[i];
      if (t.deleted) continue;
      final rec = t.recurrence.trim().toLowerCase();
      if (rec != 'daily' && rec != 'weekly') continue;
      if (!t.done && t.streak == 0) continue;

      final lastStr = t.lastCompletedDate;
      DateTime? lastDate;
      if (lastStr != null && lastStr.length == 10) {
        final parts = lastStr.split('-');
        if (parts.length == 3) {
          final y = int.tryParse(parts[0]);
          final m = int.tryParse(parts[1]);
          final d = int.tryParse(parts[2]);
          if (y != null && m != null && d != null) lastDate = DateTime(y, m, d);
        }
      }

      if (rec == 'daily') {
        final missedDays = lastDate == null
            ? 2
            : DateTime.utc(today.year, today.month, today.day)
                .difference(DateTime.utc(lastDate.year, lastDate.month, lastDate.day))
                .inDays;
        final shouldUncheck = t.done && (lastDate == null || lastDate.isBefore(today));
        final shouldZeroStreak = t.streak > 0 && missedDays > 1;
        if (shouldUncheck || shouldZeroStreak) {
          final nextStreak = missedDays > 1 ? 0 : t.streak;
          final updated = t.copyWith(done: shouldUncheck ? false : t.done, streak: nextStreak, updatedAt: DateTime.now().toUtc());
          tasks[i] = updated;
          changed = true;
          if (pushRemote && isSignedIn) {
            await _enqueueUpsert('tempo_tasks', updated.id, updated.toJson(userId: userId), isNew: false, updatedAt: updated.updatedAt);
          }
        }
      } else if (rec == 'weekly') {
        final prevWeekStart = DateTime(startOfWeek.year, startOfWeek.month, startOfWeek.day - 7);
        final missedWeek = lastDate == null || lastDate.isBefore(prevWeekStart);
        final shouldUncheck = t.done && (lastDate == null || lastDate.isBefore(startOfWeek));
        final shouldZeroStreak = t.streak > 0 && missedWeek;
        if (shouldUncheck || shouldZeroStreak) {
          final nextStreak = missedWeek ? 0 : t.streak;
          final updated = t.copyWith(done: shouldUncheck ? false : t.done, streak: nextStreak, updatedAt: DateTime.now().toUtc());
          tasks[i] = updated;
          changed = true;
          if (pushRemote && isSignedIn) {
            await _enqueueUpsert('tempo_tasks', updated.id, updated.toJson(userId: userId), isNew: false, updatedAt: updated.updatedAt);
          }
        }
      }
    }

    if (changed) {
      await _saveLocalCache();
      if (!_disposed) notifyListeners();
    }
  }

  // --- Mutations ---
  Future<String> addEvent({
    required String title,
    required DateTime startLocal,
    required DateTime endLocal,
    String category = 'focus',
    String? colorHex,
    int? reminderMins = 30,
    String reminderMode = 'notification',
    bool isAllDay = false,
    bool completed = false,
    String location = '',
    String notes = '',
    String recurrence = 'none',
  }) async {
    final maxEnd = startLocal.add(const Duration(days: 366));
    final rawEnd = !endLocal.isAfter(startLocal) ? startLocal.add(const Duration(hours: 1)) : endLocal;
    final safeEnd = rawEnd.isAfter(maxEnd) ? maxEnd : rawEnd;
    final now = DateTime.now().toUtc();
    final ev = TempoEvent(
      id: _uuid.v4(),
      title: _clampNonEmpty(title, 300, 'Untitled Event'),
      startAt: startLocal.toUtc(),
      endAt: safeEnd.toUtc(),
      tz: _clampNonEmpty(NotificationService.instance.localTzName, 64, 'UTC'),
      category: _clampNonEmpty(category, 40, 'focus'),
      colorHex: normalizeColorHex(colorHex),
      reminderMins: reminderMins?.clamp(0, 10080),
      reminderMode: reminderMode == 'alarm' ? 'alarm' : 'notification',
      isAllDay: isAllDay,
      completed: completed,
      location: _clamp(location, 200),
      notes: _clamp(notes, 4000),
      recurrence: _normRecurrence(recurrence),
      updatedAt: now,
    );
    events = [...events, ev]..sort((a, b) => a.startAt.compareTo(b.startAt));
    notifyListeners();
    unawaited(NotificationService.instance.syncEventReminders(events));
    await _enqueueUpsert('tempo_events', ev.id, ev.toJson(userId: userId), isNew: true, updatedAt: now);
    return ev.id;
  }

  Future<void> updateEvent(TempoEvent updated) async {
    final existsLocally = events.any((x) => x.id == updated.id);
    if (!existsLocally) return; // Do not resurrect an event deleted on another device while dialog was open
    final maxEnd = updated.startAt.add(const Duration(days: 366));
    final rawEnd = !updated.endAt.isAfter(updated.startAt)
        ? updated.startAt.add(const Duration(hours: 1))
        : updated.endAt;
    final safeEnd = rawEnd.isAfter(maxEnd) ? maxEnd : rawEnd;
    final now = DateTime.now().toUtc();
    final clean = updated.copyWith(
      title: _clampNonEmpty(updated.title, 300, 'Untitled Event'),
      endAt: safeEnd,
      tz: _clampNonEmpty(updated.tz, 64, 'UTC'),
      category: _clampNonEmpty(updated.category, 40, 'focus'),
      location: _clamp(updated.location, 200),
      notes: _clamp(updated.notes, 4000),
      recurrence: _normRecurrence(updated.recurrence),
      updatedAt: now,
    );
    events = events.map((x) => x.id == clean.id ? clean : x).toList()
      ..sort((a, b) => a.startAt.compareTo(b.startAt));
    notifyListeners();
    unawaited(NotificationService.instance.syncEventReminders(events));
    await _enqueueUpsert('tempo_events', clean.id, clean.toJson(userId: userId), isNew: false, updatedAt: now);
  }

  Future<void> deleteEvent(TempoEvent ev) async {
    events = events.where((x) => x.id != ev.id).toList();
    notifyListeners();
    unawaited(TempoColorStore.instance.pruneDeletedEvent(ev.id));
    unawaited(NotificationService.instance.cancelEventReminder(ev.id));
    unawaited(NotificationService.instance.syncEventReminders(events));
    await _enqueueDelete('tempo_events', ev.id);
  }

  /// Splits a long event (>= 45m) into two back-to-back sessions separated by [breakMins].
  /// Duplicates an existing event (offset by +1 hour by default).
  Future<String> duplicateEvent(TempoEvent ev, {Duration offset = const Duration(hours: 1)}) {
    final start = ev.startAt.toLocal().add(offset);
    final end = ev.endAt.toLocal().add(offset);
    return addEvent(
      title: '${ev.title} (Copy)',
      startLocal: start,
      endLocal: end,
      category: ev.category,
      colorHex: ev.colorHex,
      reminderMins: ev.reminderMins,
      reminderMode: ev.reminderMode,
      isAllDay: ev.isAllDay,
      location: ev.location,
      notes: ev.notes,
      recurrence: 'none',
    );
  }

  /// Finds the next free 15-minute aligned slot on [day] (default starting from next 15m from now or 9:00 AM).
  DateTime findNextFreeSlot(DateTime day, {int durationMins = 30, int bufferMins = 5}) {
    final now = DateTime.now();
    final targetDay = DateTime(day.year, day.month, day.day);
    final isToday = CalendarGridHelper.isSameDay(targetDay, now);
    DateTime cursor;
    if (isToday) {
      cursor = CalendarGridHelper.nextQuarterHour(now);
    } else {
      cursor = DateTime(targetDay.year, targetDay.month, targetDay.day, 9, 0);
    }
    final dayEnd = DateTime(targetDay.year, targetDay.month, targetDay.day, 23, 45);
    final occs = CalendarGridHelper.occurrencesForDay(events, targetDay)
        .where((o) => !o.event.isAllDay)
        .toList();
    final dur = Duration(minutes: durationMins.clamp(15, 480));
    final buf = Duration(minutes: bufferMins.clamp(0, 60));

    for (final occ in occs) {
      final busyStart = occ.startLocal.subtract(buf);
      final busyEnd = occ.endLocal.add(buf);
      if (cursor.add(dur).isAfter(busyStart) && cursor.isBefore(busyEnd)) {
        final snappedMin = CalendarGridHelper.snapMinutes(
          busyEnd.hour * 60.0 + busyEnd.minute,
          step: 15,
          maxVal: 23 * 60 + 45,
        );
        cursor = DateTime(targetDay.year, targetDay.month, targetDay.day, snappedMin ~/ 60, snappedMin % 60);
      }
    }
    if (cursor.isAfter(dayEnd)) {
      return DateTime(targetDay.year, targetDay.month, targetDay.day, 9, 0);
    }
    return cursor;
  }

  Future<String?> splitEvent(TempoEvent ev, {int breakMins = 10}) async {
    final totalMins = ev.endAt.difference(ev.startAt).inMinutes;
    final safeBreak = breakMins.clamp(0, 60);
    if (totalMins < 45 || totalMins - safeBreak < 30) return null;
    final workMins = totalMins - safeBreak;
    final firstHalf = workMins ~/ 2;
    final secondHalf = workMins - firstHalf;
    final firstEnd = ev.startAt.add(Duration(minutes: firstHalf));
    final secondStart = firstEnd.add(Duration(minutes: safeBreak));
    final secondEnd = secondStart.add(Duration(minutes: secondHalf));

    final baseTitle = ev.title.replaceAll(RegExp(r'\s*\(Part \d+\)\$'), '');
    await updateEvent(ev.copyWith(
      title: '$baseTitle (Part 1)',
      endAt: firstEnd,
    ));
    return addEvent(
      title: '$baseTitle (Part 2)',
      startLocal: secondStart.toLocal(),
      endLocal: secondEnd.toLocal(),
      category: ev.category,
      colorHex: ev.colorHex,
      location: ev.location,
      notes: ev.notes,
      recurrence: 'none',
    );
  }

  Future<void> restoreEvent(TempoEvent ev) async {
    final maxEnd = ev.startAt.add(const Duration(days: 366));
    final rawEnd = !ev.endAt.isAfter(ev.startAt) ? ev.startAt.add(const Duration(hours: 1)) : ev.endAt;
    final safeEnd = rawEnd.isAfter(maxEnd) ? maxEnd : rawEnd;
    final now = DateTime.now().toUtc();
    final restored = ev.copyWith(
      title: _clampNonEmpty(ev.title, 300, 'Untitled Event'),
      endAt: safeEnd,
      tz: _clampNonEmpty(ev.tz, 64, 'UTC'),
      category: _clampNonEmpty(ev.category, 40, 'focus'),
      location: _clamp(ev.location, 200),
      notes: _clamp(ev.notes, 4000),
      recurrence: _normRecurrence(ev.recurrence),
      deleted: false,
      updatedAt: now,
    );
    events = [...events.where((x) => x.id != restored.id), restored]
      ..sort((a, b) => a.startAt.compareTo(b.startAt));
    notifyListeners();
    unawaited(NotificationService.instance.syncEventReminders(events));
    await _enqueueUpsert('tempo_events', restored.id, restored.toJson(userId: userId), isNew: true, updatedAt: now);
  }

  Future<void> addTask(String title, {int mins = 30, String category = 'focus', String priority = 'P2', String recurrence = 'none', String notes = ''}) async {
    final safePrio = _validPriorities.contains(priority) ? priority : 'P2';
    final now = DateTime.now().toUtc();
    final t = TempoTask(
      id: _uuid.v4(),
      title: _clampNonEmpty(title, 300, 'Untitled Task'),
      durationMins: mins.clamp(1, 1440),
      category: _clampNonEmpty(category, 40, 'focus'),
      priority: safePrio,
      recurrence: _normRecurrence(recurrence),
      notes: _clamp(notes, 4000),
      createdAt: now,
      updatedAt: now,
    );
    tasks = [t, ...tasks];
    notifyListeners();
    await _enqueueUpsert('tempo_tasks', t.id, t.toJson(userId: userId), isNew: true, updatedAt: now);
  }

  Future<void> updateTask(TempoTask updated) async {
    if (!tasks.any((x) => x.id == updated.id)) return;
    final safePrio = _validPriorities.contains(updated.priority) ? updated.priority : 'P2';
    final now = DateTime.now().toUtc();
    final clean = updated.copyWith(
      title: _clampNonEmpty(updated.title, 300, 'Untitled Task'),
      durationMins: updated.durationMins.clamp(1, 1440),
      category: _clampNonEmpty(updated.category, 40, 'focus'),
      priority: safePrio,
      recurrence: _normRecurrence(updated.recurrence),
      notes: _clamp(updated.notes, 4000),
      updatedAt: now,
    );
    tasks = tasks.map((x) => x.id == clean.id ? clean : x).toList();
    notifyListeners();
    await _enqueueUpsert('tempo_tasks', clean.id, clean.toJson(userId: userId), isNew: false, updatedAt: now);
  }

  Future<void> toggleTask(TempoTask t) async {
    final current = tasks.where((x) => x.id == t.id).firstOrNull;
    if (current == null) return;
    final nextDone = !current.done;
    final nowLocal = DateTime.now();
    final today = DateTime(nowLocal.year, nowLocal.month, nowLocal.day);
    final todayStr = formatYmd(today);
    final startOfWeek = DateTime(today.year, today.month, today.day - (today.weekday - 1));
    final rec = current.recurrence.trim().toLowerCase();
    final isRecurring = rec != 'none';

    bool completedInCurrentPeriod = current.lastCompletedDate == todayStr;
    if (rec == 'weekly' && current.lastCompletedDate != null && current.lastCompletedDate!.length == 10) {
      final parts = current.lastCompletedDate!.split('-');
      if (parts.length == 3) {
        final y = int.tryParse(parts[0]);
        final m = int.tryParse(parts[1]);
        final d = int.tryParse(parts[2]);
        if (y != null && m != null && d != null) {
          completedInCurrentPeriod = !DateTime(y, m, d).isBefore(startOfWeek);
        }
      }
    }

    int nextStreak = current.streak;
    String? nextLastDate = current.lastCompletedDate;
    bool clearLastDate = false;

    if (nextDone) {
      if (isRecurring && !completedInCurrentPeriod) {
        nextStreak = (current.streak + 1).clamp(0, 100000);
      }
      nextLastDate = todayStr;
    } else {
      if (isRecurring && completedInCurrentPeriod && current.streak > 0) {
        nextStreak = current.streak - 1;
        if (nextStreak > 0) {
          nextLastDate = rec == 'weekly'
              ? formatYmd(DateTime(startOfWeek.year, startOfWeek.month, startOfWeek.day - 7))
              : formatYmd(DateTime(today.year, today.month, today.day - 1));
        } else {
          clearLastDate = true;
        }
      }
    }

    final updated = current.copyWith(
      done: nextDone,
      streak: nextStreak,
      lastCompletedDate: nextLastDate,
      clearLastCompletedDate: clearLastDate,
      updatedAt: DateTime.now().toUtc(),
    );
    await updateTask(updated);
  }

  Future<void> deleteTask(TempoTask t) async {
    tasks = tasks.where((x) => x.id != t.id).toList();
    notifyListeners();
    await _enqueueDelete('tempo_tasks', t.id);
  }

  Future<void> restoreTask(TempoTask t) async {
    final safePrio = _validPriorities.contains(t.priority) ? t.priority : 'P2';
    final now = DateTime.now().toUtc();
    final restored = t.copyWith(
      title: _clampNonEmpty(t.title, 300, 'Untitled Task'),
      durationMins: t.durationMins.clamp(1, 1440),
      category: _clampNonEmpty(t.category, 40, 'focus'),
      priority: safePrio,
      recurrence: _normRecurrence(t.recurrence),
      deleted: false,
      updatedAt: now,
    );
    tasks = [restored, ...tasks.where((x) => x.id != restored.id)];
    notifyListeners();
    await _enqueueUpsert('tempo_tasks', restored.id, restored.toJson(userId: userId), isNew: true, updatedAt: now);
  }

  Future<FocusLog> logFocus(
    String title,
    int minutes, {
    String category = 'focus',
    String mode = 'pomodoro',
    int pomodoros = 1,
    DateTime? loggedDate,
  }) async {
    final nowLocal = DateTime.now();
    final nowUtc = nowLocal.toUtc();
    final d = loggedDate ?? nowLocal;
    final log = FocusLog(
      id: _uuid.v4(),
      title: _clampNonEmpty(title, 300, 'Deep Focus'),
      loggedDate: DateTime(d.year, d.month, d.day),
      minutes: minutes.clamp(1, 1440),
      category: _clampNonEmpty(category, 40, 'focus'),
      mode: _clampNonEmpty(mode, 40, 'pomodoro'),
      pomodoros: pomodoros.clamp(0, 1000),
      updatedAt: nowUtc,
    );
    focusLogs = [log, ...focusLogs]
      ..sort((a, b) {
        final dc = b.loggedDate.compareTo(a.loggedDate);
        return dc != 0 ? dc : b.updatedAt.compareTo(a.updatedAt);
      });
    notifyListeners();
    await _enqueueUpsert('tempo_focus_logs', log.id, log.toJson(userId: userId), isNew: true, updatedAt: nowUtc);
    return log;
  }

  Future<void> updateFocusLog(FocusLog updated) async {
    final nowUtc = DateTime.now().toUtc();
    final clean = updated.copyWith(
      title: _clampNonEmpty(updated.title, 300, 'Deep Focus'),
      loggedDate: DateTime(updated.loggedDate.year, updated.loggedDate.month, updated.loggedDate.day),
      minutes: updated.minutes.clamp(1, 1440),
      category: _clampNonEmpty(updated.category, 40, 'focus'),
      mode: _clampNonEmpty(updated.mode, 40, 'pomodoro'),
      pomodoros: updated.pomodoros.clamp(0, 1000),
      deleted: false,
      updatedAt: nowUtc,
    );
    focusLogs = focusLogs.map((x) => x.id == clean.id ? clean : x).toList()
      ..sort((a, b) {
        final dc = b.loggedDate.compareTo(a.loggedDate);
        return dc != 0 ? dc : b.updatedAt.compareTo(a.updatedAt);
      });
    notifyListeners();
    await _enqueueUpsert('tempo_focus_logs', clean.id, clean.toJson(userId: userId), isNew: false, updatedAt: nowUtc);
  }

  Future<void> deleteFocusLog(FocusLog log) async {
    focusLogs = focusLogs.where((x) => x.id != log.id).toList();
    notifyListeners();
    await _enqueueDelete('tempo_focus_logs', log.id);
  }

  Future<void> restoreFocusLog(FocusLog log) async {
    final nowUtc = DateTime.now().toUtc();
    final restored = log.copyWith(
      title: _clampNonEmpty(log.title, 300, 'Deep Focus'),
      minutes: log.minutes.clamp(1, 1440),
      category: _clampNonEmpty(log.category, 40, 'focus'),
      mode: _clampNonEmpty(log.mode, 40, 'pomodoro'),
      pomodoros: log.pomodoros.clamp(0, 1000),
      deleted: false,
      updatedAt: nowUtc,
    );
    focusLogs = [restored, ...focusLogs.where((x) => x.id != restored.id)]
      ..sort((a, b) {
        final dc = b.loggedDate.compareTo(a.loggedDate);
        return dc != 0 ? dc : b.updatedAt.compareTo(a.updatedAt);
      });
    notifyListeners();
    await _enqueueUpsert('tempo_focus_logs', restored.id, restored.toJson(userId: userId), isNew: true, updatedAt: nowUtc);
  }

  int loggedFocusMinsForTitle(String title) {
    final needle = title.trim().toLowerCase();
    if (needle.isEmpty) return 0;
    var sum = 0;
    for (final f in focusLogs) {
      if (f.title.trim().toLowerCase() == needle) sum += f.minutes;
    }
    return sum;
  }

  Future<void> addReport(ReportConfig cfg) async {
    final now = DateTime.now().toUtc();
    final rep = cfg.copyWith(
      id: _uuid.v4(),
      title: _clampNonEmpty(cfg.title, 200, 'Custom Report'),
      rangeDays: cfg.rangeDays.clamp(0, 3650),
      deleted: false,
      isBuiltIn: false,
      updatedAt: now,
    );
    customReports = [rep, ...customReports];
    notifyListeners();
    await _enqueueUpsert('tempo_reports', rep.id, rep.toJson(userId: userId), isNew: true, updatedAt: now);
  }

  Future<void> updateReport(ReportConfig cfg) async {
    if (cfg.isBuiltIn) return;
    final now = DateTime.now().toUtc();
    final rep = cfg.copyWith(
      title: _clampNonEmpty(cfg.title, 200, 'Custom Report'),
      rangeDays: cfg.rangeDays.clamp(0, 3650),
      deleted: false,
      isBuiltIn: false,
      updatedAt: now,
    );
    customReports = customReports.map((x) => x.id == rep.id ? rep : x).toList();
    notifyListeners();
    await _enqueueUpsert('tempo_reports', rep.id, rep.toJson(userId: userId), isNew: false, updatedAt: now);
  }

  Future<void> deleteReport(ReportConfig cfg) async {
    if (cfg.isBuiltIn) return;
    customReports = customReports.where((x) => x.id != cfg.id).toList();
    notifyListeners();
    await _enqueueDelete('tempo_reports', cfg.id);
  }

  // --- Scoped, Expiring, Individually Revocable AI Tokens ---
  Future<List<AiTokenInfo>> listAiTokens() async {
    final uid = userId;
    if (!isSignedIn || uid == null) return const [];
    final rows = await Supabase.instance.client
        .from('tempo_api_tokens')
        .select('id, label, scopes, expires_at, revoked, last_used_at, created_at')
        .eq('user_id', uid)
        .eq('revoked', false)
        .order('created_at', ascending: false);
    return _safeDecodeList(rows as List, AiTokenInfo.fromJson);
  }

  Future<String?> generateAiToken({
    String label = 'Gemini Chat',
    List<String> scopes = const ['read', 'write'],
    int expiresInDays = 90,
  }) async {
    final uid = userId;
    if (!isSignedIn || uid == null) return null;
    final rng = Random.secure();
    final bytes = List<int>.generate(24, (_) => rng.nextInt(256));
    final rawToken = 'tempo_${base64Url.encode(bytes).replaceAll('=', '')}';
    final hash = sha256.convert(utf8.encode(rawToken)).toString();
    final validScopes = scopes.where((s) => s == 'read' || s == 'write' || s == 'delete').toSet().toList();
    final safeScopes = validScopes.isEmpty ? ['read'] : validScopes;
    final expiresAt = DateTime.now().toUtc().add(Duration(days: expiresInDays.clamp(1, 365)));

    await Supabase.instance.client.from('tempo_api_tokens').insert({
      'user_id': uid,
      'label': _clampNonEmpty(label, 80, 'Gemini Chat'),
      'token_hash': hash,
      'scopes': safeScopes,
      'expires_at': expiresAt.toIso8601String(),
    });
    return rawToken;
  }

  Future<void> revokeAiToken(String tokenId) async {
    final uid = userId;
    if (!isSignedIn || uid == null) return;
    await Supabase.instance.client
        .from('tempo_api_tokens')
        .update({'revoked': true})
        .eq('id', tokenId)
        .eq('user_id', uid);
  }

  Future<void> revokeAllAiTokens() async {
    final uid = userId;
    if (!isSignedIn || uid == null) return;
    await Supabase.instance.client
        .from('tempo_api_tokens')
        .update({'revoked': true})
        .eq('user_id', uid);
  }

  // --- Serialized, Fault-Tolerant Local Cache & Outbox ---
  List<T> _safeDecodeList<T>(dynamic raw, T Function(Map<String, dynamic>) fromJson) {
    if (raw is! List) return <T>[];
    final out = <T>[];
    for (final item in raw) {
      if (item is Map) {
        try {
          out.add(fromJson(Map<String, dynamic>.from(item)));
        } catch (e) {
          debugPrint('Skipped malformed cached item: $e');
        }
      }
    }
    return out;
  }

  Future<bool> _saveLocalCache() {
    final cacheKey = _cacheKey;
    final outboxKey = _outboxKey;
    final cacheStr = jsonEncode({
      'events': events.map((e) => e.toJson()).toList(),
      'tasks': tasks.map((t) => t.toJson()).toList(),
      'focusLogs': focusLogs.map((l) => l.toJson()).toList(),
      'customReports': customReports.map((r) => r.toJson()).toList(),
    });
    final outboxStr = jsonEncode(_outbox);

    final next = _saveQueue.then((_) async {
      final prefs = await SharedPreferences.getInstance();
      final ok1 = await prefs.setString(cacheKey, cacheStr);
      final ok2 = await prefs.setString(outboxKey, outboxStr);
      return ok1 && ok2;
    }).catchError((Object e) {
      debugPrint('_saveLocalCache error: $e');
      return false;
    });
    _saveQueue = next.then((_) {});
    return next;
  }

  Future<void> _clearUserCacheOnDisk(String uid) {
    final cacheKey = _cacheKeyFor(uid);
    final outboxKey = _outboxKeyFor(uid);
    final next = _saveQueue.then((_) async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(cacheKey);
      await prefs.remove(outboxKey);
    }).catchError((Object e) {
      debugPrint('_clearUserCacheOnDisk error: $e');
    });
    _saveQueue = next;
    return next;
  }

  Future<void> _loadLocalCache() async {
    final reqUid = userId;
    final epoch = _stateEpoch;
    final cacheKey = _cacheKey;
    final outboxKey = _outboxKey;
    final prefs = await SharedPreferences.getInstance();
    if (_disposed || userId != reqUid || _stateEpoch != epoch) return;
    final raw = prefs.getString(cacheKey);
    if (raw != null) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          events = _safeDecodeList(decoded['events'], TempoEvent.fromJson);
          tasks = _safeDecodeList(decoded['tasks'], TempoTask.fromJson);
          focusLogs = _safeDecodeList(decoded['focusLogs'], FocusLog.fromJson);
          customReports = _safeDecodeList(decoded['customReports'], ReportConfig.fromJson);
        }
      } catch (e) {
        debugPrint('Corrupt local cache JSON for $cacheKey: $e');
      }
    } else {
      events = [];
      tasks = [];
      focusLogs = [];
      customReports = [];
    }

    final rawOut = prefs.getString(outboxKey);
    _outbox.clear();
    if (rawOut != null) {
      try {
        final list = jsonDecode(rawOut);
        if (list is List) {
          for (final item in list) {
            if (item is Map &&
                item['opId'] is String &&
                (item['opId'] as String).isNotEmpty &&
                item['table'] is String &&
                item['op'] is String &&
                item['id'] is String) {
              _outbox.add(Map<String, dynamic>.from(item));
            }
          }
        }
      } catch (e) {
        debugPrint('Corrupt local outbox JSON for $outboxKey: $e');
      }
    }
  }
}
