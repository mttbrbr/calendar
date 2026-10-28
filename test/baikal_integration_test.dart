import 'dart:io';

import 'package:calendar_caldav/calendar_caldav.dart';
import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_icalendar/calendar_icalendar.dart';
import 'package:calendar_store/calendar_store.dart';
import 'package:calendar_sync/calendar_sync.dart';
import 'package:test/test.dart';

void main() {
  final configured = Platform.environment['CALENDAR_BAIKAL_URL'];
  test(
    'Baikal real discovery, conditional writes, resource sync and embedded timezones',
    () async {
      final endpoint = Uri.parse(configured!);
      // This suite must never perform destructive probes against production.
      if (endpoint.scheme != 'http' ||
          endpoint.host != '127.0.0.1' ||
          endpoint.port != 8089 ||
          endpoint.path != '/dav.php/') {
        throw StateError('Only the isolated loopback lab is accepted');
      }
      final dav = CalDavClient(
        origin: endpoint,
        username: 'calendar-test',
        password: 'local-test-only',
        allowInsecureLoopback: true,
      );
      addTearDown(dav.close);
      final discovery = await dav.discoverAccount(endpoint);
      final collections = discovery.collections;
      expect(
        collections.where((c) => c.components.contains('VTODO')),
        isNotEmpty,
      );
      final events = collections.firstWhere(
        (c) => c.href.path.endsWith('/events/'),
      );
      final tasks = collections.firstWhere(
        (c) => c.href.path.endsWith('/tasks/'),
      );
      expect(events.components, {'VEVENT'});
      expect(tasks.components, {'VTODO'});
      expect(events.writable, isTrue);
      expect(events.privileges!.create, isTrue);
      expect(events.privileges!.modify, isTrue);
      expect(events.privileges!.delete, isTrue);
      final accountDatabase = CalendarDatabase.memory();
      try {
        final accountStore = DavAccountStore(
          accountDatabase,
          allowInsecureLoopback: true,
        );
        final saved = await persistDiscoveredAccount(
          store: accountStore,
          discovery: discovery,
          username: 'calendar-test',
        );
        final persisted = await DavResourceStore(accountDatabase)
            .collections(saved.id);
        expect(persisted.length, collections.length);
        expect(
          persisted.every((collection) => collection.privilegesKnown),
          true,
        );
        expect(persisted.every((collection) => collection.token == null), true);
        final refreshed = await persistDiscoveredAccount(
          store: accountStore,
          discovery: await dav.discoverAccount(endpoint),
          username: 'calendar-test',
          expectedRevision: 1,
        );
        expect(refreshed.id, saved.id);
        expect(refreshed.revision, 2);
      } finally {
        await accountDatabase.close();
      }
      final token = (await dav.sync(events.href)).token;
      final uid = 'calendar-probe-${newId()}@example.test';
      final href = events.href.resolve('calendar-probe-${newId()}.ics');
      var removed = false;
      try {
        final body =
            'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Calendar//Lab//EN\r\n'
            'BEGIN:VEVENT\r\nUID:$uid\r\nDTSTAMP:20261026T080000Z\r\n'
            'DTSTART:20261026T090000Z\r\nDTEND:20261026T100000Z\r\n'
            'SUMMARY:Probe\r\nX-CALENDAR-LAB:preserve-me\r\n'
            'BEGIN:VALARM\r\nTRIGGER:-PT15M\r\nACTION:DISPLAY\r\nDESCRIPTION:Reminder\r\nEND:VALARM\r\n'
            'END:VEVENT\r\nEND:VCALENDAR\r\n';
        await dav.put(href, body);
        var remote = await dav.get(href);
        expect(remote.etag, isNotNull);
        await expectLater(
          dav.put(href, body, etag: '"stale-etag"'),
          throwsA(
            isA<DavFailure>().having((e) => e.isConflict, 'conflict', true),
          ),
        );
        final document = IcalendarDocument.parse(remote.body);
        document.setText(uid: uid, property: 'SUMMARY', value: 'Updated probe');
        await dav.put(href, document.serialize(), etag: remote.etag);
        remote = await dav.get(href);
        expect(remote.body, contains('X-CALENDAR-LAB:preserve-me'));
        expect(remote.body, contains('BEGIN:VALARM'));
        expect(remote.body, contains('SUMMARY:Updated probe'));
        final missing = events.href.resolve(
          'calendar-probe-missing-${newId()}.ics',
        );
        final batch = await dav.multiget(events.href, [href, missing]);
        expect(batch.objects.single.href, href);
        expect(batch.objects.single.etag, remote.etag);
        expect(
          batch.objects.single.body,
          contains('X-CALENDAR-LAB:preserve-me'),
        );
        expect(batch.failures[missing], 404);
        final changed = await dav.sync(events.href, token: token);
        expect(
          changed.members.any((m) => m.href == href && !m.deleted),
          isTrue,
        );
        await dav.delete(href, etag: remote.etag!);
        removed = true;
        final deleted = await dav.sync(events.href, token: changed.token);
        expect(deleted.members.any((m) => m.href == href && m.deleted), isTrue);
      } finally {
        if (!removed) {
          try {
            final resource = await dav.get(href);
            await dav.delete(href, etag: resource.etag!);
          } on DavFailure catch (e) {
            if (e.status != 404) rethrow;
          }
        }
      }
      final taskUid = 'calendar-task-probe-${newId()}@example.test';
      final taskHref = tasks.href.resolve('calendar-task-probe-${newId()}.ics');
      await dav.put(
        taskHref,
        'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Calendar//Lab//EN\r\n'
        'BEGIN:VTODO\r\nUID:$taskUid\r\nDTSTAMP:20261026T080000Z\r\n'
        'DTSTART:20261026T000000Z\r\nDUE:20261026T235900Z\r\nRRULE:FREQ=WEEKLY;COUNT=3\r\nSUMMARY:Backup\r\n'
        'X-CALENDAR-ESTIMATED-DURATION:PT45M\r\nEND:VTODO\r\n'
        'BEGIN:VTODO\r\nUID:$taskUid\r\nDTSTAMP:20261026T100000Z\r\n'
        'RECURRENCE-ID:20261026T000000Z\r\nDTSTART:20261026T000000Z\r\nDUE:20261026T235900Z\r\n'
        'STATUS:COMPLETED\r\nCOMPLETED:20261026T100000Z\r\nSUMMARY:Backup\r\nEND:VTODO\r\nEND:VCALENDAR\r\n',
      );
      try {
        final remote = await dav.get(taskHref);
        expect(remote.body, contains('RECURRENCE-ID:20261026T000000Z'));
        expect(remote.body, contains('X-CALENDAR-ESTIMATED-DURATION:PT45M'));
      } finally {
        final remote = await dav.get(taskHref);
        await dav.delete(taskHref, etag: remote.etag!);
      }
      final zoneHref = events.href.resolve(
        'calendar-zone-probe-${newId()}.ics',
      );
      const zone =
          'BEGIN:VTIMEZONE\r\nTZID:Europe/Rome\r\n'
          'BEGIN:DAYLIGHT\r\nDTSTART:19960331T020000\r\nTZOFFSETFROM:+0100\r\nTZOFFSETTO:+0200\r\nRRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU\r\nEND:DAYLIGHT\r\n'
          'BEGIN:STANDARD\r\nDTSTART:19961027T030000\r\nTZOFFSETFROM:+0200\r\nTZOFFSETTO:+0100\r\nRRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU\r\nEND:STANDARD\r\nEND:VTIMEZONE\r\n';
      final zoneItem = CalendarItem(
        id: 'zone',
        uid: 'calendar-zone-${newId()}@example.test',
        calendarId: 'events',
        kind: ItemKind.event,
        title: 'DST fold',
        start: CalendarTime.civil(
          DateTime.utc(2026, 10, 25, 2, 30),
          tzid: 'Europe/Rome',
        ),
        end: CalendarTime.civil(
          DateTime.utc(2026, 10, 25, 3, 30),
          tzid: 'Europe/Rome',
        ),
      );
      final zoneBody = IcalendarWriter(timezoneDefinition: (_) => zone)
          .write(zoneItem, modifiedAt: DateTime.utc(2026, 10, 26));
      await dav.put(zoneHref, zoneBody);
      try {
        var remote = await dav.get(zoneHref);
        final projection = const IcalendarReader().read(
          remote.body,
          id: 'zone',
          calendarId: 'events',
        );
        expect(
          projection.clock.instant(
            projection.master.start!,
            displayZone: 'UTC',
          ),
          DateTime.utc(2026, 10, 25, 0, 30),
        );
        expect(
          projection.clock.instant(projection.master.end!, displayZone: 'UTC'),
          DateTime.utc(2026, 10, 25, 2, 30),
        );
        final edited = const IcalendarWriter().write(
          projection.master.copyWith(title: 'Preserved timezone'),
          modifiedAt: DateTime.utc(2026, 10, 26),
          baseBody: remote.body,
        );
        await dav.put(zoneHref, edited, etag: remote.etag);
        remote = await dav.get(zoneHref);
        expect(remote.body, contains(zone));
      } finally {
        final remote = await dav.get(zoneHref);
        await dav.delete(zoneHref, etag: remote.etag!);
      }
      final futureHref = events.href.resolve(
        'calendar-future-probe-${newId()}.ics',
      );
      final future = CalendarItem(
        id: 'future',
        uid: 'calendar-future-${newId()}@example.test',
        calendarId: 'events',
        kind: ItemKind.event,
        title: 'Future zoned recurrence',
        start: CalendarTime.civil(
          DateTime.utc(2040, 7, 15, 9),
          tzid: 'America/New_York',
        ),
        end: CalendarTime.civil(
          DateTime.utc(2040, 7, 15, 10),
          tzid: 'America/New_York',
        ),
        rrule: 'FREQ=WEEKLY;COUNT=3',
      );
      final futureBody = const IcalendarWriter().write(
        future,
        modifiedAt: DateTime.utc(2026, 10, 27),
      );
      await dav.put(futureHref, futureBody);
      try {
        final remote = await dav.get(futureHref);
        final projection = const IcalendarReader().read(
          remote.body,
          id: 'future',
          calendarId: 'events',
        );
        expect(projection.master.rrule, future.rrule);
        expect(projection.master.start!.tzid, 'America/New_York');
        expect(
          projection.clock.instant(
            projection.master.start!,
            displayZone: 'UTC',
          ),
          DateTime.utc(2040, 7, 15, 13),
        );
        expect(remote.body, contains('X-CALENDAR-TZDB-VERSION:2026e'));
      } finally {
        final remote = await dav.get(futureHref);
        await dav.delete(futureHref, etag: remote.etag!);
      }
      final database = CalendarDatabase.memory();
      final store = DavResourceStore(database);
      final coordinator = SyncCoordinator(store: store, transport: dav);
      final syncHref = events.href.resolve(
        'calendar-sync-probe-${newId()}.ics',
      );
      final syncUid = 'calendar-sync-probe-${newId()}@example.test';
      try {
        await store.addCollection(
          StoredCollection(
            id: 'events',
            accountId: 'lab',
            href: events.href.toString(),
            incremental: true,
            writable: true,
          ),
        );
        final body =
            'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Calendar//Lab//EN\r\n'
            'BEGIN:VEVENT\r\nUID:$syncUid\r\nDTSTAMP:20261026T080000Z\r\n'
            'DTSTART:20261026T090000Z\r\nDTEND:20261026T100000Z\r\nSUMMARY:Queued probe\r\n'
            'X-FOREIGN;PARAM=retained:untouched\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n';
        await store.stage(
          id: 'queued',
          collectionId: 'events',
          href: syncHref.toString(),
          body: body,
          expectedRevision: null,
        );
        await coordinator.synchronize('events');
        var stored = (await store.resource('queued'))!;
        expect(stored.dirty, false);
        expect(stored.baseEtag, (await dav.get(syncHref)).etag);
        final document = IcalendarDocument.parse(stored.body!);
        document.setText(
          uid: syncUid,
          property: 'SUMMARY',
          value: 'Offline edit',
        );
        await store.stage(
          id: stored.id,
          collectionId: 'events',
          href: stored.href,
          body: document.serialize(),
          expectedRevision: stored.revision,
        );
        await coordinator.synchronize('events');
        expect(
          (await dav.get(syncHref)).body,
          contains('SUMMARY:Offline edit'),
        );
        stored = (await store.resource('queued'))!;
        final external = IcalendarDocument.parse(stored.baseBody!);
        external.setText(
          uid: syncUid,
          property: 'SUMMARY',
          value: 'Other device',
        );
        await dav.put(syncHref, external.serialize(), etag: stored.baseEtag);
        await store.stage(
          id: stored.id,
          collectionId: 'events',
          href: stored.href,
          body: document.serialize().replaceFirst(
            'Offline edit',
            'Concurrent local',
          ),
          expectedRevision: stored.revision,
        );
        await coordinator.synchronize('events');
        final conflict = (await store.conflict('queued'))!;
        expect(conflict.localBody, contains('SUMMARY:Concurrent local'));
        expect(conflict.remoteBody, contains('SUMMARY:Other device'));
        stored = (await store.resource('queued'))!;
        await store.resolve(
          stored.id,
          expectedRevision: stored.revision,
          expectedRemoteEtag: conflict.remoteEtag,
          keepLocal: false,
        );
        final remote = await dav.get(syncHref);
        expect(remote.body, contains('X-FOREIGN;PARAM=retained:untouched'));
        await dav.delete(syncHref, etag: remote.etag!);
        await coordinator.synchronize('events');
        expect((await store.resource('queued'))!.body, isNull);
      } finally {
        try {
          final remote = await dav.get(syncHref);
          await dav.delete(syncHref, etag: remote.etag!);
        } on DavFailure catch (error) {
          if (error.status != 404) rethrow;
        }
        await database.close();
      }
    },
    skip: configured == null
        ? 'Opt-in: run tool/check-baikal.sh with the isolated lab.'
        : false,
  );
  test('app repository syncs two devices, preserves offline conflict and completes VTODO', () async {
    final endpoint = Uri.parse(configured!);
    if (endpoint.toString() != 'http://127.0.0.1:8089/dav.php/') {
      throw StateError('Only the isolated loopback lab is accepted');
    }
    final dav = CalDavClient(
      origin: endpoint,
      username: 'calendar-test',
      password: 'local-test-only',
      allowInsecureLoopback: true,
    );
    final discovery = await dav.discoverAccount(endpoint);
    final firstDb = CalendarDatabase.memory(),
        secondDb = CalendarDatabase.memory();
    final account1 = DavAccountStore(firstDb, allowInsecureLoopback: true);
    final account2 = DavAccountStore(secondDb, allowInsecureLoopback: true);
    final saved = await persistDiscoveredAccount(
      store: account1,
      discovery: discovery,
      username: 'calendar-test',
    );
    await persistDiscoveredAccount(
      store: account2,
      discovery: discovery,
      username: 'calendar-test',
    );
    final store1 = DavResourceStore(firstDb),
        store2 = DavResourceStore(secondDb);
    final doc1 = DavDocumentRepository(store1, account1),
        doc2 = DavDocumentRepository(store2, account2);
    final repo1 = LocalCalendarRepository(firstDb, remote: doc1),
        repo2 = LocalCalendarRepository(secondDb, remote: doc2);
    final sync1 = SyncCoordinator(store: store1, transport: dav),
        sync2 = SyncCoordinator(store: store2, transport: dav);
    final collections = await store1.collections(saved.id);
    final events = collections.firstWhere((c) => c.href.endsWith('/events/'));
    final tasks = collections.firstWhere((c) => c.href.endsWith('/tasks/'));
    final uid = 'app-probe-${newId()}@example.test',
        taskUid = 'app-task-${newId()}@example.test';
    final eventHref = Uri.parse(events.href).resolve(resourceNameForUid(uid));
    final taskHref = Uri.parse(tasks.href).resolve(resourceNameForUid(taskUid));
    try {
      await repo1.save(
        CalendarItem(
          id: newId(),
          uid: uid,
          calendarId: events.id,
          kind: ItemKind.event,
          title: 'Created offline in app',
          start: CalendarTime.utc(DateTime.utc(2026, 10, 26, 9)),
          end: CalendarTime.utc(DateTime.utc(2026, 10, 26, 10)),
        ),
      );
      expect((await store1.queueStatus(events.id)).pending, 1);
      await sync1.synchronize(events.id);
      await sync2.synchronize(events.id);
      var first = (await repo1.readItems()).singleWhere((e) => e.uid == uid);
      var second = (await repo2.readItems()).singleWhere((e) => e.uid == uid);
      expect(first.id, second.id);
      await repo1.save(
        first.copyWith(title: 'Device one offline'),
        expectedRevision: first.revision,
      );
      await repo2.save(
        second.copyWith(title: 'Device two'),
        expectedRevision: second.revision,
      );
      await sync2.synchronize(events.id);
      await sync1.synchronize(events.id);
      expect((await store1.queueStatus(events.id)).conflicts, 1);
      first = (await repo1.readItems()).singleWhere((e) => e.uid == uid);
      expect(first.title, 'Device one offline');
      final resource = (await store1.resources(events.id))
          .singleWhere((r) => r.href == eventHref.toString());
      final conflict = (await store1.conflict(resource.id))!;
      await store1.resolve(
        resource.id,
        expectedRevision: resource.revision,
        expectedRemoteEtag: conflict.remoteEtag,
        keepLocal: false,
      );
      expect(
        (await repo1.readItems()).singleWhere((e) => e.uid == uid).title,
        'Device two',
      );
      await repo1.save(
        CalendarItem(
          id: newId(),
          uid: taskUid,
          calendarId: tasks.id,
          kind: ItemKind.task,
          title: 'Task from app',
          estimatedMinutes: 45,
        ),
      );
      await sync1.synchronize(tasks.id);
      await sync2.synchronize(tasks.id);
      final task = (await repo2.readItems()).singleWhere(
        (e) => e.uid == taskUid,
      );
      await repo2.save(
        task.copyWith(completedAt: DateTime.utc(2026, 10, 26, 12)),
        expectedRevision: task.revision,
      );
      await sync2.synchronize(tasks.id);
      await sync1.synchronize(tasks.id);
      expect(
        (await repo1.readItems())
            .singleWhere((e) => e.uid == taskUid)
            .isCompleted,
        true,
      );
      first = (await repo1.readItems()).singleWhere((e) => e.uid == uid);
      await repo1.delete(first.id, expectedRevision: first.revision);
      await sync1.synchronize(events.id);
      await sync2.synchronize(events.id);
      expect((await repo2.readItems()).where((e) => e.uid == uid), isEmpty);
    } finally {
      for (final href in [eventHref, taskHref]) {
        try {
          final remote = await dav.get(href);
          await dav.delete(href, etag: remote.etag!);
        } on DavFailure catch (error) {
          if (error.status != 404) rethrow;
        }
      }
      await repo1.close();
      await repo2.close();
      dav.close();
    }
  }, skip: configured == null ? 'Opt-in isolated Baikal lab' : false);
}
