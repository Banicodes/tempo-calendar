import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import '../main.dart' show tempoAiEndpointUrl;
import '../models/models.dart';
import '../services/auth_sync_service.dart';
import '../services/notification_service.dart';
import '../services/report_engine.dart';
import '../services/quick_add_parser.dart';
import '../services/ics_codec.dart';
import '../services/schedule_analyzer.dart';
import 'tempo_inspector_and_search.dart';
import 'tempo_theme.dart';

enum TempoView { day, threeDay, week, month, agenda, focus, reports }

class HomeShell extends StatefulWidget {
  final AuthSyncService service;
  final VoidCallback? onRequestSignIn;
  final bool isDarkMode;
  final VoidCallback? onToggleTheme;

  const HomeShell({
    super.key,
    required this.service,
    this.onRequestSignIn,
    this.isDarkMode = false,
    this.onToggleTheme,
  });

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  static const _defaultPomoSecs = 25 * 60;
  static const _pomoEndKey = 'tempo_pomo_v4_end_ms';
  static const _pomoSecsKey = 'tempo_pomo_v4_secs_left';
  static const _pomoTitleKey = 'tempo_pomo_v4_title';
  static const _pomoTotalKey = 'tempo_pomo_v4_total_secs';
  static const _hourHeight = 72.0;

  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final ScrollController _gridScroll = ScrollController(initialScrollOffset: 7.5 * _hourHeight);

  TempoView _view = TempoView.week;
  bool _initializedView = false;
  DateTime _selectedDate = CalendarGridHelper.startOfDay(DateTime.now());
  DateTime _miniMonth = DateTime(DateTime.now().year, DateTime.now().month, 1);
  bool _sidebarOpen = true;
  bool _showCompletedTasks = true;
  final Set<String> _hiddenCategories = {};
  String? _inspectedEventId;
  Timer? _clockTimer;
  int _clockTicks = 0;
  DateTime? _dragHoverDay;
  int? _dragHoverMinutes;
  String? _resizingEventId;
  DateTime? _resizingDay;
  double? _resizingEndMinutes;
  bool _searchOpen = false;
  int _defaultDurationMins = 30;
  bool _showFreeSlots = false;
  String _taskFilter = 'all'; // 'all' | 'open' | 'p1' | 'done'
  DateTime? _paintDay;
  double? _paintAnchorMins;
  double? _paintCurrentMins;

  DateTime _smartDefaultStart() {
    final now = DateTime.now();
    if (CalendarGridHelper.isSameDay(_selectedDate, now)) {
      return CalendarGridHelper.nextQuarterHour(now);
    }
    return DateTime(_selectedDate.year, _selectedDate.month, _selectedDate.day, 9, 0);
  }

  // Inline sidebar quick-add task controls (matching tempo-calendar.html)
  final _quickTaskCtrl = TextEditingController();
  String _quickTaskRecurrence = 'none';
  int _quickTaskDuration = 45;
  String _quickTaskPriority = 'P2';

  // Pomodoro state
  Timer? _pomoTimer;
  int _pomoTotalSecs = _defaultPomoSecs;
  int _secondsLeft = _defaultPomoSecs;
  DateTime? _pomoEndTime;
  bool _running = false;
  bool _generatingToken = false;
  bool _revokingTokens = false;
  final _focusTitle = TextEditingController(text: 'Deep Work');

