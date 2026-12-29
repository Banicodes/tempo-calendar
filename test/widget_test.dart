import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo_calendar/main.dart';
import 'package:tempo_calendar/services/auth_sync_service.dart';
import 'package:tempo_calendar/ui/auth_screen.dart';
import 'package:tempo_calendar/ui/tempo_theme.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TempoColorStore.instance.resetInMemoryForTest();
  });

  testWidgets('Full offline workflow on mobile viewport (390x844)', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final service = AuthSyncService();
    await service.initLocal(supabaseReady: false);

    await tester.pumpWidget(TempoApp(service: service));
    await tester.pumpAndSettle();

    // 1. Add event via "+ New" button in top bar
    await tester.tap(find.text('New'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Live Test Standup');
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(service.events.any((e) => e.title == 'Live Test Standup'), isTrue);

    // Switch mobile bottom bar to Agenda, verify event card, edit it, delete & Undo
    await tester.tap(find.text('Agenda').last);
    await tester.pumpAndSettle();
    expect(find.text('Live Test Standup'), findsOneWidget);

    await tester.tap(find.text('Live Test Standup'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Updated Standup');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Updated Standup'), findsOneWidget);

    // Open edit dialog and delete -> tap Undo
    await tester.tap(find.text('Updated Standup'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Updated Standup'), findsNothing);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('Updated Standup'), findsOneWidget);

    // 2. Open left Drawer (Mini Month + Inline Tasks & Habits + Week Balance)
    await tester.tap(find.byTooltip('Toggle sidebar'));
    await tester.pumpAndSettle();
    final taskInput = find.widgetWithText(TextField, 'Add task or habit...');
    expect(taskInput, findsOneWidget);
    await tester.enterText(taskInput, 'Fix lint warnings');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(service.tasks.any((t) => t.title == 'Fix lint warnings'), isTrue);

    // Close drawer
    Navigator.of(tester.element(taskInput)).pop();
    await tester.pumpAndSettle();

    // 3. Focus Studio tab: start, pause, reset timer
    await tester.tap(find.text('Focus').last);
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

    // 4. Reports tab: verify built-in BarChart renders & add custom report
    await tester.tap(find.text('Reports').last);
    await tester.pumpAndSettle();
    expect(find.text('Hours by Category (7d)'), findsOneWidget);
    await tester.tap(find.text('New'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Custom Live Chart');
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    expect(service.customReports.any((r) => r.title == 'Custom Live Chart'), isTrue);

    // 5. Cloud Sync & AI modal from top bar
    await tester.tap(find.byIcon(Icons.cloud_off_outlined));
    await tester.pumpAndSettle();
    expect(find.text('Offline Mode (Local Only)'), findsOneWidget);
    expect(find.textContaining('Notification'), findsWidgets);
    Navigator.of(tester.element(find.text('Offline Mode (Local Only)'))).pop();
    await tester.pumpAndSettle();
  });

  testWidgets('Desktop wide viewport (1280x800) shows HTML-style sidebar, segmented switcher, and zero overflow', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final service = AuthSyncService();
    await service.initLocal(supabaseReady: false);

    await tester.pumpWidget(TempoApp(service: service));
    await tester.pumpAndSettle();

    // Desktop segmented view switcher + inline sidebar tasks visible without drawer
    expect(find.text('Week'), findsOneWidget);
    expect(find.text('Day'), findsOneWidget);
    expect(find.text('Month'), findsOneWidget);
    expect(find.text('Agenda'), findsOneWidget);
    expect(find.text('Focus'), findsWidgets);
    expect(find.text('Reports'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Add task or habit...'), findsOneWidget);

    // Switch through Day, Month, Agenda, Focus, Reports with zero overflow
    for (final label in ['Day', 'Month', 'Agenda', 'Focus', 'Reports', 'Week']) {
      await tester.tap(find.text(label).first);
      await tester.pumpAndSettle();
    }

    // Collapse & re-expand left sidebar
    await tester.tap(find.byTooltip('Toggle sidebar'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Add task or habit...'), findsNothing);
    await tester.tap(find.byTooltip('Toggle sidebar'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Add task or habit...'), findsOneWidget);
  });

  testWidgets('AuthScreen validates email/password and allows Continue Offline', (tester) async {
    final service = AuthSyncService();
    await service.initLocal(supabaseReady: false);
    bool skipped = false;

    await tester.pumpWidget(MaterialApp(
      home: AuthScreen(service: service, onSkipOffline: () => skipped = true),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Sign In with Email'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a valid email address'), findsOneWidget);
    expect(find.text('Enter your password'), findsOneWidget);

    await tester.tap(find.text('Need an account? Sign up'));
    await tester.pumpAndSettle();
    expect(find.text('Create Account'), findsOneWidget);

    await tester.tap(find.text('Continue Offline (Local Only)'));
    await tester.pumpAndSettle();
    expect(skipped, isTrue);
  });

  testWidgets('Event dialog rejects invisible-only Unicode title', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final service = AuthSyncService();
    await service.initLocal(supabaseReady: false);

    await tester.pumpWidget(TempoApp(service: service));
    await tester.pumpAndSettle();

    await tester.tap(find.text('New'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '\u200B\uFEFF\u3164');
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();

    expect(find.text('Please enter a title'), findsOneWidget);
    expect(service.events, isEmpty);
  });

  testWidgets('Custom Category & Color manager adds custom hex category and renders it in Key strip', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final service = AuthSyncService();
    await service.initLocal(supabaseReady: false);

    await tester.pumpWidget(TempoApp(service: service));
    await tester.pumpAndSettle();

    // Fresh install starts completely empty (0 events, 0 tasks)
    expect(service.events, isEmpty);
    expect(service.tasks, isEmpty);

    // Open Categories & Colors manager from the Key strip
    await tester.tap(find.text('Colors'));
    await tester.pumpAndSettle();
    expect(find.text('Categories & Colors'), findsOneWidget);

    // Open custom color picker & enter #FF3366
    await tester.tap(find.textContaining('Custom #'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Hex Color (#RRGGBB)'), '#FF3366');
    await tester.tap(find.text('Apply Color'));
    await tester.pumpAndSettle();

    // Name the new category and add it
    await tester.enterText(find.widgetWithText(TextField, 'New category name'), 'Deep Research');
    await tester.tap(find.text('Add Category'));
    await tester.pumpAndSettle();

    // Close manager and verify new category pill appears in the Color Key strip
    await tester.tap(find.widgetWithText(FilledButton, 'Done'));
    await tester.pumpAndSettle();
    expect(find.text('Deep Research'), findsOneWidget);
    expect(TempoColorStore.instance.colorForCategory('deep_research'), const Color(0xFFFF3366));
  });
}
