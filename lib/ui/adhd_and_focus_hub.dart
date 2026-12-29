import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../models/models.dart';
import '../services/forest_store.dart';
import '../services/auth_sync_service.dart';
import '../services/ultra_os_store.dart';
import '../services/universe_store.dart';
import 'tempo_theme.dart';

// ============================================================================
// 1. Super Focus Mode (Amazing Marvin SFM + Llama Life Estimated Finish Time)
// ============================================================================

Future<void> showSuperFocusModeDialog(
  BuildContext context, {
  required AuthSyncService service,
}) async {
  await showDialog<void>(
    context: context,
    builder: (_) => _SuperFocusModeDialog(service: service),
  );
}

class _SuperFocusModeDialog extends StatefulWidget {
  final AuthSyncService service;
  const _SuperFocusModeDialog({required this.service});

  @override
  State<_SuperFocusModeDialog> createState() => _SuperFocusModeDialogState();
}

class _SuperFocusModeDialogState extends State<_SuperFocusModeDialog> {
  int _index = 0;
  Timer? _timer;
  bool _running = false;
  int _elapsedSecs = 0;
  int _completedThisRun = 0;
  String? _cheerMessage;

  static const _cheers = [
    'Clean finish! Momentum unlocked.',
    'One less weight on your mind. Nice work!',
    'Locked in and delivered. Keep rolling!',
    'Boom! Dopamine earned the real way.',
  ];

