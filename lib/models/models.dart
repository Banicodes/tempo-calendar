final _isoDatePrefixRe = RegExp(r'^(\d{4})-(\d{2})-(\d{2})(?:$|[T\s])');
final _strictColorHexRe = RegExp(r'^#[0-9A-Fa-f]{6}$');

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

String? normalizeColorHex(dynamic raw) {
  if (raw == null) return null;
  final s = raw.toString().trim();
  if (s.isEmpty) return null;
  if (!_strictColorHexRe.hasMatch(s)) return null;
  return s.toUpperCase();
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
const _validRecurrences = {'none', 'daily', 'weekdays', 'weekly', 'monthly'};
const _validReminderModes = {'notification', 'alarm'};

class TempoEvent {
  final String id;
  final String title;
  final DateTime startAt;
  final DateTime endAt;
  final String tz;
  final String category;
  final String? colorHex;
  /// Minutes before start to fire reminder/alarm (default 30 like Google Calendar; null = off).
  final int? reminderMins;
  /// 'notification' or 'alarm' (high-priority full-screen alarm alert).
  final String reminderMode;
  final bool isAllDay;
  final bool completed;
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
    this.colorHex,
    this.reminderMins = 30,
    this.reminderMode = 'notification',
    this.isAllDay = false,
    this.completed = false,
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
    if (rec != 'daily' && rec != 'weekdays' && rec != 'weekly' && rec != 'monthly') {
      final s = startAt.toLocal();
      final e = s.add(safeDur);
      if (e.isBefore(rangeStart) || !s.isBefore(rangeEnd)) return const [];
      return [this];
    }

    final baseLocal = startAt.toLocal();
    final out = <TempoEvent>[];

    if (rec == 'monthly') {
      int monthOffset = 0;
      if (baseLocal.add(safeDur).isBefore(rangeStart)) {
        monthOffset = ((rangeStart.year - baseLocal.year) * 12 + (rangeStart.month - baseLocal.month)) - 1;
        if (monthOffset < 0) monthOffset = 0;
      }
      int iterations = 0;
      while (out.length < maxCount && iterations < 500) {
        iterations++;
        final targetMonthStart = DateTime(baseLocal.year, baseLocal.month + monthOffset, 1);
        final lastDayOfMonth = DateTime(targetMonthStart.year, targetMonthStart.month + 1, 0).day;
        final clampedDay = baseLocal.day.clamp(1, lastDayOfMonth);
        final occStartLocal = DateTime(
          targetMonthStart.year,
          targetMonthStart.month,
          clampedDay,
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
            colorHex: colorHex,
            reminderMins: reminderMins,
            reminderMode: reminderMode,
            isAllDay: isAllDay,
            completed: completed,
            location: location,
            notes: notes,
            recurrence: recurrence,
            deleted: deleted,
            updatedAt: updatedAt,
          ));
        }
        monthOffset++;
      }
      return out;
    }

    final stepDays = rec == 'weekly' ? 7 : 1;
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
      final isWeekend = occStartLocal.weekday == DateTime.saturday || occStartLocal.weekday == DateTime.sunday;
      if (rec != 'weekdays' || !isWeekend) {
        final occEndLocal = occStartLocal.add(safeDur);
        if (!occEndLocal.isBefore(rangeStart)) {
          out.add(TempoEvent(
            id: id,
            title: title,
            startAt: occStartLocal.toUtc(),
            endAt: occEndLocal.toUtc(),
            tz: tz,
            category: category,
            colorHex: colorHex,
            reminderMins: reminderMins,
            reminderMode: reminderMode,
            isAllDay: isAllDay,
            completed: completed,
            location: location,
            notes: notes,
            recurrence: recurrence,
            deleted: deleted,
            updatedAt: updatedAt,
          ));
        }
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
    String? colorHex,
    bool clearColorHex = false,
    int? reminderMins,
    bool clearReminder = false,
    String? reminderMode,
    bool? isAllDay,
    bool? completed,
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
        colorHex: clearColorHex ? null : (colorHex != null ? normalizeColorHex(colorHex) : this.colorHex),
        reminderMins: clearReminder ? null : (reminderMins != null ? reminderMins.clamp(0, 10080) : this.reminderMins),
        reminderMode: reminderMode != null && _validReminderModes.contains(reminderMode) ? reminderMode : this.reminderMode,
        isAllDay: isAllDay ?? this.isAllDay,
        completed: completed ?? this.completed,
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
      colorHex: normalizeColorHex(j['color_hex']),
      reminderMins: j.containsKey('reminder_mins')
          ? (j['reminder_mins'] == null ? null : ((j['reminder_mins'] as num?)?.toInt() ?? 30).clamp(0, 10080))
          : 30,
      reminderMode: _validReminderModes.contains((j['reminder_mode'] ?? 'notification').toString())
          ? (j['reminder_mode'] ?? 'notification').toString()
          : 'notification',
      isAllDay: j['is_all_day'] == true,
      completed: j['completed'] == true,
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
        if (colorHex != null) 'color_hex': colorHex,
        'reminder_mins': reminderMins,
        'reminder_mode': _validReminderModes.contains(reminderMode) ? reminderMode : 'notification',
        'is_all_day': isAllDay,
        'completed': completed,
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
  final String notes;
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
    this.notes = '',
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
    String? notes,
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
        notes: notes ?? this.notes,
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
      notes: (j['notes'] ?? '').toString(),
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
        'notes': notes,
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

  FocusLog copyWith({
    String? id,
    String? title,
    DateTime? loggedDate,
    int? minutes,
    String? category,
    String? mode,
    int? pomodoros,
    bool? deleted,
    DateTime? updatedAt,
  }) =>
      FocusLog(
        id: id ?? this.id,
        title: title ?? this.title,
        loggedDate: loggedDate ?? this.loggedDate,
        minutes: minutes ?? this.minutes,
        category: category ?? this.category,
        mode: mode ?? this.mode,
        pomodoros: pomodoros ?? this.pomodoros,
        deleted: deleted ?? this.deleted,
        updatedAt: updatedAt ?? this.updatedAt,
      );
}

