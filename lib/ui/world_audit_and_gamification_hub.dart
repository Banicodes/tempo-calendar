import 'dart:async';
import 'package:flutter/material.dart';

import '../services/forest_store.dart';
import '../services/goals_store.dart';
import '../services/auth_sync_service.dart';
import '../services/universe_store.dart';
import 'adhd_and_focus_hub.dart';
import 'study_and_pkm_hub.dart';
import 'ultra_os_hub.dart';
import 'tempo_theme.dart';

// ============================================================================
// 1. World Clock Scrubber & Golden Overlap Finder (Notion Cal / World Time Buddy)
// ============================================================================

Future<void> showWorldClockDialog(BuildContext context) async {
  await UniverseStore.instance.ensureLoaded();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) => const _WorldClockDialog(),
  );
}

class _WorldClockDialog extends StatefulWidget {
  const _WorldClockDialog();

  @override
  State<_WorldClockDialog> createState() => _WorldClockDialogState();
}

class _WorldClockDialogState extends State<_WorldClockDialog> {
  double _utcHourSlider = DateTime.now().toUtc().hour.toDouble();

  static const _presetCities = [
    WorldClockZone(id: 'z-sf', label: 'PST', city: 'San Francisco', utcOffsetMinutes: -480),
    WorldClockZone(id: 'z-ber', label: 'CET', city: 'Berlin / Paris', utcOffsetMinutes: 60),
    WorldClockZone(id: 'z-dxb', label: 'GST', city: 'Dubai', utcOffsetMinutes: 240),
    WorldClockZone(id: 'z-sgp', label: 'SGT', city: 'Singapore', utcOffsetMinutes: 480),
    WorldClockZone(id: 'z-syd', label: 'AEDT', city: 'Sydney', utcOffsetMinutes: 660),
  ];

