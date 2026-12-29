final _isoDatePrefixRe = RegExp(r'^(\d{4})-(\d{2})-(\d{2})(?:$|[T\s])');

bool _hasValidCalendarDatePrefix(String s) {
  final m = _isoDatePrefixRe.firstMatch(s);
  if (m == null) return false;
  final y = int.parse(m.group(1)!);
  final mo = int.parse(m.group(2)!);
  final d = int.parse(m.group(3)!);
  if (y < 1970 || y > 2100 || mo < 1 || mo > 12 || d < 1 || d > 31) return false;
  final check = DateTime.utc(y, mo, d);
  return check.year == y && check.month == mo && check.day == d;
}

DateTime _parseRequiredUtc(dynamic raw, String field) {
  if (raw is String) {
    final s = raw.trim();
    if (s.isNotEmpty && _hasValidCalendarDatePrefix(s)) {
      final parsed = DateTime.tryParse(s);
      if (parsed != null) {
        final utc = parsed.toUtc();
        if (utc.year >= 1970 && utc.year <= 2100) return utc;
      }
    }
  }
  throw FormatException('Invalid or out-of-range UTC timestamp for $field');
}

DateTime? _tryParseOptionalUtc(dynamic raw) {
  if (raw == null) return null;
  if (raw is String) {
    final s = raw.trim();
    if (s.isNotEmpty && _hasValidCalendarDatePrefix(s)) {
      final parsed = DateTime.tryParse(s);
      if (parsed != null) {
        final utc = parsed.toUtc();
        if (utc.year >= 1970 && utc.year <= 2100) return utc;
      }
    }
  }
  return null;
}

String _requireId(dynamic raw, String entity) {
  final id = (raw ?? '').toString().trim();
  if (id.isEmpty) throw FormatException('Missing id for $entity');
  return id;
}

DateTime? _tryParseStrictLocalDate(dynamic raw) {
  if (raw is String) {
    final s = raw.trim();
    if (s.length >= 10) {
      final parts = s.substring(0, 10).split('-');
    if (parts.length == 3) {
      final y = int.tryParse(parts[0]);
      final m = int.tryParse(parts[1]);
      final d = int.tryParse(parts[2]);
      if (y != null && m != null && d != null && y >= 1970 && y <= 2100 && m >= 1 && m <= 12 && d >= 1 && d <= 31) {
        final dt = DateTime(y, m, d);
        if (dt.year == y && dt.month == m && dt.day == d) return dt;
      }
    }
    }
  }
  return null;
}

DateTime _parseRequiredLocalDate(dynamic raw, String field) {
  final parsed = _tryParseStrictLocalDate(raw);
  if (parsed == null) {
    throw FormatException('Invalid calendar date for $field');
  }
  return parsed;
}

String formatYmd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

String _formatLocalDate(DateTime d) {
  final l = d.isUtc ? d.toLocal() : d;
  return formatYmd(l);
}

String? _parseNullableYmd(dynamic raw) {
  final dt = _tryParseStrictLocalDate(raw);
  return dt == null ? null : formatYmd(dt);
}

const _validPriorities = {'P1', 'P2', 'P3', 'P4'};
const _validRecurrences = {'none', 'daily', 'weekly'};

class TempoEvent {
  final String id;
  final String title;
  final DateTime startAt;
  final DateTime endAt;
  final String tz;
  final String category;
  final String location;
  final String notes;
  final String recurrence;
  final bool deleted;
  final DateTime updatedAt;

  const TempoEvent({
    required this.id,
    required this.title,
    required this.startAt,
    required this.endAt,
    required this.tz,
    this.category = 'focus',
    this.location = '',
    this.notes = '',
    this.recurrence = 'none',
    this.deleted = false,
    required this.updatedAt,
  });

  double get durationHours =>
      endAt.difference(startAt).inSeconds.clamp(0, 86400 * 366) / 3600.0;

