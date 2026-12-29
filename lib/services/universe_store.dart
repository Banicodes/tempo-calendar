import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../models/models.dart';

const _uuid = Uuid();

// ============================================================================
// 1. YPT 10-Minute Study Grid & Per-Subject Stopwatch
// ============================================================================

class StudySubject {
  final String id;
  final String name;
  final String colorHex;
  final int dailyTargetMins;
  final int accumulatedSecsToday;

  const StudySubject({
    required this.id,
    required this.name,
    this.colorHex = '#6366F1',
    this.dailyTargetMins = 60,
    this.accumulatedSecsToday = 0,
  });

  StudySubject copyWith({
    String? name,
    String? colorHex,
    int? dailyTargetMins,
    int? accumulatedSecsToday,
  }) =>
      StudySubject(
        id: id,
        name: name ?? this.name,
        colorHex: colorHex ?? this.colorHex,
        dailyTargetMins: dailyTargetMins ?? this.dailyTargetMins,
        accumulatedSecsToday: accumulatedSecsToday ?? this.accumulatedSecsToday,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'color_hex': colorHex,
        'daily_target_mins': dailyTargetMins,
        'accumulated_secs': accumulatedSecsToday,
      };

  factory StudySubject.fromJson(Map<String, dynamic> j) => StudySubject(
        id: (j['id'] ?? _uuid.v4()).toString(),
        name: (j['name'] ?? 'Subject').toString(),
        colorHex: (j['color_hex'] ?? '#6366F1').toString(),
        dailyTargetMins: ((j['daily_target_mins'] as num?)?.toInt() ?? 60).clamp(10, 720),
        accumulatedSecsToday: ((j['accumulated_secs'] as num?)?.toInt() ?? 0).clamp(0, 86400),
      );
}

// ============================================================================
// 2. Retrospective Revision Timetable (Confidence-Coded Syllabus Matrix)
// ============================================================================

class RevisionLog {
  final String dateYmd;
  /// 'red' | 'amber' | 'green'
  final String confidence;
  final String method;

  const RevisionLog({
    required this.dateYmd,
    required this.confidence,
    this.method = 'recall',
  });

  Map<String, dynamic> toJson() => {
        'date_ymd': dateYmd,
        'confidence': confidence,
        'method': method,
      };

  factory RevisionLog.fromJson(Map<String, dynamic> j) => RevisionLog(
        dateYmd: (j['date_ymd'] ?? '').toString(),
        confidence: (j['confidence'] ?? 'amber').toString(),
        method: (j['method'] ?? 'recall').toString(),
      );
}

class SyllabusTopic {
  final String id;
  final String course;
  final String title;
  final int weightage; // 1..100
  final List<RevisionLog> logs;

  const SyllabusTopic({
    required this.id,
    required this.course,
    required this.title,
    this.weightage = 10,
    this.logs = const [],
  });

  String get latestConfidence => logs.isEmpty ? 'none' : logs.last.confidence;

  /// Higher score = redder and older (Ali Abdaal retrospective rule).
  double urgencyScore({DateTime? now}) {
    final ref = now ?? DateTime.now();
    final today = DateTime(ref.year, ref.month, ref.day);
    if (logs.isEmpty) return 40.0 + weightage * 0.5;
    final last = logs.last;
    final parts = last.dateYmd.split('-');
    var daysAgo = 1;
    if (parts.length == 3) {
      final dt = DateTime(
        int.tryParse(parts[0]) ?? today.year,
        int.tryParse(parts[1]) ?? today.month,
        int.tryParse(parts[2]) ?? today.day,
      );
      daysAgo = math.max(1, today.difference(dt).inDays + 1);
    }
    final confWeight = switch (last.confidence) {
      'red' => 3.0,
      'amber' => 2.0,
      'green' => 0.8,
      _ => 2.5,
    };
    return confWeight * daysAgo * (1.0 + weightage / 100.0);
  }

  SyllabusTopic copyWith({List<RevisionLog>? logs}) => SyllabusTopic(
        id: id,
        course: course,
        title: title,
        weightage: weightage,
        logs: logs ?? this.logs,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'course': course,
        'title': title,
        'weightage': weightage,
        'logs': logs.map((l) => l.toJson()).toList(),
      };

  factory SyllabusTopic.fromJson(Map<String, dynamic> j) => SyllabusTopic(
        id: (j['id'] ?? _uuid.v4()).toString(),
        course: (j['course'] ?? 'General').toString(),
        title: (j['title'] ?? 'Topic').toString(),
        weightage: ((j['weightage'] as num?)?.toInt() ?? 10).clamp(1, 100),
        logs: ((j['logs'] as List?) ?? const [])
            .whereType<Map>()
            .map((m) => RevisionLog.fromJson(Map<String, dynamic>.from(m)))
            .toList(),
      );
}

// ============================================================================
// 3. Spaced Repetition Flashcard Engine (FSRS-inspired stability/interval)
// ============================================================================

class FlashCard {
  final String id;
  final String deck;
  final String front;
  final String back;
  final double stabilityDays;
  final double difficulty; // 1.0 .. 10.0
  final int reps;
  final int lapses;
  final DateTime dueAt;

  const FlashCard({
    required this.id,
    required this.deck,
    required this.front,
    required this.back,
    this.stabilityDays = 1.0,
    this.difficulty = 5.0,
    this.reps = 0,
    this.lapses = 0,
    required this.dueAt,
  });