  @override
  void initState() {
    super.initState();
    UniverseStore.instance.addListener(_onChanged);
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    UniverseStore.instance.removeListener(_onChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final store = UniverseStore.instance;
    final nowUtc = DateTime.now().toUtc();
    final refUtc = DateTime.utc(nowUtc.year, nowUtc.month, nowUtc.day, _utcHourSlider.round(), 0);

    // Find Golden Overlap UTC hours where average score across all zones is highest
    final bestHours = <(int, double)>[];
    for (var h = 0; h < 24; h++) {
      final probe = DateTime.utc(nowUtc.year, nowUtc.month, nowUtc.day, h, 0);
      final sum = store.worldZones.fold<double>(0, (a, z) => a + z.hourScore(z.convertUtc(probe).hour));
      final avg = store.worldZones.isEmpty ? 0.0 : sum / store.worldZones.length;
      if (avg >= 0.75) bestHours.add((h, avg));
    }

    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.public_rounded, color: TempoColors.indigo500, size: 22),
          SizedBox(width: 8),
          Text('World Clock & Golden Overlap', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        ],
      ),
      content: SizedBox(
        width: 580,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('Scrub UTC Hour: ${_utcHourSlider.round().toString().padLeft(2, '0')}:00 UTC',
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
                Expanded(
                  child: Slider(
                    value: _utcHourSlider,
                    min: 0,
                    max: 23,
                    divisions: 23,
                    onChanged: (v) => setState(() => _utcHourSlider = v),
                  ),
                ),
              ],
            ),
            if (bestHours.isNotEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: TempoColors.emerald500.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '✨ Golden Overlap Windows (UTC): ${bestHours.take(6).map((b) => '${b.$1.toString().padLeft(2, '0')}:00').join(', ')}',
                  style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: TempoColors.emerald500),
                ),
              ),
            const SizedBox(height: 10),
            for (final z in store.worldZones)
              Builder(builder: (_) {
                final local = z.convertUtc(refUtc);
                final sc = z.hourScore(local.hour);
                final statusColor = sc >= 1.0
                    ? TempoColors.emerald500
                    : (sc >= 0.5 ? TempoColors.amber500 : TempoColors.slate500);
                final statusLabel = sc >= 1.0 ? 'Work' : (sc >= 0.5 ? 'Edge' : 'Sleep');
                final timeStr =
                    '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
                return ListTile(
                  dense: true,
                  leading: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: statusColor.withOpacity(0.16),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(z.label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: statusColor)),
                  ),
                  title: Text('${z.city} (${z.offsetBadge})',
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('$timeStr · $statusLabel',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: statusColor,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          )),
                      if (store.worldZones.length > 1)
                        IconButton(
                          icon: const Icon(Icons.close, size: 15),
                          onPressed: () => unawaited(store.removeWorldZone(z.id)),
                        ),
                    ],
                  ),
                );
              }),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final p in _presetCities)
                  if (!store.worldZones.any((z) => z.label == p.label))
                    ActionChip(
                      visualDensity: VisualDensity.compact,
                      label: Text('+ ${p.city}', style: const TextStyle(fontSize: 11)),
                      onPressed: () => unawaited(store.addWorldZone(p)),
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
// 2. Focus Pulse Grade & Calendar Fragmentation Diagnostic (RescueTime / Clockwise)
// ============================================================================

Future<void> showFocusPulseAndAuditDialog(
  BuildContext context, {
  required AuthSyncService service,
}) async {
  await showDialog<void>(
    context: context,
    builder: (_) => _FocusPulseAndAuditDialog(service: service),
  );
}

class _FocusPulseAndAuditDialog extends StatelessWidget {
  final AuthSyncService service;
  const _FocusPulseAndAuditDialog({required this.service});

  @override
  Widget build(BuildContext context) {
    final pulse = UniverseEngines.computeFocusPulse(service.focusLogs, days: 7);
    final frag = UniverseEngines.computeFragmentation(day: DateTime.now(), events: service.events);

    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.analytics_rounded, color: TempoColors.indigo500, size: 22),
          SizedBox(width: 8),
          Text('Focus Pulse & Fragmentation Audit', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        ],
      ),
      content: SizedBox(
        width: 540,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: TempoColors.indigo500.withOpacity(0.10),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 26,
                    backgroundColor: TempoColors.indigo500,
                    child: Text(
                      pulse.grade,
                      style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900, color: Colors.white),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('7-Day Weighted Focus Pulse',
                            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800)),
                        Text(
                          'Pulse ${pulse.pulseScore.round()}/100 · Avg Session ${pulse.avgSessionMins.round()}m · Total ${(pulse.totalFocusMins / 60).toStringAsFixed(1)}h',
                          style: const TextStyle(fontSize: 12, color: TempoColors.slate500),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            const Text('Today’s Calendar Fragmentation (09:00–18:00)',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            ListTile(
              dense: true,
              leading: const Icon(Icons.shield_outlined, color: TempoColors.emerald500),
              title: Text('${frag.deepBlocksCount} Deep Work Windows (≥2h uninterrupted)'),
              trailing: Text('${(frag.deepFocusMins / 60).toStringAsFixed(1)}h',
                  style: const TextStyle(fontWeight: FontWeight.w800, color: TempoColors.emerald500)),
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.broken_image_outlined, color: TempoColors.amber500),
              title: const Text('Fragmented Gaps (<2h Swiss-cheese slots)'),
              trailing: Text('${frag.fragmentedMins}m (${(frag.fragmentationRatio * 100).round()}%)',
                  style: const TextStyle(fontWeight: FontWeight.w800, color: TempoColors.amber500)),
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.swap_horiz_rounded, color: TempoColors.rose500),
              title: Text('Context-Switch Tax (${frag.meetingTransitions} meeting blocks × 15m)'),
              trailing: Text('~${frag.estimatedSwitchCostMins}m',
                  style: const TextStyle(fontWeight: FontWeight.w800, color: TempoColors.rose500)),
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
// 3. Real-Life XP Reward Shop, Streak Shields & Achievement Trophy Case
// ============================================================================

Future<void> showRewardsAndTrophiesDialog(
  BuildContext context, {
  required AuthSyncService service,
}) async {
  await UniverseStore.instance.ensureLoaded();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) => _RewardsAndTrophiesDialog(service: service),
  );
}

class _RewardsAndTrophiesDialog extends StatefulWidget {
  final AuthSyncService service;
  const _RewardsAndTrophiesDialog({required this.service});

  @override
  State<_RewardsAndTrophiesDialog> createState() => _RewardsAndTrophiesDialogState();
}

class _RewardsAndTrophiesDialogState extends State<_RewardsAndTrophiesDialog> {
  int _tab = 0; // 0 = Reward Shop & Shields, 1 = Trophy Case
  final _titleCtrl = TextEditingController();
  final _costCtrl = TextEditingController(text: '250');

