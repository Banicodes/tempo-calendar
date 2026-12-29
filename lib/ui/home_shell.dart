import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:fl_chart/fl_chart.dart';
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
import 'tempo_theme.dart';

enum TempoView { day, week, month, agenda, focus, reports }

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
  static const _hourHeight = 58.0;

  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final ScrollController _gridScroll = ScrollController(initialScrollOffset: 7.5 * _hourHeight);

  TempoView _view = TempoView.week;
  DateTime _selectedDate = CalendarGridHelper.startOfDay(DateTime.now());
  DateTime _miniMonth = DateTime(DateTime.now().year, DateTime.now().month, 1);
  bool _sidebarOpen = true;
  bool _showCompletedTasks = true;
  final Set<String> _hiddenCategories = {};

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
  }

  @override
  void dispose() {
    TempoColorStore.instance.removeListener(_onColorsChanged);
    WidgetsBinding.instance.removeObserver(this);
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
      unawaited(widget.service.resetRecurringTasksIfNeeded());
      unawaited(NotificationService.instance.syncEventReminders(widget.service.events));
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
    return DateFormat('EEE, MMM d, yyyy').format(_selectedDate);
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

    final surface = isDark ? TempoColors.slate900 : Colors.white;
    final bg = isDark ? TempoColors.slate950 : TempoColors.slate50;
    final border = isDark ? TempoColors.slate800 : TempoColors.slate200;

    return AnimatedBuilder(
      animation: widget.service,
      builder: (_, __) {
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
                _buildColorKeyStrip(isDark, surface, border),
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
                          color: isDark ? TempoColors.slate950 : Colors.white,
                          child: _buildMainCanvas(isDark, wide),
                        ),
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
              padding: EdgeInsets.symmetric(horizontal: wide ? 10 : 7, vertical: 5),
              minimumSize: const Size(0, 30),
              side: BorderSide(color: border),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              foregroundColor: textPrimary,
              textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
            ),
            child: const Text('Today'),
          ),
          const SizedBox(width: 2),
          IconButton(
            tooltip: 'Previous',
            style: IconButton.styleFrom(
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              minimumSize: const Size(28, 28),
              padding: const EdgeInsets.all(2),
            ),
            icon: Icon(Icons.chevron_left, size: 18, color: textMuted),
            onPressed: () => _stepDate(-1),
          ),
          IconButton(
            tooltip: 'Next',
            style: IconButton.styleFrom(
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              minimumSize: const Size(28, 28),
              padding: const EdgeInsets.all(2),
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
                : () => _openEventDialog(initialStart: DateTime(_selectedDate.year, _selectedDate.month, _selectedDate.day, 10, 0)),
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

  Widget _buildColorKeyStrip(bool isDark, Color surface, Color border) {
    final cats = _allCategories();
    final loggedHrs = _loggedTodayHours();
    final tzName = NotificationService.instance.localTzName;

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
                Text(
                  'Tap Play to focus or Calendar to time-block.',
                  style: TextStyle(fontSize: 10, color: textMuted),
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: visibleTasks.isEmpty
                      ? Center(
                          child: Text(
                            'No tasks yet',
                            style: TextStyle(fontSize: 11, color: textMuted),
                          ),
                        )
                      : ListView.separated(
                          itemCount: visibleTasks.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 5),
                          itemBuilder: (_, i) => _buildSidebarTaskTile(visibleTasks[i], isDark, inDrawer: inDrawer),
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

    return InkWell(
      onTap: () => _openTaskDialog(existing: t),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
        decoration: BoxDecoration(
          color: isDark ? TempoColors.slate950.withOpacity(0.5) : TempoColors.slate50,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: border),
        ),
        child: Row(
          children: [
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
                final start = DateTime(_selectedDate.year, _selectedDate.month, _selectedDate.day, 10, 0);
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
                          e.key[0].toUpperCase() + e.key.substring(1),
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
    final subBorder = isDark ? TempoColors.slate800.withOpacity(0.45) : TempoColors.slate100;
    final textMuted = isDark ? TempoColors.slate400 : TempoColors.slate500;
    final today = CalendarGridHelper.startOfDay(DateTime.now());
    final now = DateTime.now();

    final startDay = daysCount == 7 ? CalendarGridHelper.startOfWeekMonday(_selectedDate) : _selectedDate;
    final days = [for (int i = 0; i < daysCount; i++) DateTime(startDay.year, startDay.month, startDay.day + i)];

    const gutterWidth = 54.0;

    return Column(
      children: [
        // Mobile compact view-mode pills (Day / Week / Month / Agenda)
        if (!wide)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: border))),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _viewTabBtn(TempoView.day, 'Day', isDark),
                const SizedBox(width: 4),
                _viewTabBtn(TempoView.week, 'Week', isDark),
                const SizedBox(width: 4),
                _viewTabBtn(TempoView.month, 'Month', isDark),
                const SizedBox(width: 4),
                _viewTabBtn(TempoView.agenda, 'Agenda', isDark),
              ],
            ),
          ),
        // Sticky Day Column Headers
        Container(
          height: 50,
          decoration: BoxDecoration(
            color: isDark ? TempoColors.slate900 : Colors.white,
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
                  child: InkWell(
                    onTap: () => setState(() {
                      _selectedDate = d;
                      if (daysCount == 7) _view = TempoView.day;
                    }),
                    child: Container(
                      decoration: BoxDecoration(border: Border(left: BorderSide(color: border))),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            DateFormat('EEE').format(d).toUpperCase(),
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: CalendarGridHelper.isSameDay(d, today) ? TempoColors.indigo500 : textMuted,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Container(
                            width: 24,
                            height: 24,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: CalendarGridHelper.isSameDay(d, today) ? TempoColors.indigo600 : Colors.transparent,
                              shape: BoxShape.circle,
                            ),
                            child: Text(
                              '${d.day}',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: CalendarGridHelper.isSameDay(d, today)
                                    ? Colors.white
                                    : (isDark ? TempoColors.slate100 : TempoColors.slate800),
                              ),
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
    required Color border,
    required Color subBorder,
    required bool compact,
  }) {
    final occs = CalendarGridHelper.occurrencesForDay(
      widget.service.events,
      day,
      hiddenCategories: _hiddenCategories,
    );
    final laidOut = CalendarGridHelper.layoutDayOccurrences(occs);
    final nowTop = (now.hour * 60 + now.minute) / 60.0 * _hourHeight;

    return LayoutBuilder(
      builder: (context, constraints) {
        final colWidth = constraints.maxWidth;
        return Container(
          decoration: BoxDecoration(
            color: isToday ? TempoColors.indigo500.withOpacity(isDark ? 0.04 : 0.025) : Colors.transparent,
            border: Border(left: BorderSide(color: border)),
          ),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              // Hour grid slots (tap empty slot to create event at that day/hour!)
              for (int h = 0; h < 24; h++)
                Positioned(
                  top: h * _hourHeight,
                  left: 0,
                  right: 0,
                  height: _hourHeight,
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTap: () {
                      final start = DateTime(day.year, day.month, day.day, h, 0);
                      _openEventDialog(initialStart: start, initialEnd: start.add(const Duration(hours: 1)));
                    },
                    child: Container(
                      decoration: BoxDecoration(
                        border: Border(top: BorderSide(color: subBorder)),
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
  }

  Widget _buildPositionedEventCard({
    required PositionedOccurrence item,
    required double colWidth,
    required bool isDark,
    required bool compact,
  }) {
    final occ = item.occurrence;
    final e = occ.event;
    final color = TempoColors.forEvent(e);
    final top = (occ.startMinutes / 60.0) * _hourHeight + 1;
    final rawHeight = ((occ.endMinutes - occ.startMinutes) / 60.0) * _hourHeight - 2;
    final height = math.max(22.0, rawHeight);

    final slotW = (colWidth - 4) / item.colCount;
    final left = 2.0 + (item.col * slotW);
    final width = math.max(18.0, slotW - 2);

    return Positioned(
      top: top,
      left: left,
      width: width,
      height: height,
      child: Material(
        color: Colors.transparent,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: InkWell(
            onTap: () => _openEventDialog(existing: e),
            child: Container(
              padding: EdgeInsets.symmetric(horizontal: compact ? 3 : 6, vertical: height < 32 ? 2 : 4),
              decoration: BoxDecoration(
                color: color.withOpacity(isDark ? 0.24 : 0.13),
                border: Border(
                  left: BorderSide(color: color, width: 3.5),
                  top: BorderSide(color: color.withOpacity(0.25), width: 0.6),
                  right: BorderSide(color: color.withOpacity(0.25), width: 0.6),
                  bottom: BorderSide(color: color.withOpacity(0.25), width: 0.6),
                ),
              ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  e.title,
                  maxLines: height > 52 ? 2 : 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: compact ? 9.5 : 11,
                    fontWeight: FontWeight.w700,
                    height: 1.15,
                    color: isDark ? Colors.white : TempoColors.slate900,
                  ),
                ),
                if (height >= 36 && !compact)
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
                if (height >= 54 && !compact && e.notes.isNotEmpty)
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
        ),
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
              color: isDark ? TempoColors.slate900 : Colors.white,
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
                        '$timeRange · ${e.category}${e.recurrence != "none" ? " · Weekly ${e.recurrence}" : ""}${e.notes.isNotEmpty ? " · ${e.notes}" : ""}',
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
    final surface = isDark ? TempoColors.slate900 : Colors.white;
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
    final builtIn = [
      ReportConfig(id: 'b1', title: 'Hours by Category (7d)', source: 'events', groupBy: 'category', metric: 'hours', rangeDays: 7, updatedAt: DateTime.now().toUtc()),
      ReportConfig(id: 'b2', title: 'Focus Minutes by Day (7d)', source: 'focus_logs', groupBy: 'weekday', metric: 'hours', rangeDays: 7, updatedAt: DateTime.now().toUtc()),
      ReportConfig(id: 'b3', title: 'Tasks by Priority', source: 'tasks', groupBy: 'priority', metric: 'count', rangeDays: 30, updatedAt: DateTime.now().toUtc()),
    ];
    final allReports = [...builtIn, ...widget.service.customReports];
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
        for (final cfg in allReports) _buildReportCard(cfg, isDark, isCustom: !builtIn.any((b) => b.id == cfg.id)),
      ],
    );
  }

  Widget _kpiCard(String label, String value, Color accent, bool isDark) {
    return Container(
      width: 170,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? TempoColors.slate900 : Colors.white,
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
        color: isDark ? TempoColors.slate900 : Colors.white,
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
      TempoView.week || TempoView.day || TempoView.month || TempoView.agenda => 0,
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
            setState(() => _view = TempoView.week);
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
              child: const Text('Copy'),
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
  final VoidCallback? onDelete;

  const _EventDialog({
    required this.service,
    this.existing,
    this.initialStart,
    this.initialEnd,
    this.prefillTitle,
    this.prefillCategory,
    this.onDelete,
  });

  @override
  State<_EventDialog> createState() => _EventDialogState();
}

class _EventDialogState extends State<_EventDialog> {
  static const _baseRecurrences = ['none', 'daily', 'weekly'];
  late final TextEditingController _title;
  late final TextEditingController _location;
  late final TextEditingController _notes;
  late DateTime _start;
  late DateTime _end;
  late String _category;
  late String _recurrence;
  Color? _customEventColor;
  String? _titleError;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    final now = DateTime.now();
    _title = TextEditingController(text: e?.title ?? widget.prefillTitle ?? '');
    _location = TextEditingController(text: e?.location ?? '');
    _notes = TextEditingController(text: e?.notes ?? '');
    _start = e?.startAt.toLocal() ?? widget.initialStart ?? now.add(const Duration(minutes: 30));
    _end = e?.endAt.toLocal() ?? widget.initialEnd ?? _start.add(const Duration(hours: 1));
    final storeCats = TempoColorStore.instance.categories;
    final fallbackCat = storeCats.isNotEmpty ? storeCats.first.id : 'general';
    _category = (e != null && e.category.trim().isNotEmpty)
        ? e.category.trim().toLowerCase()
        : (widget.prefillCategory?.trim().toLowerCase() ?? fallbackCat);
    _recurrence = (e != null && e.recurrence.trim().isNotEmpty) ? e.recurrence.trim() : 'none';
    if (e != null) {
      _customEventColor = TempoColorStore.instance.eventColorOverride(e.id);
    }
  }

  @override
  void dispose() {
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

    return AlertDialog(
      title: Text(widget.existing == null ? 'New Event' : 'Edit Event'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _title,
              decoration: InputDecoration(labelText: 'Title', errorText: _titleError),
              onChanged: (_) {
                if (_titleError != null) setState(() => _titleError = null);
              },
            ),
            const SizedBox(height: 8),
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
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              value: _recurrence,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Recurrence'),
              items: [for (final r in recurrences) DropdownMenuItem(value: r, child: Text(_cap(r)))],
              onChanged: (v) => setState(() => _recurrence = v ?? 'none'),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              value: _recurrence,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Recurrence'),
              items: [
                for (final r in recurrences) DropdownMenuItem(value: r, child: Text(_cap(r))),
              ],
              onChanged: (v) => setState(() => _recurrence = v ?? 'none'),
            ),
            const SizedBox(height: 8),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Start'),
              trailing: Text(DateFormat('MMM d, jm').format(_start)),
              onTap: _pickStart,
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('End'),
              trailing: Text(DateFormat('MMM d, jm').format(_end)),
              onTap: _pickEnd,
            ),
          ],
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
              final newId = await widget.service.addEvent(
                title: t,
                startLocal: _start,
                endLocal: safeEnd,
                category: _category,
                location: _location.text.trim(),
                notes: _notes.text.trim(),
                recurrence: _recurrence,
              );
              if (_customEventColor != null) {
                await TempoColorStore.instance.setEventColor(newId, _customEventColor);
              }
            } else {
              await widget.service.updateEvent(widget.existing!.copyWith(
                title: t,
                startAt: _start.toUtc(),
                endAt: safeEnd.toUtc(),
                category: _category,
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
              items: [for (final m in durations) DropdownMenuItem(value: m, child: Text('$m min'))],
              onChanged: (v) => setState(() => _mins = v ?? 30),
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
              items: const [
                DropdownMenuItem(value: 7, child: Text('Last 7 days')),
                DropdownMenuItem(value: 30, child: Text('Last 30 days')),
                DropdownMenuItem(value: 90, child: Text('Last 90 days')),
                DropdownMenuItem(value: 0, child: Text('All time')),
              ],
              onChanged: (v) => setState(() => _rangeDays = v ?? 7),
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