  bool isDue({DateTime? now}) => !dueAt.isAfter(now ?? DateTime.now());

  /// Grade: 1=Again, 2=Hard, 3=Good, 4=Easy
  FlashCard reviewed(int grade, {DateTime? now}) {
    final ref = now ?? DateTime.now();
    double nextStab = stabilityDays;
    double nextDiff = difficulty;
    int nextReps = reps;
    int nextLapses = lapses;
    Duration nextWait;

    if (grade <= 1) {
      nextStab = math.max(0.4, stabilityDays * 0.35);
      nextDiff = (difficulty + 0.8).clamp(1.0, 10.0);
      nextLapses += 1;
      nextWait = const Duration(minutes: 10);
    } else if (grade == 2) {
      nextStab = reps == 0 ? 1.0 : math.max(1.0, stabilityDays * 1.25);
      nextDiff = (difficulty + 0.25).clamp(1.0, 10.0);
      nextReps += 1;
      nextWait = Duration(hours: (nextStab * 24).round().clamp(12, 8760));
    } else if (grade == 3) {
      final mult = math.max(1.6, 2.8 - (difficulty - 1.0) * 0.14);
      nextStab = reps == 0 ? 3.0 : (stabilityDays * mult).clamp(1.0, 365.0);
      nextDiff = (difficulty - 0.1).clamp(1.0, 10.0);
      nextReps += 1;
      nextWait = Duration(hours: (nextStab * 24).round().clamp(24, 8760));
    } else {
      final mult = math.max(2.2, 3.6 - (difficulty - 1.0) * 0.15);
      nextStab = reps == 0 ? 6.0 : (stabilityDays * mult).clamp(2.0, 365.0);
      nextDiff = (difficulty - 0.45).clamp(1.0, 10.0);
      nextReps += 1;
      nextWait = Duration(hours: (nextStab * 24).round().clamp(48, 8760));
    }

    return FlashCard(
      id: id,
      deck: deck,
      front: front,
      back: back,
      stabilityDays: nextStab,
      difficulty: nextDiff,
      reps: nextReps,
      lapses: nextLapses,
      dueAt: ref.add(nextWait),
    );
  }

  String previewIntervalLabel(int grade) {
    final sim = reviewed(grade, now: DateTime.now());
    final mins = sim.dueAt.difference(DateTime.now()).inMinutes;
    if (mins < 60) return '${math.max(1, mins)}m';
    final hrs = mins / 60;
    if (hrs < 24) return '${hrs.round()}h';
    return '${(hrs / 24).round()}d';
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'deck': deck,
        'front': front,
        'back': back,
        'stability_days': stabilityDays,
        'difficulty': difficulty,
        'reps': reps,
        'lapses': lapses,
        'due_at': dueAt.toUtc().toIso8601String(),
      };

  factory FlashCard.fromJson(Map<String, dynamic> j) => FlashCard(
        id: (j['id'] ?? _uuid.v4()).toString(),
        deck: (j['deck'] ?? 'General').toString(),
        front: (j['front'] ?? '').toString(),
        back: (j['back'] ?? '').toString(),
        stabilityDays: ((j['stability_days'] as num?)?.toDouble() ?? 1.0).clamp(0.2, 365.0),
        difficulty: ((j['difficulty'] as num?)?.toDouble() ?? 5.0).clamp(1.0, 10.0),
        reps: ((j['reps'] as num?)?.toInt() ?? 0).clamp(0, 10000),
        lapses: ((j['lapses'] as num?)?.toInt() ?? 0).clamp(0, 10000),
        dueAt: DateTime.tryParse((j['due_at'] ?? '').toString())?.toLocal() ?? DateTime.now(),
      );
}

// ============================================================================
// 4. Interstitial Journaling Stream (Logseq / Obsidian Daily Notes)
// ============================================================================

class JournalEntry {
  final String id;
  final String dateYmd;
  final String timeHm;
  final String text;
  /// 'transition' | 'insight' | 'mistake' | 'distraction' | 'win'
  final String kind;
  final List<String> tags;

  const JournalEntry({
    required this.id,
    required this.dateYmd,
    required this.timeHm,
    required this.text,
    this.kind = 'transition',
    this.tags = const [],
  });

  static List<String> extractTags(String input) {
    final matches = RegExp(r'#([A-Za-z0-9_-]+)').allMatches(input);
    return matches.map((m) => m.group(1)!.toLowerCase()).toSet().toList();
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'date_ymd': dateYmd,
        'time_hm': timeHm,
        'text': text,
        'kind': kind,
        'tags': tags,
      };

  factory JournalEntry.fromJson(Map<String, dynamic> j) => JournalEntry(
        id: (j['id'] ?? _uuid.v4()).toString(),
        dateYmd: (j['date_ymd'] ?? formatYmd(DateTime.now())).toString(),
        timeHm: (j['time_hm'] ?? '09:00').toString(),
        text: (j['text'] ?? '').toString(),
        kind: (j['kind'] ?? 'transition').toString(),
        tags: ((j['tags'] as List?) ?? const []).map((e) => e.toString()).toList(),
      );
}

// ============================================================================
// 5. Queued Focus Playlists (Llama Life / Routinery)
// ============================================================================

class PlaylistStep {
  final String id;
  final String title;
  final int durationMinutes;
  final bool isBreak;

  const PlaylistStep({
    required this.id,
    required this.title,
    required this.durationMinutes,
    this.isBreak = false,
  });

