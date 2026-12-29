import 'dart:convert';
import 'dart:math' as math;
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../models/models.dart';
import 'productivity_store.dart';
import 'universe_store.dart';

const _uuid = Uuid();

// ============================================================================
// 1. Weekly Time Budgets & Pace-to-Goal Engine (Reclaim.ai / Toggl style)
// ============================================================================

class CategoryBudget {
  final String id;
  final String category;
  final double targetHoursPerWeek;

  const CategoryBudget({
    required this.id,
    required this.category,
    required this.targetHoursPerWeek,
  });

  CategoryBudget copyWith({double? targetHoursPerWeek}) => CategoryBudget(
        id: id,
        category: category,
        targetHoursPerWeek: targetHoursPerWeek ?? this.targetHoursPerWeek,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'category': category,
        'target_hours': targetHoursPerWeek,
      };

  factory CategoryBudget.fromJson(Map<String, dynamic> j) => CategoryBudget(
        id: (j['id'] ?? _uuid.v4()).toString(),
        category: (j['category'] ?? 'study').toString(),
        targetHoursPerWeek: ((j['target_hours'] as num?)?.toDouble() ?? 5.0).clamp(0.5, 100.0),
      );
}

class BudgetStatus {
  final CategoryBudget budget;
  final double loggedHours;
  final double expectedByTodayHours;
  final double remainingHours;
  /// 'met' | 'ahead' | 'on_track' | 'behind'
  final String paceState;

  const BudgetStatus({
    required this.budget,
    required this.loggedHours,
    required this.expectedByTodayHours,
    required this.remainingHours,
    required this.paceState,
  });

  double get progress =>
      budget.targetHoursPerWeek > 0 ? (loggedHours / budget.targetHoursPerWeek).clamp(0.0, 1.0) : 0.0;
}

// ============================================================================
// 2. D-Day Exam Pacer & Readiness Engine
// ============================================================================

class ExamPacerReport {
  final String examTitle;
  final int daysRemaining;
  final int totalTopics;
  final int greenTopics;
  final int amberTopics;
  final int redOrUntouchedTopics;
  final int dueFlashcards;
  final double readinessPct; // 0..100
  final double requiredTopicsPerDay;
  final double requiredCardsPerDay;
  final double recommendedDailyHours;

  const ExamPacerReport({
    required this.examTitle,
    required this.daysRemaining,
    required this.totalTopics,
    required this.greenTopics,
    required this.amberTopics,
    required this.redOrUntouchedTopics,
    required this.dueFlashcards,
    required this.readinessPct,
    required this.requiredTopicsPerDay,
    required this.requiredCardsPerDay,
    required this.recommendedDailyHours,
  });
}

// ============================================================================
// 3. Natural-Language Multi-Line Batch Importer
// ============================================================================

enum BatchItemKind { event, task, syllabus, flashcard }

class ParsedBatchItem {
  final BatchItemKind kind;
  final String title;
  final String secondary; // course, deck, or category
  final String extra; // back of flashcard or priority
  final int durationMins;
  final DateTime? startLocal;

  const ParsedBatchItem({
    required this.kind,
    required this.title,
    this.secondary = '',
    this.extra = '',
    this.durationMins = 30,
    this.startLocal,
  });
}

class BatchScheduleParser {
  BatchScheduleParser._();

  static const _weekdays = {
    'mon': 1,
    'monday': 1,
    'tue': 2,
    'tues': 2,
    'tuesday': 2,
    'wed': 3,
    'wednesday': 3,
    'thu': 4,
    'thur': 4,
    'thurs': 4,
    'thursday': 4,
    'fri': 5,
    'friday': 5,
    'sat': 6,
    'saturday': 6,
    'sun': 7,
    'sunday': 7,
  };