  void _onColorsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    TempoColorStore.instance.addListener(_onColorsChanged);
    unawaited(TempoColorStore.instance.load());
    unawaited(_restorePomodoroState());
    _clockTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted) return;
      _clockTicks++;
      setState(() {});
      // Silent 60s fallback sync so cloud edits arrive even if a WebSocket silently drops
      if (_clockTicks % 2 == 0 && widget.service.isSignedIn && !widget.service.syncing) {
        unawaited(widget.service.refreshNow());
      }
    });
  }

  @override
  void dispose() {
    TempoColorStore.instance.removeListener(_onColorsChanged);
    WidgetsBinding.instance.removeObserver(this);
    _clockTimer?.cancel();
    _pomoTimer?.cancel();
    _gridScroll.dispose();
    _quickTaskCtrl.dispose();
    _focusTitle.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (_running && _pomoEndTime != null) {
        _syncPomoClock();
      }
      if (widget.service.isSignedIn && !widget.service.syncing) {
        unawaited(widget.service.refreshNow());
      } else {
        unawaited(widget.service.resetRecurringTasksIfNeeded());
        unawaited(NotificationService.instance.syncEventReminders(widget.service.events));
      }
    }
  }

  // ---------- Pomodoro Logic ----------

  Future<void> _restorePomodoroState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedTitle = prefs.getString(_pomoTitleKey);
      if (savedTitle != null &&
          savedTitle.trim().isNotEmpty &&
          (_focusTitle.text.trim().isEmpty || _focusTitle.text == 'Deep Work') &&
          mounted) {
        _focusTitle.text = savedTitle;
      }
      final endMs = prefs.getInt(_pomoEndKey);
      final savedSecs = prefs.getInt(_pomoSecsKey);
      final savedTotal = prefs.getInt(_pomoTotalKey);
      if (savedTotal != null && savedTotal >= 60 && savedTotal <= 240 * 60) {
        _pomoTotalSecs = savedTotal;
      }

      if (endMs != null) {
        final endAt = DateTime.fromMillisecondsSinceEpoch(endMs);
        final remMs = endAt.difference(DateTime.now()).inMilliseconds;
        if (remMs <= 0) {
          await _clearPomodoroPersistence();
          await NotificationService.instance.cancelPomodoroEnd();
          if (!mounted) return;
          setState(() {
            _running = false;
            _pomoEndTime = null;
            _secondsLeft = _pomoTotalSecs;
          });
          await _completePomodoroSession();
        } else {
          if (!mounted) return;
          setState(() {
            _pomoEndTime = endAt;
            _running = true;
            _secondsLeft = ((remMs + 999) ~/ 1000).clamp(1, 240 * 60);
            if (_secondsLeft > _pomoTotalSecs) _pomoTotalSecs = _secondsLeft;
          });
          _startTicker();
        }
      } else if (savedSecs != null && savedSecs > 0 && savedSecs < _pomoTotalSecs) {
        if (!mounted) return;
        setState(() {
          _running = false;
          _pomoEndTime = null;
          _secondsLeft = savedSecs.clamp(1, _pomoTotalSecs);
        });
      }
    } catch (_) {}
  }

  Future<void> _persistPomodoroState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_pomoTitleKey, _focusTitle.text.trim());
      await prefs.setInt(_pomoTotalKey, _pomoTotalSecs);
      if (_running && _pomoEndTime != null) {
        await prefs.setInt(_pomoEndKey, _pomoEndTime!.millisecondsSinceEpoch);
        await prefs.remove(_pomoSecsKey);
      } else {
        await prefs.remove(_pomoEndKey);
        await prefs.setInt(_pomoSecsKey, _secondsLeft);
      }
    } catch (_) {}
  }

  Future<void> _clearPomodoroPersistence() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_pomoEndKey);
      await prefs.remove(_pomoSecsKey);
      await prefs.remove(_pomoTotalKey);
    } catch (_) {}
  }

  void _startTicker() {
    _pomoTimer?.cancel();
    _pomoTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      _syncPomoClock();
    });
  }

  int _remainingPomoSecs() {
    if (_pomoEndTime == null) return _secondsLeft;
    final ms = _pomoEndTime!.difference(DateTime.now()).inMilliseconds;
    return ms <= 0 ? 0 : (ms + 999) ~/ 1000;
  }

  Future<void> _completePomodoroSession() async {
    final title = _focusTitle.text.trim().isEmpty ? 'Deep Work' : _focusTitle.text.trim();
    final mins = (_pomoTotalSecs / 60).round().clamp(1, 1440);
    try {
      await widget.service.logFocus(title, mins);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Logged ${mins}m focus session: "$title"')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not log focus session: $e')),
      );
    }
  }

  void _syncPomoClock() {
    if (!_running || _pomoEndTime == null || !mounted) return;
    final rem = _remainingPomoSecs();
    if (rem <= 0) {
      _pomoTimer?.cancel();
      _pomoEndTime = null;
      setState(() {
        _running = false;
        _secondsLeft = _pomoTotalSecs;
      });
      unawaited(_clearPomodoroPersistence());
      unawaited(NotificationService.instance.cancelPomodoroEnd());
      unawaited(_completePomodoroSession());
    } else {
      setState(() => _secondsLeft = rem.clamp(1, _pomoTotalSecs));
    }
  }

  void _toggleTimer() {
    if (_running) {
      final rem = _remainingPomoSecs();
      if (rem <= 0) {
        _syncPomoClock();
        return;
      }
      _pomoTimer?.cancel();
      _secondsLeft = rem.clamp(1, _pomoTotalSecs);
      _pomoEndTime = null;
      setState(() => _running = false);
      unawaited(_persistPomodoroState());
      unawaited(NotificationService.instance.cancelPomodoroEnd());
      return;
    }
    _pomoEndTime = DateTime.now().add(Duration(seconds: _secondsLeft));
    setState(() => _running = true);
    _startTicker();
    unawaited(_persistPomodoroState());
    final title = _focusTitle.text.trim().isEmpty ? 'Deep Work' : _focusTitle.text.trim();
    unawaited(NotificationService.instance.schedulePomodoroEnd(_pomoEndTime!, title));
  }

  void _resetTimer() {
    _pomoTimer?.cancel();
    _pomoEndTime = null;
    setState(() {
      _running = false;
      _secondsLeft = _pomoTotalSecs;
    });
    unawaited(_clearPomodoroPersistence());
    unawaited(NotificationService.instance.cancelPomodoroEnd());
  }

  void _setFocusPreset(int mins) {
    _pomoTimer?.cancel();
    _pomoEndTime = null;
    setState(() {
      _running = false;
      _pomoTotalSecs = mins * 60;
      _secondsLeft = mins * 60;
    });
    unawaited(_clearPomodoroPersistence());
    unawaited(NotificationService.instance.cancelPomodoroEnd());
  }

  void _startFocusForTask(TempoTask task) {
    _pomoTimer?.cancel();
    final mins = task.durationMins.clamp(5, 180);
    _focusTitle.text = task.title;
    setState(() {
      _pomoTotalSecs = mins * 60;
      _secondsLeft = mins * 60;
      _pomoEndTime = DateTime.now().add(Duration(seconds: _secondsLeft));
      _running = true;
      _view = TempoView.focus;
    });
    _startTicker();
    unawaited(_persistPomodoroState());
    unawaited(NotificationService.instance.schedulePomodoroEnd(_pomoEndTime!, task.title));
  }

  void _startFocusForEvent(TempoEvent ev) {
    _pomoTimer?.cancel();
    final mins = ev.endAt.difference(ev.startAt).inMinutes.clamp(5, 180);
    _focusTitle.text = ev.title;
    setState(() {
      _pomoTotalSecs = mins * 60;
      _secondsLeft = mins * 60;
      _pomoEndTime = DateTime.now().add(Duration(seconds: _secondsLeft));
      _running = true;
      _view = TempoView.focus;
    });
    _startTicker();
    unawaited(_persistPomodoroState());
    unawaited(NotificationService.instance.schedulePomodoroEnd(_pomoEndTime!, ev.title));
  }

  String _formatTimer(int secs) {
    final m = (secs ~/ 60).toString().padLeft(2, '0');
    final s = (secs % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  // ---------- Date Navigation ----------

  void _goToday() {
    final now = CalendarGridHelper.startOfDay(DateTime.now());
    setState(() {
      _selectedDate = now;
      _miniMonth = DateTime(now.year, now.month, 1);
    });
  }

  void _stepDate(int dir) {
    setState(() {
      if (_view == TempoView.month) {
        _selectedDate = DateTime(_selectedDate.year, _selectedDate.month + dir, 1);
      } else if (_view == TempoView.week) {
        _selectedDate = DateTime(_selectedDate.year, _selectedDate.month, _selectedDate.day + (7 * dir));
      } else if (_view == TempoView.threeDay) {
        _selectedDate = DateTime(_selectedDate.year, _selectedDate.month, _selectedDate.day + (3 * dir));
      } else {
        _selectedDate = DateTime(_selectedDate.year, _selectedDate.month, _selectedDate.day + dir);
      }
      _miniMonth = DateTime(_selectedDate.year, _selectedDate.month, 1);
    });
  }

  String _headerDateLabel() {
    if (_view == TempoView.month) {
      return DateFormat('MMMM yyyy').format(_selectedDate);
    }
    if (_view == TempoView.week) {
      final mon = CalendarGridHelper.startOfWeekMonday(_selectedDate);
      final sun = DateTime(mon.year, mon.month, mon.day + 6);
      if (mon.month == sun.month) {
        return '${DateFormat('MMM d').format(mon)} – ${DateFormat('d, yyyy').format(sun)}';
      }
      return '${DateFormat('MMM d').format(mon)} – ${DateFormat('MMM d, yyyy').format(sun)}';
    }
    if (_view == TempoView.threeDay) {
      final start = CalendarGridHelper.startOfDay(_selectedDate);
      final end = DateTime(start.year, start.month, start.day + 2);
      if (start.month == end.month) {
        return '${DateFormat('MMM d').format(start)} – ${DateFormat('d, yyyy').format(end)}';
      }
      return '${DateFormat('MMM d').format(start)} – ${DateFormat('MMM d, yyyy').format(end)}';
    }
    return DateFormat('EEE, MMM d, yyyy').format(_selectedDate);
  }

  double _loggedHoursForDay(DateTime day) {
    final key = formatYmd(day);
    int mins = 0;
    for (final l in widget.service.focusLogs) {
      if (formatYmd(l.loggedDate) == key) mins += l.minutes;
    }
    return mins / 60.0;
  }

  double _loggedTodayHours() {
    final todayKey = DateFormat('yyyy-MM-dd').format(DateTime.now());
    int mins = 0;
    for (final l in widget.service.focusLogs) {
      if (formatYmd(l.loggedDate) == todayKey) mins += l.minutes;
    }
    return mins / 60.0;
  }

  List<String> _allCategories() {
    final list = <String>[];
    final seen = <String>{};
    for (final cat in TempoColorStore.instance.categories) {
      if (seen.add(cat.id)) list.add(cat.id);
    }
    for (final e in widget.service.events) {
      final c = e.category.trim().toLowerCase();
      if (c.isNotEmpty && seen.add(c)) list.add(c);
    }
    return list;
  }

  // ---------- Main Build ----------

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 900;
    if (!_initializedView) {
      _initializedView = true;
      _view = wide ? TempoView.week : TempoView.threeDay;
    }

    final surface = isDark ? TempoColors.darkSidebar : Colors.white;
    final bg = isDark ? TempoColors.darkCanvas : TempoColors.slate50;
    final border = isDark ? TempoColors.slate800 : TempoColors.slate200;

    void runIfNotTyping(VoidCallback action) {
      final focused = FocusManager.instance.primaryFocus?.context?.widget;
      if (focused is EditableText || _searchOpen) return;
      action();
    }

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): _openQuickSearch,
        const SingleActivator(LogicalKeyboardKey.keyK, meta: true): _openQuickSearch,
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_inspectedEventId != null) setState(() => _inspectedEventId = null);
        },
        const SingleActivator(LogicalKeyboardKey.keyT): () => runIfNotTyping(_goToday),
        const SingleActivator(LogicalKeyboardKey.keyD): () => runIfNotTyping(() => setState(() => _view = TempoView.day)),
        const SingleActivator(LogicalKeyboardKey.digit3): () => runIfNotTyping(() => setState(() => _view = TempoView.threeDay)),
        const SingleActivator(LogicalKeyboardKey.keyW): () => runIfNotTyping(() => setState(() => _view = TempoView.week)),
        const SingleActivator(LogicalKeyboardKey.keyM): () => runIfNotTyping(() => setState(() => _view = TempoView.month)),
        const SingleActivator(LogicalKeyboardKey.keyA): () => runIfNotTyping(() => setState(() => _view = TempoView.agenda)),
        const SingleActivator(LogicalKeyboardKey.keyF): () => runIfNotTyping(() => setState(() => _view = TempoView.focus)),
        const SingleActivator(LogicalKeyboardKey.keyR): () => runIfNotTyping(() => setState(() => _view = TempoView.reports)),
        const SingleActivator(LogicalKeyboardKey.keyC): () => runIfNotTyping(
              () {
                final st = _smartDefaultStart();
                _openEventDialog(initialStart: st, initialEnd: st.add(Duration(minutes: _defaultDurationMins)));
              },
            ),
        const SingleActivator(LogicalKeyboardKey.slash): () => runIfNotTyping(_openQuickSearch),
      },
      child: Focus(
        autofocus: true,
        child: AnimatedBuilder(
          animation: widget.service,
          builder: (_, __) {
            TempoEvent? inspectedEvent;
            if (_inspectedEventId != null) {
              for (final ev in widget.service.events) {
                if (ev.id == _inspectedEventId) {
                  inspectedEvent = ev;
                  break;
                }
              }
            }

            return Scaffold(
              key: _scaffoldKey,
              backgroundColor: bg,
              drawer: wide
                  ? null
                  : Drawer(
                      width: 300,
                      backgroundColor: surface,
                      child: SafeArea(child: _buildSidebar(isDark, inDrawer: true)),
                    ),
              body: SafeArea(
                child: Column(
                  children: [
                    _buildTopHeader(isDark, wide, surface, border),
                    _buildColorKeyStrip(isDark, wide, surface, border),
                    if (!wide && (_view == TempoView.day || _view == TempoView.threeDay || _view == TempoView.week))
                      _buildMobileDraggableTaskTray(isDark, surface, border),
                    Expanded(
                      child: Row(
                        children: [
                          if (wide && _sidebarOpen)
                            Container(
                              width: 276,
                              decoration: BoxDecoration(
                                color: surface,
                                border: Border(right: BorderSide(color: border)),
                              ),
                              child: _buildSidebar(isDark),
                            ),
                          Expanded(
                            child: Container(
                              color: isDark ? TempoColors.darkCanvas : Colors.white,
                              child: _buildMainCanvas(isDark, wide),
                            ),
                          ),
                          if (wide && inspectedEvent != null)
                            TempoEventInspectorPanel(
                              event: inspectedEvent,
                              service: widget.service,
                              isDark: isDark,
                              onClose: () => setState(() => _inspectedEventId = null),
                              onDelete: () {
                                final target = inspectedEvent!;
                                setState(() => _inspectedEventId = null);
                                _deleteEventWithUndo(target);
                              },
                              onStartFocus: _startFocusForEvent,
                              onDuplicateEvent: (ev) async {
                                final messenger = ScaffoldMessenger.of(context);
                                final copyId = await widget.service.duplicateEvent(ev);
                                if (!mounted) return;
                                setState(() => _inspectedEventId = copyId);
                                messenger.showSnackBar(SnackBar(content: Text('Duplicated "${ev.title}"')));
                              },
                              onSplitEvent: (ev, breakMins) async {
                                final messenger = ScaffoldMessenger.of(context);
                                final newId = await widget.service.splitEvent(ev, breakMins: breakMins);
                                if (!mounted) return;
                                messenger.showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      newId != null
                                          ? 'Split into 2 sessions with ${breakMins}m break'
                                          : 'Event must be at least 45m to split',
                                    ),
                                  ),
                                );
                              },
                              onPickCustomColor: _pickCustomColorDialog,
                              onOpenColorManager: _openCategoryColorManager,
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              bottomNavigationBar: wide ? null : _buildMobileBottomBar(isDark, surface, border),
            );
          },
        ),
      ),
    );
  }

  // ---------- Top Header Bar (exact tempo-calendar.html header) ----------

  Widget _buildTopHeader(bool isDark, bool wide, Color surface, Color border) {
    final textPrimary = isDark ? TempoColors.slate100 : TempoColors.slate900;
    final textMuted = isDark ? TempoColors.slate400 : TempoColors.slate600;
    final pillBg = isDark ? TempoColors.slate800 : TempoColors.slate100;

    return Container(
      height: 56,
      padding: EdgeInsets.symmetric(horizontal: wide ? 14 : 8),
      decoration: BoxDecoration(
        color: surface,
        border: Border(bottom: BorderSide(color: border)),
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Toggle sidebar',
            style: IconButton.styleFrom(
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              minimumSize: Size(wide ? 36 : 32, wide ? 36 : 32),
              padding: EdgeInsets.all(wide ? 6 : 4),
            ),
            icon: Icon(wide ? Icons.view_sidebar_outlined : Icons.menu, size: 19, color: textMuted),
            onPressed: () {
              if (wide) {
                setState(() => _sidebarOpen = !_sidebarOpen);
              } else {
                _scaffoldKey.currentState?.openDrawer();
              }
            },
          ),
          if (wide) ...[
            const SizedBox(width: 4),
            ClipRRect(
              borderRadius: BorderRadius.circular(7),
              child: Image.asset('assets/icon/tempo_icon.png', width: 26, height: 26, fit: BoxFit.cover),
            ),
            const SizedBox(width: 8),
            Text('Tempo', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: textPrimary)),
            Container(width: 1, height: 20, margin: const EdgeInsets.symmetric(horizontal: 10), color: border),
          ] else
            const SizedBox(width: 4),
          OutlinedButton(
            onPressed: _goToday,
            style: OutlinedButton.styleFrom(
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              padding: EdgeInsets.symmetric(horizontal: wide ? 10 : 6, vertical: 4),
              minimumSize: const Size(0, 28),
              side: BorderSide(color: border),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              foregroundColor: textPrimary,
              textStyle: TextStyle(fontSize: wide ? 12 : 11, fontWeight: FontWeight.w500),
            ),
            child: const Text('Today'),
          ),
          IconButton(
            tooltip: 'Previous',
            style: IconButton.styleFrom(
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              minimumSize: Size(wide ? 28 : 24, 28),
              padding: EdgeInsets.zero,
            ),
            icon: Icon(Icons.chevron_left, size: 18, color: textMuted),
            onPressed: () => _stepDate(-1),
          ),
          IconButton(
            tooltip: 'Next',
            style: IconButton.styleFrom(
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              minimumSize: Size(wide ? 28 : 24, 28),
              padding: EdgeInsets.zero,
            ),
            icon: Icon(Icons.chevron_right, size: 18, color: textMuted),
            onPressed: () => _stepDate(1),
          ),
          Expanded(
            child: Text(
              _headerDateLabel(),
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: wide ? 15 : 13, fontWeight: FontWeight.w600, color: textPrimary),
            ),
          ),
          if (wide) ...[
            Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(color: pillBg, borderRadius: BorderRadius.circular(9)),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _viewTabBtn(TempoView.day, 'Day', isDark),
                  _viewTabBtn(TempoView.threeDay, '3-Day', isDark),
                  _viewTabBtn(TempoView.week, 'Week', isDark),
                  _viewTabBtn(TempoView.month, 'Month', isDark),
                  _viewTabBtn(TempoView.agenda, 'Agenda', isDark),
                  _viewTabBtn(TempoView.focus, 'Focus', isDark),
                  _viewTabBtn(TempoView.reports, 'Reports', isDark),
                ],
              ),
            ),
            const SizedBox(width: 8),
          ],
          if (_running && wide) ...[
            InkWell(
              onTap: () => setState(() => _view = TempoView.focus),
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                decoration: BoxDecoration(
                  color: isDark ? TempoColors.rose950 : TempoColors.rose50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: TempoColors.rose500.withOpacity(0.4)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: const BoxDecoration(color: TempoColors.rose500, shape: BoxShape.circle),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      _formatTimer(_secondsLeft),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: isDark ? const Color(0xFFFDA4AF) : TempoColors.rose600,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 6),
          ],
          IconButton(
            tooltip: _showFreeSlots ? 'Hide Free Slots' : 'Show Free Slots',
            style: IconButton.styleFrom(
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              minimumSize: Size(wide ? 32 : 28, 28),
              padding: const EdgeInsets.all(2),
            ),
            icon: Icon(
              _showFreeSlots ? Icons.event_available : Icons.event_available_outlined,
              size: 18,
              color: _showFreeSlots ? TempoColors.emerald500 : textMuted,
            ),
            onPressed: () => setState(() => _showFreeSlots = !_showFreeSlots),
          ),
          if (wide)
            IconButton(
              tooltip: 'Analyze Schedule',
              style: IconButton.styleFrom(
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                minimumSize: const Size(32, 28),
                padding: const EdgeInsets.all(2),
              ),
              icon: Icon(Icons.insights_outlined, size: 18, color: textMuted),
              onPressed: _openScheduleAnalyzerDialog,
            ),
          if (wide)
            IconButton(
              tooltip: 'Daily Review & Shutdown',
              style: IconButton.styleFrom(
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                minimumSize: const Size(32, 28),
                padding: const EdgeInsets.all(2),
              ),
              icon: Icon(Icons.nights_stay_outlined, size: 18, color: textMuted),
              onPressed: _openDailyReviewDialog,
            ),
          IconButton(
            tooltip: 'Search (Ctrl+K)',
            style: IconButton.styleFrom(
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              minimumSize: Size(wide ? 32 : 28, 28),
              padding: const EdgeInsets.all(2),
            ),
            icon: Icon(Icons.search, size: 18, color: textMuted),
            onPressed: _openQuickSearch,
          ),
          _buildSyncIconButton(isDark),
          if (widget.onToggleTheme != null)
            IconButton(
              tooltip: widget.isDarkMode ? 'Light mode' : 'Dark mode',
              style: IconButton.styleFrom(
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                minimumSize: const Size(32, 32),
                padding: const EdgeInsets.all(4),
              ),
              icon: Icon(
                widget.isDarkMode ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
                size: 18,
                color: textMuted,
              ),
              onPressed: widget.onToggleTheme,
            ),
          const SizedBox(width: 4),
          FilledButton.icon(
            onPressed: _view == TempoView.reports
                ? _openReportDialog
                : () {
                    final st = _smartDefaultStart();
                    _openEventDialog(initialStart: st, initialEnd: st.add(Duration(minutes: _defaultDurationMins)));
                  },
            icon: const Icon(Icons.add, size: 15),
            label: Text(wide ? (_view == TempoView.reports ? 'Report' : 'New') : 'New'),
            style: FilledButton.styleFrom(
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              backgroundColor: TempoColors.indigo600,
              foregroundColor: Colors.white,
              padding: EdgeInsets.symmetric(horizontal: wide ? 12 : 9, vertical: 6),
              minimumSize: const Size(0, 32),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Widget _viewTabBtn(TempoView v, String label, bool isDark) {
    final active = _view == v;
    return InkWell(
      onTap: () => setState(() => _view = v),
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: active ? (isDark ? TempoColors.slate900 : Colors.white) : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
          boxShadow: active
              ? [BoxShadow(color: Colors.black.withOpacity(isDark ? 0.25 : 0.06), blurRadius: 3, offset: const Offset(0, 1))]
              : null,
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: active ? FontWeight.w600 : FontWeight.w500,
            color: active
                ? (isDark ? Colors.white : TempoColors.slate900)
                : (isDark ? TempoColors.slate400 : TempoColors.slate600),
          ),
        ),
      ),
    );
  }

  Widget _buildSyncIconButton(bool isDark) {
    final signedIn = widget.service.isSignedIn;
    final live = widget.service.realtimeConnected;
    final dotColor = !signedIn
        ? TempoColors.slate400
        : (live ? TempoColors.emerald500 : TempoColors.amber500);

    return Tooltip(
      message: !signedIn ? 'Cloud Sync (Offline)' : (live ? 'Cloud Sync (Live)' : 'Cloud Sync (Reconnecting)'),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          IconButton(
            style: IconButton.styleFrom(
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              minimumSize: const Size(32, 32),
              padding: const EdgeInsets.all(4),
            ),
            icon: Icon(
              signedIn ? Icons.cloud_done_outlined : Icons.cloud_off_outlined,
              size: 19,
              color: isDark ? TempoColors.slate300 : TempoColors.slate600,
            ),
            onPressed: _openSyncModal,
          ),
          Positioned(
            right: 4,
            top: 4,
            child: Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: dotColor,
                shape: BoxShape.circle,
                border: Border.all(color: isDark ? TempoColors.slate900 : Colors.white, width: 1.5),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ---------- Color Key & Utility Strip (matching HTML strip) ----------

  /// Mobile quick-drag task tray so users on phones can freely drag tasks onto any 15-min slot.
  Widget _buildMobileDraggableTaskTray(bool isDark, Color surface, Color border) {
    final openTasks = widget.service.tasks.where((t) => !t.done).toList();
    if (openTasks.isEmpty) return const SizedBox.shrink();
    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: surface,
        border: Border(bottom: BorderSide(color: border)),
      ),
      child: Row(
        children: [
          const Icon(Icons.drag_indicator, size: 14, color: TempoColors.indigo500),
          const SizedBox(width: 4),
          Text(
            'Drag task:',
            style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: isDark ? TempoColors.slate400 : TempoColors.slate500),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: openTasks.length,
              separatorBuilder: (_, __) => const SizedBox(width: 6),
              itemBuilder: (_, i) {
                final t = openTasks[i];
                final chip = Container(
                  margin: const EdgeInsets.symmetric(vertical: 5),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: TempoColors.forCategory(t.category).withOpacity(isDark ? 0.24 : 0.12),
                    borderRadius: BorderRadius.circular(99),
                    border: Border.all(color: TempoColors.forCategory(t.category).withOpacity(0.55)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.drag_indicator, size: 12, color: TempoColors.forCategory(t.category)),
                      const SizedBox(width: 3),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 130),
                        child: Text(
                          '${t.title} · ${t.durationMins}m',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: isDark ? Colors.white : TempoColors.slate800),
                        ),
                      ),
                    ],
                  ),
                );
                return Draggable<TempoTask>(
                  data: t,
                  dragAnchorStrategy: pointerDragAnchorStrategy,
                  feedback: Material(
                    elevation: 6,
                    borderRadius: BorderRadius.circular(99),
                    color: isDark ? TempoColors.darkCard : Colors.white,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.drag_indicator, size: 13, color: TempoColors.indigo500),
                          const SizedBox(width: 4),
                          Text(
                            '${t.title} (${t.durationMins}m)',
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: isDark ? Colors.white : TempoColors.slate900),
                          ),
                        ],
                      ),
                    ),
                  ),
                  childWhenDragging: Opacity(opacity: 0.35, child: chip),
                  child: chip,
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildColorKeyStrip(bool isDark, bool wide, Color surface, Color border) {
    final cats = _allCategories();
    final loggedHrs = _loggedTodayHours();
    final tzName = NotificationService.instance.localTzName;
    final nextUp = CalendarGridHelper.findNextUp(
      widget.service.events,
      DateTime.now(),
      hiddenCategories: _hiddenCategories,
    );

    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: surface.withOpacity(0.92),
        border: Border(bottom: BorderSide(color: border)),
      ),
      child: Row(
        children: [
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                Center(
                  child: Text(
                    'Key:',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: isDark ? TempoColors.slate500 : TempoColors.slate400),
                  ),
                ),
                const SizedBox(width: 6),
                for (final c in cats)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Center(
                      child: InkWell(
                        onTap: () => setState(() {
                          if (_hiddenCategories.contains(c)) {
                            _hiddenCategories.remove(c);
                          } else {
                            _hiddenCategories.add(c);
                          }
                        }),
                        borderRadius: BorderRadius.circular(99),
                        child: Opacity(
                          opacity: _hiddenCategories.contains(c) ? 0.4 : 1.0,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: TempoColors.forCategory(c).withOpacity(isDark ? 0.16 : 0.10),
                              borderRadius: BorderRadius.circular(99),
                              border: Border.all(color: TempoColors.forCategory(c).withOpacity(0.35)),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 7,
                                  height: 7,
                                  decoration: BoxDecoration(color: TempoColors.forCategory(c), shape: BoxShape.circle),
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  TempoColorStore.instance.labelForCategory(c),
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: isDark ? TempoColors.slate200 : TempoColors.slate700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                Center(
                  child: InkWell(
                    onTap: _openCategoryColorManager,
                    borderRadius: BorderRadius.circular(99),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: isDark ? TempoColors.slate800 : TempoColors.slate100,
                        borderRadius: BorderRadius.circular(99),
                        border: Border.all(color: border),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.palette_outlined, size: 12, color: isDark ? TempoColors.indigo400 : TempoColors.indigo600),
                          const SizedBox(width: 4),
                          Text(
                            'Colors',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: isDark ? TempoColors.slate200 : TempoColors.slate700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (nextUp != null) ...[
            InkWell(
              onTap: () {
                final ev = nextUp.occurrence.event;
                setState(() {
                  _selectedDate = CalendarGridHelper.startOfDay(nextUp.occurrence.startLocal);
                  if (_view == TempoView.focus || _view == TempoView.reports) {
                    _view = wide ? TempoView.week : TempoView.threeDay;
                  }
                  if (wide) _inspectedEventId = ev.id;
                });
                if (!wide) _openEventDialog(existing: ev);
              },
              borderRadius: BorderRadius.circular(99),
              child: Container(
                constraints: BoxConstraints(maxWidth: wide ? 230 : 148),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: nextUp.isNow
                      ? (isDark ? TempoColors.indigo950 : TempoColors.indigo50)
                      : (isDark ? TempoColors.darkCard : TempoColors.slate100),
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(
                    color: nextUp.isNow
                        ? TempoColors.indigo500.withOpacity(0.55)
                        : border,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: nextUp.isNow ? TempoColors.emerald500 : TempoColors.forEvent(nextUp.occurrence.event),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        '${nextUp.occurrence.event.title} · ${nextUp.badgeText}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: isDark ? TempoColors.slate100 : TempoColors.slate800,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 6),
          ],
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: isDark ? TempoColors.emerald950 : TempoColors.emerald50,
              borderRadius: BorderRadius.circular(99),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.schedule, size: 12, color: isDark ? const Color(0xFF6EE7B7) : TempoColors.emerald700),
                const SizedBox(width: 4),
                Text(
                  '${loggedHrs.toStringAsFixed(1)}h today',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: isDark ? const Color(0xFF6EE7B7) : TempoColors.emerald700,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: isDark ? TempoColors.indigo950 : TempoColors.indigo50,
              borderRadius: BorderRadius.circular(99),
              border: Border.all(color: TempoColors.indigo500.withOpacity(0.3)),
            ),
            child: Text(
              tzName,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: isDark ? TempoColors.indigo400 : TempoColors.indigo700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ---------- Left Sidebar: Mini Month + Tasks & Habits + Week Balance ----------

  Widget _buildSidebar(bool isDark, {bool inDrawer = false}) {
    final border = isDark ? TempoColors.slate800 : TempoColors.slate100;
    final textPrimary = isDark ? TempoColors.slate100 : TempoColors.slate800;
    final textMuted = isDark ? TempoColors.slate400 : TempoColors.slate500;
    final fieldBg = isDark ? TempoColors.slate800 : TempoColors.slate100;

    final visibleTasks = widget.service.tasks.where((t) => _showCompletedTasks || !t.done).toList();

    return Column(
      children: [
        // 1. Mini Month Picker
        Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: border))),
          child: _buildMiniMonth(isDark, inDrawer: inDrawer),
        ),
        // 2. Tasks & Habits (integrated right in sidebar like tempo-calendar.html!)
        Expanded(
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: border))),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.check_box_outlined, size: 15, color: TempoColors.indigo500),
                    const SizedBox(width: 6),
                    Text('Tasks & Habits', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: textPrimary)),
                    const Spacer(),
                    InkWell(
                      onTap: () => setState(() => _showCompletedTasks = !_showCompletedTasks),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _showCompletedTasks ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                            size: 13,
                            color: textMuted,
                          ),
                          const SizedBox(width: 3),
                          Text('Done', style: TextStyle(fontSize: 10, color: textMuted)),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _quickTaskCtrl,
                        style: TextStyle(fontSize: 12, color: textPrimary),
                        decoration: InputDecoration(
                          hintText: 'Add task or habit...',
                          hintStyle: TextStyle(fontSize: 11, color: textMuted),
                          filled: true,
                          fillColor: fieldBg,
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                        ),
                        onSubmitted: (_) => _submitQuickTask(),
                      ),
                    ),
                    const SizedBox(width: 6),
                    SizedBox(
                      height: 32,
                      width: 32,
                      child: FilledButton(
                        onPressed: _submitQuickTask,
                        style: FilledButton.styleFrom(
                          padding: EdgeInsets.zero,
                          backgroundColor: isDark ? TempoColors.indigo600 : TempoColors.slate900,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                        ),
                        child: const Icon(Icons.add, size: 16, color: Colors.white),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: _miniDropdown<String>(
                        value: _quickTaskRecurrence,
                        isDark: isDark,
                        items: const {'none': 'Once', 'daily': 'Daily', 'weekly': 'Weekly'},
                        onChanged: (v) => setState(() => _quickTaskRecurrence = v),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: _miniDropdown<int>(
                        value: _quickTaskDuration,
                        isDark: isDark,
                        items: const {25: '25m', 45: '45m', 60: '60m', 90: '90m'},
                        onChanged: (v) => setState(() => _quickTaskDuration = v),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: _miniDropdown<String>(
                        value: _quickTaskPriority,
                        isDark: isDark,
                        items: const {'P1': 'P1', 'P2': 'P2', 'P3': 'P3', 'P4': 'P4'},
                        onChanged: (v) => setState(() => _quickTaskPriority = v),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    for (final f in const [('all', 'All'), ('open', 'Open'), ('p1', 'P1'), ('done', 'Done')])
                      ChoiceChip(
                        label: Text(f.$2, style: const TextStyle(fontSize: 10)),
                        selected: _taskFilter == f.$1,
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        onSelected: (_) => setState(() => _taskFilter = f.$1),
                      ),
                  ],
                ),
                const SizedBox(height: 5),
                Text(
                  inDrawer ? 'Drag tasks from the top bar onto the calendar, or tap Calendar.' : 'Drag any task freely onto the calendar grid.',
                  style: TextStyle(fontSize: 10, color: textMuted),
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: Builder(
                    builder: (_) {
                      final filtered = visibleTasks.where((t) {
                        if (_taskFilter == 'open') return !t.done;
                        if (_taskFilter == 'done') return t.done;
                        if (_taskFilter == 'p1') return t.priority == 'P1';
                        return true;
                      }).toList();
                      if (filtered.isEmpty) {
                        return Center(
                          child: Text(
                            _taskFilter == 'all' ? 'No tasks yet' : 'No matching tasks',
                            style: TextStyle(fontSize: 11, color: textMuted),
                          ),
                        );
                      }
                      return ListView.separated(
                        itemCount: filtered.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 5),
                        itemBuilder: (_, i) => _buildSidebarTaskTile(filtered[i], isDark, inDrawer: inDrawer),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
        // 3. Week Balance Analytics
        _buildWeekBalance(isDark),
      ],
    );
  }

  void _submitQuickTask() {
    final t = _quickTaskCtrl.text.trim();
    if (!AuthSyncService.hasVisibleText(t)) return;
    unawaited(widget.service.addTask(
      t,
      mins: _quickTaskDuration,
      priority: _quickTaskPriority,
      recurrence: _quickTaskRecurrence,
    ));
    _quickTaskCtrl.clear();
  }

  Widget _miniDropdown<T>({
    required T value,
    required bool isDark,
    required Map<T, String> items,
    required ValueChanged<T> onChanged,
  }) {
    return Container(
      height: 26,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: isDark ? TempoColors.slate800 : TempoColors.slate100,
        borderRadius: BorderRadius.circular(6),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          isExpanded: true,
          iconSize: 14,
          style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: isDark ? TempoColors.slate300 : TempoColors.slate700),
          dropdownColor: isDark ? TempoColors.slate900 : Colors.white,
          items: [
            for (final entry in items.entries)
              DropdownMenuItem<T>(value: entry.key, child: Text(entry.value, overflow: TextOverflow.ellipsis)),
          ],
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      ),
    );
  }

  Widget _buildSidebarTaskTile(TempoTask t, bool isDark, {bool inDrawer = false}) {
    final border = isDark ? TempoColors.slate800 : TempoColors.slate200;
    final prioColor = TempoColors.forPriority(t.priority);

    final tile = InkWell(
      onTap: () => _openTaskDialog(existing: t),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
        decoration: BoxDecoration(
          color: isDark ? TempoColors.darkCard : TempoColors.slate50,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: border),
        ),
        child: Row(
          children: [
            if (!inDrawer)
              Padding(
                padding: const EdgeInsets.only(right: 2),
                child: Icon(Icons.drag_indicator, size: 14, color: isDark ? TempoColors.slate500 : TempoColors.slate400),
              ),
            SizedBox(
              width: 22,
              height: 22,
              child: Checkbox(
                value: t.done,
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onChanged: (_) => unawaited(widget.service.toggleTask(t)),
              ),
            ),
            const SizedBox(width: 5),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    t.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      decoration: t.done ? TextDecoration.lineThrough : null,
                      color: t.done
                          ? (isDark ? TempoColors.slate500 : TempoColors.slate400)
                          : (isDark ? TempoColors.slate100 : TempoColors.slate800),
                    ),
                  ),
                  Row(
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(color: prioColor, shape: BoxShape.circle),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Row(
                          children: [
                            Flexible(
                              child: Text(
                                '${t.priority} · ${t.durationMins}m',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 10, color: isDark ? TempoColors.slate400 : TempoColors.slate500),
                              ),
                            ),
                            if (t.recurrence != 'none') ...[
                              const SizedBox(width: 4),
                              Icon(Icons.repeat, size: 11, color: isDark ? TempoColors.indigo400 : TempoColors.indigo600),
                            ],
                            if (t.streak > 0) ...[
                              const SizedBox(width: 4),
                              const Icon(Icons.local_fire_department, size: 11, color: TempoColors.amber500),
                              Text(
                                '${t.streak}',
                                style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: isDark ? TempoColors.slate300 : TempoColors.slate600),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Start Focus Timer',
              style: IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap, minimumSize: const Size(24, 24), padding: EdgeInsets.zero),
              icon: const Icon(Icons.play_arrow_rounded, size: 16, color: TempoColors.indigo500),
              onPressed: () {
                if (inDrawer) Navigator.pop(context);
                _startFocusForTask(t);
              },
            ),
            IconButton(
              tooltip: 'Block onto Calendar',
              style: IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap, minimumSize: const Size(24, 24), padding: EdgeInsets.zero),
              icon: Icon(Icons.calendar_month_outlined, size: 14, color: isDark ? TempoColors.slate400 : TempoColors.slate500),
              onPressed: () {
                final start = widget.service.findNextFreeSlot(_selectedDate, durationMins: t.durationMins);
                if (inDrawer) Navigator.pop(context);
                _openEventDialog(
                  prefillTitle: t.title,
                  initialStart: start,
                  initialEnd: start.add(Duration(minutes: t.durationMins)),
                  prefillCategory: t.category,
                );
              },
            ),
            IconButton(
              tooltip: 'Delete task',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 22, minHeight: 24),
              icon: Icon(Icons.delete_outline, size: 14, color: isDark ? TempoColors.slate500 : TempoColors.slate400),
              onPressed: () => _deleteTaskWithUndo(t),
            ),
          ],
        ),
      ),
    );

    if (inDrawer) return tile;
    return Draggable<TempoTask>(
      data: t,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: Material(
        elevation: 6,
        borderRadius: BorderRadius.circular(8),
        color: isDark ? TempoColors.darkCard : Colors.white,
        child: Container(
          width: 210,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: TempoColors.indigo500, width: 1.4),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.drag_indicator, size: 14, color: TempoColors.indigo500),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${t.title} · ${t.durationMins}m',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: isDark ? Colors.white : TempoColors.slate900),
                ),
              ),
            ],
          ),
        ),
      ),
      childWhenDragging: Opacity(opacity: 0.4, child: tile),
      child: tile,
    );
  }

  void _deleteTaskWithUndo(TempoTask t) {
    final snapUid = widget.service.userId;
    unawaited(widget.service.deleteTask(t));
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text('Deleted "${t.title}"'),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () {
            if (widget.service.userId == snapUid) {
              unawaited(widget.service.restoreTask(t));
            }
          },
        ),
      ),
    );
  }

  Widget _buildMiniMonth(bool isDark, {bool inDrawer = false}) {
    final textPrimary = isDark ? TempoColors.slate100 : TempoColors.slate800;
    final textMuted = isDark ? TempoColors.slate500 : TempoColors.slate400;
    final today = CalendarGridHelper.startOfDay(DateTime.now());

    final firstOfMonth = DateTime(_miniMonth.year, _miniMonth.month, 1);
    final leadingEmpty = firstOfMonth.weekday % 7; // Sunday = 0
    final daysInMonth = DateTime(_miniMonth.year, _miniMonth.month + 1, 0).day;
    final totalCells = ((leadingEmpty + daysInMonth + 6) ~/ 7) * 7;

    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                DateFormat('MMMM yyyy').format(_miniMonth),
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: textPrimary),
              ),
            ),
            IconButton(
              style: IconButton.styleFrom(
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                minimumSize: const Size(26, 26),
                padding: EdgeInsets.zero,
              ),
              icon: Icon(Icons.chevron_left, size: 16, color: textMuted),
              onPressed: () => setState(() => _miniMonth = DateTime(_miniMonth.year, _miniMonth.month - 1, 1)),
            ),
            IconButton(
              style: IconButton.styleFrom(
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                minimumSize: const Size(26, 26),
                padding: EdgeInsets.zero,
              ),
              icon: Icon(Icons.chevron_right, size: 16, color: textMuted),
              onPressed: () => setState(() => _miniMonth = DateTime(_miniMonth.year, _miniMonth.month + 1, 1)),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            for (final d in const ['S', 'M', 'T', 'W', 'T', 'F', 'S'])
              Expanded(
                child: Center(
                  child: Text(d, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: textMuted)),
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: totalCells,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 7,
            mainAxisExtent: 26,
          ),
          itemBuilder: (_, idx) {
            final dayNum = idx - leadingEmpty + 1;
            if (dayNum < 1 || dayNum > daysInMonth) return const SizedBox.shrink();
            final cellDate = DateTime(_miniMonth.year, _miniMonth.month, dayNum);
            final isToday = CalendarGridHelper.isSameDay(cellDate, today);
            final isSelected = CalendarGridHelper.isSameDay(cellDate, _selectedDate);
            final hasEvents = CalendarGridHelper.occurrencesForDay(
              widget.service.events,
              cellDate,
              hiddenCategories: _hiddenCategories,
            ).isNotEmpty;

            return InkWell(
              onTap: () {
                setState(() {
                  _selectedDate = cellDate;
                  if (_view == TempoView.focus || _view == TempoView.reports) {
                    _view = TempoView.week;
                  }
                });
                if (inDrawer) Navigator.pop(context);
              },
              borderRadius: BorderRadius.circular(99),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 21,
                    height: 21,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: isToday
                          ? TempoColors.indigo600
                          : (isSelected ? TempoColors.indigo500.withOpacity(0.18) : Colors.transparent),
                      shape: BoxShape.circle,
                    ),
                    child: Text(
                      '$dayNum',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: (isToday || isSelected) ? FontWeight.w700 : FontWeight.w500,
                        color: isToday
                            ? Colors.white
                            : (isSelected ? TempoColors.indigo500 : textPrimary),
                      ),
                    ),
                  ),
                  if (hasEvents)
                    Container(
                      width: 3.5,
                      height: 3.5,
                      margin: const EdgeInsets.only(top: 1),
                      decoration: const BoxDecoration(color: TempoColors.indigo500, shape: BoxShape.circle),
                    ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _buildWeekBalance(bool isDark) {
    final mon = CalendarGridHelper.startOfWeekMonday(_selectedDate);
    final byCat = <String, double>{};
    double total = 0;
    for (int d = 0; d < 7; d++) {
      final day = DateTime(mon.year, mon.month, mon.day + d);
      for (final occ in CalendarGridHelper.occurrencesForDay(
        widget.service.events,
        day,
        hiddenCategories: _hiddenCategories,
      )) {
        final h = occ.durationHours;
        final cat = occ.event.category.trim().toLowerCase();
        byCat[cat] = (byCat[cat] ?? 0) + h;
        total += h;
      }
    }
    final entries = byCat.entries.toList()..sort((a, b) => b.value.compareTo(a.value));

    return Container(
      padding: const EdgeInsets.all(12),
      color: isDark ? TempoColors.slate900.withOpacity(0.6) : TempoColors.slate50,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.bar_chart_rounded, size: 14, color: TempoColors.indigo500),
              const SizedBox(width: 6),
              Text(
                'Week Balance',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: isDark ? TempoColors.slate100 : TempoColors.slate800),
              ),
              const Spacer(),
              Text(
                '${total.toStringAsFixed(1)}h',
                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: TempoColors.indigo500),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (entries.isEmpty)
            Text('No events this week', style: TextStyle(fontSize: 11, color: isDark ? TempoColors.slate500 : TempoColors.slate400))
          else
            for (final e in entries.take(4))
              Padding(
                padding: const EdgeInsets.only(bottom: 5),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Text(
                          TempoColorStore.instance.labelForCategory(e.key),
                          style: TextStyle(fontSize: 10.5, color: isDark ? TempoColors.slate300 : TempoColors.slate600),
                        ),
                        const Spacer(),
                        Text(
                          '${e.value.toStringAsFixed(1)}h',
                          style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: isDark ? TempoColors.slate200 : TempoColors.slate700),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(99),
                      child: LinearProgressIndicator(
                        value: total > 0 ? (e.value / total).clamp(0.0, 1.0) : 0,
                        minHeight: 5,
                        backgroundColor: isDark ? TempoColors.slate800 : TempoColors.slate200,
                        valueColor: AlwaysStoppedAnimation(TempoColors.forCategory(e.key)),
                      ),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }

  // ---------- Main Canvas Switcher ----------

  Widget _buildMainCanvas(bool isDark, bool wide) {
    switch (_view) {
      case TempoView.week:
        return _buildTimeGridView(isDark, daysCount: 7, wide: wide);
      case TempoView.threeDay:
        return _buildTimeGridView(isDark, daysCount: 3, wide: wide);
      case TempoView.day:
        return _buildTimeGridView(isDark, daysCount: 1, wide: wide);
      case TempoView.month:
        return _buildMonthView(isDark);
      case TempoView.agenda:
        return _buildAgendaView(isDark);
      case TempoView.focus:
        return _buildFocusStudio(isDark);
      case TempoView.reports:
        return _buildReportsView(isDark);
    }
  }

  // ---------- Week & Day Time-Grid View (exact HTML calendar canvas!) ----------

  Widget _buildTimeGridView(bool isDark, {required int daysCount, required bool wide}) {
    final border = isDark ? TempoColors.slate800 : TempoColors.slate200;
    final subBorder = isDark ? TempoColors.darkGridLine : TempoColors.lightGridLine;
    final textMuted = isDark ? TempoColors.slate400 : TempoColors.slate500;
    final today = CalendarGridHelper.startOfDay(DateTime.now());
    final now = DateTime.now();

    final startDay = daysCount == 7 ? CalendarGridHelper.startOfWeekMonday(_selectedDate) : _selectedDate;
    final days = [for (int i = 0; i < daysCount; i++) DateTime(startDay.year, startDay.month, startDay.day + i)];

    const gutterWidth = 54.0;

    return Column(
      children: [
        // Mobile compact view-mode pills (1D / 3D / 7D / Month / Agenda)
        if (!wide)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: border))),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _viewTabBtn(TempoView.day, '1D', isDark),
                  const SizedBox(width: 4),
                  _viewTabBtn(TempoView.threeDay, '3D', isDark),
                  const SizedBox(width: 4),
                  _viewTabBtn(TempoView.week, '7D', isDark),
                  const SizedBox(width: 4),
                  _viewTabBtn(TempoView.month, 'Month', isDark),
                  const SizedBox(width: 4),
                  _viewTabBtn(TempoView.agenda, 'Agenda', isDark),
                ],
              ),
            ),
          ),
        // Sticky Day Column Headers + Sunsama-style daily planned/focused progress bars
        Container(
          height: 64,
          decoration: BoxDecoration(
            color: isDark ? TempoColors.darkSidebar : Colors.white,
            border: Border(bottom: BorderSide(color: border)),
          ),
          child: Row(
            children: [
              SizedBox(
                width: gutterWidth,
                child: Center(
                  child: Text(
                    DateFormat('MMM').format(days.first).toUpperCase(),
                    style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: textMuted),
                  ),
                ),
              ),
              for (final d in days)
                Expanded(
                  child: Builder(
                    builder: (_) {
                      final dayOccs = CalendarGridHelper.occurrencesForDay(
                        widget.service.events,
                        d,
                        hiddenCategories: _hiddenCategories,
                      );
                      final plannedHrs = dayOccs.fold<double>(0.0, (acc, o) => acc + o.durationHours);
                      final focusedHrs = _loggedHoursForDay(d);
                      final fillRatio = plannedHrs > 0
                          ? (focusedHrs > 0 ? (focusedHrs / plannedHrs).clamp(0.08, 1.0) : (plannedHrs / 8.0).clamp(0.08, 1.0))
                          : 0.0;
                      final barColor = focusedHrs > 0 ? TempoColors.emerald500 : TempoColors.indigo500;
                      final isDayToday = CalendarGridHelper.isSameDay(d, today);

                      return InkWell(
                        onTap: () => setState(() {
                          _selectedDate = d;
                          if (daysCount > 1) _view = TempoView.day;
                        }),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          decoration: BoxDecoration(border: Border(left: BorderSide(color: border))),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(
                                DateFormat('EEE').format(d).toUpperCase(),
                                style: TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w600,
                                  color: isDayToday ? TempoColors.indigo500 : textMuted,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Container(
                                width: 22,
                                height: 22,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: isDayToday ? TempoColors.indigo600 : Colors.transparent,
                                  shape: BoxShape.circle,
                                ),
                                child: Text(
                                  '${d.day}',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color: isDayToday
                                        ? Colors.white
                                        : (isDark ? TempoColors.slate100 : TempoColors.slate800),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 4),
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 4),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(99),
                                  child: LinearProgressIndicator(
                                    value: fillRatio,
                                    minHeight: 3.5,
                                    backgroundColor: isDark ? TempoColors.slate800 : TempoColors.slate100,
                                    valueColor: AlwaysStoppedAnimation(barColor),
                                  ),
                                ),
                              ),
                              if (plannedHrs > 0 && !(daysCount == 7 && !wide))
                                Padding(
                                  padding: const EdgeInsets.only(top: 1),
                                  child: Text(
                                    '${plannedHrs.toStringAsFixed(1)}h',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 8.5, fontWeight: FontWeight.w600, color: textMuted),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
        // Google Calendar-style All-Day Event Strip
        Builder(
          builder: (_) {
            final allDayByCol = [
              for (final d in days)
                CalendarGridHelper.occurrencesForDay(
                  widget.service.events,
                  d,
                  hiddenCategories: _hiddenCategories,
                ).where((o) => o.event.isAllDay).toList(),
            ];
            final hasAnyAllDay = allDayByCol.any((list) => list.isNotEmpty);
            if (!hasAnyAllDay) return const SizedBox.shrink();
            return Container(
              decoration: BoxDecoration(
                color: isDark ? TempoColors.darkSidebar.withOpacity(0.75) : TempoColors.slate50,
                border: Border(bottom: BorderSide(color: border)),
              ),
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: gutterWidth,
                    child: Padding(
                      padding: const EdgeInsets.only(right: 6, top: 3),
                      child: Text(
                        'ALL DAY',
                        textAlign: TextAlign.right,
                        style: TextStyle(fontSize: 8.5, fontWeight: FontWeight.w700, color: textMuted),
                      ),
                    ),
                  ),
                  for (final colItems in allDayByCol)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final occ in colItems.take(3))
                              Padding(
                                padding: const EdgeInsets.only(bottom: 2),
                                child: InkWell(
                                  onTap: () {
                                    if (wide) {
                                      setState(() => _inspectedEventId = occ.event.id);
                                    } else {
                                      _openEventDialog(existing: occ.event);
                                    }
                                  },
                                  borderRadius: BorderRadius.circular(4),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: TempoColors.forEvent(occ.event).withOpacity(isDark ? 0.32 : 0.16),
                                      borderRadius: BorderRadius.circular(4),
                                      border: Border(left: BorderSide(color: TempoColors.forEvent(occ.event), width: 3)),
                                    ),
                                    child: Text(
                                      occ.event.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                        decoration: occ.event.completed ? TextDecoration.lineThrough : null,
                                        color: isDark ? Colors.white : TempoColors.slate900,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
        // Scrollable 24-Hour Time Grid
        Expanded(
          child: SingleChildScrollView(
            controller: _gridScroll,
            child: SizedBox(
              height: 24 * _hourHeight,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Time Gutter
                  SizedBox(
                    width: gutterWidth,
                    child: Stack(
                      children: [
                        for (int h = 0; h < 24; h++)
                          Positioned(
                            top: h * _hourHeight - 7,
                            left: 0,
                            right: 8,
                            child: h == 0
                                ? const SizedBox.shrink()
                                : Text(
                                    DateFormat('h a').format(DateTime(2026, 1, 1, h)),
                                    textAlign: TextAlign.right,
                                    style: TextStyle(fontSize: 10, fontWeight: FontWeight.w500, color: textMuted),
                                  ),
                          ),
                      ],
                    ),
                  ),
                  // Day Columns
                  for (final d in days)
                    Expanded(
                      child: _buildDayColumn(
                        day: d,
                        isToday: CalendarGridHelper.isSameDay(d, today),
                        now: now,
                        isDark: isDark,
                        wide: wide,
                        border: border,
                        subBorder: subBorder,
                        compact: daysCount == 7 && !wide,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDayColumn({
    required DateTime day,
    required bool isToday,
    required DateTime now,
    required bool isDark,
    required bool wide,
    required Color border,
    required Color subBorder,
    required bool compact,
  }) {
    final occs = CalendarGridHelper.occurrencesForDay(
      widget.service.events,
      day,
      hiddenCategories: _hiddenCategories,
    ).where((o) => !o.event.isAllDay).toList();
    final laidOut = CalendarGridHelper.layoutDayOccurrences(occs);
    final showPaint = _paintDay != null &&
        _paintAnchorMins != null &&
        _paintCurrentMins != null &&
        CalendarGridHelper.isSameDay(_paintDay!, day);
    final nowTop = (now.hour * 60 + now.minute) / 60.0 * _hourHeight;
    final showHover = _dragHoverDay != null &&
        _dragHoverMinutes != null &&
        CalendarGridHelper.isSameDay(_dragHoverDay!, day);

    return LayoutBuilder(
      builder: (colCtx, constraints) {
        final colWidth = constraints.maxWidth;

        int snapFromGlobal(Offset globalOffset) {
          final box = colCtx.findRenderObject() as RenderBox?;
          if (box == null) return 9 * 60;
          final local = box.globalToLocal(globalOffset);
          final rawMins = (local.dy / _hourHeight) * 60.0;
          return CalendarGridHelper.snapMinutes(rawMins);
        }

        return DragTarget<Object>(
          onWillAcceptWithDetails: (details) => details.data is TempoTask || details.data is TempoEvent,
          onMove: (details) {
            final snapped = snapFromGlobal(details.offset);
            if (_dragHoverDay == null ||
                !CalendarGridHelper.isSameDay(_dragHoverDay!, day) ||
                _dragHoverMinutes != snapped) {
              setState(() {
                _dragHoverDay = day;
                _dragHoverMinutes = snapped;
              });
            }
          },
          onLeave: (_) {
            if (_dragHoverDay != null && CalendarGridHelper.isSameDay(_dragHoverDay!, day)) {
              setState(() {
                _dragHoverDay = null;
                _dragHoverMinutes = null;
              });
            }
          },
          onAcceptWithDetails: (details) async {
            final snapped = snapFromGlobal(details.offset);
            setState(() {
              _dragHoverDay = null;
              _dragHoverMinutes = null;
            });
            final newStart = DateTime(day.year, day.month, day.day, snapped ~/ 60, snapped % 60);
            final data = details.data;
            if (data is TempoTask) {
              final dur = data.durationMins.clamp(15, 240);
              final newId = await widget.service.addEvent(
                title: data.title,
                startLocal: newStart,
                endLocal: newStart.add(Duration(minutes: dur)),
                category: data.category,
              );
              if (!mounted) return;
              if (wide) setState(() => _inspectedEventId = newId);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('Scheduled "${data.title}" at ${DateFormat('EEE h:mm a').format(newStart)}')),
              );
            } else if (data is TempoEvent) {
              final origDur = data.endAt.difference(data.startAt);
              final safeDur = origDur.inMinutes < 15 ? const Duration(minutes: 30) : origDur;
              await widget.service.updateEvent(data.copyWith(
                startAt: newStart.toUtc(),
                endAt: newStart.add(safeDur).toUtc(),
              ));
              if (!mounted) return;
              if (wide) setState(() => _inspectedEventId = data.id);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('Moved "${data.title}" to ${DateFormat('EEE h:mm a').format(newStart)}')),
              );
            }
          },
          builder: (_, __, ___) {
            return Container(
              decoration: BoxDecoration(
                color: isToday ? TempoColors.indigo500.withOpacity(isDark ? 0.04 : 0.025) : Colors.transparent,
                border: Border(left: BorderSide(color: border)),
              ),
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  // Google Calendar-style off-hours subtle shading (00:00-08:00 & 22:00-24:00)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: 8 * _hourHeight,
                    child: IgnorePointer(
                      child: Container(
                        color: isDark ? Colors.black.withOpacity(0.14) : TempoColors.slate200.withOpacity(0.22),
                      ),
                    ),
                  ),
                  Positioned(
                    top: 22 * _hourHeight,
                    left: 0,
                    right: 0,
                    height: 2 * _hourHeight,
                    child: IgnorePointer(
                      child: Container(
                        color: isDark ? Colors.black.withOpacity(0.14) : TempoColors.slate200.withOpacity(0.22),
                      ),
                    ),
                  ),
                  // Hour grid hairlines
                  for (int h = 0; h < 24; h++)
                    Positioned(
                      top: h * _hourHeight,
                      left: 0,
                      right: 0,
                      height: _hourHeight,
                      child: IgnorePointer(
                        child: Container(
                          decoration: BoxDecoration(
                            border: Border(top: BorderSide(color: subBorder)),
                          ),
                        ),
                      ),
                    ),
                  // Full-column tap (15-min snap) + mouse-only click-and-drag to paint custom duration
                  // Restricting VerticalDragGestureRecognizer to PointerDeviceKind.mouse ensures two-finger
                  // trackpad scrolling (PointerDeviceKind.trackpad) and touch scrolling pass straight to the ScrollView.
                  Positioned.fill(
                    child: RawGestureDetector(
                      behavior: HitTestBehavior.translucent,
                      gestures: <Type, GestureRecognizerFactory>{
                        TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                          () => TapGestureRecognizer(),
                          (TapGestureRecognizer instance) {
                            instance.onTapUp = (details) {
                              final rawMins = (details.localPosition.dy / _hourHeight) * 60.0;
                              final snapped = CalendarGridHelper.snapMinutes(rawMins, step: 15);
                              final start = DateTime(day.year, day.month, day.day, snapped ~/ 60, snapped % 60);
                              _openEventDialog(
                                initialStart: start,
                                initialEnd: start.add(Duration(minutes: _defaultDurationMins)),
                              );
                            };
                          },
                        ),
                        if (wide)
                          VerticalDragGestureRecognizer:
                              GestureRecognizerFactoryWithHandlers<VerticalDragGestureRecognizer>(
                            () => VerticalDragGestureRecognizer(
                              supportedDevices: const <PointerDeviceKind>{PointerDeviceKind.mouse},
                            ),
                            (VerticalDragGestureRecognizer instance) {
                              instance
                                ..onStart = (details) {
                                  final rawMins = (details.localPosition.dy / _hourHeight) * 60.0;
                                  final snapped = CalendarGridHelper.snapMinutes(rawMins, step: 15).toDouble();
                                  setState(() {
                                    _paintDay = day;
                                    _paintAnchorMins = snapped;
                                    _paintCurrentMins = (snapped + 30).clamp(15, 24 * 60.0);
                                  });
                                }
                                ..onUpdate = (details) {
                                  if (_paintDay == null || !CalendarGridHelper.isSameDay(_paintDay!, day)) return;
                                  final rawMins = (details.localPosition.dy / _hourHeight) * 60.0;
                                  final snapped = CalendarGridHelper.snapMinutes(rawMins, step: 15, maxVal: 24 * 60).toDouble();
                                  setState(() => _paintCurrentMins = snapped);
                                }
                                ..onCancel = () {
                                  setState(() {
                                    _paintDay = null;
                                    _paintAnchorMins = null;
                                    _paintCurrentMins = null;
                                  });
                                }
                                ..onEnd = (_) {
                                  if (_paintDay == null || _paintAnchorMins == null || _paintCurrentMins == null) return;
                                  final startM = math.min(_paintAnchorMins!, _paintCurrentMins!).round();
                                  final endM = math.max(_paintAnchorMins!, _paintCurrentMins!).round();
                                  final durM = (endM - startM).clamp(15, 24 * 60);
                                  setState(() {
                                    _paintDay = null;
                                    _paintAnchorMins = null;
                                    _paintCurrentMins = null;
                                  });
                                  final start = DateTime(day.year, day.month, day.day, startM ~/ 60, startM % 60);
                                  _openEventDialog(initialStart: start, initialEnd: start.add(Duration(minutes: durM)));
                                };
                            },
                          ),
                      },
                    ),
                  ),
                  // Optional Free Slots overlay (tap any open gap between classes to book it)
                  if (_showFreeSlots)
                    for (final slot in ScheduleAnalyzer.freeSlotsForDay(
                      events: widget.service.events,
                      day: day,
                      hiddenCategories: _hiddenCategories,
                      minMinutes: 30,
                    ))
                      Positioned(
                        top: (slot.start.hour * 60 + slot.start.minute) * _hourHeight / 60.0 + 2,
                        left: 3,
                        right: 3,
                        height: (slot.minutes * _hourHeight / 60.0 - 4).clamp(14.0, 24 * _hourHeight),
                        child: InkWell(
                          onTap: () => _openEventDialog(initialStart: slot.start, initialEnd: slot.end),
                          borderRadius: BorderRadius.circular(6),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                            decoration: BoxDecoration(
                              color: TempoColors.emerald500.withOpacity(isDark ? 0.14 : 0.10),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: TempoColors.emerald500.withOpacity(isDark ? 0.45 : 0.40),
                                width: 1,
                              ),
                            ),
                            child: Row(
                              children: [
                                const Icon(Icons.add_circle_outline, size: 12, color: TempoColors.emerald500),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: Text(
                                    'Free · ${slot.durationLabel}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w600,
                                      color: isDark ? const Color(0xFF6EE7B7) : const Color(0xFF047857),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  // Live drag-to-paint preview overlay
                  if (showPaint)
                    Builder(
                      builder: (_) {
                        final sM = math.min(_paintAnchorMins!, _paintCurrentMins!);
                        final eM = math.max(sM + 15, math.max(_paintAnchorMins!, _paintCurrentMins!));
                        final sDt = DateTime(day.year, day.month, day.day, sM.round() ~/ 60, sM.round() % 60);
                        final eDt = DateTime(day.year, day.month, day.day, eM.round() ~/ 60, eM.round() % 60);
                        return Positioned(
                          top: (sM / 60.0) * _hourHeight,
                          left: 2,
                          right: 2,
                          height: math.max(16.0, ((eM - sM) / 60.0) * _hourHeight),
                          child: IgnorePointer(
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                              decoration: BoxDecoration(
                                color: TempoColors.indigo500.withOpacity(isDark ? 0.30 : 0.18),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: TempoColors.indigo500, width: 1.5),
                              ),
                              child: Text(
                                '${DateFormat('h:mm a').format(sDt)} – ${DateFormat('h:mm a').format(eDt)} (${(eM - sM).round()}m)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: TempoColors.indigo600),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  // Drag-and-drop hover slot highlight
                  if (showHover)
                    Positioned(
                      top: (_dragHoverMinutes! / 60.0) * _hourHeight,
                      left: 2,
                      right: 2,
                      height: _hourHeight,
                      child: IgnorePointer(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                          decoration: BoxDecoration(
                            color: TempoColors.indigo500.withOpacity(isDark ? 0.25 : 0.14),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: TempoColors.indigo500, width: 1.2),
                          ),
                          child: Text(
                            DateFormat('h:mm a').format(DateTime(day.year, day.month, day.day, _dragHoverMinutes! ~/ 60, _dragHoverMinutes! % 60)),
                            style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: TempoColors.indigo500),
                          ),
                        ),
                      ),
                    ),
                  // Event Cards
                  for (final item in laidOut)
                    _buildPositionedEventCard(
                      item: item,
                      colWidth: colWidth,
                      isDark: isDark,
                      wide: wide,
                      now: now,
                      compact: compact,
                    ),
                  // Red Live "Now" Indicator Line
                  if (isToday)
                    Positioned(
                      top: nowTop,
                      left: 0,
                      right: 0,
                      child: IgnorePointer(
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Container(height: 1.8, color: TempoColors.red500),
                            Positioned(
                              left: -4,
                              top: -3.5,
                              child: Container(
                                width: 9,
                                height: 9,
                                decoration: const BoxDecoration(color: TempoColors.red500, shape: BoxShape.circle),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildPositionedEventCard({
    required PositionedOccurrence item,
    required double colWidth,
    required bool isDark,
    required bool wide,
    required DateTime now,
    required bool compact,
  }) {
    final occ = item.occurrence;
    final e = occ.event;
    final color = TempoColors.forEvent(e);
    final isPast = occ.endLocal.isBefore(now);
    final isSelected = wide && _inspectedEventId == e.id;
    final isResizingThis = _resizingEventId == e.id &&
        _resizingDay != null &&
        CalendarGridHelper.isSameDay(_resizingDay!, occ.day) &&
        _resizingEndMinutes != null;
    final effectiveEndMins = isResizingThis ? _resizingEndMinutes! : occ.endMinutes;
    final top = (occ.startMinutes / 60.0) * _hourHeight + 1;
    final rawHeight = ((effectiveEndMins - occ.startMinutes) / 60.0) * _hourHeight - 2;
    final height = math.max(12.0, rawHeight);
    final isUltraCompact = height < 22;

    final slotW = (colWidth - 4) / item.colCount;
    final left = 2.0 + (item.col * slotW);
    final width = math.max(18.0, slotW - 2);

    final cardVisual = Opacity(
      opacity: isPast ? 0.56 : 1.0,
      child: Material(
        color: Colors.transparent,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: InkWell(
            onTap: () {
              if (wide) {
                setState(() => _inspectedEventId = e.id);
              } else {
                _openEventDialog(existing: e);
              }
            },
            child: Stack(
              children: [
                Positioned.fill(
                  child: Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: compact ? 3 : 6,
                      vertical: isUltraCompact ? 0 : (height < 32 ? 2 : 4),
                    ),
                    decoration: BoxDecoration(
                      color: color.withOpacity(isDark ? (isSelected ? 0.34 : 0.24) : (isSelected ? 0.22 : 0.13)),
                      border: Border(
                        left: BorderSide(color: color, width: 3.5),
                        top: BorderSide(color: isSelected ? color : color.withOpacity(0.25), width: isSelected ? 1.2 : 0.6),
                        right: BorderSide(color: isSelected ? color : color.withOpacity(0.25), width: isSelected ? 1.2 : 0.6),
                        bottom: BorderSide(color: isSelected ? color : color.withOpacity(0.25), width: isSelected ? 1.2 : 0.6),
                      ),
                    ),
                    child: Column(
                      mainAxisAlignment: isUltraCompact ? MainAxisAlignment.center : MainAxisAlignment.start,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            if (e.completed) ...[
                              Icon(Icons.check_circle, size: isUltraCompact ? 9 : 11, color: TempoColors.emerald500),
                              const SizedBox(width: 3),
                            ],
                            Expanded(
                              child: Text(
                                e.title,
                                maxLines: height > 52 ? 2 : 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: isUltraCompact ? (compact ? 8.5 : 9.5) : (compact ? 9.5 : 11),
                                  fontWeight: FontWeight.w700,
                                  height: isUltraCompact ? 1.05 : 1.15,
                                  decoration: e.completed ? TextDecoration.lineThrough : null,
                                  color: isDark ? Colors.white : TempoColors.slate900,
                                ),
                              ),
                            ),
                            if (e.reminderMode == 'alarm' && e.reminderMins != null && !compact) ...[
                              const SizedBox(width: 2),
                              Icon(Icons.alarm, size: isUltraCompact ? 9 : 11, color: TempoColors.rose500),
                            ],
                          ],
                        ),
                        if (height >= 44 && !compact)
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  DateFormat('h:mm a').format(occ.startLocal),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w500,
                                    color: isDark ? TempoColors.slate300 : TempoColors.slate600,
                                  ),
                                ),
                              ),
                              if (e.recurrence != 'none') ...[
                                const SizedBox(width: 3),
                                Icon(Icons.repeat, size: 10, color: isDark ? TempoColors.slate300 : TempoColors.slate600),
                              ],
                            ],
                          ),
                        if (height >= 60 && !compact && e.notes.isNotEmpty)
                          Text(
                            e.notes,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 9.5, color: isDark ? TempoColors.slate400 : TempoColors.slate500),
                          ),
                      ],
                    ),
                  ),
                ),

              ],
            ),
          ),
        ),
      ),
    );

    final feedbackWidget = Material(
      elevation: 6,
      color: Colors.transparent,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Container(
          width: math.max(90.0, width),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            color: (isDark ? TempoColors.darkCard : Colors.white).withOpacity(0.95),
            border: Border(
              left: BorderSide(color: color, width: 4),
              top: BorderSide(color: color.withOpacity(0.5), width: 1),
              right: BorderSide(color: color.withOpacity(0.5), width: 1),
              bottom: BorderSide(color: color.withOpacity(0.5), width: 1),
            ),
          ),
          child: Text(
            e.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: isDark ? Colors.white : TempoColors.slate900),
          ),
        ),
      ),
    );

    final draggableCard = wide
        ? Draggable<TempoEvent>(
            data: e,
            dragAnchorStrategy: pointerDragAnchorStrategy,
            feedback: feedbackWidget,
            childWhenDragging: Opacity(opacity: 0.35, child: cardVisual),
            child: cardVisual,
          )
        : LongPressDraggable<TempoEvent>(
            data: e,
            dragAnchorStrategy: pointerDragAnchorStrategy,
            feedback: feedbackWidget,
            childWhenDragging: Opacity(opacity: 0.35, child: cardVisual),
            child: cardVisual,
          );

    return Positioned(
      top: top,
      left: left,
      width: width,
      height: height,
      child: Stack(
        children: [
          Positioned.fill(child: draggableCard),
          if (!compact && height >= 26)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 9,
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeUpDown,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onVerticalDragStart: (_) {
                    setState(() {
                      _resizingEventId = e.id;
                      _resizingDay = occ.day;
                      _resizingEndMinutes = occ.endMinutes;
                    });
                  },
                  onVerticalDragUpdate: (details) {
                    if (_resizingEventId != e.id) return;
                    final deltaMins = (details.delta.dy / _hourHeight) * 60.0;
                    final nextRaw = (_resizingEndMinutes ?? occ.endMinutes) + deltaMins;
                    final minEnd = (occ.startMinutes + 15).round();
                    setState(() {
                      _resizingEndMinutes = nextRaw.clamp(minEnd.toDouble(), 24 * 60.0);
                    });
                  },
                  onVerticalDragCancel: () {
                    if (_resizingEventId != e.id) return;
                    setState(() {
                      _resizingEventId = null;
                      _resizingDay = null;
                      _resizingEndMinutes = null;
                    });
                  },
                  onVerticalDragEnd: (_) async {
                    if (_resizingEventId != e.id) return;
                    final minEnd = (occ.startMinutes + 15).round();
                    final snappedEnd = CalendarGridHelper.snapMinutes(
                      _resizingEndMinutes ?? occ.endMinutes,
                      minVal: minEnd,
                      maxVal: 24 * 60,
                    );
                    setState(() {
                      _resizingEventId = null;
                      _resizingDay = null;
                      _resizingEndMinutes = null;
                    });
                    final newDurMins = (snappedEnd - occ.startMinutes.round()).clamp(15, 24 * 60);
                    final updatedEnd = e.startAt.toLocal().add(Duration(minutes: newDurMins));
                    await widget.service.updateEvent(e.copyWith(endAt: updatedEnd.toUtc()));
                  },
                  child: Center(
                    child: Container(
                      width: 22,
                      height: 2.5,
                      decoration: BoxDecoration(
                        color: color.withOpacity(0.55),
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ---------- Month View ----------

  Widget _buildMonthView(bool isDark) {
    final border = isDark ? TempoColors.slate800 : TempoColors.slate200;
    final textPrimary = isDark ? TempoColors.slate100 : TempoColors.slate800;
    final textMuted = isDark ? TempoColors.slate500 : TempoColors.slate400;
    final today = CalendarGridHelper.startOfDay(DateTime.now());

    final first = DateTime(_selectedDate.year, _selectedDate.month, 1);
    final startOffset = (first.weekday - DateTime.monday) % 7;
    final gridStart = DateTime(first.year, first.month, first.day - startOffset);

    return Column(
      children: [
        Container(
          height: 32,
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: border))),
          child: Row(
            children: [
              for (final d in const ['MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN'])
                Expanded(
                  child: Center(
                    child: Text(d, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: textMuted)),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: GridView.builder(
            itemCount: 42,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 7,
              childAspectRatio: 1.0,
            ),
            itemBuilder: (_, i) {
              final cellDate = DateTime(gridStart.year, gridStart.month, gridStart.day + i);
              final inMonth = cellDate.month == _selectedDate.month;
              final isToday = CalendarGridHelper.isSameDay(cellDate, today);
              final occs = CalendarGridHelper.occurrencesForDay(
                widget.service.events,
                cellDate,
                hiddenCategories: _hiddenCategories,
              );

              return InkWell(
                onTap: () => setState(() {
                  _selectedDate = cellDate;
                  _view = TempoView.day;
                }),
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: inMonth ? Colors.transparent : (isDark ? TempoColors.slate900.withOpacity(0.4) : TempoColors.slate50),
                    border: Border(right: BorderSide(color: border), bottom: BorderSide(color: border)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 22,
                        height: 22,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: isToday ? TempoColors.indigo600 : Colors.transparent,
                          shape: BoxShape.circle,
                        ),
                        child: Text(
                          '${cellDate.day}',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: isToday ? FontWeight.w700 : FontWeight.w500,
                            color: isToday ? Colors.white : (inMonth ? textPrimary : textMuted),
                          ),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Expanded(
                        child: ListView(
                          physics: const NeverScrollableScrollPhysics(),
                          children: [
                            for (final occ in occs.take(3))
                              Container(
                                margin: const EdgeInsets.only(bottom: 2),
                                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1.5),
                                decoration: BoxDecoration(
                                  color: TempoColors.forEvent(occ.event).withOpacity(isDark ? 0.28 : 0.14),
                                  borderRadius: BorderRadius.circular(4),
                                  border: Border(left: BorderSide(color: TempoColors.forEvent(occ.event), width: 2.5)),
                                ),
                                child: Text(
                                  occ.event.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w600, color: textPrimary),
                                ),
                              ),
                            if (occs.length > 3)
                              Text('+${occs.length - 3} more', style: TextStyle(fontSize: 9, color: textMuted)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  // ---------- Agenda View ----------

  Widget _buildAgendaView(bool isDark) {
    final evs = widget.service.events
        .where((e) => !_hiddenCategories.contains(e.category.trim().toLowerCase()))
        .toList()
      ..sort((a, b) => a.startAt.compareTo(b.startAt));

    if (evs.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.event_note_outlined, size: 42, color: isDark ? TempoColors.slate700 : TempoColors.slate300),
            const SizedBox(height: 10),
            Text('No events yet. Click + New to schedule.', style: TextStyle(color: isDark ? TempoColors.slate400 : TempoColors.slate500)),
          ],
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: evs.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (_, i) {
        final e = evs[i];
        final s = e.startAt.toLocal();
        final en = e.endAt.toLocal();
        final color = TempoColors.forEvent(e);
        final timeRange = '${DateFormat('EEE, MMM d').format(s)} · ${DateFormat.jm().format(s)}–${DateFormat.jm().format(en)}';
        return InkWell(
          onTap: () => _openEventDialog(existing: e),
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: isDark ? TempoColors.darkCard : Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: isDark ? TempoColors.slate800 : TempoColors.slate200),
            ),
            child: Row(
              children: [
                Container(
                  width: 4,
                  height: 36,
                  decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(4)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(e.title, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 2),
                      Text(
                        '$timeRange · ${TempoColorStore.instance.labelForCategory(e.category)}${e.recurrence != "none" ? " · ${e.recurrence[0].toUpperCase()}${e.recurrence.substring(1)}" : ""}${e.notes.isNotEmpty ? " · ${e.notes}" : ""}',
                        style: TextStyle(fontSize: 11.5, color: isDark ? TempoColors.slate400 : TempoColors.slate500),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.delete_outline, size: 18),
                  onPressed: () => _deleteEventWithUndo(e),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _deleteEventWithUndo(TempoEvent e) {
    final snapUid = widget.service.userId;
    unawaited(widget.service.deleteEvent(e));
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text('Deleted "${e.title}"'),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () {
            if (widget.service.userId == snapUid) {
              unawaited(widget.service.restoreEvent(e));
            }
          },
        ),
      ),
    );
  }

  // ---------- Focus Timer Studio ----------

  Widget _buildFocusStudio(bool isDark) {
    final progress = _pomoTotalSecs > 0 ? (1 - (_secondsLeft / _pomoTotalSecs)).clamp(0.0, 1.0) : 0.0;
    final border = isDark ? TempoColors.slate800 : TempoColors.slate200;
    final surface = isDark ? TempoColors.darkCard : Colors.white;
    final logs = widget.service.focusLogs.take(8).toList();

    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
            children: [
              Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: surface,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: border),
                ),
                child: Column(
                  children: [
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final mins in const [15, 25, 45, 60])
                          ChoiceChip(
                            label: Text('${mins}m'),
                            selected: _pomoTotalSecs == mins * 60,
                            onSelected: (_) => _setFocusPreset(mins),
                          ),
                        ActionChip(
                          avatar: const Icon(Icons.edit_outlined, size: 14),
                          label: Text(
                            const [15, 25, 45, 60].contains(_pomoTotalSecs ~/ 60)
                                ? 'Custom'
                                : '${_pomoTotalSecs ~/ 60}m',
                          ),
                          onPressed: () async {
                            final custom = await showCustomNumberDialog(
                              context,
                              title: 'Custom Focus Duration',
                              fieldLabel: 'Minutes',
                              initialValue: (_pomoTotalSecs ~/ 60).clamp(1, 240),
                              minValue: 1,
                              maxValue: 240,
                              hintText: 'e.g. 20, 35, 90',
                            );
                            if (custom != null && mounted) _setFocusPreset(custom);
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 22),
                    SizedBox(
                      width: 210,
                      height: 210,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          SizedBox(
                            width: 210,
                            height: 210,
                            child: CircularProgressIndicator(
                              value: progress,
                              strokeWidth: 10,
                              strokeCap: StrokeCap.round,
                              backgroundColor: isDark ? TempoColors.slate800 : TempoColors.slate100,
                              valueColor: AlwaysStoppedAnimation(_running ? TempoColors.rose500 : TempoColors.indigo600),
                            ),
                          ),
                          Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _formatTimer(_secondsLeft),
                                style: const TextStyle(
                                  fontSize: 44,
                                  fontWeight: FontWeight.w800,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                              Text(
                                _running ? 'Focusing...' : 'Ready',
                                style: TextStyle(fontSize: 12, color: isDark ? TempoColors.slate400 : TempoColors.slate500),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    TextField(
                      controller: _focusTitle,
                      textAlign: TextAlign.center,
                      decoration: InputDecoration(
                        labelText: 'Session Goal',
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 10,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          onPressed: _toggleTimer,
                          icon: Icon(_running ? Icons.pause : Icons.play_arrow),
                          label: Text(_running ? 'Pause' : 'Start'),
                          style: FilledButton.styleFrom(
                            backgroundColor: TempoColors.indigo600,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                        OutlinedButton.icon(
                          onPressed: _resetTimer,
                          icon: const Icon(Icons.refresh, size: 18),
                          label: const Text('Reset'),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (logs.isNotEmpty) ...[
                const SizedBox(height: 20),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text('Recent Focus Sessions', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: isDark ? TempoColors.slate200 : TempoColors.slate800)),
                ),
                const SizedBox(height: 8),
                for (final l in logs)
                  Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: surface,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: border),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.bolt, size: 16, color: TempoColors.emerald500),
                        const SizedBox(width: 8),
                        Expanded(child: Text(l.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600))),
                        const SizedBox(width: 8),
                        Text('${l.minutes}m · ${formatYmd(l.loggedDate)}', style: TextStyle(fontSize: 11, color: isDark ? TempoColors.slate400 : TempoColors.slate500)),
                      ],
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  // ---------- Reports & Insights View ----------

  Widget _buildReportsView(bool isDark) {
    final allReports = widget.service.allReports;
    final doneTasks = widget.service.tasks.where((t) => t.done).length;
    final totalTasks = widget.service.tasks.length;
    final totalFocusMins = widget.service.focusLogs.fold<int>(0, (acc, f) => acc + f.minutes);

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            _kpiCard('Scheduled Events', '${widget.service.events.length}', TempoColors.indigo600, isDark),
            _kpiCard('Focus Logged', '${(totalFocusMins / 60).toStringAsFixed(1)}h', TempoColors.emerald500, isDark),
            _kpiCard('Tasks Done', '$doneTasks / $totalTasks', TempoColors.violet500, isDark),
            _kpiCard('Custom Reports', '${widget.service.customReports.length}', TempoColors.sky500, isDark),
          ],
        ),
        const SizedBox(height: 16),
        for (final cfg in allReports) _buildReportCard(cfg, isDark, isCustom: !cfg.isBuiltIn),
      ],
    );
  }

  Widget _kpiCard(String label, String value, Color accent, bool isDark) {
    return Container(
      width: 170,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? TempoColors.darkCard : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: isDark ? TempoColors.slate800 : TempoColors.slate200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: isDark ? TempoColors.slate400 : TempoColors.slate500)),
          const SizedBox(height: 4),
          Text(value, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: accent)),
        ],
      ),
    );
  }

  Widget _buildReportCard(ReportConfig cfg, bool isDark, {required bool isCustom}) {
    final rows = ReportEngine.compute(
      cfg,
      widget.service.events,
      widget.service.tasks,
      widget.service.focusLogs,
    );
    final maxY = rows.isEmpty ? 1.0 : rows.map((r) => r.value).reduce(math.max);
    final safeMaxY = maxY <= 0 ? 1.0 : maxY * 1.25;

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isDark ? TempoColors.darkCard : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: isDark ? TempoColors.slate800 : TempoColors.slate200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(cfg.title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700))),
              if (isCustom)
                IconButton(
                  icon: const Icon(Icons.delete_outline, size: 18),
                  onPressed: () => unawaited(widget.service.deleteReport(cfg)),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (rows.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text('No data in this range yet.', style: TextStyle(fontSize: 12, color: isDark ? TempoColors.slate400 : TempoColors.slate500)),
            )
          else
            SizedBox(
              height: 180,
              child: BarChart(
                BarChartData(
                  maxY: safeMaxY,
                  gridData: FlGridData(
                    show: true,
                    drawVerticalLine: false,
                    getDrawingHorizontalLine: (_) => FlLine(
                      color: isDark ? TempoColors.slate800 : TempoColors.slate100,
                      strokeWidth: 1,
                    ),
                  ),
                  borderData: FlBorderData(show: false),
                  titlesData: FlTitlesData(
                    topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                    rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 34,
                        getTitlesWidget: (v, _) => Text(
                          v.toStringAsFixed(v == v.roundToDouble() ? 0 : 1),
                          style: TextStyle(fontSize: 10, color: isDark ? TempoColors.slate400 : TempoColors.slate500),
                        ),
                      ),
                    ),
                    bottomTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        getTitlesWidget: (v, _) {
                          final idx = v.toInt();
                          if (idx < 0 || idx >= rows.length) return const SizedBox.shrink();
                          return Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text(
                              rows[idx].label,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: isDark ? TempoColors.slate300 : TempoColors.slate600),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                  barGroups: [
                    for (int i = 0; i < rows.length; i++)
                      BarChartGroupData(
                        x: i,
                        barRods: [
                          BarChartRodData(
                            toY: rows[i].value,
                            width: 18,
                            borderRadius: const BorderRadius.vertical(top: Radius.circular(6)),
                            color: TempoColors.forCategory(rows[i].label),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ---------- Mobile Bottom Bar ----------

  Widget _buildMobileBottomBar(bool isDark, Color surface, Color border) {
    final idx = switch (_view) {
      TempoView.week || TempoView.threeDay || TempoView.day || TempoView.month || TempoView.agenda => 0,
      TempoView.focus => 1,
      TempoView.reports => 2,
    };

    return Container(
      decoration: BoxDecoration(
        color: surface,
        border: Border(top: BorderSide(color: border)),
      ),
      child: NavigationBar(
        height: 60,
        backgroundColor: surface,
        selectedIndex: idx,
        onDestinationSelected: (i) {
          if (i == 0) {
            setState(() => _view = TempoView.threeDay);
          } else if (i == 1) {
            setState(() => _view = TempoView.focus);
          } else if (i == 2) {
            setState(() => _view = TempoView.reports);
          } else if (i == 3) {
            _scaffoldKey.currentState?.openDrawer();
          }
        },
        destinations: const [
          NavigationDestination(icon: Icon(Icons.calendar_view_week_outlined), selectedIcon: Icon(Icons.calendar_view_week), label: 'Calendar'),
          NavigationDestination(icon: Icon(Icons.timer_outlined), selectedIcon: Icon(Icons.timer), label: 'Focus'),
          NavigationDestination(icon: Icon(Icons.bar_chart_outlined), selectedIcon: Icon(Icons.bar_chart), label: 'Reports'),
          NavigationDestination(icon: Icon(Icons.checklist_outlined), selectedIcon: Icon(Icons.checklist), label: 'Tasks'),
        ],
      ),
    );
  }

  // ---------- Cloud Sync & AI Token Modal (opened from top-bar Cloud icon) ----------

  Future<void> _openSyncModal() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460, maxHeight: 620),
          child: AnimatedBuilder(
            animation: widget.service,
            builder: (_, __) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 12, 10),
                  child: Row(
                    children: [
                      const Icon(Icons.cloud_outlined, size: 20, color: TempoColors.indigo500),
                      const SizedBox(width: 8),
                      const Expanded(child: Text('Cloud Sync & AI Assistant', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700))),
                      IconButton(icon: const Icon(Icons.close, size: 18), onPressed: () => Navigator.pop(ctx)),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Flexible(child: _buildSettingsList(dialogCtx: ctx)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSettingsList({required BuildContext dialogCtx}) {
    final cs = Theme.of(context).colorScheme;
    final signedIn = widget.service.isSignedIn;
    final email = widget.service.userEmail;
    final pending = widget.service.pendingOutboxCount;
    final aiUrl = tempoAiEndpointUrl;

    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.all(14),
      children: [
        ListTile(
          leading: Icon(Icons.verified_user, color: cs.primary),
          title: Text(signedIn ? 'Signed in: ${email ?? "Account"}' : 'Offline Mode (Local Only)', style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
          subtitle: Text(
            signedIn
                ? (widget.service.realtimeConnected
                    ? 'Realtime WebSocket sync active · RLS isolated'
                    : 'Reconnecting realtime sync...${pending > 0 ? " ($pending queued)" : ""}')
                : 'Sign in to sync across Android & Linux',
            style: const TextStyle(fontSize: 12),
          ),
        ),
        if (!signedIn && widget.service.onlineEnabled && widget.onRequestSignIn != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: FilledButton.icon(
              onPressed: () {
                Navigator.pop(dialogCtx);
                widget.onRequestSignIn!();
              },
              icon: const Icon(Icons.login),
              label: const Text('Sign In to Sync'),
            ),
          ),
        if (widget.service.lastError != null)
          Card(
            color: cs.errorContainer,
            child: ListTile(
              title: Text(widget.service.lastError!, style: TextStyle(color: cs.onErrorContainer, fontSize: 12)),
              trailing: IconButton(icon: Icon(Icons.close, color: cs.onErrorContainer, size: 18), onPressed: widget.service.clearError),
            ),
          ),
        if (signedIn)
          ListTile(
            leading: const Icon(Icons.sync),
            title: Text(widget.service.syncing ? 'Syncing...' : (pending > 0 ? 'Sync Now ($pending pending)' : 'Sync Now')),
            onTap: widget.service.syncing ? null : () => unawaited(widget.service.refreshNow()),
          ),
        const Divider(),
        ListTile(
          leading: const Icon(Icons.notifications_active_outlined),
          title: const Text('Test Native Notification'),
          onTap: () => NotificationService.instance.showNow(title: 'Tempo Calendar', body: 'Native OS notifications are working!'),
        ),
        if (Platform.isAndroid)
          ListTile(
            leading: const Icon(Icons.alarm),
            title: const Text('Enable Exact Alarm Reminders'),
            subtitle: const Text('Grant exact alarm permission for on-time alerts'),
            onTap: () => NotificationService.instance.requestExactAlarmsPermission(),
          ),
        if (aiUrl.isNotEmpty)
          ListTile(
            leading: const Icon(Icons.link),
            title: const Text('Copy AI Endpoint URL'),
            subtitle: Text(aiUrl, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11)),
            onTap: () async {
              await Clipboard.setData(ClipboardData(text: aiUrl));
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied tempo-ai endpoint URL')));
            },
          ),
        ListTile(
          leading: const Icon(Icons.smart_toy_outlined, color: TempoColors.indigo500),
          title: const Text('Copy AI Assistant Guide'),
          subtitle: const Text('Ready-to-paste command prompt for Gemini, ChatGPT, Claude, or CLI'),
          onTap: () async {
            final guide = _buildAiAssistantGuide(endpointUrl: aiUrl);
            await Clipboard.setData(ClipboardData(text: guide));
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Copied AI Assistant Command Guide to clipboard')),
            );
          },
        ),
        ListTile(
          leading: const Icon(Icons.terminal, color: TempoColors.emerald500),
          title: const Text('Copy Read-All CLI Command'),
          subtitle: const Text('Run in terminal to fetch all tasks, events & free slots for AI'),
          onTap: () async {
            final url = aiUrl.isNotEmpty ? aiUrl : 'https://<YOUR_PROJECT_REF>.supabase.co/functions/v1/tempo-ai';
            final cmd = "curl -sS -X POST '$url' -H 'Authorization: Bearer \$TEMPO_TOKEN' -H 'Content-Type: application/json' -d '{\"action\":\"read_all\",\"days\":7}'";
            await Clipboard.setData(ClipboardData(text: cmd));
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Copied read_all curl command (set TEMPO_TOKEN first)')),
            );
          },
        ),
        ListTile(
          leading: const Icon(Icons.content_copy_outlined, color: TempoColors.violet500),
          title: const Text('Copy Schedule & Tasks for AI'),
          subtitle: const Text('Exports all open tasks, 7-day events & free slots (works offline)'),
          onTap: () async {
            final snap = ScheduleAnalyzer.buildAiPlanningSnapshot(
              events: widget.service.events,
              tasks: widget.service.tasks,
              now: DateTime.now(),
              days: 7,
            );
            await Clipboard.setData(ClipboardData(text: snap));
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Copied full AI planning snapshot to clipboard')),
            );
          },
        ),
        ListTile(
          leading: const Icon(Icons.insights_outlined, color: TempoColors.indigo500),
          title: const Text('Analyze Schedule & Free Slots'),
          subtitle: const Text('Deep-work ratio, conflicts, free windows & task auto-pack'),
          onTap: () {
            Navigator.pop(dialogCtx);
            unawaited(_openScheduleAnalyzerDialog());
          },
        ),
        if (signedIn)
          ListTile(
            leading: const Icon(Icons.key),
            title: Text(_generatingToken ? 'Generating token...' : 'Generate AI Assistant Token'),
            subtitle: const Text('Scoped & expiring token for Gemini or CLI'),
            onTap: _generatingToken ? null : _openCreateTokenDialog,
          ),
        if (signedIn)
          ListTile(
            leading: const Icon(Icons.vpn_key_outlined),
            title: const Text('Manage Active AI Tokens'),
            subtitle: const Text('Inspect scopes, expiry, or revoke individual tokens'),
            onTap: _openManageTokensDialog,
          ),
        if (signedIn)
          ListTile(
            leading: Icon(Icons.block, color: cs.error),
            title: Text(_revokingTokens ? 'Revoking tokens...' : 'Revoke All AI Tokens'),
            onTap: _revokingTokens
                ? null
                : () async {
                    final confirm = await showDialog<bool>(
                      context: context,
                      builder: (c) => AlertDialog(
                        title: const Text('Revoke all AI tokens?'),
                        content: const Text('Any assistant using your existing Tempo AI tokens will immediately lose access.'),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Revoke All')),
                        ],
                      ),
                    );
                    if (confirm != true || !mounted || !widget.service.isSignedIn) return;
                    setState(() => _revokingTokens = true);
                    try {
                      await widget.service.revokeAllAiTokens();
                      if (!mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('All AI tokens revoked.')));
                    } catch (e) {
                      if (!mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Revoke failed: $e')));
                    } finally {
                      if (mounted) setState(() => _revokingTokens = false);
                    }
                  },
          ),
        ListTile(
          leading: const Icon(Icons.notifications_active_outlined, color: TempoColors.indigo500),
          title: const Text('Test Reminder Notification'),
          subtitle: const Text('Send a sample calendar notification right now'),
          onTap: () async {
            await NotificationService.instance.showNow(
              title: 'Tempo Reminder Test',
              body: 'Event reminders are working (default 30 min before).',
              asAlarm: false,
            );
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Test notification sent')));
          },
        ),
        ListTile(
          leading: const Icon(Icons.alarm, color: TempoColors.rose500),
          title: const Text('Test Alarm Alert'),
          subtitle: const Text('Send a high-priority full-screen Alarm alert now'),
          onTap: () async {
            await NotificationService.instance.showNow(
              title: 'ALARM: Tempo Alarm Test',
              body: 'High-priority alarm channel is active!',
              asAlarm: true,
            );
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Test alarm alert triggered')));
          },
        ),
        ListTile(
          leading: const Icon(Icons.calendar_today_outlined, color: TempoColors.indigo500),
          title: const Text('Export Calendar (.ics)'),
          subtitle: const Text('Copy RFC 5545 iCalendar (events + focus logs)'),
          onTap: () async {
            Navigator.pop(dialogCtx);
            await _exportIcsToClipboard();
          },
        ),
        ListTile(
          leading: const Icon(Icons.nights_stay_outlined, color: TempoColors.violet500),
          title: const Text('Daily Review & Shutdown'),
          subtitle: const Text('Planned vs. focused, Markdown summary & task rollover'),
          onTap: () {
            Navigator.pop(dialogCtx);
            unawaited(_openDailyReviewDialog());
          },
        ),
        if (signedIn)
          ListTile(
            leading: Icon(Icons.logout, color: cs.error),
            title: const Text('Sign Out'),
            onTap: () async {
              ScaffoldMessenger.of(context).clearSnackBars();
              try {
                final ok = await widget.service.signOut();
                if (!ok && mounted) {
                  final force = await showDialog<bool>(
                    context: context,
                    builder: (c) => AlertDialog(
                      title: const Text('Unsynced changes remaining'),
                      content: Text('${widget.service.pendingOutboxCount} change(s) could not be uploaded yet. Signing out now will discard them.'),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Discard & Sign Out')),
                      ],
                    ),
                  );
                  if (force == true && mounted) {
                    await widget.service.signOut(force: true);
                  }
                }
                if (dialogCtx.mounted && !widget.service.isSignedIn) {
                  Navigator.pop(dialogCtx);
                }
              } catch (e) {
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Sign-out error: $e')));
              }
            },
          ),
      ],
    );
  }

  // ---------- AI Token Dialogs ----------

  Future<void> _openCreateTokenDialog() async {
    final labelCtrl = TextEditingController(text: 'Gemini Assistant');
    bool scopeRead = true;
    bool scopeWrite = true;
    bool scopeDelete = false;
    int expiryDays = 90;

    final config = await showDialog<({String label, List<String> scopes, int days})>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Generate AI Token'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(controller: labelCtrl, decoration: const InputDecoration(labelText: 'Token Label')),
                const SizedBox(height: 8),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Read events, tasks & logs'),
                  value: scopeRead,
                  onChanged: (v) => setLocal(() => scopeRead = v ?? true),
                ),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Write (add/toggle/log)'),
                  value: scopeWrite,
                  onChanged: (v) => setLocal(() => scopeWrite = v ?? false),
                ),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Delete events & tasks'),
                  value: scopeDelete,
                  onChanged: (v) => setLocal(() => scopeDelete = v ?? false),
                ),
                DropdownButtonFormField<int>(
                  value: expiryDays,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Expires In'),
                  items: const [
                    DropdownMenuItem(value: 30, child: Text('30 days')),
                    DropdownMenuItem(value: 90, child: Text('90 days')),
                    DropdownMenuItem(value: 180, child: Text('180 days')),
                    DropdownMenuItem(value: 365, child: Text('365 days')),
                  ],
                  onChanged: (v) => setLocal(() => expiryDays = v ?? 90),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                final scopes = <String>[
                  if (scopeRead) 'read',
                  if (scopeWrite) 'write',
                  if (scopeDelete) 'delete',
                ];
                if (scopes.isEmpty) return;
                final lbl = labelCtrl.text.trim().isEmpty ? 'Gemini Assistant' : labelCtrl.text.trim();
                Navigator.pop(ctx, (label: lbl, scopes: scopes, days: expiryDays));
              },
              child: const Text('Generate'),
            ),
          ],
        ),
      ),
    );
    labelCtrl.dispose();
    if (config == null || !mounted || !widget.service.isSignedIn) return;

    setState(() => _generatingToken = true);
    try {
      final token = await widget.service.generateAiToken(
        label: config.label,
        scopes: config.scopes,
        expiresInDays: config.days,
      );
      if (!mounted) return;
      if (token == null || token.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not generate token: empty response')),
        );
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Personal AI Token'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Copy this token now—it will not be shown again.'),
              const SizedBox(height: 10),
              SelectableText(token, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: token));
                if (!ctx.mounted) return;
                ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content: Text('Token copied')));
              },
              child: const Text('Copy Token'),
            ),
            TextButton(
              onPressed: () async {
                final guide = _buildAiAssistantGuide(
                  endpointUrl: tempoAiEndpointUrl,
                  token: token,
                );
                await Clipboard.setData(ClipboardData(text: guide));
                if (!ctx.mounted) return;
                ScaffoldMessenger.of(ctx).showSnackBar(
                  const SnackBar(content: Text('Copied full AI Guide with token embedded')),
                );
              },
              child: const Text('Copy Guide + Token'),
            ),
            FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done')),
          ],
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not generate token: $e')));
    } finally {
      if (mounted) setState(() => _generatingToken = false);
    }
  }



  Future<void> _openScheduleAnalyzerDialog() async {
    final now = DateTime.now();
    final analysis = ScheduleAnalyzer.analyzeRange(
      events: widget.service.events,
      startDay: _selectedDate,
      days: 7,
      hiddenCategories: _hiddenCategories,
    );
    final openTasks = widget.service.tasks.where((t) => !t.done).toList()
      ..sort((a, b) {
        if (a.mit != b.mit) return a.mit ? -1 : 1;
        return a.priority.compareTo(b.priority);
      });
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final muted = isDark ? TempoColors.slate400 : TempoColors.slate500;
    final sortedCats = analysis.minutesByCategory.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final maxCatMins = sortedCats.isEmpty ? 1 : sortedCats.first.value.clamp(1, 100000);

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.insights_outlined, color: TempoColors.indigo500, size: 20),
            SizedBox(width: 8),
            Expanded(child: Text('Schedule Analyzer (7 Days)', overflow: TextOverflow.ellipsis)),
          ],
        ),
        content: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 460,
            maxHeight: MediaQuery.sizeOf(context).height * 0.68,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _analyzerKpi('Scheduled', '${(analysis.totalScheduledMinutes / 60).toStringAsFixed(1)}h', TempoColors.indigo500, isDark),
                    _analyzerKpi('Free (8a-10p)', '${(analysis.totalFreeMinutes / 60).toStringAsFixed(1)}h', TempoColors.emerald500, isDark),
                    _analyzerKpi('Deep Work', '${analysis.deepWorkPercent}%', TempoColors.violet500, isDark),
                    _analyzerKpi('Conflicts', '${analysis.conflicts.length}', analysis.conflicts.isEmpty ? TempoColors.emerald500 : TempoColors.rose500, isDark),
                  ],
                ),
                const SizedBox(height: 12),
                if (analysis.longestFreeSlotToday != null) ...[
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: TempoColors.emerald500.withOpacity(isDark ? 0.14 : 0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: TempoColors.emerald500.withOpacity(0.35)),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.event_available, size: 18, color: TempoColors.emerald500),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Longest Free Window Today', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                              Text(
                                '${DateFormat.jm().format(analysis.longestFreeSlotToday!.start)} – ${DateFormat.jm().format(analysis.longestFreeSlotToday!.end)} (${analysis.longestFreeSlotToday!.durationLabel})',
                                style: TextStyle(fontSize: 12, color: muted),
                              ),
                            ],
                          ),
                        ),
                        TextButton(
                          onPressed: () {
                            final sl = analysis.longestFreeSlotToday!;
                            Navigator.pop(ctx);
                            _openEventDialog(initialStart: sl.start, initialEnd: sl.end);
                          },
                          child: const Text('Book'),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                if (analysis.conflicts.isNotEmpty) ...[
                  const Text('Overlapping Conflicts', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: TempoColors.rose500)),
                  const SizedBox(height: 4),
                  for (final c in analysis.conflicts.take(4))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        '• ${DateFormat('EEE, MMM d').format(c.day)}: "${c.first.title}" & "${c.second.title}" (${c.overlapMinutes}m overlap)',
                        style: const TextStyle(fontSize: 11.5),
                      ),
                    ),
                  const SizedBox(height: 10),
                ],
                if (analysis.overloadedDays.isNotEmpty || analysis.backToBackChains > 0) ...[
                  Text(
                    'Pacing Alerts: ${analysis.overloadedDays.length} day(s) >8h · ${analysis.backToBackChains} back-to-back transition(s)',
                    style: const TextStyle(fontSize: 11.5, color: TempoColors.amber500, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 10),
                ],
                if (sortedCats.isNotEmpty) ...[
                  Text('Time by Category', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: muted)),
                  const SizedBox(height: 6),
                  for (final entry in sortedCats.take(6)) ...[
                    Row(
                      children: [
                        SizedBox(
                          width: 82,
                          child: Text(
                            TempoColorStore.instance.labelForCategory(entry.key),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11.5),
                          ),
                        ),
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                              value: entry.value / maxCatMins,
                              minHeight: 8,
                              color: TempoColorStore.instance.colorForCategory(entry.key),
                              backgroundColor: isDark ? TempoColors.slate800 : TempoColors.slate200,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text('${(entry.value / 60).toStringAsFixed(1)}h', style: TextStyle(fontSize: 11, color: muted)),
                      ],
                    ),
                    const SizedBox(height: 5),
                  ],
                  const SizedBox(height: 10),
                ],
                if (openTasks.isNotEmpty) ...[
                  Text('Quick-Schedule Open Tasks into Free Slots', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: muted)),
                  const SizedBox(height: 6),
                  for (final t in openTasks.take(5))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${t.priority} · ${t.title} (${t.durationMins}m)',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                          TextButton(
                            onPressed: () async {
                              final slotStart = widget.service.findNextFreeSlot(_selectedDate, durationMins: t.durationMins);
                              await widget.service.addEvent(
                                title: t.title,
                                startLocal: slotStart,
                                endLocal: slotStart.add(Duration(minutes: t.durationMins)),
                                category: t.category,
                              );
                              if (!ctx.mounted) return;
                              Navigator.pop(ctx);
                              if (!mounted) return;
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('Scheduled "${t.title}" at ${DateFormat('EEE h:mm a').format(slotStart)}')),
                              );
                            },
                            child: const Text('Schedule'),
                          ),
                        ],
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton.icon(
            icon: const Icon(Icons.copy, size: 15),
            label: const Text('Copy for AI'),
            onPressed: () async {
              final snap = ScheduleAnalyzer.buildAiPlanningSnapshot(
                events: widget.service.events,
                tasks: widget.service.tasks,
                now: now,
                days: 7,
              );
              await Clipboard.setData(ClipboardData(text: snap));
              if (!ctx.mounted) return;
              ScaffoldMessenger.of(ctx).showSnackBar(
                const SnackBar(content: Text('Copied 7-day schedule, tasks & free slots for AI')),
              );
            },
          ),
          FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        ],
      ),
    );
  }

  Widget _analyzerKpi(String label, String value, Color accent, bool isDark) {
    return Container(
      width: 96,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
      decoration: BoxDecoration(
        color: accent.withOpacity(isDark ? 0.14 : 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: accent.withOpacity(0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(value, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: accent)),
          Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10.5, color: isDark ? TempoColors.slate400 : TempoColors.slate600)),
        ],
      ),
    );
  }

  String _buildAiAssistantGuide({required String endpointUrl, String? token}) {
    final tok = (token != null && token.isNotEmpty) ? token : '<PASTE_YOUR_TEMPO_AI_TOKEN>';
    final url = endpointUrl.isNotEmpty ? endpointUrl : 'https://<YOUR_PROJECT_REF>.supabase.co/functions/v1/tempo-ai';
    return '''You have access to my Tempo Calendar (v4.3.0) via HTTP.

Endpoint: $url
Headers:
  Authorization: Bearer $tok
  Content-Type: application/json

Quick Discovery:
- Send POST {"action": "help"} anytime to get the live JSON schema of all 30 actions.
- Send GET ?limit=100&offset=0 for a full snapshot (events, tasks, focus logs, categories, reports, preferences).

Common POST Actions:
- Events: list_events, search_events, get_event, add_event, bulk_add_events, update_event, reschedule_event, split_event, delete_event
  add_event / update_event fields: title, start_at (ISO), end_at (ISO), tz (IANA), category (slug), color_hex (#RRGGBB or null), location, notes, recurrence (none|daily|weekly|weekdays|monthly), reminder_mins (0..10080 or null, default 30), reminder_mode (notification|alarm), is_all_day (bool), completed (bool)
- Tasks: list_tasks, add_task, update_task, toggle_task, delete_task
  add_task fields: title, priority (P1..P4), duration_mins (5..480), category, recurrence (none|daily|weekly), mit (bool), notes
- Focus: list_focus_logs, log_focus, delete_focus_log
- Custom Categories & Colors: list_categories, upsert_category ({id, label, color_hex}), delete_category
- Reports & Preferences: list_reports, create_report, delete_report, get_preferences, update_preferences
- Planning & Bulk Sync: find_free_slots ({date, duration_mins, buffer_mins}), daily_summary ({date}), read_all ({days: 7}), apply_schedule_plan ({add_events, update_events, add_tasks, update_tasks, delete_event_ids, delete_task_ids})''';
  }

  Future<void> _openManageTokensDialog() async {
    bool started = false;
    bool isLoading = true;
    String? loadErr;
    List<AiTokenInfo> tokens = const [];
    final revokingIds = <String>{};

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          if (!started) {
            started = true;
            widget.service.listAiTokens().then((list) {
              if (!ctx.mounted) return;
              setLocal(() {
                tokens = list;
                isLoading = false;
              });
            }).catchError((Object e) {
              if (!ctx.mounted) return;
              setLocal(() {
                loadErr = 'Could not load tokens: $e';
                isLoading = false;
              });
            });
          }
          return AlertDialog(
            title: const Text('Active AI Tokens'),
            content: SizedBox(
              width: 360,
              child: isLoading
                  ? const Padding(padding: EdgeInsets.symmetric(vertical: 20), child: Center(child: CircularProgressIndicator()))
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (loadErr != null)
                          Text(loadErr!, style: TextStyle(color: Theme.of(ctx).colorScheme.error, fontSize: 12)),
                        if (tokens.isEmpty && loadErr == null)
                          const Text('No active AI tokens.')
                        else if (tokens.isNotEmpty)
                          Flexible(
                            child: ListView.separated(
                              shrinkWrap: true,
                              itemCount: tokens.length,
                              separatorBuilder: (_, __) => const Divider(height: 1),
                              itemBuilder: (_, idx) {
                                final tok = tokens[idx];
                                final exp = tok.expiresAt != null ? DateFormat.yMMMd().format(tok.expiresAt!.toLocal()) : 'Never';
                                final busy = revokingIds.contains(tok.id);
                                return ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  title: Text(tok.label, style: const TextStyle(fontWeight: FontWeight.w600)),
                                  subtitle: Text('${tok.scopes.join(', ')} · ${tok.isExpired ? "Expired" : "Expires $exp"}', style: const TextStyle(fontSize: 12)),
                                  trailing: TextButton(
                                    onPressed: busy
                                        ? null
                                        : () async {
                                            setLocal(() => revokingIds.add(tok.id));
                                            try {
                                              await widget.service.revokeAiToken(tok.id);
                                              if (!ctx.mounted) return;
                                              setLocal(() {
                                                revokingIds.remove(tok.id);
                                                tokens = tokens.where((x) => x.id != tok.id).toList();
                                              });
                                            } catch (e) {
                                              if (!ctx.mounted) return;
                                              setLocal(() {
                                                revokingIds.remove(tok.id);
                                                loadErr = 'Revoke failed: $e';
                                              });
                                            }
                                          },
                                    child: Text(busy ? '...' : 'Revoke'),
                                  ),
                                );
                              },
                            ),
                          ),
                      ],
                    ),
            ),
            actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
          );
        },
      ),
    );
  }

  // ---------- Quick Search & Custom Color Helpers ----------

  Future<Color?> _pickCustomColorDialog(Color initial, String title) {
    return showDialog<Color>(
      context: context,
      builder: (_) => _CustomColorPickerDialog(initialColor: initial, title: title),
    );
  }

  Future<void> _openQuickSearch() async {
    if (_searchOpen) return;
    _searchOpen = true;
    QuickSearchResult? res;
    try {
      res = await showDialog<QuickSearchResult>(
        context: context,
        builder: (_) => TempoQuickSearchDialog(
          events: widget.service.events,
          tasks: widget.service.tasks,
        ),
      );
    } finally {
      _searchOpen = false;
    }
    if (res == null || !mounted) return;
    final wide = MediaQuery.sizeOf(context).width >= 900;
    if (res.event != null) {
      final ev = res.event!;
      setState(() {
        _selectedDate = CalendarGridHelper.startOfDay(ev.startAt.toLocal());
        _miniMonth = DateTime(_selectedDate.year, _selectedDate.month, 1);
        if (_view == TempoView.focus || _view == TempoView.reports) {
          _view = wide ? TempoView.week : TempoView.threeDay;
        }
        if (wide) _inspectedEventId = ev.id;
      });
      if (!wide) unawaited(_openEventDialog(existing: ev));
    } else if (res.task != null) {
      unawaited(_openTaskDialog(existing: res.task!));
    } else if (res.action == 'new_event') {
      final st = _smartDefaultStart();
      unawaited(_openEventDialog(initialStart: st, initialEnd: st.add(Duration(minutes: _defaultDurationMins))));
    } else if (res.action == 'review') {
      unawaited(_openDailyReviewDialog());
    } else if (res.action == 'export_ics') {
      unawaited(_exportIcsToClipboard());
    } else if (res.action == 'today') {
      _goToday();
    } else if (res.action == 'focus') {
      setState(() => _view = TempoView.focus);
    } else if (res.action == 'colors') {
      unawaited(_openCategoryColorManager());
    } else if (res.action == 'theme') {
      widget.onToggleTheme?.call();
    }
  }

  Future<void> _exportIcsToClipboard() async {
    final ics = TempoIcsCodec.exportCalendar(
      events: widget.service.events,
      focusLogs: widget.service.focusLogs,
      includeFocusLogs: true,
    );
    await Clipboard.setData(ClipboardData(text: ics));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Copied RFC 5545 .ics (${widget.service.events.length} events + ${widget.service.focusLogs.length} focus logs) to clipboard',
        ),
      ),
    );
  }

  Future<void> _openDailyReviewDialog() async {
    final today = CalendarGridHelper.startOfDay(DateTime.now());
    final todayOccs = CalendarGridHelper.occurrencesForDay(widget.service.events, today);
    final plannedMins = todayOccs.fold<int>(0, (acc, o) => acc + (o.durationHours * 60).round());
    final focusedMins = widget.service.focusLogs
        .where((l) => CalendarGridHelper.isSameDay(l.loggedDate, today))
        .fold<int>(0, (acc, l) => acc + l.minutes);
    final completedTasks = widget.service.tasks.where((t) => t.done).toList();
    final pendingTasks = widget.service.tasks.where((t) => !t.done).toList();
    final dateStr = DateFormat('EEE, MMM d, yyyy').format(today);

    final mdBuf = StringBuffer()
      ..writeln('# Daily Review — $dateStr')
      ..writeln('')
      ..writeln('- **Planned:** ${(plannedMins / 60).toStringAsFixed(1)}h (${todayOccs.length} blocks)')
      ..writeln('- **Focused:** ${(focusedMins / 60).toStringAsFixed(1)}h ($focusedMins min)')
      ..writeln('- **Tasks:** ${completedTasks.length} done / ${pendingTasks.length} pending')
      ..writeln('')
      ..writeln('## Completed')
      ..writeln(completedTasks.isEmpty ? '- (none)' : completedTasks.map((t) => '- [x] ${t.title}').join('\n'))
      ..writeln('')
      ..writeln('## Rollover / Next')
      ..writeln(pendingTasks.isEmpty ? '- (all clear)' : pendingTasks.map((t) => '- [ ] [${t.priority}] ${t.title} (${t.durationMins}m)').join('\n'));

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            const Icon(Icons.nights_stay_outlined, color: TempoColors.violet500, size: 22),
            const SizedBox(width: 8),
            Expanded(child: Text('Daily Review · ${DateFormat('MMM d').format(today)}')),
          ],
        ),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: _reviewStatTile('Planned', '${(plannedMins / 60).toStringAsFixed(1)}h', TempoColors.indigo600),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _reviewStatTile('Focused', '${(focusedMins / 60).toStringAsFixed(1)}h', TempoColors.emerald500),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _reviewStatTile('Tasks', '${completedTasks.length}/${completedTasks.length + pendingTasks.length}', TempoColors.violet500),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  'Unfinished Tasks (${pendingTasks.length})',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                if (pendingTasks.isEmpty)
                  const Text('All tasks complete! Great wrap-up.', style: TextStyle(fontSize: 12, color: TempoColors.emerald500))
                else
                  for (final t in pendingTasks.take(6))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Row(
                        children: [
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(color: TempoColors.forPriority(t.priority), shape: BoxShape.circle),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                          ),
                          Text('${t.durationMins}m', style: const TextStyle(fontSize: 11, color: TempoColors.slate400)),
                        ],
                      ),
                    ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () async {
              final messenger = ScaffoldMessenger.of(ctx);
              await Clipboard.setData(ClipboardData(text: mdBuf.toString()));
              if (ctx.mounted) {
                messenger.showSnackBar(const SnackBar(content: Text('Daily review Markdown copied')));
              }
            },
            icon: const Icon(Icons.copy, size: 15),
            label: const Text('Copy Markdown'),
          ),
          if (pendingTasks.isNotEmpty)
            FilledButton.tonalIcon(
              onPressed: () async {
                final tomorrow = DateTime(today.year, today.month, today.day + 1, 9, 0);
                var cursor = tomorrow;
                var scheduled = 0;
                for (final t in pendingTasks.take(4)) {
                  final dur = t.durationMins.clamp(15, 180);
                  await widget.service.addEvent(
                    title: t.title,
                    startLocal: cursor,
                    endLocal: cursor.add(Duration(minutes: dur)),
                    category: t.category,
                    notes: 'Rolled over from ${DateFormat('MMM d').format(today)}',
                  );
                  cursor = cursor.add(Duration(minutes: dur + 10));
                  scheduled++;
                }
                if (ctx.mounted) Navigator.pop(ctx);
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Rolled $scheduled unfinished task(s) onto tomorrow morning')),
                  );
                }
              },
              icon: const Icon(Icons.next_plan_outlined, size: 16),
              label: const Text('Roll to Tomorrow'),
            ),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done')),
        ],
      ),
    );
  }

  Widget _reviewStatTile(String label, String value, Color accent) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: accent.withOpacity(0.10),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: TempoColors.slate500)),
          const SizedBox(height: 2),
          Text(value, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: accent)),
        ],
      ),
    );
  }

  // ---------- CRUD Dialog Launchers ----------

  Future<void> _openCategoryColorManager() async {
    await showDialog<void>(
      context: context,
      builder: (_) => const _CategoryColorManagerDialog(),
    );
  }

  Future<void> _openEventDialog({
    TempoEvent? existing,
    DateTime? initialStart,
    DateTime? initialEnd,
    String? prefillTitle,
    String? prefillCategory,
  }) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _EventDialog(
        service: widget.service,
        existing: existing,
        initialStart: initialStart,
        initialEnd: initialEnd,
        prefillTitle: prefillTitle,
        prefillCategory: prefillCategory,
        defaultDurationMins: _defaultDurationMins,
        onDurationPicked: (mins) => setState(() => _defaultDurationMins = mins.clamp(15, 240)),
        onDelete: existing != null ? () => _deleteEventWithUndo(existing) : null,
      ),
    );
  }

  Future<void> _openTaskDialog({TempoTask? existing}) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _TaskDialog(service: widget.service, existing: existing),
    );
  }

  Future<void> _openReportDialog() async {
    await showDialog<void>(
      context: context,
      builder: (_) => _ReportDialog(service: widget.service),
    );
  }
}