  /// Expands this event into concrete occurrences overlapping [rangeStart, rangeEnd).
  /// Non-recurring events return [this] if overlapping; daily/weekly step by local calendar days.
  List<TempoEvent> expandOccurrences(DateTime rangeStart, DateTime rangeEnd, {int maxCount = 366}) {
    if (deleted) return const [];
    final dur = endAt.difference(startAt);
    final safeDur = dur.isNegative ? Duration.zero : dur;
    final rec = recurrence.trim().toLowerCase();
    if (rec != 'daily' && rec != 'weekly') {
      final s = startAt.toLocal();
      final e = s.add(safeDur);
      if (e.isBefore(rangeStart) || !s.isBefore(rangeEnd)) return const [];
      return [this];
    }

    final stepDays = rec == 'weekly' ? 7 : 1;
    final baseLocal = startAt.toLocal();
    final out = <TempoEvent>[];

    int step = 0;
    if (baseLocal.add(safeDur).isBefore(rangeStart)) {
      final diffDays = DateTime.utc(rangeStart.year, rangeStart.month, rangeStart.day)
          .difference(DateTime.utc(baseLocal.year, baseLocal.month, baseLocal.day))
          .inDays;
      step = (diffDays ~/ stepDays) - 1;
      if (step < 0) step = 0;
    }

    int iterations = 0;
    while (out.length < maxCount) {
      final occStartLocal = DateTime(
        baseLocal.year,
        baseLocal.month,
        baseLocal.day + (step * stepDays),
        baseLocal.hour,
        baseLocal.minute,
        baseLocal.second,
      );
      if (!occStartLocal.isBefore(rangeEnd)) break;
      final occEndLocal = occStartLocal.add(safeDur);
      if (!occEndLocal.isBefore(rangeStart)) {
        out.add(TempoEvent(
          id: id,
          title: title,
          startAt: occStartLocal.toUtc(),
          endAt: occEndLocal.toUtc(),
          tz: tz,
          category: category,
          location: location,
          notes: notes,
          recurrence: recurrence,
          deleted: deleted,
          updatedAt: updatedAt,
        ));
      }
      step++;
      if (++iterations > 4000) break;
    }
    return out;
  }

  TempoEvent copyWith({
    String? title,
    DateTime? startAt,
    DateTime? endAt,
    String? tz,
    String? category,
    String? location,
    String? notes,
    String? recurrence,
    bool? deleted,
    DateTime? updatedAt,
  }) =>
      TempoEvent(
        id: id,
        title: title ?? this.title,
        startAt: startAt ?? this.startAt,
        endAt: endAt ?? this.endAt,
        tz: tz ?? this.tz,
        category: category ?? this.category,
        location: location ?? this.location,
        notes: notes ?? this.notes,
        recurrence: recurrence ?? this.recurrence,
        deleted: deleted ?? this.deleted,
        updatedAt: updatedAt ?? DateTime.now().toUtc(),
      );

  factory TempoEvent.fromJson(Map<String, dynamic> j) {
    final start = _parseRequiredUtc(j['start_at'], 'start_at');
    final end = _parseRequiredUtc(j['end_at'], 'end_at');
    final rawRec = (j['recurrence'] ?? 'none').toString().trim().toLowerCase();
    return TempoEvent(
      id: _requireId(j['id'], 'TempoEvent'),
      title: (j['title'] ?? '').toString(),
      startAt: start,
      endAt: end.isBefore(start) ? start : end,
      tz: (j['tz'] ?? 'UTC').toString(),
      category: (j['category'] ?? 'focus').toString(),
      location: (j['location'] ?? '').toString(),
      notes: (j['notes'] ?? '').toString(),
      recurrence: _validRecurrences.contains(rawRec) ? rawRec : 'none',
      deleted: j['deleted'] == true,
      updatedAt: _tryParseOptionalUtc(j['updated_at']) ?? start,
    );
  }

  Map<String, dynamic> toJson({String? userId}) => {
        'id': id,
        if (userId != null) 'user_id': userId,
        'title': title,
        'start_at': startAt.toUtc().toIso8601String(),
        'end_at': endAt.toUtc().toIso8601String(),
        'tz': tz,
        'category': category,
        'location': location,
        'notes': notes,
        'recurrence': _validRecurrences.contains(recurrence) ? recurrence : 'none',
        'deleted': deleted,
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };
}

