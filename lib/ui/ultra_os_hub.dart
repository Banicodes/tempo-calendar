import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../services/auth_sync_service.dart';
import '../services/forest_store.dart';
import '../services/goals_store.dart';
import '../services/productivity_store.dart';
import '../services/ultra_os_store.dart';
import '../services/universe_store.dart';
import 'tempo_theme.dart';

// ============================================================================
// 1. Weekly Time Budgets & Pace-to-Goal Engine (Reclaim.ai / Toggl style)
// ============================================================================

Future<void> showWeeklyBudgetsDialog(
  BuildContext context, {
  required AuthSyncService service,
}) async {
  await UltraOsStore.instance.ensureLoaded();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) => _WeeklyBudgetsDialog(service: service),
  );
}

class _WeeklyBudgetsDialog extends StatefulWidget {
  final AuthSyncService service;
  const _WeeklyBudgetsDialog({required this.service});

  @override
  State<_WeeklyBudgetsDialog> createState() => _WeeklyBudgetsDialogState();
}

class _WeeklyBudgetsDialogState extends State<_WeeklyBudgetsDialog> {
  final _catCtrl = TextEditingController();
  final _hrsCtrl = TextEditingController(text: '6');

  @override
  void initState() {
    super.initState();
    UltraOsStore.instance.addListener(_onChanged);
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _catCtrl.dispose();
    _hrsCtrl.dispose();
    UltraOsStore.instance.removeListener(_onChanged);
    super.dispose();
  }

  Color _paceColor(String state) => switch (state) {
        'met' => TempoColors.emerald500,
        'ahead' => TempoColors.indigo500,
        'on_track' => TempoColors.emerald500,
        _ => TempoColors.rose500,
      };

  Future<void> _scheduleDeficit(BudgetStatus st) async {
    final mins = math.min(90, math.max(30, (st.remainingHours * 60).round()));
    final slot = widget.service.findNextFreeSlot(DateTime.now(), durationMins: mins);
    await widget.service.addEvent(
      title: '${st.budget.category.toUpperCase()} Budget Catch-Up',
      startLocal: slot,
      endLocal: slot.add(Duration(minutes: mins)),
      category: st.budget.category,
      notes: 'Auto-scheduled by Tempo Weekly Time Budget Engine',
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Scheduled ${mins}m ${st.budget.category} block at ${slot.hour.toString().padLeft(2, '0')}:${slot.minute.toString().padLeft(2, '0')}!',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = UltraOsStore.instance;
    final statuses = UltraEngines.evaluateWeeklyBudgets(
      budgets: store.budgets,
      logs: widget.service.focusLogs,
    );

    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.pie_chart_outline_rounded, color: TempoColors.indigo500, size: 22),
          SizedBox(width: 8),
          Text('Weekly Time Budgets & Pace', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        ],
      ),
      content: SizedBox(
        width: 580,
        height: 450,
        child: Column(
          children: [
            Expanded(
              child: ListView.separated(
                itemCount: statuses.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (_, i) {
                  final st = statuses[i];
                  final col = _paceColor(st.paceState);
                  return Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: col.withOpacity(0.08),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: col.withOpacity(0.32)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${st.budget.category.toUpperCase()} · ${st.loggedHours.toStringAsFixed(1)}h / ${st.budget.targetHoursPerWeek.toStringAsFixed(1)}h',
                                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: col.withOpacity(0.18),
                                borderRadius: BorderRadius.circular(99),
                              ),
                              child: Text(
                                st.paceState.replaceAll('_', ' ').toUpperCase(),
                                style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: col),
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.delete_outline, size: 16),
                              onPressed: () => unawaited(store.deleteBudget(st.budget.id)),
                            ),
                          ],
                        ),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(99),
                          child: LinearProgressIndicator(
                            value: st.progress,
                            minHeight: 6,
                            valueColor: AlwaysStoppedAnimation(col),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Expected by today: ${st.expectedByTodayHours.toStringAsFixed(1)}h · Remaining: ${st.remainingHours.toStringAsFixed(1)}h',
                                style: const TextStyle(fontSize: 11, color: TempoColors.slate500),
                              ),
                            ),
                            if (st.remainingHours > 0.25)
                              OutlinedButton.icon(
                                onPressed: () => unawaited(_scheduleDeficit(st)),
                                icon: const Icon(Icons.auto_fix_high_rounded, size: 14),
                                label: const Text('Auto-Fill Deficit', style: TextStyle(fontSize: 11)),
                              ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _catCtrl,
                    decoration: const InputDecoration(isDense: true, hintText: 'Category (e.g. study, deep_work, gym)'),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 80,
                  child: TextField(
                    controller: _hrsCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(isDense: true, hintText: 'Hrs/wk'),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () {
                    final cat = _catCtrl.text.trim();
                    final hrs = double.tryParse(_hrsCtrl.text.trim()) ?? 5.0;
                    if (cat.isEmpty) return;
                    unawaited(store.upsertBudget(cat, hrs));
                    _catCtrl.clear();
                  },
                  child: const Text('Set'),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
      ],
    );
  }
}