  PlaylistStep copyWith({int? durationMinutes}) => PlaylistStep(
        id: id,
        title: title,
        durationMinutes: durationMinutes ?? this.durationMinutes,
        isBreak: isBreak,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'duration_minutes': durationMinutes,
        'is_break': isBreak,
      };

  factory PlaylistStep.fromJson(Map<String, dynamic> j) => PlaylistStep(
        id: (j['id'] ?? _uuid.v4()).toString(),
        title: (j['title'] ?? 'Step').toString(),
        durationMinutes: ((j['duration_minutes'] as num?)?.toInt() ?? 25).clamp(1, 240),
        isBreak: j['is_break'] == true,
      );
}

class FocusPlaylist {
  final String id;
  final String name;
  final List<PlaylistStep> steps;
  final bool builtIn;

  const FocusPlaylist({
    required this.id,
    required this.name,
    required this.steps,
    this.builtIn = false,
  });

  int get totalMinutes => steps.fold<int>(0, (a, s) => a + s.durationMinutes);
}

// ============================================================================
// 6. World Clock Timezones & Golden Overlap Finder
// ============================================================================

class WorldClockZone {
  final String id;
  final String label;
  final String city;
  final int utcOffsetMinutes; // Supports +330 for IST, +345 for NPT, -300 for EST

  const WorldClockZone({
    required this.id,
    required this.label,
    required this.city,
    required this.utcOffsetMinutes,
  });

  DateTime convertUtc(DateTime utcTime) => utcTime.toUtc().add(Duration(minutes: utcOffsetMinutes));

  String get offsetBadge {
    final sign = utcOffsetMinutes >= 0 ? '+' : '-';
    final absM = utcOffsetMinutes.abs();
    final h = absM ~/ 60;
    final m = absM % 60;
    return m == 0 ? 'UTC$sign$h' : 'UTC$sign$h:${m.toString().padLeft(2, '0')}';
  }

  /// 1.0 = Core working hours (9..18), 0.5 = Shoulder (7..9 or 18..21), 0.0 = Sleep
  double hourScore(int localHour) {
    if (localHour >= 9 && localHour < 18) return 1.0;
    if ((localHour >= 7 && localHour < 9) || (localHour >= 18 && localHour < 21)) return 0.5;
    return 0.0;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'city': city,
        'utc_offset_mins': utcOffsetMinutes,
      };

  factory WorldClockZone.fromJson(Map<String, dynamic> j) => WorldClockZone(
        id: (j['id'] ?? _uuid.v4()).toString(),
        label: (j['label'] ?? 'UTC').toString(),
        city: (j['city'] ?? 'UTC').toString(),
        utcOffsetMinutes: ((j['utc_offset_mins'] as num?)?.toInt() ?? 0).clamp(-720, 840),
      );
}

// ============================================================================
// 7. Real-Life XP Reward Shop, Streak Shields & People Cadence Tracker
// ============================================================================

class RewardItem {
  final String id;
  final String title;
  final String emoji;
  final int costXp;
  final int timesClaimed;

  const RewardItem({
    required this.id,
    required this.title,
    required this.emoji,
    required this.costXp,
    this.timesClaimed = 0,
  });

  RewardItem copyWith({int? timesClaimed}) => RewardItem(
        id: id,
        title: title,
        emoji: emoji,
        costXp: costXp,
        timesClaimed: timesClaimed ?? this.timesClaimed,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'emoji': emoji,
        'cost_xp': costXp,
        'times_claimed': timesClaimed,
      };

  factory RewardItem.fromJson(Map<String, dynamic> j) => RewardItem(
        id: (j['id'] ?? _uuid.v4()).toString(),
        title: (j['title'] ?? 'Reward').toString(),
        emoji: (j['emoji'] ?? '🎁').toString(),
        costXp: ((j['cost_xp'] as num?)?.toInt() ?? 200).clamp(10, 50000),
        timesClaimed: ((j['times_claimed'] as num?)?.toInt() ?? 0).clamp(0, 10000),
      );
}

class ContactCadence {
  final String id;
  final String name;
  final int cadenceDays;
  final String lastContactYmd;
  final String note;

  const ContactCadence({
    required this.id,
    required this.name,
    this.cadenceDays = 14,
    required this.lastContactYmd,
    this.note = '',
  });

  int daysSinceContact({DateTime? now}) {
    final ref = now ?? DateTime.now();
    final today = DateTime(ref.year, ref.month, ref.day);
    final parts = lastContactYmd.split('-');
    if (parts.length != 3) return 0;
    final dt = DateTime(
      int.tryParse(parts[0]) ?? today.year,
      int.tryParse(parts[1]) ?? today.month,
      int.tryParse(parts[2]) ?? today.day,
    );
    return math.max(0, today.difference(dt).inDays);
  }

  int daysOverdue({DateTime? now}) => daysSinceContact(now: now) - cadenceDays;

  ContactCadence copyWith({String? lastContactYmd}) => ContactCadence(
        id: id,
        name: name,
        cadenceDays: cadenceDays,
        lastContactYmd: lastContactYmd ?? this.lastContactYmd,
        note: note,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'cadence_days': cadenceDays,
        'last_contact_ymd': lastContactYmd,
        'note': note,
      };