class ReportConfig {
  final String id;
  final String title;
  /// `events` | `tasks` | `focus_logs` | `combined`
  final String source;
  /// `category` | `weekday` | `title` | `date` | `source` | `priority` | `status` | `mode`
  final String groupBy;
  /// `hours` | `minutes` | `count`
  final String metric;
  final int rangeDays;
  /// `past` | `upcoming` | `custom` | `all`
  final String rangeMode;
  /// `YYYY-MM-DD` inclusive start date when `rangeMode == 'custom'`
  final String? startDate;
  /// `YYYY-MM-DD` inclusive end date when `rangeMode == 'custom'`
  final String? endDate;
  /// `bar` | `pie` | `summary` | `list`
  final String chartType;
  /// Comma-separated keywords/course codes matched against title, notes, and location
  final String titleQuery;
  /// Optional category IDs filter (empty = all)
  final List<String> categories;
  /// Optional priority filter e.g. ['P1','P2'] (empty = all)
  final List<String> priorities;
  /// `all` | `open` | `done`
  final String statusFilter;
  /// Optional custom accent hex `#RRGGBB`
  final String? colorHex;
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
    this.rangeMode = 'past',
    this.startDate,
    this.endDate,
    this.chartType = 'bar',
    this.titleQuery = '',
    this.categories = const [],
    this.priorities = const [],
    this.statusFilter = 'all',
    this.colorHex,
    this.deleted = false,
    this.isBuiltIn = false,
    required this.updatedAt,
  });

  String get effectiveRangeMode {
    final m = rangeMode.trim().toLowerCase();
    if (m == 'upcoming' || m == 'custom' || m == 'all') return m;
    return rangeDays <= 0 ? 'all' : 'past';
  }

  ReportConfig copyWith({
    String? id,
    String? title,
    String? source,
    String? groupBy,
    String? metric,
    int? rangeDays,
    String? rangeMode,
    String? startDate,
    bool clearStartDate = false,
    String? endDate,
    bool clearEndDate = false,
    String? chartType,
    String? titleQuery,
    List<String>? categories,
    List<String>? priorities,
    String? statusFilter,
    String? colorHex,
    bool clearColorHex = false,
    bool? deleted,
    bool? isBuiltIn,
    DateTime? updatedAt,
  }) =>
      ReportConfig(
        id: id ?? this.id,
        title: title ?? this.title,
        source: source ?? this.source,
        groupBy: groupBy ?? this.groupBy,
        metric: metric ?? this.metric,
        rangeDays: rangeDays ?? this.rangeDays,
        rangeMode: rangeMode ?? this.rangeMode,
        startDate: clearStartDate ? null : (startDate ?? this.startDate),
        endDate: clearEndDate ? null : (endDate ?? this.endDate),
        chartType: chartType ?? this.chartType,
        titleQuery: titleQuery ?? this.titleQuery,
        categories: categories ?? this.categories,
        priorities: priorities ?? this.priorities,
        statusFilter: statusFilter ?? this.statusFilter,
        colorHex: clearColorHex ? null : (colorHex ?? this.colorHex),
        deleted: deleted ?? this.deleted,
        isBuiltIn: isBuiltIn ?? this.isBuiltIn,
        updatedAt: updatedAt ?? this.updatedAt,
      );

  static List<String> _strList(dynamic raw) {
    if (raw is! List) return const [];
    return raw.map((e) => e.toString().trim()).where((s) => s.isNotEmpty).toList();
  }

  factory ReportConfig.fromJson(Map<String, dynamic> j) {
    final rawCfg = j['config'];
    if (j.containsKey('config') && rawCfg is! Map) {
      throw const FormatException('Malformed report config payload');
    }
    final cfg = rawCfg is Map ? Map<String, dynamic>.from(rawCfg) : j;
    final days = ((cfg['rangeDays'] as num?)?.toInt() ?? 7).clamp(0, 3650);
    final rawMode = (cfg['rangeMode'] ?? (days == 0 ? 'all' : 'past')).toString();
    return ReportConfig(
      id: _requireId(j['id'], 'ReportConfig'),
      title: (j['title'] ?? 'Custom Report').toString(),
      source: (cfg['source'] ?? 'events').toString(),
      groupBy: (cfg['groupBy'] ?? 'category').toString(),
      metric: (cfg['metric'] ?? 'hours').toString(),
      rangeDays: days,
      rangeMode: rawMode,
      startDate: (cfg['startDate'] as String?)?.trim().isEmpty == true ? null : cfg['startDate'] as String?,
      endDate: (cfg['endDate'] as String?)?.trim().isEmpty == true ? null : cfg['endDate'] as String?,
      chartType: (cfg['chartType'] ?? 'bar').toString(),
      titleQuery: (cfg['titleQuery'] ?? '').toString(),
      categories: _strList(cfg['categories']),
      priorities: _strList(cfg['priorities']),
      statusFilter: (cfg['statusFilter'] ?? 'all').toString(),
      colorHex: normalizeColorHex(cfg['colorHex'] as String?),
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
          'rangeMode': effectiveRangeMode,
          if (startDate != null && startDate!.isNotEmpty) 'startDate': startDate,
          if (endDate != null && endDate!.isNotEmpty) 'endDate': endDate,
          'chartType': chartType,
          if (titleQuery.trim().isNotEmpty) 'titleQuery': titleQuery.trim(),
          if (categories.isNotEmpty) 'categories': categories,
          if (priorities.isNotEmpty) 'priorities': priorities,
          if (statusFilter != 'all') 'statusFilter': statusFilter,
          if (colorHex != null && colorHex!.isNotEmpty) 'colorHex': colorHex,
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