  @override
  void initState() {
    super.initState();
    UniverseStore.instance.addListener(_onChanged);
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _costCtrl.dispose();
    UniverseStore.instance.removeListener(_onChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final store = UniverseStore.instance;
    final xp = GoalsStore.computeXp(
      logs: widget.service.focusLogs,
      tasks: widget.service.tasks,
      healthyTrees: ForestStore.instance.healthyTreesCount,
    );
    final spendable = (xp.totalXp - store.spentXp).clamp(0, 9999999);
    final trophies = UniverseEngines.evaluateTrophies(
      logs: widget.service.focusLogs,
      tasks: widget.service.tasks,
      healthyTrees: ForestStore.instance.healthyTreesCount,
      journalCount: store.journalEntries.length,
      flashcardsReviewed: store.totalFlashcardReviews,
    );

    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.emoji_events_rounded, color: TempoColors.amber500, size: 22),
          const SizedBox(width: 8),
          const Expanded(
            child: Text('XP Rewards, Shields & Trophies', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800)),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: TempoColors.indigo500.withOpacity(0.16),
              borderRadius: BorderRadius.circular(99),
            ),
            child: Text('$spendable XP',
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w900, color: TempoColors.indigo500)),
          ),
        ],
      ),
      content: SizedBox(
        width: 580,
        height: 460,
        child: Column(
          children: [
            Row(
              children: [
                ChoiceChip(
                  label: const Text('Reward Shop & Shields', style: TextStyle(fontSize: 12)),
                  selected: _tab == 0,
                  onSelected: (_) => setState(() => _tab = 0),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: Text('Trophies (${trophies.where((t) => t.unlocked).length}/${trophies.length})',
                      style: const TextStyle(fontSize: 12)),
                  selected: _tab == 1,
                  onSelected: (_) => setState(() => _tab = 1),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Expanded(
              child: _tab == 0
                  ? ListView(
                      children: [
                        // Streak Shields & Vacation Pause Mode
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: TempoColors.emerald500.withOpacity(0.10),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Column(
                            children: [
                              Row(
                                children: [
                                  const Icon(Icons.shield_rounded, color: TempoColors.emerald500, size: 18),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text('Streak Freeze Shields: ${store.streakShields}/2',
                                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
                                  ),
                                  OutlinedButton(
                                    onPressed: store.streakShields < 2 && spendable >= 150
                                        ? () => unawaited(store.buyStreakShield(xp.totalXp))
                                        : null,
                                    child: const Text('Buy Shield (150 XP)', style: TextStyle(fontSize: 11)),
                                  ),
                                ],
                              ),
                              SwitchListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                title: const Text('Vacation / Recovery Pause Mode',
                                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                                subtitle: const Text('Freezes streaks guilt-free while resting or traveling',
                                    style: TextStyle(fontSize: 11)),
                                value: store.pauseModeActive,
                                onChanged: (v) => unawaited(store.setPauseMode(v)),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 10),
                        for (final r in store.rewards)
                          ListTile(
                            dense: true,
                            leading: Text(r.emoji, style: const TextStyle(fontSize: 22)),
                            title: Text(r.title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                            subtitle: Text('Claimed ${r.timesClaimed}× · ${r.costXp} XP',
                                style: const TextStyle(fontSize: 11)),
                            trailing: FilledButton(
                              onPressed: spendable >= r.costXp
                                  ? () async {
                                      final ok = await store.claimReward(r.id, xp.totalXp);
                                      if (ok && context.mounted) {
                                        ScaffoldMessenger.of(context).showSnackBar(
                                          SnackBar(content: Text('🎉 Enjoy your reward: ${r.title}!')),
                                        );
                                      }
                                    }
                                  : null,
                              child: const Text('Claim', style: TextStyle(fontSize: 11.5)),
                            ),
                          ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _titleCtrl,
                                decoration: const InputDecoration(isDense: true, hintText: 'Custom guilt-free reward...'),
                              ),
                            ),
                            const SizedBox(width: 6),
                            SizedBox(
                              width: 75,
                              child: TextField(
                                controller: _costCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(isDense: true, hintText: 'XP'),
                              ),
                            ),
                            const SizedBox(width: 6),
                            OutlinedButton(
                              onPressed: () {
                                if (_titleCtrl.text.trim().isEmpty) return;
                                final cost = int.tryParse(_costCtrl.text.trim()) ?? 200;
                                unawaited(store.addReward(_titleCtrl.text, '🎁', cost));
                                _titleCtrl.clear();
                              },
                              child: const Text('Add'),
                            ),
                          ],
                        ),
                      ],
                    )
                  : ListView.separated(
                      itemCount: trophies.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (_, i) {
                        final t = trophies[i];
                        return Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: (t.unlocked ? TempoColors.amber500 : TempoColors.slate500).withOpacity(0.10),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: t.unlocked ? TempoColors.amber500 : Colors.transparent,
                            ),
                          ),
                          child: Row(
                            children: [
                              Text(t.emoji, style: const TextStyle(fontSize: 26)),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(t.title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
                                    Text(t.subtitle, style: const TextStyle(fontSize: 11, color: TempoColors.slate500)),
                                    const SizedBox(height: 4),
                                    LinearProgressIndicator(value: t.progress, minHeight: 5),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 10),
                              Text(
                                t.unlocked ? 'UNLOCKED' : '${t.current}/${t.target}',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  color: t.unlocked ? TempoColors.amber500 : TempoColors.slate500,
                                ),
                              ),
                            ],
                          ),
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
// 4. Stay-in-Touch People Cadence Tracker (Lunatask CRM-Lite)
// ============================================================================

Future<void> showPeopleCadenceDialog(
  BuildContext context, {
  required AuthSyncService service,
}) async {
  await UniverseStore.instance.ensureLoaded();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) => _PeopleCadenceDialog(service: service),
  );
}

class _PeopleCadenceDialog extends StatefulWidget {
  final AuthSyncService service;
  const _PeopleCadenceDialog({required this.service});

  @override
  State<_PeopleCadenceDialog> createState() => _PeopleCadenceDialogState();
}

class _PeopleCadenceDialogState extends State<_PeopleCadenceDialog> {
  final _nameCtrl = TextEditingController();
  int _cadenceDays = 14;

  @override
  void initState() {
    super.initState();
    UniverseStore.instance.addListener(_onChanged);
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    UniverseStore.instance.removeListener(_onChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final store = UniverseStore.instance;
    final sorted = [...store.contacts]..sort((a, b) => b.daysOverdue().compareTo(a.daysOverdue()));

    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.people_alt_rounded, color: TempoColors.emerald500, size: 22),
          SizedBox(width: 8),
          Text('Stay-in-Touch People Cadence', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        ],
      ),
      content: SizedBox(
        width: 540,
        height: 410,
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _nameCtrl,
                    decoration: const InputDecoration(isDense: true, hintText: 'Person name (e.g. Mom, Mentor, Alex)'),
                  ),
                ),
                const SizedBox(width: 8),
                DropdownButton<int>(
                  value: _cadenceDays,
                  items: const [
                    DropdownMenuItem(value: 7, child: Text('7d')),
                    DropdownMenuItem(value: 14, child: Text('14d')),
                    DropdownMenuItem(value: 30, child: Text('30d')),
                    DropdownMenuItem(value: 60, child: Text('60d')),
                  ],
                  onChanged: (v) => setState(() => _cadenceDays = v ?? 14),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () {
                    if (_nameCtrl.text.trim().isEmpty) return;
                    unawaited(store.addContact(_nameCtrl.text, cadenceDays: _cadenceDays));
                    _nameCtrl.clear();
                  },
                  child: const Text('Add'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Expanded(
              child: sorted.isEmpty
                  ? const Center(
                      child: Text(
                        'Keep important relationships warm automatically.\nAdd friends, mentors, or family with a check-in cadence.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 12.5, color: TempoColors.slate500),
                      ),
                    )
                  : ListView.separated(
                      itemCount: sorted.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, i) {
                        final c = sorted[i];
                        final overdue = c.daysOverdue();
                        return ListTile(
                          dense: true,
                          title: Text(c.name, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                          subtitle: Text(
                            overdue > 0
                                ? 'Overdue by ${overdue}d (every ${c.cadenceDays}d)'
                                : 'Healthy · last ping ${c.daysSinceContact()}d ago (every ${c.cadenceDays}d)',
                            style: TextStyle(
                              fontSize: 11,
                              color: overdue > 0 ? TempoColors.rose500 : TempoColors.emerald500,
                            ),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              OutlinedButton(
                                onPressed: () => unawaited(store.logContactToday(c.id)),
                                child: const Text('✓ Logged', style: TextStyle(fontSize: 11)),
                              ),
                              IconButton(
                                tooltip: 'Add 10m catch-up task',
                                icon: const Icon(Icons.add_task_rounded, size: 18),
                                onPressed: () async {
                                  await widget.service.addTask('Catch up with ${c.name}', mins: 10, category: 'personal');
                                  if (!context.mounted) return;
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text('Added 10m catch-up task for ${c.name}!')),
                                  );
                                },
                              ),
                            ],
                          ),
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
// 5. Master Tempo Universe Hub Launcher (1-Tap Access to All 14 v6.0.0 Tools)
// ============================================================================

Future<void> showUniverseHubDialog(
  BuildContext context, {
  required AuthSyncService service,
}) async {
  await UniverseStore.instance.ensureLoaded();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.auto_awesome_rounded, color: TempoColors.indigo500, size: 22),
          SizedBox(width: 8),
          Text('Tempo Universe · v7.0 Ultra Suite', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        ],
      ),
      content: SizedBox(
        width: 660,
        height: 480,
        child: ListView(
          children: [
            _sectionHeader('⚡ ADHD & Deep Focus'),
            _tileGrid(ctx, [
              ('Super Focus Mode', 'Single-task tunnel + overtime', Icons.center_focus_strong_rounded,
                  () => showSuperFocusModeDialog(context, service: service)),
              ('Procrastination Wizard', '3-step blocker → 5m timer', Icons.psychology_alt_rounded,
                  () => showProcrastinationWizardDialog(context)),
              ('Task Jar & This-or-That', 'Beat decision paralysis', Icons.casino_rounded,
                  () => showDecisionBreakerDialog(context, service: service)),
              ('Spiciness Breaker 🌶️', '1–5 chili micro-steps', Icons.local_fire_department_rounded,
                  () => showSpicinessBreakerDialog(context, service: service)),
              ('Focus Playlists', 'Chained timers + finish ETA', Icons.queue_music_rounded,
                  () => showFocusPlaylistDialog(context, service: service)),
              ('Retro OLED Flip-Clock', 'Split-flap study clock', Icons.av_timer_rounded,
                  () => showFlipClockDialog(context)),
            ]),
            const SizedBox(height: 12),
            _sectionHeader('📚 Study & PKM Engine'),
            _tileGrid(ctx, [
              ('YPT 10-Min Study Grid', 'Subject stopwatches + grid', Icons.grid_on_rounded,
                  () => showYptStudyGridDialog(context, service: service)),
              ('Retrospective Syllabus', 'Red/Amber/Green matrix', Icons.fact_check_rounded,
                  () => showRetroSyllabusDialog(context)),
              ('FSRS Flashcards', 'Spaced repetition active recall', Icons.style_rounded,
                  () => showFlashcardsDialog(context)),
              ('Interstitial Journal', 'Ctrl+J timestamped notes', Icons.edit_note_rounded,
                  () => showInterstitialJournalDialog(context)),
            ]),
            const SizedBox(height: 12),
            _sectionHeader('🌍 World, Audits & Gamification'),
            _tileGrid(ctx, [
              ('World Clock & Overlap', 'Multi-TZ scrubber + golden hrs', Icons.public_rounded,
                  () => showWorldClockDialog(context)),
              ('Focus Pulse & Audit', 'A+–D grade + fragmentation', Icons.analytics_rounded,
                  () => showFocusPulseAndAuditDialog(context, service: service)),
              ('XP Shop & Trophies', 'Rewards, shields & badges', Icons.emoji_events_rounded,
                  () => showRewardsAndTrophiesDialog(context, service: service)),
              ('People Cadence', 'Stay-in-touch CRM-lite', Icons.people_alt_rounded,
                  () => showPeopleCadenceDialog(context, service: service)),
            ]),
            const SizedBox(height: 12),
            _sectionHeader('🚀 Ultra OS · Budgets, Exams & Portability'),
            _tileGrid(ctx, [
              ('Weekly Time Budgets', 'Category targets & pace bar', Icons.pie_chart_outline_rounded,
                  () => showWeeklyBudgetsDialog(context, service: service)),
              ('D-Day Exam Pacer', 'Readiness % + daily pace', Icons.school_rounded,
                  () => showExamPacerDialog(context, service: service)),
              ('Daily MIT Sprint Board', 'Backlog → Top 3 MITs → Done', Icons.view_kanban_rounded,
                  () => showSprintBoardDialog(context, service: service)),
              ('Smart Batch Importer', 'Paste timetable/cards/tasks', Icons.playlist_add_rounded,
                  () => showBatchImporterDialog(context, service: service)),
              ('Backup & Restore JSON', 'SHA-256 cross-device export', Icons.backup_rounded,
                  () => showBackupRestoreDialog(context)),
              ('Keyboard Shortcuts', 'Power-user cheat sheet (?)', Icons.keyboard_rounded,
                  () => showKeyboardShortcutsDialog(context)),
            ]),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
      ],
    ),
  );
}

Widget _sectionHeader(String title) => Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(title, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: TempoColors.indigo500)),
    );

Widget _tileGrid(BuildContext dialogCtx, List<(String, String, IconData, Future<void> Function())> items) {
  return Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final item in items)
        SizedBox(
          width: 205,
          child: OutlinedButton(
            style: OutlinedButton.styleFrom(
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: () {
              Navigator.pop(dialogCtx);
              unawaited(item.$4());
            },
            child: Row(
              children: [
                Icon(item.$3, size: 18, color: TempoColors.indigo500),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(item.$1,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                      Text(item.$2,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 10, color: TempoColors.slate500)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
    ],
  );
}