// ---------- Event Dialog ----------

class _EventDialog extends StatefulWidget {
  final AuthSyncService service;
  final TempoEvent? existing;
  final DateTime? initialStart;
  final DateTime? initialEnd;
  final String? prefillTitle;
  final String? prefillCategory;
  final int defaultDurationMins;
  final ValueChanged<int>? onDurationPicked;
  final VoidCallback? onDelete;

  const _EventDialog({
    required this.service,
    this.existing,
    this.initialStart,
    this.initialEnd,
    this.prefillTitle,
    this.prefillCategory,
    this.defaultDurationMins = 30,
    this.onDurationPicked,
    this.onDelete,
  });

  @override
  State<_EventDialog> createState() => _EventDialogState();
}

class _EventDialogState extends State<_EventDialog> {
  static const _baseRecurrences = ['none', 'daily', 'weekdays', 'weekly', 'monthly'];
  late final TextEditingController _quickAdd;
  late final TextEditingController _title;
  late final TextEditingController _location;
  late final TextEditingController _notes;
  late DateTime _start;
  late DateTime _end;
  late String _category;
  late String _recurrence;
  String _createMode = 'event'; // 'event' | 'focus' | 'task'
  String _taskPriority = 'P2';
  int? _reminderMins = 30;
  String _reminderMode = 'notification';
  bool _isAllDay = false;
  Color? _customEventColor;
  String? _titleError;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    final now = DateTime.now();
    _quickAdd = TextEditingController();
    _title = TextEditingController(text: e?.title ?? widget.prefillTitle ?? '');
    _location = TextEditingController(text: e?.location ?? '');
    _notes = TextEditingController(text: e?.notes ?? '');
    _start = e?.startAt.toLocal() ?? widget.initialStart ?? CalendarGridHelper.nextQuarterHour(now);
    _end = e?.endAt.toLocal() ?? widget.initialEnd ?? _start.add(Duration(minutes: widget.defaultDurationMins));
    final storeCats = TempoColorStore.instance.categories;
    final fallbackCat = storeCats.isNotEmpty ? storeCats.first.id : 'general';
    _category = (e != null && e.category.trim().isNotEmpty)
        ? e.category.trim().toLowerCase()
        : (widget.prefillCategory?.trim().toLowerCase() ?? fallbackCat);
    _recurrence = (e != null && e.recurrence.trim().isNotEmpty) ? e.recurrence.trim() : 'none';
    if (e != null) {
      _reminderMins = e.reminderMins;
      _reminderMode = e.reminderMode == 'alarm' ? 'alarm' : 'notification';
      _isAllDay = e.isAllDay;
      _customEventColor = (e.colorHex != null ? TempoColorStore.parseHexColor(e.colorHex!) : null) ??
          TempoColorStore.instance.eventColorOverride(e.id);
    }
  }

  @override
  void dispose() {
    _quickAdd.dispose();
    _title.dispose();
    _location.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _pickStart() async {
    final first = DateTime(2020);
    final last = DateTime(2035, 12, 31);
    final clamped = _start.isBefore(first) ? first : (_start.isAfter(last) ? last : _start);
    final d = await showDatePicker(context: context, initialDate: clamped, firstDate: first, lastDate: last);
    if (d == null || !mounted) return;
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_start));
    if (t == null || !mounted) return;
    final nextStart = DateTime(d.year, d.month, d.day, t.hour, t.minute);
    final dur = _end.difference(_start);
    final safeDur = dur.inMinutes < 1 ? const Duration(hours: 1) : dur;
    setState(() {
      _start = nextStart;
      _end = nextStart.add(safeDur);
    });
  }

  Future<void> _pickEnd() async {
    final first = DateTime(_start.year, _start.month, _start.day);
    final last = DateTime(2035, 12, 31);
    final clamped = _end.isBefore(first) ? first : (_end.isAfter(last) ? last : _end);
    final d = await showDatePicker(context: context, initialDate: clamped, firstDate: first, lastDate: last);
    if (d == null || !mounted) return;
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_end));
    if (t == null || !mounted) return;
    final nextEnd = DateTime(d.year, d.month, d.day, t.hour, t.minute);
    setState(() => _end = nextEnd.isAfter(_start) ? nextEnd : _start.add(const Duration(minutes: 30)));
  }

  Future<void> _pickCustomEventColor() async {
    final initial = _customEventColor ?? TempoColorStore.instance.colorForCategory(_category);
    final picked = await showDialog<Color>(
      context: context,
      builder: (_) => _CustomColorPickerDialog(initialColor: initial, title: 'Custom Event Color'),
    );
    if (picked != null && mounted) {
      setState(() => _customEventColor = picked);
    }
  }

  Future<void> _manageCategoriesFromEvent() async {
    await showDialog<void>(
      context: context,
      builder: (_) => const _CategoryColorManagerDialog(),
    );
    if (mounted) setState(() {});
  }

  String _cap(String s) => s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

  @override
  Widget build(BuildContext context) {
    final store = TempoColorStore.instance;
    final catIds = <String>[
      for (final c in store.categories) c.id,
      if (!store.categories.any((c) => c.id == _category)) _category,
    ];
    final recurrences = [..._baseRecurrences, if (!_baseRecurrences.contains(_recurrence)) _recurrence];
    final catColor = store.colorForCategory(_category);

    final isCreating = widget.existing == null;
    final durMins = _end.difference(_start).inMinutes;

    return AlertDialog(
      title: Text(
        isCreating
            ? (_createMode == 'task' ? 'New Task' : (_createMode == 'focus' ? 'New Focus Block' : 'New Event'))
            : 'Edit Event',
      ),
      content: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.65),
        child: SingleChildScrollView(
          child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isCreating) ...[
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  ChoiceChip(
                    label: const Text('Event', style: TextStyle(fontSize: 12)),
                    selected: _createMode == 'event',
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() => _createMode = 'event'),
                  ),
                  ChoiceChip(
                    label: const Text('Focus', style: TextStyle(fontSize: 12)),
                    selected: _createMode == 'focus',
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() {
                      _createMode = 'focus';
                      _category = 'focus';
                    }),
                  ),
                  ChoiceChip(
                    label: const Text('Task', style: TextStyle(fontSize: 12)),
                    selected: _createMode == 'task',
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() => _createMode = 'task'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
            ],
            if (isCreating) ...[
              TextField(
                controller: _quickAdd,
                decoration: InputDecoration(
                  labelText: 'Quick Add (natural language)',
                  hintText: 'e.g. Deep Work tomorrow 4pm 90m #focus #8B5CF6',
                  isDense: true,
                  suffixIcon: IconButton(
                    tooltip: 'Parse Quick Add',
                    icon: const Icon(Icons.auto_fix_high, size: 18, color: TempoColors.indigo500),
                    onPressed: () {
                      final raw = _quickAdd.text.trim();
                      if (raw.isEmpty) return;
                      final parsed = TempoQuickParser.parse(raw, referenceLocal: _start);
                      setState(() {
                        _title.text = parsed.title;
                        _start = parsed.startLocal;
                        _end = parsed.endLocal;
                        if (parsed.category != null) _category = parsed.category!;
                        if (parsed.colorHex != null) _customEventColor = TempoColorStore.parseHexColor(parsed.colorHex!);
                        if (parsed.priority != null) _taskPriority = parsed.priority!;
                        if (parsed.location != null) _location.text = parsed.location!;
                        if (parsed.recurrence != null) _recurrence = parsed.recurrence!;
                        _titleError = null;
                      });
                    },
                  ),
                ),
                onSubmitted: (raw) {
                  if (raw.trim().isEmpty) return;
                  final parsed = TempoQuickParser.parse(raw, referenceLocal: _start);
                  setState(() {
                    _title.text = parsed.title;
                    _start = parsed.startLocal;
                    _end = parsed.endLocal;
                    if (parsed.category != null) _category = parsed.category!;
                    if (parsed.colorHex != null) _customEventColor = TempoColorStore.parseHexColor(parsed.colorHex!);
                    if (parsed.priority != null) _taskPriority = parsed.priority!;
                    if (parsed.location != null) _location.text = parsed.location!;
                    if (parsed.recurrence != null) _recurrence = parsed.recurrence!;
                    _titleError = null;
                  });
                },
              ),
              const SizedBox(height: 8),
            ],
            TextField(
              controller: _title,
              decoration: InputDecoration(
                labelText: _createMode == 'task' ? 'Task title' : 'Title',
                errorText: _titleError,
              ),
              onChanged: (_) {
                if (_titleError != null) setState(() => _titleError = null);
              },
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final mins in const [15, 30, 45, 60, 90, 120])
                  ChoiceChip(
                    label: Text(
                      mins == 60 ? '1h' : (mins == 90 ? '1.5h' : (mins == 120 ? '2h' : '${mins}m')),
                      style: const TextStyle(fontSize: 11),
                    ),
                    selected: durMins == mins,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) {
                      setState(() => _end = _start.add(Duration(minutes: mins)));
                      widget.onDurationPicked?.call(mins);
                    },
                  ),
                ActionChip(
                  avatar: const Icon(Icons.edit_outlined, size: 13),
                  label: Text(
                    const [15, 30, 45, 60, 90, 120].contains(durMins) ? 'Custom' : '${durMins}m',
                    style: const TextStyle(fontSize: 11),
                  ),
                  visualDensity: VisualDensity.compact,
                  onPressed: () async {
                    final custom = await showCustomNumberDialog(
                      context,
                      title: 'Custom Duration',
                      fieldLabel: 'Minutes',
                      initialValue: durMins.clamp(1, 1440),
                      minValue: 1,
                      maxValue: 1440,
                      hintText: 'e.g. 20, 50, 80',
                    );
                    if (custom != null && mounted) {
                      setState(() => _end = _start.add(Duration(minutes: custom)));
                      widget.onDurationPicked?.call(custom);
                    }
                  },
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (_createMode == 'task' && isCreating) ...[
              DropdownButtonFormField<String>(
                value: _taskPriority,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Priority'),
                items: const [
                  DropdownMenuItem(value: 'P1', child: Text('P1 (High)')),
                  DropdownMenuItem(value: 'P2', child: Text('P2 (Medium)')),
                  DropdownMenuItem(value: 'P3', child: Text('P3 (Low)')),
                  DropdownMenuItem(value: 'P4', child: Text('P4 (Lowest)')),
                ],
                onChanged: (v) => setState(() => _taskPriority = v ?? 'P2'),
              ),
              const SizedBox(height: 8),
            ] else ...[
            TextField(controller: _location, decoration: const InputDecoration(labelText: 'Location / Link (optional)')),
            const SizedBox(height: 8),
            TextField(controller: _notes, maxLines: 2, decoration: const InputDecoration(labelText: 'Notes (optional)')),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<String>(
                    value: _category,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Category'),
                    items: [
                      for (final id in catIds)
                        DropdownMenuItem(
                          value: id,
                          child: Row(
                            children: [
                              Container(
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(color: store.colorForCategory(id), shape: BoxShape.circle),
                              ),
                              const SizedBox(width: 8),
                              Expanded(child: Text(store.labelForCategory(id), overflow: TextOverflow.ellipsis)),
                            ],
                          ),
                        ),
                    ],
                    onChanged: (v) => setState(() => _category = v ?? catIds.first),
                  ),
                ),
                const SizedBox(width: 6),
                IconButton(
                  tooltip: 'Manage categories & colors',
                  icon: const Icon(Icons.palette_outlined, size: 20),
                  onPressed: _manageCategoriesFromEvent,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              'Event Color',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ChoiceChip(
                  label: const Text('Auto', style: TextStyle(fontSize: 11)),
                  selected: _customEventColor == null,
                  avatar: Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(color: catColor, shape: BoxShape.circle),
                  ),
                  onSelected: (_) => setState(() => _customEventColor = null),
                ),
                for (final swatch in TempoColors.swatches)
                  InkWell(
                    onTap: () => setState(() => _customEventColor = swatch),
                    borderRadius: BorderRadius.circular(99),
                    child: Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        color: swatch,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: _customEventColor?.value == swatch.value ? Colors.black : Colors.white.withOpacity(0.5),
                          width: _customEventColor?.value == swatch.value ? 2.5 : 1,
                        ),
                      ),
                    ),
                  ),
                ActionChip(
                  label: Text(
                    _customEventColor != null && !TempoColors.swatches.any((s) => s.value == _customEventColor!.value)
                        ? TempoColorStore.toHex(_customEventColor!)
                        : 'Custom',
                    style: const TextStyle(fontSize: 11),
                  ),
                  avatar: Icon(
                    Icons.colorize,
                    size: 14,
                    color: _customEventColor ?? TempoColors.indigo600,
                  ),
                  onPressed: _pickCustomEventColor,
                ),
              ],
            ),
            ],
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              value: _recurrence,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Recurrence'),
              items: [for (final r in recurrences) DropdownMenuItem(value: r, child: Text(_cap(r)))],
              onChanged: (v) => setState(() => _recurrence = v ?? 'none'),
            ),
            if (!(_createMode == 'task' && isCreating)) ...[
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('All-day event', style: TextStyle(fontSize: 13)),
                value: _isAllDay,
                onChanged: (v) => setState(() => _isAllDay = v),
              ),
              if (!_isAllDay) ...[
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('Start'),
                  trailing: Text(DateFormat('MMM d, jm').format(_start)),
                  onTap: _pickStart,
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('End'),
                  trailing: Text(DateFormat('MMM d, jm').format(_end)),
                  onTap: _pickEnd,
                ),
              ],
              const SizedBox(height: 6),
              DropdownButtonFormField<int?>(
                value: _reminderMins,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Reminder / Alarm Time'),
                items: [
                  for (final mins in NotificationService.reminderPresets)
                    DropdownMenuItem<int?>(
                      value: mins,
                      child: Text(NotificationService.formatReminderLabel(mins)),
                    ),
                  if (_reminderMins != null && !NotificationService.reminderPresets.contains(_reminderMins))
                    DropdownMenuItem<int?>(
                      value: _reminderMins,
                      child: Text(NotificationService.formatReminderLabel(_reminderMins)),
                    ),
                  const DropdownMenuItem<int?>(
                    value: -1,
                    child: Text('Custom time...'),
                  ),
                ],
                onChanged: (v) async {
                  if (v == -1) {
                    final custom = await showCustomNumberDialog(
                      context,
                      title: 'Custom Reminder Time',
                      fieldLabel: 'Minutes before event',
                      initialValue: (_reminderMins ?? 30).clamp(1, 10080),
                      minValue: 1,
                      maxValue: 10080,
                      hintText: 'e.g. 20, 45, 90, 120',
                    );
                    if (custom != null && mounted) {
                      setState(() => _reminderMins = custom);
                    }
                  } else {
                    setState(() => _reminderMins = v);
                  }
                },
              ),
              if (_reminderMins != null) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    ChoiceChip(
                      avatar: const Icon(Icons.notifications_active_outlined, size: 15),
                      label: const Text('Notification', style: TextStyle(fontSize: 12)),
                      selected: _reminderMode == 'notification',
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => setState(() => _reminderMode = 'notification'),
                    ),
                    ChoiceChip(
                      avatar: const Icon(Icons.alarm, size: 15, color: TempoColors.rose500),
                      label: const Text('Alarm', style: TextStyle(fontSize: 12)),
                      selected: _reminderMode == 'alarm',
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => setState(() => _reminderMode = 'alarm'),
                    ),
                  ],
                ),
              ],
            ],
          ],
        ),
        ),
      ),
      actions: [
        if (widget.onDelete != null)
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              widget.onDelete?.call();
            },
            style: TextButton.styleFrom(foregroundColor: TempoColors.rose600),
            child: const Text('Delete'),
          ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () async {
            final t = _title.text.trim();
            if (!AuthSyncService.hasVisibleText(t)) {
              setState(() => _titleError = 'Please enter a title');
              return;
            }
            final safeEnd = _end.isAfter(_start) ? _end : _start.add(const Duration(hours: 1));
            if (widget.existing == null) {
              if (_createMode == 'task') {
                final taskMins = safeEnd.difference(_start).inMinutes.clamp(15, 240);
                await widget.service.addTask(
                  t,
                  mins: taskMins,
                  priority: _taskPriority,
                  recurrence: _recurrence,
                  category: _category,
                );
              } else {
                final hex = _customEventColor != null ? TempoColorStore.toHex(_customEventColor!) : null;
                final newId = await widget.service.addEvent(
                  title: t,
                  startLocal: _start,
                  endLocal: safeEnd,
                  category: _createMode == 'focus' ? 'focus' : _category,
                  colorHex: hex,
                  reminderMins: _reminderMins,
                  reminderMode: _reminderMode,
                  isAllDay: _isAllDay,
                  location: _location.text.trim(),
                  notes: _notes.text.trim(),
                  recurrence: _recurrence,
                );
                if (_customEventColor != null) {
                  await TempoColorStore.instance.setEventColor(newId, _customEventColor);
                }
              }
            } else {
              final hex = _customEventColor != null ? TempoColorStore.toHex(_customEventColor!) : null;
              await widget.service.updateEvent(widget.existing!.copyWith(
                title: t,
                startAt: _start.toUtc(),
                endAt: safeEnd.toUtc(),
                category: _category,
                colorHex: hex,
                clearColorHex: hex == null,
                reminderMins: _reminderMins,
                clearReminder: _reminderMins == null,
                reminderMode: _reminderMode,
                isAllDay: _isAllDay,
                location: _location.text.trim(),
                notes: _notes.text.trim(),
                recurrence: _recurrence,
              ));
              await TempoColorStore.instance.setEventColor(widget.existing!.id, _customEventColor);
            }
            if (context.mounted) Navigator.pop(context);
          },
          child: Text(widget.existing == null ? 'Add' : 'Save'),
        ),
      ],
    );
  }
}

