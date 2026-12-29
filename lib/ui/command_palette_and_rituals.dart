import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../services/auth_sync_service.dart';
import '../services/forest_store.dart';
import '../services/productivity_store.dart';
import 'tempo_theme.dart';

/// Quick command entry for the `Ctrl+K` Command Palette.
class PaletteAction {
  final String id;
  final String title;
  final String subtitle;
  final IconData icon;
  final Color color;
  final VoidCallback onRun;

  const PaletteAction({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.color,
    required this.onRun,
  });
}

/// Fuzzy Command Palette (`Ctrl+K` / `Cmd+K`) inspired by Akiflow & Raycast.
Future<void> showCommandPaletteDialog(
  BuildContext context, {
  required AuthSyncService service,
  required List<PaletteAction> quickActions,
  required void Function(TempoTask task) onStartFocusTask,
  required void Function(TempoEvent event) onJumpToEvent,
}) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) => _CommandPaletteDialog(
      service: service,
      quickActions: quickActions,
      onStartFocusTask: onStartFocusTask,
      onJumpToEvent: onJumpToEvent,
    ),
  );
}

class _CommandPaletteDialog extends StatefulWidget {
  final AuthSyncService service;
  final List<PaletteAction> quickActions;
  final void Function(TempoTask task) onStartFocusTask;
  final void Function(TempoEvent event) onJumpToEvent;

  const _CommandPaletteDialog({
    required this.service,
    required this.quickActions,
    required this.onStartFocusTask,
    required this.onJumpToEvent,
  });

  @override
  State<_CommandPaletteDialog> createState() => _CommandPaletteDialogState();
}

class _CommandPaletteDialogState extends State<_CommandPaletteDialog> {
  final _ctrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  bool _matches(String text, String q) {
    if (q.isEmpty) return true;
    final lower = text.toLowerCase();
    return q.split(' ').where((t) => t.isNotEmpty).every(lower.contains);
  }

