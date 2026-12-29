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
      endAt.difference(startAt).inMinutes.clamp(0, 1440) / 60.0;

  factory TempoEvent.fromJson(Map<String, dynamic> j) => TempoEvent(
        id: j['id'] as String,
        title: (j['title'] ?? '') as String,
        startAt: DateTime.parse(j['start_at'] as String).toUtc(),
        endAt: DateTime.parse(j['end_at'] as String).toUtc(),
        tz: (j['tz'] ?? 'UTC') as String,
        category: (j['category'] ?? 'focus') as String,
        location: (j['location'] ?? '') as String,
        notes: (j['notes'] ?? '') as String,
        recurrence: (j['recurrence'] ?? 'none') as String,
        deleted: (j['deleted'] ?? false) as bool,
        updatedAt: j['updated_at'] != null
            ? DateTime.parse(j['updated_at'] as String).toUtc()
            : DateTime.now().toUtc(),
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

  TempoTask copyWith({bool? done, int? streak, bool? mit, bool? deleted}) =>
      TempoTask(
        id: id,
        title: title,
        durationMins: durationMins,
        category: category,
        priority: priority,
        recurrence: recurrence,
        streak: streak ?? this.streak,
        mit: mit ?? this.mit,
        done: done ?? this.done,
        deleted: deleted ?? this.deleted,
        updatedAt: DateTime.now().toUtc(),
      );

  factory TempoTask.fromJson(Map<String, dynamic> j) => TempoTask(
        id: j['id'] as String,
        title: (j['title'] ?? '') as String,
        durationMins: (j['duration_mins'] ?? 30) as int,
        category: (j['category'] ?? 'focus') as String,
        priority: (j['priority'] ?? 'P2') as String,
        recurrence: (j['recurrence'] ?? 'none') as String,
        streak: (j['streak'] ?? 0) as int,
        mit: (j['mit'] ?? false) as bool,
        done: (j['done'] ?? false) as bool,
        deleted: (j['deleted'] ?? false) as bool,
        updatedAt: j['updated_at'] != null
            ? DateTime.parse(j['updated_at'] as String).toUtc()
            : DateTime.now().toUtc(),
      );

  Map<String, dynamic> toJson({String? userId}) => {
        'id': id,
        if (userId != null) 'user_id': userId,
        'title': title,
        'duration_mins': durationMins,
        'category': category,
        'priority': priority,
        'recurrence': recurrence,
        'streak': streak,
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

  const FocusLog({
    required this.id,
    required this.title,
    required this.loggedDate,
    required this.minutes,
    this.category = 'focus',
    this.mode = 'pomodoro',
    this.pomodoros = 0,
    this.deleted = false,
  });

  factory FocusLog.fromJson(Map<String, dynamic> j) => FocusLog(
        id: j['id'] as String,
        title: (j['title'] ?? '') as String,
        loggedDate: DateTime.parse(j['logged_date'] as String),
        minutes: (j['minutes'] ?? 0) as int,
        category: (j['category'] ?? 'focus') as String,
        mode: (j['mode'] ?? 'pomodoro') as String,
        pomodoros: (j['pomodoros'] ?? 0) as int,
        deleted: (j['deleted'] ?? false) as bool,
      );

  Map<String, dynamic> toJson({String? userId}) => {
        'id': id,
        if (userId != null) 'user_id': userId,
        'title': title,
        'logged_date': loggedDate.toIso8601String().substring(0, 10),
        'minutes': minutes,
        'category': category,
        'mode': mode,
        'pomodoros': pomodoros,
        'deleted': deleted,
      };
}

class ReportConfig {
  final String id;
  final String title;
  final String source;
  final String groupBy;
  final String metric;
  final int rangeDays;

  const ReportConfig({
    required this.id,
    required this.title,
    this.source = 'events',
    this.groupBy = 'category',
    this.metric = 'hours',
    this.rangeDays = 7,
  });

  factory ReportConfig.fromJson(Map<String, dynamic> j) {
    final cfg = (j['config'] as Map<String, dynamic>?) ?? j;
    return ReportConfig(
      id: j['id'] as String,
      title: (j['title'] ?? 'Custom Report') as String,
      source: (cfg['source'] ?? 'events') as String,
      groupBy: (cfg['groupBy'] ?? 'category') as String,
      metric: (cfg['metric'] ?? 'hours') as String,
      rangeDays: (cfg['rangeDays'] ?? 7) as int,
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
      };
}
