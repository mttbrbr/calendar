import 'package:calendar_time/calendar_time.dart';

/// Coarse instant bounds of single-occurrence series, so a day projection only
/// expands series near that day instead of the whole archive. Recurring or
/// unresolvable series are always considered, and the shared projection still
/// applies the exact window: the index may over-include, never omit.
final class TimelineIndex {
  TimelineIndex(
    Iterable<CalendarSeries> series, {
    required String displayZone,
  }) {
    for (final source in series) {
      final bounds = _bounds(source, displayZone);
      if (bounds == null) {
        _always.add(source);
      } else {
        _bounded.add((series: source, from: bounds.$1, until: bounds.$2));
      }
    }
  }

  /// Generous slack for DATE values, zone offsets and exclusive ends.
  static const _margin = Duration(days: 2);
  final _always = <CalendarSeries>[];
  final _bounded = <({CalendarSeries series, DateTime from, DateTime until})>[];

  Iterable<CalendarSeries> around(DateTime from, DateTime until) sync* {
    yield* _always;
    final lower = from.subtract(_margin), upper = until.add(_margin);
    for (final entry in _bounded) {
      if (!entry.until.isBefore(lower) && !entry.from.isAfter(upper)) {
        yield entry.series;
      }
    }
  }

  static (DateTime, DateTime)? _bounds(CalendarSeries source, String zone) {
    final item = source.master;
    if (item.rrule != null ||
        source.rdates.isNotEmpty ||
        source.overrides.isNotEmpty) {
      return null;
    }
    final first = item.start ?? item.due;
    if (first == null) return null;
    try {
      final a = source.clock.instant(first, displayZone: zone);
      final last = item.end ?? item.due;
      final b = last == null
          ? a
          : source.clock.instant(last, displayZone: zone);
      return b.isBefore(a) ? (b, a) : (a, b);
    } on ArgumentError {
      return null;
    } on StateError {
      return null;
    } on FormatException {
      return null;
    }
  }
}
