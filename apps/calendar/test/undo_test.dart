import 'package:calendar_app/undo.dart';
import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_store/calendar_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late LocalCalendarRepository repository;
  setUp(() => repository = LocalCalendarRepository(CalendarDatabase.memory()));
  tearDown(() => repository.close());
  CalendarTime at(int hour) =>
      CalendarTime.civil(DateTime.utc(2026, 10, 26, hour), tzid: 'Europe/Rome');
  Future<(CalendarItem, CalendarItem)> saveAndMove() async {
    await repository.save(
      CalendarItem(
        id: 'event',
        uid: 'event@example.test',
        calendarId: 'personal',
        kind: ItemKind.event,
        title: 'Meeting',
        start: at(9),
        end: at(10),
      ),
    );
    final before = (await repository.find('event'))!;
    final after = before.copyWith(start: at(11), end: at(12));
    await repository.save(after, expectedRevision: before.revision);
    return (before, after);
  }

  test('undo restores the times and keeps a later title edit', () async {
    final (before, after) = await saveAndMove();
    final current = (await repository.find('event'))!;
    await repository.save(
      current.copyWith(title: 'Renamed'),
      expectedRevision: current.revision,
    );
    expect(await revertMove(repository, before: before, after: after), isTrue);
    final restored = (await repository.find('event'))!;
    expect(restored.start, at(9));
    expect(restored.end, at(10));
    expect(restored.title, 'Renamed');
    expect(restored.revision, greaterThan(current.revision));
  });

  test('undo never overwrites a newer move', () async {
    final (before, after) = await saveAndMove();
    final current = (await repository.find('event'))!;
    await repository.save(
      current.copyWith(start: at(14), end: at(15)),
      expectedRevision: current.revision,
    );
    expect(await revertMove(repository, before: before, after: after), isFalse);
    final kept = (await repository.find('event'))!;
    expect(kept.start, at(14));
    expect(kept.end, at(15));
  });

  test('undo after a deletion does not resurrect the item', () async {
    final (before, after) = await saveAndMove();
    final current = (await repository.find('event'))!;
    await repository.delete('event', expectedRevision: current.revision);
    expect(await revertMove(repository, before: before, after: after), isFalse);
    expect(await repository.find('event'), isNull);
  });
}