  factory ContactCadence.fromJson(Map<String, dynamic> j) => ContactCadence(
        id: (j['id'] ?? _uuid.v4()).toString(),
        name: (j['name'] ?? 'Friend').toString(),
        cadenceDays: ((j['cadence_days'] as num?)?.toInt() ?? 14).clamp(1, 365),
        lastContactYmd: (j['last_contact_ymd'] ?? formatYmd(DateTime.now())).toString(),
        note: (j['note'] ?? '').toString(),
      );
}

// ============================================================================
// 8. Pure-Dart Engines: Focus Pulse, Fragmentation Audit, Trophies & Spiciness
// ============================================================================

class FocusPulseReport {
  final double pulseScore; // 0..100
  final double avgSessionMins;
  final double compositeScore;
  final String grade; // A+ .. D or '—'
  final int totalFocusMins;

  const FocusPulseReport({
    required this.pulseScore,
    required this.avgSessionMins,
    required this.compositeScore,
    required this.grade,
    required this.totalFocusMins,
  });
}

class FragmentationReport {
  final int deepBlocksCount; // contiguous gaps >= 120m
  final int deepFocusMins;
  final int fragmentedMins;
  final double fragmentationRatio; // 0..1
  final int meetingTransitions;
  final int estimatedSwitchCostMins;

  const FragmentationReport({
    required this.deepBlocksCount,
    required this.deepFocusMins,
    required this.fragmentedMins,
    required this.fragmentationRatio,
    required this.meetingTransitions,
    required this.estimatedSwitchCostMins,
  });
}

class TrophyBadge {
  final String id;
  final String title;
  final String subtitle;
  final String emoji;
  final int current;
  final int target;
  bool get unlocked => current >= target;
  double get progress => target > 0 ? (current / target).clamp(0.0, 1.0) : 0.0;

  const TrophyBadge({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.emoji,
    required this.current,
    required this.target,
  });
}

class UniverseEngines {
  UniverseEngines._();

  /// RescueTime / Rize-inspired weighted Focus Pulse & Deep Work Grade.
  static FocusPulseReport computeFocusPulse(List<FocusLog> logs, {int days = 7, DateTime? nowOverride}) {
    final now = nowOverride ?? DateTime.now();
    final cutoff = DateTime(now.year, now.month, now.day).subtract(Duration(days: days - 1));
    final recent = logs.where((l) => !l.deleted && !l.loggedDate.isBefore(cutoff)).toList();
    if (recent.isEmpty) {
      return const FocusPulseReport(
        pulseScore: 0,
        avgSessionMins: 0,
        compositeScore: 0,
        grade: '—',
        totalFocusMins: 0,
      );
    }

    double weightedSum = 0;
    int totalMins = 0;
    for (final l in recent) {
      final cat = l.category.toLowerCase();
      final w = (cat == 'focus' || cat == 'study' || cat == 'deep_work')
          ? 100.0
          : (cat == 'work' || cat == 'class' ? 80.0 : (cat == 'personal' ? 60.0 : 75.0));
      weightedSum += l.minutes * w;
      totalMins += l.minutes;
    }

    final pulse = totalMins > 0 ? weightedSum / totalMins : 0.0;
    final avgSess = totalMins / recent.length;
    final depthScore = math.min(100.0, (avgSess / 45.0) * 100.0);
    final composite = 0.70 * pulse + 0.30 * depthScore;

    final grade = composite >= 92
        ? 'A+'
        : composite >= 85
            ? 'A'
            : composite >= 78
                ? 'B+'
                : composite >= 70
                    ? 'B'
                    : composite >= 55
                        ? 'C'
                        : 'D';

    return FocusPulseReport(
      pulseScore: pulse,
      avgSessionMins: avgSess,
      compositeScore: composite,
      grade: grade,
      totalFocusMins: totalMins,
    );
  }

  /// Clockwise / Gloria Mark Calendar Fragmentation Diagnostic for a given day.
  static FragmentationReport computeFragmentation({
    required DateTime day,
    required List<TempoEvent> events,
    int workStartHour = 9,
    int workEndHour = 18,
  }) {
    final dayStart = DateTime(day.year, day.month, day.day);
    final dayEnd = dayStart.add(const Duration(days: 1));
    final winStart = DateTime(day.year, day.month, day.day, workStartHour, 0);
    final winEnd = DateTime(day.year, day.month, day.day, workEndHour, 0);

    final busy = <(DateTime, DateTime)>[];
    for (final ev in events) {
      if (ev.deleted || ev.isAllDay) continue;
      final lower = ev.title.toLowerCase();
      if (lower.contains('deep work') || lower.contains('focus')) continue;
      for (final occ in ev.expandOccurrences(dayStart, dayEnd)) {
        var s = occ.startAt.toLocal();
        var e = occ.endAt.toLocal();
        if (e.isBefore(winStart) || !s.isBefore(winEnd)) continue;
        if (s.isBefore(winStart)) s = winStart;
        if (e.isAfter(winEnd)) e = winEnd;
        busy.add((s, e));
      }
    }
    busy.sort((a, b) => a.$1.compareTo(b.$1));

    final merged = <(DateTime, DateTime)>[];
    for (final b in busy) {
      if (merged.isEmpty || b.$1.isAfter(merged.last.$2)) {
        merged.add(b);
      } else {
        final prev = merged.removeLast();
        merged.add((prev.$1, b.$2.isAfter(prev.$2) ? b.$2 : prev.$2));
      }
    }

    var deepBlocks = 0;
    var deepMins = 0;
    var fragMins = 0;
    var cursor = winStart;
    for (final b in merged) {
      final gap = b.$1.difference(cursor).inMinutes;
      if (gap >= 120) {
        deepBlocks++;
        deepMins += gap;
      } else if (gap >= 15) {
        fragMins += gap;
      }
      if (b.$2.isAfter(cursor)) cursor = b.$2;
    }
    final tail = winEnd.difference(cursor).inMinutes;
    if (tail >= 120) {
      deepBlocks++;
      deepMins += tail;
    } else if (tail >= 15) {
      fragMins += tail;
    }

    final openTotal = deepMins + fragMins;
    final ratio = openTotal > 0 ? fragMins / openTotal : 0.0;
    final transitions = merged.length;
    return FragmentationReport(
      deepBlocksCount: deepBlocks,
      deepFocusMins: deepMins,
      fragmentedMins: fragMins,
      fragmentationRatio: ratio,
      meetingTransitions: transitions,
      estimatedSwitchCostMins: transitions * 15,
    );
  }

