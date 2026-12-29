import 'dart:async';
import 'package:flutter/material.dart';

import '../models/models.dart';
import '../services/auth_sync_service.dart';
import '../services/auto_scheduler.dart';
import 'tempo_theme.dart';

/// Vertical Visual Day Timeline inspired by Structured.
/// Connects every block along a glowing time-node rail, highlights explicit Free Gaps,
/// detects back-to-back fatigue, and offers 1-tap Focus / +15m Snooze / Complete actions.
class StructuredTimelineView extends StatelessWidget {
  final AuthSyncService service;
  final DateTime selectedDate;
  final void Function(TempoEvent event) onInspectEvent;
  final void Function(DateTime start, DateTime end) onCreateInGap;
  final void Function(TempoEvent event) onStartFocusForEvent;
  final VoidCallback onOpenAutoScheduler;

  const StructuredTimelineView({
    super.key,
    required this.service,
    required this.selectedDate,
    required this.onInspectEvent,
    required this.onCreateInGap,
    required this.onStartFocusForEvent,
    required this.onOpenAutoScheduler,
  });

  String _fmtHm(DateTime dt) =>
      '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final dayStart = DateTime(selectedDate.year, selectedDate.month, selectedDate.day);
    final dayEnd = dayStart.add(const Duration(days: 1));
    final now = DateTime.now();
    final isToday = now.year == dayStart.year && now.month == dayStart.month && now.day == dayStart.day;

    final occs = <TempoEvent>[];
    for (final ev in service.events) {
      if (ev.deleted || ev.isAllDay) continue;
      occs.addAll(ev.expandOccurrences(dayStart, dayEnd));
    }
    occs.sort((a, b) => a.startAt.compareTo(b.startAt));

    final freeGaps = AutoScheduler.findFreeWindows(
      day: selectedDate,
      events: service.events,
      workStartHour: 8,
      workEndHour: 22,
      bufferMinutes: 0,
    );
    final totalSchedMins = occs.fold<int>(0, (a, e) => a + e.endAt.difference(e.startAt).inMinutes.clamp(0, 1440));
    final totalFreeMins = freeGaps.fold<int>(0, (a, g) => a + g.minutes);