// ---------- Task Dialog ----------

class _TaskDialog extends StatefulWidget {
  final AuthSyncService service;
  final TempoTask? existing;
  const _TaskDialog({required this.service, this.existing});

  @override
  State<_TaskDialog> createState() => _TaskDialogState();
}

class _TaskDialogState extends State<_TaskDialog> {
  static const _priorities = ['P1', 'P2', 'P3', 'P4'];
  static const _baseDurations = [15, 30, 45, 60, 90, 120];
  static const _baseRecurrences = ['none', 'daily', 'weekly'];
  late final TextEditingController _title;
  late String _priority;
  late int _mins;
  late String _recurrence;
  String? _titleError;

  @override
  void initState() {
    super.initState();
    final t = widget.existing;
    _title = TextEditingController(text: t?.title ?? '');
    _priority = (t != null && _priorities.contains(t.priority)) ? t.priority : 'P2';
    _mins = (t?.durationMins ?? 30).clamp(1, 1440);
    _recurrence = (t != null && t.recurrence.trim().isNotEmpty) ? t.recurrence.trim() : 'none';
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  String _cap(String s) => s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

  @override
  Widget build(BuildContext context) {
    final durations = [..._baseDurations, if (!_baseDurations.contains(_mins)) _mins]..sort();
    final recurrences = [..._baseRecurrences, if (!_baseRecurrences.contains(_recurrence)) _recurrence];

    return AlertDialog(
      title: Text(widget.existing == null ? 'New Task' : 'Edit Task'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _title,
              decoration: InputDecoration(labelText: 'Task title', errorText: _titleError),
              onChanged: (_) {
                if (_titleError != null) setState(() => _titleError = null);
              },
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              value: _priority,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Priority'),
              items: const [
                DropdownMenuItem(value: 'P1', child: Text('P1 (High)')),
                DropdownMenuItem(value: 'P2', child: Text('P2 (Medium)')),
                DropdownMenuItem(value: 'P3', child: Text('P3 (Low)')),
                DropdownMenuItem(value: 'P4', child: Text('P4 (Lowest)')),
              ],
              onChanged: (v) => setState(() => _priority = v ?? 'P2'),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<int>(
              value: _mins,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Duration'),
              items: [
                for (final m in durations) DropdownMenuItem(value: m, child: Text('$m min')),
                const DropdownMenuItem(value: -1, child: Text('Custom time...')),
              ],
              onChanged: (v) async {
                if (v == -1) {
                  final custom = await showCustomNumberDialog(
                    context,
                    title: 'Custom Task Duration',
                    fieldLabel: 'Minutes',
                    initialValue: _mins.clamp(1, 1440),
                    minValue: 1,
                    maxValue: 1440,
                    hintText: 'e.g. 20, 50, 75',
                  );
                  if (custom != null && mounted) setState(() => _mins = custom);
                } else if (v != null) {
                  setState(() => _mins = v);
                }
              },
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              value: _recurrence,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Recurrence'),
              items: [for (final r in recurrences) DropdownMenuItem(value: r, child: Text(_cap(r)))],
              onChanged: (v) => setState(() => _recurrence = v ?? 'none'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            final t = _title.text.trim();
            if (!AuthSyncService.hasVisibleText(t)) {
              setState(() => _titleError = 'Please enter a task title');
              return;
            }
            if (widget.existing == null) {
              unawaited(widget.service.addTask(t, mins: _mins, priority: _priority, recurrence: _recurrence));
            } else {
              unawaited(widget.service.updateTask(widget.existing!.copyWith(
                title: t,
                durationMins: _mins,
                priority: _priority,
                recurrence: _recurrence,
              )));
            }
            Navigator.pop(context);
          },
          child: Text(widget.existing == null ? 'Add' : 'Save'),
        ),
      ],
    );
  }
}

// ---------- Report Dialog ----------

class _ReportDialog extends StatefulWidget {
  final AuthSyncService service;
  const _ReportDialog({required this.service});

