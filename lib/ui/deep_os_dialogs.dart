import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../services/auth_sync_service.dart';
import '../services/auto_scheduler.dart';
import '../services/forest_store.dart';
import '../services/goals_store.dart';
import '../services/productivity_store.dart';
import 'tempo_theme.dart';

/// 1. Motion / Reclaim-style Auto-Scheduler Dialog
Future<void> showAutoSchedulerDialog(
  BuildContext context, {
  required AuthSyncService service,
  required DateTime selectedDate,
}) async {
  int workStart = 8;
  int workEnd = 21;
  int bufferMins = 10;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final plan = AutoScheduler.planDay(
          day: selectedDate,
          events: service.events,
          tasks: service.tasks,
          workStartHour: workStart,
          workEndHour: workEnd,
          bufferMinutes: bufferMins,
        );

        return AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.auto_fix_high_rounded, color: TempoColors.indigo500, size: 22),
              SizedBox(width: 8),
              Text('Auto-Schedule My Day', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            ],
          ),
          content: SizedBox(
            width: 560,
            height: 440,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${formatYmd(selectedDate)} · ${(plan.totalFreeMinutesAvailable / 60).toStringAsFixed(1)}h free · Largest gap: ${plan.largestContinuousGapMinutes}m',
                  style: const TextStyle(fontSize: 12, color: TempoColors.slate500),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 10,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('Buffer:', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                        const SizedBox(width: 6),
                        for (final b in const [0, 5, 10, 15])
                          Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: ChoiceChip(
                              label: Text('${b}m', style: const TextStyle(fontSize: 10.5)),
                              selected: bufferMins == b,
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) => setState(() => bufferMins = b),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: plan.proposals.isEmpty
                      ? const Center(
                          child: Text(
                            'No unscheduled open tasks fit into today\'s remaining windows.\nTry adjusting buffer minutes or adding a task!',
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 12.5, color: TempoColors.slate500),
                          ),
                        )
                      : ListView.builder(
                          itemCount: plan.proposals.length,
                          itemBuilder: (_, idx) {
                            final p = plan.proposals[idx];
                            final color = TempoColorStore.instance.colorForCategory(p.task.category);
                            return Card(
                              margin: const EdgeInsets.only(bottom: 7),
                              child: ListTile(
                                dense: true,
                                leading: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: color.withOpacity(0.15),
                                    borderRadius: BorderRadius.circular(7),
                                  ),
                                  child: Text(
                                    p.task.priority,
                                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: color),
                                  ),
                                ),
                                title: Text(p.task.title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                                subtitle: Text('${p.timeRangeLabel} (${p.durationMinutes}m) · ${p.reason}',
                                    style: const TextStyle(fontSize: 11, color: TempoColors.slate500)),
                              ),
                            );
                          },
                        ),
                ),
                if (plan.unplacedTasks.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      '${plan.unplacedTasks.length} task(s) did not fit today — keep them in Backlog or run Smart Triage.',
                      style: const TextStyle(fontSize: 11, color: TempoColors.amber500, fontWeight: FontWeight.w600),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
            FilledButton.icon(
              icon: const Icon(Icons.bolt_rounded, size: 17),
              label: Text('Apply ${plan.proposals.length} Blocks'),
              onPressed: plan.proposals.isEmpty
                  ? null
                  : () async {
                      for (final p in plan.proposals) {
                        await service.addEvent(
                          title: p.task.title,
                          startLocal: p.startLocal,
                          endLocal: p.endLocal,
                          category: p.task.category,
                          notes: 'Auto-scheduled (${p.task.priority})',
                        );
                      }
                      if (ctx.mounted) {
                        Navigator.of(ctx).pop();
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('Auto-scheduled ${plan.proposals.length} task(s) into ${formatYmd(selectedDate)}!')),
                        );
                      }
                    },
            ),
          ],
        );
      },
    ),
  );
}