// ============================================================================
// 2. D-Day Exam Pacer & Readiness Gauge
// ============================================================================

Future<void> showExamPacerDialog(
  BuildContext context, {
  required AuthSyncService service,
}) async {
  await ProductivityStore.instance.ensureLoaded();
  await UniverseStore.instance.ensureLoaded();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) => _ExamPacerDialog(service: service),
  );
}

class _ExamPacerDialog extends StatefulWidget {
  final AuthSyncService service;
  const _ExamPacerDialog({required this.service});

  @override
  State<_ExamPacerDialog> createState() => _ExamPacerDialogState();
}

class _ExamPacerDialogState extends State<_ExamPacerDialog> {
  String? _selectedCountdownId;

  @override
  Widget build(BuildContext context) {
    final countdowns = ProductivityStore.instance.countdowns;
    final defaultTarget = UltraEngines.defaultExamTarget(countdowns);
    String examTitle = defaultTarget.$1;
    DateTime examDate = defaultTarget.$2;

    if (_selectedCountdownId != null) {
      final hit = countdowns.where((c) => c.id == _selectedCountdownId).firstOrNull;
      if (hit != null) {
        examTitle = hit.title;
        examDate = hit.targetDate;
      }
    }

    final report = UltraEngines.computeExamPacer(
      examTitle: examTitle,
      targetDate: examDate,
      topics: UniverseStore.instance.syllabusTopics,
      flashcards: UniverseStore.instance.flashcards,
    );
    final gaugeColor = report.readinessPct >= 75
        ? TempoColors.emerald500
        : (report.readinessPct >= 45 ? TempoColors.amber500 : TempoColors.rose500);

    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.school_rounded, color: TempoColors.indigo500, size: 22),
          SizedBox(width: 8),
          Text('D-Day Exam Pacer & Readiness', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        ],
      ),
      content: SizedBox(
        width: 540,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (countdowns.isNotEmpty) ...[
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final c in countdowns)
                    ChoiceChip(
                      visualDensity: VisualDensity.compact,
                      label: Text('${c.title} (${c.formattedRemaining()})', style: const TextStyle(fontSize: 11)),
                      selected: (_selectedCountdownId ?? countdowns.first.id) == c.id,
                      onSelected: (_) => setState(() => _selectedCountdownId = c.id),
                    ),
                ],
              ),
              const SizedBox(height: 10),
            ],
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: gaugeColor.withOpacity(0.10),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: gaugeColor.withOpacity(0.4)),
              ),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 28,
                    backgroundColor: gaugeColor,
                    child: Text(
                      '${report.readinessPct.round()}%',
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: Colors.white),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${report.examTitle} · D-${report.daysRemaining}',
                            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
                        Text(
                          'Mastery: 🟢 ${report.greenTopics} · 🟡 ${report.amberTopics} · 🔴 ${report.redOrUntouchedTopics} (of ${report.totalTopics} topics)',
                          style: const TextStyle(fontSize: 11.5, color: TempoColors.slate500),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            ListTile(
              dense: true,
              leading: const Icon(Icons.menu_book_rounded, color: TempoColors.indigo500),
              title: const Text('Required Syllabus Pace'),
              trailing: Text('${report.requiredTopicsPerDay.toStringAsFixed(1)} topics/day',
                  style: const TextStyle(fontWeight: FontWeight.w800)),
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.style_rounded, color: TempoColors.amber500),
              title: Text('FSRS Flashcards Pace (${report.dueFlashcards} due now)'),
              trailing: Text('${report.requiredCardsPerDay.toStringAsFixed(0)} cards/day',
                  style: const TextStyle(fontWeight: FontWeight.w800)),
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.timer_outlined, color: TempoColors.emerald500),
              title: const Text('Recommended Daily Study Block'),
              trailing: Text('${report.recommendedDailyHours.toStringAsFixed(1)} hrs/day',
                  style: const TextStyle(fontWeight: FontWeight.w800, color: TempoColors.emerald500)),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
        FilledButton.icon(
          onPressed: () async {
            final mins = (report.recommendedDailyHours * 60).round().clamp(30, 120);
            final slot = widget.service.findNextFreeSlot(DateTime.now(), durationMins: mins);
            await widget.service.addEvent(
              title: 'Exam Prep: ${report.examTitle}',
              startLocal: slot,
              endLocal: slot.add(Duration(minutes: mins)),
              category: 'study',
              notes: 'Auto-scheduled by D-Day Exam Pacer (D-${report.daysRemaining})',
            );
            if (!context.mounted) return;
            Navigator.pop(context);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Scheduled ${mins}m study block for ${report.examTitle}!')),
            );
          },
          icon: const Icon(Icons.event_available_rounded, size: 16),
          label: const Text('Schedule Today’s Block'),
        ),
      ],
    );
  }
}