  @override
  State<_ReportDialog> createState() => _ReportDialogState();
}

class _ReportDialogState extends State<_ReportDialog> {
  final _title = TextEditingController();
  String _source = 'events';
  String _groupBy = 'category';
  String _metric = 'hours';
  int _rangeDays = 7;
  String? _titleError;

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  List<DropdownMenuItem<String>> _groupByOptions() {
    if (_source == 'tasks') {
      return const [
        DropdownMenuItem(value: 'priority', child: Text('Priority')),
        DropdownMenuItem(value: 'status', child: Text('Status')),
        DropdownMenuItem(value: 'category', child: Text('Category')),
        DropdownMenuItem(value: 'weekday', child: Text('Day of Week')),
      ];
    }
    if (_source == 'focus_logs') {
      return const [
        DropdownMenuItem(value: 'category', child: Text('Category')),
        DropdownMenuItem(value: 'weekday', child: Text('Day of Week')),
        DropdownMenuItem(value: 'mode', child: Text('Mode')),
      ];
    }
    return const [
      DropdownMenuItem(value: 'category', child: Text('Category')),
      DropdownMenuItem(value: 'weekday', child: Text('Day of Week')),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final groupOptions = _groupByOptions();
    final effectiveGroupBy = groupOptions.any((item) => item.value == _groupBy) ? _groupBy : groupOptions.first.value!;

    return AlertDialog(
      title: const Text('New Programmable Report'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _title,
              decoration: InputDecoration(labelText: 'Report Title', errorText: _titleError),
              onChanged: (_) {
                if (_titleError != null) setState(() => _titleError = null);
              },
            ),
            DropdownButtonFormField<String>(
              value: _source,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Source'),
              items: const [
                DropdownMenuItem(value: 'events', child: Text('Events')),
                DropdownMenuItem(value: 'focus_logs', child: Text('Focus Logs')),
                DropdownMenuItem(value: 'tasks', child: Text('Tasks')),
              ],
              onChanged: (v) => setState(() {
                _source = v ?? 'events';
                _metric = _source == 'tasks' ? 'count' : 'hours';
                _groupBy = _source == 'tasks' ? 'priority' : 'category';
              }),
            ),
            DropdownButtonFormField<String>(
              value: effectiveGroupBy,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Group By'),
              items: groupOptions,
              onChanged: (v) => setState(() => _groupBy = v ?? groupOptions.first.value!),
            ),
            DropdownButtonFormField<String>(
              value: _metric,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Metric'),
              items: const [
                DropdownMenuItem(value: 'hours', child: Text('Hours')),
                DropdownMenuItem(value: 'count', child: Text('Count')),
              ],
              onChanged: (v) => setState(() => _metric = v ?? 'hours'),
            ),
            DropdownButtonFormField<int>(
              value: _rangeDays,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Time Range'),
              items: [
                const DropdownMenuItem(value: 7, child: Text('Last 7 days')),
                const DropdownMenuItem(value: 30, child: Text('Last 30 days')),
                const DropdownMenuItem(value: 90, child: Text('Last 90 days')),
                const DropdownMenuItem(value: 0, child: Text('All time')),
                if (!const [0, 7, 30, 90].contains(_rangeDays))
                  DropdownMenuItem(value: _rangeDays, child: Text('Last $_rangeDays days')),
                const DropdownMenuItem(value: -1, child: Text('Custom days...')),
              ],
              onChanged: (v) async {
                if (v == -1) {
                  final custom = await showCustomNumberDialog(
                    context,
                    title: 'Custom Report Range',
                    fieldLabel: 'Number of days',
                    initialValue: (_rangeDays <= 0 ? 14 : _rangeDays).clamp(1, 3650),
                    minValue: 1,
                    maxValue: 3650,
                    hintText: 'e.g. 14, 60, 180',
                  );
                  if (custom != null && mounted) setState(() => _rangeDays = custom);
                } else if (v != null) {
                  setState(() => _rangeDays = v);
                }
              },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            final t = _title.text.trim();
            if (!AuthSyncService.hasVisibleText(t)) {
              setState(() => _titleError = 'Please enter a report title');
              return;
            }
            unawaited(widget.service.addReport(ReportConfig(
              id: const Uuid().v4(),
              title: t,
              source: _source,
              groupBy: effectiveGroupBy,
              metric: _metric,
              rangeDays: _rangeDays,
              updatedAt: DateTime.now().toUtc(),
            )));
            Navigator.pop(context);
          },
          child: const Text('Create'),
        ),
      ],
    );
  }
}