  /// Parses multi-line text into Events, Tasks, Syllabus Topics, or Flashcards.
  /// Supported formats:
  /// - `Card: Deck :: Front :: Back` (or `Front :: Back`)
  /// - `Syllabus: Course :: Topic`
  /// - `Mon 10:00 OS Lecture 90m #study` (or `Tue 2:30pm Quant Lab 60m`)
  /// - `- Finish lab report 45m P1 #study` (tasks)
  static List<ParsedBatchItem> parse(String raw, {DateTime? nowOverride}) {
    final now = nowOverride ?? DateTime.now();
    final results = <ParsedBatchItem>[];
    for (final rawLine in raw.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;

      // 1. Flashcard: `Card: Deck :: Front :: Back` or `Front :: Back`
      if (line.toLowerCase().startsWith('card:')) {
        final body = line.substring(5).trim();
        final parts = body.split(RegExp(r'\s+::\s+')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
        if (parts.length >= 3) {
          results.add(ParsedBatchItem(
            kind: BatchItemKind.flashcard,
            secondary: parts[0],
            title: parts[1],
            extra: parts.sublist(2).join(' :: '),
          ));
          continue;
        } else if (parts.length == 2) {
          results.add(ParsedBatchItem(
            kind: BatchItemKind.flashcard,
            secondary: 'Imported',
            title: parts[0],
            extra: parts[1],
          ));
          continue;
        }
      }

      // 2. Syllabus topic: `Syllabus: Course :: Topic`
      if (line.toLowerCase().startsWith('syllabus:')) {
        final body = line.substring(9).trim();
        final parts = body.split(RegExp(r'\s+::\s+')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
        if (parts.length >= 2) {
          results.add(ParsedBatchItem(
            kind: BatchItemKind.syllabus,
            secondary: parts[0],
            title: parts[1],
          ));
          continue;
        } else if (parts.length == 1) {
          results.add(ParsedBatchItem(
            kind: BatchItemKind.syllabus,
            secondary: 'General',
            title: parts[0],
          ));
          continue;
        }
      }

      // Plain `Front :: Back` shorthand for flashcards
      if (line.contains(' :: ')) {
        final parts = line.split(RegExp(r'\s+::\s+')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
        if (parts.length >= 2) {
          results.add(ParsedBatchItem(
            kind: BatchItemKind.flashcard,
            secondary: 'Imported',
            title: parts[0],
            extra: parts.sublist(1).join(' :: '),
          ));
          continue;
        }
      }

      // Extract shared metadata (#category, duration e.g. 90m / 1.5h, priority P1..P3)
      var working = line.replaceFirst(RegExp(r'^[-*•]\s*'), '').trim();
      var category = 'focus';
      final catMatch = RegExp(r'#([A-Za-z0-9_]+)').firstMatch(working);
      if (catMatch != null) {
        category = catMatch.group(1)!.toLowerCase();
        working = working.replaceFirst(catMatch.group(0)!, '').trim();
      }

      var priority = 'P2';
      final prioMatch = RegExp(r'\b(P[1-3])\b', caseSensitive: false).firstMatch(working);
      if (prioMatch != null) {
        priority = prioMatch.group(1)!.toUpperCase();
        working = working.replaceFirst(prioMatch.group(0)!, '').trim();
      }

      var durationMins = 30;
      final durMinMatch = RegExp(r'\b(\d{1,3})m\b', caseSensitive: false).firstMatch(working);
      final durHrMatch = RegExp(r'\b(\d+(?:\.\d+)?)h\b', caseSensitive: false).firstMatch(working);
      if (durMinMatch != null) {
        durationMins = (int.tryParse(durMinMatch.group(1)!) ?? 30).clamp(5, 480);
        working = working.replaceFirst(durMinMatch.group(0)!, '').trim();
      } else if (durHrMatch != null) {
        durationMins = ((double.tryParse(durHrMatch.group(1)!) ?? 1.0) * 60).round().clamp(15, 480);
        working = working.replaceFirst(durHrMatch.group(0)!, '').trim();
      }

      // 3. Scheduled Event if weekday + time or explicit time is present
      final timeMatch = RegExp(r'\b(\d{1,2})(?::(\d{2}))?\s*(am|pm)?\b', caseSensitive: false).firstMatch(working);
      final words = working.split(RegExp(r'\s+'));
      int? targetWeekday;
      String? weekdayToken;
      if (words.isNotEmpty) {
        final firstLower = words.first.toLowerCase().replaceAll(RegExp(r'[:,]$'), '');
        if (_weekdays.containsKey(firstLower)) {
          targetWeekday = _weekdays[firstLower];
          weekdayToken = words.first;
        }
      }

      if (timeMatch != null && (timeMatch.group(2) != null || timeMatch.group(3) != null || targetWeekday != null)) {
        var h = int.tryParse(timeMatch.group(1)!) ?? 9;
        final m = int.tryParse(timeMatch.group(2) ?? '0') ?? 0;
        final ampm = (timeMatch.group(3) ?? '').toLowerCase();
        if (ampm == 'pm' && h < 12) h += 12;
        if (ampm == 'am' && h == 12) h = 0;
        h = h.clamp(0, 23);

        var baseDay = DateTime(now.year, now.month, now.day);
        if (targetWeekday != null) {
          var delta = (targetWeekday - baseDay.weekday) % 7;
          if (delta < 0) delta += 7;
          baseDay = baseDay.add(Duration(days: delta));
        }

        var cleanTitle = working;
        if (weekdayToken != null) {
          cleanTitle = cleanTitle.replaceFirst(weekdayToken, '').trim();
        }
        cleanTitle = cleanTitle.replaceFirst(timeMatch.group(0)!, '').trim();
        cleanTitle = cleanTitle.replaceAll(RegExp(r'\s{2,}'), ' ').trim();
        if (cleanTitle.isEmpty) cleanTitle = 'Scheduled Session';

        results.add(ParsedBatchItem(
          kind: BatchItemKind.event,
          title: cleanTitle,
          secondary: category,
          durationMins: durationMins == 30 && durMinMatch == null && durHrMatch == null ? 60 : durationMins,
          startLocal: DateTime(baseDay.year, baseDay.month, baseDay.day, h, m.clamp(0, 59)),
        ));
        continue;
      }

      // 4. Fallback: Task
      final cleanTask = working.replaceAll(RegExp(r'\s{2,}'), ' ').trim();
      if (cleanTask.isNotEmpty) {
        results.add(ParsedBatchItem(
          kind: BatchItemKind.task,
          title: cleanTask,
          secondary: category,
          extra: priority,
          durationMins: durationMins,
        ));
      }
    }
    return results;
  }
}

// ============================================================================
// 4. Cloze Deletion Helper for FSRS Flashcards
// ============================================================================

class ClozeHelper {
  ClozeHelper._();

  static final _clozeRe = RegExp(r'\{\{(?:c\d+::)?([^}]+)\}\}');

  static bool hasCloze(String text) => _clozeRe.hasMatch(text);

  /// Replaces `{{c1::answer}}` or `{{answer}}` with `[ ... ]` for active recall.
  static String maskedFront(String text) => text.replaceAll(_clozeRe, '[ ... ]');

  /// Reveals all cloze answers cleanly without the `{{c1::...}}` wrapper.
  static String revealedText(String text) =>
      text.replaceAllMapped(_clozeRe, (m) => '【${m.group(1)!.trim()}】');
}

// ============================================================================
// 5. Full Cross-Device Universe JSON Backup & Restore Codec
// ============================================================================

class BackupSummary {
  final int keyCount;
  final String sha256Short;
  final String jsonPayload;

  const BackupSummary({
    required this.keyCount,
    required this.sha256Short,
    required this.jsonPayload,
  });
}

class UniverseBackupCodec {
  UniverseBackupCodec._();

  static Future<BackupSummary> exportAllTempoPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final data = <String, dynamic>{};
    for (final k in prefs.getKeys()) {
      if (!k.startsWith('tempo_')) continue;
      final val = prefs.get(k);
      if (val is String || val is int || val is double || val is bool || val is List<String>) {
        data[k] = val;
      }
    }
    final canonical = jsonEncode(data);
    final digest = sha256.convert(utf8.encode(canonical)).toString();
    final envelope = {
      'format': 'tempo_universe_backup_v7',
      'exported_at': DateTime.now().toUtc().toIso8601String(),
      'sha256': digest,
      'keys_count': data.length,
      'data': data,
    };
    return BackupSummary(
      keyCount: data.length,
      sha256Short: digest.substring(0, 12),
      jsonPayload: const JsonEncoder.withIndent('  ').convert(envelope),
    );
  }

  /// Validates checksum & restores all `tempo_*` keys into SharedPreferences.
  /// Returns number of keys restored, or throws FormatException on invalid payload.
  static Future<int> restoreTempoPrefs(String rawJson) async {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map) {
      throw const FormatException('Backup must be a JSON object.');
    }
    if (decoded['format'] != 'tempo_universe_backup_v7' || decoded['data'] is! Map) {
      throw const FormatException('Unrecognized Tempo backup format.');
    }
    final data = Map<String, dynamic>.from(decoded['data'] as Map);
    final expectedSha = decoded['sha256']?.toString();
    if (expectedSha != null && expectedSha.isNotEmpty) {
      final actualSha = sha256.convert(utf8.encode(jsonEncode(data))).toString();
      if (actualSha != expectedSha) {
        throw const FormatException('Backup checksum mismatch — data may be truncated or corrupted.');
      }
    }

    final prefs = await SharedPreferences.getInstance();
    var restored = 0;
    for (final entry in data.entries) {
      if (!entry.key.startsWith('tempo_')) continue;
      final v = entry.value;
      if (v is String) {
        await prefs.setString(entry.key, v);
        restored++;
      } else if (v is int) {
        await prefs.setInt(entry.key, v);
        restored++;
      } else if (v is double) {
        await prefs.setDouble(entry.key, v);
        restored++;
      } else if (v is bool) {
        await prefs.setBool(entry.key, v);
        restored++;
      } else if (v is List) {
        await prefs.setStringList(entry.key, v.map((e) => e.toString()).toList());
        restored++;
      }
    }
    return restored;
  }
}

// ============================================================================
// 6. Pure-Dart Ultra Engines (Weekly Budgets & D-Day Exam Pacer)
// ============================================================================

class UltraEngines {
  UltraEngines._();

