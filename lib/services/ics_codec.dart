import '../models/models.dart';

/// Standards-compliant RFC 5545 iCalendar (.ics) exporter for Tempo events and focus logs.
class TempoIcsCodec {
  static String _escape(String raw) {
    return raw
        .replaceAll('\\', '\\\\')
        .replaceAll('\r\n', r'\n')
        .replaceAll('\n', r'\n')
        .replaceAll('\r', r'\n')
        .replaceAll(',', r'\,')
        .replaceAll(';', r'\;');
  }

  static String _fmtUtc(DateTime dt) {
    final u = dt.toUtc();
    String p2(int n) => n.toString().padLeft(2, '0');
    return '${u.year.toString().padLeft(4, '0')}${p2(u.month)}${p2(u.day)}T${p2(u.hour)}${p2(u.minute)}${p2(u.second)}Z';
  }

  static String _foldLine(String line) {
    if (line.length <= 75) return line;
    final buf = StringBuffer();
    var idx = 0;
    while (idx < line.length) {
      final chunkLen = idx == 0 ? 75 : 74;
      final end = (idx + chunkLen).clamp(0, line.length);
      if (idx > 0) buf.write('\r\n ');
      buf.write(line.substring(idx, end));
      idx = end;
    }
    return buf.toString();
  }

  static void _emit(StringBuffer buf, String line) {
    buf.write(_foldLine(line));
    buf.write('\r\n');
  }

  /// Exports active [events] (and optionally [focusLogs] as completed VEVENTs) to RFC 5545 `.ics`.
  static String exportCalendar({
    required List<TempoEvent> events,
    List<FocusLog> focusLogs = const [],
    bool includeFocusLogs = true,
    String calendarName = 'Tempo Calendar',
  }) {
    final buf = StringBuffer();
    final nowStamp = _fmtUtc(DateTime.now().toUtc());

    _emit(buf, 'BEGIN:VCALENDAR');
    _emit(buf, 'VERSION:2.0');
    _emit(buf, 'PRODID:-//Tempo Calendar//Tempo v4.3.0//EN');
    _emit(buf, 'CALSCALE:GREGORIAN');
    _emit(buf, 'METHOD:PUBLISH');
    _emit(buf, 'X-WR-CALNAME:${_escape(calendarName)}');

    for (final e in events) {
      if (e.deleted) continue;
      _emit(buf, 'BEGIN:VEVENT');
      _emit(buf, 'UID:${_escape(e.id)}@tempo.local');
      _emit(buf, 'DTSTAMP:$nowStamp');
      _emit(buf, 'DTSTART:${_fmtUtc(e.startAt)}');
      _emit(buf, 'DTEND:${_fmtUtc(e.endAt)}');
      _emit(buf, 'SUMMARY:${_escape(e.title)}');
      if (e.category.trim().isNotEmpty) {
        _emit(buf, 'CATEGORIES:${_escape(e.category.trim().toUpperCase())}');
      }
      if (e.location.trim().isNotEmpty) {
        _emit(buf, 'LOCATION:${_escape(e.location.trim())}');
      }
      if (e.notes.trim().isNotEmpty) {
        _emit(buf, 'DESCRIPTION:${_escape(e.notes.trim())}');
      }
      if (e.colorHex != null && e.colorHex!.isNotEmpty) {
        _emit(buf, 'COLOR:${_escape(e.colorHex!)}');
      }
      final rec = e.recurrence.trim().toLowerCase();
      if (rec == 'daily') {
        _emit(buf, 'RRULE:FREQ=DAILY');
      } else if (rec == 'weekly') {
        _emit(buf, 'RRULE:FREQ=WEEKLY');
      }
      _emit(buf, 'LAST-MODIFIED:${_fmtUtc(e.updatedAt)}');
      _emit(buf, 'END:VEVENT');
    }

    if (includeFocusLogs) {
      for (final log in focusLogs) {
        if (log.deleted) continue;
        final endUtc = log.updatedAt.toUtc();
        final startUtc = endUtc.subtract(Duration(minutes: log.minutes.clamp(1, 1440)));
        _emit(buf, 'BEGIN:VEVENT');
        _emit(buf, 'UID:focus-${_escape(log.id)}@tempo.local');
        _emit(buf, 'DTSTAMP:$nowStamp');
        _emit(buf, 'DTSTART:${_fmtUtc(startUtc)}');
        _emit(buf, 'DTEND:${_fmtUtc(endUtc)}');
        _emit(buf, 'SUMMARY:${_escape('[Focus ${log.minutes}m] ${log.title}')}');
        _emit(buf, 'CATEGORIES:FOCUS,${_escape(log.category.trim().toUpperCase())}');
        _emit(buf, 'DESCRIPTION:${_escape('Mode: ${log.mode}, Pomodoros: ${log.pomodoros}')}');
        _emit(buf, 'END:VEVENT');
      }
    }

    _emit(buf, 'END:VCALENDAR');
    return buf.toString();
  }
}
