library;

import 'dart:collection';

final class LayoutEvent {
  const LayoutEvent(this.id, this.startMinute, this.endMinute);
  final String id;
  final double startMinute, endMinute;
}

final class EventPlacement {
  const EventPlacement(this.event, this.column, this.columns);
  final LayoutEvent event;
  final int column, columns;
  double get leftFraction => column / columns;
  double get widthFraction => 1 / columns;
}

/// Stable interval partitioning. Touching endpoints are not overlapping.
List<EventPlacement> arrangeEvents(Iterable<LayoutEvent> source) {
  final sorted = source.toList()
    ..sort((a, b) {
      var c = a.startMinute.compareTo(b.startMinute);
      if (c == 0) c = b.endMinute.compareTo(a.endMinute);
      return c == 0 ? a.id.compareTo(b.id) : c;
    });
  for (final e in sorted) {
    if (!e.startMinute.isFinite ||
        !e.endMinute.isFinite ||
        e.endMinute <= e.startMinute) {
      throw ArgumentError('Invalid event interval');
    }
  }
  final result = <EventPlacement>[];
  var group = <(LayoutEvent, int)>[];
  final active = SplayTreeSet<(double, int)>((a, b) {
    final end = a.$1.compareTo(b.$1);
    return end == 0 ? a.$2.compareTo(b.$2) : end;
  });
  final available = SplayTreeSet<int>();
  var laneCount = 0;
  var groupEnd = -double.infinity;
  void flush() {
    for (final (event, lane) in group) {
      result.add(EventPlacement(event, lane, laneCount));
    }
    group = [];
    active.clear();
    available.clear();
    laneCount = 0;
    groupEnd = -double.infinity;
  }

  for (final e in sorted) {
    if (e.startMinute >= groupEnd && group.isNotEmpty) flush();
    while (active.isNotEmpty && active.first.$1 <= e.startMinute) {
      final released = active.first;
      active.remove(released);
      available.add(released.$2);
    }
    final int lane;
    if (available.isEmpty) {
      lane = laneCount++;
    } else {
      lane = available.first;
      available.remove(lane);
    }
    active.add((e.endMinute, lane));
    group.add((e, lane));
    if (e.endMinute > groupEnd) groupEnd = e.endMinute;
  }
  flush();
  return result;
}

final class TimelineScale {
  TimelineScale(double hourHeight) : hourHeight = hourHeight.clamp(40, 120);
  final double hourHeight;
  double y(double minute) => minute / 60 * hourHeight;
  double minute(double y) => y / hourHeight * 60;
  int snap(double minute, {int step = 15}) {
    if (step < 1) throw ArgumentError.value(step, 'step');
    return ((minute / step).round() * step).clamp(0, 1440);
  }
}
