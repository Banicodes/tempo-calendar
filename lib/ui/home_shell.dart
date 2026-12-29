import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import '../models/models.dart';
import '../services/auth_sync_service.dart';
import '../services/notification_service.dart';
import '../services/report_engine.dart';

class HomeShell extends StatefulWidget {
  final AuthSyncService service;
  final VoidCallback? onRequestSignIn;
  const HomeShell({super.key, required this.service, this.onRequestSignIn});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  static const _defaultPomoSecs = 25 * 60;
  static const _pomoEndKey = 'tempo_pomo_v4_end_ms';
  static const _pomoSecsKey = 'tempo_pomo_v4_secs_left';
  static const _pomoTitleKey = 'tempo_pomo_v4_title';

  int _tab = 0;
  Timer? _pomoTimer;
  int _secondsLeft = _defaultPomoSecs;
  DateTime? _pomoEndTime;
  bool _running = false;
  bool _generatingToken = false;
  bool _revokingTokens = false;
  final _focusTitle = TextEditingController(text: 'Deep Work');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_restorePomodoroState());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pomoTimer?.cancel();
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

  Future<void> _restorePomodoroState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedTitle = prefs.getString(_pomoTitleKey);
      if (savedTitle != null && savedTitle.trim().isNotEmpty && (_focusTitle.text.trim().isEmpty || _focusTitle.text == 'Deep Work') && mounted) {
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
            _secondsLeft = _defaultPomoSecs;
          });
          await _completePomodoroSession();
        } else {
          if (!mounted) return;
          setState(() {
            _pomoEndTime = endAt;
            _running = true;
            _secondsLeft = ((remMs + 999) ~/ 1000).clamp(1, _defaultPomoSecs);
          });
          _startTicker();
        }
      } else if (savedSecs != null && savedSecs > 0 && savedSecs < _defaultPomoSecs) {
        if (!mounted) return;
        setState(() {
          _running = false;
          _pomoEndTime = null;
          _secondsLeft = savedSecs.clamp(1, _defaultPomoSecs);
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
    try {
      await widget.service.logFocus(title, 25);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Logged 25m focus session: "$title"')),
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
        _secondsLeft = _defaultPomoSecs;
      });
      unawaited(_clearPomodoroPersistence());
      unawaited(NotificationService.instance.cancelPomodoroEnd());
      unawaited(_completePomodoroSession());
    } else {
      setState(() => _secondsLeft = rem.clamp(1, _defaultPomoSecs));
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
      _secondsLeft = rem.clamp(1, _defaultPomoSecs);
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
      _secondsLeft = _defaultPomoSecs;
    });
    unawaited(_clearPomodoroPersistence());
    unawaited(NotificationService.instance.cancelPomodoroEnd());
  }

  Widget _buildStatusChip() {
    if (!widget.service.isSignedIn) {
      return const Padding(
        padding: EdgeInsets.only(right: 12),
        child: Chip(
          avatar: Icon(Icons.cloud_off, size: 16, color: Colors.grey),
          label: Text('Offline', style: TextStyle(fontSize: 12)),
          visualDensity: VisualDensity.compact,
        ),
      );
    }
    final live = widget.service.realtimeConnected;
    return Padding(
      padding: const EdgeInsets.only(right: 12),
      child: Chip(
        avatar: Icon(
          live ? Icons.bolt : Icons.sync_problem,
          size: 16,
          color: live ? Colors.green : Colors.amber,
        ),
        label: Text(live ? 'Live' : 'Reconnecting', style: const TextStyle(fontSize: 12)),
        visualDensity: VisualDensity.compact,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 760;
    const destinations = [
      NavigationDestination(icon: Icon(Icons.calendar_today_outlined), selectedIcon: Icon(Icons.calendar_today), label: 'Calendar'),
      NavigationDestination(icon: Icon(Icons.check_box_outlined), selectedIcon: Icon(Icons.check_box), label: 'Tasks'),
      NavigationDestination(icon: Icon(Icons.timer_outlined), selectedIcon: Icon(Icons.timer), label: 'Focus'),
      NavigationDestination(icon: Icon(Icons.bar_chart_outlined), selectedIcon: Icon(Icons.bar_chart), label: 'Reports'),
      NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Sync'),
    ];

    return AnimatedBuilder(
      animation: widget.service,
      builder: (_, __) {
        final pages = [
          _buildCalendar(),
          _buildTasks(),
          _buildFocus(),
          _buildReports(),
          _buildSettings(),
        ];
        final body = IndexedStack(index: _tab, children: pages);
        return Scaffold(
          appBar: AppBar(
            title: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Image.asset('assets/icon/tempo_icon.png', width: 24, height: 24, fit: BoxFit.cover),
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    'Tempo · ${NotificationService.instance.localTzName}',
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            actions: [_buildStatusChip()],
          ),
          body: wide
              ? Row(
                  children: [
                    NavigationRail(
                      selectedIndex: _tab,
                      onDestinationSelected: (i) => setState(() => _tab = i),
                      labelType: NavigationRailLabelType.all,
                      destinations: const [
                        NavigationRailDestination(icon: Icon(Icons.calendar_today_outlined), selectedIcon: Icon(Icons.calendar_today), label: Text('Calendar')),
                        NavigationRailDestination(icon: Icon(Icons.check_box_outlined), selectedIcon: Icon(Icons.check_box), label: Text('Tasks')),
                        NavigationRailDestination(icon: Icon(Icons.timer_outlined), selectedIcon: Icon(Icons.timer), label: Text('Focus')),
                        NavigationRailDestination(icon: Icon(Icons.bar_chart_outlined), selectedIcon: Icon(Icons.bar_chart), label: Text('Reports')),
                        NavigationRailDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: Text('Sync')),
                      ],
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(child: body),
                  ],
                )
              : body,
          bottomNavigationBar: wide
              ? null
              : NavigationBar(selectedIndex: _tab, onDestinationSelected: (i) => setState(() => _tab = i), destinations: destinations),
          floatingActionButton: _tab == 0
              ? FloatingActionButton.extended(onPressed: () => _openEventDialog(), icon: const Icon(Icons.add), label: const Text('Event'))
              : _tab == 1
                  ? FloatingActionButton.extended(onPressed: () => _openTaskDialog(), icon: const Icon(Icons.add_task), label: const Text('Task'))
                  : _tab == 3
                      ? FloatingActionButton.extended(onPressed: _openReportDialog, icon: const Icon(Icons.add_chart), label: const Text('Report'))
                      : null,
        );
      },
    );
  }

  Widget _buildCalendar() {
    final cs = Theme.of(context).colorScheme;
    final evs = widget.service.events;
    if (evs.isEmpty) {
      return const Center(child: Text('No events yet. Tap + Event to schedule.'));
    }
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: evs.length,
      itemBuilder: (_, i) {
        final e = evs[i];
        final s = e.startAt.toLocal();
        final en = e.endAt.toLocal();
        final sameDay = s.year == en.year && s.month == en.month && s.day == en.day;
        final timeRange = sameDay
            ? '${DateFormat.MMMd().format(s)} · ${DateFormat.jm().format(s)}–${DateFormat.jm().format(en)}'
            : '${DateFormat('MMM d, jm').format(s)} – ${DateFormat('MMM d, jm').format(en)}';
        final recBadge = e.recurrence.trim().toLowerCase() != 'none' ? ' · ↻ ${e.recurrence}' : '';
        return Card(
          child: ListTile(
            onTap: () => _openEventDialog(existing: e),
            leading: Icon(Icons.event, color: cs.primary),
            title: Text(e.title, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text('$timeRange · ${e.category}$recBadge${e.location.isNotEmpty ? " · ${e.location}" : ""}'),
            trailing: IconButton(
              icon: const Icon(Icons.delete_outline, size: 20),
              onPressed: () {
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
              },
            ),
          ),
        );
      },
    );
  }

  Widget _buildTasks() {
    final tasks = widget.service.tasks;
    if (tasks.isEmpty) {
      return const Center(child: Text('No tasks yet. Tap + Task to add one.'));
    }
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: tasks.length,
      itemBuilder: (_, i) {
        final t = tasks[i];
        return Card(
          child: ListTile(
            onTap: () => _openTaskDialog(existing: t),
            leading: Checkbox(value: t.done, onChanged: (_) => unawaited(widget.service.toggleTask(t))),
            title: Text(t.title, style: TextStyle(decoration: t.done ? TextDecoration.lineThrough : null)),
            subtitle: Text('${t.priority} · ${t.durationMins}m · ${t.recurrence}${t.streak > 0 ? " · 🔥 ${t.streak}" : ""}'),
            trailing: IconButton(
              icon: const Icon(Icons.delete_outline, size: 20),
              onPressed: () {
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
              },
            ),
          ),
        );
      },
    );
  }

  Widget _buildFocus() {
    final mm = (_secondsLeft ~/ 60).toString().padLeft(2, '0');
    final ss = (_secondsLeft % 60).toString().padLeft(2, '0');
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _focusTitle,
                textAlign: TextAlign.center,
                onChanged: (_) {
                  if (_running || _secondsLeft < _defaultPomoSecs) {
                    unawaited(_persistPomodoroState());
                  }
                },
                decoration: const InputDecoration(labelText: 'Focus session', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 24),
              Text(
                '$mm:$ss',
                style: const TextStyle(fontSize: 64, fontWeight: FontWeight.bold, fontFeatures: [FontFeature.tabularFigures()]),
              ),
              const SizedBox(height: 24),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: _toggleTimer,
                    icon: Icon(_running ? Icons.pause : Icons.play_arrow),
                    label: Text(_running ? 'Pause' : 'Start'),
                  ),
                  const SizedBox(width: 12),
                  OutlinedButton(
                    onPressed: _resetTimer,
                    child: const Text('Reset'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildReports() {
    final cs = Theme.of(context).colorScheme;
    final reps = widget.service.allReports;
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: reps.length,
      itemBuilder: (_, i) {
        final rep = reps[i];
        final data = ReportEngine.compute(rep, widget.service.events, widget.service.tasks, widget.service.focusLogs);
        final maxVal = data.fold<double>(0, (m, b) => b.value > m ? b.value : m);
        return Card(
          margin: const EdgeInsets.only(bottom: 16),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(child: Text(rep.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold))),
                    if (!rep.isBuiltIn)
                      IconButton(
                        icon: const Icon(Icons.delete_outline, size: 18),
                        onPressed: () => unawaited(widget.service.deleteReport(rep)),
                      ),
                  ],
                ),
                Text(
                  '${rep.source} · by ${rep.groupBy} · ${rep.metric} · ${rep.rangeDays <= 0 ? "All time" : "Last ${rep.rangeDays}d"}',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: 16),
                if (data.isEmpty)
                  const Padding(padding: EdgeInsets.symmetric(vertical: 20), child: Text('No data in this range yet.'))
                else
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final minWidth = math.max(constraints.maxWidth, data.length * 64.0);
                      final countInterval = math.max(1.0, ((maxVal <= 0 ? 1.0 : maxVal * 1.2) / 4).ceilToDouble());
                      return SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: SizedBox(
                          width: minWidth,
                          height: 190,
                          child: BarChart(
                            BarChartData(
                              minY: 0,
                              maxY: maxVal <= 0 ? 1 : maxVal * 1.2,
                              barGroups: [
                                for (int j = 0; j < data.length; j++)
                                  BarChartGroupData(
                                    x: j,
                                    barRods: [
                                      BarChartRodData(
                                        toY: data[j].value,
                                        width: 22,
                                        color: cs.primary,
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                    ],
                                  ),
                              ],
                              titlesData: FlTitlesData(
                                leftTitles: AxisTitles(
                                  sideTitles: SideTitles(
                                    showTitles: true,
                                    reservedSize: 40,
                                    interval: rep.metric == 'count' ? countInterval : null,
                                    getTitlesWidget: (v, _) {
                                      if (rep.metric == 'count' && v % 1 != 0) return const SizedBox.shrink();
                                      return Text(
                                        rep.metric == 'count' ? v.toInt().toString() : '${v.toStringAsFixed(1)}h',
                                        style: const TextStyle(fontSize: 10),
                                      );
                                    },
                                  ),
                                ),
                                bottomTitles: AxisTitles(
                                  sideTitles: SideTitles(
                                    showTitles: true,
                                    reservedSize: 28,
                                    getTitlesWidget: (v, meta) {
                                      final idx = v.toInt();
                                      if (v % 1 != 0 || idx < 0 || idx >= data.length) return const SizedBox.shrink();
                                      return SideTitleWidget(
                                        axisSide: meta.axisSide,
                                        space: 6,
                                        child: ConstrainedBox(
                                          constraints: const BoxConstraints(maxWidth: 56),
                                          child: Text(data[idx].label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 10)),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                                topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                                rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _openCreateTokenDialog() async {
    final labelCtrl = TextEditingController(text: 'Gemini Chat');
    bool scopeRead = true;
    bool scopeWrite = true;
    bool scopeDelete = false;
    int expiresInDays = 90;

    final cfg = await showDialog<({String label, List<String> scopes, int days})>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('New AI Assistant Token'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: labelCtrl,
                  decoration: const InputDecoration(labelText: 'Token Label'),
                ),
                const SizedBox(height: 12),
                const Text('Permissions', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('Read events, tasks & focus logs'),
                  value: scopeRead,
                  onChanged: (v) => setLocal(() => scopeRead = v ?? true),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('Write (create & update items)'),
                  value: scopeWrite,
                  onChanged: (v) => setLocal(() => scopeWrite = v ?? false),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('Delete items'),
                  value: scopeDelete,
                  onChanged: (v) => setLocal(() => scopeDelete = v ?? false),
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<int>(
                  value: expiresInDays,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Expires In'),
                  items: const [
                    DropdownMenuItem(value: 7, child: Text('7 days')),
                    DropdownMenuItem(value: 30, child: Text('30 days')),
                    DropdownMenuItem(value: 90, child: Text('90 days')),
                    DropdownMenuItem(value: 365, child: Text('1 year')),
                  ],
                  onChanged: (v) => setLocal(() => expiresInDays = v ?? 90),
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
                if (scopes.isEmpty) scopes.add('read');
                Navigator.pop(ctx, (
                  label: labelCtrl.text.trim().isEmpty ? 'Gemini Chat' : labelCtrl.text.trim(),
                  scopes: scopes,
                  days: expiresInDays,
                ));
              },
              child: const Text('Generate'),
            ),
          ],
        ),
      ),
    );
    labelCtrl.dispose();
    if (cfg == null || !mounted || !widget.service.isSignedIn) return;

    setState(() => _generatingToken = true);
    try {
      final tok = await widget.service.generateAiToken(
        label: cfg.label,
        scopes: cfg.scopes,
        expiresInDays: cfg.days,
      );
      if (!mounted || tok == null) return;
      bool copied = false;
      String? copyErr;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setLocal) => AlertDialog(
            title: const Text('Copy AI Token (shown once)'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(tok, style: const TextStyle(fontFamily: 'monospace')),
                const SizedBox(height: 8),
                Text(
                  'Scopes: ${cfg.scopes.join(', ')} · Expires in ${cfg.days}d',
                  style: const TextStyle(fontSize: 12),
                ),
                if (copied)
                  const Padding(
                    padding: EdgeInsets.only(top: 6),
                    child: Text('Copied to clipboard.', style: TextStyle(color: Colors.green, fontSize: 12)),
                  ),
                if (copyErr != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(copyErr!, style: const TextStyle(color: Colors.red, fontSize: 12)),
                  ),
              ],
            ),
            actions: [
              TextButton.icon(
                onPressed: () async {
                  try {
                    await Clipboard.setData(ClipboardData(text: tok));
                    if (!ctx.mounted) return;
                    setLocal(() {
                      copied = true;
                      copyErr = null;
                    });
                  } catch (_) {
                    if (!ctx.mounted) return;
                    setLocal(() => copyErr = 'Clipboard unavailable; select and copy manually.');
                  }
                },
                icon: Icon(copied ? Icons.check : Icons.copy, size: 18),
                label: Text(copied ? 'Copied' : 'Copy'),
              ),
              FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done')),
            ],
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error generating token: $e')));
    } finally {
      if (mounted) setState(() => _generatingToken = false);
    }
  }

  Future<void> _openManageTokensDialog() async {
    List<AiTokenInfo> tokens = [];
    String? loadErr;
    bool startedFetch = false;
    bool isLoading = true;
    final revokingIds = <String>{};

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          if (!startedFetch) {
            startedFetch = true;
            widget.service.listAiTokens().then((list) {
              if (!ctx.mounted) return;
              setLocal(() {
                tokens = list;
                loadErr = null;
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
                  ? const Padding(
                      padding: EdgeInsets.symmetric(vertical: 20),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (loadErr != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(loadErr!, style: TextStyle(color: Theme.of(ctx).colorScheme.error, fontSize: 12)),
                                ),
                                TextButton(
                                  onPressed: () {
                                    setLocal(() {
                                      isLoading = true;
                                      loadErr = null;
                                    });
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
                                  },
                                  child: const Text('Retry'),
                                ),
                              ],
                            ),
                          ),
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
                                  subtitle: Text(
                                    '${tok.scopes.join(', ')} · ${tok.isExpired ? "Expired" : "Expires $exp"}',
                                    style: const TextStyle(fontSize: 12),
                                  ),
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
                                                loadErr = null;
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
            actions: [
              FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
            ],
          );
        },
      ),
    );
  }

  Widget _buildSettings() {
    final cs = Theme.of(context).colorScheme;
    final signedIn = widget.service.isSignedIn;
    final email = widget.service.userEmail;
    final pending = widget.service.pendingOutboxCount;

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        ListTile(
          leading: Icon(Icons.verified_user, color: cs.primary),
          title: Text(signedIn ? 'Signed in: ${email ?? "Account"}' : 'Offline Mode (Local Only)'),
          subtitle: Text(
            signedIn
                ? (widget.service.realtimeConnected
                    ? 'Realtime WebSocket sync active · RLS isolated to your account'
                    : 'Reconnecting realtime sync...${pending > 0 ? " ($pending queued)" : ""}')
                : 'Sign in to sync your local data across devices',
          ),
        ),
        if (!signedIn && widget.service.onlineEnabled && widget.onRequestSignIn != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: FilledButton.icon(
              onPressed: widget.onRequestSignIn,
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
          leading: const Icon(Icons.notifications_active),
          title: const Text('Test Native Notification'),
          onTap: () => NotificationService.instance.showNow(title: 'Tempo Calendar', body: 'Native OS notifications are working!'),
        ),
        if (Platform.isAndroid)
          ListTile(
            leading: const Icon(Icons.alarm),
            title: const Text('Enable Exact Alarm Reminders'),
            subtitle: const Text('Grant exact alarm permission for on-time event & focus alerts'),
            onTap: () => NotificationService.instance.requestExactAlarmsPermission(),
          ),
        if (signedIn)
          ListTile(
            leading: const Icon(Icons.key),
            title: Text(_generatingToken ? 'Generating token...' : 'Generate AI Assistant Token'),
            subtitle: const Text('Scoped & expiring token for Gemini or automation'),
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
                      builder: (ctx) => AlertDialog(
                        title: const Text('Revoke all AI tokens?'),
                        content: const Text('Any assistant using your existing Tempo AI tokens will immediately lose access.'),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Revoke All')),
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
                    builder: (ctx) => AlertDialog(
                      title: const Text('Unsynced changes remaining'),
                      content: Text(
                        '${widget.service.pendingOutboxCount} change(s) could not be uploaded yet. '
                        'Signing out now will discard them.',
                      ),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Discard & Sign Out')),
                      ],
                    ),
                  );
                  if (force == true && mounted) {
                    await widget.service.signOut(force: true);
                  }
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

  Future<void> _openEventDialog({TempoEvent? existing}) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _EventDialog(service: widget.service, existing: existing),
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

class _EventDialog extends StatefulWidget {
  final AuthSyncService service;
  final TempoEvent? existing;
  const _EventDialog({required this.service, this.existing});

  @override
  State<_EventDialog> createState() => _EventDialogState();
}

class _EventDialogState extends State<_EventDialog> {
  static const _baseCategories = ['focus', 'work', 'study', 'meeting', 'personal'];
  static const _baseRecurrences = ['none', 'daily', 'weekly'];
  late final TextEditingController _title;
  late final TextEditingController _location;
  late DateTime _start;
  late DateTime _end;
  late String _category;
  late String _recurrence;
  String? _titleError;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    final now = DateTime.now();
    _title = TextEditingController(text: e?.title ?? '');
    _location = TextEditingController(text: e?.location ?? '');
    _start = e?.startAt.toLocal() ?? now.add(const Duration(minutes: 30));
    _end = e?.endAt.toLocal() ?? now.add(const Duration(minutes: 90));
    _category = (e != null && e.category.trim().isNotEmpty) ? e.category.trim() : 'focus';
    _recurrence = (e != null && e.recurrence.trim().isNotEmpty) ? e.recurrence.trim() : 'none';
  }

  @override
  void dispose() {
    _title.dispose();
    _location.dispose();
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

  String _cap(String s) => s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

  @override
  Widget build(BuildContext context) {
    final categories = [..._baseCategories, if (!_baseCategories.contains(_category)) _category];
    final recurrences = [..._baseRecurrences, if (!_baseRecurrences.contains(_recurrence)) _recurrence];

    return AlertDialog(
      title: Text(widget.existing == null ? 'New Event' : 'Edit Event'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _title,
              decoration: InputDecoration(labelText: 'Title', errorText: _titleError),
              onChanged: (_) {
                if (_titleError != null) setState(() => _titleError = null);
              },
            ),
            const SizedBox(height: 8),
            TextField(controller: _location, decoration: const InputDecoration(labelText: 'Location (optional)')),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              value: _category,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Category'),
              items: [
                for (final c in categories) DropdownMenuItem(value: c, child: Text(_cap(c))),
              ],
              onChanged: (v) => setState(() => _category = v ?? 'focus'),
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
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            final t = _title.text.trim();
            if (!AuthSyncService.hasVisibleText(t)) {
              setState(() => _titleError = 'Please enter a title');
              return;
            }
            if (widget.existing == null) {
              unawaited(widget.service.addEvent(
                title: t,
                startLocal: _start,
                endLocal: _end,
                category: _category,
                location: _location.text.trim(),
                recurrence: _recurrence,
              ));
            } else {
              final safeEnd = !_end.isAfter(_start) ? _start.add(const Duration(hours: 1)) : _end;
              unawaited(widget.service.updateEvent(widget.existing!.copyWith(
                title: t,
                startAt: _start.toUtc(),
                endAt: safeEnd.toUtc(),
                category: _category,
                location: _location.text.trim(),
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
              ],
              onChanged: (v) => setState(() => _mins = v ?? 30),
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
    final effectiveGroupBy = groupOptions.any((item) => item.value == _groupBy)
        ? _groupBy
        : groupOptions.first.value!;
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