  @override
  Widget build(BuildContext context) {
    final q = _query.trim().toLowerCase();
    final matchedActions = widget.quickActions
        .where((a) => _matches('${a.title} ${a.subtitle}', q))
        .toList();

    final matchedTasks = q.isEmpty
        ? const <TempoTask>[]
        : widget.service.tasks
            .where((t) => !t.deleted && _matches('${t.title} ${t.category} ${t.priority}', q))
            .take(5)
            .toList();

    final matchedEvents = q.isEmpty
        ? const <TempoEvent>[]
        : widget.service.events
            .where((e) => !e.deleted && _matches('${e.title} ${e.category} ${e.notes}', q))
            .take(5)
            .toList();

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
      contentPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      title: TextField(
        controller: _ctrl,
        autofocus: true,
        decoration: InputDecoration(
          hintText: 'Type a command, task, event, or "forest"...',
          prefixIcon: const Icon(Icons.search_rounded, size: 20),
          suffixIcon: _query.isNotEmpty
              ? IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () {
                    _ctrl.clear();
                    setState(() => _query = '');
                  },
                )
              : Container(
                  margin: const EdgeInsets.only(right: 8),
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                  decoration: BoxDecoration(
                    color: TempoColors.slate500.withOpacity(0.14),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: const Text('ESC', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700)),
                ),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          isDense: true,
        ),
        onChanged: (v) => setState(() => _query = v),
      ),
      content: SizedBox(
        width: 540,
        height: 360,
        child: ListView(
          children: [
            if (matchedActions.isNotEmpty) ...[
              const Padding(
                padding: EdgeInsets.fromLTRB(8, 6, 8, 4),
                child: Text('QUICK ACTIONS', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: TempoColors.slate500)),
              ),
              for (final a in matchedActions)
                ListTile(
                  dense: true,
                  leading: Icon(a.icon, size: 19, color: a.color),
                  title: Text(a.title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                  subtitle: Text(a.subtitle, style: const TextStyle(fontSize: 11, color: TempoColors.slate500)),
                  trailing: const Icon(Icons.keyboard_return_rounded, size: 15, color: TempoColors.slate400),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  onTap: () {
                    Navigator.of(context).pop();
                    a.onRun();
                  },
                ),
            ],
            if (matchedTasks.isNotEmpty) ...[
              const Padding(
                padding: EdgeInsets.fromLTRB(8, 10, 8, 4),
                child: Text('TASKS (TAP TO FOCUS)', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: TempoColors.slate500)),
              ),
              for (final t in matchedTasks)
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.play_circle_outline_rounded, size: 19, color: TempoColors.emerald500),
                  title: Text(t.title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                  subtitle: Text('${t.priority} · ${t.durationMins}m · ${TempoColorStore.instance.labelForCategory(t.category)}',
                      style: const TextStyle(fontSize: 11, color: TempoColors.slate500)),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  onTap: () {
                    Navigator.of(context).pop();
                    widget.onStartFocusTask(t);
                  },
                ),
            ],
            if (matchedEvents.isNotEmpty) ...[
              const Padding(
                padding: EdgeInsets.fromLTRB(8, 10, 8, 4),
                child: Text('EVENTS', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: TempoColors.slate500)),
              ),
              for (final e in matchedEvents)
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.event_rounded, size: 19, color: TempoColors.indigo500),
                  title: Text(e.title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                  subtitle: Text('${formatYmd(e.startAt.toLocal())} · ${TempoColorStore.instance.labelForCategory(e.category)}',
                      style: const TextStyle(fontSize: 11, color: TempoColors.slate500)),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  onTap: () {
                    Navigator.of(context).pop();
                    widget.onJumpToEvent(e);
                  },
                ),
            ],
            if (matchedActions.isEmpty && matchedTasks.isEmpty && matchedEvents.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 42),
                child: Center(
                  child: Text('No matching commands, tasks, or events.', style: TextStyle(color: TempoColors.slate500, fontSize: 13)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Guided Morning Planning Ritual inspired by Sunsama.
Future<void> showDailyPlanWizard(
  BuildContext context, {
  required AuthSyncService service,
  required DateTime selectedDate,
  required VoidCallback onOpenMatrix,
}) async {
  await ProductivityStore.instance.ensureLoaded();
  final existing = ProductivityStore.instance.ritualForDate(selectedDate);
  final intentionCtrl = TextEditingController(text: existing?.topIntention ?? '');
  final obstacleCtrl = TextEditingController(text: existing?.obstacleNote ?? '');
  double capHours = ProductivityStore.instance.dailyCapacityHours;

  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final workload = ProductivityStore.instance.computeWorkloadForDay(
          selectedDate,
          service.events,
          service.tasks,
        );
        final ratio = capHours > 0 ? workload.totalHours / capHours : 0.0;
        final barColor = ratio > 1.0
            ? TempoColors.rose500
            : (ratio >= 0.85 ? TempoColors.amber500 : TempoColors.emerald500);
        final topTasks = service.tasks
            .where((t) => !t.deleted && !t.done)
            .toList()
          ..sort((a, b) => a.priority.compareTo(b.priority));

        return AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.wb_sunny_outlined, color: TempoColors.amber500, size: 22),
              SizedBox(width: 8),
              Text('Morning Planning Ritual', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            ],
          ),
          content: SizedBox(
            width: 500,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Date: ${formatYmd(selectedDate)}', style: const TextStyle(fontSize: 12, color: TempoColors.slate500)),
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: barColor.withOpacity(0.10),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: barColor.withOpacity(0.35)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text('Daily Capacity Load', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                            Text(
                              '${workload.totalHours.toStringAsFixed(1)}h / ${capHours.toStringAsFixed(1)}h',
                              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: barColor),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: LinearProgressIndicator(
                            value: ratio.clamp(0.0, 1.0),
                            minHeight: 7,
                            backgroundColor: TempoColors.slate500.withOpacity(0.2),
                            valueColor: AlwaysStoppedAnimation(barColor),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            const Text('Target cap:', style: TextStyle(fontSize: 11, color: TempoColors.slate500)),
                            Expanded(
                              child: Slider(
                                value: capHours,
                                min: 2,
                                max: 14,
                                divisions: 24,
                                label: '${capHours.toStringAsFixed(1)}h',
                                onChanged: (v) => setState(() => capHours = v),
                              ),
                            ),
                          ],
                        ),
                        Text(
                          ratio > 1.0
                              ? 'Overbooked! Consider deferring lower-priority tasks to keep focus sharp.'
                              : 'Scheduled ${workload.scheduledHours.toStringAsFixed(1)}h · Open P1 tasks ${workload.openTasksHours.toStringAsFixed(1)}h',
                          style: TextStyle(fontSize: 11, color: ratio > 1.0 ? TempoColors.rose500 : TempoColors.slate500),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: intentionCtrl,
                    decoration: const InputDecoration(
                      labelText: 'What is your #1 win for today?',
                      hintText: 'e.g., Finish OS virtual memory notes + 1 mock quiz',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: obstacleCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Likely distraction or obstacle',
                      hintText: 'e.g., Phone notifications after lunch',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Top Open Tasks', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                      TextButton.icon(
                        icon: const Icon(Icons.grid_view_rounded, size: 14),
                        label: const Text('Eisenhower Matrix', style: TextStyle(fontSize: 11.5)),
                        onPressed: () {
                          Navigator.of(ctx).pop();
                          onOpenMatrix();
                        },
                      ),
                    ],
                  ),
                  for (final t in topTasks.take(4))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                            decoration: BoxDecoration(
                              color: TempoColors.indigo500.withOpacity(0.14),
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(t.priority, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700)),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                          ),
                          Text('${t.durationMins}m', style: const TextStyle(fontSize: 11, color: TempoColors.slate500)),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Close')),
            FilledButton.icon(
              icon: const Icon(Icons.check_rounded, size: 17),
              label: const Text('Lock In Today'),
              onPressed: () async {
                await ProductivityStore.instance.setDailyCapacityHours(capHours);
                await ProductivityStore.instance.saveRitual(
                  DailyRitualEntry(
                    dateYmd: formatYmd(selectedDate),
                    planCompletedAt: DateTime.now().toUtc().toIso8601String(),
                    shutdownCompletedAt: existing?.shutdownCompletedAt,
                    moodEmoji: existing?.moodEmoji ?? '😊',
                    topIntention: intentionCtrl.text.trim(),
                    obstacleNote: obstacleCtrl.text.trim(),
                    reflectionNote: existing?.reflectionNote ?? '',
                    focusMinsSnapshot: existing?.focusMinsSnapshot ?? 0,
                    completedTasksSnapshot: existing?.completedTasksSnapshot ?? 0,
                  ),
                );
                if (ctx.mounted) {
                  Navigator.of(ctx).pop();
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Morning plan saved! Let\'s grow your forest today.')),
                  );
                }
              },
            ),
          ],
        );
      },
    ),
  );
  intentionCtrl.dispose();
  obstacleCtrl.dispose();
}

