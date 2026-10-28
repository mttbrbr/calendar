import 'dart:async';
import 'dart:io';

import 'package:calendar_caldav/calendar_caldav.dart';
import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_store/calendar_store.dart';
import 'package:calendar_sync/calendar_sync.dart';
import 'package:test/test.dart';

final _collection = Uri.parse('https://example.test/cal/');
final _href = _collection.resolve('one.ics');
String _body(String title) =>
    'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:one@example.test\r\nSUMMARY:$title\r\nX-UNKNOWN:retain\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n';

final class _Clock implements Clock {
  DateTime value = DateTime.utc(2026, 10, 26);
  @override
  DateTime now() => value;
}

final class _Dav implements DavTransport {
  final objects = <Uri, DavObject>{};
  final changes = <(int, DavMember)>[];
  final conditions = <String?>[];
  int version = 0, puts = 0, deletes = 0;
  int downloadCalls = 0;
  int? failDownloadAt;
  bool loseResponse = false, failDownload = false, invalidateToken = false;
  Future<void> Function()? afterWrite;
  void set(Uri href, String? body) {
    version++;
    final etag = '"$version"';
    if (body == null) {
      objects.remove(href);
    } else {
      objects[href] = DavObject(href, etag, body);
    }
    changes.add((
      version,
      DavMember(href, body == null ? 404 : 200, body == null ? null : etag),
    ));
  }

  @override
  Future<DavObject> get(Uri href) async {
    if (!objects.containsKey(href)) throw const DavFailure(404, 'GET');
    return objects[href]!;
  }

  @override
  Future<String?> put(Uri href, String body, {String? etag}) async {
    puts++;
    conditions.add(etag);
    if (etag == null
        ? objects.containsKey(href)
        : objects[href]?.etag != etag) {
      throw const DavFailure(412, 'PUT');
    }
    set(href, body);
    await afterWrite?.call();
    if (loseResponse) {
      loseResponse = false;
      throw TimeoutException('lost response');
    }
    return objects[href]?.etag;
  }

  @override
  Future<void> delete(Uri href, {required String etag}) async {
    deletes++;
    conditions.add(etag);
    if (objects[href]?.etag != etag) throw const DavFailure(412, 'DELETE');
    set(href, null);
    if (loseResponse) {
      loseResponse = false;
      throw TimeoutException('lost response');
    }
  }

  @override
  Future<List<DavMember>> inventory(Uri collection) async => [
    for (final object in objects.values)
      DavMember(object.href, 200, object.etag),
  ];
  @override
  Future<DavMultigetResult> multiget(
    Uri collection,
    Iterable<Uri> hrefs, {
    int batchSize = 100,
  }) async {
    downloadCalls++;
    if (failDownload || downloadCalls == failDownloadAt) {
      throw const DavFailure(503, 'REPORT');
    }
    return DavMultigetResult(
      [for (final href in hrefs) ?objects[href]],
      {
        for (final href in hrefs)
          if (!objects.containsKey(href)) href: 404,
      },
    );
  }

  @override
  Future<DavSyncPage> sync(Uri collection, {String token = ''}) async {
    if (invalidateToken && token.isNotEmpty) {
      invalidateToken = false;
      throw const DavFailure(403, 'REPORT');
    }
    final latest = <Uri, DavMember>{};
    if (token.isEmpty) {
      for (final object in objects.values) {
        latest[object.href] = DavMember(object.href, 200, object.etag);
      }
    } else {
      for (final (number, member) in changes) {
        if (number > int.parse(token)) latest[member.href] = member;
      }
    }
    return DavSyncPage(latest.values.toList(), '$version', false);
  }
}