  static List<BudgetStatus> evaluateWeeklyBudgets({
    required List<CategoryBudget> budgets,
    required List<FocusLog> logs,
    DateTime? nowOverride,
  }) {
    final now = nowOverride ?? DateTime.now();
    // Monday 00:00 of current week
    final monday = DateTime(now.year, now.month, now.day).subtract(Duration(days: now.weekday - 1));
    final dayFraction = now.weekday / 7.0;

    return budgets.map((b) {
      final targetCat = b.category.toLowerCase();
      final mins = logs
          .where((l) =>
              !l.deleted &&
              !l.loggedDate.isBefore(monday) &&
              l.category.toLowerCase() == targetCat)
          .fold<int>(0, (a, l) => a + l.minutes);
      final loggedHrs = mins / 60.0;
      final expectedHrs = b.targetHoursPerWeek * dayFraction;
      final remaining = math.max(0.0, b.targetHoursPerWeek - loggedHrs);
      final state = loggedHrs >= b.targetHoursPerWeek
          ? 'met'
          : (loggedHrs >= expectedHrs * 1.05
              ? 'ahead'
              : (loggedHrs >= expectedHrs * 0.85 ? 'on_track' : 'behind'));
      return BudgetStatus(
        budget: b,
        loggedHours: loggedHrs,
        expectedByTodayHours: expectedHrs,
        remainingHours: remaining,
        paceState: state,
      );
    }).toList();
  }

