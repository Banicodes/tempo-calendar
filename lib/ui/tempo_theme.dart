import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/models.dart';

/// User-customizable calendar category with an arbitrary RGB color.
class TempoCategory {
  final String id;
  final String label;
  final int colorValue;

  const TempoCategory({
    required this.id,
    required this.label,
    required this.colorValue,
  });

  Color get color => Color(colorValue);

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'color': colorValue,
      };

  factory TempoCategory.fromJson(Map<String, dynamic> json) {
    final rawId = (json['id'] as String? ?? '').trim().toLowerCase();
    final rawLabel = (json['label'] as String? ?? rawId).trim();
    final rawColor = json['color'];
    final colorInt = rawColor is int ? (0xFF000000 | (rawColor & 0x00FFFFFF)) : 0xFF4F46E5;
    return TempoCategory(
      id: rawId.isEmpty ? 'custom' : rawId,
      label: rawLabel.isEmpty ? 'Custom' : rawLabel,
      colorValue: colorInt,
    );
  }
}

/// Persisted store for user-defined categories, preset colors, and per-event color overrides.
/// Scoped per account (`userId`) so signing out / switching accounts never leaks color overrides.
class TempoColorStore extends ChangeNotifier {
  TempoColorStore._();
  static final TempoColorStore instance = TempoColorStore._();

  static const _catsPrefsPrefix = 'tempo_categories_v4';
  static const _eventColorsPrefsPrefix = 'tempo_event_colors_v4';
  static final _strictHexRe = RegExp(r'^#?([0-9A-Fa-f]{3}|[0-9A-Fa-f]{6})$');

  static const List<TempoCategory> defaultPresets = [
    TempoCategory(id: 'focus', label: 'Focus', colorValue: 0xFF8B5CF6),
    TempoCategory(id: 'work', label: 'Work', colorValue: 0xFF0EA5E9),
    TempoCategory(id: 'study', label: 'Study', colorValue: 0xFF4F46E5),
    TempoCategory(id: 'meeting', label: 'Meeting', colorValue: 0xFFF59E0B),
    TempoCategory(id: 'personal', label: 'Personal', colorValue: 0xFF10B981),
  ];

  String _scopeKey = 'local';
  List<TempoCategory> _categories = List<TempoCategory>.from(defaultPresets);
  Map<String, int> _eventColors = {};
  bool _loaded = false;

  /// Optional cloud sync hooks wired by [AuthSyncService] for `tempo_categories`.
  Future<void> Function(TempoCategory cat)? onCloudUpsertCategory;
  Future<void> Function(String id)? onCloudDeleteCategory;
  Future<void> Function(List<TempoCategory> presets, List<String> deletedIds)? onCloudResetCategories;

  List<TempoCategory> get categories => List.unmodifiable(_categories);
  Map<String, int> get eventColors => Map.unmodifiable(_eventColors);
  bool get isLoaded => _loaded;
  String get scopeKey => _scopeKey;

  String get _catsPrefsKey => _scopeKey == 'local' ? _catsPrefsPrefix : '${_catsPrefsPrefix}_$_scopeKey';
  String get _eventColorsPrefsKey =>
      _scopeKey == 'local' ? _eventColorsPrefsPrefix : '${_eventColorsPrefsPrefix}_$_scopeKey';