  List<TempoTask> get _openTasks =>
      widget.service.tasks.where((t) => !t.deleted && !t.done).toList();

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _toggleTimer() {
    if (_running) {
      _timer?.cancel();
      setState(() => _running = false);
      return;
    }
    setState(() {
      _running = true;
      _cheerMessage = null;
    });
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _elapsedSecs += 1);
    });
  }

  Future<void> _completeCurrent(TempoTask task) async {
    _timer?.cancel();
    final mins = math.max(1, (_elapsedSecs / 60).round());
    await widget.service.toggleTask(task);
    if (_elapsedSecs >= 60) {
      await widget.service.logFocus(task.title, mins, category: task.category, mode: 'sfm');
      await ForestStore.instance.plantTree(title: task.title, minutes: mins, category: task.category);
      await UniverseStore.instance.addJournalEntry('Completed SFM sprint: ${task.title} (${mins}m)', kind: 'win');
      await UniverseStore.instance.paintCurrentSlotIfSubjectExists();
    }
    if (!mounted) return;
    setState(() {
      _running = false;
      _elapsedSecs = 0;
      _completedThisRun += 1;
      _cheerMessage = _cheers[_completedThisRun % _cheers.length];
      _index = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final tasks = _openTasks;
    final hasTask = tasks.isNotEmpty;
    final safeIdx = hasTask ? _index.clamp(0, tasks.length - 1) : 0;
    final current = hasTask ? tasks[safeIdx] : null;
    final targetSecs = (current?.durationMins ?? 25) * 60;
    final remaining = targetSecs - _elapsedSecs;
    final isOvertime = remaining < 0;
    final absSecs = remaining.abs();
    final clock =
        '${isOvertime ? '+' : ''}${(absSecs ~/ 60).toString().padLeft(2, '0')}:${(absSecs % 60).toString().padLeft(2, '0')}';

    final estFinish = DateTime.now().add(Duration(seconds: math.max(0, remaining)));
    final finishLabel =
        '${estFinish.hour.toString().padLeft(2, '0')}:${estFinish.minute.toString().padLeft(2, '0')}';

    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.center_focus_strong_rounded, color: TempoColors.indigo500, size: 22),
          const SizedBox(width: 8),
          const Expanded(
            child: Text('Super Focus Mode', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          ),
          if (_completedThisRun > 0)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: TempoColors.emerald500.withOpacity(0.16),
                borderRadius: BorderRadius.circular(99),
              ),
              child: Text(
                '$_completedThisRun done',
                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: TempoColors.emerald500),
              ),
            ),
        ],
      ),
      content: SizedBox(
        width: 500,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_cheerMessage != null) ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: TempoColors.emerald500.withOpacity(0.14),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: TempoColors.emerald500.withOpacity(0.4)),
                ),
                child: Text(
                  '🎉 $_cheerMessage',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: TempoColors.emerald500),
                ),
              ),
              const SizedBox(height: 10),
            ],
            if (current == null)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 28),
                child: Text(
                  'Zero open tasks left! You cleared your entire deck.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                ),
              )
            else ...[
              Text(
                'TASK ${safeIdx + 1} OF ${tasks.length} · EST. FINISH $finishLabel',
                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: TempoColors.slate500),
              ),
              const SizedBox(height: 8),
              Text(
                current.title,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w900),
              ),
              const SizedBox(height: 6),
              Text(
                '${current.priority} · ${current.durationMins}m estimate · ${current.category}',
                style: const TextStyle(fontSize: 12, color: TempoColors.slate500),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                decoration: BoxDecoration(
                  color: (isOvertime ? TempoColors.amber500 : TempoColors.indigo500).withOpacity(0.12),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: (isOvertime ? TempoColors.amber500 : TempoColors.indigo500).withOpacity(0.4),
                  ),
                ),
                child: Column(
                  children: [
                    Text(
                      clock,
                      style: TextStyle(
                        fontSize: 40,
                        fontWeight: FontWeight.w900,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: isOvertime ? TempoColors.amber500 : TempoColors.indigo500,
                      ),
                    ),
                    Text(
                      isOvertime ? 'OVERTIME — wrap up cleanly!' : 'Single-task tunnel active',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: isOvertime ? TempoColors.amber500 : TempoColors.slate500,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: _toggleTimer,
                    icon: Icon(_running ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 18),
                    label: Text(_running ? 'Pause' : 'Start'),
                  ),
                  FilledButton.icon(
                    onPressed: () => unawaited(_completeCurrent(current)),
                    style: FilledButton.styleFrom(backgroundColor: TempoColors.emerald500),
                    icon: const Icon(Icons.check_circle_outline, size: 18),
                    label: const Text('Done!'),
                  ),
                  OutlinedButton.icon(
                    onPressed: tasks.length > 1
                        ? () {
                            _timer?.cancel();
                            setState(() {
                              _running = false;
                              _elapsedSecs = 0;
                              _index = (safeIdx + 1) % tasks.length;
                            });
                          }
                        : null,
                    icon: const Icon(Icons.skip_next_rounded, size: 18),
                    label: const Text('Next Card'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(context);
                      unawaited(showProcrastinationWizardDialog(context, initialTask: current.title));
                    },
                    icon: const Icon(Icons.auto_fix_high_rounded, size: 16),
                    label: const Text('Help Me Start'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Exit Focus')),
      ],
    );
  }
}

// ============================================================================
// 2. Procrastination Wizard (3-Step Friction Breaker + 5m Starter Timer)
// ============================================================================

Future<void> showProcrastinationWizardDialog(
  BuildContext context, {
  String initialTask = '',
}) async {
  await showDialog<void>(
    context: context,
    builder: (_) => _ProcrastinationWizardDialog(initialTask: initialTask),
  );
}

class _ProcrastinationWizardDialog extends StatefulWidget {
  final String initialTask;
  const _ProcrastinationWizardDialog({required this.initialTask});

  @override
  State<_ProcrastinationWizardDialog> createState() => _ProcrastinationWizardDialogState();
}

class _ProcrastinationWizardDialogState extends State<_ProcrastinationWizardDialog> {
  int _step = 0;
  String _blocker = 'Too big / overwhelming';
  final _microCtrl = TextEditingController();
  Timer? _timer;
  int _secsLeft = 300;
  bool _running = false;

  static const _blockers = [
    ('Too big / overwhelming', 'Shrink it to a laughably tiny 2-minute physical first move.'),
    ('Unclear first step', 'Open the document or terminal and write 3 messy bullet points.'),
    ('Boring / low dopamine', 'Put on a favorite track and sprint for just 5 minutes.'),
    ('Fear of perfectionism', 'Aim for a deliberately ugly v0.1 draft — editing comes later.'),
  ];

