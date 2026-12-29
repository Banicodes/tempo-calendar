import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/models.dart';
import '../services/auth_sync_service.dart';
import '../services/notification_service.dart';
import 'tempo_theme.dart';

/// Desktop slide-in right-hand Inspector panel (Notion Calendar / Morgen style).
/// Protects unsaved edits from being clobbered by background sync updates via [_dirty],
/// supports multi-day end dates, synced [TempoEvent.colorHex], and one-tap block splitting.
class TempoEventInspectorPanel extends StatefulWidget {
  final TempoEvent event;
  final AuthSyncService service;
  final bool isDark;
  final VoidCallback onClose;
  final VoidCallback onDelete;
  final ValueChanged<TempoEvent> onStartFocus;
  final Future<void> Function(TempoEvent event, int breakMins)? onSplitEvent;
  final Future<void> Function(TempoEvent event)? onDuplicateEvent;
  final Future<Color?> Function(Color initial, String title) onPickCustomColor;
  final VoidCallback onOpenColorManager;

  const TempoEventInspectorPanel({
    super.key,
    required this.event,
    required this.service,
    required this.isDark,
    required this.onClose,
    required this.onDelete,
    required this.onStartFocus,
    this.onSplitEvent,
    this.onDuplicateEvent,
    required this.onPickCustomColor,
    required this.onOpenColorManager,
  });

  @override
  State<TempoEventInspectorPanel> createState() => _TempoEventInspectorPanelState();
}

class _TempoEventInspectorPanelState extends State<TempoEventInspectorPanel> {
  static const _baseRecurrences = ['none', 'daily', 'weekdays', 'weekly', 'monthly'];
  late final TextEditingController _title;
  late final TextEditingController _location;
  late final TextEditingController _notes;
  late DateTime _start;
  late DateTime _end;
  late String _category;
  late String _recurrence;
  int? _reminderMins;
  String _reminderMode = 'notification';
  bool _isAllDay = false;
  bool _completed = false;
  Color? _customColor;
  String? _titleError;
  bool _dirty = false;
  bool _hasRemoteUpdate = false;

  @override
  void initState() {
    super.initState();
    _title = TextEditingController();
    _location = TextEditingController();
    _notes = TextEditingController();
    _syncFromEvent(widget.event);
  }

