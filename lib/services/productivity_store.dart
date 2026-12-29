import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../models/models.dart';

const _uuid = Uuid();

class TempoCountdown {
  final String id;
  final String title;
  final DateTime targetDate;
  final String category;
  final String colorHex;
  final bool pinned;

  const TempoCountdown({
    required this.id,
    required this.title,
    required this.targetDate,
    this.category = 'study',
    this.colorHex = '#6366F1',
    this.pinned = true,
  });

  int daysRemaining({DateTime? now}) {
    final ref = now ?? DateTime.now();
    final today = DateTime(ref.year, ref.month, ref.day);
    final tgt = DateTime(targetDate.year, targetDate.month, targetDate.day);
    return tgt.difference(today).inDays;
  }

  String formattedRemaining({DateTime? now, bool inWeeks = false}) {
    final d = daysRemaining(now: now);
    if (d == 0) return 'Today';
    if (d == 1) return 'Tomorrow';
    if (d == -1) return '1d ago';
    if (d < -1) return '${-d}d ago';
    if (inWeeks && d >= 7) return '${(d / 7).toStringAsFixed(1)}w';
    return '${d}d left';
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'target_date': formatYmd(targetDate),
        'category': category,
        'color_hex': colorHex,
        'pinned': pinned,
      };

  factory TempoCountdown.fromJson(Map<String, dynamic> j) {
    final rawDate = (j['target_date'] ?? '').toString();
    final parts = rawDate.split('-');
    DateTime parsed = DateTime.now();
    if (parts.length == 3) {
      final y = int.tryParse(parts[0]) ?? parsed.year;
      final m = int.tryParse(parts[1]) ?? parsed.month;
      final d = int.tryParse(parts[2]) ?? parsed.day;
      parsed = DateTime(y, m, d);
    }
    return TempoCountdown(
      id: (j['id'] ?? _uuid.v4()).toString(),
      title: (j['title'] ?? 'Deadline').toString(),
      targetDate: parsed,
      category: (j['category'] ?? 'study').toString(),
      colorHex: (j['color_hex'] ?? '#6366F1').toString(),
      pinned: j['pinned'] != false,
    );
  }
}

class TemplateBlock {
  final String title;
  final int startHour;
  final int startMinute;
  final int durationMinutes;
  final String category;
  final String notes;

  const TemplateBlock({
    required this.title,
    required this.startHour,
    required this.startMinute,
    required this.durationMinutes,
    this.category = 'focus',
    this.notes = '',
  });

  String get timeLabel =>
      '${startHour.toString().padLeft(2, '0')}:${startMinute.toString().padLeft(2, '0')}';

  Map<String, dynamic> toJson() => {
        'title': title,
        'start_hour': startHour,
        'start_minute': startMinute,
        'duration_minutes': durationMinutes,
        'category': category,
        'notes': notes,
      };

  factory TemplateBlock.fromJson(Map<String, dynamic> j) => TemplateBlock(
        title: (j['title'] ?? 'Block').toString(),
        startHour: ((j['start_hour'] as num?)?.toInt() ?? 9).clamp(0, 23),
        startMinute: ((j['start_minute'] as num?)?.toInt() ?? 0).clamp(0, 59),
        durationMinutes: ((j['duration_minutes'] as num?)?.toInt() ?? 60).clamp(5, 720),
        category: (j['category'] ?? 'focus').toString(),
        notes: (j['notes'] ?? '').toString(),
      );
}

class DayTemplate {
  final String id;
  final String name;
  final String description;
  final List<TemplateBlock> blocks;
  final bool builtIn;

