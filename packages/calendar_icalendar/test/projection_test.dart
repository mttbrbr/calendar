import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_icalendar/calendar_icalendar.dart';
import 'package:test/test.dart';

String _calendar(String components) =>
    'BEGIN:VCALENDAR\r\nVERSION:2.0\r\n$components'
    'END:VCALENDAR\r\n';
String _event(String extra, {String? end = 'DTEND:20261026T100000Z'}) =>
    'BEGIN:VEVENT\r\nUID:one@example.test\r\nSUMMARY:One\\, two\r\n'
    'DTSTART:20261026T090000Z\r\n${end == null ? '' : '$end\r\n'}$extra'
    'END:VEVENT\r\n';
IcalendarProjection _read(String source) => const IcalendarReader().read(
  source,
  id: 'resource',
  calendarId: 'calendar',
);

void main() {
  test('unknown block identity versions and unversioned records cannot be edited', () {
    final linked =
        'X-CALENDAR-RECORD-KIND:BLOCK\r\nRELATED-TO:task@example.test\r\nX-CALENDAR-BLOCK-OCCURRENCE:cycle\r\n';
    final unversioned = _read(_calendar(_event(linked)));
    expect(unversioned.issues, contains('unversioned-record'));
    expect(unversioned.master.readOnly, true);
    final future = _read(
      _calendar(
        _event(
          'X-CALENDAR-META-VERSION:1\r\nX-CALENDAR-BLOCK-IDENTITY-VERSION:3\r\n$linked',
        ),
      ),
    );
    expect(future.issues, contains('unknown-block-identity-version'));
    expect(future.master.readOnly, true);
  });
  test('semantic view retains unknown components without rewriting bytes', () {
    final source = _calendar(
      _event(
        'X-UNKNOWN;KEY="a;b":value\r\nBEGIN:VALARM\r\nACTION:DISPLAY\r\nEND:VALARM\r\n',
      ),
    );
    final document = IcalendarDocument.parse(source);
    final event = document.calendar.children.single;
    expect(event.one('X-UNKNOWN')!.parameters['KEY'], '"a;b"');
    expect(event.children.single.name, 'VALARM');
    expect(_read(source).master.title, 'One, two');
    expect(document.serialize(), source);
  });

  test('DATE, floating, UTC and quoted TZID remain different', () {
    CalendarTime parse(String line) =>
        parseCalendarTime(ContentProperty.parse(line));
    expect(parse('DTSTART;VALUE=DATE:20261026').kind, TemporalKind.date);
    expect(parse('DTSTART:20261026T090000').kind, TemporalKind.floating);
    expect(parse('DTSTART:20261026T090000Z').kind, TemporalKind.utc);
    final zoned = parse('DTSTART;TZID="Europe/Rome":20261026T090000');
    expect(zoned.tzid, 'Europe/Rome');
    expect(zoned.value.hour, 9);
    expect(
      () => parse('DTSTART;TZID=Europe/Rome:20261026T090000Z'),
      throwsFormatException,
    );
    expect(
      () => parse('DTSTART;VALUE=DATE;TZID=Europe/Rome:20261026'),
      throwsFormatException,
    );
    expect(() => parse('DTSTART:20260230T090000Z'), throwsFormatException);
    expect(() => parse('DTSTART:20261026T246000Z'), throwsFormatException);
  });

  test('series projection retains RDATE EXDATE and original moved identity', () {
    final source = _calendar(
      '${_event('RRULE:FREQ=DAILY;COUNT=3\r\nRDATE:20261030T090000Z,20261031T090000Z\r\nEXDATE:20261027T090000Z\r\n')}BEGIN:VEVENT\r\nUID:one@example.test\r\nRECURRENCE-ID:20261028T090000Z\r\nDTSTART:20261029T110000Z\r\nDTEND:20261029T120000Z\r\nSUMMARY:Moved\r\nEND:VEVENT\r\n',
    );
    final projection = _read(source);
    expect(projection.rdates.length, 2);
    expect(projection.exdates.single.value.day, 27);
    expect(projection.overrides.keys.single.value.day, 28);
    expect(projection.overrides.values.single.start!.value.day, 29);
    expect(projection.master.rrule, 'FREQ=DAILY;COUNT=3');
  });

  test('cancelled detached occurrence keeps its identity without invented times', () {
    final projection = _read(
      _calendar(
        '${_event('RRULE:FREQ=DAILY\r\n')}BEGIN:VEVENT\r\nUID:one@example.test\r\nRECURRENCE-ID:20261027T090000Z\r\nSTATUS:CANCELLED\r\nEND:VEVENT\r\n',
      ),
    );
    expect(projection.cancellations.single.value.day, 27);
    expect(projection.overrides, isEmpty);
  });

  test('embedded timezone and invitations are protected from implicit writes', () {
    final projection = _read(
      _calendar(
        'BEGIN:VTIMEZONE\r\nTZID:Private/Zone\r\nBEGIN:STANDARD\r\nDTSTART:19700101T000000\r\nTZOFFSETFROM:+0100\r\nTZOFFSETTO:+0100\r\nEND:STANDARD\r\nEND:VTIMEZONE\r\n${_event('ORGANIZER:mailto:organizer@example.test\r\nATTENDEE:mailto:person@example.test\r\n')}',
      ),
    );
    expect(projection.master.readOnly, true);
    expect(projection.canExpand, true);
    expect(projection.issues, contains('scheduling-protected'));
  });

  test('a DATE event without end lasts exactly one civil day', () {
    final projection = _read(
      _calendar(
        'BEGIN:VEVENT\r\nUID:date@example.test\r\nDTSTART;VALUE=DATE:20261026\r\nEND:VEVENT\r\n',
      ),
    );
    expect(projection.master.start!.kind, TemporalKind.date);
    expect(projection.master.end!.value, DateTime.utc(2026, 10, 27));
  });

  test(
    'VTODO DURATION is availability to deadline, never estimated effort',
    () {
      final projection = _read(
        _calendar(
          'BEGIN:VTODO\r\nUID:task@example.test\r\nSUMMARY:Task\r\nDTSTART:20261026T090000Z\r\nDURATION:PT45M\r\nEND:VTODO\r\n',
        ),
      );
      expect(projection.master.due!.value, DateTime.utc(2026, 10, 26, 9, 45));
      expect(projection.master.estimatedMinutes, isNull);
    },
  );

  test(
    'after-completion metadata is distinct from RRULE and effort is private',
    () {
      final projection = _read(
        _calendar(
          'BEGIN:VTODO\r\nUID:task@example.test\r\nSUMMARY:Filter\r\nDUE;VALUE=DATE:20261026\r\n'
          'X-CALENDAR-META-VERSION:1\r\nX-CALENDAR-REPEAT-MODE:AFTER-COMPLETION\r\nX-CALENDAR-REPEAT-INTERVAL:7\r\n'
          'X-CALENDAR-REPEAT-BASIS:CALENDAR-DAYS\r\nX-CALENDAR-REPEAT-TZID:Europe/Rome\r\nX-CALENDAR-CYCLE-ID:initial\r\n'
          'X-CALENDAR-ESTIMATED-DURATION:PT45M\r\nEND:VTODO\r\n',
        ),
      );
      expect(projection.master.completionRepeat!.interval, 7);
      expect(projection.master.rrule, isNull);
      expect(projection.master.estimatedMinutes, 45);
    },
  );

  test('unknown extension versions disable automatic advancement', () {
    final projection = _read(
      _calendar(
        'BEGIN:VTODO\r\nUID:task@example.test\r\nSUMMARY:Filter\r\n'
        'X-CALENDAR-META-VERSION:99\r\nX-CALENDAR-REPEAT-MODE:AFTER-COMPLETION\r\nEND:VTODO\r\n',
      ),
    );
    expect(projection.master.completionRepeat, isNull);
    expect(projection.master.readOnly, true);
    expect(projection.issues, contains('unknown-metadata-version'));
  });

  test(
    'ambiguous identities and multiple VCALENDAR roots cannot be imported',
    () {
      expect(
        () => _read(_calendar(_event('') + _event(''))),
        throwsA(isA<UnsupportedCalendarData>()),
      );
      expect(
        () => IcalendarDocument.parse(
          _calendar(_event('')) + _calendar(_event('')),
        ),
        throwsFormatException,
      );
      expect(
        () => ContentProperty.parse('DTSTART;TZID=A;TZID=B:20261026T090000'),
        throwsFormatException,
      );
    },
  );

  test(
    'temporal parameter edits retain unknown parameters and component data',
    () {
      final source = _calendar(
        _event(
          '',
          end: 'DTEND;TZID=Europe/Rome;X-PRIVATE=retain:20261026T100000',
        ),
      );
      final document = IcalendarDocument.parse(source);
      document.updateProperty(
        uid: 'one@example.test',
        property: 'DTEND',
        value: '20261027',
        parameterChanges: {'TZID': null, 'VALUE': 'DATE'},
      );
      expect(
        document.serialize(),
        contains('DTEND;X-PRIVATE=retain;VALUE=DATE:20261027'),
      );
      document.updateProperty(uid: 'one@example.test', property: 'SUMMARY');
      expect(document.calendar.children.single.one('SUMMARY'), isNull);
      expect(document.serialize(), contains('UID:one@example.test'));
      expect(
        () => document.updateProperty(
          uid: 'one@example.test',
          property: 'DTEND',
          value: '20261028',
          parameterChanges: {'X': 'bad\r\nUID:inject'},
        ),
        throwsArgumentError,
      );
    },
  );

  test(
    'unsupported time representations are explicit instead of normalized',
    () {
      expect(
        () => _read(_calendar(_event('', end: null))),
        throwsA(isA<UnsupportedCalendarData>()),
      );
      expect(
        () => parseCalendarTime(
          ContentProperty.parse('DTSTART:20261231T235960Z'),
        ),
        throwsA(isA<UnsupportedCalendarData>()),
      );
      expect(() => parsePositiveDuration('PT'), throwsFormatException);
      expect(() => parsePositiveDuration('P1DT'), throwsFormatException);
      expect(
        parsePositiveDuration('P1DT2H'),
        const Duration(days: 1, hours: 2),
      );
    },
  );
}
