import 'dart:convert';

import 'package:calendar_icalendar/calendar_icalendar.dart';
import 'package:test/test.dart';

const source =
    'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nX-FOREIGN;P="https://example.test/a;b":opaque\r\n'
    'BEGIN:VTIMEZONE\r\nTZID:Private/Zone\r\nX-TRANSITION:untouched\r\nEND:VTIMEZONE\r\n'
    'BEGIN:VEVENT\r\nUID:series@example.test\r\nSUMMARY;LANGUAGE=it:Titolo\r\nDESCRIPTION:Una riga\r\n piegata\r\n'
    'X-OTHER;FOO=BAR:unknown\r\nBEGIN:VALARM\r\nACTION:DISPLAY\r\nDESCRIPTION:Alarm text\r\nEND:VALARM\r\nEND:VEVENT\r\n'
    'BEGIN:VEVENT\r\nUID:series@example.test\r\nRECURRENCE-ID:20261026T090000Z\r\nSUMMARY:Eccezione\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n';

void main() {
  test('an untouched document round-trips byte for byte', () {
    expect(IcalendarDocument.parse(source).serialize(), source);
  });
  test(
    'a master edit preserves unknown data, timezone, alarm and exception',
    () {
      final document = IcalendarDocument.parse(source);
      document.setText(
        uid: 'series@example.test',
        property: 'SUMMARY',
        value: 'Nuovo, titolo; sì',
      );
      expect(
        document.serialize(),
        source.replaceFirst(
          'SUMMARY;LANGUAGE=it:Titolo',
          r'SUMMARY;LANGUAGE=it:Nuovo\, titolo\; sì',
        ),
      );
    },
  );
  test('an occurrence edit affects only the specified recurrence identity', () {
    final document = IcalendarDocument.parse(source);
    document.setText(
      uid: 'series@example.test',
      property: 'SUMMARY',
      value: 'Spostata',
      recurrenceId: '20261026T090000Z',
    );
    expect(
      document.serialize(),
      source.replaceFirst('SUMMARY:Eccezione', 'SUMMARY:Spostata'),
    );
  });
  test('text escaping prevents content-line injection', () {
    final document = IcalendarDocument.parse(source);
    document.setText(
      uid: 'series@example.test',
      property: 'DESCRIPTION',
      value: 'hello\r\nATTENDEE:attacker@example.test',
    );
    expect(
      document.serialize(),
      contains(r'DESCRIPTION:hello\nATTENDEE:attacker@example.test'),
    );
    expect(
      () => document.setValue(
        uid: 'series@example.test',
        property: 'SUMMARY',
        value: 'x\r\nUID:evil',
      ),
      throwsArgumentError,
    );
  });
  test('folding respects UTF-8 octets without breaking a code point', () {
    final text = 'SUMMARY:${List.filled(60, '🎉à').join()}';
    final folded = foldLine(text);
    expect(
      folded.split('\r\n').every((line) => utf8.encode(line).length <= 75),
      isTrue,
    );
    expect(folded.replaceAll('\r\n ', ''), text);
  });
  test('quoted parameter separators are not parsed as line separators', () {
    final property = ContentProperty.parse(
      'ATTENDEE;CN="a:b;c":mailto:test@example.test',
    );
    expect(property.parameters['CN'], '"a:b;c"');
    expect(property.value, 'mailto:test@example.test');
  });
  test('malformed components cannot be silently rewritten', () {
    expect(
      () => IcalendarDocument.parse(
        'BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nEND:VTODO\r\nEND:VCALENDAR\r\n',
      ),
      throwsFormatException,
    );
    expect(() => IcalendarDocument.parse(' folded\r\n'), throwsFormatException);
  });
  test('duplicate identities are rejected by mutation', () {
    final duplicate = source.replaceFirst(
      'RECURRENCE-ID:20261026T090000Z\r\n',
      '',
    );
    expect(
      () => IcalendarDocument.parse(duplicate)
          .setText(uid: 'series@example.test', property: 'SUMMARY', value: 'x'),
      throwsStateError,
    );
  });
  test('unknown repeated parameters survive temporal parameter changes', () {
    final original =
        'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:one@example.test\r\n'
        'DTSTART;X-OWNER=first;X-OWNER=second;VALUE=DATE:20261026\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n';
    final document = IcalendarDocument.parse(original);
    expect(document.serialize(), original);
    document.updateProperty(
      uid: 'one@example.test',
      property: 'DTSTART',
      value: '20261026T090000Z',
      parameterChanges: {'VALUE': null, 'TZID': null},
    );
    expect(
      document.serialize(),
      contains('DTSTART;X-OWNER=first;X-OWNER=second:20261026T090000Z'),
    );
    final property = document.calendar.children.single.one('DTSTART')!;
    expect(property.parameterEntries.map((e) => e.value), ['first', 'second']);
  });
  test('large folded values remain intact while another field is edited', () {
    final description = 'DESCRIPTION:${List.filled(80000, 'abc').join()}';
    final folded = foldLine(description);
    final original =
        'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:one@example.test\r\nSUMMARY:Old\r\n$folded\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n';
    final document = IcalendarDocument.parse(original);
    expect(
      document.calendar.children.single.one('DESCRIPTION')!.value.length,
      240000,
    );
    document.setText(
      uid: 'one@example.test',
      property: 'SUMMARY',
      value: 'New',
    );
    expect(
      document.serialize(),
      original.replaceFirst('SUMMARY:Old', 'SUMMARY:New'),
    );
  });
  test('blank content is not a calendar document', () {
    expect(() => IcalendarDocument.parse('\r\n\r\n'), throwsFormatException);
  });
}
