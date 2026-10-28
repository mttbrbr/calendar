part of '../calendar_time.dart';

/// A resource owns its timezone authority and recurrence exceptions. Local
/// records use the app's IANA clock; DAV adapters must pass their resource clock.
final class CalendarSeries {
  CalendarSeries({
    required this.master,
    required this.clock,
    Iterable<CalendarTime> rdates = const [],
    Iterable<CalendarTime> exdates = const [],
    Map<CalendarTime, CalendarItem> overrides = const {},
    Iterable<CalendarTime> cancellations = const [],
  }) : rdates = List.unmodifiable(rdates),
       exdates = Set.unmodifiable({...exdates, ...cancellations}),
       overrides = Map.unmodifiable(overrides);
  final CalendarItem master;
  final CalendarClock clock;
  final List<CalendarTime> rdates;
  final Set<CalendarTime> exdates;
  final Map<CalendarTime, CalendarItem> overrides;
}

final class CalendarWindowEntry {
  const CalendarWindowEntry({
    required this.master,
    required this.item,
    required this.key,
    required this.when,
    required this.sortInstant,
    this.end,
    this.deadline = false,
  });

  /// Commands select the persisted master; rendering may use a detached override.
  final CalendarItem master, item;

  /// Original occurrence identity remains stable when the displayed time moves.
  final String key;
  final CalendarTime when;
  final CalendarTime? end;
  final DateTime sortInstant;
  final bool deadline;
  bool get allDay => when.kind == TemporalKind.date;
}

final class CalendarWindow {
  CalendarWindow(
    Iterable<CalendarWindowEntry> entries,
    Map<String, String> issues,
  ) : entries = List.unmodifiable(entries),
      issues = Map.unmodifiable(issues);
  final List<CalendarWindowEntry> entries;

  /// IDs and stable codes only; no event content or parser exceptions.
  final Map<String, String> issues;
  bool get complete => issues.isEmpty;
}

/// Shared bounded projection for timeline, month and agenda. A task deadline is
/// a point, not a booked interval; DATE end boundaries remain exclusive.
CalendarWindow projectCalendarWindow({
  required Iterable<CalendarSeries> series,
  required DateTime from,
  required DateTime until,
  required String displayZone,
  int perSeriesLimit = 5000,
  int totalLimit = 20000,
}) {
  if (!until.isAfter(from) || perSeriesLimit < 1 || totalLimit < 1) {
    throw ArgumentError('Invalid calendar window');
  }
  final entries = <CalendarWindowEntry>[], issues = <String, String>{};
  for (final source in series) {
    final item = source.master, clock = source.clock;
    if (item.kind == ItemKind.completion ||
        (item.isTask && (item.due == null || item.isCompleted))) {
      continue;
    }
    try {
      final next = <CalendarWindowEntry>[];
      void add(
        CalendarItem effective,
        String key,
        CalendarTime when, {
        CalendarTime? end,
        bool deadline = false,
      }) {
        final instant = clock.instant(when, displayZone: displayZone);
        if (deadline &&
            (instant.isBefore(from) ||
                !instant.isBefore(until) ||
                effective.isCompleted)) {
          return;
        }
        next.add(
          CalendarWindowEntry(
            master: item,
            item: effective,
            key: key,
            when: when,
            end: end,
            deadline: deadline,
            sortInstant: instant,
          ),
        );
      }

      if (item.isTask && item.start == null) {
        add(item, 'deadline', item.due!, deadline: true);
      } else {
        final occurrences = RecurrenceEngine(clock).expand(
          item,
          // A due instant at the left boundary belongs to this window even
          // though the availability interval ending there no longer overlaps.
          from: item.isTask
              ? from.subtract(const Duration(microseconds: 1))
              : from,
          until: until,
          displayZone: displayZone,
          rdates: source.rdates,
          exdates: source.exdates,
          overrides: source.overrides,
          limit: perSeriesLimit,
        );
        for (final occurrence in occurrences) {
          add(
            occurrence.item,
            occurrence.key,
            item.isTask ? occurrence.due! : occurrence.start,
            end: item.isTask ? null : occurrence.end,
            deadline: item.isTask,
          );
        }
      }
      if (entries.length + next.length > totalLimit) {
        issues[item.id] = 'window-budget';
        break; // Never return a silently truncated series.
      }
      entries.addAll(next);
    } on UnsupportedRecurrence {
      issues[item.id] = 'unsupported-recurrence';
    } on FormatException {
      issues[item.id] = 'invalid-recurrence';
    } on ArgumentError {
      issues[item.id] = 'invalid-time';
    } on StateError {
      issues[item.id] = 'unresolved-time';
    }
  }
  entries.sort((a, b) {
    final byTime = a.sortInstant.compareTo(b.sortInstant);
    if (byTime != 0) return byTime;
    final byItem = a.master.id.compareTo(b.master.id);
    return byItem != 0 ? byItem : a.key.compareTo(b.key);
  });
  return CalendarWindow(entries, issues);
}