  static ExamPacerReport computeExamPacer({
    required String examTitle,
    required DateTime targetDate,
    required List<SyllabusTopic> topics,
    required List<FlashCard> flashcards,
    DateTime? nowOverride,
  }) {
    final now = nowOverride ?? DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final examDay = DateTime(targetDate.year, targetDate.month, targetDate.day);
    final daysRem = math.max(1, examDay.difference(today).inDays);

    var green = 0;
    var amber = 0;
    var redOrNone = 0;
    double weightedSum = 0;
    for (final t in topics) {
      final c = t.latestConfidence;
      if (c == 'green') {
        green++;
        weightedSum += 1.0;
      } else if (c == 'amber') {
        amber++;
        weightedSum += 0.55;
      } else if (c == 'red') {
        redOrNone++;
        weightedSum += 0.15;
      } else {
        redOrNone++;
      }
    }
    final readiness = topics.isEmpty ? 0.0 : (weightedSum / topics.length) * 100.0;
    final dueCards = flashcards.where((c) => c.isDue(now: now)).length;
    final topicsToMaster = redOrNone + (amber * 0.5).ceil();
    final reqTopicsPerDay = topicsToMaster / daysRem;
    final reqCardsPerDay = math.max(dueCards, flashcards.length) / daysRem;
    // Estimate 45m per weak topic + 0.5m per flashcard
    final recHours = ((reqTopicsPerDay * 0.75) + (reqCardsPerDay * 0.01)).clamp(0.5, 10.0);

    return ExamPacerReport(
      examTitle: examTitle,
      daysRemaining: daysRem,
      totalTopics: topics.length,
      greenTopics: green,
      amberTopics: amber,
      redOrUntouchedTopics: redOrNone,
      dueFlashcards: dueCards,
      readinessPct: readiness,
      requiredTopicsPerDay: reqTopicsPerDay,
      requiredCardsPerDay: reqCardsPerDay,
      recommendedDailyHours: recHours,
    );
  }

