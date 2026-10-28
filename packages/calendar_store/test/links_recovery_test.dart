import 'dart:convert';
import 'dart:io';

import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_store/calendar_store.dart';
import 'package:calendar_time/calendar_time.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

File _fixture() {
  var directory = Directory.current;
  while (true) {
    final file = File(
      '${directory.path}/packages/calendar_store/test/fixtures/schema_v3.sql',
    );
    if (file.existsSync()) return file;
    if (directory.parent.path == directory.path) {
      throw StateError('Missing frozen v3 schema');
    }
    directory = directory.parent;
  }
}

CalendarItem _task(String id) => CalendarItem(
  id: id,
  uid: '$id@example.test',
  calendarId: 'tasks',
  kind: ItemKind.task,
  title: id,
  due: CalendarTime.date(2026, 10, 27),
  completionRepeat: CompletionRepeat(
    interval: 7,
    basis: RepeatBasis.calendarDays,
    tzid: 'Europe/Rome',
    cycle: 'initial',
  ),
);
String _legacyInsert(Database database, CalendarItem item) {
  final payload = jsonEncode(
    item.copyWith(revision: 1).toJson()..remove('parentCalendarId'),
  );
  database.execute(
    'INSERT INTO items(id,uid,calendar_id,kind,title,description,location,payload,revision) VALUES(?,?,?,?,?,?,?,?,1)',
    [
      item.id,
      item.uid,
      item.calendarId,
      item.kind.name,
      item.title,
      item.description,
      item.location,
      payload,
    ],
  );
  database.execute(
    'INSERT INTO item_search(id,title,description,location) VALUES(?,?,?,?)',
    [item.id, item.title, item.description, item.location],
  );
  return payload;
}