  const DayTemplate({
    required this.id,
    required this.name,
    required this.description,
    required this.blocks,
    this.builtIn = false,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'description': description,
        'blocks': blocks.map((b) => b.toJson()).toList(),
        'built_in': builtIn,
      };

  factory DayTemplate.fromJson(Map<String, dynamic> j) => DayTemplate(
        id: (j['id'] ?? _uuid.v4()).toString(),
        name: (j['name'] ?? 'Template').toString(),
        description: (j['description'] ?? '').toString(),
        builtIn: j['built_in'] == true,
        blocks: ((j['blocks'] as List?) ?? const [])
            .whereType<Map>()
            .map((m) => TemplateBlock.fromJson(Map<String, dynamic>.from(m)))
            .toList(),
      );
}

class DailyRitualEntry {
  final String dateYmd;
  final String? planCompletedAt;
  final String? shutdownCompletedAt;
  final String moodEmoji;
  final String topIntention;
  final String obstacleNote;
  final String reflectionNote;
  final int focusMinsSnapshot;
  final int completedTasksSnapshot;

  const DailyRitualEntry({
    required this.dateYmd,
    this.planCompletedAt,
    this.shutdownCompletedAt,
    this.moodEmoji = '😊',
    this.topIntention = '',
    this.obstacleNote = '',
    this.reflectionNote = '',
    this.focusMinsSnapshot = 0,
    this.completedTasksSnapshot = 0,
  });

  Map<String, dynamic> toJson() => {
        'date_ymd': dateYmd,
        'plan_completed_at': planCompletedAt,
        'shutdown_completed_at': shutdownCompletedAt,
        'mood_emoji': moodEmoji,
        'top_intention': topIntention,
        'obstacle_note': obstacleNote,
        'reflection_note': reflectionNote,
        'focus_mins': focusMinsSnapshot,
        'completed_tasks': completedTasksSnapshot,
      };

  factory DailyRitualEntry.fromJson(Map<String, dynamic> j) => DailyRitualEntry(
        dateYmd: (j['date_ymd'] ?? '').toString(),
        planCompletedAt: j['plan_completed_at']?.toString(),
        shutdownCompletedAt: j['shutdown_completed_at']?.toString(),
        moodEmoji: (j['mood_emoji'] ?? '😊').toString(),
        topIntention: (j['top_intention'] ?? '').toString(),
        obstacleNote: (j['obstacle_note'] ?? '').toString(),
        reflectionNote: (j['reflection_note'] ?? '').toString(),
        focusMinsSnapshot: ((j['focus_mins'] as num?)?.toInt() ?? 0).clamp(0, 1440),
        completedTasksSnapshot: ((j['completed_tasks'] as num?)?.toInt() ?? 0).clamp(0, 1000),
      );
}

class DistractionEntry {
  final String id;
  final String text;
  /// `internal` | `notification` | `stuck` | `other`
  final String kind;
  final String sessionTitle;
  final DateTime loggedAt;

  const DistractionEntry({
    required this.id,
    required this.text,
    this.kind = 'internal',
    this.sessionTitle = '',
    required this.loggedAt,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'text': text,
        'kind': kind,
        'session_title': sessionTitle,
        'logged_at': loggedAt.toUtc().toIso8601String(),
      };

  factory DistractionEntry.fromJson(Map<String, dynamic> j) => DistractionEntry(
        id: (j['id'] ?? _uuid.v4()).toString(),
        text: (j['text'] ?? '').toString(),
        kind: (j['kind'] ?? 'internal').toString(),
        sessionTitle: (j['session_title'] ?? '').toString(),
        loggedAt: DateTime.tryParse((j['logged_at'] ?? '').toString())?.toLocal() ?? DateTime.now(),
      );
}

class SessionReflection {
  final String id;
  final String sessionTitle;
  final int minutes;
  /// 1..5
  final int quality;
  /// `drained` | `steady` | `energized`
  final String energyAfter;
  final String note;
  final DateTime loggedAt;