  /// Convenience helper to pick the nearest upcoming Countdown or default 14d target.
  static (String, DateTime) defaultExamTarget(List<TempoCountdown> countdowns, {DateTime? nowOverride}) {
    final now = nowOverride ?? DateTime.now();
    final upcoming = countdowns.where((c) => c.daysRemaining(now: now) >= 0).toList()
      ..sort((a, b) => a.targetDate.compareTo(b.targetDate));
    if (upcoming.isNotEmpty) {
      return (upcoming.first.title, upcoming.first.targetDate);
    }
    return ('Upcoming Major Exam', now.add(const Duration(days: 14)));
  }
}

// ============================================================================
// 7. Master UltraOsStore (Budgets, MIT Sprint Board, Custom Playlists)
// ============================================================================

class UltraOsStore extends ChangeNotifier {
  UltraOsStore._();
  static final UltraOsStore instance = UltraOsStore._();

  static const _budgetsKey = 'tempo_v7_weekly_budgets';
  static const _mitIdsKey = 'tempo_v7_mit_task_ids';
  static const _wipLimitKey = 'tempo_v7_mit_wip_limit';
  static const _customPlaylistsKey = 'tempo_v7_custom_playlists';

  List<CategoryBudget> budgets = const [
    CategoryBudget(id: 'b-study', category: 'study', targetHoursPerWeek: 14.0),
    CategoryBudget(id: 'b-focus', category: 'focus', targetHoursPerWeek: 10.0),
    CategoryBudget(id: 'b-work', category: 'work', targetHoursPerWeek: 12.0),
    CategoryBudget(id: 'b-personal', category: 'personal', targetHoursPerWeek: 4.0),
  ];

  List<String> mitTaskIds = [];
  int wipLimit = 3;
  List<FocusPlaylist> customPlaylists = [];
  bool _loaded = false;