// ---------- Categories & Custom Color Picker Dialogs ----------

class _CategoryColorManagerDialog extends StatefulWidget {
  const _CategoryColorManagerDialog();

  @override
  State<_CategoryColorManagerDialog> createState() => _CategoryColorManagerDialogState();
}

class _CategoryColorManagerDialogState extends State<_CategoryColorManagerDialog> {
  final _nameCtrl = TextEditingController();
  Color _newColor = TempoColors.indigo600;
  String? _nameError;

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickColorForNew() async {
    final picked = await showDialog<Color>(
      context: context,
      builder: (_) => _CustomColorPickerDialog(initialColor: _newColor, title: 'Pick Category Color'),
    );
    if (picked != null && mounted) {
      setState(() => _newColor = picked);
    }
  }

  Future<void> _recolorCategory(TempoCategory cat) async {
    final picked = await showDialog<Color>(
      context: context,
      builder: (_) => _CustomColorPickerDialog(initialColor: cat.color, title: 'Color for ${cat.label}'),
    );
    if (picked != null) {
      await TempoColorStore.instance.addOrUpdateCategory(cat.label, picked, existingId: cat.id);
      if (mounted) setState(() {});
    }
  }

  Future<void> _addCategory() async {
    final label = _nameCtrl.text.trim();
    if (!AuthSyncService.hasVisibleText(label)) {
      setState(() => _nameError = 'Enter a category name');
      return;
    }
    await TempoColorStore.instance.addOrUpdateCategory(label, _newColor);
    if (mounted) {
      _nameCtrl.clear();
      setState(() => _nameError = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = TempoColorStore.instance;
    final cats = store.categories;
    return AlertDialog(
      title: const Text('Categories & Colors'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _nameCtrl,
                decoration: InputDecoration(
                  labelText: 'New category name',
                  hintText: 'e.g. Gym, Design, Client A...',
                  errorText: _nameError,
                  isDense: true,
                ),
                onChanged: (_) {
                  if (_nameError != null) setState(() => _nameError = null);
                },
                onSubmitted: (_) => unawaited(_addCategory()),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final swatch in TempoColors.swatches)
                    InkWell(
                      onTap: () => setState(() => _newColor = swatch),
                      borderRadius: BorderRadius.circular(99),
                      child: Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          color: swatch,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: _newColor.value == swatch.value ? Colors.black : Colors.white.withOpacity(0.5),
                            width: _newColor.value == swatch.value ? 2.5 : 1,
                          ),
                        ),
                      ),
                    ),
                  ActionChip(
                    label: Text('Custom ${TempoColorStore.toHex(_newColor)}', style: const TextStyle(fontSize: 11)),
                    avatar: Container(
                      width: 12,
                      height: 12,
                      decoration: BoxDecoration(color: _newColor, shape: BoxShape.circle),
                    ),
                    onPressed: _pickColorForNew,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.icon(
                  onPressed: _addCategory,
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('Add Category'),
                ),
              ),
              const Divider(height: 24),
              if (cats.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text('No categories yet. Add one above or restore starter presets.'),
                )
              else
                for (final c in cats)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: InkWell(
                      onTap: () => unawaited(_recolorCategory(c)),
                      borderRadius: BorderRadius.circular(99),
                      child: Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(color: c.color, shape: BoxShape.circle),
                      ),
                    ),
                    title: Text(c.label, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                    subtitle: Text(TempoColorStore.toHex(c.color), style: const TextStyle(fontSize: 11)),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'Change color',
                          icon: const Icon(Icons.palette_outlined, size: 18),
                          onPressed: () => unawaited(_recolorCategory(c)),
                        ),
                        IconButton(
                          tooltip: 'Delete category',
                          icon: const Icon(Icons.delete_outline, size: 18),
                          onPressed: () async {
                            await store.deleteCategory(c.id);
                            if (mounted) setState(() {});
                          },
                        ),
                      ],
                    ),
                  ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () async {
            await store.resetToPresets();
            if (mounted) setState(() {});
          },
          child: const Text('Reset Presets'),
        ),
        FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
      ],
    );
  }
}

