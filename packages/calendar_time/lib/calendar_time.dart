library;

import 'dart:convert';

import 'package:calendar_domain/calendar_domain.dart';
import 'package:crypto/crypto.dart';
import 'package:rrule/rrule.dart';
import 'package:timezone/timezone.dart' as tz;

import 'src/iana_data.g.dart' as iana;

part 'src/embedded_zone.dart';
part 'src/iana_zone.dart';
part 'src/window.dart';
part 'src/simple_recurrence.dart';

final class CalendarClock {
  final Map<String, EmbeddedTimeZone> _embedded;
  tz.Location _location(String name, int year) =>
      _embedded[name]?._location(year) ??
      (name == 'UTC' || name == 'Etc/UTC'
          ? tz.UTC
          : _ianaDefinition(name)._location(year));
  CalendarClock({Iterable<EmbeddedTimeZone> embeddedZones = const []})
    : _embedded = {} {
    for (final zone in embeddedZones) {
      if (_embedded.containsKey(zone.id)) {
        throw ArgumentError('Duplicate embedded timezone');
      }
      _embedded[zone.id] = zone;
    }
    _initialize();
  }
  static bool _ready = false;
  static void _initialize() {
    if (!_ready) {
      _initializeIana();
      _ready = true;
    }
  }

  static const ianaVersion = iana.tzdataVersion;
  static EmbeddedTimeZone ianaDefinition(String id) {
    _initialize();
    return _ianaDefinition(id);
  }

  static List<String> get timeZoneIds {
    _initialize();
    return List.unmodifiable(_ianaNames.keys);
  }

  DateTime instant(CalendarTime time, {required String displayZone}) {
    if (time.kind == TemporalKind.utc) return time.value;
    final f = time.value;
    final zone = _location(time.tzid ?? displayZone, f.year);
    DateTime? first;
    for (final offset in zone.zones.map((z) => z.offset).toSet()) {
      final candidate = f.subtract(offset);
      if (zone.timeZone(candidate.millisecondsSinceEpoch).offset == offset &&
          (first == null || candidate.isBefore(first))) {
        first = candidate;
      }
    }
    if (first != null) return first;
    // RFC 5545 explicit nonexistent local values use the offset before the gap.
    // Generated RRULE candidates are filtered separately by exists().
    final fields = f.millisecondsSinceEpoch;
    final lower = fields - const Duration(days: 2).inMilliseconds;
    final upper = fields + const Duration(days: 2).inMilliseconds;
    for (final transition in zone.transitionAt) {
      if (transition < lower) continue;
      if (transition > upper) break;
      final before = zone.timeZone(transition - 1).offset.inMilliseconds;
      final after = zone.timeZone(transition).offset.inMilliseconds;
      if (after > before &&
          fields >= transition + before &&
          fields < transition + after) {
        return DateTime.fromMillisecondsSinceEpoch(
          fields - before,
          isUtc: true,
        );
      }
    }
    throw StateError(
      'Cannot resolve the civil time with the available timezone data',
    );
  }

  DateTime display(CalendarTime time, String zone) {
    final resolved = instant(time, displayZone: zone);
    return tz.TZDateTime.from(resolved, _location(zone, resolved.year));
  }

  CalendarTime fromInstant(DateTime value, CalendarTime template, String zone) {
    if (template.kind == TemporalKind.utc) return CalendarTime.utc(value);
    final local = tz.TZDateTime.from(
      value,
      _location(template.tzid ?? zone, value.toUtc().year),
    );
    final resolved = template.withFields(local);
    if (resolved.kind == TemporalKind.zoned &&
        instant(resolved, displayZone: zone) != value.toUtc()) {
      // An unqualified TZID cannot identify the second fold. Preserve its instant.
      return CalendarTime.utc(value);
    }
    return resolved;
  }

  bool exists(CalendarTime time, {required String displayZone}) {
    if (time.kind == TemporalKind.utc || time.kind == TemporalKind.date) {
      return true;
    }
    final actual = display(time, time.tzid ?? displayZone);
    final f = time.value;
    return actual.year == f.year &&
        actual.month == f.month &&
        actual.day == f.day &&
        actual.hour == f.hour &&
        actual.minute == f.minute &&
        actual.second == f.second;
  }

