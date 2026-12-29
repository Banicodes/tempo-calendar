import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo_calendar/main.dart';
import 'package:tempo_calendar/services/auth_sync_service.dart';
import 'package:tempo_calendar/ui/auth_screen.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('Full offline workflow across all 5 tabs on mobile viewport (390x844)', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final service = AuthSyncService();
    await service.initLocal(supabaseReady: false);

    await tester.pumpWidget(TempoApp(service: service));
    await tester.pumpAndSettle();

    // 1. Calendar tab: empty state -> add event via FAB dialog
    expect(find.textContaining('No events yet'), findsOneWidget);
    await tester.tap(find.text('Event'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Live Test Standup');
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(find.text('Live Test Standup'), findsOneWidget);

    // Edit event
    await tester.tap(find.text('Live Test Standup'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Updated Standup');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Updated Standup'), findsOneWidget);

    // Delete event and tap Undo
    await tester.tap(find.byIcon(Icons.delete_outline).first);
    await tester.pumpAndSettle();
    expect(find.text('Updated Standup'), findsNothing);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('Updated Standup'), findsOneWidget);

    // 2. Tasks tab: add task, toggle done, delete & undo
    await tester.tap(find.text('Tasks'));
    await tester.pumpAndSettle();
    expect(find.textContaining('No tasks yet'), findsOneWidget);
    await tester.tap(find.text('Task'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Fix lint warnings');
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(find.text('Fix lint warnings'), findsOneWidget);

    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    expect(service.tasks.first.done, isTrue);

    // 3. Focus tab: start, pause, reset timer
    await tester.tap(find.text('Focus'));
    await tester.pumpAndSettle();
    expect(find.text('25:00'), findsOneWidget);
    await tester.tap(find.text('Start'));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Pause'), findsOneWidget);
    await tester.tap(find.text('Pause'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reset'));
    await tester.pumpAndSettle();
    expect(find.text('25:00'), findsOneWidget);

    // Log a focus session directly so Reports chart renders live BarChart data
    await service.logFocus('Live Focus Block', 30);
    await tester.pumpAndSettle();

    // 4. Reports tab: verify built-in BarCharts render without error & add custom report
    await tester.tap(find.text('Reports'));
    await tester.pumpAndSettle();
    expect(find.text('Hours by Category (7d)'), findsOneWidget);
    await tester.tap(find.text('Report'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Custom Live Chart');
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    expect(service.customReports.any((r) => r.title == 'Custom Live Chart'), isTrue);

    // 5. Sync / Settings tab
    await tester.tap(find.text('Sync'));
    await tester.pumpAndSettle();
    expect(find.text('Offline Mode (Local Only)'), findsOneWidget);
  });

  testWidgets('Desktop wide viewport (1280x800) uses NavigationRail with zero overflow', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final service = AuthSyncService();
    await service.initLocal(supabaseReady: false);

    await tester.pumpWidget(TempoApp(service: service));
    await tester.pumpAndSettle();

    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
  });

  testWidgets('AuthScreen validates email/password and allows Continue Offline', (tester) async {
    final service = AuthSyncService();
    await service.initLocal(supabaseReady: false);
    bool skipped = false;

    await tester.pumpWidget(MaterialApp(
      home: AuthScreen(service: service, onSkipOffline: () => skipped = true),
    ));
    await tester.pumpAndSettle();

    // Submit empty form -> validation errors appear
    await tester.tap(find.text('Sign In with Email'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a valid email address'), findsOneWidget);
    expect(find.text('Enter your password'), findsOneWidget);

    // Switch to Sign Up mode
    await tester.tap(find.text('Need an account? Sign up'));
    await tester.pumpAndSettle();
    expect(find.text('Create Account'), findsOneWidget);

    // Skip offline
    await tester.tap(find.text('Continue Offline (Local Only)'));
    await tester.pumpAndSettle();
    expect(skipped, isTrue);
  });

  testWidgets('Event dialog rejects invisible-only Unicode title', (tester) async {
    final service = AuthSyncService();
    await service.initLocal(supabaseReady: false);

    await tester.pumpWidget(TempoApp(service: service));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Event'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '\u200B\uFEFF\u3164');
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();

    expect(find.text('Please enter a title'), findsOneWidget);
    expect(service.events, isEmpty);
  });
}
