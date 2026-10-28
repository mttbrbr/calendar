import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_icalendar/calendar_icalendar.dart';
import 'package:test/test.dart';

final _stamp = DateTime.utc(2026, 10, 26, 8);
CalendarItem _event() => CalendarItem(
  id: 'one',
  uid: 'one@example.test',
  calendarId: 'events',
  kind: ItemKind.event,
  title: 'One',
  start: CalendarTime.utc(DateTime.utc(2026, 10, 26, 9)),
  end: CalendarTime.utc(DateTime.utc(2026, 10, 26, 10)),
);
CalendarItem _read(String body) =>
    const IcalendarReader().read(body, id: 'one', calendarId: 'events').master;
String _write(CalendarItem item, {String? base}) =>
    const IcalendarWriter().write(item, modifiedAt: _stamp, baseBody: base);

void main() {
  test(
    'new UTC event round-trips identity and text without line injection',
    () {
      final event = _event().copyWith(
        title: 'Meeting, today;',
        description: 'First\nATTENDEE:inert@example.test',
      );
      final body = _write(event);
      expect(_read(body).title, event.title);
      expect(_read(body).description, event.description);
      expect(_read(body).start, event.start);
      expect(_read(body).end, event.end);
      expect(
        IcalendarDocument.parse(body).calendar.children.single.all('ATTENDEE'),
        isEmpty,
      );
      expect(body, contains('DTSTAMP:20261026T080000Z'));
    },
  );
  test(
    'unchanged projection returns the original physical document exactly',
    () {
      final body = _write(_event())
          .replaceFirst('SUMMARY:One', 'SUMMARY;LANGUAGE=en:One')
          .replaceFirst(
            'END:VEVENT',
            'X-FOREIGN;PARAM=kept:opaque\r\nBEGIN:VALARM\r\nACTION:DISPLAY\r\nTRIGGER:-PT15M\r\nDESCRIPTION:Alarm\r\nEND:VALARM\r\nEND:VEVENT',
          );
      expect(_write(_read(body), base: body), body);
      final edited = _write(_read(body).copyWith(title: 'Changed'), base: body);
      expect(edited, contains('SUMMARY;LANGUAGE=en:Changed'));
      expect(edited, contains('X-FOREIGN;PARAM=kept:opaque'));
      expect(
        edited,
        contains('BEGIN:VALARM\r\nACTION:DISPLAY\r\nTRIGGER:-PT15M'),
      );
    },
  );
  test(
    'changing temporal kind removes stale VALUE and TZID parameters only',
    () {
      final body = _write(_event())
          .replaceFirst('DTSTART:', 'DTSTART;X-RETAIN=yes:');
      final old = _read(body);
      final allDay = old.copyWith(
        start: CalendarTime.date(2026, 10, 26),
        end: CalendarTime.date(2026, 10, 27),
      );
      final encoded = _write(allDay, base: body);
      expect(encoded, contains('DTSTART;X-RETAIN=yes;VALUE=DATE:20261026'));
      expect(_read(encoded).end, allDay.end);
    },
  );
  test('changing a duration event writes DTEND and removes only DURATION', () {
    final body = _write(_event())
        .replaceFirst('DTEND:20261026T100000Z', 'DURATION:PT1H');
    final encoded = _write(
      _read(body)
          .copyWith(end: CalendarTime.utc(DateTime.utc(2026, 10, 26, 11))),
      base: body,
    );
    expect(encoded, contains('DTEND:20261026T110000Z'));
    expect(encoded, isNot(contains('DURATION:')));
  });
  test(
    'after-completion tasks and estimates use versioned private metadata',
    () {
      final task = CalendarItem(
        id: 'one',
        uid: 'one@example.test',
        calendarId: 'events',
        kind: ItemKind.task,
        title: 'Filter',
        due: CalendarTime.date(2026, 10, 26),
        estimatedMinutes: 45,
        priority: 5,
        completionRepeat: CompletionRepeat(
          interval: 7,
          basis: RepeatBasis.calendarDays,
          tzid: 'Europe/Rome',
          cycle: 'initial',
        ),
      );
      final body = _write(task), decoded = _read(_write(task));
      expect(body, isNot(contains('\r\nDURATION:')));
      expect(body, isNot(contains('RRULE:')));
      expect(body, contains('X-CALENDAR-META-VERSION:1'));
      expect(body, contains('X-CALENDAR-ESTIMATED-DURATION:PT45M'));
      expect(
        decoded.completionRepeat!.toJson(),
        task.completionRepeat!.toJson(),
      );
      expect(decoded.due, task.due);
      final stopped = _write(
        decoded.copyWith(completionRepeat: null),
        base: body,
      );
      expect(stopped, isNot(contains('X-CALENDAR-REPEAT-MODE:')));
      expect(_read(stopped).completionRepeat, isNull);
    },
  );
  test('linked block and completed history keep task identity and cycle', () {
    final block = CalendarItem.fromJson(
      _event().toJson()
        ..['kind'] = 'block'
        ..['parentUid'] = 'task@example.test'
        ..['occurrenceKey'] = 'cycle',
    );
    final blockBody = _write(block), decodedBlock = _read(_write(block));
    expect(blockBody, contains('RELATED-TO;RELTYPE=PARENT:task@example.test'));
    expect(decodedBlock.kind, ItemKind.block);
    expect(decodedBlock.parentUid, block.parentUid);
    expect(decodedBlock.occurrenceKey, 'cycle');
    final history = CalendarItem(
      id: 'history',
      uid: 'completion@example.test',
      calendarId: 'events',
      kind: ItemKind.completion,
      title: 'Done',
      parentUid: 'task@example.test',
      occurrenceKey: 'cycle',
      completedAt: _stamp,
      due: CalendarTime.date(2026, 10, 26),
    );
    final historyBody = _write(history),
        decodedHistory = _read(_write(history));
    expect(historyBody, contains('STATUS:COMPLETED'));
    expect(historyBody, contains('PERCENT-COMPLETE:100'));
    expect(decodedHistory.kind, ItemKind.completion);
    expect(decodedHistory.completedAt, _stamp);
    expect(decodedHistory.occurrenceKey, 'cycle');
  });
  test(
    'ordinary task completion can be undone without changing other fields',
    () {
      final task = CalendarItem(
        id: 'one',
        uid: 'one@example.test',
        calendarId: 'events',
        kind: ItemKind.task,
        title: 'Task',
      );
      final initial = _write(task);
      final completed = _write(
        task.copyWith(completedAt: _stamp),
        base: initial,
      );
      expect(_read(completed).isCompleted, true);
      final undone = _write(
        _read(completed).copyWith(completedAt: null),
        base: completed,
      );
      expect(_read(undone).isCompleted, false);
      expect(undone, isNot(contains('COMPLETED:')));
      expect(undone, contains('STATUS:NEEDS-ACTION'));
    },
  );
  test('series text edits preserve detached components and exclude dates', () {
    final body = _write(_event().copyWith(rrule: 'FREQ=DAILY;COUNT=3'))
        .replaceFirst('END:VEVENT', 'EXDATE:20261027T090000Z\r\nEND:VEVENT')
        .replaceFirst(
          'END:VCALENDAR',
          'BEGIN:VEVENT\r\nUID:one@example.test\r\nRECURRENCE-ID:20261028T090000Z\r\n'
              'DTSTART:20261028T110000Z\r\nDTEND:20261028T120000Z\r\nSUMMARY:Detached\r\nEND:VEVENT\r\nEND:VCALENDAR',
        );
    final edited = _write(_read(body).copyWith(title: 'Renamed'), base: body);
    expect(edited, contains('SUMMARY:Detached'));
    expect(edited, contains('EXDATE:20261027T090000Z'));
    expect(
      () => _write(_read(body).copyWith(rrule: 'FREQ=WEEKLY'), base: body),
      throwsA(isA<UnsupportedCalendarData>()),
    );
  });
  test('new zoned data requires a timezone authority and never becomes UTC', () {
    final event = _event().copyWith(
      start: CalendarTime.civil(
        DateTime.utc(2026, 10, 26, 9),
        tzid: 'Europe/Rome',
      ),
      end: CalendarTime.civil(
        DateTime.utc(2026, 10, 26, 10),
        tzid: 'Europe/Rome',
      ),
    );
    expect(
      () =>
          const IcalendarWriter(timezoneDefinition: null)
              .write(event, modifiedAt: _stamp),
      throwsA(isA<UnsupportedCalendarData>()),
    );
    const definition =
        'BEGIN:VTIMEZONE\r\nTZID:Europe/Rome\r\nBEGIN:STANDARD\r\nDTSTART:20261025T030000\r\n'
        'TZOFFSETFROM:+0200\r\nTZOFFSETTO:+0100\r\nEND:STANDARD\r\nEND:VTIMEZONE\r\n';
    final body = IcalendarWriter(timezoneDefinition: (_) => definition)
        .write(event, modifiedAt: _stamp);
    expect(body, contains(definition));
    expect(body, contains('DTSTART;TZID=Europe/Rome:20261026T090000'));
    expect(_read(body).start, event.start);
    expect(_read(body).readOnly, false);
  });
  test('participant resources cannot trigger unrequested scheduling', () {
    final body = _write(_event()).replaceFirst(
      'END:VEVENT',
      'ORGANIZER:mailto:owner@example.test\r\nATTENDEE:mailto:guest@example.test\r\nEND:VEVENT',
    );
    expect(
      () => _write(_event().copyWith(title: 'Unsafe edit'), base: body),
      throwsA(isA<UnsupportedCalendarData>()),
    );
  });
}