  CalendarTime nextAfterCompletion(
    CalendarTime deadline,
    CompletionRepeat repeat,
    DateTime completed,
  ) {
    final completion = tz.TZDateTime.from(
      completed,
      _location(repeat.tzid, completed.toUtc().year),
    );
    final DateTime next;
    if (repeat.basis == RepeatBasis.elapsedHours) {
      next = completion.add(Duration(hours: repeat.interval));
    } else {
      // A civil addition deliberately differs from adding 24-hour durations.
      next = instant(
        CalendarTime.civil(
          DateTime.utc(
            completion.year,
            completion.month,
            completion.day + repeat.interval,
            completion.hour,
            completion.minute,
            completion.second,
          ),
          tzid: repeat.tzid,
        ),
        displayZone: repeat.tzid,
      );
    }
    return fromInstant(next, deadline, repeat.tzid);
  }
}

final class Occurrence {
  const Occurrence({
    required this.item,
    required this.key,
    required this.start,
    required this.end,
    this.due,
  });
  final CalendarItem item;
  final String key;
  final CalendarTime start, end;
  final CalendarTime? due;
}

final class UnsupportedRecurrence implements Exception {
  const UnsupportedRecurrence(this.reason);
  final String reason;
  @override
  String toString() => 'UnsupportedRecurrence: $reason';
}

/// Bounded recurrence evaluation. Non-Monday WKST is rejected until the fork is
/// validated, rather than silently evaluated with an incorrect week boundary.
final class RecurrenceEngine {
  RecurrenceEngine(this.clock);
  final CalendarClock clock;

  List<Occurrence> expand(
    CalendarItem item, {
    required DateTime from,
    required DateTime until,
    required String displayZone,
    Iterable<CalendarTime> rdates = const [],
    Set<CalendarTime> exdates = const {},
    Map<CalendarTime, CalendarItem> overrides = const {},
    int limit = 5000,
  }) {
    if (!until.isAfter(from)) throw ArgumentError('Empty recurrence window');
    final start = item.start;
    if (start == null) return const [];
    final end =
        item.end ??
        item.due ??
        start.withFields(start.value.add(const Duration(minutes: 30)));
    final duration = end.value.difference(start.value);
    final candidates = <CalendarTime>{start, ...rdates};
    if (item.rrule != null) {
      final text = item.rrule!.replaceFirst(
        RegExp(r'^RRULE:', caseSensitive: false),
        '',
      );
      if (RegExp(
        r'(?:^|;)WKST=(?!MO(?:;|$))',
        caseSensitive: false,
      ).hasMatch(text)) {
        throw const UnsupportedRecurrence(
          'WKST other than MO is not validated',
        );
      }
      // Upstream 0.2.18's negative week-number mapping is not conformant.
      // Preserve unsupported rules rather than generate incorrect dates.
      if (RegExp(r'(?:^|;)BYWEEKNO=', caseSensitive: false).hasMatch(text)) {
        throw const UnsupportedRecurrence(
          'BYWEEKNO requires a validated week-number implementation',
        );
      }
      final rule = RecurrenceRule.fromString('RRULE:$text');
      final count = rule.count;
      final utcUntil =
          RegExp(
            r'(?:^|;)UNTIL=[0-9T]+Z(?:;|$)',
            caseSensitive: false,
          ).hasMatch(text)
          ? rule.until
          : null;
      final evaluated = rule.copyWith(
        clearCount: count != null,
        clearUntil: utcUntil != null,
      );
      // Evaluate civil tuples as UTC fields. Resolve each candidate afterwards.
      final rangeStart = clock.display(
        CalendarTime.utc(from.subtract(duration.abs())),
        start.tzid ?? displayZone,
      );
      final rangeEnd = clock.display(
        CalendarTime.utc(until),
        start.tzid ?? displayZone,
      );
      final after = DateTime.utc(
        rangeStart.year,
        rangeStart.month,
        rangeStart.day,
      ).subtract(const Duration(days: 2));
      final before = DateTime.utc(
        rangeEnd.year,
        rangeEnd.month,
        rangeEnd.day + 2,
      );
      var examined = 0;
      var validCount = 0;
      for (final value in evaluated.getInstances(
        start: start.value,
        after: count == null && after.isAfter(start.value) ? after : null,
        before: before.isBefore(start.value) ? start.value : before,
      )) {
        if (++examined > limit) {
          throw const UnsupportedRecurrence('Expansion budget exceeded');
        }
        final candidate = start.withFields(value);
        if (!clock.exists(candidate, displayZone: displayZone)) continue;
        if (utcUntil != null &&
            clock
                .instant(candidate, displayZone: displayZone)
                .isAfter(utcUntil)) {
          break;
        }
        validCount++;
        if (count != null && validCount > count) break;
        candidates.add(candidate);
      }
    }
    final result = <Occurrence>[];
    for (final candidate in candidates) {
      if (exdates.contains(candidate)) continue;
      final override = overrides[candidate];
      final actualStart = override?.start ?? candidate;
      final actualEnd =
          override?.end ??
          override?.due ??
          (start.kind == TemporalKind.date
              ? actualStart.withFields(actualStart.value.add(duration))
              : clock.fromInstant(
                  clock
                      .instant(actualStart, displayZone: displayZone)
                      .add(
                        clock
                            .instant(end, displayZone: displayZone)
                            .difference(
                              clock.instant(start, displayZone: displayZone),
                            ),
                      ),
                  end,
                  displayZone,
                ));
      final instantStart = clock.instant(actualStart, displayZone: displayZone);
      final instantEnd = clock.instant(actualEnd, displayZone: displayZone);
      if (instantEnd.isAfter(from) && instantStart.isBefore(until)) {
        result.add(
          Occurrence(
            item: override ?? item,
            key: candidate.value.toIso8601String(),
            start: actualStart,
            end: actualEnd,
            due: override?.due ?? (item.due == null ? null : actualEnd),
          ),
        );
      }
    }
    // Moved overrides can intersect the window even if their original does not.
    for (final entry in overrides.entries) {
      if (exdates.contains(entry.key) ||
          candidates.contains(entry.key) ||
          entry.value.start == null ||
          (entry.value.end ?? entry.value.due) == null) {
        continue;
      }
      final s = clock.instant(entry.value.start!, displayZone: displayZone);
      final end = (entry.value.end ?? entry.value.due)!;
      final e = clock.instant(end, displayZone: displayZone);
      if (e.isAfter(from) && s.isBefore(until)) {
        result.add(
          Occurrence(
            item: entry.value,
            key: entry.key.value.toIso8601String(),
            start: entry.value.start!,
            end: end,
            due: entry.value.due,
          ),
        );
      }
    }
    result.sort(
      (a, b) => clock
          .instant(a.start, displayZone: displayZone)
          .compareTo(clock.instant(b.start, displayZone: displayZone)),
    );
    if (result.length > limit) {
      throw const UnsupportedRecurrence('Expansion budget exceeded');
    }
    return result;
  }
}

