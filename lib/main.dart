import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'services/auth_sync_service.dart';
import 'services/notification_service.dart';
import 'ui/auth_screen.dart';
import 'ui/home_shell.dart';

const _supabaseUrl = String.fromEnvironment('SUPABASE_URL');
const _supabaseAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY');

class SecureLocalStorage extends LocalStorage {
  final _storage = const FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );
  static const _sessionKey = 'tempo_supabase_session_v4';

  @override
  Future<void> initialize() async {}

  @override
  Future<String?> accessToken() async {
    try {
      return await _storage.read(key: _sessionKey);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<bool> hasAccessToken() async => (await accessToken()) != null;

  @override
  Future<void> persistSession(String persistSessionString) async {
    await _storage.write(key: _sessionKey, value: persistSessionString);
  }

  @override
  Future<void> removePersistedSession() async {
    await _storage.delete(key: _sessionKey);
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await NotificationService.instance.init();
  } catch (_) {}

  bool supabaseReady = false;
  if (_supabaseUrl.isNotEmpty && _supabaseAnonKey.isNotEmpty) {
    try {
      await Supabase.initialize(
        url: _supabaseUrl,
        anonKey: _supabaseAnonKey,
        authOptions: FlutterAuthClientOptions(
          authFlowType: AuthFlowType.pkce,
          localStorage: SecureLocalStorage(),
        ),
      );
      supabaseReady = true;
    } catch (_) {
      supabaseReady = false;
    }
  }

  final syncService = AuthSyncService();
  try {
    await syncService.init(supabaseReady: supabaseReady);
  } catch (_) {}
  runApp(TempoApp(service: syncService));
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
            return HomeShell(service: widget.service);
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
