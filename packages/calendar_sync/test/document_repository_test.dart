import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_store/calendar_store.dart';
import 'package:calendar_sync/calendar_sync.dart';
import 'package:calendar_time/calendar_time.dart';
import 'package:test/test.dart';

const account = StoredAccount(
  id: 'fixture',
  identityUri: 'https://example.test/principal/',
  endpoint: 'https://example.test/dav/',
  username: 'fixture',
  credentialKey: 'fixture',
);
const collection = StoredCollection(
  id: 'remote-events',
  accountId: 'fixture',
  href: 'https://example.test/cal/events/',
  incremental: true,
  writable: true,
  components: {'VEVENT', 'VTODO'},
);
const source =
    'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:series@example.test\r\n'
    'DTSTART:20261026T090000Z\r\nDTEND:20261026T100000Z\r\nSUMMARY:Original\r\n'
    'RRULE:FREQ=DAILY;COUNT=3\r\nEXDATE:20261027T090000Z\r\nX-FOREIGN;CUSTOM=1:keep\r\n'
    'BEGIN:VALARM\r\nACTION:DISPLAY\r\nTRIGGER:-PT15M\r\nDESCRIPTION:Reminder\r\nEND:VALARM\r\nEND:VEVENT\r\n'
    'BEGIN:VEVENT\r\nUID:series@example.test\r\nRECURRENCE-ID:20261028T090000Z\r\n'
    'DTSTART:20261028T110000Z\r\nDTEND:20261028T120000Z\r\nSUMMARY:Exception\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n';