/// 2. Weekly OKR Goals & RPG XP Profile Dialog
Future<void> showGoalsAndXpDialog(
  BuildContext context, {
  required AuthSyncService service,
}) async {
  await GoalsStore.instance.ensureLoaded();
  final titleCtrl = TextEditingController();
  final kwCtrl = TextEditingController();
  double targetHrs = 5.0;
  String category = 'study';

  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final xp = GoalsStore.computeXp(
          logs: service.focusLogs,
          tasks: service.tasks,
          healthyTrees: ForestStore.instance.healthyTreesCount,
        );
        final goals = GoalsStore.instance.goals;

        return AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.emoji_events_outlined, color: TempoColors.amber500, size: 22),
              SizedBox(width: 8),
              Text('Goals, OKRs & XP Level', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            ],
          ),
          content: SizedBox(
            width: 560,
            height: 460,
            child: ListView(
              children: [
                // RPG Level Card
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        TempoColors.indigo600.withOpacity(0.16),
                        TempoColors.emerald500.withOpacity(0.12),
                      ],
                    ),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: TempoColors.indigo500.withOpacity(0.35)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          CircleAvatar(
                            radius: 20,
                            backgroundColor: TempoColors.indigo600,
                            child: Text('L${xp.level}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 14)),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(xp.rankTitle, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
                                Text('${xp.totalXp} total XP · ${xp.xpIntoLevel}/${xp.xpForNextLevel} to Level ${xp.level + 1}',
                                    style: const TextStyle(fontSize: 11.5, color: TempoColors.slate500)),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: LinearProgressIndicator(
                          value: xp.progress,
                          minHeight: 7,
                          backgroundColor: TempoColors.slate500.withOpacity(0.2),
                          valueColor: const AlwaysStoppedAnimation(TempoColors.emerald500),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                const Text('ADD WEEKLY GOAL (AUTO-TRACKED FROM FOCUS LOGS)',
                    style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: TempoColors.slate500)),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: titleCtrl,
                        decoration: const InputDecoration(hintText: 'Goal title (e.g. Master COL2016)', isDense: true, border: OutlineInputBorder()),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: TextField(
                        controller: kwCtrl,
                        decoration: const InputDecoration(hintText: 'Tag/Code', isDense: true, border: OutlineInputBorder()),
                      ),
                    ),
                    const SizedBox(width: 6),
                    FilledButton(
                      onPressed: () async {
                        if (titleCtrl.text.trim().isEmpty) return;
                        await GoalsStore.instance.addGoal(
                          title: titleCtrl.text.trim(),
                          category: category,
                          keywordFilter: kwCtrl.text.trim(),
                          targetHoursPerWeek: targetHrs,
                        );
                        titleCtrl.clear();
                        kwCtrl.clear();
                        setState(() {});
                      },
                      child: const Text('Add'),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Text('Weekly target: ${targetHrs.toStringAsFixed(0)}h', style: const TextStyle(fontSize: 11.5, color: TempoColors.slate500)),
                    Expanded(
                      child: Slider(
                        value: targetHrs,
                        min: 1,
                        max: 30,
                        divisions: 29,
                        onChanged: (v) => setState(() => targetHrs = v),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (goals.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 20),
                    child: Center(
                      child: Text('No weekly goals yet. Add one above to auto-track your hours!',
                          style: TextStyle(fontSize: 12, color: TempoColors.slate500)),
                    ),
                  )
                else
                  for (final g in goals) ...[
                    Builder(builder: (_) {
                      final doneHrs = g.weeklyLoggedHours(service.focusLogs);
                      final pct = (doneHrs / g.targetHoursPerWeek).clamp(0.0, 1.0);
                      return Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(g.title, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800)),
                                  ),
                                  Text(
                                    '${doneHrs.toStringAsFixed(1)}h / ${g.targetHoursPerWeek.toStringAsFixed(0)}h',
                                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: TempoColors.emerald500),
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.delete_outline, size: 16, color: TempoColors.rose500),
                                    onPressed: () async {
                                      await GoalsStore.instance.deleteGoal(g.id);
                                      setState(() {});
                                    },
                                  ),
                                ],
                              ),
                              if (g.keywordFilter.isNotEmpty)
                                Text('Tracking keyword: "${g.keywordFilter}" (last 7d)',
                                    style: const TextStyle(fontSize: 10.5, color: TempoColors.slate500)),
                              const SizedBox(height: 6),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(5),
                                child: LinearProgressIndicator(
                                  value: pct,
                                  minHeight: 6,
                                  backgroundColor: TempoColors.slate500.withOpacity(0.18),
                                  valueColor: AlwaysStoppedAnimation(pct >= 1.0 ? TempoColors.emerald500 : TempoColors.indigo500),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }),
                  ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Close')),
          ],
        );
      },
    ),
  );
  titleCtrl.dispose();
  kwCtrl.dispose();
}