final class CompletionPlan {
  const CompletionPlan({
    required this.cycle,
    required this.history,
    required this.next,
  });
  final String cycle;
  final CalendarItem history, next;
}

String blockIdentity(CalendarItem task) =>
    'block2-${sha256.convert(utf8.encode(jsonEncode([task.calendarId, task.uid, task.completionRepeat?.cycle ?? 'single'])))}';

CompletionPlan planCompletion(
  CalendarItem task,
  DateTime completedAt,
  CalendarClock clock,
) {
  final repeat = task.completionRepeat;
  if (repeat == null || task.due == null) {
    throw ArgumentError('Not a repeating task');
  }
  final digest = sha256
      .convert(utf8.encode(jsonEncode([task.uid, repeat.cycle])))
      .toString();
  final uid = 'completion-$digest@calendar.invalid';
  final nextDue = clock.nextAfterCompletion(task.due!, repeat, completedAt);
  final nextStart = task.start == null
      ? null
      : nextDue.withFields(
          nextDue.value.subtract(task.due!.value.difference(task.start!.value)),
        );
  return CompletionPlan(
    cycle: repeat.cycle,
    history: CalendarItem(
      id: 'history-${sha256.convert(utf8.encode(jsonEncode([task.calendarId, uid])))}',
      uid: uid,
      calendarId: task.calendarId,
      kind: ItemKind.completion,
      title: task.title,
      description: task.description,
      due: task.due,
      completedAt: completedAt.toUtc(),
      parentUid: task.uid,
      parentCalendarId: task.calendarId,
      occurrenceKey: repeat.cycle,
    ),
    next: task.copyWith(
      due: nextDue,
      start: nextStart,
      completedAt: null,
      completionRepeat: CompletionRepeat(
        interval: repeat.interval,
        basis: repeat.basis,
        tzid: repeat.tzid,
        cycle: digest,
      ),
    ),
  );
}