void main() {
  late CalendarDatabase database;
  late DavResourceStore store;
  late _Dav dav;
  late _Clock clock;
  late SyncCoordinator coordinator;
  setUp(() async {
    database = CalendarDatabase.memory();
    store = DavResourceStore(database);
    dav = _Dav();
    clock = _Clock();
    coordinator = SyncCoordinator(store: store, transport: dav, clock: clock);
    await store.addCollection(
      StoredCollection(
        id: 'cal',
        accountId: 'account',
        href: _collection.toString(),
        incremental: true,
        writable: true,
      ),
    );
  });
  tearDown(() => database.close());
  Future<StoredResource> stage(
    String? body, {
    String id = 'one',
    int? revision,
  }) => store.stage(
    id: id,
    collectionId: 'cal',
    href: _href.toString(),
    body: body,
    expectedRevision: revision,
  );
  Future<StoredResource> imported() async {
    dav.set(_href, _body('base'));
    await coordinator.synchronize('cal');
    return (await store.resources('cal')).single;
  }

  test(
    'unavailable collections pause reads and retain queued writes',
    () async {
      await stage(_body('pending'));
      await database.customStatement('UPDATE dav_collections SET available=0');
      final result = await coordinator.synchronize('cal');
      expect(result.moreWork, false);
      expect(dav.puts, 0);
      expect(dav.downloadCalls, 0);
      expect((await store.queueStatus('cal')).blocked, 1);
      await database.customStatement('UPDATE dav_collections SET available=1');
      expect((await coordinator.synchronize('cal')).sent, 1);
    },
  );

  test(
    'blocked modify does not spin while independent allowed creation proceeds',
    () async {
      final current = await imported();
      await store.stage(
        id: current.id,
        collectionId: 'cal',
        href: _href.toString(),
        body: _body('edited'),
        expectedRevision: current.revision,
      );
      await store.stage(
        id: 'new',
        collectionId: 'cal',
        href: _collection.resolve('new.ics').toString(),
        body: _body('new'),
        expectedRevision: null,
      );
      await database.customStatement(
        'UPDATE dav_collections SET privileges_known=1,can_create=1,can_modify=0,can_delete=0',
      );
      final result = await coordinator.synchronize('cal');
      expect(result.sent, 1);
      expect(result.moreWork, false);
      expect(dav.puts, 1);
      expect((await store.queueStatus('cal')).pending, 1);
      expect((await store.queueStatus('cal')).blocked, 1);
      expect((await store.resource(current.id))!.body, _body('edited'));
    },
  );

  test('read-only capability changes retain queued intent without attempting writes', () async {
    await stage(_body('pending'));
    await database.customStatement(
      "UPDATE dav_collections SET writable=0 WHERE id='cal'",
    );
    final result = await coordinator.synchronize('cal');
    expect(dav.puts, 0);
    expect(result.moreWork, false);
    expect((await store.queueStatus('cal')).pending, 1);
    expect((await store.resource('one'))!.body, _body('pending'));
    await database.customStatement(
      "UPDATE dav_collections SET writable=1 WHERE id='cal'",
    );
    await coordinator.synchronize('cal');
    expect(dav.puts, 1);
    expect((await store.resource('one'))!.dirty, false);
  });

  test('create, update and delete persist exact acknowledged bases', () async {
    await stage(_body('first'));
    await coordinator.synchronize('cal');
    var resource = (await store.resource('one'))!;
    expect(resource.dirty, false);
    expect(resource.baseBody, _body('first'));
    expect(dav.conditions, [null]);
    await stage(_body('second'), revision: resource.revision);
    await coordinator.synchronize('cal');
    expect(dav.conditions.last, resource.baseEtag);
    resource = (await store.resource('one'))!;
    await stage(null, revision: resource.revision);
    await coordinator.synchronize('cal');
    expect(dav.objects, isEmpty);
    expect((await store.resource('one'))!.dirty, false);
    expect((await store.resource('one'))!.body, isNull);
  });

  test('lost creation response verifies instead of creating twice', () async {
    await stage(_body('first'));
    dav.loseResponse = true;
    await expectLater(
      coordinator.synchronize('cal'),
      throwsA(isA<TimeoutException>()),
    );
    expect((await store.resource('one'))!.dirty, true);
    await coordinator.synchronize('cal'); // Still inside the persisted backoff.
    expect(await store.conflict('one'), isNull);
    expect(dav.puts, 1);
    clock.value = clock.value.add(const Duration(hours: 1));
    await SyncCoordinator(
      store: DavResourceStore(database),
      transport: dav,
      clock: clock,
    ).synchronize('cal');
    expect(dav.puts, 1);
    expect((await store.resource('one'))!.dirty, false);
  });

  test(
    'crash after claiming a request replays only after checking the base',
    () async {
      await stage(_body('first'));
      await store.acquire(
        'cal',
        'crashed',
        clock.now(),
        duration: const Duration(seconds: 1),
      );
      final job = (await store.claim('cal', 'crashed', clock.now()))!;
      expect(job.verifyFirst, false);
      clock.value = clock.value.add(const Duration(seconds: 2));
      await coordinator.synchronize('cal');
      expect(dav.puts, 1);
      expect((await store.resource('one'))!.dirty, false);
      await expectLater(
        store.acknowledge(
          'cal',
          'crashed',
          clock.now(),
          job,
          body: _body('first'),
          etag: '"1"',
        ),
        throwsA(isA<LeaseLost>()),
      );
    },
  );

  test('lost delete response is acknowledged from remote absence', () async {
    final original = await imported();
    await store.stage(
      id: original.id,
      collectionId: 'cal',
      href: original.href,
      body: null,
      expectedRevision: original.revision,
    );
    dav.loseResponse = true;
    await expectLater(
      coordinator.synchronize('cal'),
      throwsA(isA<TimeoutException>()),
    );
    clock.value = clock.value.add(const Duration(hours: 1));
    await coordinator.synchronize('cal');
    expect(dav.deletes, 1);
    expect((await store.resource(original.id))!.dirty, false);
  });

  test('an edit made during upload survives the acknowledgement', () async {
    await stage(_body('first'));
    dav.afterWrite = () async {
      dav.afterWrite = null;
      await stage(_body('second'), revision: 1);
    };
    await coordinator.synchronize('cal');
    expect(dav.puts, 2);
    expect(dav.objects[_href]!.body, _body('second'));
    expect(dav.conditions, [null, '"1"']);
    expect((await store.resource('one'))!.revision, 2);
  });

  test(
    'simultaneous remote edit creates durable conflict without overwrite',
    () async {
      final original = await imported();
      await store.stage(
        id: original.id,
        collectionId: 'cal',
        href: original.href,
        body: _body('local'),
        expectedRevision: original.revision,
      );
      dav.set(_href, _body('remote'));
      final summary = await coordinator.synchronize('cal');
      expect(summary.conflicts, 1);
      expect(dav.objects[_href]!.body, _body('remote'));
      final conflict = (await store.conflict(original.id))!;
      expect(conflict.baseBody, _body('base'));
      expect(conflict.localBody, _body('local'));
      expect(conflict.remoteBody, _body('remote'));
      final local = (await store.resource(original.id))!;
      await store.resolve(
        local.id,
        expectedRevision: local.revision,
        expectedRemoteEtag: conflict.remoteEtag,
        keepLocal: true,
      );
      await coordinator.synchronize('cal');
      expect(dav.objects[_href]!.body, _body('local'));
      expect(dav.conditions.last, conflict.remoteEtag);
    },
  );

  test('remote deletion preserves unsent local data in a conflict', () async {
    final original = await imported();
    await store.stage(
      id: original.id,
      collectionId: 'cal',
      href: original.href,
      body: _body('local'),
      expectedRevision: original.revision,
    );
    dav.set(_href, null);
    await coordinator.synchronize('cal');
    expect((await store.resource(original.id))!.body, _body('local'));
    expect((await store.conflict(original.id))!.reason, 'remote-delete');
    expect(dav.objects, isEmpty);
  });

  test(
    'remote deletion without local edits persists a clean tombstone',
    () async {
      final original = await imported();
      dav.set(_href, null);
      await coordinator.synchronize('cal');
      final resource = (await store.resource(original.id))!;
      expect(resource.body, isNull);
      expect(resource.dirty, false);
    },
  );

  test(
    'failed downloads do not advance token or remove cached documents',
    () async {
      final original = await imported();
      final token = (await store.collection('cal')).token;
      dav.set(_href, _body('new'));
      dav.failDownload = true;
      await expectLater(
        coordinator.synchronize('cal'),
        throwsA(isA<DavFailure>()),
      );
      expect((await store.collection('cal')).token, token);
      expect((await store.resource(original.id))!.body, original.body);
      dav.failDownload = false;
      await coordinator.synchronize('cal');
      expect((await store.resource(original.id))!.body, _body('new'));
    },
  );

  test(
    'expired token recovery reconciles deletions with a full inventory',
    () async {
      final original = await imported();
      dav.set(_href, null);
      dav.invalidateToken = true;
      await coordinator.synchronize('cal');
      expect((await store.resource(original.id))!.body, isNull);
      expect((await store.collection('cal')).token, '2');
    },
  );

  test('lease prevents overlapping coordinators', () async {
    await store.acquire('cal', 'other', clock.now());
    expect((await coordinator.synchronize('cal')).alreadyRunning, true);
    expect((await store.resources('cal')), isEmpty);
  });

  test('local stale revisions and queue failures are atomic', () async {
    await stage(_body('first'));
    await expectLater(
      stage(_body('bad'), revision: 0),
      throwsA(isA<RevisionConflict>()),
    );
    await database.customStatement(
      "CREATE TRIGGER fail_job BEFORE INSERT ON dav_jobs BEGIN SELECT RAISE(ABORT,'failure'); END",
    );
    await expectLater(stage(_body('second'), revision: 1), throwsA(anything));
    expect((await store.resource('one'))!.body, _body('first'));
    expect((await store.resource('one'))!.revision, 1);
  });

  test(
    'remote page and token roll back together on malformed members',
    () async {
      await store.acquire('cal', 'test', clock.now());
      await expectLater(
        store.applyRemotePage(
          'cal',
          'test',
          clock.now(),
          changes: [
            RemoteResourceChange(_href.toString(), _body('valid'), '"1"'),
            RemoteResourceChange(
              'https://other.example.test/cal/two.ics',
              _body('bad'),
              '"2"',
            ),
          ],
          token: 'advanced',
        ),
        throwsArgumentError,
      );
      expect(await store.resources('cal'), isEmpty);
      expect((await store.collection('cal')).token, isNull);
    },
  );

  test(
    'accepting remote conflict keeps its exact document and clears queue',
    () async {
      final original = await imported();
      await store.stage(
        id: original.id,
        collectionId: 'cal',
        href: original.href,
        body: _body('local'),
        expectedRevision: original.revision,
      );
      dav.set(_href, _body('remote'));
      await coordinator.synchronize('cal');
      final current = (await store.resource(original.id))!,
          conflict = (await store.conflict(original.id))!;
      await store.resolve(
        current.id,
        expectedRevision: current.revision,
        expectedRemoteEtag: conflict.remoteEtag,
        keepLocal: false,
      );
      final puts = dav.puts;
      await coordinator.synchronize('cal');
      expect(dav.puts, puts);
      expect((await store.resource(current.id))!.body, _body('remote'));
      expect((await store.resource(current.id))!.dirty, false);
    },
  );
  test(
    'on-disk uncertain request survives closing SQLite and rebuilding services',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'calendar-durable-sync-',
      );
      final file = File('${directory.path}/archive.sqlite');
      var disk = CalendarDatabase.file(file);
      try {
        var persistent = DavResourceStore(disk);
        await persistent.addCollection(
          StoredCollection(
            id: 'disk',
            accountId: 'account',
            href: _collection.toString(),
            incremental: true,
            writable: true,
          ),
        );
        await persistent.stage(
          id: 'disk-one',
          collectionId: 'disk',
          href: _href.toString(),
          body: _body('persisted'),
          expectedRevision: null,
        );
        await persistent.acquire(
          'disk',
          'crashed',
          clock.now(),
          duration: const Duration(seconds: 1),
        );
        final job = (await persistent.claim('disk', 'crashed', clock.now()))!;
        dav.set(
          _href,
          job.body,
        ); // The server committed; the process never saw it.
        await disk.close();
        disk = CalendarDatabase.file(file);
        persistent = DavResourceStore(disk);
        clock.value = clock.value.add(const Duration(seconds: 2));
        await SyncCoordinator(
          store: persistent,
          transport: dav,
          clock: clock,
        ).synchronize('disk');
        expect(dav.puts, 0);
        expect((await persistent.resource('disk-one'))!.dirty, false);
        expect(
          (await persistent.resource('disk-one'))!.baseBody,
          _body('persisted'),
        );
      } finally {
        await disk.close();
        await directory.delete(recursive: true);
      }
    },
  );
  test('progressive downloads retain the old checkpoint until every batch succeeds', () async {
    final hrefs = [
      for (var i = 0; i < 17; i++) _collection.resolve('batch-$i.ics'),
    ];
    for (var i = 0; i < hrefs.length; i++) {
      dav.set(hrefs[i], _body('original-$i'));
    }
    await coordinator.synchronize('cal');
    final checkpoint = (await store.collection('cal')).token;
    for (var i = 0; i < hrefs.length; i++) {
      dav.set(hrefs[i], _body('changed-$i'));
    }
    dav.failDownloadAt = dav.downloadCalls + 2;
    await expectLater(
      coordinator.synchronize('cal'),
      throwsA(isA<DavFailure>()),
    );
    expect((await store.collection('cal')).token, checkpoint);
    final partial = await store.resources('cal');
    expect(
      partial.where((r) => r.body!.contains('SUMMARY:changed-')),
      hasLength(16),
    );
    dav.failDownloadAt = null;
    await coordinator.synchronize('cal');
    expect(
      (await store.resources('cal'))
          .every((r) => r.body!.contains('SUMMARY:changed-')),
      true,
    );
    expect((await store.collection('cal')).token, '34');
  });
  test(
    'expired worker cannot reacquire a lease after another pass completed',
    () async {
      await stage(_body('first'));
      dav.afterWrite = () async {
        dav.afterWrite = null;
        clock.value = clock.value.add(const Duration(minutes: 6));
        final recovered = await SyncCoordinator(
          store: DavResourceStore(database),
          transport: dav,
          clock: clock,
        ).synchronize('cal');
        expect(recovered.sent, 1);
      };
      await expectLater(
        coordinator.synchronize('cal'),
        throwsA(isA<LeaseLost>()),
      );
      expect(dav.puts, 1);
      expect((await store.resource('one'))!.dirty, false);
      expect((await store.collection('cal')).token, '1');
    },
  );
}