  /// Loads saved categories and event color overrides from SharedPreferences for [userId].
  Future<void> load({bool force = false, String? userId}) async {
    final nextScope = (userId == null || userId.trim().isEmpty) ? 'local' : userId.trim();
    if (_loaded && !force && nextScope == _scopeKey) return;
    _scopeKey = nextScope;
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawCats = prefs.getString(_catsPrefsKey);
      if (rawCats != null && rawCats.isNotEmpty) {
        final decoded = jsonDecode(rawCats);
        if (decoded is List) {
          final parsed = <TempoCategory>[];
          final seen = <String>{};
          for (final item in decoded) {
            if (item is Map<String, dynamic>) {
              final cat = TempoCategory.fromJson(item);
              if (seen.add(cat.id)) parsed.add(cat);
            }
          }
          _categories = parsed;
        }
      } else {
        _categories = List<TempoCategory>.from(defaultPresets);
      }

      final rawEv = prefs.getString(_eventColorsPrefsKey);
      if (rawEv != null && rawEv.isNotEmpty) {
        final decoded = jsonDecode(rawEv);
        if (decoded is Map) {
          _eventColors = {
            for (final entry in decoded.entries)
              if (entry.key is String && entry.value is int)
                entry.key as String: 0xFF000000 | ((entry.value as int) & 0x00FFFFFF),
          };
        }
      } else {
        _eventColors = {};
      }
    } catch (_) {
      _categories = List<TempoCategory>.from(defaultPresets);
      _eventColors = {};
    }
    _loaded = true;
    notifyListeners();
  }

  /// Resets in-memory state for unit tests.
  void resetInMemoryForTest() {
    _scopeKey = 'local';
    _categories = List<TempoCategory>.from(defaultPresets);
    _eventColors = {};
    _loaded = false;
    onCloudUpsertCategory = null;
    onCloudDeleteCategory = null;
    onCloudResetCategories = null;
    notifyListeners();
  }

  /// Merges cloud `tempo_categories` rows over default presets and persists locally.
  /// If [rows] is empty, keeps existing local/default categories intact.
  Future<void> applyCloudCategories(List<Map<String, dynamic>> rows) async {
    if (rows.isEmpty) return;
    final merged = <String, TempoCategory>{
      for (final p in defaultPresets) p.id: p,
    };
    for (final r in rows) {
      final id = (r['id'] as String? ?? '').trim().toLowerCase();
      if (id.isEmpty) continue;
      if (r['deleted'] == true) {
        merged.remove(id);
        continue;
      }
      final rawLabel = (r['label'] as String? ?? id).trim();
      final rawHex = (r['color_hex'] as String? ?? '').trim();
      final parsedColor = parseHexColor(rawHex);
      final fallbackColor = merged[id]?.colorValue ?? 0xFF4F46E5;
      merged[id] = TempoCategory(
        id: id,
        label: rawLabel.isEmpty ? id : rawLabel,
        colorValue: parsedColor != null ? (0xFF000000 | (parsedColor.value & 0x00FFFFFF)) : fallbackColor,
      );
    }
    _categories = merged.values.toList();
    _loaded = true;
    notifyListeners();
    await _persist();
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _catsPrefsKey,
        jsonEncode(_categories.map((c) => c.toJson()).toList()),
      );
      await prefs.setString(_eventColorsPrefsKey, jsonEncode(_eventColors));
    } catch (_) {}
  }

  static String normalizeId(String raw) {
    final cleaned = raw.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '_');
    return cleaned.isEmpty ? 'custom' : cleaned;
  }

  Future<TempoCategory> addOrUpdateCategory(
    String label,
    Color color, {
    String? existingId,
  }) async {
    final cleanLabel = label.trim();
    final id = existingId != null && existingId.trim().isNotEmpty
        ? existingId.trim().toLowerCase()
        : normalizeId(cleanLabel);
    final updated = TempoCategory(
      id: id,
      label: cleanLabel.isEmpty ? id : cleanLabel,
      colorValue: 0xFF000000 | (color.value & 0x00FFFFFF),
    );
    final idx = _categories.indexWhere((c) => c.id == id);
    if (idx >= 0) {
      _categories = [..._categories]..[idx] = updated;
    } else {
      _categories = [..._categories, updated];
    }
    notifyListeners();
    await _persist();
    final cb = onCloudUpsertCategory;
    if (cb != null) unawaited(cb(updated).catchError((_) {}));
    return updated;
  }

  Future<void> deleteCategory(String id) async {
    final key = id.trim().toLowerCase();
    _categories = _categories.where((c) => c.id != key).toList();
    notifyListeners();
    await _persist();
    final cb = onCloudDeleteCategory;
    if (cb != null) unawaited(cb(key).catchError((_) {}));
  }

  Future<void> resetToPresets() async {
    final defaultIds = defaultPresets.map((p) => p.id).toSet();
    final removedCustomIds = _categories.where((c) => !defaultIds.contains(c.id)).map((c) => c.id).toList();
    _categories = List<TempoCategory>.from(defaultPresets);
    notifyListeners();
    await _persist();
    final cb = onCloudResetCategories;
    if (cb != null) unawaited(cb(defaultPresets, removedCustomIds).catchError((_) {}));
  }

  Future<void> setEventColor(String eventId, Color? color) async {
    if (color == null) {
      if (!_eventColors.containsKey(eventId)) return;
      _eventColors = Map<String, int>.from(_eventColors)..remove(eventId);
    } else {
      _eventColors = Map<String, int>.from(_eventColors)
        ..[eventId] = 0xFF000000 | (color.value & 0x00FFFFFF);
    }
    notifyListeners();
    await _persist();
  }

  Future<void> pruneDeletedEvent(String eventId) async {
    if (!_eventColors.containsKey(eventId)) return;
    _eventColors = Map<String, int>.from(_eventColors)..remove(eventId);
    notifyListeners();
    await _persist();
  }

  Color? eventColorOverride(String eventId) {
    final v = _eventColors[eventId];
    return v == null ? null : Color(v);
  }

  String labelForCategory(String categoryId) {
    final key = categoryId.trim().toLowerCase();
    for (final c in _categories) {
      if (c.id == key || c.label.toLowerCase() == key) return c.label;
    }
    if (key.isEmpty) return 'General';
    return key[0].toUpperCase() + key.substring(1);
  }

  Color colorForCategory(String category) {
    final key = category.trim().toLowerCase();
    for (final c in _categories) {
      if (c.id == key || c.label.toLowerCase() == key) return c.color;
    }
    var hash = 0;
    for (final unit in key.codeUnits) {
      hash = (hash * 31 + unit) & 0x7fffffff;
    }
    return TempoColors.swatches[hash % TempoColors.swatches.length];
  }

  Color colorForEvent(TempoEvent e) {
    if (e.colorHex != null && e.colorHex!.isNotEmpty) {
      final synced = parseHexColor(e.colorHex!);
      if (synced != null) return synced;
    }
    final override = _eventColors[e.id];
    if (override != null) return Color(override);
    return colorForCategory(e.category);
  }

  /// Strictly parses `#RGB`, `RGB`, `#RRGGBB`, or `RRGGBB`. Rejects signs (`+12345`) or invalid chars.
  static Color? parseHexColor(String raw) {
    final m = _strictHexRe.firstMatch(raw.trim());
    if (m == null) return null;
    var hex = m.group(1)!;
    if (hex.length == 3) {
      hex = hex.split('').map((ch) => '$ch$ch').join();
    }
    final parsed = int.tryParse(hex, radix: 16);
    if (parsed == null) return null;
    return Color(0xFF000000 | parsed);
  }

  static String toHex(Color c) {
    final rgb = (c.value & 0x00FFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase();
    return '#$rgb';
  }
}

