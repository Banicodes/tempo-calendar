import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../models/models.dart';

const _uuid = Uuid();

class GoalMilestone {
  final String title;
  final bool done;

  const GoalMilestone({required this.title, this.done = false});

  GoalMilestone copyWith({String? title, bool? done}) =>
      GoalMilestone(title: title ?? this.title, done: done ?? this.done);

  Map<String, dynamic> toJson() => {'title': title, 'done': done};

  factory GoalMilestone.fromJson(Map<String, dynamic> j) => GoalMilestone(
        title: (j['title'] ?? '').toString(),
        done: j['done'] == true,
      );
}

class TempoGoal {
  final String id;
  final String title;
  final String category;
  final String keywordFilter; // Auto-links FocusLogs & Events matching this keyword/course code
  final double targetHoursPerWeek;
  final List<GoalMilestone> milestones;
  final DateTime createdAt;

  const TempoGoal({
    required this.id,
    required this.title,
    this.category = 'study',
    this.keywordFilter = '',
    this.targetHoursPerWeek = 5.0,
    this.milestones = const [],
    required this.createdAt,
  });

  TempoGoal copyWith({
    String? title,
    String? category,
    String? keywordFilter,
    double? targetHoursPerWeek,
    List<GoalMilestone>? milestones,
  }) =>
      TempoGoal(
        id: id,
        title: title ?? this.title,
        category: category ?? this.category,
        keywordFilter: keywordFilter ?? this.keywordFilter,
        targetHoursPerWeek: targetHoursPerWeek ?? this.targetHoursPerWeek,
        milestones: milestones ?? this.milestones,
        createdAt: createdAt,
      );

  /// Computes actual focused hours logged in the last 7 days matching this goal.
  double weeklyLoggedHours(List<FocusLog> logs, {DateTime? nowOverride}) {
    final now = nowOverride ?? DateTime.now();
    final cutoff = DateTime(now.year, now.month, now.day).subtract(const Duration(days: 6));
    final kw = keywordFilter.trim().toLowerCase();
    var mins = 0;
    for (final l in logs) {
      if (l.deleted) continue;
      if (l.loggedDate.isBefore(cutoff)) continue;
      final matchesCat = l.category.toLowerCase() == category.toLowerCase();
      final matchesKw = kw.isEmpty || l.title.toLowerCase().contains(kw);
      if (kw.isNotEmpty ? matchesKw : matchesCat) {
        mins += l.minutes;
      }
    }
    return mins / 60.0;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'category': category,
        'keyword_filter': keywordFilter,
        'target_hours_per_week': targetHoursPerWeek,
        'milestones': milestones.map((m) => m.toJson()).toList(),
        'created_at': createdAt.toUtc().toIso8601String(),
      };

  factory TempoGoal.fromJson(Map<String, dynamic> j) => TempoGoal(
        id: (j['id'] ?? _uuid.v4()).toString(),
        title: (j['title'] ?? 'Goal').toString(),
        category: (j['category'] ?? 'study').toString(),
        keywordFilter: (j['keyword_filter'] ?? '').toString(),
        targetHoursPerWeek: ((j['target_hours_per_week'] as num?)?.toDouble() ?? 5.0).clamp(0.5, 80.0),
        milestones: ((j['milestones'] as List?) ?? const [])
            .whereType<Map>()
            .map((m) => GoalMilestone.fromJson(Map<String, dynamic>.from(m)))
            .toList(),
        createdAt: DateTime.tryParse((j['created_at'] ?? '').toString())?.toLocal() ?? DateTime.now(),
      );
}

class SoundscapeState {
  final bool enabled;
  final String activePreset; // 'rain' | 'forest' | 'brown_noise' | 'cafe' | 'lofi'
  final double ambientVolume;
  final bool chimeOnComplete;
  final bool tickDuringFocus;

  const SoundscapeState({
    this.enabled = false,
    this.activePreset = 'forest',
    this.ambientVolume = 0.6,
    this.chimeOnComplete = true,
    this.tickDuringFocus = false,
  });

  SoundscapeState copyWith({
    bool? enabled,
    String? activePreset,
    double? ambientVolume,
    bool? chimeOnComplete,
    bool? tickDuringFocus,
  }) =>
      SoundscapeState(
        enabled: enabled ?? this.enabled,
        activePreset: activePreset ?? this.activePreset,
        ambientVolume: (ambientVolume ?? this.ambientVolume).clamp(0.0, 1.0),
        chimeOnComplete: chimeOnComplete ?? this.chimeOnComplete,
        tickDuringFocus: tickDuringFocus ?? this.tickDuringFocus,
      );

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'active_preset': activePreset,
        'ambient_volume': ambientVolume,
        'chime_on_complete': chimeOnComplete,
        'tick_during_focus': tickDuringFocus,
      };

  factory SoundscapeState.fromJson(Map<String, dynamic> j) => SoundscapeState(
        enabled: j['enabled'] == true,
        activePreset: (j['active_preset'] ?? 'forest').toString(),
        ambientVolume: ((j['ambient_volume'] as num?)?.toDouble() ?? 0.6).clamp(0.0, 1.0),
        chimeOnComplete: j['chime_on_complete'] != false,
        tickDuringFocus: j['tick_during_focus'] == true,
      );
}