  @override
  void initState() {
    super.initState();
    if (widget.initialTask.isNotEmpty) {
      _microCtrl.text = 'Open "${widget.initialTask}" and do just 2 minutes';
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _microCtrl.dispose();
    super.dispose();
  }

  void _start5Min() {
    _timer?.cancel();
    setState(() {
      _step = 2;
      _running = true;
      _secsLeft = 300;
    });
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_secsLeft <= 1) {
        _timer?.cancel();
        setState(() {
          _secsLeft = 0;
          _running = false;
        });
      } else {
        setState(() => _secsLeft -= 1);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final hint = _blockers.firstWhere((b) => b.$1 == _blocker, orElse: () => _blockers.first).$2;
    final clock = '${(_secsLeft ~/ 60).toString().padLeft(2, '0')}:${(_secsLeft % 60).toString().padLeft(2, '0')}';

    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.psychology_alt_rounded, color: TempoColors.amber500, size: 22),
          SizedBox(width: 8),
          Text('Procrastination Wizard', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        ],
      ),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_step == 0) ...[
              const Text('1/3 · What is making this task feel sticky right now?',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
              const SizedBox(height: 10),
              for (final b in _blockers)
                RadioListTile<String>(
                  dense: true,
                  value: b.$1,
                  groupValue: _blocker,
                  title: Text(b.$1, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                  onChanged: (v) => setState(() => _blocker = v ?? _blocker),
                ),
            ] else if (_step == 1) ...[
              const Text('2/3 · Name a 2-minute micro-step you cannot fail:',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Text(hint, style: const TextStyle(fontSize: 12, color: TempoColors.slate500)),
              const SizedBox(height: 12),
              TextField(
                controller: _microCtrl,
                decoration: const InputDecoration(
                  labelText: 'Tiny first step',
                  hintText: 'e.g. Open VS Code and write 1 test case',
                ),
              ),
            ] else ...[
              Center(
                child: Column(
                  children: [
                    const Text('3/3 · 5-Minute Permission to Stop',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 6),
                    Text(
                      _microCtrl.text.trim().isEmpty ? 'Just begin your tiny step.' : _microCtrl.text.trim(),
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      clock,
                      style: const TextStyle(
                        fontSize: 44,
                        fontWeight: FontWeight.w900,
                        color: TempoColors.emerald500,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _secsLeft == 0
                          ? '5 minutes done! Keep riding the wave or stop guilt-free.'
                          : (_running ? 'Starting is 80% of the battle...' : 'Paused'),
                      style: const TextStyle(fontSize: 12, color: TempoColors.slate500),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
        if (_step == 0)
          FilledButton(onPressed: () => setState(() => _step = 1), child: const Text('Next →'))
        else if (_step == 1)
          FilledButton(onPressed: _start5Min, child: const Text('Launch 5m Timer')),
      ],
    );
  }
}

// ============================================================================
// 3. Decision Breaker (Task Jar Randomizer + This-or-That VS Picker)
// ============================================================================

Future<void> showDecisionBreakerDialog(
  BuildContext context, {
  required AuthSyncService service,
}) async {
  await showDialog<void>(
    context: context,
    builder: (_) => _DecisionBreakerDialog(service: service),
  );
}

class _DecisionBreakerDialog extends StatefulWidget {
  final AuthSyncService service;
  const _DecisionBreakerDialog({required this.service});

  @override
  State<_DecisionBreakerDialog> createState() => _DecisionBreakerDialogState();
}

class _DecisionBreakerDialogState extends State<_DecisionBreakerDialog> {
  final _rng = math.Random();
  TempoTask? _jarPick;
  List<TempoTask> _challengers = [];
  TempoTask? _champion;
  int _nextIdx = 2;

  List<TempoTask> get _openTasks =>
      widget.service.tasks.where((t) => !t.deleted && !t.done).toList();

  @override
  void initState() {
    super.initState();
    _resetTournament();
  }

  void _resetTournament() {
    final open = [..._openTasks]..shuffle(_rng);
    _challengers = open;
    _champion = open.isNotEmpty ? open.first : null;
    _nextIdx = 1;
  }

  void _spinJar() {
    final open = _openTasks;
    if (open.isEmpty) return;
    setState(() => _jarPick = open[_rng.nextInt(open.length)]);
  }

  void _pickWinner(TempoTask winner) {
    setState(() {
      _champion = winner;
      _nextIdx += 1;
    });
  }

  @override
  Widget build(BuildContext context) {
    final open = _openTasks;
    final hasDuel = _champion != null && _nextIdx < _challengers.length;
    final contender = hasDuel ? _challengers[_nextIdx] : null;

    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.casino_rounded, color: TempoColors.indigo500, size: 22),
          SizedBox(width: 8),
          Text('Task Jar & This-or-That', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        ],
      ),
      content: SizedBox(
        width: 520,
        child: open.isEmpty
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: Text('Add at least 1 open task to spin the Task Jar or run a This-or-That duel.'),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('🎲 Task Jar (Zero-Friction Random Pick)',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: TempoColors.indigo500.withOpacity(0.10),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            _jarPick == null
                                ? 'Tap Spin to pull a random open task from your jar.'
                                : 'Picked: ${_jarPick!.title} (${_jarPick!.durationMins}m)',
                            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(onPressed: _spinJar, child: const Text('Spin')),
                    ],
                  ),
                  const SizedBox(height: 16),
                  const Text('⚔️ This-or-That Knockout (Beat Decision Paralysis)',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 8),
                  if (hasDuel && contender != null)
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => _pickWinner(_champion!),
                            style: OutlinedButton.styleFrom(padding: const EdgeInsets.all(14)),
                            child: Text(_champion!.title, textAlign: TextAlign.center),
                          ),
                        ),
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 10),
                          child: Text('VS', style: TextStyle(fontWeight: FontWeight.w900, color: TempoColors.amber500)),
                        ),
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => _pickWinner(contender),
                            style: OutlinedButton.styleFrom(padding: const EdgeInsets.all(14)),
                            child: Text(contender.title, textAlign: TextAlign.center),
                          ),
                        ),
                      ],
                    )
                  else if (_champion != null)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: TempoColors.emerald500.withOpacity(0.14),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: TempoColors.emerald500.withOpacity(0.45)),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '🏆 Winner: ${_champion!.title} (${_champion!.durationMins}m)',
                              style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
                            ),
                          ),
                          TextButton(
                            onPressed: () => setState(_resetTournament),
                            child: const Text('Rematch'),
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
// 4. Spiciness Task Breaker (Goblin Tools 1-5 Chilis Offline Breakdown)
// ============================================================================

Future<void> showSpicinessBreakerDialog(
  BuildContext context, {
  required AuthSyncService service,
}) async {
  await showDialog<void>(
    context: context,
    builder: (_) => _SpicinessBreakerDialog(service: service),
  );
}

class _SpicinessBreakerDialog extends StatefulWidget {
  final AuthSyncService service;
  const _SpicinessBreakerDialog({required this.service});

  @override
  State<_SpicinessBreakerDialog> createState() => _SpicinessBreakerDialogState();
}

class _SpicinessBreakerDialogState extends State<_SpicinessBreakerDialog> {
  final _taskCtrl = TextEditingController(text: 'Study Chapter 4 & solve lab');
  int _spiciness = 3;
  List<String> _steps = [];
  Set<int> _selected = {};

  @override
  void initState() {
    super.initState();
    _generate();
  }

  @override
  void dispose() {
    _taskCtrl.dispose();
    super.dispose();
  }

  void _generate() {
    final s = UniverseEngines.breakDownTaskOffline(_taskCtrl.text, _spiciness);
    setState(() {
      _steps = s;
      _selected = {for (var i = 0; i < s.length; i++) i};
    });
  }

  Future<void> _addSelected() async {
    var added = 0;
    for (var i = 0; i < _steps.length; i++) {
      if (_selected.contains(i)) {
        await widget.service.addTask(_steps[i], mins: 15, category: 'focus', priority: 'P2');
        added++;
      }
    }
    if (!mounted) return;
    Navigator.pop(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Added $added micro-step tasks to Tempo!')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final chilis = '🌶️' * _spiciness;
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.local_fire_department_rounded, color: TempoColors.rose500, size: 22),
          SizedBox(width: 8),
          Text('Spiciness Task Breaker', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        ],
      ),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _taskCtrl,
                    decoration: const InputDecoration(labelText: 'Overwhelming task to break down'),
                    onSubmitted: (_) => _generate(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(onPressed: _generate, child: const Text('Break')),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Text('Spiciness: $chilis ($_spiciness/5)',
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                Expanded(
                  child: Slider(
                    value: _spiciness.toDouble(),
                    min: 1,
                    max: 5,
                    divisions: 4,
                    onChanged: (v) {
                      _spiciness = v.round();
                      _generate();
                    },
                  ),
                ),
              ],
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 240),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _steps.length,
                itemBuilder: (_, i) => CheckboxListTile(
                  dense: true,
                  value: _selected.contains(i),
                  title: Text(_steps[i], style: const TextStyle(fontSize: 12.5)),
                  onChanged: (v) => setState(() {
                    if (v == true) {
                      _selected.add(i);
                    } else {
                      _selected.remove(i);
                    }
                  }),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
        FilledButton(
          onPressed: _selected.isEmpty ? null : () => unawaited(_addSelected()),
          child: Text('Add ${_selected.length} as Tasks'),
        ),
      ],
    );
  }
}