  /// Goblin Tools-inspired offline Spiciness Task Breaker (1..5 chilis).
  static List<String> breakDownTaskOffline(String title, int spiciness) {
    final s = spiciness.clamp(1, 5);
    final t = title.trim().toLowerCase();
    List<String> pool;

    if (t.contains('study') || t.contains('exam') || t.contains('read') || t.contains('chapter') || t.contains('note')) {
      pool = [
        'Clear desk & open only the required textbook/PDF',
        'Skim headings and write 3 key questions to answer',
        'Read one focused section (15m timer) without phone',
        'Close book and write a 3-bullet active recall summary',
        'Solve 2 practice problems or past-year questions',
        'Log weak points in Retrospective Syllabus Matrix',
        'Take a 5m water & stretch break',
      ];
    } else if (t.contains('code') || t.contains('bug') || t.contains('lab') || t.contains('build') || t.contains('app')) {
      pool = [
        'Pull latest repo & open the target file',
        'Write a 1-sentence definition of "done" for this ticket',
        'Reproduce the issue or write 1 failing test case',
        'Implement the smallest working vertical slice',
        'Run linter and unit tests locally',
        'Clean up edge cases & commit with a clear message',
      ];
    } else if (t.contains('write') || t.contains('essay') || t.contains('report') || t.contains('email')) {
      pool = [
        'Open blank doc and write a messy 3-bullet outline',
        'Draft the opening 2 sentences without editing',
        'Fill in the core body points (ugly first draft)',
        'Add concrete data/examples or citations',
        'Do one fast proofread pass & hit send/export',
      ];
    } else if (t.contains('clean') || t.contains('room') || t.contains('desk')) {
      pool = [
        'Grab a trash bag and clear obvious wrappers/trash',
        'Move dishes/mugs to the sink',
        'Put clothes into laundry basket or closet',
        'Stack books/cables neatly on desk',
        'Wipe surface and do a 60-second final scan',
      ];
    } else {
      pool = [
        'Define what "finished" looks like in 1 short sentence',
        'Open the exact tab, tool, or document needed',
        'Commit to just 2 minutes on the very first sub-action',
        'Complete the core 80% pass without perfectionism',
        'Review, check off, and log your win',
      ];
    }

    final count = switch (s) {
      1 => 2,
      2 => 3,
      3 => 4,
      4 => 5,
      _ => pool.length,
    };
    return pool.take(math.min(count, pool.length)).toList();
  }

  /// Evaluates permanent multi-tier Achievement Trophies live from real data.
  static List<TrophyBadge> evaluateTrophies({
    required List<FocusLog> logs,
    required List<TempoTask> tasks,
    required int healthyTrees,
    required int journalCount,
    required int flashcardsReviewed,
  }) {
    final totalFocusMins = logs.where((l) => !l.deleted).fold<int>(0, (a, l) => a + l.minutes);
    final doneTasks = tasks.where((t) => !t.deleted && t.done).length;
    return [
      TrophyBadge(
        id: 'first_seed',
        title: 'First Sprout',
        subtitle: 'Grow 1 healthy Focus Forest tree',
        emoji: '🌱',
        current: healthyTrees,
        target: 1,
      ),
      TrophyBadge(
        id: 'grove_keeper',
        title: 'Grove Keeper',
        subtitle: 'Grow 15 healthy trees in your forest',
        emoji: '🌲',
        current: healthyTrees,
        target: 15,
      ),
      TrophyBadge(
        id: 'deep_diver',
        title: 'Deep Work Diver',
        subtitle: 'Log 10 hours (600m) of total focus',
        emoji: '⚡',
        current: totalFocusMins,
        target: 600,
      ),
      TrophyBadge(
        id: 'task_slayer',
        title: 'Momentum Builder',
        subtitle: 'Complete 20 tasks across Tempo',
        emoji: '✅',
        current: doneTasks,
        target: 20,
      ),
      TrophyBadge(
        id: 'mindful_scribe',
        title: 'Interstitial Scribe',
        subtitle: 'Capture 10 mid-day journal notes',
        emoji: '📓',
        current: journalCount,
        target: 10,
      ),
      TrophyBadge(
        id: 'memory_master',
        title: 'Memory Architect',
        subtitle: 'Review 25 spaced-repetition flashcards',
        emoji: '🧠',
        current: flashcardsReviewed,
        target: 25,
      ),
    ];
  }
}

// ============================================================================
// 9. Master UniverseStore (Zero-SQL SharedPreferences JSON)
// ============================================================================