void main() {
  late CalendarDatabase database;
  late DavResourceStore store;
  late DavAccountStore accounts;
  late DavDocumentRepository documents;
  late LocalCalendarRepository repository;
  final now = DateTime.utc(2026, 10, 26);
  Future<void> ingest(List<RemoteResourceChange> changes) async {
    await store.acquire(collection.id, 'test-worker', now);
    await store.applyRemotePage(
      collection.id,
      'test-worker',
      now,
      changes: changes,
    );
    await store.release(collection.id, 'test-worker');
  }

  setUp(() async {
    database = CalendarDatabase.memory();
    store = DavResourceStore(database);
    accounts = DavAccountStore(database);
    await accounts.register(account, [collection], expectedRevision: null);
    documents = DavDocumentRepository(store, accounts);
    repository = LocalCalendarRepository(database, remote: documents);
  });
  tearDown(() => repository.close());

  test('remote app view preserves exceptions and unknown fields; failed queue write rolls back intent', () async {
    await ingest([
      RemoteResourceChange('${collection.href}one.ics', source, '"v1"'),
    ]);
    final item = (await repository.readItems()).single;
    final window = projectCalendarWindow(
      series: documents.series.values,
      from: now,
      until: now.add(const Duration(days: 4)),
      displayZone: 'UTC',
    );
    expect(window.entries.map((e) => e.item.title), ['Original', 'Exception']);
    expect(window.entries.last.when.value.hour, 11);
    final stable = documents.series;
    expect(identical(item, (await repository.readItems()).single), true);
    expect(identical(stable, documents.series), true);
    await repository.save(
      item.copyWith(title: 'Edited offline'),
      expectedRevision: item.revision,
    );
    final wire = (await store.resources(collection.id)).single;
    expect(wire.body, contains('X-FOREIGN;CUSTOM=1:keep'));
    expect(wire.body, contains('BEGIN:VALARM'));
    expect(wire.body, contains('RECURRENCE-ID:20261028T090000Z'));
    expect(wire.baseBody, source);
    expect((await store.queueStatus(collection.id)).pending, 1);
    expect(
      (await database
              .customSelect('SELECT COUNT(*) AS n FROM items')
              .getSingle())
          .read<int>('n'),
      0,
    );
    // A process-equivalent new projection reconstructs the queued desired body.
    final reopened = DavDocumentRepository(store, accounts);
    expect((await reopened.readItems()).single.title, 'Edited offline');
    await database.customStatement(
      "CREATE TRIGGER reject_job BEFORE INSERT ON dav_jobs BEGIN SELECT RAISE(ABORT,'fixture'); END",
    );
    final edited = (await repository.readItems()).single;
    await expectLater(
      repository.save(
        edited.copyWith(title: 'Must roll back'),
        expectedRevision: edited.revision,
      ),
      throwsA(anything),
    );
    expect((await store.resource(wire.id))!.body, wire.body);
    expect((await repository.readItems()).single.title, 'Edited offline');
  });

  test('href rename retains UID identity, stale edits fail, duplicate UIDs and malformed bodies stay raw', () async {
    final firstHref = '${collection.href}one.ics',
        secondHref = '${collection.href}renamed.ics';
    await ingest([RemoteResourceChange(firstHref, source, '"v1"')]);
    final old = (await repository.readItems()).single;
    await ingest([
      RemoteResourceChange(firstHref, null, null),
      RemoteResourceChange(secondHref, source, '"v1"'),
    ]);
    final renamed = (await repository.readItems()).single;
    expect(renamed.id, old.id);
    expect(renamed.revision, isNot(old.revision));
    await expectLater(
      repository.save(
        old.copyWith(title: 'Stale'),
        expectedRevision: old.revision,
      ),
      throwsA(isA<RevisionConflict>()),
    );
    await ingest([
      RemoteResourceChange(firstHref, source, '"duplicate"'),
      RemoteResourceChange(
        '${collection.href}invalid.ics',
        'invalid calendar',
        '"invalid"',
      ),
    ]);
    expect(await repository.readItems(), isEmpty);
    expect(documents.issues.length, 3);
    expect(
      (await store.resources(collection.id))
          .where((r) => r.body != null)
          .length,
      3,
    );
    await ingest([RemoteResourceChange(firstHref, null, null)]);
    expect((await repository.readItems()).single.id, old.id);
  });

  test('task creation, offline completion, search, deletion and capability guards use the wire queue', () async {
    final task = CalendarItem(
      id: newId(),
      uid: 'task@example.test',
      calendarId: collection.id,
      kind: ItemKind.task,
      title: 'Prepare report',
      estimatedMinutes: 45,
    );
    await repository.save(task);
    var stored = (await repository.readItems()).single;
    expect((await repository.search('report')).single.id, stored.id);
    await repository.save(
      stored.copyWith(completedAt: now),
      expectedRevision: stored.revision,
    );
    stored = (await repository.readItems()).single;
    expect(stored.isCompleted, true);
    expect(
      (await store.resources(collection.id)).single.body,
      contains('STATUS:COMPLETED'),
    );
    await accounts.setEnabled(account.id, expectedRevision: 1, enabled: false);
    expect((await repository.readItems()).single.readOnly, true);
    await expectLater(
      repository.delete(stored.id, expectedRevision: stored.revision),
      throwsStateError,
    );
    await accounts.setEnabled(account.id, expectedRevision: 2, enabled: true);
    await repository.delete(stored.id, expectedRevision: stored.revision);
    expect(await repository.readItems(), isEmpty);
    expect((await store.queueStatus(collection.id)).pending, 3);
  });

  test('conflict keeps local view until explicit remote acceptance; series time edits cannot flatten exceptions', () async {
    await ingest([
      RemoteResourceChange('${collection.href}one.ics', source, '"v1"'),
    ]);
    final original = (await repository.readItems()).single;
    await expectLater(
      repository.save(
        original.copyWith(start: CalendarTime.utc(now)),
        expectedRevision: original.revision,
      ),
      throwsStateError,
    );
    await repository.save(
      original.copyWith(title: 'Local'),
      expectedRevision: original.revision,
    );
    await ingest([
      RemoteResourceChange(
        '${collection.href}one.ics',
        source.replaceFirst('SUMMARY:Original', 'SUMMARY:Remote'),
        '"v2"',
      ),
    ]);
    expect((await repository.readItems()).single.title, 'Local');
    final resource = (await store.resources(collection.id)).single;
    expect((await store.queueStatus(collection.id)).conflicts, 1);
    await store.resolve(
      resource.id,
      expectedRevision: resource.revision,
      expectedRemoteEtag: '"v2"',
      keepLocal: false,
    );
    expect((await repository.readItems()).single.title, 'Remote');
    expect(documents.series.values.single.overrides.length, 1);
  });
}