// ============================================================================
// 5. Queued Focus Playlists (Llama Life / Routinery Mid-Run Reorder & Skip)
// ============================================================================

Future<void> showFocusPlaylistDialog(
  BuildContext context, {
  required AuthSyncService service,
}) async {
  await showDialog<void>(
    context: context,
    builder: (_) => _FocusPlaylistDialog(service: service),
  );
}

class _FocusPlaylistDialog extends StatefulWidget {
  final AuthSyncService service;
  const _FocusPlaylistDialog({required this.service});

  @override
  State<_FocusPlaylistDialog> createState() => _FocusPlaylistDialogState();
}

class _FocusPlaylistDialogState extends State<_FocusPlaylistDialog> {
  int _selectedPlaylistIdx = 0;
  late List<PlaylistStep> _queue;
  int _activeIdx = 0;
  int _secsLeft = 0;
  bool _running = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _loadPlaylist(0);
  }

  void _loadPlaylist(int idx) {
    _timer?.cancel();
    final all = UltraOsStore.instance.allPlaylists;
    final pl = all[idx.clamp(0, all.length - 1)];
    setState(() {
      _selectedPlaylistIdx = idx;
      _queue = [...pl.steps];
      _activeIdx = 0;
      _secsLeft = _queue.isNotEmpty ? _queue.first.durationMinutes * 60 : 0;
      _running = false;
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _toggleRun() {
    if (_queue.isEmpty) return;
    if (_running) {
      _timer?.cancel();
      setState(() => _running = false);
      return;
    }
    setState(() => _running = true);
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_secsLeft <= 1) {
        unawaited(_completeStep());
      } else {
        setState(() => _secsLeft -= 1);
      }
    });
  }

  Future<void> _completeStep() async {
    _timer?.cancel();
    final step = _queue[_activeIdx];
    if (!step.isBreak) {
      await widget.service.logFocus(step.title, step.durationMinutes, category: 'focus', mode: 'playlist');
      await ForestStore.instance.plantTree(title: step.title, minutes: step.durationMinutes);
      await UniverseStore.instance.addJournalEntry('Finished playlist block: ${step.title} (${step.durationMinutes}m)', kind: 'transition');
      await UniverseStore.instance.paintCurrentSlotIfSubjectExists();
    }
    if (!mounted) return;
    if (_activeIdx + 1 < _queue.length) {
      setState(() {
        _activeIdx += 1;
        _secsLeft = _queue[_activeIdx].durationMinutes * 60;
        _running = false;
      });
    } else {
      setState(() {
        _running = false;
        _secsLeft = 0;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('🎉 Focus Playlist complete!')),
      );
    }
  }

  void _skipToEnd() {
    if (_activeIdx >= _queue.length - 1) return;
    setState(() {
      final item = _queue.removeAt(_activeIdx);
      _queue.add(item);
      _secsLeft = _queue[_activeIdx].durationMinutes * 60;
    });
  }

  void _addFiveMins() {
    if (_queue.isEmpty) return;
    setState(() {
      _queue[_activeIdx] = _queue[_activeIdx].copyWith(durationMinutes: _queue[_activeIdx].durationMinutes + 5);
      _secsLeft += 300;
    });
  }

  @override
  Widget build(BuildContext context) {
    final remTotalSecs = _secsLeft +
        _queue.skip(_activeIdx + 1).fold<int>(0, (a, s) => a + s.durationMinutes * 60);
    final projectedEnd = DateTime.now().add(Duration(seconds: remTotalSecs));
    final finishStr =
        '${projectedEnd.hour.toString().padLeft(2, '0')}:${projectedEnd.minute.toString().padLeft(2, '0')}';
    final clock = '${(_secsLeft ~/ 60).toString().padLeft(2, '0')}:${(_secsLeft % 60).toString().padLeft(2, '0')}';

    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.queue_music_rounded, color: TempoColors.indigo500, size: 22),
          const SizedBox(width: 8),
          const Expanded(
            child: Text('Queued Focus Playlists', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          ),
          Text('Finish ~$finishStr',
              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: TempoColors.emerald500)),
        ],
      ),
      content: SizedBox(
        width: 560,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (var i = 0; i < UltraOsStore.instance.allPlaylists.length; i++)
                  ChoiceChip(
                    label: Text(UltraOsStore.instance.allPlaylists[i].name, style: const TextStyle(fontSize: 11)),
                    selected: _selectedPlaylistIdx == i,
                    onSelected: (_) => _loadPlaylist(i),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: TempoColors.indigo500.withOpacity(0.10),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _queue.isNotEmpty ? _queue[_activeIdx].title : 'Done',
                          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
                        ),
                        Text('Step ${_activeIdx + 1} of ${_queue.length}',
                            style: const TextStyle(fontSize: 11, color: TempoColors.slate500)),
                      ],
                    ),
                  ),
                  Text(
                    clock,
                    style: const TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w900,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                FilledButton.icon(
                  onPressed: _toggleRun,
                  icon: Icon(_running ? Icons.pause : Icons.play_arrow, size: 16),
                  label: Text(_running ? 'Pause' : 'Run Queue'),
                ),
                OutlinedButton(onPressed: _addFiveMins, child: const Text('+5m')),
                OutlinedButton(onPressed: _skipToEnd, child: const Text('Skip → End')),
                OutlinedButton(
                  onPressed: () => unawaited(_completeStep()),
                  child: const Text('Complete Step'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 190),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _queue.length,
                itemBuilder: (_, i) {
                  final s = _queue[i];
                  final isNow = i == _activeIdx;
                  final isDone = i < _activeIdx;
                  return ListTile(
                    dense: true,
                    leading: Icon(
                      isDone
                          ? Icons.check_circle
                          : (s.isBreak ? Icons.coffee_outlined : Icons.bolt_rounded),
                      size: 18,
                      color: isDone
                          ? TempoColors.emerald500
                          : (isNow ? TempoColors.indigo500 : TempoColors.slate400),
                    ),
                    title: Text(
                      s.title,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: isNow ? FontWeight.w800 : FontWeight.w500,
                        decoration: isDone ? TextDecoration.lineThrough : null,
                      ),
                    ),
                    trailing: Text('${s.durationMinutes}m',
                        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                  );
                },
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
// 6. Retro OLED Split-Flap Desk Flip-Clock (FLIP / Study Bunny aesthetic)
// ============================================================================

Future<void> showFlipClockDialog(BuildContext context) async {
  await showDialog<void>(
    context: context,
    builder: (_) => const _FlipClockDialog(),
  );
}

class _FlipClockDialog extends StatefulWidget {
  const _FlipClockDialog();

  @override
  State<_FlipClockDialog> createState() => _FlipClockDialogState();
}

class _FlipClockDialogState extends State<_FlipClockDialog> {
  Timer? _timer;
  bool _stopwatchMode = true;
  bool _running = false;
  int _secs = 0;
  int _focusLevel = 4; // 1..5 FLIP Focus Level

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _toggle() {
    if (_running) {
      _timer?.cancel();
      setState(() => _running = false);
      return;
    }
    setState(() => _running = true);
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {
        if (_stopwatchMode) {
          _secs += 1;
        } else if (_secs > 0) {
          _secs -= 1;
        } else {
          _timer?.cancel();
          _running = false;
        }
      });
    });
  }

  Widget _flapCard(String digits, String label) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 92,
          height: 98,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: const Color(0xFF141418),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.white12),
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              Text(
                digits,
                style: const TextStyle(
                  fontSize: 52,
                  fontWeight: FontWeight.w900,
                  color: Color(0xFFF8FAFC),
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              Container(height: 1.5, width: double.infinity, color: Colors.black.withOpacity(0.7)),
            ],
          ),
        ),
        const SizedBox(height: 4),
        Text(label, style: const TextStyle(fontSize: 10, color: Colors.white54, fontWeight: FontWeight.w700)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final h = (_secs ~/ 3600).toString().padLeft(2, '0');
    final m = ((_secs % 3600) ~/ 60).toString().padLeft(2, '0');
    final s = (_secs % 60).toString().padLeft(2, '0');

    return AlertDialog(
      backgroundColor: const Color(0xFF060608),
      title: const Row(
        children: [
          Icon(Icons.av_timer_rounded, color: TempoColors.amber500, size: 20),
          SizedBox(width: 8),
          Text('Retro OLED Flip-Clock',
              style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800, color: Colors.white)),
        ],
      ),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _flapCard(h, 'HRS'),
                const SizedBox(width: 10),
                _flapCard(m, 'MIN'),
                const SizedBox(width: 10),
                _flapCard(s, 'SEC'),
              ],
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              alignment: WrapAlignment.center,
              children: [
                ChoiceChip(
                  label: const Text('Stopwatch', style: TextStyle(fontSize: 11)),
                  selected: _stopwatchMode,
                  onSelected: (_) {
                    _timer?.cancel();
                    setState(() {
                      _stopwatchMode = true;
                      _running = false;
                      _secs = 0;
                    });
                  },
                ),
                ChoiceChip(
                  label: const Text('25m Countdown', style: TextStyle(fontSize: 11)),
                  selected: !_stopwatchMode,
                  onSelected: (_) {
                    _timer?.cancel();
                    setState(() {
                      _stopwatchMode = false;
                      _running = false;
                      _secs = 1500;
                    });
                  },
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Text('Focus Level:', style: TextStyle(fontSize: 11, color: Colors.white70)),
                const SizedBox(width: 6),
                for (var lv = 1; lv <= 5; lv++)
                  InkWell(
                    onTap: () => setState(() => _focusLevel = lv),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: Icon(
                        lv <= _focusLevel ? Icons.star_rounded : Icons.star_border_rounded,
                        size: 18,
                        color: TempoColors.amber500,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: _toggle,
                  icon: Icon(_running ? Icons.pause : Icons.play_arrow, size: 18),
                  label: Text(_running ? 'Pause' : 'Start'),
                ),
                const SizedBox(width: 10),
                OutlinedButton(
                  onPressed: () {
                    _timer?.cancel();
                    setState(() {
                      _running = false;
                      _secs = _stopwatchMode ? 0 : 1500;
                    });
                  },
                  child: const Text('Reset'),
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
