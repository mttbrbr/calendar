import 'dart:io';

import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_store/calendar_store.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:test/test.dart';

const _account = StoredAccount(
  id: 'fixture-account',
  identityUri: 'https://example.test/principals/user/',
  endpoint: 'https://example.test/dav/',
  username: 'fixture-user',
  credentialKey: 'fixture-account',
);
StoredCollection _collection({
  String id = 'events',
  String? href,
  String name = 'Events',
  bool create = true,
  bool modify = true,
  bool delete = true,
}) => StoredCollection(
  id: id,
  accountId: _account.id,
  href: href ?? 'https://example.test/cal/$id/',
  incremental: true,
  writable: create || modify || delete,
  name: name,
  components: const {'VEVENT'},
  privilegesKnown: true,
  canCreate: create,
  canModify: modify,
  canDelete: delete,
);

void main() {
  late CalendarDatabase db;
  late DavAccountStore accounts;
  late DavResourceStore resources;
  setUp(() {
    db = CalendarDatabase.memory();
    accounts = DavAccountStore(db);
    resources = DavResourceStore(db);
  });
  tearDown(() => db.close());

  test(
    'discovery refresh retains raw documents, jobs, tokens and active lease',
    () async {
      await accounts.register(_account, [
        _collection(),
      ], expectedRevision: null);
      await resources.stage(
        id: 'one',
        collectionId: 'events',
        href: 'https://example.test/cal/events/one.ics',
        body: 'preserved-wire-intent',
        expectedRevision: null,
      );
      await db.customStatement(
        "UPDATE dav_collections SET token='checkpoint',lease_owner='owner',lease_until=9999999999999",
      );
      await accounts.register(_account, [
        _collection(name: 'Renamed', create: false, delete: false),
      ], expectedRevision: 1);
      expect((await accounts.account(_account.id))!.revision, 2);
      final collection = await resources.collection('events');
      expect(collection.name, 'Renamed');
      expect(collection.canCreate, false);
      expect(collection.canModify, true);
      expect(collection.token, 'checkpoint');
      expect((await resources.resource('one'))!.body, 'preserved-wire-intent');
      expect((await resources.queueStatus('events')).pending, 1);
      expect((await resources.queueStatus('events')).blocked, 1);
      expect(
        await resources.acquire('events', 'other', DateTime.utc(2026)),
        false,
      );
    },
  );
  test(
    'missing collection and disabled account preserve edits and pause writes',
    () async {
      await accounts.register(_account, [
        _collection(),
      ], expectedRevision: null);
      await resources.stage(
        id: 'one',
        collectionId: 'events',
        href: 'https://example.test/cal/events/one.ics',
        body: 'wire-intent',
        expectedRevision: null,
      );
      await accounts.register(_account, [], expectedRevision: 1);
      expect((await resources.collection('events')).available, false);
      expect((await resources.queueStatus('events')).blocked, 1);
      await accounts.register(_account, [_collection()], expectedRevision: 2);
      await accounts.setEnabled(
        _account.id,
        expectedRevision: 3,
        enabled: false,
      );
      expect((await resources.collection('events')).accountEnabled, false);
      expect((await resources.queueStatus('events')).blocked, 1);
      await accounts.setEnabled(
        _account.id,
        expectedRevision: 4,
        enabled: true,
      );
      expect((await resources.queueStatus('events')).blocked, 0);
      expect((await resources.resource('one'))!.body, 'wire-intent');
    },
  );
  test(
    'snapshot rollback and optimistic revision reject overlapping discovery',
    () async {
      await accounts.register(_account, [
        _collection(),
      ], expectedRevision: null);
      await expectLater(
        accounts.register(_account, [], expectedRevision: null),
        throwsA(isA<RevisionConflict>()),
      );
      await db.customStatement(
        "CREATE TRIGGER reject_collection BEFORE INSERT ON dav_collections WHEN NEW.id='fail' BEGIN SELECT RAISE(ABORT,'fixture'); END",
      );
      await expectLater(
        accounts.register(_account, [
          _collection(id: 'fail'),
        ], expectedRevision: 1),
        throwsA(anything),
      );
      expect((await accounts.account(_account.id))!.revision, 1);
      expect((await resources.collection('events')).available, true);
    },
  );
  test(
    'an existing collection identity cannot be rebound to another href',
    () async {
      await accounts.register(_account, [
        _collection(),
      ], expectedRevision: null);
      await expectLater(
        accounts.register(_account, [
          _collection(href: 'https://example.test/other/'),
        ], expectedRevision: 1),
        throwsArgumentError,
      );
      expect(
        (await resources.collection('events')).href,
        'https://example.test/cal/events/',
      );
      expect((await accounts.account(_account.id))!.revision, 1);
    },
  );
  test('create, update and delete permissions are independent', () async {
    await accounts.register(_account, [
      _collection(create: false, delete: false),
    ], expectedRevision: null);
    await expectLater(
      resources.stage(
        id: 'one',
        collectionId: 'events',
        href: 'https://example.test/cal/events/one.ics',
        body: 'new',
        expectedRevision: null,
      ),
      throwsStateError,
    );
    final now = DateTime.utc(2026);
    await resources.acquire('events', 'owner', now);
    await resources.applyRemotePage(
      'events',
      'owner',
      now,
      changes: const [
        RemoteResourceChange(
          'https://example.test/cal/events/one.ics',
          'base',
          '"1"',
        ),
      ],
    );
    final item = (await resources.resources('events')).single;
    await resources.stage(
      id: item.id,
      collectionId: 'events',
      href: item.href,
      body: 'updated',
      expectedRevision: item.revision,
    );
    await expectLater(
      resources.stage(
        id: item.id,
        collectionId: 'events',
        href: item.href,
        body: null,
        expectedRevision: 2,
      ),
      throwsStateError,
    );
    expect((await resources.queueStatus('events')).blocked, 0);
    await accounts.register(_account, [
      _collection(modify: false, delete: false),
    ], expectedRevision: 1);
    expect((await resources.queueStatus('events')).blocked, 1);
    expect(await resources.claim('events', 'owner', now), isNull);
    await accounts.register(_account, [
      _collection(create: false, delete: false),
    ], expectedRevision: 2);
    expect((await resources.claim('events', 'owner', now))!.body, 'updated');
  });
  test('account URLs reject credentials, queries, cross-origin collections and insecure servers', () async {
    for (final endpoint in [
      'http://example.test/dav/',
      'https://fixture:secret@example.test/dav/',
      'https://example.test/dav/?token=fixture',
    ]) {
      final bad = StoredAccount(
        id: _account.id,
        identityUri: _account.identityUri,
        endpoint: endpoint,
        username: _account.username,
        credentialKey: _account.id,
      );
      await expectLater(
        accounts.register(bad, [], expectedRevision: null),
        throwsArgumentError,
      );
    }
    await expectLater(
      accounts.register(_account, [
        _collection(href: 'https://other.example.test/cal/'),
      ], expectedRevision: null),
      throwsArgumentError,
    );
    expect(await accounts.accounts(), isEmpty);
  });
  test('plain HTTP accounts require the explicit store opt-in', () async {
    const plain = StoredAccount(
      id: 'plain-account',
      identityUri: 'http://calendar.example.test/principals/user/',
      endpoint: 'http://calendar.example.test/dav.php/',
      username: 'fixture-user',
      credentialKey: 'plain-account',
    );
    final collection = StoredCollection(
      id: 'plain-events',
      accountId: plain.id,
      href: 'http://calendar.example.test/cal/events/',
      incremental: true,
      writable: true,
      components: const {'VEVENT'},
    );
    await expectLater(
      accounts.register(plain, [collection], expectedRevision: null),
      throwsArgumentError,
    );
    final optIn = DavAccountStore(db, allowPlainHttp: true);
    // Mixed schemes are still a different origin and remain refused.
    await expectLater(
      optIn.register(plain, [
        StoredCollection(
          id: 'mixed',
          accountId: plain.id,
          href: 'https://calendar.example.test/cal/events/',
          incremental: true,
          writable: true,
        ),
      ], expectedRevision: null),
      throwsArgumentError,
    );
    await optIn.register(plain, [collection], expectedRevision: null);
    expect((await optIn.accounts()).single.endpoint, plain.endpoint);
  });
  test('frozen v4 migration preserves a writing job, checkpoints, scoped links and FTS', () async {
    final directory = await Directory.systemTemp.createTemp(
      'calendar-account-migration-',
    );
    final file = File('${directory.path}/archive.sqlite');
    final legacy = sqlite.sqlite3.open(file.path);
    final fixture = File('test/fixtures/schema_v4.sql').existsSync()
        ? File('test/fixtures/schema_v4.sql')
        : File('../../packages/calendar_store/test/fixtures/schema_v4.sql');
    final item = CalendarItem(
      id: 'local',
      uid: 'local@example.test',
      calendarId: 'tasks',
      kind: ItemKind.task,
      title: 'Preserved local task',
      revision: 1,
    );
    try {
      legacy.execute(await fixture.readAsString());
      legacy.execute(
        'INSERT INTO items(id,uid,calendar_id,kind,title,description,location,payload,revision) VALUES(?,?,?,?,?,?,?,?,?)',
        [
          item.id,
          item.uid,
          item.calendarId,
          'task',
          item.title,
          '',
          '',
          item.encode(),
          1,
        ],
      );
      legacy.execute(
        'INSERT INTO item_search(id,title,description,location) VALUES(?,?,?,?)',
        [item.id, item.title, '', ''],
      );
      legacy.execute(
        "INSERT INTO dav_collections(id,account_id,href,incremental,writable,token) VALUES('events','fixture-account','https://example.test/cal/events/',1,1,'checkpoint')",
      );
      legacy.execute(
        "INSERT INTO dav_resources(id,collection_id,href,body,revision,synced_revision) VALUES('one','events','https://example.test/cal/events/one.ics','wire-intent',1,0)",
      );
      legacy.execute(
        "INSERT INTO dav_jobs(id,resource_id,revision,body,phase,attempts) VALUES('job','one',1,'wire-intent','writing',1)",
      );
    } finally {
      legacy.close();
    }
    final migrated = LocalCalendarRepository(CalendarDatabase.file(file));
    try {
      expect((await migrated.search('preserved')).single.id, item.id);
      expect(await DavAccountStore(migrated.database).accounts(), isEmpty);
      final migratedStore = DavResourceStore(migrated.database);
      expect((await migratedStore.collection('events')).token, 'checkpoint');
      expect((await migratedStore.collection('events')).privilegesKnown, false);
      final now = DateTime.utc(2026);
      await migratedStore.acquire('events', 'owner', now);
      final job = await migratedStore.claim('events', 'owner', now);
      expect(job!.verifyFirst, true);
      expect(job.attempts, 2);
      expect(job.body, 'wire-intent');
    } finally {
      await migrated.close();
      await directory.delete(recursive: true);
    }
  });
}