class UniverseStore extends ChangeNotifier {
  UniverseStore._();
  static final UniverseStore instance = UniverseStore._();

  static const _subjectsKey = 'tempo_v6_ypt_subjects';
  static const _gridKey = 'tempo_v6_ypt_grid';
  static const _syllabusKey = 'tempo_v6_syllabus';
  static const _cardsKey = 'tempo_v6_flashcards';
  static const _journalKey = 'tempo_v6_journal';
  static const _zonesKey = 'tempo_v6_world_zones';
  static const _rewardsKey = 'tempo_v6_rewards';
  static const _spentXpKey = 'tempo_v6_spent_xp';
  static const _shieldsKey = 'tempo_v6_shields';
  static const _pauseModeKey = 'tempo_v6_pause_mode';
  static const _contactsKey = 'tempo_v6_contacts';

  List<StudySubject> subjects = [
    const StudySubject(id: 'sub-cs', name: 'Core CS / Algo', colorHex: '#6366F1', dailyTargetMins: 120),
    const StudySubject(id: 'sub-math', name: 'Math / Quant', colorHex: '#10B981', dailyTargetMins: 90),
    const StudySubject(id: 'sub-proj', name: 'Projects / Code', colorHex: '#F59E0B', dailyTargetMins: 90),
  ];

  /// Map of "YYYY-MM-DD|HH:M0" -> subjectId (for 10-minute YPT grid)
  Map<String, String> studyGridCells = {};
  String? activeStopwatchSubjectId;
  int? stopwatchStartedAtMs;

  List<SyllabusTopic> syllabusTopics = [];
  List<FlashCard> flashcards = [];
  List<JournalEntry> journalEntries = [];

  List<WorldClockZone> worldZones = const [
    WorldClockZone(id: 'z-ist', label: 'IST', city: 'New Delhi / Hyderabad', utcOffsetMinutes: 330),
    WorldClockZone(id: 'z-nyc', label: 'EST', city: 'New York', utcOffsetMinutes: -300),
    WorldClockZone(id: 'z-lon', label: 'GMT', city: 'London', utcOffsetMinutes: 0),
    WorldClockZone(id: 'z-tyo', label: 'JST', city: 'Tokyo', utcOffsetMinutes: 540),
  ];

  List<RewardItem> rewards = const [
    RewardItem(id: 'rw-coffee', title: 'Fancy Iced Coffee', emoji: '☕', costXp: 200),
    RewardItem(id: 'rw-game', title: '30m Guilt-Free Gaming', emoji: '🎮', costXp: 150),
    RewardItem(id: 'rw-movie', title: 'Late-Night Movie / Show', emoji: '🎬', costXp: 400),
    RewardItem(id: 'rw-treat', title: 'Favorite Dessert Treat', emoji: '🍨', costXp: 300),
  ];
  int spentXp = 0;

  int streakShields = 1;
  bool pauseModeActive = false;

  List<ContactCadence> contacts = [];

  static const List<FocusPlaylist> builtInPlaylists = [
    FocusPlaylist(
      id: 'pl-deep-sprint',
      name: 'Deep Work Sprint (90m)',
      builtIn: true,
      steps: [
        PlaylistStep(id: 's1', title: 'Clear Desk & Brain Dump', durationMinutes: 5),
        PlaylistStep(id: 's2', title: 'Core Deep Work Block 1', durationMinutes: 45),
        PlaylistStep(id: 's3', title: 'Hydrate & Eye Rest', durationMinutes: 10, isBreak: true),
        PlaylistStep(id: 's4', title: 'Core Deep Work Block 2', durationMinutes: 30),
      ],
    ),
    FocusPlaylist(
      id: 'pl-exam-cram',
      name: 'Active Recall Exam Cycle (75m)',
      builtIn: true,
      steps: [
        PlaylistStep(id: 'e1', title: 'Flashcards Warmup', durationMinutes: 15),
        PlaylistStep(id: 'e2', title: 'Timed Past-Year Problems', durationMinutes: 40),
        PlaylistStep(id: 'e3', title: 'Walk & Stretch', durationMinutes: 5, isBreak: true),
        PlaylistStep(id: 'e4', title: 'Log Mistakes in Syllabus', durationMinutes: 15),
      ],
    ),
    FocusPlaylist(
      id: 'pl-adhd-launch',
      name: '5-Minute Momentum Starter (35m)',
      builtIn: true,
      steps: [
        PlaylistStep(id: 'a1', title: 'Tiny 5m Starter Step', durationMinutes: 5),
        PlaylistStep(id: 'a2', title: 'Main Momentum Sprint', durationMinutes: 25),
        PlaylistStep(id: 'a3', title: 'Celebrate & Reset', durationMinutes: 5, isBreak: true),
      ],
    ),
  ];

