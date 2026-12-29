import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../services/auth_sync_service.dart';
import '../services/ultra_os_store.dart';
import '../services/universe_store.dart';
import 'tempo_theme.dart';

Color _parseHex(String hex) {
  final clean = hex.replaceFirst('#', '').trim();
  if (clean.length == 6) {
    final val = int.tryParse('FF$clean', radix: 16);
    if (val != null) return Color(val);
  }
  return TempoColors.indigo500;
}

// ============================================================================
// 1. Yeolpumta (YPT) 10-Minute Study Grid & Per-Subject Stopwatch
// ============================================================================

Future<void> showYptStudyGridDialog(
  BuildContext context, {
  required AuthSyncService service,
}) async {
  await UniverseStore.instance.ensureLoaded();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) => _YptStudyGridDialog(service: service),
  );
}

class _YptStudyGridDialog extends StatefulWidget {
  final AuthSyncService service;
  const _YptStudyGridDialog({required this.service});

  @override
  State<_YptStudyGridDialog> createState() => _YptStudyGridDialogState();
}

class _YptStudyGridDialogState extends State<_YptStudyGridDialog> {
  Timer? _tick;
  String? _brushSubjectId;
  final _newSubCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    UniverseStore.instance.addListener(_onChanged);
    if (UniverseStore.instance.subjects.isNotEmpty) {
      _brushSubjectId = UniverseStore.instance.subjects.first.id;
    }
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && UniverseStore.instance.activeStopwatchSubjectId != null) {
        setState(() {});
      }
    });
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _tick?.cancel();
    _newSubCtrl.dispose();
    UniverseStore.instance.removeListener(_onChanged);
    super.dispose();
  }

  String _fmtSecs(int secs) {
    final h = (secs ~/ 3600).toString().padLeft(2, '0');
    final m = ((secs % 3600) ~/ 60).toString().padLeft(2, '0');
    final s = (secs % 60).toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final store = UniverseStore.instance;
    final todayYmd = formatYmd(DateTime.now());
    final colorMap = {for (final s in store.subjects) s.id: _parseHex(s.colorHex)};
    final totalSecs = store.subjects.fold<int>(0, (a, s) => a + store.currentSubjectElapsedSecs(s));

    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.grid_on_rounded, color: TempoColors.indigo500, size: 22),
          const SizedBox(width: 8),
          const Expanded(
            child: Text('YPT 10-Min Study Grid & Stopwatches',
                style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800)),
          ),
          Text(
            _fmtSecs(totalSecs),
            style: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w900,
              color: TempoColors.emerald500,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 680,
        height: 490,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Per-subject stopwatches
            SizedBox(
              height: 128,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: store.subjects.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (_, i) {
                  final sub = store.subjects[i];
                  final col = _parseHex(sub.colorHex);
                  final running = store.activeStopwatchSubjectId == sub.id;
                  final isBrush = _brushSubjectId == sub.id;
                  final elapsed = store.currentSubjectElapsedSecs(sub);
                  return InkWell(
                    onTap: () => setState(() => _brushSubjectId = sub.id),
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      width: 190,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: col.withOpacity(running ? 0.22 : 0.10),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: isBrush ? col : col.withOpacity(0.35),
                          width: isBrush ? 2 : 1,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(color: col, shape: BoxShape.circle),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(sub.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            _fmtSecs(elapsed),
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w900,
                              color: col,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                          const Spacer(),
                          Row(
                            children: [
                              Expanded(
                                child: FilledButton(
                                  onPressed: () => unawaited(store.toggleSubjectStopwatch(sub.id)),
                                  style: FilledButton.styleFrom(
                                    backgroundColor: running ? TempoColors.rose500 : col,
                                    padding: const EdgeInsets.symmetric(vertical: 2),
                                    minimumSize: const Size(0, 26),
                                  ),
                                  child: Text(running ? 'Pause' : 'Start', style: const TextStyle(fontSize: 11)),
                                ),
                              ),
                              const SizedBox(width: 4),
                              IconButton(
                                tooltip: 'Log subject minutes to FocusLog',
                                icon: const Icon(Icons.publish_rounded, size: 17),
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                                onPressed: () async {
                                  final mins = math.max(10, (elapsed / 60).round());
                                  await widget.service.logFocus(sub.name, mins, category: 'study', mode: 'ypt');
                                  if (!context.mounted) return;
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text('Logged ${mins}m of ${sub.name} to FocusLog!')),
                                  );
                                },
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 8),
            // Add subject quick bar
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _newSubCtrl,
                    decoration: const InputDecoration(
                      isDense: true,
                      hintText: 'Add subject (e.g. Organic Chemistry, System Design)...',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed: () {
                    final name = _newSubCtrl.text.trim();
                    if (name.isEmpty) return;
                    const palette = ['#6366F1', '#10B981', '#F59E0B', '#EC4899', '#06B6D4', '#8B5CF6'];
                    final hex = palette[store.subjects.length % palette.length];
                    unawaited(store.addSubject(name, hex));
                    _newSubCtrl.clear();
                  },
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('Add'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            const Text('Tap any 10-minute slot below to paint with your selected subject (YPT Timelog):',
                style: TextStyle(fontSize: 11.5, color: TempoColors.slate500)),
            const SizedBox(height: 6),
            // 18-hour active study grid (06:00 -> 23:50, 6 ten-minute blocks per hour)
            Expanded(
              child: ListView.builder(
                itemCount: 18,
                itemBuilder: (_, idx) {
                  final hour = 6 + idx;
                  final hourStr = hour.toString().padLeft(2, '0');
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 42,
                          child: Text('$hourStr:00',
                              style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: TempoColors.slate500)),
                        ),
                        for (var block = 0; block < 6; block++)
                          Expanded(
                            child: Builder(
                              builder: (_) {
                                final minStr = (block * 10).toString().padLeft(2, '0');
                                final key = '$todayYmd|$hourStr:$minStr';
                                final ownerId = store.studyGridCells[key];
                                final cellColor = ownerId != null ? colorMap[ownerId] : null;
                                return Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 1.5),
                                  child: InkWell(
                                    onTap: _brushSubjectId == null
                                        ? null
                                        : () => unawaited(store.toggleGridCell(key, _brushSubjectId!)),
                                    child: Container(
                                      height: 20,
                                      decoration: BoxDecoration(
                                        color: cellColor ?? TempoColors.slate500.withOpacity(0.12),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                    ),
                                  ),
                                );
                              },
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
// 2. Retrospective Revision Timetable (Ali Abdaal Red/Amber/Green Matrix)
// ============================================================================

Future<void> showRetroSyllabusDialog(BuildContext context) async {
  await UniverseStore.instance.ensureLoaded();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) => const _RetroSyllabusDialog(),
  );
}

class _RetroSyllabusDialog extends StatefulWidget {
  const _RetroSyllabusDialog();

  @override
  State<_RetroSyllabusDialog> createState() => _RetroSyllabusDialogState();
}

class _RetroSyllabusDialogState extends State<_RetroSyllabusDialog> {
  final _courseCtrl = TextEditingController();
  final _topicCtrl = TextEditingController();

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
    _courseCtrl.dispose();
    _topicCtrl.dispose();
    UniverseStore.instance.removeListener(_onChanged);
    super.dispose();
  }

  Color _confColor(String c) => switch (c) {
        'red' => TempoColors.rose500,
        'amber' => TempoColors.amber500,
        'green' => TempoColors.emerald500,
        _ => TempoColors.slate400,
      };

  @override
  Widget build(BuildContext context) {
    final store = UniverseStore.instance;
    final ranked = [...store.syllabusTopics]
      ..sort((a, b) => b.urgencyScore().compareTo(a.urgencyScore()));
    final top3 = ranked.take(3).toList();

    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.fact_check_rounded, color: TempoColors.emerald500, size: 22),
          SizedBox(width: 8),
          Text('Retrospective Revision Matrix', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        ],
      ),
      content: SizedBox(
        width: 640,
        height: 470,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (top3.isNotEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: TempoColors.rose500.withOpacity(0.10),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: TempoColors.rose500.withOpacity(0.35)),
                ),
                child: Text(
                  '🔥 Study Next (Reddest & Oldest): ${top3.map((t) => '${t.course}: ${t.title}').join('  ·  ')}',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ),
            const SizedBox(height: 10),
            Row(
              children: [
                SizedBox(
                  width: 140,
                  child: TextField(
                    controller: _courseCtrl,
                    decoration: const InputDecoration(isDense: true, hintText: 'Course (e.g. OS)'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _topicCtrl,
                    decoration: const InputDecoration(isDense: true, hintText: 'Syllabus topic (e.g. Virtual Memory)'),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () {
                    final title = _topicCtrl.text.trim();
                    if (title.isEmpty) return;
                    final course = _courseCtrl.text.trim().isEmpty ? 'General' : _courseCtrl.text.trim();
                    unawaited(store.addSyllabusTopic(course, title));
                    _topicCtrl.clear();
                  },
                  child: const Text('Add'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Expanded(
              child: ranked.isEmpty
                  ? const Center(
                      child: Text(
                        'Add syllabus topics above. After each active-recall session, tap 🔴 Red, 🟡 Amber, or 🟢 Green — Tempo ranks what to revise next!',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 12.5, color: TempoColors.slate500),
                      ),
                    )
                  : ListView.separated(
                      itemCount: ranked.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, i) {
                        final t = ranked[i];
                        return ListTile(
                          dense: true,
                          title: Text('${t.course} · ${t.title}',
                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                          subtitle: Wrap(
                            spacing: 4,
                            children: [
                              if (t.logs.isEmpty)
                                const Text('Never revised yet', style: TextStyle(fontSize: 11, color: TempoColors.slate500))
                              else
                                for (final l in t.logs.reversed.take(5))
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                    decoration: BoxDecoration(
                                      color: _confColor(l.confidence).withOpacity(0.18),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      l.dateYmd.substring(5),
                                      style: TextStyle(
                                          fontSize: 10, fontWeight: FontWeight.w700, color: _confColor(l.confidence)),
                                    ),
                                  ),
                            ],
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (final btn in const [('red', '🔴'), ('amber', '🟡'), ('green', '🟢')])
                                IconButton(
                                  tooltip: 'Log ${btn.$1} confidence',
                                  onPressed: () => unawaited(store.logSyllabusReview(t.id, btn.$1)),
                                  icon: Text(btn.$2, style: const TextStyle(fontSize: 15)),
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                                ),
                              IconButton(
                                icon: const Icon(Icons.delete_outline, size: 16),
                                onPressed: () => unawaited(store.deleteSyllabusTopic(t.id)),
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
// 3. FSRS-Inspired Spaced-Repetition Flashcards
// ============================================================================

Future<void> showFlashcardsDialog(BuildContext context) async {
  await UniverseStore.instance.ensureLoaded();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) => const _FlashcardsDialog(),
  );
}

class _FlashcardsDialog extends StatefulWidget {
  const _FlashcardsDialog();

  @override
  State<_FlashcardsDialog> createState() => _FlashcardsDialogState();
}

class _FlashcardsDialogState extends State<_FlashcardsDialog> {
  bool _showBack = false;
  bool _adding = false;
  String? _deckFilter;
  final _deckCtrl = TextEditingController(text: 'Core CS');
  final _frontCtrl = TextEditingController();
  final _backCtrl = TextEditingController();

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
    _deckCtrl.dispose();
    _frontCtrl.dispose();
    _backCtrl.dispose();
    UniverseStore.instance.removeListener(_onChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final store = UniverseStore.instance;
    final decks = store.flashcards.map((c) => c.deck).toSet().toList()..sort();
    final filteredCards = _deckFilter == null
        ? store.flashcards
        : store.flashcards.where((c) => c.deck == _deckFilter).toList();
    final due = filteredCards.where((c) => c.isDue()).toList();
    final current = due.isNotEmpty ? due.first : null;

    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.style_rounded, color: TempoColors.indigo500, size: 22),
          const SizedBox(width: 8),
          Expanded(
            child: Text('FSRS Flashcards (${due.length} due / ${store.flashcards.length} total)',
                style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800)),
          ),
          OutlinedButton.icon(
            onPressed: () => setState(() => _adding = !_adding),
            icon: Icon(_adding ? Icons.style : Icons.add, size: 15),
            label: Text(_adding ? 'Study' : 'New Card', style: const TextStyle(fontSize: 11.5)),
          ),
        ],
      ),
      content: SizedBox(
        width: 540,
        child: _adding
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(controller: _deckCtrl, decoration: const InputDecoration(labelText: 'Deck')),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _frontCtrl,
                    maxLines: 2,
                    decoration: const InputDecoration(labelText: 'Front (Question / Prompt)'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _backCtrl,
                    maxLines: 3,
                    decoration: const InputDecoration(labelText: 'Back (Answer / Explanation)'),
                  ),
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton(
                      onPressed: () {
                        if (_frontCtrl.text.trim().isEmpty || _backCtrl.text.trim().isEmpty) return;
                        unawaited(store.addFlashcard(_deckCtrl.text, _frontCtrl.text, _backCtrl.text));
                        _frontCtrl.clear();
                        _backCtrl.clear();
                        setState(() {
                          _adding = false;
                          _showBack = false;
                        });
                      },
                      child: const Text('Save Card'),
                    ),
                  ),
                ],
              )
            : current == null
                ? const Padding(
                    padding: EdgeInsets.symmetric(vertical: 28),
                    child: Text(
                      'All caught up! Zero flashcards due right now.\nTap "New Card" to add active-recall cards.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13),
                    ),
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '${current.deck} · Stability ${current.stabilityDays.toStringAsFixed(1)}d · Reps ${current.reps}',
                        style: const TextStyle(fontSize: 11.5, color: TempoColors.slate500, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 10),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          color: TempoColors.indigo500.withOpacity(0.08),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: TempoColors.indigo500.withOpacity(0.3)),
                        ),
                        child: Column(
                          children: [
                            if (decks.length > 1) ...[
                              Wrap(
                                spacing: 4,
                                children: [
                                  FilterChip(
                                    visualDensity: VisualDensity.compact,
                                    label: const Text('All', style: TextStyle(fontSize: 10)),
                                    selected: _deckFilter == null,
                                    onSelected: (_) => setState(() => _deckFilter = null),
                                  ),
                                  for (final d in decks.take(5))
                                    FilterChip(
                                      visualDensity: VisualDensity.compact,
                                      label: Text(d, style: const TextStyle(fontSize: 10)),
                                      selected: _deckFilter == d,
                                      onSelected: (_) => setState(() => _deckFilter = _deckFilter == d ? null : d),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 8),
                            ],
                            Text(
                              ClozeHelper.hasCloze(current.front)
                                  ? (_showBack ? ClozeHelper.revealedText(current.front) : ClozeHelper.maskedFront(current.front))
                                  : current.front,
                              textAlign: TextAlign.center,
                              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                            ),
                            if (_showBack) ...[
                              const Divider(height: 24),
                              Text(current.back,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(fontSize: 14.5, height: 1.4)),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      if (!_showBack)
                        FilledButton(
                          onPressed: () => setState(() => _showBack = true),
                          child: const Text('Show Answer'),
                        )
                      else
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          alignment: WrapAlignment.center,
                          children: [
                            for (final g in const [
                              (1, 'Again', TempoColors.rose500),
                              (2, 'Hard', TempoColors.amber500),
                              (3, 'Good', TempoColors.emerald500),
                              (4, 'Easy', TempoColors.indigo500),
                            ])
                              FilledButton(
                                style: FilledButton.styleFrom(backgroundColor: g.$3),
                                onPressed: () {
                                  unawaited(store.reviewFlashcard(current.id, g.$1));
                                  setState(() => _showBack = false);
                                },
                                child: Text('${g.$2} (${current.previewIntervalLabel(g.$1)})',
                                    style: const TextStyle(fontSize: 12)),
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
// 4. Interstitial Journaling Stream (Logseq / Obsidian Ctrl+J)
// ============================================================================

Future<void> showInterstitialJournalDialog(BuildContext context) async {
  await UniverseStore.instance.ensureLoaded();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) => const _InterstitialJournalDialog(),
  );
}

class _InterstitialJournalDialog extends StatefulWidget {
  const _InterstitialJournalDialog();

  @override
  State<_InterstitialJournalDialog> createState() => _InterstitialJournalDialogState();
}

class _InterstitialJournalDialogState extends State<_InterstitialJournalDialog> {
  final _ctrl = TextEditingController();
  String _kind = 'transition';
  String? _tagFilter;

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
    _ctrl.dispose();
    UniverseStore.instance.removeListener(_onChanged);
    super.dispose();
  }

  void _submit() {
    final txt = _ctrl.text.trim();
    if (txt.isEmpty) return;
    unawaited(UniverseStore.instance.addJournalEntry(txt, kind: _kind));
    _ctrl.clear();
  }

  @override
  Widget build(BuildContext context) {
    final store = UniverseStore.instance;
    final allTags = store.journalEntries.expand((e) => e.tags).toSet().toList()..sort();
    final visible = _tagFilter == null
        ? store.journalEntries
        : store.journalEntries.where((e) => e.tags.contains(_tagFilter)).toList();

    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.edit_note_rounded, color: TempoColors.indigo500, size: 22),
          const SizedBox(width: 8),
          const Expanded(
            child: Text('Interstitial Journal (Ctrl+J)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          ),
          IconButton(
            tooltip: 'Copy today as Markdown',
            icon: const Icon(Icons.copy_rounded, size: 18),
            onPressed: () {
              final md = visible.map((e) => '- **${e.dateYmd} ${e.timeHm}** [${e.kind}] ${e.text}').join('\n');
              unawaited(Clipboard.setData(ClipboardData(text: md)));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Copied journal stream as Markdown!')),
              );
            },
          ),
        ],
      ),
      content: SizedBox(
        width: 580,
        height: 450,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 6,
              children: [
                for (final k in const [
                  ('transition', '🔄 Transition'),
                  ('insight', '💡 Insight'),
                  ('mistake', '⚠️ Mistake'),
                  ('win', '🏆 Win'),
                ])
                  ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(k.$2, style: const TextStyle(fontSize: 11)),
                    selected: _kind == k.$1,
                    onSelected: (_) => setState(() => _kind = k.$1),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _ctrl,
                    decoration: const InputDecoration(
                      isDense: true,
                      hintText: 'Finished sprint — next up: #algorithms review...',
                    ),
                    onSubmitted: (_) => _submit(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(onPressed: _submit, child: const Text('Log')),
              ],
            ),
            if (allTags.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                children: [
                  FilterChip(
                    visualDensity: VisualDensity.compact,
                    label: const Text('All', style: TextStyle(fontSize: 10.5)),
                    selected: _tagFilter == null,
                    onSelected: (_) => setState(() => _tagFilter = null),
                  ),
                  for (final tag in allTags.take(8))
                    FilterChip(
                      visualDensity: VisualDensity.compact,
                      label: Text('#$tag', style: const TextStyle(fontSize: 10.5)),
                      selected: _tagFilter == tag,
                      onSelected: (_) => setState(() => _tagFilter = _tagFilter == tag ? null : tag),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 8),
            Expanded(
              child: visible.isEmpty
                  ? const Center(
                      child: Text(
                        'Capture 1-line timestamped brain-dumps between tasks to clear attention residue.\nUse #tags like #math or #ideas to filter later!',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 12.5, color: TempoColors.slate500),
                      ),
                    )
                  : ListView.separated(
                      itemCount: visible.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, i) {
                        final e = visible[i];
                        return ListTile(
                          dense: true,
                          leading: Text('${e.timeHm}\n${e.dateYmd.substring(5)}',
                              textAlign: TextAlign.center,
                              style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: TempoColors.indigo500)),
                          title: Text(e.text, style: const TextStyle(fontSize: 12.5)),
                          subtitle: Text(e.kind.toUpperCase(),
                              style: const TextStyle(fontSize: 9.5, fontWeight: FontWeight.w700, color: TempoColors.slate500)),
                          trailing: IconButton(
                            icon: const Icon(Icons.close, size: 15),
                            onPressed: () => unawaited(store.deleteJournalEntry(e.id)),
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