/// Tailwind-matched design tokens mirroring tempo-calendar.html.
class TempoColors {
  // Brand
  static const indigo50 = Color(0xFFEEF2FF);
  static const indigo100 = Color(0xFFE0E7FF);
  static const indigo400 = Color(0xFF818CF8);
  static const indigo500 = Color(0xFF6366F1);
  static const indigo600 = Color(0xFF4F46E5);
  static const indigo700 = Color(0xFF4338CA);
  static const indigo950 = Color(0xFF1E1B4B);

  // Slate neutrals
  static const slate50 = Color(0xFFF8FAFC);
  static const slate100 = Color(0xFFF1F5F9);
  static const slate200 = Color(0xFFE2E8F0);
  static const slate300 = Color(0xFFCBD5E1);
  static const slate400 = Color(0xFF94A3B8);
  static const slate500 = Color(0xFF64748B);
  static const slate600 = Color(0xFF475569);
  static const slate700 = Color(0xFF334155);
  static const slate800 = Color(0xFF1E293B);
  static const slate900 = Color(0xFF0F172A);
  static const slate950 = Color(0xFF020617);

  // Layered dark surfaces & ultra-subtle hairlines (Notion/Amie/Google M3 Dark)
  static const darkCanvas = Color(0xFF0B1120);
  static const darkSidebar = Color(0xFF0F172A);
  static const darkCard = Color(0xFF162033);
  static const darkGridLine = Color(0x10FFFFFF);
  static const lightGridLine = Color(0x100F172A);

  // Semantic accents
  static const emerald50 = Color(0xFFECFDF5);
  static const emerald500 = Color(0xFF10B981);
  static const emerald700 = Color(0xFF047857);
  static const emerald950 = Color(0xFF022C22);

  static const rose50 = Color(0xFFFFF1F2);
  static const rose500 = Color(0xFFF43F5E);
  static const rose600 = Color(0xFFE11D48);
  static const rose950 = Color(0xFF4C0519);

