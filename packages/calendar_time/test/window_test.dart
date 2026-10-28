import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_time/calendar_time.dart';
import 'package:test/test.dart';

CalendarItem _event(
  String id, {
  CalendarTime? start,
  CalendarTime? end,
  String? rule,
}) => CalendarItem(
  id: id,
  uid: '$id@example.test',
  calendarId: 'events',
  kind: ItemKind.event,
  title: 'Window fixture',
  start: start ?? CalendarTime.utc(DateTime.utc(2026, 10, 26, 9)),
  end: end ?? CalendarTime.utc(DateTime.utc(2026, 10, 26, 10)),
  rrule: rule,
);
void main() {
  final clock = CalendarClock();
  CalendarWindow project(
    Iterable<CalendarSeries> series, {
    DateTime? from,
    DateTime? until,
    String zone = 'UTC',
    int limit = 5000,
    int total = 20000,
  }) => projectCalendarWindow(
    series: series,
    from: from ?? DateTime.utc(2026, 10, 26),
    until: until ?? DateTime.utc(2026, 10, 27),
    displayZone: zone,
    perSeriesLimit: limit,
    totalLimit: total,
  );
  CalendarSeries local(CalendarItem item) =>
      CalendarSeries(master: item, clock: clock);
  test('all-day weekly occurrences use exclusive end and appear beyond the master date', () {
    final event = _event(
      'all-day',
      start: CalendarTime.date(2026, 10, 19),
      end: CalendarTime.date(2026, 10, 20),
      rule: 'FREQ=WEEKLY;COUNT=3',
    );
    final window = project([local(event)]);
    expect(window.complete, true);
    expect(window.entries.single.when, CalendarTime.date(2026, 10, 26));
    expect(window.entries.single.end, CalendarTime.date(2026, 10, 27));
    expect(window.entries.single.allDay, true);
    expect(
      project(
        [local(event)],
        from: DateTime.utc(2026, 10, 27),
        until: DateTime.utc(2026, 10, 28),
      ).entries,
      isEmpty,
    );
  });
  test('deadline is distinct from availability and effort does not book an interval', () {
    final task = CalendarItem(
      id: 'task',
      uid: 'task@example.test',
      calendarId: 'tasks',
      kind: ItemKind.task,
      title: 'Task',
      estimatedMinutes: 45,
      start: CalendarTime.utc(DateTime.utc(2026, 10, 20, 9)),
      due: CalendarTime.utc(DateTime.utc(2026, 10, 26, 15)),
    );
    final row = project([local(task)]).entries.single;
    expect(row.deadline, true);
    expect(row.when, task.due);
    expect(row.end, isNull);
    final dueOnly = CalendarItem.fromJson(
      task.toJson()
        ..['start'] = null
        ..['id'] = 'due-only',
    );
    expect(project([local(dueOnly)]).entries.single.when, task.due);
    expect(
      project([local(task.copyWith(completedAt: DateTime.utc(2026, 10, 26)))])
          .entries,
      isEmpty,
    );
  });
  test('deadline at midnight belongs to its day and not the prior availability day', () {
    final task = CalendarItem(
      id: 'deadline',
      uid: 'deadline@example.test',
      calendarId: 'tasks',
      kind: ItemKind.task,
      title: 'Date task',
      start: CalendarTime.date(2026, 10, 25),
      due: CalendarTime.date(2026, 10, 26),
    );
    expect(project([local(task)]).entries.single.when, task.due);
    expect(
      project(
        [local(task)],
        from: DateTime.utc(2026, 10, 25),
        until: DateTime.utc(2026, 10, 26),
      ).entries,
      isEmpty,
    );
  });
  test('task due follows the same exact recurring interval through DST and detached moves', () {
    final task = CalendarItem(
      id: 'recurring',
      uid: 'task@example.test',
      calendarId: 'tasks',
      kind: ItemKind.task,
      title: 'Fixed task',
      rrule: 'FREQ=WEEKLY;COUNT=3',
      start: CalendarTime.civil(
        DateTime.utc(2026, 3, 22, 1, 30),
        tzid: 'Europe/Rome',
      ),
      due: CalendarTime.civil(
        DateTime.utc(2026, 3, 22, 3, 30),
        tzid: 'Europe/Rome',
      ),
    );
    final window = project(
      [local(task)],
      from: DateTime.utc(2026, 3, 29),
      until: DateTime.utc(2026, 3, 30),
      zone: 'Europe/Rome',
    );
    expect(window.entries.single.when.value, DateTime.utc(2026, 3, 29, 4, 30));
    final original = CalendarTime.civil(
      DateTime.utc(2026, 4, 5, 1, 30),
      tzid: 'Europe/Rome',
    );
    final moved = CalendarItem.fromJson(
      task
          .copyWith(
            rrule: null,
            start: CalendarTime.civil(
              DateTime.utc(2026, 10, 26, 9),
              tzid: 'Europe/Rome',
            ),
            due: CalendarTime.civil(
              DateTime.utc(2026, 10, 26, 12),
              tzid: 'Europe/Rome',
            ),
          )
          .toJson()
        ..['id'] = 'detached',
    );
    final result = project([
      CalendarSeries(master: task, clock: clock, overrides: {original: moved}),
    ], zone: 'Europe/Rome');
    expect(result.entries.single.when, moved.due);
    expect(result.entries.single.key, original.value.toIso8601String());
    expect(result.entries.single.master.id, task.id);
    expect(result.entries.single.item.id, moved.id);
    final canceled = project([
      CalendarSeries(
        master: task,
        clock: clock,
        overrides: {original: moved},
        exdates: [original],
      ),
    ], zone: 'Europe/Rome');
    expect(canceled.entries, isEmpty);
  });
  test('resource-scoped clock, additions, exclusions and cancellations feed one projection', () {
    final zone = EmbeddedTimeZone(
      id: 'Private/Fixture',
      observances: [
        ZoneObservance(
          start: DateTime.utc(2000),
          offsetFrom: const Duration(hours: 3),
          offsetTo: const Duration(hours: 3),
          daylight: false,
        ),
      ],
    );
    final scoped = CalendarClock(embeddedZones: [zone]);
    final master = _event(
      'scoped',
      start: CalendarTime.civil(DateTime.utc(2026, 10, 26, 12), tzid: zone.id),
      end: CalendarTime.civil(DateTime.utc(2026, 10, 26, 13), tzid: zone.id),
      rule: 'FREQ=DAILY;COUNT=3',
    );
    final extra = master.start!.withFields(DateTime.utc(2026, 10, 29, 12));
    final window = project([
      CalendarSeries(
        master: master,
        clock: scoped,
        rdates: [extra],
        exdates: [master.start!],
        cancellations: [
          master.start!.withFields(DateTime.utc(2026, 10, 27, 12)),
        ],
      ),
    ], until: DateTime.utc(2026, 10, 30));
    expect(window.complete, true);
    expect(window.entries.map((row) => row.when.value.day), [28, 29]);
    expect(window.entries.first.sortInstant, DateTime.utc(2026, 10, 28, 9));
  });
  test('sorting compares instants instead of zone-local fields', () {
    final early = _event(
      'early',
      start: CalendarTime.civil(
        DateTime.utc(2026, 10, 26, 10),
        tzid: 'Asia/Tokyo',
      ),
      end: CalendarTime.civil(
        DateTime.utc(2026, 10, 26, 11),
        tzid: 'Asia/Tokyo',
      ),
    );
    final later = _event(
      'later',
      start: CalendarTime.utc(DateTime.utc(2026, 10, 26, 2)),
      end: CalendarTime.utc(DateTime.utc(2026, 10, 26, 3)),
    );
    expect(
      project([local(later), local(early)]).entries.map((row) => row.item.id),
      ['early', 'later'],
    );
  });
  test('unsupported and bounded series report explicit issues without a partial series', () {
    final unsupported = _event('unsupported', rule: 'FREQ=YEARLY;BYWEEKNO=-1');
    final dense = _event('dense', rule: 'FREQ=MINUTELY;COUNT=100');
    final window = project([local(unsupported), local(dense)], limit: 10);
    expect(window.entries, isEmpty);
    expect(window.issues, {
      'unsupported': 'unsupported-recurrence',
      'dense': 'unsupported-recurrence',
    });
    final total = project([
      local(_event('one')),
      local(_event('two')),
    ], total: 1);
    expect(total.entries.single.item.id, 'one');
    expect(total.issues, {'two': 'window-budget'});
  });
}
