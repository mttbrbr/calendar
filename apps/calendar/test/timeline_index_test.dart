import 'dart:math';

import 'package:calendar_app/timeline_index.dart';
import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_time/calendar_time.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('indexed day windows equal full projections', () {
    final random = Random(20261027);
    final clock = CalendarClock();
    const zone = 'Europe/Rome';
    final series = <CalendarSeries>[];
    for (var i = 0; i < 400; i++) {
      // Around the October DST change, plus far-away items the index skips.
      final day = random.nextInt(40) - 10 + (i % 10 == 0 ? 400 : 0);
      final start = DateTime.utc(2026, 10, 10 + day, random.nextInt(24));
      // Mostly short events, some spanning days and some over a week.
      final minutes =
          15 +
          random.nextInt(
            i % 17 == 0
                ? 20000
                : i % 7 == 0
                ? 3000
                : 240,
          );
      final kind = random.nextInt(6);
      CalendarTime at(DateTime fields) => switch (kind) {
        0 => CalendarTime.utc(fields),
        1 => CalendarTime.civil(fields, tzid: 'America/New_York'),
        2 => CalendarTime.civil(fields),
        _ => CalendarTime.civil(fields, tzid: zone),
      };
      final allDay = i % 9 == 0;
      CalendarTime date(DateTime d) =>
          CalendarTime.date(d.year, d.month, d.day);
      final item = CalendarItem(
        id: 'item$i',
        uid: 'item$i@example.test',
        calendarId: 'personal',
        kind: ItemKind.event,
        title: 'Item $i',
        start: allDay ? date(start) : at(start),
        end: allDay
            ? date(
                DateTime.utc(
                  start.year,
                  start.month,
                  start.day + 1 + (i % 4 == 0 ? 9 : i % 3),
                ),
              )
            : at(start.add(Duration(minutes: minutes))),
        rrule: i % 11 == 0
            ? 'FREQ=WEEKLY;COUNT=${1 + i % 5}'
            : i % 13 == 0
            ? 'FREQ=DAILY;INTERVAL=3'
            : null,
      );
      series.add(CalendarSeries(master: item, clock: clock));
    }
    final index = TimelineIndex(series, displayZone: zone);
    var compared = 0, skipped = 0;
    for (var d = -12; d < 34; d++) {
      final from = clock.instant(
        CalendarTime.civil(DateTime.utc(2026, 10, 10 + d), tzid: zone),
        displayZone: zone,
      );
      final until = clock.instant(
        CalendarTime.civil(DateTime.utc(2026, 10, 11 + d), tzid: zone),
        displayZone: zone,
      );
      final candidates = index.around(from, until).toList();
      skipped += series.length - candidates.length;
      List<(String, String, CalendarTime)> rows(Iterable<CalendarSeries> s) => [
        for (final entry in projectCalendarWindow(
          series: s,
          from: from,
          until: until,
          displayZone: zone,
        ).entries)
          (entry.master.id, entry.key, entry.when),
      ];
      final expected = rows(series);
      expect(rows(candidates), expected, reason: 'day $d');
      compared += expected.length;
    }
    expect(compared, greaterThan(300));
    // The point of the index: most series are not expanded for a given day.
    expect(skipped, greaterThan(series.length * 46 * .7));
  });
}