class TempoTask {
  final String id;
  final String title;
  final int durationMins;
  final String category;
  final String priority;
  final String recurrence;
  final int streak;
  final String? lastCompletedDate;
  final bool mit;
  final bool done;
  final bool deleted;
  final DateTime createdAt;
  final DateTime updatedAt;

  const TempoTask({
    required this.id,
    required this.title,
    this.durationMins = 30,
    this.category = 'focus',
    this.priority = 'P2',
    this.recurrence = 'none',
    this.streak = 0,
    this.lastCompletedDate,
    this.mit = false,
    this.done = false,
    this.deleted = false,
    required this.createdAt,
    required this.updatedAt,
  });

  TempoTask copyWith({
    String? title,
    int? durationMins,
    String? category,
    String? priority,
    String? recurrence,
    bool? done,
    int? streak,
    String? lastCompletedDate,
    bool clearLastCompletedDate = false,
    bool? mit,
    bool? deleted,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) =>
      TempoTask(
        id: id,
        title: title ?? this.title,
        durationMins: durationMins ?? this.durationMins,
        category: category ?? this.category,
        priority: priority ?? this.priority,
        recurrence: recurrence ?? this.recurrence,
        streak: streak ?? this.streak,
        lastCompletedDate: clearLastCompletedDate ? null : (lastCompletedDate ?? this.lastCompletedDate),
        mit: mit ?? this.mit,
        done: done ?? this.done,
        deleted: deleted ?? this.deleted,
        createdAt: createdAt ?? this.createdAt,
        updatedAt: updatedAt ?? DateTime.now().toUtc(),
      );

  factory TempoTask.fromJson(Map<String, dynamic> j) {
    final upd = _parseRequiredUtc(j['updated_at'], 'updated_at');
    final created = _tryParseOptionalUtc(j['created_at']) ?? upd;
    final rawPrio = (j['priority'] ?? 'P2').toString();
    final rawRec = (j['recurrence'] ?? 'none').toString().trim().toLowerCase();
    return TempoTask(
      id: _requireId(j['id'], 'TempoTask'),
      title: (j['title'] ?? '').toString(),
      durationMins: ((j['duration_mins'] as num?)?.toInt() ?? 30).clamp(1, 1440),
      category: (j['category'] ?? 'focus').toString(),
      priority: _validPriorities.contains(rawPrio) ? rawPrio : 'P2',
      recurrence: _validRecurrences.contains(rawRec) ? rawRec : 'none',
      streak: ((j['streak'] as num?)?.toInt() ?? 0).clamp(0, 100000),
      lastCompletedDate: _parseNullableYmd(j['last_completed_date']),
      mit: j['mit'] == true,
      done: j['done'] == true,
      deleted: j['deleted'] == true,
      createdAt: created,
      updatedAt: upd,
    );
  }

  Map<String, dynamic> toJson({String? userId}) => {
        'id': id,
        if (userId != null) 'user_id': userId,
        'title': title,
        'duration_mins': durationMins.clamp(1, 1440),
        'category': category,
        'priority': _validPriorities.contains(priority) ? priority : 'P2',
        'recurrence': _validRecurrences.contains(recurrence) ? recurrence : 'none',
        'streak': streak.clamp(0, 100000),
        'last_completed_date': lastCompletedDate,
        'mit': mit,
        'done': done,
        'deleted': deleted,
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };
}

class FocusLog {
  final String id;
  final String title;
  final DateTime loggedDate;
  final int minutes;
  final String category;
  final String mode;
  final int pomodoros;
  final bool deleted;
  final DateTime updatedAt;

  const FocusLog({
    required this.id,
    required this.title,
    required this.loggedDate,
    required this.minutes,
    this.category = 'focus',
    this.mode = 'pomodoro',
    this.pomodoros = 0,
    this.deleted = false,
    required this.updatedAt,
  });