  List<FocusPlaylist> get allPlaylists => [...UniverseStore.builtInPlaylists, ...customPlaylists];

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    await reloadFromPrefs();
  }

  Future<void> reloadFromPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final bRaw = prefs.getString(_budgetsKey);
      if (bRaw != null) {
        budgets = (jsonDecode(bRaw) as List)
            .whereType<Map>()
            .map((m) => CategoryBudget.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }
      mitTaskIds = prefs.getStringList(_mitIdsKey) ?? [];
      wipLimit = (prefs.getInt(_wipLimitKey) ?? 3).clamp(1, 7);
      final plRaw = prefs.getString(_customPlaylistsKey);
      if (plRaw != null) {
        customPlaylists = (jsonDecode(plRaw) as List).whereType<Map>().map((m) {
          final map = Map<String, dynamic>.from(m);
          final steps = ((map['steps'] as List?) ?? const [])
              .whereType<Map>()
              .map((sm) => PlaylistStep.fromJson(Map<String, dynamic>.from(sm)))
              .toList();
          return FocusPlaylist(
            id: (map['id'] ?? _uuid.v4()).toString(),
            name: (map['name'] ?? 'Custom Routine').toString(),
            steps: steps,
            builtIn: false,
          );
        }).toList();
      }
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _saveJson(String key, Object value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, jsonEncode(value));
    } catch (_) {}
  }

  // --- Weekly Budgets ---
  Future<void> upsertBudget(String category, double hours) async {
    final norm = category.trim().toLowerCase();
    if (norm.isEmpty) return;
    final clamped = hours.clamp(0.5, 100.0);
    final idx = budgets.indexWhere((b) => b.category.toLowerCase() == norm);
    if (idx >= 0) {
      final next = [...budgets];
      next[idx] = next[idx].copyWith(targetHoursPerWeek: clamped);
      budgets = next;
    } else {
      budgets = [...budgets, CategoryBudget(id: _uuid.v4(), category: norm, targetHoursPerWeek: clamped)];
    }
    notifyListeners();
    await _saveJson(_budgetsKey, budgets.map((b) => b.toJson()).toList());
  }

  Future<void> deleteBudget(String id) async {
    budgets = budgets.where((b) => b.id != id).toList();
    notifyListeners();
    await _saveJson(_budgetsKey, budgets.map((b) => b.toJson()).toList());
  }

  // --- Daily MIT Sprint Board ---
  bool isMit(String taskId) => mitTaskIds.contains(taskId);

  Future<void> toggleMit(String taskId) async {
    if (mitTaskIds.contains(taskId)) {
      mitTaskIds = mitTaskIds.where((id) => id != taskId).toList();
    } else {
      mitTaskIds = [...mitTaskIds, taskId];
    }
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_mitIdsKey, mitTaskIds);
    } catch (_) {}
  }

  Future<void> setWipLimit(int limit) async {
    wipLimit = limit.clamp(1, 7);
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_wipLimitKey, wipLimit);
    } catch (_) {}
  }

  // --- Custom Focus Playlists ---
  Future<void> addCustomPlaylist(String name, List<PlaylistStep> steps) async {
    if (name.trim().isEmpty || steps.isEmpty) return;
    customPlaylists = [
      ...customPlaylists,
      FocusPlaylist(id: _uuid.v4(), name: name.trim(), steps: steps, builtIn: false),
    ];
    notifyListeners();
    await _persistPlaylists();
  }

  Future<void> deleteCustomPlaylist(String id) async {
    customPlaylists = customPlaylists.where((p) => p.id != id).toList();
    notifyListeners();
    await _persistPlaylists();
  }

  Future<void> _persistPlaylists() async {
    final payload = customPlaylists
        .map((p) => {
              'id': p.id,
              'name': p.name,
              'steps': p.steps.map((s) => s.toJson()).toList(),
            })
        .toList();
    await _saveJson(_customPlaylistsKey, payload);
  }
}
