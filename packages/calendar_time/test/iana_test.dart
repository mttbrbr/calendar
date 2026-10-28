import 'dart:convert';
import 'dart:io';

import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_time/calendar_time.dart';
import 'package:test/test.dart';

File _references() {
  var directory = Directory.current;
  while (true) {
    final file = File(
      '${directory.path}/packages/calendar_time/test/fixtures/iana_reference.json',
    );
    if (file.existsSync()) return file;
    if (directory.parent.path == directory.path) {
      throw StateError('Missing IANA reference fixture');
    }
    directory = directory.parent;
  }
}

void main() {
  test('all pinned IANA names match independent zic/zoneinfo reference vectors through 2099', () async {
    final reference =
        jsonDecode(await _references().readAsString()) as Map<String, dynamic>;
    expect(CalendarClock.ianaVersion, reference['version']);
    final clock = CalendarClock();
    final vectors = reference['vectors'] as List;
    expect(vectors.length, greaterThan(4000));
    for (final vector in vectors.cast<List>()) {
      final zone = vector[0] as String,
          instant = DateTime.parse(vector[1] as String);
      final actual = clock.display(CalendarTime.utc(instant), zone);
      expect(
        [
          actual.year,
          actual.month,
          actual.day,
          actual.hour,
          actual.minute,
          actual.second,
        ],
        vector[2],
        reason: '$zone at $instant',
      );
      expect(
        actual.timeZoneOffset.inSeconds,
        vector[3],
        reason: '$zone offset at $instant',
      );
    }
    expect(CalendarClock.timeZoneIds, hasLength(597));
  });
  test('future local appointments retain daylight time beyond the 32-bit transition horizon', () {
    final clock = CalendarClock();
    CalendarTime local(String zone) =>
        CalendarTime.civil(DateTime.utc(2040, 7, 15, 9), tzid: zone);
    expect(
      clock.instant(local('Europe/Rome'), displayZone: 'UTC'),
      DateTime.utc(2040, 7, 15, 7),
    );
    expect(
      clock.instant(local('America/New_York'), displayZone: 'UTC'),
      DateTime.utc(2040, 7, 15, 13),
    );
    expect(
      clock.instant(local('Australia/Sydney'), displayZone: 'UTC'),
      DateTime.utc(2040, 7, 14, 23),
    );
  });
  test('POSIX rules with extended transition times remain explicit RDATEs', () {
    final definition = CalendarClock.ianaDefinition('Asia/Jerusalem');
    expect(definition.observances.any((o) => o.rdates.length > 1000), true);
    final clock = CalendarClock(embeddedZones: [definition]);
    expect(
      clock.instant(
        CalendarTime.civil(DateTime.utc(2040, 7, 15, 9), tzid: definition.id),
        displayZone: 'UTC',
      ),
      DateTime.utc(2040, 7, 15, 6),
    );
  });
  test('far future annual rules preserve current published policy without a fixed-offset fallback', () {
    final clock = CalendarClock();
    final summer = CalendarTime.civil(
      DateTime.utc(2400, 7, 15, 9),
      tzid: 'Europe/Rome',
    );
    final winter = CalendarTime.civil(
      DateTime.utc(2400, 1, 15, 9),
      tzid: 'Europe/Rome',
    );
    expect(
      clock.instant(summer, displayZone: 'UTC'),
      DateTime.utc(2400, 7, 15, 7),
    );
    expect(
      clock.instant(winter, displayZone: 'UTC'),
      DateTime.utc(2400, 1, 15, 8),
    );
  });
}
