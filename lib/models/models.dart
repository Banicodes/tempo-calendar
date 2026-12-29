DateTime _parseUtc(dynamic raw) {
  if (raw is String && raw.isNotEmpty) {
    return DateTime.tryParse(raw)?.toUtc() ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
  }
  return DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
}

DateTime _parseLocalDate(dynamic raw) {
  if (raw is String && raw.length >= 10) {
    final parts = raw.substring(0, 10).split('-');
    if (parts.length == 3) {
      final y = int.tryParse(parts[0]);
      final m = int.tryParse(parts[1]);
      final d = int.tryParse(parts[2]);
      if (y != null && m != null && d != null) return DateTime(y, m, d);
    }
  }
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day);
}

String _formatLocalDate(DateTime d) {
  final l = d.toLocal();
  return '${l.year.toString().padLeft(4, '0')}-${l.month.toString().padLeft(2, '0')}-${l.day.toString().padLeft(2, '0')}';
}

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
      endAt.difference(startAt).inSeconds.clamp(0, 86400 * 7) / 3600.0;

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
        updatedAt: DateTime.now().toUtc(),
      );

  factory TempoEvent.fromJson(Map<String, dynamic> j) => TempoEvent(
        id: (j['id'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        startAt: _parseUtc(j['start_at']),
        endAt: _parseUtc(j['end_at']),
        tz: (j['tz'] ?? 'UTC').toString(),
        category: (j['category'] ?? 'focus').toString(),
        location: (j['location'] ?? '').toString(),
        notes: (j['notes'] ?? '').toString(),
        recurrence: (j['recurrence'] ?? 'none').toString(),
        deleted: j['deleted'] == true,
        updatedAt: _parseUtc(j['updated_at']),
      );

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
        'recurrence': recurrence,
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
  final bool mit;
  final bool done;
  final bool deleted;
  final DateTime updatedAt;

  const TempoTask({
    required this.id,
    required this.title,
    this.durationMins = 30,
    this.category = 'focus',
    this.priority = 'P2',
    this.recurrence = 'none',
    this.streak = 0,
    this.mit = false,
    this.done = false,
    this.deleted = false,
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
    bool? mit,
    bool? deleted,
  }) =>
      TempoTask(
        id: id,
        title: title ?? this.title,
        durationMins: durationMins ?? this.durationMins,
        category: category ?? this.category,
        priority: priority ?? this.priority,
        recurrence: recurrence ?? this.recurrence,
        streak: streak ?? this.streak,
        mit: mit ?? this.mit,
        done: done ?? this.done,
        deleted: deleted ?? this.deleted,
        updatedAt: DateTime.now().toUtc(),
      );

  factory TempoTask.fromJson(Map<String, dynamic> j) => TempoTask(
        id: (j['id'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        durationMins: ((j['duration_mins'] as num?)?.toInt() ?? 30).clamp(1, 1440),
        category: (j['category'] ?? 'focus').toString(),
        priority: (j['priority'] ?? 'P2').toString(),
        recurrence: (j['recurrence'] ?? 'none').toString(),
        streak: ((j['streak'] as num?)?.toInt() ?? 0).clamp(0, 100000),
        mit: j['mit'] == true,
        done: j['done'] == true,
        deleted: j['deleted'] == true,
        updatedAt: _parseUtc(j['updated_at']),
      );

  Map<String, dynamic> toJson({String? userId}) => {
        'id': id,
        if (userId != null) 'user_id': userId,
        'title': title,
        'duration_mins': durationMins.clamp(1, 1440),
        'category': category,
        'priority': priority,
        'recurrence': recurrence,
        'streak': streak < 0 ? 0 : streak,
        'mit': mit,
        'done': done,
        'deleted': deleted,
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

  factory FocusLog.fromJson(Map<String, dynamic> j) => FocusLog(
        id: (j['id'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        loggedDate: _parseLocalDate(j['logged_date']),
        minutes: ((j['minutes'] as num?)?.toInt() ?? 1).clamp(1, 1440),
        category: (j['category'] ?? 'focus').toString(),
        mode: (j['mode'] ?? 'pomodoro').toString(),
        pomodoros: ((j['pomodoros'] as num?)?.toInt() ?? 0).clamp(0, 1000),
        deleted: j['deleted'] == true,
        updatedAt: _parseUtc(j['updated_at']),
      );

  Map<String, dynamic> toJson({String? userId}) => {
        'id': id,
        if (userId != null) 'user_id': userId,
        'title': title,
        'logged_date': _formatLocalDate(loggedDate),
        'minutes': minutes.clamp(1, 1440),
        'category': category,
        'mode': mode,
        'pomodoros': pomodoros < 0 ? 0 : pomodoros,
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
    final cfg = j['config'] is Map<String, dynamic> ? j['config'] as Map<String, dynamic> : j;
    return ReportConfig(
      id: (j['id'] ?? '').toString(),
      title: (j['title'] ?? 'Custom Report').toString(),
      source: (cfg['source'] ?? 'events').toString(),
      groupBy: (cfg['groupBy'] ?? 'category').toString(),
      metric: (cfg['metric'] ?? 'hours').toString(),
      rangeDays: ((cfg['rangeDays'] as num?)?.toInt() ?? 7).clamp(0, 3650),
      deleted: j['deleted'] == true,
      isBuiltIn: false,
      updatedAt: _parseUtc(j['updated_at']),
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
          'rangeDays': rangeDays,
        },
        'deleted': deleted,
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };
}