/// 3. Interactive 7-Day Habit Check-in Matrix (inspired by TickTick Habits)
Future<void> showHabitMatrixDialog(
  BuildContext context, {
  required AuthSyncService service,
}) async {
  await GoalsStore.instance.ensureLoaded();
  final today = DateTime.now();
  final days = List.generate(7, (i) => DateTime(today.year, today.month, today.day).subtract(Duration(days: 6 - i)));
  const dayLetters = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];

  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final habits = service.tasks.where((t) => !t.deleted && t.recurrence != 'none').toList();

        return AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.calendar_view_week_rounded, color: TempoColors.emerald500, size: 22),
              SizedBox(width: 8),
              Text('7-Day Habit Check-in Matrix', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            ],
          ),
          content: SizedBox(
            width: 560,
            child: habits.isEmpty
                ? const Padding(
                    padding: EdgeInsets.symmetric(vertical: 28),
                    child: Text('No recurring tasks yet. Create a daily or weekly task to track it in the Habit Matrix!',
                        style: TextStyle(fontSize: 12.5, color: TempoColors.slate500)),
                  )
                : SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            const Expanded(child: Text('HABIT', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: TempoColors.slate500))),
                            for (final d in days)
                              SizedBox(
                                width: 34,
                                child: Text(
                                  dayLetters[d.weekday - 1],
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: TempoColors.slate500),
                                ),
                              ),
                            const SizedBox(width: 44, child: Text('RATE', textAlign: TextAlign.right, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: TempoColors.slate500))),
                          ],
                        ),
                        const Divider(height: 14),
                        for (final h in habits) ...[
                          Builder(builder: (_) {
                            final checkedCount = days.where((d) => GoalsStore.instance.isHabitChecked(h.id, d)).length;
                            final pct = ((checkedCount / days.length) * 100).round();
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(h.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                                  ),
                                  for (final d in days)
                                    SizedBox(
                                      width: 34,
                                      child: Center(
                                        child: InkWell(
                                          borderRadius: BorderRadius.circular(6),
                                          onTap: () async {
                                            await GoalsStore.instance.toggleHabitDate(h.id, d);
                                            setState(() {});
                                          },
                                          child: Container(
                                            width: 24,
                                            height: 24,
                                            decoration: BoxDecoration(
                                              color: GoalsStore.instance.isHabitChecked(h.id, d)
                                                  ? TempoColors.emerald500
                                                  : TempoColors.slate500.withOpacity(0.15),
                                              borderRadius: BorderRadius.circular(6),
                                            ),
                                            child: GoalsStore.instance.isHabitChecked(h.id, d)
                                                ? const Icon(Icons.check, size: 14, color: Colors.white)
                                                : null,
                                          ),
                                        ),
                                      ),
                                    ),
                                  SizedBox(
                                    width: 44,
                                    child: Text(
                                      '$pct%',
                                      textAlign: TextAlign.right,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w800,
                                        color: pct >= 70 ? TempoColors.emerald500 : TempoColors.slate500,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }),
                        ],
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
}

/// 4. Guilt-Free Smart Task Triage Deck (inspired by Akiflow & Sunsama)
Future<void> showSmartTriageDialog(
  BuildContext context, {
  required AuthSyncService service,
  required void Function(TempoTask task) onStartFocus,
}) async {
  var index = 0;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final openTasks = service.tasks.where((t) => !t.deleted && !t.done).toList();
        if (openTasks.isEmpty || index >= openTasks.length) {
          return AlertDialog(
            title: const Text('Inbox Zero!'),
            content: const Text('All open tasks have been triaged. Your schedule is clean and guilt-free.'),
            actions: [TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Close'))],
          );
        }
        final t = openTasks[index];
        return AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.swipe_rounded, color: TempoColors.indigo500, size: 20),
              const SizedBox(width: 8),
              Expanded(child: Text('Smart Triage (${index + 1}/${openTasks.length})', style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800))),
            ],
          ),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: TempoColors.indigo500.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: TempoColors.indigo500.withOpacity(0.28)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(t.title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
                      const SizedBox(height: 4),
                      Text('${t.priority} · ${t.durationMins}m · ${TempoColorStore.instance.labelForCategory(t.category)}',
                          style: const TextStyle(fontSize: 12, color: TempoColors.slate500)),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      icon: const Icon(Icons.play_arrow, size: 16),
                      label: const Text('Focus Now'),
                      onPressed: () {
                        Navigator.of(ctx).pop();
                        onStartFocus(t);
                      },
                    ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.priority_high, size: 16, color: TempoColors.rose500),
                      label: const Text('Make P1'),
                      onPressed: () async {
                        await service.updateTask(t.copyWith(priority: 'P1'));
                        setState(() => index++);
                      },
                    ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.schedule_send, size: 16, color: TempoColors.amber500),
                      label: const Text('Defer (P3)'),
                      onPressed: () async {
                        await service.updateTask(t.copyWith(priority: 'P3'));
                        setState(() => index++);
                      },
                    ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.check, size: 16, color: TempoColors.emerald500),
                      label: const Text('Mark Done'),
                      onPressed: () async {
                        await service.toggleTask(t);
                        setState(() {});
                      },
                    ),
                    TextButton(
                      onPressed: () => setState(() => index++),
                      child: const Text('Skip →'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

/// 5. Weekly Review Wizard with Markdown Export
Future<void> showWeeklyReviewWizard(
  BuildContext context, {
  required AuthSyncService service,
}) async {
  final now = DateTime.now();
  final cutoff = DateTime(now.year, now.month, now.day).subtract(const Duration(days: 6));
  final logs = service.focusLogs.where((l) => !l.deleted && !l.loggedDate.isBefore(cutoff)).toList();
  final focusMins = logs.fold<int>(0, (a, l) => a + l.minutes);
  final doneTasks = service.tasks.where((t) => !t.deleted && t.done).toList();
  final openP1 = service.tasks.where((t) => !t.deleted && !t.done && t.priority == 'P1').toList();
  final distractions = ProductivityStore.instance.distractions.where((d) => !d.loggedAt.isBefore(cutoff)).length;
  final reflectionCtrl = TextEditingController();

  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.auto_awesome_outlined, color: TempoColors.indigo500, size: 22),
          SizedBox(width: 8),
          Text('Weekly Review Wizard', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        ],
      ),
      content: SizedBox(
        width: 500,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  Chip(label: Text('${(focusMins / 60).toStringAsFixed(1)}h focused (7d)', style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700))),
                  Chip(label: Text('${doneTasks.length} tasks done', style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700))),
                  Chip(label: Text('${openP1.length} P1 remaining', style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700))),
                  Chip(label: Text('$distractions distractions parked', style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700))),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: reflectionCtrl,
                minLines: 3,
                maxLines: 5,
                decoration: const InputDecoration(
                  labelText: 'Key win & #1 focus priority for next week',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Close')),
        FilledButton.icon(
          icon: const Icon(Icons.copy_rounded, size: 16),
          label: const Text('Copy Weekly Markdown'),
          onPressed: () async {
            final md = StringBuffer()
              ..writeln('# Tempo Weekly Review (${formatYmd(now)})')
              ..writeln('- Focused (last 7d): **${(focusMins / 60).toStringAsFixed(1)}h** (${logs.length} sessions)')
              ..writeln('- Completed tasks: **${doneTasks.length}**')
              ..writeln('- Forest healthy trees: **${ForestStore.instance.healthyTreesCount}**')
              ..writeln('- Distractions caught: **$distractions**')
              ..writeln(reflectionCtrl.text.trim().isNotEmpty ? '\n## Next Week Note\n${reflectionCtrl.text.trim()}' : '');
            await Clipboard.setData(ClipboardData(text: md.toString()));
            if (ctx.mounted) {
              Navigator.of(ctx).pop();
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Weekly Review Markdown copied to clipboard!')),
              );
            }
          },
        ),
      ],
    ),
  );
  reflectionCtrl.dispose();
}