  const SessionReflection({
    required this.id,
    required this.sessionTitle,
    required this.minutes,
    this.quality = 4,
    this.energyAfter = 'steady',
    this.note = '',
    required this.loggedAt,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'session_title': sessionTitle,
        'minutes': minutes,
        'quality': quality.clamp(1, 5),
        'energy_after': energyAfter,
        'note': note,
        'logged_at': loggedAt.toUtc().toIso8601String(),
      };

  factory SessionReflection.fromJson(Map<String, dynamic> j) => SessionReflection(
        id: (j['id'] ?? _uuid.v4()).toString(),
        sessionTitle: (j['session_title'] ?? '').toString(),
        minutes: ((j['minutes'] as num?)?.toInt() ?? 25).clamp(1, 1440),
        quality: ((j['quality'] as num?)?.toInt() ?? 4).clamp(1, 5),
        energyAfter: (j['energy_after'] ?? 'steady').toString(),
        note: (j['note'] ?? '').toString(),
        loggedAt: DateTime.tryParse((j['logged_at'] ?? '').toString())?.toLocal() ?? DateTime.now(),
      );
}

class WorkloadSnapshot {
  final double scheduledHours;
  final double openTasksHours;
  final double capacityHours;

  const WorkloadSnapshot({
    required this.scheduledHours,
    required this.openTasksHours,
    required this.capacityHours,
  });

  double get totalHours => scheduledHours + openTasksHours;
  double get ratio => capacityHours > 0 ? totalHours / capacityHours : 0.0;
  bool get isWarning => ratio >= 0.85 && ratio <= 1.0;
  bool get isOverbooked => ratio > 1.0;
}

class ProductivityStore extends ChangeNotifier {
  ProductivityStore._();
  static final ProductivityStore instance = ProductivityStore._();

  static const _countdownsKey = 'tempo_v5_countdowns';
  static const _templatesKey = 'tempo_v5_day_templates';
  static const _ritualsKey = 'tempo_v5_daily_rituals';
  static const _distractionsKey = 'tempo_v5_distractions';
  static const _reflectionsKey = 'tempo_v5_reflections';
  static const _capacityKey = 'tempo_v5_daily_cap_hours';

  List<TempoCountdown> countdowns = [];
  List<DayTemplate> customTemplates = [];
  List<DailyRitualEntry> rituals = [];
  List<DistractionEntry> distractions = [];
  List<SessionReflection> reflections = [];
  double dailyCapacityHours = 6.0;
  bool _loaded = false;

  static const List<DayTemplate> builtInTemplates = [
    DayTemplate(
      id: 'tpl-deep-work-morning',
      name: 'Deep Work Morning',
      description: 'Two focused 90m blocks with recovery breaks & afternoon review.',
      builtIn: true,
      blocks: [
        TemplateBlock(title: 'Morning Planning & Triage', startHour: 8, startMinute: 30, durationMinutes: 30, category: 'personal'),
        TemplateBlock(title: 'Deep Work Block 1', startHour: 9, startMinute: 0, durationMinutes: 90, category: 'focus'),
        TemplateBlock(title: 'Recharge Break', startHour: 10, startMinute: 30, durationMinutes: 15, category: 'personal'),
        TemplateBlock(title: 'Deep Work Block 2', startHour: 10, startMinute: 45, durationMinutes: 90, category: 'focus'),
        TemplateBlock(title: 'Shallow Work & Admin', startHour: 14, startMinute: 0, durationMinutes: 60, category: 'personal'),
        TemplateBlock(title: 'Daily Shutdown & Review', startHour: 17, startMinute: 30, durationMinutes: 30, category: 'personal'),
      ],
    ),
    DayTemplate(
      id: 'tpl-exam-prep',
      name: 'Exam Prep Sprint',
      description: 'High-retention study day with active recall, mock tests & wrap-up.',
      builtIn: true,
      blocks: [
        TemplateBlock(title: 'Active Recall Warmup', startHour: 8, startMinute: 30, durationMinutes: 45, category: 'study'),
        TemplateBlock(title: 'Core Theory Deep Study', startHour: 9, startMinute: 30, durationMinutes: 120, category: 'study'),
        TemplateBlock(title: 'Practice Problems / PYQs', startHour: 14, startMinute: 0, durationMinutes: 120, category: 'study'),
        TemplateBlock(title: 'Timed Mock Quiz', startHour: 16, startMinute: 30, durationMinutes: 60, category: 'focus'),
        TemplateBlock(title: 'Error Log & Revision', startHour: 19, startMinute: 0, durationMinutes: 60, category: 'study'),
      ],
    ),
    DayTemplate(
      id: 'tpl-recovery-day',
      name: 'Light & Recovery Day',
      description: 'Low cognitive load: review, errands, movement & planning.',
      builtIn: true,
      blocks: [
        TemplateBlock(title: 'Weekly Review & Plan', startHour: 10, startMinute: 0, durationMinutes: 45, category: 'personal'),
        TemplateBlock(title: 'Light Reading / Catch-up', startHour: 11, startMinute: 0, durationMinutes: 60, category: 'study'),
        TemplateBlock(title: 'Exercise / Walk', startHour: 17, startMinute: 30, durationMinutes: 45, category: 'personal'),
      ],
    ),
  ];

