import 'dart:io';

import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_store/calendar_store.dart';
import 'package:calendar_time/calendar_time.dart';
import 'package:drift/drift.dart' show Variable;
import 'package:test/test.dart';

CalendarItem task({String id = 'task', bool repeat = false}) => CalendarItem(
  id: id,
  uid: '$id@example.test',
  calendarId: 'local',
  kind: ItemKind.task,
  title: 'Pulire il filtro',
  description: 'Manutenzione',
  location: 'Caffè',
  estimatedMinutes: 45,
  due: CalendarTime.date(2026, 10, 26),
  completionRepeat: repeat
      ? CompletionRepeat(
          interval: 7,
          basis: RepeatBasis.calendarDays,
          tzid: 'Europe/Rome',
          cycle: 'cycle-1',
        )
      : null,
);

void main() {
  late LocalCalendarRepository repository;
  setUp(() => repository = LocalCalendarRepository(CalendarDatabase.memory()));
  tearDown(() => repository.close());

  test('persists data across process-equivalent reopen', () async {
    await repository.close();
    final directory = await Directory.systemTemp.createTemp('calendar-store-');
    final file = File('${directory.path}/calendar.sqlite');
    try {
      final first = LocalCalendarRepository(CalendarDatabase.file(file));
      await first.save(task());
      await first.close();
      final reopened = LocalCalendarRepository(CalendarDatabase.file(file));
      expect((await reopened.readItems()).single.title, 'Pulire il filtro');
      await reopened.close();
    } finally {
      await directory.delete(recursive: true);
    }
  });
  test('stale writers cannot overwrite a newer local revision', () async {
    await repository.save(task());
    final item = (await repository.readItems()).single;
    await repository.save(
      item.copyWith(title: 'Updated'),
      expectedRevision: item.revision,
    );
    await expectLater(
      repository.save(
        item.copyWith(title: 'Stale'),
        expectedRevision: item.revision,
      ),
      throwsA(isA<RevisionConflict>()),
    );
    expect((await repository.readItems()).single.title, 'Updated');
  });
  test('outbox and item edit are committed atomically', () async {
    await repository.save(task());
    await repository.bindRemote(
      'task',
      href: 'https://example.test/cal/task.ics',
      accountId: 'account',
      etag: '"1"',
      baseBody: 'original',
    );
    final current = (await repository.readItems()).single;
    await repository.save(
      current.copyWith(title: 'Queued'),
      expectedRevision: current.revision,
    );
    final rows = await repository.database
        .customSelect('SELECT * FROM outbox')
        .get();
    expect(rows.single.read<String>('base_etag'), '"1"');
    expect(rows.single.read<int>('revision'), 2);
    expect(
      CalendarItem.decode(rows.single.read<String>('body')).title,
      'Queued',
    );
  });
  test('an outbox failure rolls back the item and its search index', () async {
    await repository.save(task());
    await repository.bindRemote(
      'task',
      href: 'https://example.test/cal/task.ics',
      accountId: 'account',
    );
    await repository.database.customStatement(
      "CREATE TRIGGER fail_queue BEFORE INSERT ON outbox BEGIN SELECT RAISE(ABORT, 'simulated failure'); END",
    );
    final current = (await repository.readItems()).single;
    await expectLater(
      repository.save(
        current.copyWith(title: 'Must roll back'),
        expectedRevision: current.revision,
      ),
      throwsA(anything),
    );
    expect((await repository.readItems()).single.title, 'Pulire il filtro');
    expect(await repository.search('Must'), isEmpty);
  });
  test('completion retry cannot advance a cycle twice', () async {
    await repository.save(task(repeat: true));
    final current = (await repository.readItems()).single;
    final plan = planCompletion(
      current,
      DateTime.utc(2026, 10, 26, 10),
      CalendarClock(),
    );
    Future<void> apply() => repository.applyCompletion(
      taskId: current.id,
      expectedCycle: plan.cycle,
      history: plan.history,
      next: plan.next,
    );
    await apply();
    await apply();
    final items = await repository.readItems();
    expect(items.where((e) => e.kind == ItemKind.completion).length, 1);
    expect(items.singleWhere((e) => e.isTask).revision, 2);
  });
  test(
    'different completions of the same cycle are preserved as a conflict',
    () async {
      await repository.save(task(repeat: true));
      final current = (await repository.readItems()).single;
      final a = planCompletion(
        current,
        DateTime.utc(2026, 10, 26, 10),
        CalendarClock(),
      );
      final b = planCompletion(
        current,
        DateTime.utc(2026, 10, 27, 10),
        CalendarClock(),
      );
      await repository.applyCompletion(
        taskId: current.id,
        expectedCycle: a.cycle,
        history: a.history,
        next: a.next,
      );
      await expectLater(
        repository.applyCompletion(
          taskId: current.id,
          expectedCycle: b.cycle,
          history: b.history,
          next: b.next,
        ),
        throwsA(isA<RevisionConflict>()),
      );
      expect(
        (await repository.readItems())
            .where((e) => e.kind == ItemKind.completion)
            .length,
        1,
      );
    },
  );
  test(
    'FTS searches descriptions and places without SQL or FTS injection',
    () async {
      await repository.save(task());
      expect((await repository.search('caffe')).single.id, 'task');
      expect((await repository.search('manutenzione')).single.id, 'task');
      expect(await repository.search('" OR 1=1 --'), isEmpty);
    },
  );
  test(
    'deletions retain tombstones and queue the conditional delete',
    () async {
      await repository.save(task());
      await repository.bindRemote(
        'task',
        href: 'https://example.test/cal/task.ics',
        accountId: 'account',
        etag: '"1"',
      );
      await repository.delete('task', expectedRevision: 1);
      expect(await repository.readItems(), isEmpty);
      final row = await repository.database
          .customSelect(
            'SELECT * FROM items WHERE id = ?',
            variables: [const Variable('task')],
          )
          .getSingle();
      expect(row.read<int>('deleted'), 1);
      final queue = await repository.database
          .customSelect('SELECT operation FROM outbox')
          .getSingle();
      expect(queue.read<String>('operation'), 'delete');
    },
  );
}
