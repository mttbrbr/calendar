import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_time/calendar_time.dart';
import 'package:test/test.dart';

EmbeddedTimeZone _europe() => EmbeddedTimeZone(
  id: 'Custom/Europe',
  observances: [
    ZoneObservance(
      start: DateTime.utc(1996, 3, 31, 2),
      offsetFrom: const Duration(hours: 1),
      offsetTo: const Duration(hours: 2),
      daylight: true,
      rrule: 'FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU',
    ),
    ZoneObservance(
      start: DateTime.utc(1996, 10, 27, 3),
      offsetFrom: const Duration(hours: 2),
      offsetTo: const Duration(hours: 1),
      daylight: false,
      rrule: 'FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU',
    ),
  ],
);
CalendarTime _local(int year, int month, int day, int hour, int minute) =>
    CalendarTime.civil(
      DateTime.utc(year, month, day, hour, minute),
      tzid: 'Custom/Europe',
    );

void main() {
  test(
    'embedded annual rules resolve explicit folds and gaps by RFC rules',
    () {
      final clock = CalendarClock(embeddedZones: [_europe()]);
      expect(
        clock.instant(_local(2026, 10, 25, 2, 30), displayZone: 'UTC'),
        DateTime.utc(2026, 10, 25, 0, 30),
      );
      expect(
        clock.instant(_local(2026, 3, 29, 2, 30), displayZone: 'UTC'),
        DateTime.utc(2026, 3, 29, 1, 30),
      );
      expect(
        clock.exists(_local(2026, 3, 29, 2, 30), displayZone: 'UTC'),
        false,
      );
      expect(
        clock.instant(_local(2026, 7, 1, 9, 0), displayZone: 'UTC'),
        DateTime.utc(2026, 7, 1, 7),
      );
      expect(
        clock.instant(_local(2026, 12, 1, 9, 0), displayZone: 'UTC'),
        DateTime.utc(2026, 12, 1, 8),
      );
    },
  );
  test(
    'same TZID in different resources never changes global IANA resolution',
    () {
      EmbeddedTimeZone fixed(int hours) => EmbeddedTimeZone(
        id: 'Europe/Rome',
        observances: [
          ZoneObservance(
            start: DateTime.utc(1970),
            offsetFrom: Duration(hours: hours),
            offsetTo: Duration(hours: hours),
            daylight: false,
          ),
        ],
      );
      final value = CalendarTime.civil(
        DateTime.utc(2026, 10, 26, 9),
        tzid: 'Europe/Rome',
      );
      final first = CalendarClock(embeddedZones: [fixed(3)]),
          second = CalendarClock(embeddedZones: [fixed(4)]);
      expect(
        first.instant(value, displayZone: 'UTC'),
        DateTime.utc(2026, 10, 26, 6),
      );
      expect(
        second.instant(value, displayZone: 'UTC'),
        DateTime.utc(2026, 10, 26, 5),
      );
      expect(
        CalendarClock().instant(value, displayZone: 'UTC'),
        DateTime.utc(2026, 10, 26, 8),
      );
    },
  );
  test('UTC UNTIL ends an observance before a later policy era takes over', () {
    final zone = EmbeddedTimeZone(
      id: 'Custom/US',
      observances: [
        ZoneObservance(
          start: DateTime.utc(1996, 4, 7, 2),
          offsetFrom: const Duration(hours: -5),
          offsetTo: const Duration(hours: -4),
          daylight: true,
          rrule: 'FREQ=YEARLY;BYMONTH=4;BYDAY=1SU;UNTIL=20060402T070000Z',
        ),
        ZoneObservance(
          start: DateTime.utc(1996, 10, 27, 2),
          offsetFrom: const Duration(hours: -4),
          offsetTo: const Duration(hours: -5),
          daylight: false,
          rrule: 'FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU;UNTIL=20061029T060000Z',
        ),
        ZoneObservance(
          start: DateTime.utc(2007, 3, 11, 2),
          offsetFrom: const Duration(hours: -5),
          offsetTo: const Duration(hours: -4),
          daylight: true,
          rrule: 'FREQ=YEARLY;BYMONTH=3;BYDAY=2SU',
        ),
        ZoneObservance(
          start: DateTime.utc(2007, 11, 4, 2),
          offsetFrom: const Duration(hours: -4),
          offsetTo: const Duration(hours: -5),
          daylight: false,
          rrule: 'FREQ=YEARLY;BYMONTH=11;BYDAY=1SU',
        ),
      ],
    );
    final clock = CalendarClock(embeddedZones: [zone]);
    DateTime instant(int year) => clock.instant(
      CalendarTime.civil(DateTime.utc(year, 3, 15, 9), tzid: zone.id),
      displayZone: 'UTC',
    );
    expect(instant(2006), DateTime.utc(2006, 3, 15, 14));
    expect(instant(2007), DateTime.utc(2007, 3, 15, 13));
  });
  test('RDATE observances and prehistory offsets are retained', () {
    final zone = EmbeddedTimeZone(
      id: 'Custom/Shift',
      observances: [
        ZoneObservance(
          start: DateTime.utc(2026, 3, 1, 2),
          offsetFrom: const Duration(hours: 1),
          offsetTo: const Duration(hours: 2),
          daylight: true,
          rdates: [DateTime.utc(2027, 3, 1, 2)],
        ),
        ZoneObservance(
          start: DateTime.utc(2026, 10, 1, 3),
          offsetFrom: const Duration(hours: 2),
          offsetTo: const Duration(hours: 1),
          daylight: false,
          rdates: [DateTime.utc(2027, 10, 1, 3)],
        ),
      ],
    );
    final clock = CalendarClock(embeddedZones: [zone]);
    DateTime instant(int year, int month) => clock.instant(
      CalendarTime.civil(DateTime.utc(year, month, 1, 9), tzid: zone.id),
      displayZone: 'UTC',
    );
    expect(instant(1900, 1), DateTime.utc(1900, 1, 1, 8));
    expect(instant(2027, 7), DateTime.utc(2027, 7, 1, 7));
  });
  test(
    'unsupported observance rules and inconsistent chains fail explicitly',
    () {
      CalendarClock clock(String rule) => CalendarClock(
        embeddedZones: [
          EmbeddedTimeZone(
            id: 'Custom/Bad',
            observances: [
              ZoneObservance(
                start: DateTime.utc(2026),
                offsetFrom: Duration.zero,
                offsetTo: const Duration(hours: 1),
                daylight: false,
                rrule: rule,
              ),
            ],
          ),
        ],
      );
      final time = CalendarTime.civil(
        DateTime.utc(2026, 10, 26),
        tzid: 'Custom/Bad',
      );
      expect(
        () => clock('FREQ=DAILY').instant(time, displayZone: 'UTC'),
        throwsA(isA<UnsupportedRecurrence>()),
      );
      expect(
        () =>
            clock('FREQ=YEARLY;UNTIL=20270101T000000')
                .instant(time, displayZone: 'UTC'),
        throwsFormatException,
      );
      expect(
        () => clock('FREQ=YEARLY').instant(time, displayZone: 'UTC'),
        throwsA(isA<UnsupportedRecurrence>()),
      );
    },
  );
}