/// Guided Evening Shutdown Ritual with mood + reflection + Markdown standup copy.
Future<void> showDailyShutdownWizard(
  BuildContext context, {
  required AuthSyncService service,
  required DateTime selectedDate,
}) async {
  await ProductivityStore.instance.ensureLoaded();
  final existing = ProductivityStore.instance.ritualForDate(selectedDate);
  final reflectCtrl = TextEditingController(text: existing?.reflectionNote ?? '');
  String mood = existing?.moodEmoji ?? '😊';

  final ymd = formatYmd(selectedDate);
  final focusLogsToday = service.focusLogs
      .where((l) => !l.deleted && formatYmd(l.loggedDate) == ymd)
      .toList();
  final focusMins = focusLogsToday.fold<int>(0, (a, l) => a + l.minutes);
  final doneTasks = service.tasks.where((t) => !t.deleted && t.done).toList();
  final distractionsToday = ProductivityStore.instance.distractionsTodayCount(now: selectedDate);

  final moods = ['🔥', '😊', '😌', '😐', '😮‍💨'];

  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        return AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.nights_stay_outlined, color: TempoColors.indigo500, size: 22),
              SizedBox(width: 8),
              Text('Evening Shutdown Ritual', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            ],
          ),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _statPill(Icons.timer_outlined, '${focusMins}m focused', TempoColors.emerald500),
                      _statPill(Icons.task_alt_rounded, '${doneTasks.length} completed', TempoColors.indigo500),
                      _statPill(Icons.park_outlined, '${ForestStore.instance.healthyTreesCount} trees', const Color(0xFF059669)),
                      _statPill(Icons.bolt_outlined, '$distractionsToday distractions', TempoColors.amber500),
                    ],
                  ),
                  const SizedBox(height: 14),
                  const Text('How did today feel?', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      for (final m in moods)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            label: Text(m, style: const TextStyle(fontSize: 17)),
                            selected: mood == m,
                            onSelected: (_) => setState(() => mood = m),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: reflectCtrl,
                    minLines: 2,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      labelText: 'Reflection / What worked / What to adjust',
                      hintText: 'Today was productive because...',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton.icon(
              icon: const Icon(Icons.copy_rounded, size: 15),
              label: const Text('Copy Summary'),
              onPressed: () async {
                final md = StringBuffer()
                  ..writeln('### Tempo Daily Review — $ymd $mood')
                  ..writeln('- Focus logged: **${focusMins}m** (${focusLogsToday.length} sessions)')
                  ..writeln('- Tasks completed: **${doneTasks.length}**')
                  ..writeln('- Distractions caught: **$distractionsToday**')
                  ..writeln(reflectCtrl.text.trim().isNotEmpty ? '- Reflection: ${reflectCtrl.text.trim()}' : '');
                await Clipboard.setData(ClipboardData(text: md.toString()));
                if (ctx.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Markdown daily review copied to clipboard.')),
                  );
                }
              },
            ),
            FilledButton.icon(
              icon: const Icon(Icons.check_circle_outline_rounded, size: 17),
              label: const Text('Complete Shutdown'),
              onPressed: () async {
                await ProductivityStore.instance.saveRitual(
                  DailyRitualEntry(
                    dateYmd: ymd,
                    planCompletedAt: existing?.planCompletedAt,
                    shutdownCompletedAt: DateTime.now().toUtc().toIso8601String(),
                    moodEmoji: mood,
                    topIntention: existing?.topIntention ?? '',
                    obstacleNote: existing?.obstacleNote ?? '',
                    reflectionNote: reflectCtrl.text.trim(),
                    focusMinsSnapshot: focusMins,
                    completedTasksSnapshot: doneTasks.length,
                  ),
                );
                if (ctx.mounted) {
                  Navigator.of(ctx).pop();
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Day closed cleanly! Rest well.')),
                  );
                }
              },
            ),
          ],
        );
      },
    ),
  );
  reflectCtrl.dispose();
}