    // Interleave events + free gaps >= 20m chronologically
    final items = <_TimelineItem>[];
    for (final ev in occs) {
      items.add(_TimelineItem.event(ev.startAt.toLocal(), ev));
    }
    for (final gap in freeGaps) {
      if (gap.minutes >= 20) {
        items.add(_TimelineItem.gap(gap.startLocal, gap));
      }
    }
    items.sort((a, b) => a.sortTime.compareTo(b.sortTime));

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // Header
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 10,
          runSpacing: 8,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Flow Timeline · ${formatYmd(selectedDate)}',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                ),
                Text(
                  '${(totalSchedMins / 60).toStringAsFixed(1)}h scheduled · ${(totalFreeMins / 60).toStringAsFixed(1)}h open · ${occs.length} blocks',
                  style: const TextStyle(fontSize: 11.5, color: TempoColors.slate500),
                ),
              ],
            ),
            FilledButton.tonalIcon(
              icon: const Icon(Icons.auto_fix_high_rounded, size: 16),
              label: const Text('Auto-Plan Day', style: TextStyle(fontSize: 12)),
              onPressed: onOpenAutoScheduler,
            ),
          ],
        ),
        const SizedBox(height: 14),
        if (items.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 38, horizontal: 20),
              child: Column(
                children: [
                  const Icon(Icons.wb_sunny_outlined, size: 32, color: TempoColors.amber500),
                  const SizedBox(height: 8),
                  const Text('Clear skies today!', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  const Text(
                    'Use Auto-Plan Day to slot your P1–P4 tasks into this timeline.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12, color: TempoColors.slate500),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    icon: const Icon(Icons.add, size: 16),
                    label: const Text('Add First Block'),
                    onPressed: () => onCreateInGap(
                      DateTime(selectedDate.year, selectedDate.month, selectedDate.day, 9, 0),
                      DateTime(selectedDate.year, selectedDate.month, selectedDate.day, 10, 0),
                    ),
                  ),
                ],
              ),
            ),
          )
        else
          for (var i = 0; i < items.length; i++) ...[
            if (items[i].event != null)
              _buildEventRow(
                context,
                isDark: isDark,
                event: items[i].event!,
                isNowActive: isToday &&
                    !now.isBefore(items[i].event!.startAt.toLocal()) &&
                    now.isBefore(items[i].event!.endAt.toLocal()),
                backToBackWarning: i > 0 &&
                    items[i - 1].event != null &&
                    items[i].event!.startAt.difference(items[i - 1].event!.endAt).inMinutes <= 0,
              )
            else
              _buildGapRow(context, isDark: isDark, gap: items[i].gap!),
          ],
      ],
    );
  }

  Widget _buildEventRow(
    BuildContext context, {
    required bool isDark,
    required TempoEvent event,
    required bool isNowActive,
    required bool backToBackWarning,
  }) {
    final s = event.startAt.toLocal();
    final e = event.endAt.toLocal();
    final durMins = e.difference(s).inMinutes.clamp(1, 1440);
    final catColor = TempoColorStore.instance.colorForEvent(event);

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Time label
          SizedBox(
            width: 52,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  _fmtHm(s),
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    color: isNowActive ? TempoColors.emerald500 : (isDark ? TempoColors.slate200 : TempoColors.slate800),
                  ),
                ),
                Text(
                  '${durMins}m',
                  style: const TextStyle(fontSize: 10, color: TempoColors.slate500),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          // Glowing vertical rail + node
          SizedBox(
            width: 24,
            child: Column(
              children: [
                Container(
                  width: isNowActive ? 14 : 11,
                  height: isNowActive ? 14 : 11,
                  decoration: BoxDecoration(
                    color: isNowActive ? TempoColors.emerald500 : catColor,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: isNowActive ? Colors.white : Colors.transparent,
                      width: 2,
                    ),
                    boxShadow: isNowActive
                        ? [BoxShadow(color: TempoColors.emerald500.withOpacity(0.55), blurRadius: 8)]
                        : null,
                  ),
                ),
                Expanded(
                  child: Container(
                    width: 2.5,
                    color: catColor.withOpacity(0.32),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          // Card
          Expanded(
            child: Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: isDark ? TempoColors.darkCard : Colors.white,
                borderRadius: BorderRadius.circular(13),
                border: Border.all(
                  color: isNowActive ? TempoColors.emerald500 : catColor.withOpacity(0.38),
                  width: isNowActive ? 1.8 : 1,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: InkWell(
                          onTap: () => onInspectEvent(event),
                          child: Text(
                            event.title,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                              decoration: event.completed ? TextDecoration.lineThrough : null,
                            ),
                          ),
                        ),
                      ),
                      if (isNowActive)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: TempoColors.emerald500.withOpacity(0.18),
                            borderRadius: BorderRadius.circular(99),
                          ),
                          child: const Text('NOW', style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w900, color: TempoColors.emerald500)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        '${_fmtHm(s)}–${_fmtHm(e)} · ${TempoColorStore.instance.labelForCategory(event.category)}',
                        style: const TextStyle(fontSize: 11, color: TempoColors.slate500),
                      ),
                      if (backToBackWarning)
                        const Text(
                          '⚡ Back-to-back',
                          style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: TempoColors.amber500),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      _miniActionBtn(
                        icon: Icons.play_arrow_rounded,
                        label: 'Focus',
                        color: TempoColors.emerald500,
                        onTap: () => onStartFocusForEvent(event),
                      ),
                      _miniActionBtn(
                        icon: event.completed ? Icons.undo_rounded : Icons.check_rounded,
                        label: event.completed ? 'Undo' : 'Done',
                        color: TempoColors.indigo500,
                        onTap: () => unawaited(
                          service.updateEvent(event.copyWith(completed: !event.completed)),
                        ),
                      ),
                      _miniActionBtn(
                        icon: Icons.snooze_rounded,
                        label: '+15m',
                        color: TempoColors.amber500,
                        onTap: () => unawaited(
                          service.updateEvent(event.copyWith(
                            startAt: event.startAt.add(const Duration(minutes: 15)),
                            endAt: event.endAt.add(const Duration(minutes: 15)),
                          )),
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
    );
  }

  Widget _buildGapRow(BuildContext context, {required bool isDark, required FreeWindow gap}) {
    return Row(
      children: [
        const SizedBox(width: 52),
        const SizedBox(width: 8),
        SizedBox(
          width: 24,
          child: Center(
            child: Container(
              width: 2.5,
              height: 36,
              color: TempoColors.slate400.withOpacity(0.28),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => onCreateInGap(gap.startLocal, gap.endLocal),
            child: Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: TempoColors.emerald500.withOpacity(isDark ? 0.08 : 0.06),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: TempoColors.emerald500.withOpacity(0.28),
                ),
              ),
              child: Row(
                children: [
                  const Icon(Icons.add_circle_outline_rounded, size: 14, color: TempoColors.emerald500),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      gap.label,
                      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: TempoColors.emerald500),
                    ),
                  ),
                  const Text('Tap to fill', style: TextStyle(fontSize: 10, color: TempoColors.slate500)),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _miniActionBtn({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) =>
      InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: color.withOpacity(0.11),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13, color: color),
              const SizedBox(width: 3),
              Text(label, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: color)),
            ],
          ),
        ),
      );
}

class _TimelineItem {
  final DateTime sortTime;
  final TempoEvent? event;
  final FreeWindow? gap;

  const _TimelineItem._(this.sortTime, this.event, this.gap);
  factory _TimelineItem.event(DateTime t, TempoEvent e) => _TimelineItem._(t, e, null);
  factory _TimelineItem.gap(DateTime t, FreeWindow g) => _TimelineItem._(t, null, g);
}
