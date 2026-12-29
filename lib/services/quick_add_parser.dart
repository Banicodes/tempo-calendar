/// Result of parsing a natural-language quick-add string into structured fields.
class ParsedQuickInput {
  final String title;
  final DateTime startLocal;
  final DateTime endLocal;
  final int durationMins;
  final String? category;
  final String? colorHex;
  final String? priority;
  final String? location;
  final String? recurrence;

  const ParsedQuickInput({
    required this.title,
    required this.startLocal,
    required this.endLocal,
    required this.durationMins,
    this.category,
    this.colorHex,
    this.priority,
    this.location,
    this.recurrence,
  });
}

/// 100% offline, deterministic natural-language parser for rapid event & task capture.
///
/// Examples:
/// - "Deep Work tomorrow 4pm 90m #focus #8B5CF6"
/// - "Team Sync fri 10:30am-11:15am @Zoom #meeting"
/// - "Ship release notes 45m !P1 #work"
/// - "Gym daily 7am 1h #personal"
class TempoQuickParser {
  static final _hexColorRe = RegExp(r'(?:^|\s)(#[0-9a-fA-F]{6})(?=\s|$)');
  static final _categoryRe = RegExp(r'(?:^|\s)#([a-zA-Z][a-zA-Z0-9_-]{0,31})(?=\s|$)');
  static final _priorityRe = RegExp(r'(?:^|\s)!?(P[1-4])(?=\s|$)', caseSensitive: false);
  static final _locationRe = RegExp(r'(?:^|\s)@([^\s]{1,64})(?=\s|$)');
  static final _recurrenceRe = RegExp(r'\b(daily|weekly)\b', caseSensitive: false);
  static final _dateWordRe = RegExp(
    r'\b(today|tomorrow|tmrw|mon|monday|tue|tues|tuesday|wed|wednesday|thu|thur|thurs|thursday|fri|friday|sat|saturday|sun|sunday)\b',
    caseSensitive: false,
  );
  static final _timeRangeRe = RegExp(
    r'\b(\d{1,2})(?::(\d{2}))?\s*(am|pm)?\s*[-–]\s*(\d{1,2})(?::(\d{2}))?\s*(am|pm)?\b',
    caseSensitive: false,
  );
  static final _singleTimeRe = RegExp(
    r'\b(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b|\b(?:at\s+)(\d{1,2}):(\d{2})\b',
    caseSensitive: false,
  );
  static final _durationRe = RegExp(
    r'\b(\d+(?:\.\d+)?)\s*(h|hr|hrs|hour|hours|m|min|mins|minute|minutes)\b',
    caseSensitive: false,
  );

  static const _weekdayMap = <String, int>{
    'mon': DateTime.monday,
    'monday': DateTime.monday,
    'tue': DateTime.tuesday,
    'tues': DateTime.tuesday,
    'tuesday': DateTime.tuesday,
    'wed': DateTime.wednesday,
    'wednesday': DateTime.wednesday,
    'thu': DateTime.thursday,
    'thur': DateTime.thursday,
    'thurs': DateTime.thursday,
    'thursday': DateTime.thursday,
    'fri': DateTime.friday,
    'friday': DateTime.friday,
    'sat': DateTime.saturday,
    'saturday': DateTime.saturday,
    'sun': DateTime.sunday,
    'sunday': DateTime.sunday,
  };

  static int? _to24Hour(int hour, String? ampm) {
    if (ampm != null && ampm.isNotEmpty) {
      if (hour < 1 || hour > 12) return null;
      final lower = ampm.toLowerCase();
      if (lower == 'am') return hour == 12 ? 0 : hour;
      return hour == 12 ? 12 : hour + 12;
    }
    if (hour < 0 || hour > 23) return null;
    return hour;
  }