  bool _loaded = false;

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final subRaw = prefs.getString(_subjectsKey);
      if (subRaw != null) {
        subjects = (jsonDecode(subRaw) as List)
            .whereType<Map>()
            .map((m) => StudySubject.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }
      final gRaw = prefs.getString(_gridKey);
      if (gRaw != null) {
        studyGridCells = Map<String, String>.from(jsonDecode(gRaw) as Map);
      }
      final sylRaw = prefs.getString(_syllabusKey);
      if (sylRaw != null) {
        syllabusTopics = (jsonDecode(sylRaw) as List)
            .whereType<Map>()
            .map((m) => SyllabusTopic.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }
      final cRaw = prefs.getString(_cardsKey);
      if (cRaw != null) {
        flashcards = (jsonDecode(cRaw) as List)
            .whereType<Map>()
            .map((m) => FlashCard.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }
      final jRaw = prefs.getString(_journalKey);
      if (jRaw != null) {
        journalEntries = (jsonDecode(jRaw) as List)
            .whereType<Map>()
            .map((m) => JournalEntry.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }
      final zRaw = prefs.getString(_zonesKey);
      if (zRaw != null) {
        worldZones = (jsonDecode(zRaw) as List)
            .whereType<Map>()
            .map((m) => WorldClockZone.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }
      final rRaw = prefs.getString(_rewardsKey);
      if (rRaw != null) {
        rewards = (jsonDecode(rRaw) as List)
            .whereType<Map>()
            .map((m) => RewardItem.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }
      spentXp = (prefs.getInt(_spentXpKey) ?? 0).clamp(0, 9999999);
      streakShields = (prefs.getInt(_shieldsKey) ?? 1).clamp(0, 2);
      pauseModeActive = prefs.getBool(_pauseModeKey) == true;
      final pRaw = prefs.getString(_contactsKey);
      if (pRaw != null) {
        contacts = (jsonDecode(pRaw) as List)
            .whereType<Map>()
            .map((m) => ContactCadence.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _saveJson(String key, Object data) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, jsonEncode(data));
    } catch (_) {}
  }

  // --- YPT Subjects & 10-min Grid ---
  Future<void> addSubject(String name, String colorHex, {int dailyTargetMins = 60}) async {
    subjects = [
      ...subjects,
      StudySubject(id: _uuid.v4(), name: name.trim(), colorHex: colorHex, dailyTargetMins: dailyTargetMins),
    ];
    notifyListeners();
    await _saveJson(_subjectsKey, subjects.map((s) => s.toJson()).toList());
  }

  int currentSubjectElapsedSecs(StudySubject sub) {
    var total = sub.accumulatedSecsToday;
    if (activeStopwatchSubjectId == sub.id && stopwatchStartedAtMs != null) {
      final delta = ((DateTime.now().millisecondsSinceEpoch - stopwatchStartedAtMs!) / 1000).floor();
      if (delta > 0) total += delta;
    }
    return total;
  }

  Future<void> toggleSubjectStopwatch(String subjectId) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    // Pause currently running subject first
    if (activeStopwatchSubjectId != null && stopwatchStartedAtMs != null) {
      final prevId = activeStopwatchSubjectId!;
      final delta = math.max(0, ((nowMs - stopwatchStartedAtMs!) / 1000).floor());
      subjects = subjects
          .map((s) => s.id == prevId ? s.copyWith(accumulatedSecsToday: s.accumulatedSecsToday + delta) : s)
          .toList();
      // Paint current 10-min slot
      final now = DateTime.now();
      final slotMin = (now.minute ~/ 10) * 10;
      final cellKey = '${formatYmd(now)}|${now.hour.toString().padLeft(2, '0')}:${slotMin.toString().padLeft(2, '0')}';
      studyGridCells = {...studyGridCells, cellKey: prevId};
      await _saveJson(_gridKey, studyGridCells);
      await _saveJson(_subjectsKey, subjects.map((s) => s.toJson()).toList());

      if (prevId == subjectId) {
        activeStopwatchSubjectId = null;
        stopwatchStartedAtMs = null;
        notifyListeners();
        return;
      }
    }
    activeStopwatchSubjectId = subjectId;
    stopwatchStartedAtMs = nowMs;
    notifyListeners();
  }

  Future<void> toggleGridCell(String cellKey, String subjectId) async {
    final next = {...studyGridCells};
    if (next[cellKey] == subjectId) {
      next.remove(cellKey);
    } else {
      next[cellKey] = subjectId;
    }
    studyGridCells = next;
    notifyListeners();
    await _saveJson(_gridKey, studyGridCells);
  }

  // --- Retrospective Syllabus ---
  Future<void> addSyllabusTopic(String course, String title, {int weightage = 15}) async {
    syllabusTopics = [
      SyllabusTopic(id: _uuid.v4(), course: course.trim(), title: title.trim(), weightage: weightage),
      ...syllabusTopics,
    ];
    notifyListeners();
    await _saveJson(_syllabusKey, syllabusTopics.map((t) => t.toJson()).toList());
  }

  Future<void> logSyllabusReview(String topicId, String confidence) async {
    final ymd = formatYmd(DateTime.now());
    syllabusTopics = syllabusTopics.map((t) {
      if (t.id != topicId) return t;
      return t.copyWith(logs: [...t.logs, RevisionLog(dateYmd: ymd, confidence: confidence)]);
    }).toList();
    notifyListeners();
    await _saveJson(_syllabusKey, syllabusTopics.map((t) => t.toJson()).toList());
  }

  Future<void> deleteSyllabusTopic(String id) async {
    syllabusTopics = syllabusTopics.where((t) => t.id != id).toList();
    notifyListeners();
    await _saveJson(_syllabusKey, syllabusTopics.map((t) => t.toJson()).toList());
  }

  // --- Flashcards ---
  Future<void> addFlashcard(String deck, String front, String back) async {
    flashcards = [
      FlashCard(
        id: _uuid.v4(),
        deck: deck.trim().isEmpty ? 'General' : deck.trim(),
        front: front.trim(),
        back: back.trim(),
        dueAt: DateTime.now(),
      ),
      ...flashcards,
    ];
    notifyListeners();
    await _saveJson(_cardsKey, flashcards.map((c) => c.toJson()).toList());
  }

  Future<void> reviewFlashcard(String cardId, int grade) async {
    flashcards = flashcards.map((c) => c.id == cardId ? c.reviewed(grade) : c).toList();
    notifyListeners();
    await _saveJson(_cardsKey, flashcards.map((c) => c.toJson()).toList());
  }

  Future<void> deleteFlashcard(String cardId) async {
    flashcards = flashcards.where((c) => c.id != cardId).toList();
    notifyListeners();
    await _saveJson(_cardsKey, flashcards.map((c) => c.toJson()).toList());
  }

  Future<void> paintCurrentSlotIfSubjectExists() async {
    if (subjects.isEmpty) return;
    final now = DateTime.now();
    final slotMin = (now.minute ~/ 10) * 10;
    final cellKey = '${formatYmd(now)}|${now.hour.toString().padLeft(2, '0')}:${slotMin.toString().padLeft(2, '0')}';
    studyGridCells = {...studyGridCells, cellKey: subjects.first.id};
    notifyListeners();
    await _saveJson(_gridKey, studyGridCells);
  }

  int get totalFlashcardReviews => flashcards.fold<int>(0, (a, c) => a + c.reps + c.lapses);

  // --- Interstitial Journal ---
  Future<void> addJournalEntry(String text, {String kind = 'transition'}) async {
    final now = DateTime.now();
    final entry = JournalEntry(
      id: _uuid.v4(),
      dateYmd: formatYmd(now),
      timeHm: '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}',
      text: text.trim(),
      kind: kind,
      tags: JournalEntry.extractTags(text),
    );
    journalEntries = [entry, ...journalEntries];
    if (journalEntries.length > 300) journalEntries = journalEntries.sublist(0, 300);
    notifyListeners();
    await _saveJson(_journalKey, journalEntries.map((e) => e.toJson()).toList());
  }

  Future<void> deleteJournalEntry(String id) async {
    journalEntries = journalEntries.where((e) => e.id != id).toList();
    notifyListeners();
    await _saveJson(_journalKey, journalEntries.map((e) => e.toJson()).toList());
  }

  // --- World Zones ---
  Future<void> addWorldZone(WorldClockZone zone) async {
    if (worldZones.any((z) => z.label == zone.label)) return;
    worldZones = [...worldZones, zone];
    notifyListeners();
    await _saveJson(_zonesKey, worldZones.map((z) => z.toJson()).toList());
  }

  Future<void> removeWorldZone(String id) async {
    if (worldZones.length <= 1) return;
    worldZones = worldZones.where((z) => z.id != id).toList();
    notifyListeners();
    await _saveJson(_zonesKey, worldZones.map((z) => z.toJson()).toList());
  }

  // --- XP Reward Shop & Streak Shields ---
  Future<void> addReward(String title, String emoji, int costXp) async {
    rewards = [
      ...rewards,
      RewardItem(id: _uuid.v4(), title: title.trim(), emoji: emoji, costXp: costXp.clamp(10, 50000)),
    ];
    notifyListeners();
    await _saveJson(_rewardsKey, rewards.map((r) => r.toJson()).toList());
  }

  Future<bool> claimReward(String rewardId, int totalEarnedXp) async {
    final available = totalEarnedXp - spentXp;
    final target = rewards.where((r) => r.id == rewardId).firstOrNull;
    if (target == null || available < target.costXp) return false;
    spentXp += target.costXp;
    rewards = rewards.map((r) => r.id == rewardId ? r.copyWith(timesClaimed: r.timesClaimed + 1) : r).toList();
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_spentXpKey, spentXp);
      await _saveJson(_rewardsKey, rewards.map((r) => r.toJson()).toList());
    } catch (_) {}
    return true;
  }

  Future<bool> buyStreakShield(int totalEarnedXp) async {
    const cost = 150;
    if (streakShields >= 2 || (totalEarnedXp - spentXp) < cost) return false;
    spentXp += cost;
    streakShields += 1;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_spentXpKey, spentXp);
      await prefs.setInt(_shieldsKey, streakShields);
    } catch (_) {}
    return true;
  }

  Future<void> setPauseMode(bool active) async {
    pauseModeActive = active;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_pauseModeKey, pauseModeActive);
    } catch (_) {}
  }

  // --- People Cadence Tracker ---
  Future<void> addContact(String name, {int cadenceDays = 14, String note = ''}) async {
    contacts = [
      ...contacts,
      ContactCadence(
        id: _uuid.v4(),
        name: name.trim(),
        cadenceDays: cadenceDays,
        lastContactYmd: formatYmd(DateTime.now()),
        note: note.trim(),
      ),
    ];
    notifyListeners();
    await _saveJson(_contactsKey, contacts.map((c) => c.toJson()).toList());
  }

  Future<void> logContactToday(String id) async {
    final ymd = formatYmd(DateTime.now());
    contacts = contacts.map((c) => c.id == id ? c.copyWith(lastContactYmd: ymd) : c).toList();
    notifyListeners();
    await _saveJson(_contactsKey, contacts.map((c) => c.toJson()).toList());
  }

  Future<void> deleteContact(String id) async {
    contacts = contacts.where((c) => c.id != id).toList();
    notifyListeners();
    await _saveJson(_contactsKey, contacts.map((c) => c.toJson()).toList());
  }
}