// ============================================================================
// 3. Daily MIT Sprint Board & WIP Limit (Sunsama / KanbanFlow style)
// ============================================================================

Future<void> showSprintBoardDialog(
  BuildContext context, {
  required AuthSyncService service,
}) async {
  await UltraOsStore.instance.ensureLoaded();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) => _SprintBoardDialog(service: service),
  );
}

class _SprintBoardDialog extends StatefulWidget {
  final AuthSyncService service;
  const _SprintBoardDialog({required this.service});

  @override
  State<_SprintBoardDialog> createState() => _SprintBoardDialogState();
}

class _SprintBoardDialogState extends State<_SprintBoardDialog> {
  @override
  void initState() {
    super.initState();
    UltraOsStore.instance.addListener(_onChanged);
    widget.service.addListener(_onChanged);
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    UltraOsStore.instance.removeListener(_onChanged);
    widget.service.removeListener(_onChanged);
    super.dispose();
  }

  Widget _lane({
    required String title,
    required Color color,
    required List<TempoTask> items,
    required Widget Function(TempoTask t) trailing,
  }) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: color.withOpacity(0.06),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withOpacity(0.30)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('$title (${items.length})',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: color)),
            const SizedBox(height: 6),
            Expanded(
              child: items.isEmpty
                  ? const Center(
                      child: Text('Empty', style: TextStyle(fontSize: 11, color: TempoColors.slate500)),
                    )
                  : ListView.separated(
                      itemCount: items.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 6),
                      itemBuilder: (_, i) {
                        final t = items[i];
                        return Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                          decoration: BoxDecoration(
                            color: Theme.of(context).cardColor,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: TempoColors.slate500.withOpacity(0.2)),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      t.title,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        decoration: t.done ? TextDecoration.lineThrough : null,
                                      ),
                                    ),
                                    Text('${t.durationMins}m · ${t.priority}',
                                        style: const TextStyle(fontSize: 10, color: TempoColors.slate500)),
                                  ],
                                ),
                              ),
                              trailing(t),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = UltraOsStore.instance;
    final all = widget.service.tasks.where((t) => !t.deleted).toList();
    final mits = all.where((t) => !t.done && store.isMit(t.id)).toList();
    final backlog = all.where((t) => !t.done && !store.isMit(t.id)).toList();
    final done = all.where((t) => t.done).take(15).toList();
    final mitTotalMins = mits.fold<int>(0, (a, t) => a + t.durationMins);
    final overloaded = mits.length > store.wipLimit;

    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.view_kanban_rounded, color: TempoColors.indigo500, size: 22),
          const SizedBox(width: 8),
          const Expanded(
            child: Text('Daily MIT Sprint Board', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          ),
          Text(
            'WIP ${mits.length}/${store.wipLimit} · ${(mitTotalMins / 60).toStringAsFixed(1)}h',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              color: overloaded ? TempoColors.rose500 : TempoColors.emerald500,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 720,
        height: 440,
        child: Column(
          children: [
            if (overloaded) ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: TempoColors.rose500.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '⚠️ WIP Limit Exceeded (${mits.length}/${store.wipLimit}): Demote lower-leverage tasks to protect deep focus.',
                  style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: TempoColors.rose500),
                ),
              ),
              const SizedBox(height: 8),
            ],
            Expanded(
              child: Row(
                children: [
                  _lane(
                    title: 'Backlog',
                    color: TempoColors.slate500,
                    items: backlog,
                    trailing: (t) => IconButton(
                      tooltip: 'Promote to Today’s MITs',
                      icon: const Icon(Icons.arrow_forward_rounded, size: 16, color: TempoColors.indigo500),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                      onPressed: () => unawaited(store.toggleMit(t.id)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _lane(
                    title: 'Today’s MITs',
                    color: TempoColors.indigo500,
                    items: mits,
                    trailing: (t) => Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'Demote to Backlog',
                          icon: const Icon(Icons.arrow_back_rounded, size: 15),
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                          onPressed: () => unawaited(store.toggleMit(t.id)),
                        ),
                        IconButton(
                          tooltip: 'Mark Done',
                          icon: const Icon(Icons.check_circle_outline, size: 16, color: TempoColors.emerald500),
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                          onPressed: () => unawaited(widget.service.toggleTask(t)),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  _lane(
                    title: 'Done',
                    color: TempoColors.emerald500,
                    items: done,
                    trailing: (t) => IconButton(
                      tooltip: 'Reopen task',
                      icon: const Icon(Icons.undo_rounded, size: 15),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                      onPressed: () => unawaited(widget.service.toggleTask(t)),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
      ],
    );
  }
}

// ============================================================================
// 4. Natural-Language Multi-Line Batch Importer
// ============================================================================

Future<void> showBatchImporterDialog(
  BuildContext context, {
  required AuthSyncService service,
}) async {
  await UniverseStore.instance.ensureLoaded();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) => _BatchImporterDialog(service: service),
  );
}

class _BatchImporterDialog extends StatefulWidget {
  final AuthSyncService service;
  const _BatchImporterDialog({required this.service});

  @override
  State<_BatchImporterDialog> createState() => _BatchImporterDialogState();
}

class _BatchImporterDialogState extends State<_BatchImporterDialog> {
  final _ctrl = TextEditingController();
  List<ParsedBatchItem> _parsed = [];

  static const _sampleText = '''Mon 10:00 OS Lecture 90m #study
Wed 14:30 Quant Lab 60m #focus
- Solve 5 DP problems 45m P1 #study
Syllabus: OS :: Virtual Memory & Page Replacement
Card: OS :: What is {{c1::thrashing}}? :: Excessive paging where CPU spends more time swapping than executing''';

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _reparse() {
    setState(() => _parsed = BatchScheduleParser.parse(_ctrl.text));
  }

  Future<void> _importAll() async {
    var evs = 0, tks = 0, syl = 0, cards = 0;
    for (final item in _parsed) {
      switch (item.kind) {
        case BatchItemKind.event:
          final start = item.startLocal ?? DateTime.now();
          await widget.service.addEvent(
            title: item.title,
            startLocal: start,
            endLocal: start.add(Duration(minutes: item.durationMins)),
            category: item.secondary,
          );
          evs++;
          break;
        case BatchItemKind.task:
          await widget.service.addTask(
            item.title,
            mins: item.durationMins,
            category: item.secondary,
            priority: item.extra.isEmpty ? 'P2' : item.extra,
          );
          tks++;
          break;
        case BatchItemKind.syllabus:
          await UniverseStore.instance.addSyllabusTopic(item.secondary, item.title);
          syl++;
          break;
        case BatchItemKind.flashcard:
          await UniverseStore.instance.addFlashcard(item.secondary, item.title, item.extra);
          cards++;
          break;
      }
    }
    if (!mounted) return;
    Navigator.pop(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Imported $evs events, $tks tasks, $syl syllabus topics, $cards flashcards!')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.playlist_add_rounded, color: TempoColors.indigo500, size: 22),
          const SizedBox(width: 8),
          const Expanded(
            child: Text('Smart Batch Importer', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          ),
          TextButton(
            onPressed: () {
              _ctrl.text = _sampleText;
              _reparse();
            },
            child: const Text('Load Example'),
          ),
        ],
      ),
      content: SizedBox(
        width: 620,
        height: 440,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Paste classes, tasks, syllabus lines ("Syllabus: Course :: Topic"), or flashcards ("Front :: Back"):',
              style: TextStyle(fontSize: 11.5, color: TempoColors.slate500),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _ctrl,
              maxLines: 6,
              onChanged: (_) => _reparse(),
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                hintText: 'Mon 10:00 OS Lecture 90m #study\n- Review notes 30m P1',
              ),
            ),
            const SizedBox(height: 10),
            Text('Live Preview (${_parsed.length} items detected):',
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            Expanded(
              child: ListView.separated(
                itemCount: _parsed.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (_, i) {
                  final p = _parsed[i];
                  final badgeColor = switch (p.kind) {
                    BatchItemKind.event => TempoColors.indigo500,
                    BatchItemKind.task => TempoColors.emerald500,
                    BatchItemKind.syllabus => TempoColors.amber500,
                    BatchItemKind.flashcard => TempoColors.rose500,
                  };
                  return ListTile(
                    dense: true,
                    leading: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: badgeColor.withOpacity(0.16),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(p.kind.name.toUpperCase(),
                          style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w800, color: badgeColor)),
                    ),
                    title: Text(p.title, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                    subtitle: Text(
                      p.kind == BatchItemKind.event && p.startLocal != null
                          ? '${formatYmd(p.startLocal!)} ${p.startLocal!.hour.toString().padLeft(2, '0')}:${p.startLocal!.minute.toString().padLeft(2, '0')} · ${p.durationMins}m'
                          : '${p.secondary} ${p.extra.isNotEmpty ? '· ${p.extra}' : ''}',
                      style: const TextStyle(fontSize: 11),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: _parsed.isEmpty ? null : () => unawaited(_importAll()),
          child: Text('Import ${_parsed.length} Items'),
        ),
      ],
    );
  }
}

// ============================================================================
// 5. Cross-Device Full Universe JSON Backup & Restore
// ============================================================================

Future<void> showBackupRestoreDialog(BuildContext context) async {
  final summary = await UniverseBackupCodec.exportAllTempoPrefs();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) => _BackupRestoreDialog(initialSummary: summary),
  );
}

class _BackupRestoreDialog extends StatefulWidget {
  final BackupSummary initialSummary;
  const _BackupRestoreDialog({required this.initialSummary});

  @override
  State<_BackupRestoreDialog> createState() => _BackupRestoreDialogState();
}

class _BackupRestoreDialogState extends State<_BackupRestoreDialog> {
  final _restoreCtrl = TextEditingController();
  String? _statusMsg;

  @override
  void dispose() {
    _restoreCtrl.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    try {
      final count = await UniverseBackupCodec.restoreTempoPrefs(_restoreCtrl.text.trim());
      await UltraOsStore.instance.reloadFromPrefs();
      await ForestStore.instance.ensureLoaded();
      await ProductivityStore.instance.ensureLoaded();
      await GoalsStore.instance.ensureLoaded();
      await UniverseStore.instance.ensureLoaded();
      if (!mounted) return;
      setState(() => _statusMsg = '✅ Restored $count Tempo Universe keys cleanly! Restart app for full reload.');
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusMsg = '❌ Restore failed: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.initialSummary;
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.backup_rounded, color: TempoColors.emerald500, size: 22),
          SizedBox(width: 8),
          Text('Universe Backup & Restore (JSON)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        ],
      ),
      content: SizedBox(
        width: 560,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: TempoColors.emerald500.withOpacity(0.10),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Snapshot ready: ${s.keyCount} local stores · SHA-256 ${s.sha256Short}…',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                  ),
                  FilledButton.icon(
                    onPressed: () {
                      unawaited(Clipboard.setData(ClipboardData(text: s.jsonPayload)));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Copied full Tempo Universe JSON backup to clipboard!')),
                      );
                    },
                    icon: const Icon(Icons.copy_rounded, size: 15),
                    label: const Text('Copy Backup'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            const Text('Restore from Backup JSON (validates SHA-256 integrity):',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            TextField(
              controller: _restoreCtrl,
              maxLines: 5,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                hintText: 'Paste tempo_universe_backup_v7 JSON here...',
              ),
            ),
            if (_statusMsg != null) ...[
              const SizedBox(height: 8),
              Text(_statusMsg!, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
        FilledButton(
          onPressed: () => unawaited(_restore()),
          child: const Text('Validate & Restore'),
        ),
      ],
    );
  }
}

// ============================================================================
// 6. Keyboard Shortcuts Cheat Sheet (? key)
// ============================================================================

Future<void> showKeyboardShortcutsDialog(BuildContext context) async {
  const shortcuts = [
    ('Ctrl+K / ⌘K', 'Open Command Palette (20+ instant actions)'),
    ('Ctrl+J / ⌘J', 'Open Interstitial Journal (timestamped mid-day log)'),
    ('?', 'Open this Keyboard Shortcuts Cheat Sheet'),
    ('T', 'Jump Calendar to Today'),
    ('D / 3 / W / M', 'Switch View: Day / 3-Day / Week / Month'),
    ('A / F / R', 'Switch View: Agenda / Focus Studio / Reports'),
    ('C', 'Create New Event'),
    ('/', 'Quick Calendar Search'),
    ('Esc', 'Close active drawer or inspector'),
  ];

  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.keyboard_rounded, color: TempoColors.indigo500, size: 22),
          SizedBox(width: 8),
          Text('Keyboard Shortcuts', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        ],
      ),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final s in shortcuts)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Container(
                      width: 115,
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: TempoColors.indigo500.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        s.$1,
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: TempoColors.indigo500),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(child: Text(s.$2, style: const TextStyle(fontSize: 12.5))),
                  ],
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
      ],
    ),
  );
}