  List<DayTemplate> get allTemplates => [...builtInTemplates, ...customTemplates];

  List<TempoCountdown> get pinnedCountdowns {
    final active = countdowns.where((c) => c.pinned && c.daysRemaining() >= -1).toList()
      ..sort((a, b) => a.targetDate.compareTo(b.targetDate));
    return active;
  }

  double get averageSessionQuality {
    if (reflections.isEmpty) return 0.0;
    final sum = reflections.fold<int>(0, (acc, r) => acc + r.quality);
    return sum / reflections.length;
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      dailyCapacityHours = (prefs.getDouble(_capacityKey) ?? 6.0).clamp(1.0, 16.0);

      final cRaw = prefs.getString(_countdownsKey);
      if (cRaw != null) {
        final decoded = jsonDecode(cRaw) as List;
        countdowns = decoded
            .whereType<Map>()
            .map((m) => TempoCountdown.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }

      final tRaw = prefs.getString(_templatesKey);
      if (tRaw != null) {
        final decoded = jsonDecode(tRaw) as List;
        customTemplates = decoded
            .whereType<Map>()
            .map((m) => DayTemplate.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }

      final rRaw = prefs.getString(_ritualsKey);
      if (rRaw != null) {
        final decoded = jsonDecode(rRaw) as List;
        rituals = decoded
            .whereType<Map>()
            .map((m) => DailyRitualEntry.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }

      final dRaw = prefs.getString(_distractionsKey);
      if (dRaw != null) {
        final decoded = jsonDecode(dRaw) as List;
        distractions = decoded
            .whereType<Map>()
            .map((m) => DistractionEntry.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }

      final fRaw = prefs.getString(_reflectionsKey);
      if (fRaw != null) {
        final decoded = jsonDecode(fRaw) as List;
        reflections = decoded
            .whereType<Map>()
            .map((m) => SessionReflection.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _saveList(String key, List<Map<String, dynamic>> data) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, jsonEncode(data));
    } catch (_) {}
  }

  Future<void> setDailyCapacityHours(double hours) async {
    dailyCapacityHours = hours.clamp(1.0, 16.0);
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_capacityKey, dailyCapacityHours);
    } catch (_) {}
  }

  // --- Countdowns ---
  Future<void> addCountdown({
    required String title,
    required DateTime targetDate,
    String category = 'study',
    String colorHex = '#6366F1',
    bool pinned = true,
  }) async {
    final c = TempoCountdown(
      id: _uuid.v4(),
      title: title.trim().isEmpty ? 'Deadline' : title.trim(),
      targetDate: DateTime(targetDate.year, targetDate.month, targetDate.day),
      category: category,
      colorHex: colorHex,
      pinned: pinned,
    );
    countdowns = [...countdowns, c]..sort((a, b) => a.targetDate.compareTo(b.targetDate));
    notifyListeners();
    await _saveList(_countdownsKey, countdowns.map((x) => x.toJson()).toList());
  }

  Future<void> deleteCountdown(String id) async {
    countdowns = countdowns.where((c) => c.id != id).toList();
    notifyListeners();
    await _saveList(_countdownsKey, countdowns.map((x) => x.toJson()).toList());
  }

  // --- Templates ---
  Future<void> addCustomTemplate(String name, String description, List<TemplateBlock> blocks) async {
    final t = DayTemplate(
      id: _uuid.v4(),
      name: name.trim().isEmpty ? 'Custom Routine' : name.trim(),
      description: description.trim(),
      blocks: blocks,
      builtIn: false,
    );
    customTemplates = [...customTemplates, t];
    notifyListeners();
    await _saveList(_templatesKey, customTemplates.map((x) => x.toJson()).toList());
  }

  Future<void> deleteCustomTemplate(String id) async {
    customTemplates = customTemplates.where((t) => t.id != id).toList();
    notifyListeners();
    await _saveList(_templatesKey, customTemplates.map((x) => x.toJson()).toList());
  }

  // --- Daily Rituals ---
  DailyRitualEntry? ritualForDate(DateTime date) {
    final ymd = formatYmd(date);
    for (final r in rituals) {
      if (r.dateYmd == ymd) return r;
    }
    return null;
  }

  Future<void> saveRitual(DailyRitualEntry entry) async {
    rituals = [entry, ...rituals.where((r) => r.dateYmd != entry.dateYmd)];
    if (rituals.length > 90) rituals = rituals.sublist(0, 90);
    notifyListeners();
    await _saveList(_ritualsKey, rituals.map((x) => x.toJson()).toList());
  }

  // --- Distractions ---
  Future<void> logDistraction({
    required String text,
    String kind = 'internal',
    String sessionTitle = '',
  }) async {
    final entry = DistractionEntry(
      id: _uuid.v4(),
      text: text.trim(),
      kind: kind,
      sessionTitle: sessionTitle,
      loggedAt: DateTime.now(),
    );
    distractions = [entry, ...distractions];
    if (distractions.length > 200) distractions = distractions.sublist(0, 200);
    notifyListeners();
    await _saveList(_distractionsKey, distractions.map((x) => x.toJson()).toList());
  }

  int distractionsTodayCount({DateTime? now}) {
    final ref = now ?? DateTime.now();
    return distractions.where((d) =>
        d.loggedAt.year == ref.year &&
        d.loggedAt.month == ref.month &&
        d.loggedAt.day == ref.day).length;
  }

  // --- Session Reflections ---
  Future<void> logReflection({
    required String sessionTitle,
    required int minutes,
    required int quality,
    required String energyAfter,
    String note = '',
  }) async {
    final r = SessionReflection(
      id: _uuid.v4(),
      sessionTitle: sessionTitle,
      minutes: minutes,
      quality: quality.clamp(1, 5),
      energyAfter: energyAfter,
      note: note.trim(),
      loggedAt: DateTime.now(),
    );
    reflections = [r, ...reflections];
    if (reflections.length > 200) reflections = reflections.sublist(0, 200);
    notifyListeners();
    await _saveList(_reflectionsKey, reflections.map((x) => x.toJson()).toList());
  }

  // --- Workload Capacity Calculator ---
  WorkloadSnapshot computeWorkloadForDay(
    DateTime day,
    List<TempoEvent> events,
    List<TempoTask> tasks,
  ) {
    final start = DateTime(day.year, day.month, day.day);
    final end = DateTime(day.year, day.month, day.day + 1);
    var schedMins = 0;
    for (final ev in events) {
      if (ev.deleted || ev.isAllDay) continue;
      for (final occ in ev.expandOccurrences(start, end)) {
        schedMins += occ.endAt.difference(occ.startAt).inMinutes.clamp(0, 1440);
      }
    }
    final openTaskMins = tasks
        .where((t) => !t.deleted && !t.done && t.priority == 'P1')
        .fold<int>(0, (acc, t) => acc + t.durationMins);

    return WorkloadSnapshot(
      scheduledHours: schedMins / 60.0,
      openTasksHours: openTaskMins / 60.0,
      capacityHours: dailyCapacityHours,
    );
  }
}