  factory FocusLog.fromJson(Map<String, dynamic> j) {
    final logged = _parseRequiredLocalDate(j['logged_date'], 'logged_date');
    return FocusLog(
      id: _requireId(j['id'], 'FocusLog'),
      title: (j['title'] ?? '').toString(),
      loggedDate: logged,
      minutes: ((j['minutes'] as num?)?.toInt() ?? 1).clamp(1, 1440),
      category: (j['category'] ?? 'focus').toString(),
      mode: (j['mode'] ?? 'pomodoro').toString(),
      pomodoros: ((j['pomodoros'] as num?)?.toInt() ?? 0).clamp(0, 1000),
      deleted: j['deleted'] == true,
      updatedAt: _tryParseOptionalUtc(j['updated_at']) ?? logged.toUtc(),
    );
  }

  Map<String, dynamic> toJson({String? userId}) => {
        'id': id,
        if (userId != null) 'user_id': userId,
        'title': title,
        'logged_date': _formatLocalDate(loggedDate),
        'minutes': minutes.clamp(1, 1440),
        'category': category,
        'mode': mode,
        'pomodoros': pomodoros.clamp(0, 1000),
        'deleted': deleted,
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };
}

class ReportConfig {
  final String id;
  final String title;
  final String source;
  final String groupBy;
  final String metric;
  final int rangeDays;
  final bool deleted;
  final bool isBuiltIn;
  final DateTime updatedAt;

  const ReportConfig({
    required this.id,
    required this.title,
    this.source = 'events',
    this.groupBy = 'category',
    this.metric = 'hours',
    this.rangeDays = 7,
    this.deleted = false,
    this.isBuiltIn = false,
    required this.updatedAt,
  });

  factory ReportConfig.fromJson(Map<String, dynamic> j) {
    final rawCfg = j['config'];
    if (j.containsKey('config') && rawCfg is! Map) {
      throw const FormatException('Malformed report config payload');
    }
    final cfg = rawCfg is Map ? Map<String, dynamic>.from(rawCfg) : j;
    return ReportConfig(
      id: _requireId(j['id'], 'ReportConfig'),
      title: (j['title'] ?? 'Custom Report').toString(),
      source: (cfg['source'] ?? 'events').toString(),
      groupBy: (cfg['groupBy'] ?? 'category').toString(),
      metric: (cfg['metric'] ?? 'hours').toString(),
      rangeDays: ((cfg['rangeDays'] as num?)?.toInt() ?? 7).clamp(0, 3650),
      deleted: j['deleted'] == true,
      isBuiltIn: false,
      updatedAt: _tryParseOptionalUtc(j['updated_at']) ?? DateTime.now().toUtc(),
    );
  }

  Map<String, dynamic> toJson({String? userId}) => {
        'id': id,
        if (userId != null) 'user_id': userId,
        'title': title,
        'config': {
          'source': source,
          'groupBy': groupBy,
          'metric': metric,
          'rangeDays': rangeDays.clamp(0, 3650),
        },
        'deleted': deleted,
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };
}

class AiTokenInfo {
  final String id;
  final String label;
  final List<String> scopes;
  final DateTime? expiresAt;
  final bool revoked;
  final DateTime? lastUsedAt;
  final DateTime createdAt;

  const AiTokenInfo({
    required this.id,
    required this.label,
    required this.scopes,
    required this.expiresAt,
    required this.revoked,
    required this.lastUsedAt,
    required this.createdAt,
  });

  bool get isExpired => expiresAt != null && expiresAt!.isBefore(DateTime.now().toUtc());

  factory AiTokenInfo.fromJson(Map<String, dynamic> j) {
    final rawScopes = j['scopes'];
    final scopes = rawScopes is List ? rawScopes.map((e) => e.toString()).toList() : const <String>[];
    return AiTokenInfo(
      id: _requireId(j['id'], 'AiTokenInfo'),
      label: (j['label'] ?? 'AI Token').toString(),
      scopes: scopes,
      expiresAt: _tryParseOptionalUtc(j['expires_at']),
      revoked: j['revoked'] == true,
      lastUsedAt: _tryParseOptionalUtc(j['last_used_at']),
      createdAt: _tryParseOptionalUtc(j['created_at']) ?? DateTime.now().toUtc(),
    );
  }
}
