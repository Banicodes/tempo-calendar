import 'dart:async';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import '../models/models.dart';
import '../services/auth_sync_service.dart';
import '../services/notification_service.dart';
import '../services/report_engine.dart';

class HomeShell extends StatefulWidget {
  final AuthSyncService service;
  const HomeShell({super.key, required this.service});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  int _tab = 0;
  Timer? _pomoTimer;
  static const _defaultPomoSecs = 25 * 60;
  int _secondsLeft = _defaultPomoSecs;
  DateTime? _pomoEndTime;
  bool _running = false;
  bool _generatingToken = false;
  final _focusTitle = TextEditingController(text: 'Deep Work');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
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
    if (state == AppLifecycleState.resumed && _running && _pomoEndTime != null) {
      _syncPomoClock();
    }
  }

  void _syncPomoClock() {
    if (!_running || _pomoEndTime == null || !mounted) return;
    final rem = _pomoEndTime!.difference(DateTime.now()).inSeconds;
    if (rem <= 0) {
      _pomoTimer?.cancel();
      _pomoEndTime = null;
      setState(() {
        _running = false;
        _secondsLeft = _defaultPomoSecs;
      });
      final title = _focusTitle.text.trim().isEmpty ? 'Focus' : _focusTitle.text.trim();
      widget.service.logFocus(title, 25);
    } else {
      setState(() => _secondsLeft = rem.clamp(0, _defaultPomoSecs));
    }
  }

  void _toggleTimer() {
    if (_running) {
      _pomoTimer?.cancel();
      if (_pomoEndTime != null) {
        _secondsLeft = _pomoEndTime!.difference(DateTime.now()).inSeconds.clamp(1, _defaultPomoSecs);
      }
      _pomoEndTime = null;
      setState(() => _running = false);
      return;
    }
    _pomoEndTime = DateTime.now().add(Duration(seconds: _secondsLeft));
    setState(() => _running = true);
    _pomoTimer?.cancel();
    _pomoTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      _syncPomoClock();
    });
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
            title: Text('Tempo · ${NotificationService.instance.localTzName}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            actions: [
              if (widget.service.isSignedIn)
                const Padding(
                  padding: EdgeInsets.only(right: 12),
                  child: Chip(
                    avatar: Icon(Icons.bolt, size: 16, color: Colors.green),
                    label: Text('Live', style: TextStyle(fontSize: 12)),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
            ],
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
        return Card(
          child: ListTile(
            onTap: () => _openEventDialog(existing: e),
            leading: Icon(Icons.event, color: cs.primary),
            title: Text(e.title, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text('${DateFormat.MMMd().format(s)} · ${DateFormat.jm().format(s)}–${DateFormat.jm().format(en)} · ${e.category}${e.location.isNotEmpty ? " · ${e.location}" : ""}'),
            trailing: IconButton(
              icon: const Icon(Icons.delete_outline, size: 20),
              onPressed: () async {
                await widget.service.deleteEvent(e);
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('Deleted "${e.title}"'),
                    action: SnackBarAction(label: 'Undo', onPressed: () => widget.service.restoreEvent(e)),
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
            leading: Checkbox(value: t.done, onChanged: (_) => widget.service.toggleTask(t)),
            title: Text(t.title, style: TextStyle(decoration: t.done ? TextDecoration.lineThrough : null)),
            subtitle: Text('${t.priority} · ${t.durationMins}m · ${t.recurrence}${t.streak > 0 ? " · 🔥 ${t.streak}" : ""}'),
            trailing: IconButton(
              icon: const Icon(Icons.delete_outline, size: 20),
              onPressed: () async {
                await widget.service.deleteTask(t);
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('Deleted "${t.title}"'),
                    action: SnackBarAction(label: 'Undo', onPressed: () => widget.service.restoreTask(t)),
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
              TextField(controller: _focusTitle, textAlign: TextAlign.center, decoration: const InputDecoration(labelText: 'Focus session', border: OutlineInputBorder())),
              const SizedBox(height: 24),
              Text('$mm:$ss', style: const TextStyle(fontSize: 64, fontWeight: FontWeight.bold, fontFeatures: [FontFeature.tabularFigures()])),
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
                    onPressed: () {
                      _pomoTimer?.cancel();
                      _pomoEndTime = null;
                      setState(() {
                        _running = false;
                        _secondsLeft = _defaultPomoSecs;
                      });
                    },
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
    final reps = widget.service.reports;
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
                        onPressed: () => widget.service.deleteReport(rep),
                      ),
                  ],
                ),
                Text(
                  '${rep.source} · by ${rep.groupBy} · ${rep.metric} · ${rep.rangeDays == 0 ? "All time" : "Last ${rep.rangeDays}d"}',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: 16),
                if (data.isEmpty)
                  const Padding(padding: EdgeInsets.symmetric(vertical: 20), child: Text('No data in this range yet.'))
                else
                  SizedBox(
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
                                  width: data.length > 6 ? 12 : 22,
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
                              getTitlesWidget: (v, _) => Text(
                                rep.metric == 'count' ? v.toInt().toString() : '${v.toStringAsFixed(1)}h',
                                style: const TextStyle(fontSize: 10),
                              ),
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
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildSettings() {
    final cs = Theme.of(context).colorScheme;
    final user = widget.service.currentUser;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        ListTile(
          leading: Icon(Icons.verified_user, color: cs.primary),
          title: Text(user != null ? 'Signed in: ${user.email}' : 'Offline Mode (Local Only)'),
          subtitle: Text(user != null ? 'Realtime WebSocket sync active · RLS isolated to your account' : 'Sign in to enable instant cross-device sync'),
        ),
        if (widget.service.lastError != null)
          Card(
            color: cs.errorContainer,
            child: ListTile(
              title: Text(widget.service.lastError!, style: TextStyle(color: cs.onErrorContainer, fontSize: 12)),
              trailing: IconButton(icon: Icon(Icons.close, color: cs.onErrorContainer, size: 18), onPressed: widget.service.clearError),
            ),
          ),
        if (user != null)
          ListTile(
            leading: const Icon(Icons.sync),
            title: Text(widget.service.syncing ? 'Syncing...' : 'Sync Now'),
            onTap: widget.service.syncing ? null : widget.service.refreshNow,
          ),
        const Divider(),
        ListTile(
          leading: const Icon(Icons.notifications_active),
          title: const Text('Test Native Notification'),
          onTap: () => NotificationService.instance.showNow(title: 'Tempo Calendar', body: 'Native OS notifications are working!'),
        ),
        if (user != null)
          ListTile(
            leading: const Icon(Icons.key),
            title: Text(_generatingToken ? 'Generating token...' : 'Generate AI Assistant Token'),
            subtitle: const Text('Give to Gemini chat to read/edit your tasks securely'),
            onTap: _generatingToken
                ? null
                : () async {
                    setState(() => _generatingToken = true);
                    try {
                      final tok = await widget.service.generateAiToken();
                      if (!mounted) return;
                      showDialog(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: const Text('Copy AI Token (shown once)'),
                          content: SelectableText(tok),
                          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done'))],
                        ),
                      );
                    } catch (e) {
                      if (!mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
                    } finally {
                      if (mounted) setState(() => _generatingToken = false);
                    }
                  },
          ),
        if (user != null)
          ListTile(
            leading: Icon(Icons.block, color: cs.error),
            title: const Text('Revoke All AI Tokens'),
            onTap: () async {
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
              if (confirm != true) return;
              try {
                await widget.service.revokeAllAiTokens();
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('All AI tokens revoked.')));
              } catch (e) {
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Revoke failed: $e')));
              }
            },
          ),
        if (user != null)
          ListTile(
            leading: Icon(Icons.logout, color: cs.error),
            title: const Text('Sign Out'),
            onTap: () async {
              try {
                await widget.service.signOut();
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
    await showDialog(
      context: context,
      builder: (_) => _EventDialog(service: widget.service, existing: existing),
    );
  }

  Future<void> _openTaskDialog({TempoTask? existing}) async {
    await showDialog(
      context: context,
      builder: (_) => _TaskDialog(service: widget.service, existing: existing),
    );
  }

  Future<void> _openReportDialog() async {
    await showDialog(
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
  late final TextEditingController _title;
  late final TextEditingController _location;
  late DateTime _start;
  late DateTime _end;
  late String _category;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    final now = DateTime.now();
    _title = TextEditingController(text: e?.title ?? '');
    _location = TextEditingController(text: e?.location ?? '');
    _start = e?.startAt.toLocal() ?? now.add(const Duration(minutes: 30));
    _end = e?.endAt.toLocal() ?? now.add(const Duration(minutes: 90));
    _category = e?.category ?? 'focus';
  }

  @override
  void dispose() {
    _title.dispose();
    _location.dispose();
    super.dispose();
  }

  Future<void> _pickStart() async {
    final d = await showDatePicker(context: context, initialDate: _start, firstDate: DateTime(2020), lastDate: DateTime(2035));
    if (d == null || !mounted) return;
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_start));
    if (t == null || !mounted) return;
    final nextStart = DateTime(d.year, d.month, d.day, t.hour, t.minute);
    final dur = _end.difference(_start).inMinutes.clamp(15, 1440);
    setState(() {
      _start = nextStart;
      _end = nextStart.add(Duration(minutes: dur));
    });
  }

  Future<void> _pickEnd() async {
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_end));
    if (t == null || !mounted) return;
    final nextEnd = DateTime(_start.year, _start.month, _start.day, t.hour, t.minute);
    setState(() => _end = nextEnd.isAfter(_start) ? nextEnd : _start.add(const Duration(minutes: 30)));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing == null ? 'New Event' : 'Edit Event'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: _title, decoration: const InputDecoration(labelText: 'Title')),
            const SizedBox(height: 8),
            TextField(controller: _location, decoration: const InputDecoration(labelText: 'Location (optional)')),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              value: _category,
              decoration: const InputDecoration(labelText: 'Category'),
              items: const [
                DropdownMenuItem(value: 'focus', child: Text('Focus')),
                DropdownMenuItem(value: 'work', child: Text('Work')),
                DropdownMenuItem(value: 'study', child: Text('Study')),
                DropdownMenuItem(value: 'meeting', child: Text('Meeting')),
                DropdownMenuItem(value: 'personal', child: Text('Personal')),
              ],
              onChanged: (v) => setState(() => _category = v ?? 'focus'),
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
              trailing: Text(DateFormat.jm().format(_end)),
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
            if (t.isNotEmpty) {
              if (widget.existing == null) {
                widget.service.addEvent(title: t, startLocal: _start, endLocal: _end, category: _category, location: _location.text.trim());
              } else {
                widget.service.updateEvent(widget.existing!.copyWith(
                  title: t,
                  startAt: _start.toUtc(),
                  endAt: _end.toUtc(),
                  category: _category,
                  location: _location.text.trim(),
                ));
              }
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
  late final TextEditingController _title;
  late String _priority;
  late int _mins;
  late String _recurrence;

  @override
  void initState() {
    super.initState();
    final t = widget.existing;
    _title = TextEditingController(text: t?.title ?? '');
    _priority = t?.priority ?? 'P2';
    _mins = t?.durationMins ?? 30;
    _recurrence = t?.recurrence ?? 'none';
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing == null ? 'New Task' : 'Edit Task'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: _title, decoration: const InputDecoration(labelText: 'Task title')),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              value: _priority,
              decoration: const InputDecoration(labelText: 'Priority'),
              items: const [
                DropdownMenuItem(value: 'P1', child: Text('P1 (High)')),
                DropdownMenuItem(value: 'P2', child: Text('P2 (Medium)')),
                DropdownMenuItem(value: 'P3', child: Text('P3 (Low)')),
              ],
              onChanged: (v) => setState(() => _priority = v ?? 'P2'),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<int>(
              value: [15, 30, 45, 60, 90, 120].contains(_mins) ? _mins : 30,
              decoration: const InputDecoration(labelText: 'Duration'),
              items: const [
                DropdownMenuItem(value: 15, child: Text('15 min')),
                DropdownMenuItem(value: 30, child: Text('30 min')),
                DropdownMenuItem(value: 45, child: Text('45 min')),
                DropdownMenuItem(value: 60, child: Text('60 min')),
                DropdownMenuItem(value: 90, child: Text('90 min')),
                DropdownMenuItem(value: 120, child: Text('120 min')),
              ],
              onChanged: (v) => setState(() => _mins = v ?? 30),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              value: _recurrence,
              decoration: const InputDecoration(labelText: 'Recurrence'),
              items: const [
                DropdownMenuItem(value: 'none', child: Text('None')),
                DropdownMenuItem(value: 'daily', child: Text('Daily')),
                DropdownMenuItem(value: 'weekly', child: Text('Weekly')),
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
            if (t.isNotEmpty) {
              if (widget.existing == null) {
                widget.service.addTask(t, mins: _mins, priority: _priority, recurrence: _recurrence);
              } else {
                widget.service.updateTask(widget.existing!.copyWith(
                  title: t,
                  durationMins: _mins,
                  priority: _priority,
                  recurrence: _recurrence,
                ));
              }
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
    if (!groupOptions.any((item) => item.value == _groupBy)) {
      _groupBy = groupOptions.first.value!;
    }
    return AlertDialog(
      title: const Text('New Programmable Report'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: _title, decoration: const InputDecoration(labelText: 'Report Title')),
            DropdownButtonFormField<String>(
              value: _source,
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
              value: _groupBy,
              decoration: const InputDecoration(labelText: 'Group By'),
              items: groupOptions,
              onChanged: (v) => setState(() => _groupBy = v ?? groupOptions.first.value!),
            ),
            DropdownButtonFormField<String>(
              value: _metric,
              decoration: const InputDecoration(labelText: 'Metric'),
              items: const [
                DropdownMenuItem(value: 'hours', child: Text('Hours')),
                DropdownMenuItem(value: 'count', child: Text('Count')),
              ],
              onChanged: (v) => setState(() => _metric = v ?? 'hours'),
            ),
            DropdownButtonFormField<int>(
              value: _rangeDays,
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
            if (_title.text.trim().isNotEmpty) {
              widget.service.addReport(ReportConfig(
                id: const Uuid().v4(),
                title: _title.text.trim(),
                source: _source,
                groupBy: _groupBy,
                metric: _metric,
                rangeDays: _rangeDays,
                updatedAt: DateTime.now().toUtc(),
              ));
            }
            Navigator.pop(context);
          },
          child: const Text('Create'),
        ),
      ],
    );
  }
}
