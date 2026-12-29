import 'dart:async';
import 'package:flutter/material.dart';

import '../models/models.dart';
import '../services/auth_sync_service.dart';
import 'tempo_theme.dart';

/// Responsive Eisenhower Matrix (4-quadrant Urgent/Important view)
/// inspired by TickTick's dynamic-rule matrix.
/// Dragging a task into another quadrant updates its priority live.
class EisenhowerMatrixView extends StatelessWidget {
  final AuthSyncService service;
  final void Function(TempoTask task) onStartFocus;
  final void Function(TempoTask task) onEditTask;

  const EisenhowerMatrixView({
    super.key,
    required this.service,
    required this.onStartFocus,
    required this.onEditTask,
  });

  static const _quadrants = [
    (
      prio: 'P1',
      title: 'Q1 · Do Now',
      subtitle: 'Urgent & Important',
      color: TempoColors.rose500,
      icon: Icons.priority_high_rounded,
    ),
    (
      prio: 'P2',
      title: 'Q2 · Schedule',
      subtitle: 'Important · Deep Work',
      color: TempoColors.indigo500,
      icon: Icons.event_available_rounded,
    ),
    (
      prio: 'P3',
      title: 'Q3 · Quick / Delegate',
      subtitle: 'Urgent · Lower Impact',
      color: TempoColors.amber500,
      icon: Icons.bolt_rounded,
    ),
    (
      prio: 'P4',
      title: 'Q4 · Later / Backlog',
      subtitle: 'Not Urgent · Optional',
      color: TempoColors.slate500,
      icon: Icons.inbox_rounded,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final openTasks = service.tasks.where((t) => !t.deleted && !t.done).toList();

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 700;
        final cards = [
          for (final q in _quadrants)
            _buildQuadrantCard(
              context,
              isDark: isDark,
              prio: q.prio,
              title: q.title,
              subtitle: q.subtitle,
              accent: q.color,
              icon: q.icon,
              tasks: openTasks.where((t) => t.priority == q.prio).toList(),
            ),
        ];

        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Row(
              children: [
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Eisenhower Matrix', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                      Text(
                        'Drag tasks between quadrants to reprioritize live (P1–P4).',
                        style: TextStyle(fontSize: 11.5, color: TempoColors.slate500),
                      ),
                    ],
                  ),
                ),
                Chip(
                  avatar: const Icon(Icons.check_box_outlined, size: 15),
                  label: Text('${openTasks.length} open', style: const TextStyle(fontSize: 11.5)),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (wide) ...[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: cards[0]),
                  const SizedBox(width: 12),
                  Expanded(child: cards[1]),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: cards[2]),
                  const SizedBox(width: 12),
                  Expanded(child: cards[3]),
                ],
              ),
            ] else
              for (final c in cards)
                Padding(padding: const EdgeInsets.only(bottom: 12), child: c),
          ],
        );
      },
    );
  }

  Widget _buildQuadrantCard(
    BuildContext context, {
    required bool isDark,
    required String prio,
    required String title,
    required String subtitle,
    required Color accent,
    required IconData icon,
    required List<TempoTask> tasks,
  }) {
    final totalMins = tasks.fold<int>(0, (acc, t) => acc + t.durationMins);
    final surface = isDark ? TempoColors.darkCard : Colors.white;
    final border = isDark ? TempoColors.slate800 : TempoColors.slate200;

    return DragTarget<TempoTask>(
      onWillAcceptWithDetails: (details) => details.data.priority != prio,
      onAcceptWithDetails: (details) {
        final t = details.data;
        unawaited(service.updateTask(t.copyWith(priority: prio)));
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 2),
            content: Text('Moved "${t.title}" → $title ($prio)'),
          ),
        );
      },
      builder: (context, candidates, rejected) {
        final hovering = candidates.isNotEmpty;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          constraints: const BoxConstraints(minHeight: 190),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: hovering ? accent.withOpacity(isDark ? 0.16 : 0.08) : surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: hovering ? accent : border,
              width: hovering ? 2 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(5),
                    decoration: BoxDecoration(
                      color: accent.withOpacity(0.15),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(icon, size: 15, color: accent),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: accent)),
                        Text(subtitle, style: const TextStyle(fontSize: 10.5, color: TempoColors.slate500)),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: isDark ? TempoColors.slate800 : TempoColors.slate100,
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: Text(
                      '${tasks.length} · ${totalMins}m',
                      style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (tasks.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 22),
                  child: Center(
                    child: Text(
                      hovering ? 'Drop here to set $prio' : 'No $prio tasks — drag one here',
                      style: TextStyle(fontSize: 11.5, color: hovering ? accent : TempoColors.slate400),
                    ),
                  ),
                )
              else
                for (final t in tasks)
                  Draggable<TempoTask>(
                    data: t,
                    feedback: Material(
                      elevation: 8,
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        width: 240,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        decoration: BoxDecoration(
                          color: isDark ? TempoColors.darkCard : Colors.white,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: accent, width: 1.5),
                        ),
                        child: Text(
                          t.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                    childWhenDragging: Opacity(opacity: 0.35, child: _taskRow(t, isDark, accent)),
                    child: _taskRow(t, isDark, accent),
                  ),
            ],
          ),
        );
      },
    );
  }

  Widget _taskRow(TempoTask t, bool isDark, Color accent) {
    final loggedMins = service.loggedFocusMinsForTitle(t.title);
    return InkWell(
      onTap: () => onEditTask(t),
      borderRadius: BorderRadius.circular(9),
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: isDark ? TempoColors.slate900.withOpacity(0.55) : TempoColors.slate50,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: isDark ? TempoColors.slate800 : TempoColors.slate200),
        ),
        child: Row(
          children: [
            Checkbox(
              value: t.done,
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              onChanged: (_) => unawaited(service.toggleTask(t)),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    t.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                  Text(
                    '${TempoColorStore.instance.labelForCategory(t.category)} · ${t.durationMins}m${loggedMins > 0 ? ' · ⚡${loggedMins}m' : ''}',
                    style: const TextStyle(fontSize: 10, color: TempoColors.slate500),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Start Focus',
              icon: Icon(Icons.play_arrow_rounded, size: 18, color: accent),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
              onPressed: () => onStartFocus(t),
            ),
          ],
        ),
      ),
    );
  }
}
