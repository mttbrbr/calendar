part of '../calendar_time.dart';

/// One STANDARD/DAYLIGHT observance. DTSTART and RDATE are local field tuples;
/// offsetFrom is the offset BEFORE the onset, including a spring gap/fall fold.
final class ZoneObservance {
  ZoneObservance({
    required this.start,
    required this.offsetFrom,
    required this.offsetTo,
    required this.daylight,
    this.name = '',
    this.rrule,
    Iterable<DateTime> rdates = const [],
  }) : rdates = List.unmodifiable(rdates) {
    if (!start.isUtc ||
        start.year < 1 ||
        start.year > 9999 ||
        offsetFrom.abs() >= const Duration(days: 1) ||
        offsetTo.abs() >= const Duration(days: 1) ||
        this.rdates.any((d) => !d.isUtc || d.year < 1 || d.year > 9999)) {
      throw ArgumentError('Invalid timezone observance');
    }
  }
  final DateTime start;
  final Duration offsetFrom, offsetTo;
  final bool daylight;
  final String name;
  final String? rrule;
  final List<DateTime> rdates;
}

/// A resource-scoped timezone, never registered in the process-global IANA
/// database. Conflicting TZIDs in two server resources remain independent.
final class EmbeddedTimeZone {
  EmbeddedTimeZone({
    required this.id,
    required Iterable<ZoneObservance> observances,
  }) : observances = List.unmodifiable(observances) {
    if (id.isEmpty ||
        this.observances.isEmpty ||
        this.observances.length > 1000) {
      throw ArgumentError('Invalid embedded timezone');
    }
  }
  final String id;
  final List<ZoneObservance> observances;
  final _cache = <int, tz.Location>{};

  tz.Location _location(int year) {
    if (year < 1 || year > 9999) {
      throw const UnsupportedRecurrence('Timezone year range');
    }
    final cached = _cache[year];
    if (cached != null) return cached;
    final until = DateTime.utc(year + 2);
    final transitions = <(DateTime, ZoneObservance)>[];
    var examined = 0;
    for (final observance in observances) {
      final values = <DateTime>{observance.start, ...observance.rdates};
      final text = observance.rrule;
      if (text != null) {
        final parts = text
            .toUpperCase()
            .replaceFirst(RegExp('^RRULE:'), '')
            .split(';');
        const allowed = {
          'FREQ',
          'INTERVAL',
          'UNTIL',
          'COUNT',
          'BYMONTH',
          'BYDAY',
          'BYMONTHDAY',
          'BYSETPOS',
          'WKST',
        };
        if (parts.any((part) => !allowed.contains(part.split('=').first)) ||
            !parts.contains('FREQ=YEARLY') ||
            parts.any(
              (part) => part.startsWith('WKST=') && part != 'WKST=MO',
            )) {
          throw const UnsupportedRecurrence('Unsupported timezone recurrence');
        }
        final untilText = parts
            .where((part) => part.startsWith('UNTIL='))
            .singleOrNull;
        if (untilText != null &&
            !RegExp(r'^UNTIL=\d{8}T\d{6}Z$').hasMatch(untilText)) {
          throw const FormatException('Timezone UNTIL must be UTC');
        }
        final rule = RecurrenceRule.fromString('RRULE:${parts.join(';')}');
        final evaluated = rule.copyWith(clearUntil: rule.until != null);
        for (final local in evaluated.getInstances(
          start: observance.start,
          before: until.isBefore(observance.start) ? observance.start : until,
        )) {
          if (++examined > 50000) {
            throw const UnsupportedRecurrence('Timezone expansion budget');
          }
          final onset = local.subtract(observance.offsetFrom);
          if (rule.until != null && onset.isAfter(rule.until!)) break;
          values.add(local);
        }
      }
      for (final value in values) {
        if (++examined > 50000) {
          throw const UnsupportedRecurrence('Timezone expansion budget');
        }
        if (value.isBefore(until)) {
          transitions.add((value.subtract(observance.offsetFrom), observance));
        }
      }
    }
    transitions.sort((a, b) => a.$1.compareTo(b.$1));
    // Even queries before the first onset use its FROM offset. A sentinel
    // avoids the timezone package's heuristic for choosing a prehistory zone.
    final first = observances.reduce(
      (a, b) =>
          a.start
              .subtract(a.offsetFrom)
              .isBefore(b.start.subtract(b.offsetFrom))
          ? a
          : b,
    );
    final zones = <tz.TimeZone>[
      tz.TimeZone(first.offsetFrom, isDst: false, abbreviation: id),
    ];
    final times = <int>[-8640000000000000], indices = <int>[0];
    for (final (instant, observance) in transitions) {
      final millis = instant.millisecondsSinceEpoch;
      if (times.last == millis) {
        if (zones[indices.last].offset != observance.offsetTo) {
          throw const FormatException('Conflicting timezone onsets');
        }
        continue;
      }
      if (zones[indices.last].offset != observance.offsetFrom) {
        throw const UnsupportedRecurrence('Inconsistent timezone offset chain');
      }
      final zone = tz.TimeZone(
        observance.offsetTo,
        isDst: observance.daylight,
        abbreviation: observance.name.isEmpty ? id : observance.name,
      );
      var index = zones.indexOf(zone);
      if (index < 0) {
        index = zones.length;
        zones.add(zone);
      }
      times.add(millis);
      indices.add(index);
    }
    final location = tz.Location(
      id,
      List.unmodifiable(times),
      List.unmodifiable(indices),
      List.unmodifiable(zones),
    );
    _cache[year] = location;
    if (_cache.length > 8) _cache.remove(_cache.keys.first);
    return location;
  }
}
