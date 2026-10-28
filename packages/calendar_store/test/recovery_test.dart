import 'dart:convert';
import 'dart:io';

import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_store/calendar_store.dart';
import 'package:calendar_time/calendar_time.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

CalendarItem _task(String id) => CalendarItem(
  id: id,
  uid: '$id@example.test',
  calendarId: 'tasks',
  kind: ItemKind.task,
  title: id,
  estimatedMinutes: 45,
  due: CalendarTime.date(2026, 10, 26),
  completionRepeat: CompletionRepeat(
    interval: 7,
    basis: RepeatBasis.calendarDays,
    tzid: 'Europe/Rome',
    cycle: 'initial',
  ),
);

File _legacyFixture({int version = 1}) {
  var directory = Directory.current;
  while (true) {
    final file = File.fromUri(
      directory.uri.resolve(
        'packages/calendar_store/test/fixtures/schema_v$version.sql',
      ),
    );
    if (file.existsSync()) return file;
    if (directory.parent.path == directory.path) {
      throw StateError('Missing frozen schema v1 fixture');
    }
    directory = directory.parent;
  }
}

void main() {
  late LocalCalendarRepository repository;
  setUp(() => repository = LocalCalendarRepository(CalendarDatabase.memory()));
  tearDown(() => repository.close());

  test(
    'backup restores task identity, blocks, history, preferences and search',
    () async {
      await repository.save(_task('filtro'));
      final task = (await repository.find('filtro'))!;
      await repository.save(
        CalendarItem(
          id: blockIdentity(task),
          uid: '${blockIdentity(task)}@example.test',
          calendarId: 'tasks',
          kind: ItemKind.block,
          title: 'Lavorare al filtro',
          parentUid: task.uid,
          occurrenceKey: 'initial',
          start: CalendarTime.civil(
            DateTime.utc(2026, 10, 26, 9),
            tzid: 'Europe/Rome',
          ),
          end: CalendarTime.civil(
            DateTime.utc(2026, 10, 26, 9, 45),
            tzid: 'Europe/Rome',
          ),
        ),
      );
      final plan = planCompletion(
        task,
        DateTime.utc(2026, 10, 26, 10),
        CalendarClock(),
      );
      await repository.applyCompletion(
        taskId: task.id,
        expectedCycle: plan.cycle,
        history: plan.history,
        next: plan.next,
      );
      await repository.writePreference('appearance.theme', 'dark');
      await repository.writePreference('calendar.zone', 'Europe/Rome');
      final backup = await repository.exportLocalBackup();
      Map<String, dynamic> intent(CalendarItem item) =>
          item.toJson()..remove('revision');
      final expectedItems = (await repository.readItems()).map(intent).toList();
      final expectedPreferences = await repository.readPreferences();
      await repository.close();
      final restored = LocalCalendarRepository(CalendarDatabase.memory());
      try {
        expect(await restored.restoreLocalBackup(backup), 3);
        expect((await restored.readItems()).map(intent), expectedItems);
        expect(await restored.readPreferences(), expectedPreferences);
        expect((await restored.search('lavorare')).single.kind, ItemKind.block);
        expect(
          (await restored.find(task.id))!.completionRepeat!.cycle,
          plan.next.completionRepeat!.cycle,
        );
      } finally {
        await restored.close();
      }
    },
  );

  test('restore never overwrites an existing archive', () async {
    await repository.save(_task('existing'));
    final backup = await repository.exportLocalBackup();
    await expectLater(repository.restoreLocalBackup(backup), throwsStateError);
    expect((await repository.readItems()).single.title, 'existing');
  });
  test(
    'large backup parsing crosses the isolate boundary without losing content',
    () async {
      final description = List.filled(20000, 'à🎉').join();
      await repository.save(_task('large').copyWith(description: description));
      final source = await repository.exportLocalBackup();
      final restored = LocalCalendarRepository(CalendarDatabase.memory());
      try {
        expect(await restored.restoreLocalBackup(source), 1);
        expect((await restored.find('large'))!.description, description);
        expect((await restored.search('large')).single.id, 'large');
      } finally {
        await restored.close();
      }
    },
  );

  test(
    'duplicate and unknown-version archives fail before modifying data',
    () async {
      final item = _task('duplicate').toJson();
      final duplicate = jsonEncode({
        'format': 'calendar-local-backup',
        'version': 1,
        'items': [item, item],
        'preferences': <String, String>{},
      });
      await expectLater(
        repository.restoreLocalBackup(duplicate),
        throwsFormatException,
      );
      final unknown = jsonEncode({
        'format': 'calendar-local-backup',
        'version': 99,
        'items': [item],
        'preferences': <String, String>{},
      });
      await expectLater(
        repository.restoreLocalBackup(unknown),
        throwsFormatException,
      );
      expect(await repository.readItems(), isEmpty);
    },
  );

  test(
    'restore failure rolls back items, preferences and FTS together',
    () async {
      final source = jsonEncode({
        'format': 'calendar-local-backup',
        'version': 1,
        'items': [_task('first').toJson(), _task('second').toJson()],
        'preferences': {'appearance.theme': 'dark'},
      });
      await repository.database.customStatement(
        "CREATE TRIGGER fail_restore BEFORE INSERT ON items WHEN NEW.title='second' BEGIN SELECT RAISE(ABORT, 'simulated failure'); END",
      );
      await expectLater(
        repository.restoreLocalBackup(source),
        throwsA(anything),
      );
      expect(await repository.readItems(), isEmpty);
      expect(await repository.search('first'), isEmpty);
      expect(await repository.readPreferences(), isEmpty);
    },
  );

  test('local backup explicitly rejects remote-backed records', () async {
    await repository.save(_task('remote'));
    await repository.bindRemote(
      'remote',
      href: 'https://example.test/cal/remote.ics',
      accountId: 'test',
    );
    await expectLater(repository.exportLocalBackup(), throwsStateError);
  });

  test('an update cannot mutate the UID behind its indexed identity', () async {
    await repository.save(_task('identity'));
    final original = (await repository.find('identity'))!;
    final edited = CalendarItem.fromJson(
      original.toJson()..['uid'] = 'another@example.test',
    );
    await expectLater(
      repository.save(edited, expectedRevision: original.revision),
      throwsArgumentError,
    );
    expect((await repository.find('identity'))!.uid, original.uid);
  });

  test(
    'read-only state cannot be bypassed by changing the incoming flag',
    () async {
      final locked = CalendarItem.fromJson(
        _task('locked').toJson()..['readOnly'] = true,
      );
      await repository.restoreLocalBackup(
        jsonEncode({
          'format': 'calendar-local-backup',
          'version': 1,
          'items': [locked.toJson()],
          'preferences': <String, String>{},
        }),
      );
      final stored = (await repository.find('locked'))!;
      final incoming = CalendarItem.fromJson(
        stored.toJson()
          ..['readOnly'] = false
          ..['title'] = 'bypass',
      );
      await expectLater(
        repository.save(incoming, expectedRevision: stored.revision),
        throwsStateError,
      );
      expect((await repository.find('locked'))!.title, 'locked');
    },
  );

  test('two simultaneous retries commit only one completion', () async {
    await repository.save(_task('simultaneous'));
    final task = (await repository.find('simultaneous'))!;
    final plan = planCompletion(
      task,
      DateTime.utc(2026, 10, 26, 10),
      CalendarClock(),
    );
    Future<void> complete() => repository.applyCompletion(
      taskId: task.id,
      expectedCycle: plan.cycle,
      history: plan.history,
      next: plan.next,
    );
    await Future.wait([complete(), complete()]);
    expect(
      (await repository.readItems()).where(
        (e) => e.kind == ItemKind.completion,
      ),
      hasLength(1),
    );
    expect((await repository.find(task.id))!.revision, 2);
  });

  test(
    'schema v1 upgrades without changing items, FTS or pending mutations',
    () async {
      await repository.close();
      final directory = await Directory.systemTemp.createTemp(
        'calendar-migration-',
      );
      final file = File('${directory.path}/legacy.sqlite');
      final fixture = _legacyFixture();
      final old = sqlite3.open(file.path);
      final task = _task('legacy').copyWith(revision: 1);
      try {
        old.execute(await fixture.readAsString());
        old.execute(
          'INSERT INTO items(id,uid,calendar_id,kind,title,description,location,payload,revision) VALUES(?,?,?,?,?,?,?,?,?)',
          [
            task.id,
            task.uid,
            task.calendarId,
            task.kind.name,
            task.title,
            '',
            '',
            task.encode(),
            1,
          ],
        );
        old.execute(
          'INSERT INTO item_search(id,title,description,location) VALUES(?,?,?,?)',
          [task.id, task.title, '', ''],
        );
        old.execute(
          "INSERT INTO outbox(id,item_id,operation,revision,body,base_etag,href) VALUES('queued',?,'put',1,?,'\"1\"','https://example.test/legacy.ics')",
          [task.id, task.encode()],
        );
      } finally {
        old.close();
      }
      final migrated = LocalCalendarRepository(CalendarDatabase.file(file));
      try {
        expect((await migrated.readItems()).single.encode(), task.encode());
        expect((await migrated.search('legacy')).single.id, task.id);
        expect(await migrated.readPreferences(), isEmpty);
        await migrated.writePreference('appearance.theme', 'dark');
        final pending = await migrated.database
            .customSelect('SELECT base_etag FROM outbox')
            .getSingle();
        expect(pending.read<String>('base_etag'), '"1"');
        final version = await migrated.database
            .customSelect('PRAGMA user_version')
            .getSingle();
        expect(version.read<int>('user_version'), 5);
      } finally {
        await migrated.close();
        await directory.delete(recursive: true);
      }
    },
  );
  test('schema v2 adds resource sync without resetting preferences or legacy queue', () async {
    final directory = await Directory.systemTemp.createTemp(
      'calendar-v2-migration-',
    );
    final file = File('${directory.path}/archive.sqlite');
    final legacy = sqlite3.open(file.path);
    try {
      legacy.execute(await _legacyFixture(version: 2).readAsString());
      legacy.execute(
        "INSERT INTO preferences(key,value) VALUES('appearance.theme','dark')",
      );
      legacy.execute(
        "INSERT INTO sync_state(key,value) VALUES('legacy-checkpoint','keep-me')",
      );
    } finally {
      legacy.close();
    }
    final migrated = LocalCalendarRepository(CalendarDatabase.file(file));
    try {
      expect((await migrated.readPreferences())['appearance.theme'], 'dark');
      expect(
        (await migrated.database
                .customSelect('SELECT value FROM sync_state')
                .getSingle())
            .read<String>('value'),
        'keep-me',
      );
      final resources = DavResourceStore(migrated.database);
      await resources.addCollection(
        const StoredCollection(
          id: 'test',
          accountId: 'account',
          href: 'https://example.test/cal/',
          incremental: true,
          writable: true,
        ),
      );
      expect(await resources.resources('test'), isEmpty);
      expect(
        (await migrated.database
                .customSelect('PRAGMA user_version')
                .getSingle())
            .read<int>('user_version'),
        5,
      );
    } finally {
      await migrated.close();
      await directory.delete(recursive: true);
    }
  });
}
