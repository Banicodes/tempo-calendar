import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'services/auth_sync_service.dart';
import 'services/notification_service.dart';
import 'ui/auth_screen.dart';
import 'ui/home_shell.dart';

const _supabaseUrl = String.fromEnvironment('SUPABASE_URL');
const _supabaseAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await NotificationService.instance.init();

  bool supabaseReady = false;
  if (_supabaseUrl.isNotEmpty && _supabaseAnonKey.isNotEmpty) {
    await Supabase.initialize(
      url: _supabaseUrl,
      anonKey: _supabaseAnonKey,
      authOptions: const FlutterAuthClientOptions(authFlowType: AuthFlowType.pkce),
    );
    supabaseReady = true;
  }

  final syncService = AuthSyncService();
  await syncService.init(supabaseReady: supabaseReady);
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
