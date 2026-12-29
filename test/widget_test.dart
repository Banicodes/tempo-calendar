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
    await tester.enterText(find.widgetWithText(TextField, 'Title'), 'Live Test Standup');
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
    await tester.enterText(find.widgetWithText(TextField, 'Title'), '\u200B\uFEFF\u3164');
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

  testWidgets('v4.2.0: Mobile 3-Day default, Desktop Right Inspector, Quick Search, Next Up pill, and Quick-Create modes', (tester) async {
    // 1. Mobile defaults to 3-Day view with 1D | 3D | 7D pills
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final mobileSvc = AuthSyncService();
    await mobileSvc.initLocal(supabaseReady: false);
    await tester.pumpWidget(TempoApp(service: mobileSvc));
    await tester.pumpAndSettle();

    expect(find.text('1D'), findsOneWidget);
    expect(find.text('3D'), findsOneWidget);
    expect(find.text('7D'), findsOneWidget);

    // 2. Desktop (1280x800): Next Up pill + Right Inspector + Quick Search + Quick-Create Task/Focus modes
    tester.view.physicalSize = const Size(1280, 800);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    final service = AuthSyncService();
    await service.initLocal(supabaseReady: false);
    final now = DateTime.now();
    final activeStart = DateTime(now.year, now.month, now.day, now.hour, 0);
    final activeEnd = activeStart.add(const Duration(hours: 2));
    await service.addEvent(
      title: 'Architecture Review',
      startLocal: activeStart,
      endLocal: activeEnd,
      category: 'work',
    );
    await service.addTask('Ship v4.2.0 release', mins: 45, priority: 'P1');

    await tester.pumpWidget(TempoApp(service: service));
    await tester.pumpAndSettle();

    // Desktop has 3-Day tab and Next Up live pill
    expect(find.text('3-Day'), findsOneWidget);
    expect(find.textContaining('Architecture Review ·'), findsOneWidget);

    // Open Quick Search via top-bar search button, search for event, tap to open Desktop Right Inspector
    await tester.tap(find.byTooltip('Search (Ctrl+K)'));
    await tester.pumpAndSettle();
    expect(find.text('QUICK ACTIONS'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Search events, tasks, or commands...'), 'Architecture');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Architecture Review').last);
    await tester.pumpAndSettle();

    // Right-side Inspector panel is open on desktop
    expect(find.text('Event Inspector'), findsOneWidget);
    await tester.tap(find.widgetWithText(ChoiceChip, '1.5h').last);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(service.events.first.endAt.difference(service.events.first.startAt).inMinutes, 90);

    // Close Inspector
    await tester.tap(find.byTooltip('Close inspector'));
    await tester.pumpAndSettle();
    expect(find.text('Event Inspector'), findsNothing);

    // Quick-create modal: switch to Task mode and add a task with 1.5h duration chip
    await tester.tap(find.text('New'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Task'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Task title'), 'Record demo clip');
    await tester.tap(find.widgetWithText(ChoiceChip, '1.5h').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(service.tasks.any((t) => t.title == 'Record demo clip' && t.durationMins == 90), isTrue);
  });

  testWidgets('v4.3.0: Natural-Language Quick Add, Split Block in Inspector, Daily Review Rollover & ICS Export', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final service = AuthSyncService();
    await service.initLocal(supabaseReady: false);
    await service.addTask('Finish compiler lab', mins: 45, priority: 'P1');

    await tester.pumpWidget(TempoApp(service: service));
    await tester.pumpAndSettle();

    // 1. Natural-language Quick Add inside New Event dialog
    await tester.tap(find.text('New'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Quick Add (natural language)'),
      'Architecture Sprint today 2pm 90m #focus #8B5CF6',
    );
    await tester.tap(find.byTooltip('Parse Quick Add'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();

    final created = service.events.firstWhere((e) => e.title == 'Architecture Sprint');
    expect(created.colorHex, '#8B5CF6');
    expect(created.endAt.difference(created.startAt).inMinutes, 90);

    // 2. Tap event on desktop to open Inspector and click Split into 2 Sessions
    await tester.tap(find.text('Architecture Sprint').first);
    await tester.pumpAndSettle();
    expect(find.text('Event Inspector'), findsOneWidget);
    expect(find.text('Split (10m break)'), findsOneWidget);
    await tester.tap(find.text('Split (10m break)'));
    await tester.pumpAndSettle();
    expect(service.events.any((e) => e.title == 'Architecture Sprint (Part 1)'), isTrue);
    expect(service.events.any((e) => e.title == 'Architecture Sprint (Part 2)'), isTrue);

    // 3. Open Daily Review & Shutdown from top bar and roll unfinished task to tomorrow
    await tester.tap(find.byTooltip('Daily Review & Shutdown'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Daily Review'), findsOneWidget);
    expect(find.text('Finish compiler lab'), findsWidgets);
    await tester.tap(find.text('Roll to Tomorrow'));
    await tester.pumpAndSettle();
    expect(service.events.any((e) => e.title == 'Finish compiler lab'), isTrue);
  });

  testWidgets('v4.3.0: Alarm reminder mode, All-Day banner, Mobile Draggable Task Tray & ClickUp task filter', (tester) async {
    // 1. Mobile viewport: verify Draggable Task Tray appears above calendar when open tasks exist
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final service = AuthSyncService();
    await service.initLocal(supabaseReady: false);
    await service.addTask('Drag Me Task', mins: 45, priority: 'P1');
    final today = DateTime.now();
    await service.addEvent(
      title: 'Release Launch Day',
      startLocal: DateTime(today.year, today.month, today.day, 9, 0),
      endLocal: DateTime(today.year, today.month, today.day, 10, 0),
      isAllDay: true,
      reminderMins: 30,
      reminderMode: 'alarm',
    );

    await tester.pumpWidget(TempoApp(service: service));
    await tester.pumpAndSettle();

    expect(find.text('Drag task:'), findsOneWidget);
    expect(find.textContaining('Drag Me Task'), findsOneWidget);
    expect(find.text('ALL DAY'), findsOneWidget);
    expect(find.text('Release Launch Day'), findsOneWidget);

    // 2. Open New Event dialog and verify 30m default reminder + Alarm toggle + 15m..2h chips
    await tester.tap(find.text('New'));
    await tester.pumpAndSettle();
    expect(find.text('30 min before'), findsOneWidget);
    expect(find.text('Notification'), findsOneWidget);
    expect(find.text('Alarm'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Title'), 'Wakeup Alarm Event');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final dialogScrollable = find.descendant(of: find.byType(AlertDialog), matching: find.byType(Scrollable)).first;
    final st = tester.state<ScrollableState>(dialogScrollable);
    st.position.jumpTo(st.position.maxScrollExtent);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Alarm'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();

    final alarmEv = service.events.firstWhere((e) => e.title == 'Wakeup Alarm Event');
    expect(alarmEv.reminderMins, 30);
    expect(alarmEv.reminderMode, 'alarm');

    // 3. Open Settings and verify Copy AI Assistant Guide tile is available
    await tester.tap(find.byIcon(Icons.cloud_off_outlined));
    await tester.pumpAndSettle();
    expect(find.text('Copy AI Assistant Guide'), findsOneWidget);
    expect(find.text('Copy Read-All CLI Command'), findsOneWidget);
    await tester.drag(find.text('Copy Read-All CLI Command'), const Offset(0, -340));
    await tester.pumpAndSettle();
    expect(find.text('Copy Schedule & Tasks for AI'), findsOneWidget);
    expect(find.text('Analyze Schedule & Free Slots'), findsOneWidget);

    // 4. Open Schedule Analyzer from Settings and verify KPIs & Quick-Schedule task list
    await tester.tap(find.text('Analyze Schedule & Free Slots'));
    await tester.pumpAndSettle();
    expect(find.text('Schedule Analyzer (7 Days)'), findsOneWidget);
    expect(find.text('Copy for AI'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    // 5. Toggle Free Slots overlay on calendar grid and verify Free pill renders
    await tester.tap(find.byTooltip('Show Free Slots'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Free ·'), findsWidgets);
  });

  testWidgets('v4.3.2: Back-to-back 15-min and 50-min events render with clean gap and zero visual overlap', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final service = AuthSyncService();
    await service.initLocal(supabaseReady: false);
    final today = DateTime.now();
    await service.addEvent(
      title: 'Walk to Campus',
      startLocal: DateTime(today.year, today.month, today.day, 7, 45),
      endLocal: DateTime(today.year, today.month, today.day, 8, 0),
      category: 'health',
    );
    await service.addEvent(
      title: 'SBL1100: Intro to Biology',
      startLocal: DateTime(today.year, today.month, today.day, 8, 0),
      endLocal: DateTime(today.year, today.month, today.day, 8, 50),
      category: 'study',
    );

    await tester.pumpWidget(TempoApp(service: service));
    await tester.pumpAndSettle();

    final walkText = find.text('Walk to Campus').first;
    final classText = find.text('SBL1100: Intro to Biology').first;
    final walkCard = find.ancestor(of: walkText, matching: find.byType(ClipRRect)).first;
    final classCard = find.ancestor(of: classText, matching: find.byType(ClipRRect)).first;

    final walkRect = tester.getRect(walkCard);
    final classRect = tester.getRect(classCard);

    // 15-min block must end strictly above the 08:00 block (2px visual gap, zero overlap)
    expect(walkRect.bottom, lessThanOrEqualTo(classRect.top));
    expect(classRect.top - walkRect.bottom, greaterThanOrEqualTo(1.5));
  });

  testWidgets('v4.3.3: Custom reminder time and custom event duration work in New Event dialog', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final service = AuthSyncService();
    await service.initLocal(supabaseReady: false);

    await tester.pumpWidget(TempoApp(service: service));
    await tester.pumpAndSettle();

    await tester.tap(find.text('New'));
    await tester.pumpAndSettle();

    await tester.enterText(find.widgetWithText(TextField, 'Title'), 'Custom Timing Check');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();

    // Pick custom event duration (50 min)
    await tester.tap(find.widgetWithText(ActionChip, 'Custom').first);
    await tester.pumpAndSettle();
    expect(find.text('Custom Duration'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Minutes'), '50');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ActionChip, '50m'), findsOneWidget);

    // Scroll to Reminder dropdown and pick Custom time... (42 min before)
    final dialogScrollable = find.descendant(of: find.byType(AlertDialog), matching: find.byType(Scrollable)).first;
    final st = tester.state<ScrollableState>(dialogScrollable);
    st.position.jumpTo(st.position.maxScrollExtent);
    await tester.pumpAndSettle();

    await tester.tap(find.text('30 min before'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Custom time...').last);
    await tester.pumpAndSettle();
    expect(find.text('Custom Reminder Time'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Minutes before event'), '42');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();

    final created = service.events.firstWhere((e) => e.title == 'Custom Timing Check');
    expect(created.endAt.difference(created.startAt).inMinutes, 50);
    expect(created.reminderMins, 42);
  });
}