/// 6. Focus Soundscape Preset Configurator (persisted locally)
Future<void> showSoundscapeMixerDialog(BuildContext context) async {
  await GoalsStore.instance.ensureLoaded();
  var state = GoalsStore.instance.soundscape;

  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        return AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.headphones_rounded, color: TempoColors.emerald500, size: 22),
              SizedBox(width: 8),
              Text('Focus Soundscape', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            ],
          ),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Saves your preferred ambient profile and chime settings. (Offline audio loops are not bundled in this zip.)',
                  style: TextStyle(fontSize: 11, color: TempoColors.slate500),
                ),
                const SizedBox(height: 10),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Enable Soundscape Profile', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                  value: state.enabled,
                  onChanged: (v) => setState(() => state = state.copyWith(enabled: v)),
                ),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final p in const [
                      ('forest', '🌲 Forest'),
                      ('rain', '🌧️ Rain'),
                      ('brown_noise', '🎧 Brown Noise'),
                      ('cafe', '☕ Cafe'),
                      ('lofi', '🎵 Lo-Fi'),
                    ])
                      ChoiceChip(
                        label: Text(p.$2, style: const TextStyle(fontSize: 11.5)),
                        selected: state.activePreset == p.$1,
                        onSelected: (_) => setState(() => state = state.copyWith(activePreset: p.$1)),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    const Text('Volume', style: TextStyle(fontSize: 12)),
                    Expanded(
                      child: Slider(
                        value: state.ambientVolume,
                        onChanged: (v) => setState(() => state = state.copyWith(ambientVolume: v)),
                      ),
                    ),
                    Text('${(state.ambientVolume * 100).round()}%', style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                  ],
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('Chime when timer finishes', style: TextStyle(fontSize: 12.5)),
                  value: state.chimeOnComplete,
                  onChanged: (v) => setState(() => state = state.copyWith(chimeOnComplete: v == true)),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
            FilledButton(
              onPressed: () async {
                await GoalsStore.instance.updateSoundscape(state);
                if (ctx.mounted) Navigator.of(ctx).pop();
              },
              child: const Text('Save Profile'),
            ),
          ],
        );
      },
    ),
  );
}