  static const amber500 = Color(0xFFF59E0B);
  static const orange500 = Color(0xFFF97316);
  static const sky500 = Color(0xFF0EA5E9);
  static const cyan500 = Color(0xFF06B6D4);
  static const violet500 = Color(0xFF8B5CF6);
  static const pink500 = Color(0xFFEC4899);
  static const teal500 = Color(0xFF14B8A6);
  static const lime500 = Color(0xFF84CC16);
  static const red500 = Color(0xFFEF4444);

  /// 12 curated Tailwind swatches for quick picking alongside full custom HSL/Hex input.
  static const List<Color> swatches = [
    indigo600,
    sky500,
    emerald500,
    amber500,
    pink500,
    violet500,
    teal500,
    rose500,
    orange500,
    cyan500,
    lime500,
    slate500,
  ];

  static Color forEvent(TempoEvent e) => TempoColorStore.instance.colorForEvent(e);

  static Color forCategory(String category) => TempoColorStore.instance.colorForCategory(category);

  static Color forPriority(String priority) {
    switch (priority.toUpperCase()) {
      case 'P1':
        return rose600;
      case 'P2':
        return amber500;
      case 'P3':
        return sky500;
      default:
        return slate400;
    }
  }
}

/// Concrete occurrence of a [TempoEvent] on a specific local calendar day.
class EventOccurrence {
  final TempoEvent event;
  final DateTime startLocal;
  final DateTime endLocal;
  final DateTime day;

  const EventOccurrence({
    required this.event,
    required this.startLocal,
    required this.endLocal,
    required this.day,
  });

  double get startMinutes => startLocal.hour * 60.0 + startLocal.minute;
  double get endMinutes {
    final sameDay = startLocal.year == endLocal.year &&
        startLocal.month == endLocal.month &&
        startLocal.day == endLocal.day;
    if (!sameDay) return 24 * 60.0;
    final mins = endLocal.hour * 60.0 + endLocal.minute;
    return mins <= startMinutes ? (startMinutes + 30).clamp(0, 24 * 60.0) : mins;
  }

  double get durationHours => (endMinutes - startMinutes) / 60.0;
}

/// Layout slot for overlapping events within a single day column.
class PositionedOccurrence {
  final EventOccurrence occurrence;
  final int col;
  final int colCount;

  const PositionedOccurrence({
    required this.occurrence,
    required this.col,
    required this.colCount,
  });
}

/// Calendar date and recurrence expansion utilities.
class CalendarGridHelper {
  static DateTime startOfDay(DateTime d) => DateTime(d.year, d.month, d.day);

  static bool isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  /// Returns Monday of the week containing [anchor].
  static DateTime startOfWeekMonday(DateTime anchor) {
    final d = startOfDay(anchor);
    final diff = d.weekday - DateTime.monday;
    return DateTime(d.year, d.month, d.day - diff);
  }

  /// Expands [events] (including `daily`, `weekly`, and multi-day/overnight spans) onto [day].
  static List<EventOccurrence> occurrencesForDay(
    List<TempoEvent> events,
    DateTime day, {
    Set<String>? hiddenCategories,
  }) {
    final target = startOfDay(day);
    final nextDay = DateTime(target.year, target.month, target.day + 1);
    final out = <EventOccurrence>[];

    for (final e in events) {
      if (e.deleted) continue;
      if (hiddenCategories != null &&
          hiddenCategories.contains(e.category.trim().toLowerCase())) {
        continue;
      }
      final s = e.startAt.toLocal();
      final en = e.endAt.toLocal();
      final eventDay = startOfDay(s);
      final rec = e.recurrence.trim().toLowerCase();
      final dur = en.difference(s);
      final safeDur = dur.inMinutes < 1 ? const Duration(minutes: 30) : dur;
      final safeEnd = s.add(safeDur);

      if (rec == 'daily') {
        if (!target.isBefore(eventDay)) {
          final occStart = DateTime(target.year, target.month, target.day, s.hour, s.minute);
          out.add(EventOccurrence(
            event: e,
            startLocal: occStart,
            endLocal: occStart.add(safeDur),
            day: target,
          ));
        }
      } else if (rec == 'weekdays') {
        final isWeekend = target.weekday == DateTime.saturday || target.weekday == DateTime.sunday;
        if (!target.isBefore(eventDay) && !isWeekend) {
          final occStart = DateTime(target.year, target.month, target.day, s.hour, s.minute);
          out.add(EventOccurrence(
            event: e,
            startLocal: occStart,
            endLocal: occStart.add(safeDur),
            day: target,
          ));
        }
      } else if (rec == 'weekly') {
        if (!target.isBefore(eventDay) && target.weekday == eventDay.weekday) {
          final occStart = DateTime(target.year, target.month, target.day, s.hour, s.minute);
          out.add(EventOccurrence(
            event: e,
            startLocal: occStart,
            endLocal: occStart.add(safeDur),
            day: target,
          ));
        }
      } else if (rec == 'monthly') {
        final lastDay = DateTime(target.year, target.month + 1, 0).day;
        final desiredDay = eventDay.day.clamp(1, lastDay);
        if (!target.isBefore(eventDay) && target.day == desiredDay) {
          final occStart = DateTime(target.year, target.month, target.day, s.hour, s.minute);
          out.add(EventOccurrence(
            event: e,
            startLocal: occStart,
            endLocal: occStart.add(safeDur),
            day: target,
          ));
        }
      } else {
        // Overlap check supports single-day, overnight, and multi-day events cleanly
        if (s.isBefore(nextDay) && safeEnd.isAfter(target)) {
          final clippedStart = s.isBefore(target) ? target : s;
          final clippedEnd = safeEnd.isAfter(nextDay) ? nextDay : safeEnd;
          out.add(EventOccurrence(
            event: e,
            startLocal: clippedStart,
            endLocal: clippedEnd.isAfter(clippedStart) ? clippedEnd : clippedStart.add(const Duration(minutes: 30)),
            day: target,
          ));
        }
      }
    }

    out.sort((a, b) {
      final c = a.startMinutes.compareTo(b.startMinutes);
      if (c != 0) return c;
      return a.endMinutes.compareTo(b.endMinutes);
    });
    return out;
  }

