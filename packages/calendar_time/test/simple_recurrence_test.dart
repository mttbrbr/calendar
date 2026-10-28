import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_time/calendar_time.dart';
import 'package:test/test.dart';

void main() {
  test('authored monthly rules skip absent dates and complex rules cannot be downgraded', () {
    final rule = SimpleEventRecurrence(
      frequency: SimpleRecurrenceFrequency.monthly,
      count: 3,
    );
    final item = CalendarItem(
      id: 'monthly',
      uid: 'monthly@example.test',
      calendarId: 'local',
      kind: ItemKind.event,
      title: 'Month end',
      start: CalendarTime.utc(DateTime.utc(2026, 1, 31, 9)),
      end: CalendarTime.utc(DateTime.utc(2026, 1, 31, 10)),
      rrule: rule.toRRule(),
    );
    final occurrences = RecurrenceEngine(CalendarClock()).expand(
      item,
      from: DateTime.utc(2026),
      until: DateTime.utc(2027),
      displayZone: 'UTC',
    );
    expect(occurrences.map((o) => o.start.value.month), [1, 3, 5]);
    expect(
      SimpleEventRecurrence.tryParse('COUNT=3;INTERVAL=2;FREQ=WEEKLY')!
          .toRRule(),
      'FREQ=WEEKLY;INTERVAL=2;COUNT=3',
    );
    for (final text in [
      'FREQ=WEEKLY;BYDAY=MO,WE',
      'FREQ=DAILY;UNTIL=20261030T090000Z',
      'FREQ=MONTHLY;BYSETPOS=-1;BYDAY=MO',
      'FREQ=DAILY;INTERVAL=0',
      'FREQ=DAILY;COUNT=10000',
    ]) {
      expect(SimpleEventRecurrence.tryParse(text), isNull, reason: text);
    }
  });
}