void main() {
  CalendarItem blockFor(CalendarItem task, {int hour = 9}) => CalendarItem(
    id: blockIdentity(task),
    uid: '${blockIdentity(task)}@calendar.invalid',
    calendarId: task.calendarId,
    kind: ItemKind.block,
    title: task.title,
    parentUid: task.uid,
    parentCalendarId: task.calendarId,
    occurrenceKey: task.completionRepeat?.cycle ?? 'single',
    start: CalendarTime.utc(DateTime.utc(2026, 10, 27, hour)),
    end: CalendarTime.utc(DateTime.utc(2026, 10, 27, hour, 45)),
  );
  test('explicit replanning revives a deleted block and identical retries do not duplicate it', () async {
    final repository = LocalCalendarRepository(CalendarDatabase.memory());
    try {
      await repository.save(_task('plan'));
      final task = (await repository.find('plan'))!;
      final intent = blockFor(task);
      final first = await repository.scheduleBlock(
        taskId: task.id,
        expectedTaskRevision: task.revision,
        intent: intent,
        expectedBlockRevision: null,
      );
      final retry = await repository.scheduleBlock(
        taskId: task.id,
        expectedTaskRevision: task.revision,
        intent: intent,
        expectedBlockRevision: null,
      );
      expect(retry.revision, first.revision);
      await repository.delete(first.id, expectedRevision: first.revision);
      final revived = await repository.scheduleBlock(
        taskId: task.id,
        expectedTaskRevision: task.revision,
        intent: blockFor(task, hour: 11),
        expectedBlockRevision: null,
      );
      expect(revived.id, first.id);
      expect(revived.uid, first.uid);
      expect(revived.revision, 3);
      expect(revived.start!.value.hour, 11);
      expect(
        (await repository.readItems()).where(
          (item) => item.kind == ItemKind.block,
        ),
        hasLength(1),
      );
      expect((await repository.find(task.id))!.due, task.due);
    } finally {
      await repository.close();
    }
  });
  test(
    'replanning checks the task revision before changing any booking',
    () async {
      final repository = LocalCalendarRepository(CalendarDatabase.memory());
      try {
        await repository.save(_task('stale'));
        final task = (await repository.find('stale'))!;
        await repository.save(
          task.copyWith(title: 'Changed'),
          expectedRevision: task.revision,
        );
        await expectLater(
          repository.scheduleBlock(
            taskId: task.id,
            expectedTaskRevision: task.revision,
            intent: blockFor(task),
            expectedBlockRevision: null,
          ),
          throwsA(isA<RevisionConflict>()),
        );
        expect(
          (await repository.readItems()).where(
            (item) => item.kind == ItemKind.block,
          ),
          isEmpty,
        );
      } finally {
        await repository.close();
      }
    },
  );
  test('moving a local task updates links/history atomically while keeping booked time and UID', () async {
    final repository = LocalCalendarRepository(CalendarDatabase.memory());
    try {
      await repository.save(_task('move'));
      var task = (await repository.find('move'))!;
      final block = await repository.scheduleBlock(
        taskId: task.id,
        expectedTaskRevision: task.revision,
        intent: blockFor(task),
        expectedBlockRevision: null,
      );
      final plan = planCompletion(
        task,
        DateTime.utc(2026, 10, 27, 10),
        CalendarClock(),
      );
      await repository.applyCompletion(
        taskId: task.id,
        expectedCycle: plan.cycle,
        history: plan.history,
        next: plan.next,
      );
      task = (await repository.find(task.id))!;
      await repository.save(
        task.copyWith(calendarId: 'work'),
        expectedRevision: task.revision,
      );
      final moved = (await repository.find(task.id))!,
          scheduled = (await repository.find(block.id))!,
          history = (await repository.find(plan.history.id))!;
      expect(moved.calendarId, 'work');
      expect(scheduled.parentCalendarId, 'work');
      expect(history.parentCalendarId, 'work');
      expect(history.calendarId, 'work');
      expect(scheduled.calendarId, block.calendarId);
      expect(scheduled.start, block.start);
      expect(scheduled.uid, block.uid);
      expect(
        resolveLinkedTask(scheduled, await repository.readItems())!.id,
        task.id,
      );
      expect(history.completedAt, plan.history.completedAt);
    } finally {
      await repository.close();
    }
  });
  test(
    'failed linked history move rolls back task, bookings and search together',
    () async {
      final repository = LocalCalendarRepository(CalendarDatabase.memory());
      try {
        await repository.save(_task('rollback'));
        var task = (await repository.find('rollback'))!;
        final block = await repository.scheduleBlock(
          taskId: task.id,
          expectedTaskRevision: task.revision,
          intent: blockFor(task),
          expectedBlockRevision: null,
        );
        final plan = planCompletion(
          task,
          DateTime.utc(2026, 10, 27, 10),
          CalendarClock(),
        );
        await repository.applyCompletion(
          taskId: task.id,
          expectedCycle: plan.cycle,
          history: plan.history,
          next: plan.next,
        );
        task = (await repository.find(task.id))!;
        await repository.database.customStatement(
          "CREATE TRIGGER fail_history_move BEFORE UPDATE ON items WHEN OLD.kind='completion' BEGIN SELECT RAISE(ABORT,'fixture failure'); END",
        );
        await expectLater(
          repository.save(
            task.copyWith(calendarId: 'work'),
            expectedRevision: task.revision,
          ),
          throwsA(anything),
        );
        expect((await repository.find(task.id))!.calendarId, 'tasks');
        expect((await repository.find(block.id))!.parentCalendarId, 'tasks');
        expect((await repository.find(plan.history.id))!.calendarId, 'tasks');
        expect((await repository.search('rollback')).length, 3);
      } finally {
        await repository.close();
      }
    },
  );
  test(
    'a block in another task scope does not prevent deletion of a copied UID',
    () async {
      final repository = LocalCalendarRepository(CalendarDatabase.memory());
      try {
        final a = _task('original');
        final b = CalendarItem.fromJson(
          a.toJson()
            ..['id'] = 'copy'
            ..['calendarId'] = 'other',
        );
        await repository.save(a);
        await repository.save(b);
        final stored = (await repository.find(a.id))!;
        await repository.scheduleBlock(
          taskId: stored.id,
          expectedTaskRevision: stored.revision,
          intent: blockFor(stored),
          expectedBlockRevision: null,
        );
        await repository.delete(b.id, expectedRevision: 1);
        expect(await repository.find(b.id), isNull);
        await expectLater(
          repository.delete(a.id, expectedRevision: 1),
          throwsStateError,
        );
      } finally {
        await repository.close();
      }
    },
  );
  test(
    'v3 migration indexes links without rewriting items or in-flight wire jobs',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'calendar-v3-migration-',
      );
      final file = File('${directory.path}/archive.sqlite');
      final legacy = sqlite3.open(file.path);
      final task = _task('parent');
      final block = CalendarItem(
        id: 'old-block',
        uid: 'old-block@example.test',
        calendarId: 'tasks',
        kind: ItemKind.block,
        title: 'Legacy block',
        parentUid: task.uid,
        occurrenceKey: 'initial',
        start: CalendarTime.utc(DateTime.utc(2026, 10, 27, 9)),
        end: CalendarTime.utc(DateTime.utc(2026, 10, 27, 10)),
      );
      late String payload;
      try {
        legacy.execute(await _fixture().readAsString());
        _legacyInsert(legacy, task);
        payload = _legacyInsert(legacy, block);
        legacy.execute(
          "INSERT INTO dav_collections(id,account_id,href,incremental,writable) VALUES('cal','account','https://example.test/cal/',1,1)",
        );
        legacy.execute(
          "INSERT INTO dav_resources(id,collection_id,href,body,revision,synced_revision) VALUES('raw','cal','https://example.test/cal/one.ics','preserved-wire-intent',1,0)",
        );
        legacy.execute(
          "INSERT INTO dav_jobs(id,resource_id,revision,body,phase,attempts) VALUES('interrupted','raw',1,'preserved-wire-intent','writing',1)",
        );
      } finally {
        legacy.close();
      }
      final migrated = LocalCalendarRepository(CalendarDatabase.file(file));
      try {
        expect((await migrated.find(block.id))!.parentCalendarId, isNull);
        final row = await migrated.database
            .customSelect(
              "SELECT payload,parent_uid,occurrence_key FROM items WHERE id='old-block'",
            )
            .getSingle();
        expect(row.read<String>('payload'), payload);
        expect(row.read<String>('parent_uid'), task.uid);
        expect(row.read<String>('occurrence_key'), 'initial');
        expect((await migrated.search('legacy')).single.id, block.id);
        final job = await migrated.database
            .customSelect('SELECT body,phase,attempts FROM dav_jobs')
            .getSingle();
        expect(job.read<String>('body'), 'preserved-wire-intent');
        expect(job.read<String>('phase'), 'writing');
        expect(job.read<int>('attempts'), 1);
      } finally {
        await migrated.close();
        await directory.delete(recursive: true);
      }
    },
  );
  test('failed v3 migration rolls back DDL and can retry without deleting the archive', () async {
    final directory = await Directory.systemTemp.createTemp(
      'calendar-migration-retry-',
    );
    final file = File('${directory.path}/archive.sqlite');
    final legacy = sqlite3.open(file.path);
    try {
      legacy.execute(await _fixture().readAsString());
      legacy.execute(
        "INSERT INTO items(id,uid,calendar_id,kind,title,description,location,payload,revision) VALUES('broken','broken@example.test','tasks','task','broken','','','not-json',1)",
      );
    } finally {
      legacy.close();
    }
    final failed = LocalCalendarRepository(CalendarDatabase.file(file));
    await expectLater(failed.readItems(), throwsA(anything));
    await failed.close();
    final recovered = sqlite3.open(file.path);
    try {
      expect(recovered.select('PRAGMA user_version').single['user_version'], 3);
      expect(
        recovered
            .select('PRAGMA table_info(items)')
            .any((row) => row['name'] == 'parent_uid'),
        false,
      );
      expect(
        recovered.select('SELECT payload FROM items').single['payload'],
        'not-json',
      );
      recovered.execute('UPDATE items SET payload=?', [
        _task('broken').copyWith(revision: 1).encode(),
      ]);
    } finally {
      recovered.close();
    }
    final retried = LocalCalendarRepository(CalendarDatabase.file(file));
    try {
      expect((await retried.readItems()).single.id, 'broken');
    } finally {
      await retried.close();
      await directory.delete(recursive: true);
    }
  });
  test(
    'copied recurring UIDs complete independently in different calendars',
    () async {
      final repository = LocalCalendarRepository(CalendarDatabase.memory());
      try {
        final a = _task('a');
        final b = CalendarItem.fromJson(
          a.toJson()
            ..['id'] = 'b'
            ..['calendarId'] = 'tasks-b',
        );
        await repository.save(a);
        await repository.save(b);
        for (final id in ['a', 'b']) {
          final task = (await repository.find(id))!;
          final plan = planCompletion(
            task,
            DateTime.utc(2026, 10, 27, 9),
            CalendarClock(),
          );
          await repository.applyCompletion(
            taskId: task.id,
            expectedCycle: plan.cycle,
            history: plan.history,
            next: plan.next,
          );
        }
        final histories = (await repository.readItems())
            .where((item) => item.kind == ItemKind.completion)
            .toList();
        expect(histories, hasLength(2));
        expect(histories.map((e) => e.id).toSet(), hasLength(2));
        expect(histories.map((e) => e.parentCalendarId).toSet(), {
          'tasks',
          'tasks-b',
        });
      } finally {
        await repository.close();
      }
    },
  );
  test(
    'an identical completion retry finds a legacy history by calendar and UID',
    () async {
      final repository = LocalCalendarRepository(CalendarDatabase.memory());
      try {
        await repository.save(_task('legacy'));
        final task = (await repository.find('legacy'))!;
        final plan = planCompletion(
          task,
          DateTime.utc(2026, 10, 27, 9),
          CalendarClock(),
        );
        await repository.applyCompletion(
          taskId: task.id,
          expectedCycle: plan.cycle,
          history: plan.history,
          next: plan.next,
        );
        final old = plan.history.toJson()
          ..['id'] = plan.history.uid
          ..['parentCalendarId'] = null
          ..['revision'] = 1;
        await repository.database.customStatement(
          'UPDATE items SET id=?,payload=?,parent_calendar_id=NULL WHERE uid=?',
          [plan.history.uid, jsonEncode(old), plan.history.uid],
        );
        await repository.database.customStatement(
          'UPDATE item_search SET id=? WHERE id=?',
          [plan.history.uid, plan.history.id],
        );
        await repository.applyCompletion(
          taskId: task.id,
          expectedCycle: plan.cycle,
          history: plan.history,
          next: plan.next,
        );
        expect((await repository.find(task.id))!.revision, 2);
        expect(
          (await repository.readItems()).where(
            (item) => item.kind == ItemKind.completion,
          ),
          hasLength(1),
        );
      } finally {
        await repository.close();
      }
    },
  );
}
