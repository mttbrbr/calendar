import 'package:calendar_domain/calendar_domain.dart';
import 'package:test/test.dart';

void main() {
  test('civil dates reject normalization and retain date-only identity', () {
    expect(() => CalendarTime.date(2026, 2, 30), throwsArgumentError);
    final value = CalendarTime.date(2026, 10, 25);
    expect(CalendarTime.fromJson(value.toJson()), value);
    expect(value.kind, TemporalKind.date);
  });
  test('floating, UTC and zoned values remain distinct after persistence', () {
    final fields = DateTime.utc(2026, 10, 25, 2, 30);
    final values = [
      CalendarTime.civil(fields),
      CalendarTime.utc(fields),
      CalendarTime.civil(fields, tzid: 'Europe/Rome'),
    ];
    expect(values.toSet().length, 3);
    for (final value in values) {
      expect(CalendarTime.fromJson(value.toJson()), value);
    }
  });
  test('task availability is not a booking and estimate is independent', () {
    final task = CalendarItem(
      id: 'a',
      uid: 'a@example.test',
      calendarId: 'local',
      kind: ItemKind.task,
      title: 'Presentation',
      estimatedMinutes: 45,
    );
    expect(task.start, isNull);
    expect(task.end, isNull);
    expect(task.due, isNull);
    expect(CalendarItem.decode(task.encode()).estimatedMinutes, 45);
  });
  test(
    'RRULE needs an anchor and cannot represent completion-relative repeat',
    () {
      expect(
        () => CalendarItem(
          id: 'a',
          uid: 'a',
          calendarId: 'local',
          kind: ItemKind.task,
          title: 'Backup',
          rrule: 'FREQ=WEEKLY',
        ),
        throwsArgumentError,
      );
      expect(
        () => CalendarItem(
          id: 'a',
          uid: 'a',
          calendarId: 'local',
          kind: ItemKind.task,
          title: 'Backup',
          start: CalendarTime.date(2026, 10, 26),
          due: CalendarTime.date(2026, 10, 27),
          rrule: 'FREQ=WEEKLY',
          completionRepeat: CompletionRepeat(
            interval: 7,
            basis: RepeatBasis.calendarDays,
            tzid: 'Europe/Rome',
            cycle: 'c',
          ),
        ),
        throwsArgumentError,
      );
    },
  );
  test('deadline must follow availability with compatible value types', () {
    expect(
      () => CalendarItem(
        id: 'a',
        uid: 'a',
        calendarId: 'local',
        kind: ItemKind.task,
        title: 'Backup',
        start: CalendarTime.date(2026, 10, 26),
        due: CalendarTime.date(2026, 10, 26),
      ),
      throwsArgumentError,
    );
  });
  test('copy can explicitly remove optional time fields', () {
    final task = CalendarItem(
      id: 'a',
      uid: 'a',
      calendarId: 'local',
      kind: ItemKind.task,
      title: 'Backup',
      due: CalendarTime.date(2026, 10, 26),
    );
    expect(task.copyWith(due: null).due, isNull);
  });
  test('UUID identities are unique and independent of event times', () {
    final values = {for (var i = 0; i < 1000; i++) newId()};
    expect(values.length, 1000);
    expect(
      values.every(
        (v) => RegExp(r'^[a-f0-9-]{14}4[a-f0-9-]{3}-[89ab]').hasMatch(v),
      ),
      isTrue,
    );
  });
  test(
    'scoped links resolve copied UIDs without choosing the wrong calendar',
    () {
      CalendarItem task(String scope) => CalendarItem(
        id: scope,
        uid: 'copied@example.test',
        calendarId: scope,
        kind: ItemKind.task,
        title: scope,
      );
      final a = task('a'), b = task('b');
      CalendarItem history(String? scope) => CalendarItem(
        id: 'history',
        uid: 'history@example.test',
        calendarId: 'events',
        kind: ItemKind.completion,
        title: 'Done',
        parentUid: a.uid,
        parentCalendarId: scope,
        occurrenceKey: 'cycle',
        completedAt: DateTime.utc(2026, 10, 27),
      );
      expect(resolveLinkedTask(history('a'), [a, b])!.id, a.id);
      expect(resolveLinkedTask(history(null), [a, b]), isNull);
      expect(resolveLinkedTask(history(null), [a])!.id, a.id);
      final index = TaskReferenceIndex([a, b]);
      expect(index.resolve(history('b'))!.id, b.id);
      expect(index.resolve(history(null)), isNull);
      expect(CalendarItem.decode(history('a').encode()).parentCalendarId, 'a');
      expect(index.resolve(history('missing')), isNull);
    },
  );
}