  /// Assigns side-by-side column indices for overlapping events in a day column.
  static List<PositionedOccurrence> layoutDayOccurrences(List<EventOccurrence> items) {
    if (items.isEmpty) return const [];
    final sorted = [...items]..sort((a, b) {
        final c = a.startMinutes.compareTo(b.startMinutes);
        return c != 0 ? c : b.endMinutes.compareTo(a.endMinutes);
      });

    final result = <PositionedOccurrence>[];
    var cluster = <EventOccurrence>[];
    double clusterEnd = -1;

    void flushCluster() {
      if (cluster.isEmpty) return;
      final colEnds = <double>[];
      final assignedCols = <int>[];
      for (final occ in cluster) {
        var placed = -1;
        for (var i = 0; i < colEnds.length; i++) {
          if (colEnds[i] <= occ.startMinutes) {
            placed = i;
            colEnds[i] = occ.endMinutes;
            break;
          }
        }
        if (placed == -1) {
          placed = colEnds.length;
          colEnds.add(occ.endMinutes);
        }
        assignedCols.add(placed);
      }
      final totalCols = colEnds.length;
      for (var i = 0; i < cluster.length; i++) {
        result.add(PositionedOccurrence(
          occurrence: cluster[i],
          col: assignedCols[i],
          colCount: totalCols,
        ));
      }
      cluster = [];
      clusterEnd = -1;
    }

    for (final occ in sorted) {
      if (cluster.isEmpty || occ.startMinutes < clusterEnd) {
        cluster.add(occ);
        if (occ.endMinutes > clusterEnd) clusterEnd = occ.endMinutes;
      } else {
        flushCluster();
        cluster.add(occ);
        clusterEnd = occ.endMinutes;
      }
    }
    flushCluster();
    return result;
  }

  /// Returns the next 15-minute aligned DateTime from [now].
  static DateTime nextQuarterHour(DateTime now) {
    final totalMins = now.hour * 60 + now.minute;
    final nextMins = ((totalMins ~/ 15) + 1) * 15;
    final dayStart = DateTime(now.year, now.month, now.day);
    return dayStart.add(Duration(minutes: nextMins));
  }

  /// Snaps [minutes] to the nearest [step]-minute boundary within [0, 24*60 - minDuration].
  static int snapMinutes(double minutes, {int step = 15, int minVal = 0, int maxVal = 24 * 60 - 15}) {
    final snapped = ((minutes / step).round() * step);
    return snapped.clamp(minVal, maxVal);
  }

