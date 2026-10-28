import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_time/calendar_time.dart';
import 'package:test/test.dart';

void main() {
  final clock = CalendarClock();
  test(
    'a window before an unbounded series does not violate iterator bounds',
    () {
      final item = CalendarItem(
        id: 'future',
        uid: 'future',
        calendarId: 'local',
        kind: ItemKind.event,
        title: 'Future series',
        start: CalendarTime.utc(DateTime.utc(2026, 10, 26, 9)),
        end: CalendarTime.utc(DateTime.utc(2026, 10, 26, 10)),
        rrule: 'FREQ=WEEKLY',
      );
      final engine = RecurrenceEngine(clock);
      expect(
        engine.expand(
          item,
          from: DateTime.utc(2026, 1),
          until: DateTime.utc(2026, 2),
          displayZone: 'UTC',
        ),
        isEmpty,
      );
      expect(
        engine.expand(
          item,
          from: DateTime.utc(2026, 10, 25),
          until: DateTime.utc(2026, 10, 28),
          displayZone: 'UTC',
        ),
        hasLength(1),
      );
    },
  );
  test(
    'unvalidated week-number rules cannot silently generate wrong dates',
    () {
      final item = CalendarItem(
        id: 'weeks',
        uid: 'weeks',
        calendarId: 'local',
        kind: ItemKind.event,
        title: 'Last week',
        start: CalendarTime.utc(DateTime.utc(2026, 12, 28, 9)),
        end: CalendarTime.utc(DateTime.utc(2026, 12, 28, 10)),
        rrule: 'FREQ=YEARLY;BYWEEKNO=-1;BYDAY=MO',
      );
      expect(
        () => RecurrenceEngine(clock).expand(
          item,
          from: DateTime.utc(2026),
          until: DateTime.utc(2028),
          displayZone: 'UTC',
        ),
        throwsA(isA<UnsupportedRecurrence>()),
      );
    },
  );
  test(
    'UTC aliases resolve without relying on optional IANA alias entries',
    () {
      final instant = DateTime.utc(2026, 10, 26, 9);
      for (final zone in ['UTC', 'Etc/UTC']) {
        expect(
          clock.instant(
            CalendarTime.civil(instant, tzid: zone),
            displayZone: zone,
          ),
          instant,
        );
        expect(clock.display(CalendarTime.utc(instant), zone).hour, 9);
      }
    },
  );
  test('explicit spring gap uses the offset before the transition', () {
    final time = CalendarTime.civil(
      DateTime.utc(2026, 3, 29, 2, 30),
      tzid: 'Europe/Rome',
    );
    expect(
      clock.instant(time, displayZone: 'Europe/Rome'),
      DateTime.utc(2026, 3, 29, 1, 30),
    );
    expect(clock.exists(time, displayZone: 'Europe/Rome'), isFalse);
  });
  test(
    'the second fold remains an exact UTC instant when civil text is ambiguous',
    () {
      final template = CalendarTime.civil(
        DateTime.utc(2026, 10, 25, 2, 30),
        tzid: 'Europe/Rome',
      );
      final second = DateTime.utc(2026, 10, 25, 1, 30);
      final represented = clock.fromInstant(second, template, 'Europe/Rome');
      expect(represented.kind, TemporalKind.utc);
      expect(clock.instant(represented, displayZone: 'Europe/Rome'), second);
    },
  );
  test('explicit ambiguous time resolves to the first occurrence', () {
    final time = CalendarTime.civil(
      DateTime.utc(2026, 10, 25, 2, 30),
      tzid: 'Europe/Rome',
    );
    expect(
      clock.instant(time, displayZone: 'Europe/Rome'),
      DateTime.utc(2026, 10, 25, 0, 30),
    );
  });
  CalendarItem event({String rule = 'FREQ=DAILY;COUNT=3', DateTime? start}) {
    final s = start ?? DateTime.utc(2026, 3, 27, 9);
    return CalendarItem(
      id: 'event',
      uid: 'event',
      calendarId: 'local',
      kind: ItemKind.event,
      title: 'Meeting',
      start: CalendarTime.civil(s, tzid: 'Europe/Rome'),
      end: CalendarTime.civil(
        s.add(const Duration(hours: 1)),
        tzid: 'Europe/Rome',
      ),
      rrule: rule,
    );
  }

  test('daily wall-clock appointments retain local hour across DST', () {
    final values = RecurrenceEngine(clock).expand(
      event(),
      from: DateTime.utc(2026, 3, 26),
      until: DateTime.utc(2026, 4, 1),
      displayZone: 'Europe/Rome',
    );
    expect(values.length, 3);
    expect(values.map((e) => e.start.value.hour), everyElement(9));
    expect(clock.instant(values[2].start, displayZone: 'Europe/Rome').hour, 7);
  });
  test('COUNT ignores generated nonexistent wall-clock candidates', () {
    final values = RecurrenceEngine(clock).expand(
      event(start: DateTime.utc(2026, 3, 28, 2, 30)),
      from: DateTime.utc(2026, 3, 27),
      until: DateTime.utc(2026, 4, 3),
      displayZone: 'Europe/Rome',
    );
    expect(values.map((e) => e.start.value.day), [28, 30, 31]);
  });
  test('monthly 31st skips invalid dates instead of moving to next month', () {
    final values = RecurrenceEngine(clock).expand(
      event(rule: 'FREQ=MONTHLY;COUNT=3', start: DateTime.utc(2026, 1, 31, 9)),
      from: DateTime.utc(2026),
      until: DateTime.utc(2026, 6),
      displayZone: 'Europe/Rome',
    );
    expect(values.map((e) => e.start.value.month), [1, 3, 5]);
  });
  test('EXDATE overrides RDATE and repeated instances are deduplicated', () {
    final master = event();
    final excluded = master.start!.withFields(DateTime.utc(2026, 3, 28, 9));
    final values = RecurrenceEngine(clock).expand(
      master,
      from: DateTime.utc(2026, 3, 26),
      until: DateTime.utc(2026, 4),
      displayZone: 'Europe/Rome',
      rdates: [master.start!, excluded],
      exdates: {excluded},
    );
    expect(values.map((e) => e.start.value.day), [27, 29]);
  });
  test(
    'moved override is included even when original occurrence is outside range',
    () {
      final master = event();
      final original = master.start!;
      final moved = master.copyWith(
        start: original.withFields(DateTime.utc(2026, 5, 1, 9)),
        end: original.withFields(DateTime.utc(2026, 5, 1, 10)),
      );
      final values = RecurrenceEngine(clock).expand(
        master,
        from: DateTime.utc(2026, 5, 1),
        until: DateTime.utc(2026, 5, 2),
        displayZone: 'Europe/Rome',
        overrides: {original: moved},
      );
      expect(values.single.key, original.value.toIso8601String());
    },
  );
  test(
    'unsupported WKST fails explicitly rather than shifting appointments',
    () {
      expect(
        () => RecurrenceEngine(clock).expand(
          event(rule: 'FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,SU;WKST=SU'),
          from: DateTime.utc(2026),
          until: DateTime.utc(2027),
          displayZone: 'Europe/Rome',
        ),
        throwsA(isA<UnsupportedRecurrence>()),
      );
    },
  );
  test('completion-relative days differ from elapsed hours across DST', () {
    final deadline = CalendarTime.civil(
      DateTime.utc(2026, 3, 21, 9),
      tzid: 'Europe/Rome',
    );
    final completed = DateTime.utc(2026, 3, 28, 8);
    final days = clock.nextAfterCompletion(
      deadline,
      CompletionRepeat(
        interval: 7,
        basis: RepeatBasis.calendarDays,
        tzid: 'Europe/Rome',
        cycle: 'c',
      ),
      completed,
    );
    final hours = clock.nextAfterCompletion(
      deadline,
      CompletionRepeat(
        interval: 168,
        basis: RepeatBasis.elapsedHours,
        tzid: 'Europe/Rome',
        cycle: 'c',
      ),
      completed,
    );
    expect(days.value.hour, 9);
    expect(hours.value.hour, 10);
    expect(
      clock
          .instant(days, displayZone: 'Europe/Rome')
          .difference(completed)
          .inHours,
      167,
    );
  });
  test(
    'completion history identity is deterministic per cycle, not wall clock',
    () {
      final task = CalendarItem(
        id: 'task',
        uid: 'uid',
        calendarId: 'local',
        kind: ItemKind.task,
        title: 'Filter',
        due: CalendarTime.date(2026, 10, 26),
        completionRepeat: CompletionRepeat(
          interval: 7,
          basis: RepeatBasis.calendarDays,
          tzid: 'Europe/Rome',
          cycle: 'c',
        ),
      );
      final a = planCompletion(task, DateTime.utc(2026, 10, 26, 8), clock);
      final b = planCompletion(task, DateTime.utc(2026, 10, 27, 8), clock);
      expect(a.history.uid, b.history.uid);
      expect(a.history.parentUid, task.uid);
      expect(a.next.uid, task.uid);
      expect(a.next.due!.kind, TemporalKind.date);
      expect(a.next.due!.value.day, 2);
      expect(a.next.due!.value.month, 11);
      expect(a.next.completionRepeat!.cycle, isNot('c'));
      expect(a.next.rrule, isNull);
    },
  );
  test(
    'copied task UIDs have independent block and local history identities',
    () {
      final a = CalendarItem(
        id: 'a',
        uid: 'same@example.test',
        calendarId: 'tasks-a',
        kind: ItemKind.task,
        title: 'Task',
        due: CalendarTime.date(2026, 10, 27),
        completionRepeat: CompletionRepeat(
          interval: 7,
          basis: RepeatBasis.calendarDays,
          tzid: 'Europe/Rome',
          cycle: 'initial',
        ),
      );
      final b = CalendarItem.fromJson(
        a.toJson()
          ..['id'] = 'b'
          ..['calendarId'] = 'tasks-b',
      );
      final first = planCompletion(a, DateTime.utc(2026, 10, 27, 9), clock),
          second = planCompletion(b, DateTime.utc(2026, 10, 27, 9), clock);
      expect(blockIdentity(a), isNot(blockIdentity(b)));
      expect(first.history.id, isNot(second.history.id));
      expect(
        first.history.uid,
        second.history.uid,
      ); // Canonical UID remains scoped by DAV collection.
      expect(first.history.parentCalendarId, a.calendarId);
      expect(second.history.parentCalendarId, b.calendarId);
    },
  );
}