  @override
  void didUpdateWidget(covariant TempoEventInspectorPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.event.id != widget.event.id) {
      _syncFromEvent(widget.event);
    } else if (oldWidget.event.updatedAt != widget.event.updatedAt) {
      if (!_dirty) {
        _syncFromEvent(widget.event);
      } else {
        _hasRemoteUpdate = true;
      }
    }
  }

  void _syncFromEvent(TempoEvent e) {
    _title.text = e.title;
    _location.text = e.location;
    _notes.text = e.notes;
    _start = e.startAt.toLocal();
    _end = e.endAt.toLocal();
    _category = e.category.trim().isEmpty ? 'focus' : e.category.trim().toLowerCase();
    _recurrence = e.recurrence.trim().isEmpty ? 'none' : e.recurrence.trim().toLowerCase();
    _reminderMins = e.reminderMins;
    _reminderMode = e.reminderMode == 'alarm' ? 'alarm' : 'notification';
    _isAllDay = e.isAllDay;
    _completed = e.completed;
    _customColor = (e.colorHex != null ? TempoColorStore.parseHexColor(e.colorHex!) : null) ??
        TempoColorStore.instance.eventColorOverride(e.id);
    _titleError = null;
    _dirty = false;
    _hasRemoteUpdate = false;
  }

  @override
  void dispose() {
    _title.dispose();
    _location.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _pickStart() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _start,
      firstDate: DateTime(2020),
      lastDate: DateTime(2035, 12, 31),
    );
    if (d == null || !mounted) return;
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_start));
    if (t == null || !mounted) return;
    final nextStart = DateTime(d.year, d.month, d.day, t.hour, t.minute);
    final dur = _end.difference(_start);
    final safeDur = dur.inMinutes < 15 ? const Duration(hours: 1) : dur;
    setState(() {
      _start = nextStart;
      _end = nextStart.add(safeDur);
      _dirty = true;
    });
  }

  Future<void> _pickEnd() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _end.isBefore(_start) ? _start : _end,
      firstDate: DateTime(_start.year, _start.month, _start.day),
      lastDate: DateTime(2035, 12, 31),
    );
    if (d == null || !mounted) return;
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_end));
    if (t == null || !mounted) return;
    final candidate = DateTime(d.year, d.month, d.day, t.hour, t.minute);
    setState(() {
      _end = candidate.isAfter(_start) ? candidate : _start.add(const Duration(minutes: 30));
      _dirty = true;
    });
  }

  Future<void> _save() async {
    final t = _title.text.trim();
    if (!AuthSyncService.hasVisibleText(t)) {
      setState(() => _titleError = 'Please enter a title');
      return;
    }
    final safeEnd = _end.isAfter(_start) ? _end : _start.add(const Duration(minutes: 30));
    final hex = _customColor != null ? TempoColorStore.toHex(_customColor!) : null;
    await widget.service.updateEvent(widget.event.copyWith(
      title: t,
      startAt: _start.toUtc(),
      endAt: safeEnd.toUtc(),
      category: _category,
      colorHex: hex,
      clearColorHex: hex == null,
      reminderMins: _reminderMins,
      clearReminder: _reminderMins == null,
      reminderMode: _reminderMode,
      isAllDay: _isAllDay,
      completed: _completed,
      location: _location.text.trim(),
      notes: _notes.text.trim(),
      recurrence: _recurrence,
    ));
    await TempoColorStore.instance.setEventColor(widget.event.id, _customColor);
    if (mounted) {
      setState(() {
        _dirty = false;
        _hasRemoteUpdate = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Event updated')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = widget.isDark;
    final surface = isDark ? TempoColors.darkSidebar : Colors.white;
    final border = isDark ? TempoColors.slate800 : TempoColors.slate200;
    final muted = isDark ? TempoColors.slate400 : TempoColors.slate500;
    final store = TempoColorStore.instance;
    final catIds = <String>[
      for (final c in store.categories) c.id,
      if (!store.categories.any((c) => c.id == _category)) _category,
    ];
    final recurrences = [..._baseRecurrences, if (!_baseRecurrences.contains(_recurrence)) _recurrence];
    final accent = _customColor ?? store.colorForCategory(_category);
    final durMins = _end.difference(_start).inMinutes;
    final isMultiDay = !CalendarGridHelper.isSameDay(_start, _end);

    return Container(
      width: 308,
      decoration: BoxDecoration(
        color: surface,
        border: Border(left: BorderSide(color: border)),
      ),
      child: Column(
        children: [
          Container(
            height: 46,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: border))),
            child: Row(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text('Event Inspector', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                ),
                IconButton(
                  tooltip: _completed ? 'Mark incomplete' : 'Mark complete',
                  style: IconButton.styleFrom(
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    minimumSize: const Size(28, 28),
                    padding: EdgeInsets.zero,
                  ),
                  icon: Icon(
                    _completed ? Icons.check_circle : Icons.check_circle_outline,
                    size: 18,
                    color: _completed ? TempoColors.emerald500 : muted,
                  ),
                  onPressed: () {
                    setState(() {
                      _completed = !_completed;
                      _dirty = true;
                    });
                  },
                ),
                if (widget.onDuplicateEvent != null)
                  IconButton(
                    tooltip: 'Duplicate event',
                    style: IconButton.styleFrom(
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      minimumSize: const Size(28, 28),
                      padding: EdgeInsets.zero,
                    ),
                    icon: Icon(Icons.copy_outlined, size: 17, color: muted),
                    onPressed: () => widget.onDuplicateEvent!(widget.event),
                  ),
                IconButton(
                  tooltip: 'Start Focus on this event',
                  style: IconButton.styleFrom(
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    minimumSize: const Size(28, 28),
                    padding: EdgeInsets.zero,
                  ),
                  icon: const Icon(Icons.play_circle_outline, size: 19, color: TempoColors.indigo500),
                  onPressed: () => widget.onStartFocus(widget.event),
                ),
                IconButton(
                  tooltip: 'Close inspector',
                  style: IconButton.styleFrom(
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    minimumSize: const Size(28, 28),
                    padding: EdgeInsets.zero,
                  ),
                  icon: Icon(Icons.close, size: 18, color: muted),
                  onPressed: widget.onClose,
                ),
              ],
            ),
          ),
          if (_hasRemoteUpdate)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              color: TempoColors.amber500.withOpacity(0.15),
              child: Row(
                children: [
                  const Expanded(
                    child: Text('Updated remotely', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 24),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () => setState(() => _syncFromEvent(widget.event)),
                    child: const Text('Reload', style: TextStyle(fontSize: 11)),
                  ),
                ],
              ),
            ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(14),
              children: [
                TextField(
                  controller: _title,
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                  decoration: InputDecoration(
                    labelText: 'Title',
                    errorText: _titleError,
                    isDense: true,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onChanged: (_) => setState(() {
                    _dirty = true;
                    _titleError = null;
                  }),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: isDark ? TempoColors.darkCard : TempoColors.slate50,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      InkWell(
                        onTap: _pickStart,
                        borderRadius: BorderRadius.circular(6),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            children: [
                              Icon(Icons.schedule, size: 15, color: muted),
                              const SizedBox(width: 8),
                              Text('Start', style: TextStyle(fontSize: 12, color: muted)),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  DateFormat('EEE, MMM d · h:mm a').format(_start),
                                  textAlign: TextAlign.right,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const Divider(height: 12),
                      InkWell(
                        onTap: _pickEnd,
                        borderRadius: BorderRadius.circular(6),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            children: [
                              Icon(Icons.flag_outlined, size: 15, color: muted),
                              const SizedBox(width: 8),
                              Text('End', style: TextStyle(fontSize: 12, color: muted)),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  isMultiDay
                                      ? DateFormat('EEE, MMM d · h:mm a').format(_end)
                                      : DateFormat('h:mm a').format(_end),
                                  textAlign: TextAlign.right,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final mins in const [15, 30, 45, 60, 90, 120])
                            ChoiceChip(
                              label: Text(
                                mins == 60 ? '1h' : (mins == 90 ? '1.5h' : (mins == 120 ? '2h' : '${mins}m')),
                                style: const TextStyle(fontSize: 11),
                              ),
                              selected: durMins == mins,
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) => setState(() {
                                _end = _start.add(Duration(minutes: mins));
                                _dirty = true;
                              }),
                            ),
                          ActionChip(
                            avatar: const Icon(Icons.edit_outlined, size: 12),
                            label: Text(
                              const [15, 30, 45, 60, 90, 120].contains(durMins) ? 'Custom' : '${durMins}m',
                              style: const TextStyle(fontSize: 11),
                            ),
                            visualDensity: VisualDensity.compact,
                            onPressed: () async {
                              final custom = await showCustomNumberDialog(
                                context,
                                title: 'Custom Event Duration',
                                fieldLabel: 'Minutes',
                                initialValue: durMins.clamp(1, 1440),
                                minValue: 1,
                                maxValue: 1440,
                                hintText: 'e.g. 20, 50, 80',
                              );
                              if (custom != null && mounted) {
                                setState(() {
                                  _end = _start.add(Duration(minutes: custom));
                                  _dirty = true;
                                });
                              }
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'All-day event',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11.5, color: muted),
                            ),
                          ),
                          Switch(
                            value: _isAllDay,
                            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            onChanged: (v) => setState(() {
                              _isAllDay = v;
                              _dirty = true;
                            }),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: isDark ? TempoColors.darkCard : TempoColors.slate50,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            _reminderMode == 'alarm' ? Icons.alarm : Icons.notifications_outlined,
                            size: 15,
                            color: _reminderMode == 'alarm' ? TempoColors.rose500 : TempoColors.indigo500,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Reminder & Alert Mode',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: muted),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<int?>(
                        value: _reminderMins,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: 'Remind me',
                          isDense: true,
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                        ),
                        items: [
                          for (final mins in NotificationService.reminderPresets)
                            DropdownMenuItem<int?>(
                              value: mins,
                              child: Text(NotificationService.formatReminderLabel(mins), style: const TextStyle(fontSize: 12)),
                            ),
                          if (_reminderMins != null && !NotificationService.reminderPresets.contains(_reminderMins))
                            DropdownMenuItem<int?>(
                              value: _reminderMins,
                              child: Text(NotificationService.formatReminderLabel(_reminderMins), style: const TextStyle(fontSize: 12)),
                            ),
                          const DropdownMenuItem<int?>(
                            value: -1,
                            child: Text('Custom time...', style: TextStyle(fontSize: 12)),
                          ),
                        ],
                        onChanged: (v) async {
                          if (v == -1) {
                            final custom = await showCustomNumberDialog(
                              context,
                              title: 'Custom Reminder Time',
                              fieldLabel: 'Minutes before event',
                              initialValue: (_reminderMins ?? 30).clamp(1, 10080),
                              minValue: 1,
                              maxValue: 10080,
                              hintText: 'e.g. 20, 45, 90, 120',
                            );
                            if (custom != null && mounted) {
                              setState(() {
                                _reminderMins = custom;
                                _dirty = true;
                              });
                            }
                          } else {
                            setState(() {
                              _reminderMins = v;
                              _dirty = true;
                            });
                          }
                        },
                      ),
                      if (_reminderMins != null) ...[
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          children: [
                            ChoiceChip(
                              avatar: const Icon(Icons.notifications_active_outlined, size: 14),
                              label: const Text('Notification', style: TextStyle(fontSize: 11)),
                              selected: _reminderMode == 'notification',
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) => setState(() {
                                _reminderMode = 'notification';
                                _dirty = true;
                              }),
                            ),
                            ChoiceChip(
                              avatar: const Icon(Icons.alarm, size: 14, color: TempoColors.rose500),
                              label: const Text('Alarm', style: TextStyle(fontSize: 11)),
                              selected: _reminderMode == 'alarm',
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) => setState(() {
                                _reminderMode = 'alarm';
                                _dirty = true;
                              }),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                if (widget.onSplitEvent != null && durMins >= 45) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => widget.onSplitEvent!(widget.event, 10),
                          icon: const Icon(Icons.call_split, size: 15),
                          label: const Text('Split (10m break)', style: TextStyle(fontSize: 11.5)),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            side: BorderSide(color: border),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      IconButton(
                        tooltip: 'Split with custom break minutes',
                        icon: const Icon(Icons.tune, size: 16),
                        onPressed: () async {
                          final custom = await showCustomNumberDialog(
                            context,
                            title: 'Split Break Duration',
                            fieldLabel: 'Break minutes',
                            initialValue: 10,
                            minValue: 0,
                            maxValue: (durMins - 20).clamp(1, 120),
                            hintText: 'e.g. 5, 15, 20',
                          );
                          if (custom != null && mounted) {
                            await widget.onSplitEvent!(widget.event, custom);
                          }
                        },
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        value: _category,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: 'Category',
                          isDense: true,
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                        items: [
                          for (final id in catIds)
                            DropdownMenuItem(
                              value: id,
                              child: Row(
                                children: [
                                  Container(
                                    width: 9,
                                    height: 9,
                                    decoration: BoxDecoration(color: store.colorForCategory(id), shape: BoxShape.circle),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(child: Text(store.labelForCategory(id), overflow: TextOverflow.ellipsis)),
                                ],
                              ),
                            ),
                        ],
                        onChanged: (v) => setState(() {
                          _category = v ?? catIds.first;
                          _dirty = true;
                        }),
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      tooltip: 'Manage categories & colors',
                      icon: const Icon(Icons.palette_outlined, size: 19),
                      onPressed: widget.onOpenColorManager,
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text('Color', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: muted)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ChoiceChip(
                      label: const Text('Auto', style: TextStyle(fontSize: 11)),
                      selected: _customColor == null,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => setState(() {
                        _customColor = null;
                        _dirty = true;
                      }),
                    ),
                    for (final swatch in TempoColors.swatches)
                      InkWell(
                        onTap: () => setState(() {
                          _customColor = swatch;
                          _dirty = true;
                        }),
                        borderRadius: BorderRadius.circular(99),
                        child: Container(
                          width: 20,
                          height: 20,
                          decoration: BoxDecoration(
                            color: swatch,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: _customColor?.value == swatch.value ? Colors.white : Colors.transparent,
                              width: 2,
                            ),
                          ),
                        ),
                      ),
                    ActionChip(
                      label: const Text('Custom', style: TextStyle(fontSize: 11)),
                      visualDensity: VisualDensity.compact,
                      onPressed: () async {
                        final picked = await widget.onPickCustomColor(accent, 'Custom Event Color');
                        if (picked != null && mounted) {
                          setState(() {
                            _customColor = picked;
                            _dirty = true;
                          });
                        }
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  value: _recurrence,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: 'Recurrence',
                    isDense: true,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  items: [
                    for (final r in recurrences)
                      DropdownMenuItem(value: r, child: Text(r[0].toUpperCase() + r.substring(1))),
                  ],
                  onChanged: (v) => setState(() {
                    _recurrence = v ?? 'none';
                    _dirty = true;
                  }),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _location,
                  decoration: InputDecoration(
                    labelText: 'Location / Link',
                    isDense: true,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onChanged: (_) => _dirty = true,
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _notes,
                  maxLines: 3,
                  decoration: InputDecoration(
                    labelText: 'Notes',
                    isDense: true,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onChanged: (_) => _dirty = true,
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(border: Border(top: BorderSide(color: border))),
            child: Row(
              children: [
                TextButton.icon(
                  onPressed: widget.onDelete,
                  icon: const Icon(Icons.delete_outline, size: 16),
                  label: const Text('Delete'),
                  style: TextButton.styleFrom(foregroundColor: TempoColors.rose600),
                ),
                const Spacer(),
                FilledButton(
                  onPressed: _save,
                  style: FilledButton.styleFrom(
                    backgroundColor: TempoColors.indigo600,
                    foregroundColor: Colors.white,
                  ),
                  child: const Text('Save'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Result returned by [TempoQuickSearchDialog].
class QuickSearchResult {
  final TempoEvent? event;
  final TempoTask? task;
  final String? action; // 'new_event' | 'focus' | 'colors' | 'today' | 'theme' | 'review' | 'export_ics'

  const QuickSearchResult({this.event, this.task, this.action});
}

/// Ctrl+K / Quick Search & Command Palette across events, tasks, and quick actions.
class TempoQuickSearchDialog extends StatefulWidget {
  final List<TempoEvent> events;
  final List<TempoTask> tasks;

  const TempoQuickSearchDialog({
    super.key,
    required this.events,
    required this.tasks,
  });

  @override
  State<TempoQuickSearchDialog> createState() => _TempoQuickSearchDialogState();
}

class _TempoQuickSearchDialogState extends State<TempoQuickSearchDialog> {
  final _queryCtrl = TextEditingController();
  String _q = '';

  @override
  void dispose() {
    _queryCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final q = _q.trim().toLowerCase();
    final matchedEvents = widget.events.where((e) {
      if (q.isEmpty) return true;
      return e.title.toLowerCase().contains(q) ||
          e.category.toLowerCase().contains(q) ||
          e.notes.toLowerCase().contains(q) ||
          e.location.toLowerCase().contains(q);
    }).take(6).toList();

    final matchedTasks = widget.tasks.where((t) {
      if (q.isEmpty) return true;
      return t.title.toLowerCase().contains(q) ||
          t.priority.toLowerCase().contains(q) ||
          t.notes.toLowerCase().contains(q);
    }).take(5).toList();

    const allActions = [
      ('new_event', 'Create New Event (Quick Add)', Icons.add_circle_outline),
      ('review', 'Daily Review & Evening Shutdown', Icons.nights_stay_outlined),
      ('export_ics', 'Export Calendar (.ics)', Icons.calendar_today_outlined),
      ('today', 'Jump to Today', Icons.today_outlined),
      ('focus', 'Open Focus Studio', Icons.timer_outlined),
      ('colors', 'Manage Categories & Colors', Icons.palette_outlined),
      ('theme', 'Toggle Light / Dark Theme', Icons.brightness_6_outlined),
    ];
    final matchedActions = allActions.where((a) => q.isEmpty || a.$2.toLowerCase().contains(q)).toList();

    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 540),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 10, 8),
              child: Row(
                children: [
                  const Icon(Icons.search, size: 20, color: TempoColors.indigo500),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _queryCtrl,
                      autofocus: true,
                      decoration: const InputDecoration(
                        hintText: 'Search events, tasks, or commands...',
                        border: InputBorder.none,
                        isDense: true,
                      ),
                      onChanged: (v) => setState(() => _q = v),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 6),
                children: [
                  if (matchedEvents.isNotEmpty) ...[
                    const Padding(
                      padding: EdgeInsets.fromLTRB(16, 6, 16, 4),
                      child: Text('EVENTS', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, letterSpacing: 0.6, color: TempoColors.slate400)),
                    ),
                    for (final e in matchedEvents)
                      ListTile(
                        dense: true,
                        leading: Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(color: TempoColors.forEvent(e), shape: BoxShape.circle),
                        ),
                        title: Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                        subtitle: Text(
                          DateFormat('EEE, MMM d · h:mm a').format(e.startAt.toLocal()),
                          style: const TextStyle(fontSize: 11),
                        ),
                        onTap: () => Navigator.pop(context, QuickSearchResult(event: e)),
                      ),
                  ],
                  if (matchedTasks.isNotEmpty) ...[
                    const Padding(
                      padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
                      child: Text('TASKS & HABITS', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, letterSpacing: 0.6, color: TempoColors.slate400)),
                    ),
                    for (final t in matchedTasks)
                      ListTile(
                        dense: true,
                        leading: Icon(
                          t.done ? Icons.check_circle : Icons.radio_button_unchecked,
                          size: 16,
                          color: TempoColors.forPriority(t.priority),
                        ),
                        title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                        subtitle: Text('${t.priority} · ${t.durationMins}m', style: const TextStyle(fontSize: 11)),
                        onTap: () => Navigator.pop(context, QuickSearchResult(task: t)),
                      ),
                  ],
                  if (matchedActions.isNotEmpty) ...[
                    const Padding(
                      padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
                      child: Text('QUICK ACTIONS', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, letterSpacing: 0.6, color: TempoColors.slate400)),
                    ),
                    for (final a in matchedActions)
                      ListTile(
                        dense: true,
                        leading: Icon(a.$3, size: 17, color: TempoColors.indigo500),
                        title: Text(a.$2, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
                        onTap: () => Navigator.pop(context, QuickSearchResult(action: a.$1)),
                      ),
                  ],
                  if (matchedEvents.isEmpty && matchedTasks.isEmpty && matchedActions.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(child: Text('No matching events, tasks, or commands.')),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
