import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_icalendar/calendar_icalendar.dart';
import 'package:calendar_time/calendar_time.dart';
import 'package:test/test.dart';

const _zone =
    'BEGIN:VTIMEZONE\r\nTZID:Europe/Rome\r\n'
    'BEGIN:DAYLIGHT\r\nDTSTART:19960331T020000\r\nTZOFFSETFROM:+0100\r\nTZOFFSETTO:+0200\r\nRRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU\r\nEND:DAYLIGHT\r\n'
    'BEGIN:STANDARD\r\nDTSTART:19961027T030000\r\nTZOFFSETFROM:+0200\r\nTZOFFSETTO:+0100\r\nRRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU\r\nEND:STANDARD\r\nEND:VTIMEZONE\r\n';
String _body(String range) =>
    'BEGIN:VCALENDAR\r\nVERSION:2.0\r\n$_zone'
    'BEGIN:VEVENT\r\nUID:one@example.test\r\nSUMMARY:Meeting\r\n$range'
    'END:VEVENT\r\nEND:VCALENDAR\r\n';
IcalendarProjection _read(String body) =>
    const IcalendarReader().read(body, id: 'one', calendarId: 'events');

void main() {
  test('resource projection owns its authoritative embedded clock', () {
    final projection = _read(
      _body(
        'DTSTART;TZID=Europe/Rome:20261025T023000\r\nDTEND;TZID=Europe/Rome:20261025T033000\r\n',
      ),
    );
    expect(projection.issues, isEmpty);
    expect(projection.master.readOnly, false);
    expect(
      projection.clock.instant(projection.master.start!, displayZone: 'UTC'),
      DateTime.utc(2026, 10, 25, 0, 30),
    );
    expect(
      projection.clock.instant(projection.master.end!, displayZone: 'UTC'),
      DateTime.utc(2026, 10, 25, 2, 30),
    );
  });
  test('embedded definition overrides a matching IANA identifier without leaking globally', () {
    const fixed =
        'BEGIN:VTIMEZONE\r\nTZID:Europe/Rome\r\nBEGIN:STANDARD\r\nDTSTART:19700101T000000\r\nTZOFFSETFROM:+0300\r\nTZOFFSETTO:+0300\r\nEND:STANDARD\r\nEND:VTIMEZONE\r\n';
    final projection = _read(
      _body(
        'DTSTART;TZID=Europe/Rome:20261026T090000\r\nDTEND;TZID=Europe/Rome:20261026T100000\r\n',
      ).replaceFirst(_zone, fixed),
    );
    expect(
      projection.clock.instant(projection.master.start!, displayZone: 'UTC'),
      DateTime.utc(2026, 10, 26, 6),
    );
    expect(
      CalendarClock().instant(projection.master.start!, displayZone: 'UTC'),
      DateTime.utc(2026, 10, 26, 8),
    );
  });
  test(
    'P1D and PT24H have different zoned meanings across spring transition',
    () {
      IcalendarProjection duration(String text) => _read(
        _body('DTSTART;TZID=Europe/Rome:20260328T120000\r\nDURATION:$text\r\n'),
      );
      final day = duration('P1D'), hours = duration('PT24H');
      expect(day.master.end!.value.hour, 12);
      expect(hours.master.end!.value.hour, 13);
      final elapsedDay = day.clock
          .instant(day.master.end!, displayZone: 'UTC')
          .difference(day.clock.instant(day.master.start!, displayZone: 'UTC'));
      expect(elapsedDay, const Duration(hours: 23));
    },
  );
  test(
    'known temporal edits keep the timezone definition and use its clock',
    () {
      final body = _body(
        'DTSTART;TZID=Europe/Rome:20261026T090000\r\nDTEND;TZID=Europe/Rome:20261026T100000\r\n',
      );
      final item = _read(body).master;
      final changed = item.copyWith(
        start: item.start!.withFields(DateTime.utc(2026, 10, 26, 11)),
        end: item.end!.withFields(DateTime.utc(2026, 10, 26, 12)),
      );
      final encoded = const IcalendarWriter().write(
        changed,
        modifiedAt: DateTime.utc(2026, 10, 26),
        baseBody: body,
      );
      expect(encoded, contains(_zone));
      expect(_read(encoded).master.start!.value.hour, 11);
    },
  );
  test('invalid offsets and local/UTC onset mistakes are never normalized', () {
    expect(
      parseUtcOffset('-053030'),
      const Duration(hours: -5, minutes: -30, seconds: -30),
    );
    for (final value in ['+2400', '+1260', '-0000', '0100']) {
      expect(() => parseUtcOffset(value), throwsFormatException);
    }
    expect(
      () => _read(
        _body(
          'DTSTART;TZID=Europe/Rome:20261026T090000\r\nDTEND;TZID=Europe/Rome:20261026T100000\r\n',
        ).replaceFirst('DTSTART:19960331T020000', 'DTSTART:19960331T020000Z'),
      ),
      throwsFormatException,
    );
  });
  test('DATE durations with a time part and recurring nominal zoned durations remain explicit', () {
    final date =
        'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:date@example.test\r\nDTSTART;VALUE=DATE:20261026\r\nDURATION:PT24H\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n';
    expect(() => _read(date), throwsFormatException);
    expect(
      () => _read(
        _body(
          'DTSTART;TZID=Europe/Rome:20260328T120000\r\nDURATION:P1D\r\nRRULE:FREQ=DAILY\r\n',
        ),
      ),
      throwsA(isA<UnsupportedCalendarData>()),
    );
  });
  test('unsupported timezone RRULE cannot fall back to bundled IANA data', () {
    final source = _body(
      'DTSTART;TZID=Europe/Rome:20261026T090000\r\nDTEND;TZID=Europe/Rome:20261026T100000\r\n',
    ).replaceFirst('FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU', 'FREQ=DAILY');
    expect(() => _read(source), throwsA(isA<UnsupportedCalendarData>()));
  });
  test('default wire authority retains zoned weekly recurrence after 2038', () {
    final event = CalendarItem(
      id: 'one',
      uid: 'one@example.test',
      calendarId: 'events',
      kind: ItemKind.event,
      title: 'Future weekly',
      start: CalendarTime.civil(
        DateTime.utc(2040, 7, 15, 9),
        tzid: 'Europe/Rome',
      ),
      end: CalendarTime.civil(
        DateTime.utc(2040, 7, 15, 10),
        tzid: 'Europe/Rome',
      ),
      rrule: 'FREQ=WEEKLY;COUNT=3',
    );
    final body = const IcalendarWriter().write(
      event,
      modifiedAt: DateTime.utc(2026, 10, 27),
    );
    expect(body, contains('DTSTART;TZID=Europe/Rome:20400715T090000'));
    final projection = _read(body);
    final occurrences = RecurrenceEngine(projection.clock).expand(
      projection.master,
      from: DateTime.utc(2040, 7, 1),
      until: DateTime.utc(2040, 8, 1),
      displayZone: 'UTC',
    );
    expect(occurrences, hasLength(3));
    expect(
      occurrences.map(
        (o) => projection.clock.instant(o.start, displayZone: 'UTC').hour,
      ),
      everyElement(7),
    );
  });
  test('IANA authority round-trips fractional, negative-DST and extended future transitions', () {
    final clock = CalendarClock();
    for (final zone in [
      'Asia/Kolkata',
      'Pacific/Chatham',
      'Australia/Lord_Howe',
      'Europe/Dublin',
      'Asia/Jerusalem',
      'Asia/Gaza',
      'America/Santiago',
    ]) {
      final item = CalendarItem(
        id: 'one',
        uid: 'one@example.test',
        calendarId: 'events',
        kind: ItemKind.event,
        title: 'Future',
        start: CalendarTime.civil(DateTime.utc(2040, 7, 15, 9), tzid: zone),
        end: CalendarTime.civil(DateTime.utc(2040, 7, 15, 10), tzid: zone),
      );
      final body = const IcalendarWriter().write(
        item,
        modifiedAt: DateTime.utc(2026, 10, 27),
      );
      final projection = _read(body);
      expect(
        projection.clock.instant(projection.master.start!, displayZone: 'UTC'),
        clock.instant(item.start!, displayZone: 'UTC'),
        reason: zone,
      );
      expect(projection.master.start!.tzid, zone);
      expect(body, contains('X-CALENDAR-TZDB-VERSION:2026e'));
    }
  });
}