Widget _statPill(IconData icon, String label, Color color) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 4),
          Text(label, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: color)),
        ],
      ),
    );

/// Day Routine Templates Manager + 1-click Apply to selected date.
Future<void> showDayTemplatesDialog(
  BuildContext context, {
  required AuthSyncService service,
  required DateTime selectedDate,
}) async {
  await ProductivityStore.instance.ensureLoaded();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final templates = ProductivityStore.instance.allTemplates;
        return AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.view_day_outlined, color: TempoColors.indigo500, size: 22),
              SizedBox(width: 8),
              Text('Day Routine Templates', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            ],
          ),
          content: SizedBox(
            width: 560,
            height: 420,
            child: ListView(
              children: [
                Text(
                  'Apply a structured routine to ${formatYmd(selectedDate)} in one click.',
                  style: const TextStyle(fontSize: 12, color: TempoColors.slate500),
                ),
                const SizedBox(height: 10),
                for (final tpl in templates)
                  Card(
                    margin: const EdgeInsets.only(bottom: 10),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(tpl.name, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800)),
                              ),
                              if (!tpl.builtIn)
                                IconButton(
                                  icon: const Icon(Icons.delete_outline, size: 17, color: TempoColors.rose500),
                                  onPressed: () async {
                                    await ProductivityStore.instance.deleteCustomTemplate(tpl.id);
                                    setState(() {});
                                  },
                                ),
                              FilledButton.tonalIcon(
                                icon: const Icon(Icons.bolt_rounded, size: 15),
                                label: const Text('Apply', style: TextStyle(fontSize: 12)),
                                onPressed: () async {
                                  var created = 0;
                                  for (final b in tpl.blocks) {
                                    final startLocal = DateTime(
                                      selectedDate.year,
                                      selectedDate.month,
                                      selectedDate.day,
                                      b.startHour,
                                      b.startMinute,
                                    );
                                    final endLocal = startLocal.add(Duration(minutes: b.durationMinutes));
                                    await service.addEvent(
                                      title: b.title,
                                      startLocal: startLocal,
                                      endLocal: endLocal,
                                      category: b.category,
                                      notes: b.notes.isEmpty ? 'Added from template: ${tpl.name}' : b.notes,
                                    );
                                    created++;
                                  }
                                  if (ctx.mounted) {
                                    Navigator.of(ctx).pop();
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(content: Text('Applied "${tpl.name}" ($created blocks) to ${formatYmd(selectedDate)}.')),
                                    );
                                  }
                                },
                              ),
                            ],
                          ),
                          if (tpl.description.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 2, bottom: 6),
                              child: Text(tpl.description, style: const TextStyle(fontSize: 11.5, color: TempoColors.slate500)),
                            ),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              for (final b in tpl.blocks)
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: TempoColorStore.instance.colorForCategory(b.category).withOpacity(0.14),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    '${b.timeLabel} · ${b.title} (${b.durationMinutes}m)',
                                    style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton.icon(
              icon: const Icon(Icons.bookmark_add_outlined, size: 16),
              label: const Text('Save Current Day'),
              onPressed: () async {
                final dayStart = DateTime(selectedDate.year, selectedDate.month, selectedDate.day);
                final dayEnd = dayStart.add(const Duration(days: 1));
                final blocks = <TemplateBlock>[];
                for (final ev in service.events) {
                  if (ev.deleted || ev.isAllDay) continue;
                  for (final occ in ev.expandOccurrences(dayStart, dayEnd)) {
                    final localS = occ.startAt.toLocal();
                    final dur = occ.endAt.difference(occ.startAt).inMinutes.clamp(5, 720);
                    blocks.add(TemplateBlock(
                      title: occ.title,
                      startHour: localS.hour,
                      startMinute: localS.minute,
                      durationMinutes: dur,
                      category: occ.category,
                    ));
                  }
                }
                if (blocks.isEmpty) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('No timed events on this day to save as a template.')),
                  );
                  return;
                }
                blocks.sort((a, b) => (a.startHour * 60 + a.startMinute).compareTo(b.startHour * 60 + b.startMinute));
                await ProductivityStore.instance.addCustomTemplate(
                  'My Routine (${formatYmd(selectedDate)})',
                  'Saved from ${blocks.length} scheduled blocks.',
                  blocks,
                );
                setState(() {});
              },
            ),
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Close')),
          ],
        );
      },
    ),
  );
}