class XpProfile {
  final int totalXp;
  final int level;
  final String rankTitle;
  final int xpIntoLevel;
  final int xpForNextLevel;

  const XpProfile({
    required this.totalXp,
    required this.level,
    required this.rankTitle,
    required this.xpIntoLevel,
    required this.xpForNextLevel,
  });

  double get progress => xpForNextLevel > 0 ? (xpIntoLevel / xpForNextLevel).clamp(0.0, 1.0) : 0.0;
}

class GoalsStore extends ChangeNotifier {
  GoalsStore._();
  static final GoalsStore instance = GoalsStore._();

  static const _goalsKey = 'tempo_v51_goals';
  static const _soundKey = 'tempo_v51_soundscape';
  static const _habitChecksKey = 'tempo_v51_habit_checks'; // Map<taskId, List<ymd>>

  List<TempoGoal> goals = [];
  SoundscapeState soundscape = const SoundscapeState();
  Map<String, Set<String>> habitCheckins = {};
  bool _loaded = false;

  static const List<String> _rankTitles = [
    'Seedling',
    'Time Apprentice',
    'Focus Explorer',
    'Flow Architect',
    'Deep Work Adept',
    'Forest Guardian',
    'Master Planner',
    'Grand Chronomancer',
  ];

  /// Computes RPG XP & Level dynamically from real user activity.
  static XpProfile computeXp({
    required List<FocusLog> logs,
    required List<TempoTask> tasks,
    required int healthyTrees,
  }) {
    final focusMins = logs.where((l) => !l.deleted).fold<int>(0, (a, l) => a + l.minutes);
    final doneTasks = tasks.where((t) => !t.deleted && t.done).length;
    final totalXp = focusMins * 2 + doneTasks * 35 + healthyTrees * 25;

    var level = 1;
    var remaining = totalXp;
    var needed = 250;
    while (remaining >= needed) {
      remaining -= needed;
      level++;
      needed = (needed * 1.35).round();
    }
    final title = _rankTitles[(level - 1).clamp(0, _rankTitles.length - 1)];
    return XpProfile(
      totalXp: totalXp,
      level: level,
      rankTitle: title,
      xpIntoLevel: remaining,
      xpForNextLevel: needed,
    );
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final gRaw = prefs.getString(_goalsKey);
      if (gRaw != null) {
        final decoded = jsonDecode(gRaw) as List;
        goals = decoded
            .whereType<Map>()
            .map((m) => TempoGoal.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }
      final sRaw = prefs.getString(_soundKey);
      if (sRaw != null) {
        soundscape = SoundscapeState.fromJson(Map<String, dynamic>.from(jsonDecode(sRaw) as Map));
      }
      final hRaw = prefs.getString(_habitChecksKey);
      if (hRaw != null) {
        final map = Map<String, dynamic>.from(jsonDecode(hRaw) as Map);
        habitCheckins = map.map(
          (k, v) => MapEntry(k, (v as List).map((e) => e.toString()).toSet()),
        );
      }
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _persistGoals() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_goalsKey, jsonEncode(goals.map((g) => g.toJson()).toList()));
    } catch (_) {}
  }

  Future<void> addGoal({
    required String title,
    String category = 'study',
    String keywordFilter = '',
    double targetHoursPerWeek = 5.0,
    List<String> milestoneTitles = const [],
  }) async {
    final g = TempoGoal(
      id: _uuid.v4(),
      title: title.trim().isEmpty ? 'Weekly Goal' : title.trim(),
      category: category,
      keywordFilter: keywordFilter.trim(),
      targetHoursPerWeek: targetHoursPerWeek.clamp(0.5, 80.0),
      milestones: milestoneTitles
          .where((m) => m.trim().isNotEmpty)
          .map((m) => GoalMilestone(title: m.trim()))
          .toList(),
      createdAt: DateTime.now(),
    );
    goals = [g, ...goals];
    notifyListeners();
    await _persistGoals();
  }

  Future<void> deleteGoal(String id) async {
    goals = goals.where((g) => g.id != id).toList();
    notifyListeners();
    await _persistGoals();
  }

  Future<void> toggleMilestone(String goalId, int index) async {
    goals = goals.map((g) {
      if (g.id != goalId || index < 0 || index >= g.milestones.length) return g;
      final updated = [...g.milestones];
      updated[index] = updated[index].copyWith(done: !updated[index].done);
      return g.copyWith(milestones: updated);
    }).toList();
    notifyListeners();
    await _persistGoals();
  }

  Future<void> updateSoundscape(SoundscapeState next) async {
    soundscape = next;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_soundKey, jsonEncode(soundscape.toJson()));
    } catch (_) {}
  }

  bool isHabitChecked(String taskId, DateTime date) =>
      habitCheckins[taskId]?.contains(formatYmd(date)) == true;

  Future<void> toggleHabitDate(String taskId, DateTime date) async {
    final ymd = formatYmd(date);
    final set = {...(habitCheckins[taskId] ?? <String>{})};
    if (set.contains(ymd)) {
      set.remove(ymd);
    } else {
      set.add(ymd);
    }
    habitCheckins = {...habitCheckins, taskId: set};
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _habitChecksKey,
        jsonEncode(habitCheckins.map((k, v) => MapEntry(k, v.toList()))),
      );
    } catch (_) {}
  }
}