  /// Finds the currently active or next upcoming occurrence today relative to [nowLocal].
  static NextUpInfo? findNextUp(
    List<TempoEvent> events,
    DateTime nowLocal, {
    Set<String>? hiddenCategories,
  }) {
    final todayOccs = occurrencesForDay(events, nowLocal, hiddenCategories: hiddenCategories);
    EventOccurrence? active;
    EventOccurrence? upcoming;
    for (final occ in todayOccs) {
      if (!nowLocal.isBefore(occ.startLocal) && nowLocal.isBefore(occ.endLocal)) {
        active = occ;
        break;
      }
      if (occ.startLocal.isAfter(nowLocal)) {
        upcoming ??= occ;
      }
    }
    if (active != null) {
      final minsLeft = active.endLocal.difference(nowLocal).inMinutes.clamp(1, 1440);
      return NextUpInfo(occurrence: active, isNow: true, minutesDelta: minsLeft);
    }
    if (upcoming != null) {
      final minsUntil = upcoming.startLocal.difference(nowLocal).inMinutes.clamp(1, 1440);
      if (minsUntil <= 12 * 60) {
        return NextUpInfo(occurrence: upcoming, isNow: false, minutesDelta: minsUntil);
      }
    }
    return null;
  }
}

/// Active or upcoming event summary for the top-bar "Next Up" countdown pill.
class NextUpInfo {
  final EventOccurrence occurrence;
  final bool isNow;
  final int minutesDelta;

  const NextUpInfo({
    required this.occurrence,
    required this.isNow,
    required this.minutesDelta,
  });

  String get badgeText {
    String fmt(int m) {
      if (m < 60) return '${m}m';
      final h = m ~/ 60;
      final rem = m % 60;
      return rem == 0 ? '${h}h' : '${h}h ${rem}m';
    }
    return isNow ? '${fmt(minutesDelta)} left' : 'in ${fmt(minutesDelta)}';
  }
}

ThemeData buildTempoLightTheme() {
  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.light,
    scaffoldBackgroundColor: TempoColors.slate50,
    colorScheme: ColorScheme.fromSeed(
      seedColor: TempoColors.indigo600,
      brightness: Brightness.light,
      surface: Colors.white,
    ),
    dividerColor: TempoColors.slate200,
    cardTheme: CardTheme(
      color: Colors.white,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: TempoColors.slate200),
      ),
    ),
  );
}

ThemeData buildTempoDarkTheme() {
  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    scaffoldBackgroundColor: TempoColors.darkCanvas,
    colorScheme: ColorScheme.fromSeed(
      seedColor: TempoColors.indigo500,
      brightness: Brightness.dark,
      surface: TempoColors.darkCard,
    ),
    dividerColor: TempoColors.slate800,
    cardTheme: CardTheme(
      color: TempoColors.darkCard,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: TempoColors.slate800),
      ),
    ),
  );
}


/// Reusable dialog letting the user type any custom duration, reminder lead time, or day range.
Future<int?> showCustomNumberDialog(
  BuildContext context, {
  required String title,
  required String fieldLabel,
  required int initialValue,
  int minValue = 1,
  int maxValue = 10080,
  String? hintText,
}) {
  return showDialog<int>(
    context: context,
    builder: (_) => _CustomNumberDialog(
      title: title,
      fieldLabel: fieldLabel,
      initialValue: initialValue,
      minValue: minValue,
      maxValue: maxValue,
      hintText: hintText,
    ),
  );
}

class _CustomNumberDialog extends StatefulWidget {
  final String title;
  final String fieldLabel;
  final int initialValue;
  final int minValue;
  final int maxValue;
  final String? hintText;

  const _CustomNumberDialog({
    required this.title,
    required this.fieldLabel,
    required this.initialValue,
    required this.minValue,
    required this.maxValue,
    this.hintText,
  });

  @override
  State<_CustomNumberDialog> createState() => _CustomNumberDialogState();
}

class _CustomNumberDialogState extends State<_CustomNumberDialog> {
  late final TextEditingController _ctrl;
  String? _err;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: '${widget.initialValue}');
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    final parsed = int.tryParse(_ctrl.text.trim());
    if (parsed == null || parsed < widget.minValue || parsed > widget.maxValue) {
      setState(() => _err = 'Enter a number from ${widget.minValue} to ${widget.maxValue}');
      return;
    }
    Navigator.pop(context, parsed);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        keyboardType: TextInputType.number,
        decoration: InputDecoration(
          labelText: widget.fieldLabel,
          hintText: widget.hintText ?? '${widget.minValue}–${widget.maxValue}',
          errorText: _err,
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _submit, child: const Text('Apply')),
      ],
    );
  }
}