/// Exam & Deadline Countdowns Dialog (inspired by TickTick Countdowns).
Future<void> showCountdownsDialog(BuildContext context) async {
  await ProductivityStore.instance.ensureLoaded();
  final titleCtrl = TextEditingController();
  DateTime target = DateTime.now().add(const Duration(days: 14));
  bool inWeeks = false;

  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final items = ProductivityStore.instance.countdowns;
        return AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.flag_outlined, color: TempoColors.rose500, size: 22),
              const SizedBox(width: 8),
              const Expanded(
                child: Text('Deadlines & Countdowns', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
              ),
              FilterChip(
                label: Text(inWeeks ? 'Weeks' : 'Days', style: const TextStyle(fontSize: 11)),
                selected: inWeeks,
                onSelected: (v) => setState(() => inWeeks = v),
              ),
            ],
          ),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: titleCtrl,
                          decoration: const InputDecoration(
                            hintText: 'Exam, launch, or milestone name...',
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        icon: const Icon(Icons.calendar_today, size: 14),
                        label: Text(formatYmd(target), style: const TextStyle(fontSize: 11.5)),
                        onPressed: () async {
                          final picked = await showDatePicker(
                            context: ctx,
                            initialDate: target,
                            firstDate: DateTime.now().subtract(const Duration(days: 30)),
                            lastDate: DateTime.now().add(const Duration(days: 1825)),
                          );
                          if (picked != null) setState(() => target = picked);
                        },
                      ),
                      const SizedBox(width: 6),
                      FilledButton(
                        onPressed: () async {
                          if (titleCtrl.text.trim().isEmpty) return;
                          await ProductivityStore.instance.addCountdown(
                            title: titleCtrl.text.trim(),
                            targetDate: target,
                            pinned: true,
                          );
                          titleCtrl.clear();
                          setState(() {});
                        },
                        child: const Text('Add'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (items.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 28),
                      child: Text('No countdowns yet. Pin your next exam or big deadline!',
                          style: TextStyle(fontSize: 12.5, color: TempoColors.slate500)),
                    )
                  else
                    for (final c in items)
                      ListTile(
                        dense: true,
                        leading: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: c.daysRemaining() <= 3
                                ? TempoColors.rose500.withOpacity(0.16)
                                : TempoColors.indigo500.withOpacity(0.14),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            c.formattedRemaining(inWeeks: inWeeks),
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w800,
                              color: c.daysRemaining() <= 3 ? TempoColors.rose500 : TempoColors.indigo500,
                            ),
                          ),
                        ),
                        title: Text(c.title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                        subtitle: Text(formatYmd(c.targetDate), style: const TextStyle(fontSize: 11, color: TempoColors.slate500)),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete_outline, size: 17, color: TempoColors.rose500),
                          onPressed: () async {
                            await ProductivityStore.instance.deleteCountdown(c.id);
                            setState(() {});
                          },
                        ),
                      ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Done')),
          ],
        );
      },
    ),
  );
  titleCtrl.dispose();
}

