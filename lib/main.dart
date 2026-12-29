import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'services/auth_sync_service.dart';
import 'services/notification_service.dart';
import 'ui/auth_screen.dart';
import 'ui/home_shell.dart';

/// Enforces HTTPS for remote Supabase URLs while allowing local loopback dev servers.
bool isValidSupabaseUrl(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null || uri.host.isEmpty) return false;
  if (uri.scheme == 'https') return true;
  if (uri.scheme == 'http' && (uri.host == 'localhost' || uri.host == '127.0.0.1')) {
    return true;
  }
  return false;
}

const _supabaseUrl = String.fromEnvironment('SUPABASE_URL');
const _supabaseAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY');

const _secureStorage = FlutterSecureStorage(
  aOptions: AndroidOptions(encryptedSharedPreferences: true, resetOnError: true),
);

class SecureLocalStorage extends LocalStorage {
  static const _sessionKey = 'tempo_supabase_session_v4';

  @override
  Future<void> initialize() async {}

  @override
  Future<String?> accessToken() async {
    try {
      return await _secureStorage.read(key: _sessionKey);
    } catch (e) {
      debugPrint('SecureLocalStorage.accessToken error: $e');
      return null;
    }
  }

  @override
  Future<bool> hasAccessToken() async => (await accessToken()) != null;

  @override
  Future<void> persistSession(String persistSessionString) async {
    try {
      await _secureStorage.write(key: _sessionKey, value: persistSessionString);
    } catch (e) {
      debugPrint('SecureLocalStorage.persistSession error: $e');
    }
  }

  @override
  Future<void> removePersistedSession() async {
    try {
      await _secureStorage.delete(key: _sessionKey);
    } catch (e) {
      debugPrint('SecureLocalStorage.removePersistedSession error: $e');
      rethrow;
    }
  }
}

class SecureGotrueAsyncStorage extends GotrueAsyncStorage {
  @override
  Future<String?> getItem({required String key}) async {
    try {
      return await _secureStorage.read(key: key);
    } catch (e) {
      debugPrint('SecureGotrueAsyncStorage.getItem error: $e');
      return null;
    }
  }

  @override
  Future<void> removeItem({required String key}) async {
    try {
      await _secureStorage.delete(key: key);
    } catch (e) {
      debugPrint('SecureGotrueAsyncStorage.removeItem error: $e');
    }
  }

  @override
  Future<void> setItem({required String key, required String value}) async {
    try {
      await _secureStorage.write(key: key, value: value);
    } catch (e) {
      debugPrint('SecureGotrueAsyncStorage.setItem error: $e');
    }
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await NotificationService.instance.init();
  } catch (e) {
    debugPrint('NotificationService init error: $e');
  }

  bool supabaseReady = false;
  if (isValidSupabaseUrl(_supabaseUrl) && _supabaseAnonKey.isNotEmpty) {
    try {
      await Supabase.initialize(
        url: _supabaseUrl,
        publishableKey: _supabaseAnonKey,
        authOptions: FlutterAuthClientOptions(
          authFlowType: AuthFlowType.pkce,
          localStorage: SecureLocalStorage(),
          pkceAsyncStorage: SecureGotrueAsyncStorage(),
        ),
      );
      supabaseReady = true;
    } catch (e) {
      debugPrint('Supabase.initialize error: $e');
      supabaseReady = false;
    }
  }

  final syncService = AuthSyncService();
  try {
    await syncService.initLocal(supabaseReady: supabaseReady);
  } catch (e) {
    debugPrint('AuthSyncService initLocal error: $e');
  }
  runApp(TempoApp(service: syncService));
  unawaited(syncService.startOnline());
}

class TempoApp extends StatefulWidget {
  final AuthSyncService service;
  const TempoApp({super.key, required this.service});

  @override
  State<TempoApp> createState() => _TempoAppState();
}

class _TempoAppState extends State<TempoApp> {
  bool _offlineMode = false;

  @override
  void dispose() {
    widget.service.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Tempo Calendar',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.system,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF4F46E5), useMaterial3: true),
      darkTheme: ThemeData(colorSchemeSeed: const Color(0xFF4F46E5), brightness: Brightness.dark, useMaterial3: true),
      home: AnimatedBuilder(
        animation: widget.service,
        builder: (_, __) {
          if (widget.service.isSignedIn || _offlineMode || !widget.service.onlineEnabled) {
            return HomeShell(
              service: widget.service,
              onRequestSignIn: widget.service.onlineEnabled
                  ? () => setState(() => _offlineMode = false)
                  : null,
            );
          }
          return AuthScreen(
            service: widget.service,
            onSkipOffline: () => setState(() => _offlineMode = true),
          );
        },
      ),
    );
  }
}