class _CustomColorPickerDialog extends StatefulWidget {
  final Color initialColor;
  final String title;
  const _CustomColorPickerDialog({required this.initialColor, required this.title});

  @override
  State<_CustomColorPickerDialog> createState() => _CustomColorPickerDialogState();
}

class _CustomColorPickerDialogState extends State<_CustomColorPickerDialog> {
  late HSLColor _hsl;
  late final TextEditingController _hexCtrl;
  String? _hexError;

  @override
  void initState() {
    super.initState();
    _hsl = HSLColor.fromColor(widget.initialColor);
    _hexCtrl = TextEditingController(text: TempoColorStore.toHex(widget.initialColor));
  }

  @override
  void dispose() {
    _hexCtrl.dispose();
    super.dispose();
  }

  void _syncHexFromHsl() {
    _hexCtrl.text = TempoColorStore.toHex(_hsl.toColor());
    _hexError = null;
  }

  @override
  Widget build(BuildContext context) {
    final current = _hsl.toColor();
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 340,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                height: 44,
                width: double.infinity,
                decoration: BoxDecoration(
                  color: current,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.black12),
                ),
                alignment: Alignment.center,
                child: Text(
                  TempoColorStore.toHex(current),
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: current.computeLuminance() > 0.5 ? Colors.black87 : Colors.white,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _hexCtrl,
                decoration: InputDecoration(
                  labelText: 'Hex Color (#RRGGBB)',
                  errorText: _hexError,
                  isDense: true,
                ),
                onChanged: (v) {
                  final parsed = TempoColorStore.parseHexColor(v);
                  if (parsed != null) {
                    setState(() {
                      _hsl = HSLColor.fromColor(parsed);
                      _hexError = null;
                    });
                  } else {
                    setState(() => _hexError = 'Use #RRGGBB format');
                  }
                },
              ),
              const SizedBox(height: 10),
              Text('Hue (${_hsl.hue.round()}°)', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
              Slider(
                value: _hsl.hue,
                min: 0,
                max: 360,
                onChanged: (v) => setState(() {
                  _hsl = _hsl.withHue(v);
                  _syncHexFromHsl();
                }),
              ),
              Text('Saturation (${(_hsl.saturation * 100).round()}%)', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
              Slider(
                value: _hsl.saturation,
                min: 0,
                max: 1,
                onChanged: (v) => setState(() {
                  _hsl = _hsl.withSaturation(v);
                  _syncHexFromHsl();
                }),
              ),
              Text('Lightness (${(_hsl.lightness * 100).round()}%)', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
              Slider(
                value: _hsl.lightness.clamp(0.0, 1.0),
                min: 0.0,
                max: 1.0,
                onChanged: (v) => setState(() {
                  _hsl = _hsl.withLightness(v);
                  _syncHexFromHsl();
                }),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, TempoColorStore.parseHexColor(_hexCtrl.text) ?? _hsl.toColor()), child: const Text('Apply Color')),
      ],
    );
  }
}