/// 1-line Distraction Thought Dump during Focus sessions.
Future<void> showDistractionCaptureDialog(
  BuildContext context, {
  required AuthSyncService service,
  required String sessionTitle,
}) async {
  final ctrl = TextEditingController();
  String kind = 'internal';
  bool addToInbox = false;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.bolt_rounded, color: TempoColors.amber500, size: 20),
            SizedBox(width: 6),
            Text('Park a Distraction', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: ctrl,
              autofocus: true,
              decoration: const InputDecoration(
                hintText: 'Capture the thought and jump right back in...',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              children: [
                for (final k in const [
                  ('internal', 'Thought'),
                  ('notification', 'Ping'),
                  ('stuck', 'Stuck'),
                ])
                  ChoiceChip(
                    label: Text(k.$2, style: const TextStyle(fontSize: 11.5)),
                    selected: kind == k.$1,
                    onSelected: (_) => setState(() => kind = k.$1),
                  ),
              ],
            ),
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('Also save as a task for later', style: TextStyle(fontSize: 12)),
              value: addToInbox,
              onChanged: (v) => setState(() => addToInbox = v == true),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              final text = ctrl.text.trim();
              if (text.isEmpty) return;
              await ProductivityStore.instance.logDistraction(
                text: text,
                kind: kind,
                sessionTitle: sessionTitle,
              );
              if (addToInbox) {
                await service.addTask(text, mins: 15, priority: 'P3');
              }
              if (ctx.mounted) {
                Navigator.of(ctx).pop();
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(addToInbox ? 'Parked & added to Tasks!' : 'Distraction parked — back to deep focus!')),
                );
              }
            },
            child: const Text('Park & Resume'),
          ),
        ],
      ),
    ),
  );
  ctrl.dispose();
}

/// Post-Session Focus Quality & Energy Reflection Dialog (inspired by Session app).
Future<void> showPostSessionReflectionDialog(
  BuildContext context, {
  required String sessionTitle,
  required int minutes,
  required int coinsEarned,
  required TreeSpecies species,
}) async {
  int quality = 4;
  String energy = 'steady';
  final noteCtrl = TextEditingController();

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => AlertDialog(
        title: Row(
          children: [
            const Icon(Icons.park_rounded, color: TempoColors.emerald500, size: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${species.name} grown! (+$coinsEarned coins)',
                style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('$sessionTitle · ${minutes}m completed', style: const TextStyle(fontSize: 12, color: TempoColors.slate500)),
            const SizedBox(height: 12),
            const Text('Focus Quality', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
            Row(
              children: [
                for (var i = 1; i <= 5; i++)
                  IconButton(
                    icon: Icon(
                      i <= quality ? Icons.star_rounded : Icons.star_outline_rounded,
                      color: TempoColors.amber500,
                      size: 26,
                    ),
                    onPressed: () => setState(() => quality = i),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            const Text('Energy After', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              children: [
                for (final e in const [
                  ('energized', 'Energized'),
                  ('steady', 'Steady'),
                  ('drained', 'Drained'),
                ])
                  ChoiceChip(
                    label: Text(e.$2, style: const TextStyle(fontSize: 11.5)),
                    selected: energy == e.$1,
                    onSelected: (_) => setState(() => energy = e.$1),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: noteCtrl,
              decoration: const InputDecoration(
                hintText: 'Quick takeaway (optional)...',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Skip')),
          FilledButton(
            onPressed: () async {
              await ProductivityStore.instance.logReflection(
                sessionTitle: sessionTitle,
                minutes: minutes,
                quality: quality,
                energyAfter: energy,
                note: noteCtrl.text.trim(),
              );
              if (ctx.mounted) Navigator.of(ctx).pop();
            },
            child: const Text('Save Reflection'),
          ),
        ],
      ),
    ),
  );
  noteCtrl.dispose();
}
