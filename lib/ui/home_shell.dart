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

class _HomeShellState extends State<HomeShell> {
  int _tab = 0;
  Timer? _pomoTimer;
  int _secondsLeft = 25 * 60;
  bool _running = false;
  final _focusTitle = TextEditingController(text: 'Deep Work');

  @override
  void dispose() {
    _pomoTimer?.cancel();
    _focusTitle.dispose();
    super.dispose();
  }

  void _toggleTimer() {
    if (_running) {
      _pomoTimer?.cancel();
      setState(() => _running = false);
      return;
    }
    setState(() => _running = true);
    _pomoTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (_secondsLeft <= 1) {
        t.cancel();
        setState(() { _running = false; _secondsLeft = 25 * 60; });
        widget.service.logFocus(_focusTitle.text.trim().isEmpty ? 'Focus' : _focusTitle.text.trim(), 25);
      } else {
        setState(() => _secondsLeft--);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.of(context).size.width >= 760;
    final pages = [
      _buildCalendar(),
      _buildTasks(),
      _buildFocus(),
      _buildReports(),
      _buildSettings(),
    ];

    final destinations = const [
      NavigationDestination(icon: Icon(Icons.calendar_today_outlined), selectedIcon: Icon(Icons.calendar_today), label: 'Calendar'),
      NavigationDestination(icon: Icon(Icons.check_box_outlined), selectedIcon: Icon(Icons.check_box), label: 'Tasks'),
      NavigationDestination(icon: Icon(Icons.timer_outlined), selectedIcon: Icon(Icons.timer), label: 'Focus'),
      NavigationDestination(icon: Icon(Icons.bar_chart_outlined), selectedIcon: Icon(Icons.bar_chart), label: 'Reports'),
      NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Sync'),
    ];

    return AnimatedBuilder(
      animation: widget.service,
      builder: (_, __) => Scaffold(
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
                  Expanded(child: pages[_tab]),
                ],
              )
            : pages[_tab],
        bottomNavigationBar: wide
            ? null
            : NavigationBar(selectedIndex: _tab, onDestinationSelected: (i) => setState(() => _tab = i), destinations: destinations),
        floatingActionButton: _tab == 0
            ? FloatingActionButton.extended(onPressed: _showAddEventDialog, icon: const Icon(Icons.add), label: const Text('Event'))
            : _tab == 1
                ? FloatingActionButton.extended(onPressed: _showAddTaskDialog, icon: const Icon(Icons.add_task), label: const Text('Task'))
                : _tab == 3
                    ? FloatingActionButton.extended(onPressed: _showAddReportDialog, icon: const Icon(Icons.add_chart), label: const Text('Report'))
                    : null,
      ),
    );
  }

  Widget _buildCalendar() {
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
            leading: const Icon(Icons.event, color: Color(0xFF4F46E5)),
            title: Text(e.title, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text('${DateFormat.MMMd().format(s)} · ${DateFormat.jm().format(s)}–${DateFormat.jm().format(en)}${e.location.isNotEmpty ? " · ${e.location}" : ""}'),
            trailing: Chip(label: Text(e.category), visualDensity: VisualDensity.compact),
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
        return CheckboxListTile(
          value: t.done,
          onChanged: (_) => widget.service.toggleTask(t),
          title: Text(t.title, style: TextStyle(decoration: t.done ? TextDecoration.lineThrough : null)),
          subtitle: Text('${t.priority} · ${t.durationMins}m · ${t.recurrence}${t.streak > 0 ? " · 🔥 ${t.streak}" : ""}'),
        );
      },
    );
  }

  Widget _buildFocus() {
    final mm = (_secondsLeft ~/ 60).toString().padLeft(2, '0');
    final ss = (_secondsLeft % 60).toString().padLeft(2, '0');
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Padding(
          padding: const EdgeInsets.all(24),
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
                    onPressed: () { _pomoTimer?.cancel(); setState(() { _running = false; _secondsLeft = 25 * 60; }); },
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
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: widget.service.reports.length,
      itemBuilder: (_, i) {
        final rep = widget.service.reports[i];
        final data = ReportEngine.compute(rep, widget.service.events, widget.service.tasks, widget.service.focusLogs);
        return Card(
          margin: const EdgeInsets.only(bottom: 16),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(rep.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                Text('${rep.source} · by ${rep.groupBy} · ${rep.rangeDays == 0 ? "All time" : "Last ${rep.rangeDays}d"}', style: const TextStyle(fontSize: 12, color: Colors.grey)),
                const SizedBox(height: 16),
                if (data.isEmpty)
                  const Padding(padding: EdgeInsets.symmetric(vertical: 20), child: Text('No data in this range yet.'))
                else
                  SizedBox(
                    height: 180,
                    child: BarChart(
                      BarChartData(
                        barGroups: [
                          for (int j = 0; j < data.length; j++)
                            BarChartGroupData(x: j, barRods: [BarChartRodData(toY: data[j].value, width: 22, color: const Color(0xFF4F46E5), borderRadius: BorderRadius.circular(6))]),
                        ],
                        titlesData: FlTitlesData(
                          bottomTitles: AxisTitles(
                            sideTitles: SideTitles(
                              showTitles: true,
                              getTitlesWidget: (v, _) {
                                final idx = v.toInt();
                                if (idx < 0 || idx >= data.length) return const SizedBox();
                                return Padding(padding: const EdgeInsets.only(top: 6), child: Text(data[idx].label, style: const TextStyle(fontSize: 10)));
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
    final user = widget.service.currentUser;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        ListTile(
          leading: const Icon(Icons.verified_user, color: Colors.green),
          title: Text(user != null ? 'Signed in: ${user.email}' : 'Offline Mode (Local Only)'),
          subtitle: Text(user != null ? 'Realtime WebSocket sync active · RLS isolated to your account' : 'Sign in to enable instant cross-device sync'),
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
            title: const Text('Generate AI Assistant Token'),
            subtitle: const Text('Give to Gemini chat to read/edit your tasks securely'),
            onTap: () async {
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
              }
            },
          ),
        if (user != null)
          ListTile(
            leading: const Icon(Icons.block, color: Colors.orange),
            title: const Text('Revoke All AI Tokens'),
            onTap: () async {
              await widget.service.revokeAllAiTokens();
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('All AI tokens revoked.')));
            },
          ),
        if (user != null)
          ListTile(
            leading: const Icon(Icons.logout, color: Colors.red),
            title: const Text('Sign Out'),
            onTap: widget.service.signOut,
          ),
      ],
    );
  }

  Future<void> _showAddEventDialog() async {
    final title = TextEditingController();
    final now = DateTime.now();
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New Event'),
        content: TextField(controller: title, decoration: const InputDecoration(labelText: 'Title')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              if (title.text.trim().isNotEmpty) {
                widget.service.addEvent(title: title.text.trim(), startLocal: now.add(const Duration(minutes: 30)), endLocal: now.add(const Duration(minutes: 90)));
              }
              Navigator.pop(ctx);
            },
            child: const Text('Add'),
          ),
        ],
      ),
    );
  }

  Future<void> _showAddTaskDialog() async {
    final title = TextEditingController();
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New Task'),
        content: TextField(controller: title, decoration: const InputDecoration(labelText: 'Task title')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              if (title.text.trim().isNotEmpty) widget.service.addTask(title.text.trim());
              Navigator.pop(ctx);
            },
            child: const Text('Add'),
          ),
        ],
      ),
    );
  }

  Future<void> _showAddReportDialog() async {
    final title = TextEditingController();
    String source = 'events';
    String groupBy = 'category';
    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('New Programmable Report'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: title, decoration: const InputDecoration(labelText: 'Report Title')),
              DropdownButtonFormField<String>(
                value: source,
                decoration: const InputDecoration(labelText: 'Source'),
                items: const [
                  DropdownMenuItem(value: 'events', child: Text('Events')),
                  DropdownMenuItem(value: 'focus_logs', child: Text('Focus Logs')),
                  DropdownMenuItem(value: 'tasks', child: Text('Tasks')),
                ],
                onChanged: (v) => setD(() => source = v ?? 'events'),
              ),
              DropdownButtonFormField<String>(
                value: groupBy,
                decoration: const InputDecoration(labelText: 'Group By'),
                items: const [
                  DropdownMenuItem(value: 'category', child: Text('Category')),
                  DropdownMenuItem(value: 'weekday', child: Text('Day of Week')),
                  DropdownMenuItem(value: 'priority', child: Text('Priority')),
                  DropdownMenuItem(value: 'status', child: Text('Status')),
                ],
                onChanged: (v) => setD(() => groupBy = v ?? 'category'),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                if (title.text.trim().isNotEmpty) {
                  widget.service.addReport(ReportConfig(id: const Uuid().v4(), title: title.text.trim(), source: source, groupBy: groupBy, metric: source == 'tasks' ? 'count' : 'hours'));
                }
                Navigator.pop(ctx);
              },
              child: const Text('Create'),
            ),
          ],
        ),
      ),
    );
  }
}