  static ParsedQuickInput parse(
    String input, {
    DateTime? referenceLocal,
    int defaultDurationMins = 60,
  }) {
    final now = referenceLocal ?? DateTime.now();
    var working = input.trim();

    String? colorHex;
    final hexMatch = _hexColorRe.firstMatch(working);
    if (hexMatch != null) {
      colorHex = hexMatch.group(1)!.toUpperCase();
      working = working.replaceRange(hexMatch.start, hexMatch.end, ' ');
    }

    String? category;
    final catMatch = _categoryRe.firstMatch(working);
    if (catMatch != null) {
      category = catMatch.group(1)!.toLowerCase();
      working = working.replaceRange(catMatch.start, catMatch.end, ' ');
    }

    String? priority;
    final prioMatch = _priorityRe.firstMatch(working);
    if (prioMatch != null) {
      priority = prioMatch.group(1)!.toUpperCase();
      working = working.replaceRange(prioMatch.start, prioMatch.end, ' ');
    }

    String? location;
    final locMatch = _locationRe.firstMatch(working);
    if (locMatch != null) {
      location = locMatch.group(1)!.trim();
      working = working.replaceRange(locMatch.start, locMatch.end, ' ');
    }

    String? recurrence;
    final recMatch = _recurrenceRe.firstMatch(working);
    if (recMatch != null) {
      recurrence = recMatch.group(1)!.toLowerCase();
      working = working.replaceRange(recMatch.start, recMatch.end, ' ');
    }

    // Resolve date
    var targetDate = DateTime(now.year, now.month, now.day);
    final dateMatch = _dateWordRe.firstMatch(working);
    if (dateMatch != null) {
      final token = dateMatch.group(1)!.toLowerCase();
      if (token == 'tomorrow' || token == 'tmrw') {
        targetDate = DateTime(now.year, now.month, now.day + 1);
      } else if (token != 'today') {
        final targetWd = _weekdayMap[token];
        if (targetWd != null) {
          var delta = (targetWd - now.weekday) % 7;
          if (delta <= 0) delta += 7;
          targetDate = DateTime(now.year, now.month, now.day + delta);
        }
      }
      working = working.replaceRange(dateMatch.start, dateMatch.end, ' ');
    }

    // Default start: next clean hour from referenceLocal
    var startHour = (now.hour + 1) % 24;
    var startMin = 0;
    int? explicitEndHour;
    int? explicitEndMin;

    // 1. Check explicit time range (e.g. 4pm-5:30pm or 14:00-15:30)
    final rangeMatch = _timeRangeRe.firstMatch(working);
    if (rangeMatch != null) {
      final h1 = int.tryParse(rangeMatch.group(1)!);
      final m1 = int.tryParse(rangeMatch.group(2) ?? '0') ?? 0;
      final ap1 = rangeMatch.group(3);
      final h2 = int.tryParse(rangeMatch.group(4)!);
      final m2 = int.tryParse(rangeMatch.group(5) ?? '0') ?? 0;
      final ap2 = rangeMatch.group(6);
      final effectiveAp1 = ap1 ?? ap2;
      if (h1 != null && h2 != null && m1 < 60 && m2 < 60) {
        final sh = _to24Hour(h1, effectiveAp1);
        final eh = _to24Hour(h2, ap2);
        if (sh != null && eh != null) {
          startHour = sh;
          startMin = m1;
          explicitEndHour = eh;
          explicitEndMin = m2;
          working = working.replaceRange(rangeMatch.start, rangeMatch.end, ' ');
        }
      }
    } else {
      // 2. Check single time (e.g. 4pm, 9:30am, at 14:00)
      final singleMatch = _singleTimeRe.firstMatch(working);
      if (singleMatch != null) {
        if (singleMatch.group(1) != null) {
          final h = int.tryParse(singleMatch.group(1)!);
          final m = int.tryParse(singleMatch.group(2) ?? '0') ?? 0;
          final ap = singleMatch.group(3);
          final sh = h == null ? null : _to24Hour(h, ap);
          if (sh != null && m < 60) {
            startHour = sh;
            startMin = m;
            working = working.replaceRange(singleMatch.start, singleMatch.end, ' ');
          }
        } else if (singleMatch.group(4) != null) {
          final h = int.tryParse(singleMatch.group(4)!);
          final m = int.tryParse(singleMatch.group(5)!);
          if (h != null && m != null && h >= 0 && h <= 23 && m >= 0 && m <= 59) {
            startHour = h;
            startMin = m;
            working = working.replaceRange(singleMatch.start, singleMatch.end, ' ');
          }
        }
      }
    }

    // 3. Parse duration if no explicit end time
    var durationMins = defaultDurationMins.clamp(15, 1440);
    final durMatch = _durationRe.firstMatch(working);
    if (durMatch != null) {
      final rawVal = double.tryParse(durMatch.group(1)!);
      final unit = durMatch.group(2)!.toLowerCase();
      if (rawVal != null && rawVal > 0) {
        final mins = unit.startsWith('h') ? (rawVal * 60).round() : rawVal.round();
        durationMins = mins.clamp(5, 1440);
        working = working.replaceRange(durMatch.start, durMatch.end, ' ');
      }
    }

    final startLocal = DateTime(targetDate.year, targetDate.month, targetDate.day, startHour, startMin);
    late DateTime endLocal;
    if (explicitEndHour != null && explicitEndMin != null) {
      var candidate = DateTime(targetDate.year, targetDate.month, targetDate.day, explicitEndHour, explicitEndMin);
      if (!candidate.isAfter(startLocal)) {
        candidate = candidate.add(const Duration(days: 1));
      }
      endLocal = candidate;
      durationMins = endLocal.difference(startLocal).inMinutes.clamp(5, 1440);
    } else {
      endLocal = startLocal.add(Duration(minutes: durationMins));
    }

    final cleanedTitle = working.replaceAll(RegExp(r'\s+'), ' ').trim();
    return ParsedQuickInput(
      title: cleanedTitle.isEmpty ? input.trim() : cleanedTitle,
      startLocal: startLocal,
      endLocal: endLocal,
      durationMins: durationMins,
      category: category,
      colorHex: colorHex,
      priority: priority,
      location: location,
      recurrence: recurrence,
    );
  }
}
