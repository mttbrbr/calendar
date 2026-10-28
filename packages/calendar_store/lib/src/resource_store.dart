import 'dart:convert';

import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_store/calendar_store.dart' show CalendarDatabase;
import 'package:drift/drift.dart';

/// One DAV resource is an aggregate: master, exceptions, zones and unknown data.
/// A null body is a tombstone, never an empty calendar document.
final class StoredResource {
  const StoredResource({
    required this.id,
    required this.collectionId,
    required this.href,
    required this.body,
    required this.baseBody,
    required this.baseEtag,
    required this.revision,
    required this.syncedRevision,
  });
  final String id, collectionId, href;
  final String? body, baseBody, baseEtag;
  final int revision, syncedRevision;
  bool get dirty => revision != syncedRevision;
}

final class StoredCollection {
  const StoredCollection({
    required this.id,
    required this.accountId,
    required this.href,
    required this.incremental,
    required this.writable,
    this.token,
    this.name = '',
    this.components = const {},
    this.unrestrictedComponents = false,
    this.privilegesKnown = false,
    this.canCreate = false,
    this.canModify = false,
    this.canDelete = false,
    this.available = true,
    this.accountEnabled = true,
  });
  final String id, accountId, href;
  final bool incremental, writable;
  final String? token;
  final String name;
  final Set<String> components;
  final bool unrestrictedComponents,
      privilegesKnown,
      canCreate,
      canModify,
      canDelete,
      available,
      accountEnabled;

  bool permits({required bool deleting, required bool creating}) =>
      accountEnabled &&
      available &&
      writable &&
      (!privilegesKnown ||
          (deleting
              ? canDelete
              : creating
              ? canCreate
              : canModify));
}

final class ResourceJob {
  const ResourceJob({
    required this.id,
    required this.resourceId,
    required this.href,
    required this.revision,
    required this.attempts,
    required this.verifyFirst,
    this.body,
    this.baseBody,
    this.baseEtag,
  });
  final String id, resourceId, href;
  final String? body, baseBody, baseEtag;
  final int revision, attempts;
  final bool verifyFirst;
}

final class ResourceConflict {
  const ResourceConflict({
    required this.resourceId,
    required this.reason,
    this.baseBody,
    this.localBody,
    this.remoteBody,
    this.remoteEtag,
  });
  final String resourceId, reason;
  final String? baseBody, localBody, remoteBody, remoteEtag;
}

final class ResourceQueueStatus {
  const ResourceQueueStatus({
    required this.pending,
    required this.conflicts,
    required this.retrying,
    this.blocked = 0,
    this.retryAt,
  });
  final int pending, conflicts, retrying, blocked;
  final DateTime? retryAt;
}

final class LeaseLost implements Exception {
  const LeaseLost();
  @override
  String toString() => 'Collection lease is unavailable';
}

/// Durable wire-level queue. Network and parsing are intentionally outside SQL
/// transactions. Callers must validate iCalendar before staging a document.
final class DavResourceStore {
  DavResourceStore(this.database);
  final CalendarDatabase database;

  Future<void> addCollection(StoredCollection collection) async {
    final href = Uri.parse(collection.href);
    if (!href.hasAuthority || !href.path.endsWith('/')) {
      throw ArgumentError('A collection needs an absolute collection URI');
    }
    await database.customStatement(
      '''INSERT INTO dav_collections(id,account_id,href,incremental,writable,
      display_name,components,unrestricted_components,privileges_known,can_create,can_modify,can_delete,available)
      VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)''',
      [
        collection.id,
        collection.accountId,
        collection.href,
        collection.incremental ? 1 : 0,
        collection.writable ? 1 : 0,
        collection.name,
        jsonEncode(collection.components.toList()..sort()),
        collection.unrestrictedComponents ? 1 : 0,
        collection.privilegesKnown ? 1 : 0,
        collection.canCreate ? 1 : 0,
        collection.canModify ? 1 : 0,
        collection.canDelete ? 1 : 0,
        collection.available ? 1 : 0,
      ],
    );
  }

  Future<StoredCollection> collection(String id) async {
    final row = await database
        .customSelect(
          '''SELECT c.*,COALESCE(a.enabled,1) AS account_enabled FROM dav_collections c
          LEFT JOIN dav_accounts a ON a.id=c.account_id WHERE c.id = ?''',
          variables: [Variable(id)],
        )
        .getSingle();
    return _collection(row);
  }

  static StoredCollection _collection(QueryRow row) => StoredCollection(
    id: row.read('id'),
    accountId: row.read('account_id'),
    href: row.read('href'),
    incremental: row.read<int>('incremental') == 1,
    writable: row.read<int>('writable') == 1,
    accountEnabled: row.read<int>('account_enabled') == 1,
    token: row.readNullable('token'),
    name: row.read('display_name'),
    components: Set.unmodifiable(
      (jsonDecode(row.read<String>('components')) as List).cast<String>(),
    ),
    unrestrictedComponents: row.read<int>('unrestricted_components') == 1,
    privilegesKnown: row.read<int>('privileges_known') == 1,
    canCreate: row.read<int>('can_create') == 1,
    canModify: row.read<int>('can_modify') == 1,
    canDelete: row.read<int>('can_delete') == 1,
    available: row.read<int>('available') == 1,
  );

  Future<List<StoredCollection>> collections(String accountId) async => [
    for (final row
        in await database
            .customSelect(
              '''SELECT c.*,COALESCE(a.enabled,1) AS account_enabled FROM dav_collections c
      LEFT JOIN dav_accounts a ON a.id=c.account_id WHERE c.account_id=? ORDER BY c.href''',
              variables: [Variable(accountId)],
            )
            .get())
      _collection(row),
  ];

  Future<List<StoredResource>> resources(String collectionId) async => [
    for (final row
        in await database
            .customSelect(
              'SELECT * FROM dav_resources WHERE collection_id = ? ORDER BY href',
              variables: [Variable(collectionId)],
            )
            .get())
      _resource(row),
  ];

  Future<StoredResource?> resource(String id) async {
    final row = await database
        .customSelect(
          'SELECT * FROM dav_resources WHERE id = ?',
          variables: [Variable(id)],
        )
        .getSingleOrNull();
    return row == null ? null : _resource(row);
  }

  Future<ResourceQueueStatus> queueStatus(String collectionId) async {
    final queued = await database
        .customSelect(
          '''SELECT COUNT(*) AS pending,
      COALESCE(SUM(CASE WHEN j.error_code IS NOT NULL THEN 1 ELSE 0 END),0) AS retrying,
      MIN(CASE WHEN j.retry_at>0 THEN j.retry_at END) AS retry_at
      ,COALESCE(SUM(CASE WHEN c.available=0 OR c.writable=0 OR COALESCE(a.enabled,1)=0 OR
        (c.privileges_known=1 AND CASE WHEN j.body IS NULL THEN c.can_delete WHEN r.base_body IS NULL THEN c.can_create ELSE c.can_modify END=0)
        THEN 1 ELSE 0 END),0) AS blocked
      FROM dav_jobs j JOIN dav_resources r ON r.id=j.resource_id
      JOIN dav_collections c ON c.id=r.collection_id LEFT JOIN dav_accounts a ON a.id=c.account_id WHERE r.collection_id=?
      AND NOT EXISTS(SELECT 1 FROM dav_conflicts c WHERE c.resource_id=r.id)''',
          variables: [Variable(collectionId)],
        )
        .getSingle();
    final conflicts = await database
        .customSelect(
          '''SELECT COUNT(*) AS count FROM dav_conflicts c
      JOIN dav_resources r ON r.id=c.resource_id WHERE r.collection_id=?''',
          variables: [Variable(collectionId)],
        )
        .getSingle();
    final millis = queued.readNullable<int>('retry_at');
    return ResourceQueueStatus(
      pending: queued.read('pending'),
      conflicts: conflicts.read('count'),
      retrying: queued.read('retrying'),
      blocked: queued.read('blocked'),
      retryAt: millis == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true),
    );
  }

  /// Local document and immutable mutation intent commit together. The caller
  /// may compose this in an outer transaction with its domain projections.
  Future<StoredResource> stage({
    required String id,
    required String collectionId,
    required String href,
    required String? body,
    required int? expectedRevision,
  }) => database.transaction(() async {
    _validateBody(body);
    final parent = await collection(collectionId);
    _validateHref(parent.href, href);
    final current = await resource(id);
    if (!parent.permits(
      deleting: body == null,
      creating: current?.baseBody == null,
    )) {
      throw StateError('Calendar does not permit this operation');
    }
    if (current?.revision != expectedRevision ||
        (current != null &&
            (current.collectionId != collectionId || current.href != href))) {
      throw RevisionConflict(id);
    }
    if (current == null && body == null) {
      throw ArgumentError('Cannot delete an unknown resource');
    }
    if (await conflict(id) != null) {
      throw StateError('Resolve the resource conflict first');
    }
    final revision = (current?.revision ?? 0) + 1;
    await database.customStatement(
      '''INSERT INTO dav_resources(id,collection_id,href,body,revision,synced_revision)
      VALUES(?,?,?,?,?,0) ON CONFLICT(id) DO UPDATE SET body=excluded.body,revision=excluded.revision''',
      [id, collectionId, href, body, revision],
    );
    await database.customStatement(
      'INSERT INTO dav_jobs(id,resource_id,revision,body) VALUES(?,?,?,?)',
      [newId(), id, revision, body],
    );
    return (await resource(id))!;
  });

  Future<bool> acquire(
    String collectionId,
    String owner,
    DateTime now, {
    Duration duration = const Duration(minutes: 5),
  }) => database.transaction(() async {
    if (duration <= Duration.zero) {
      throw ArgumentError('Invalid lease duration');
    }
    final row = await database
        .customSelect(
          'SELECT lease_owner,lease_until FROM dav_collections WHERE id = ?',
          variables: [Variable(collectionId)],
        )
        .getSingle();
    final until = row.readNullable<int>('lease_until');
    if (row.readNullable<String>('lease_owner') != owner &&
        until != null &&
        until > now.millisecondsSinceEpoch) {
      return false;
    }
    await database.customStatement(
      'UPDATE dav_collections SET lease_owner=?,lease_until=? WHERE id=?',
      [owner, now.add(duration).millisecondsSinceEpoch, collectionId],
    );
    return true;
  });

  Future<void> release(String collectionId, String owner) =>
      database.customStatement(
        'UPDATE dav_collections SET lease_owner=NULL,lease_until=NULL WHERE id=? AND lease_owner=?',
        [collectionId, owner],
      );

  Future<void> _assertLease(
    String collectionId,
    String owner,
    DateTime now,
  ) async {
    final row = await database
        .customSelect(
          'SELECT lease_owner,lease_until FROM dav_collections WHERE id=?',
          variables: [Variable(collectionId)],
        )
        .getSingle();
    if (row.readNullable<String>('lease_owner') != owner ||
        (row.readNullable<int>('lease_until') ?? 0) <=
            now.millisecondsSinceEpoch) {
      throw const LeaseLost();
    }
  }

  /// Expired/replaced workers cannot reclaim a lease after a long network call
  /// and commit an old download over a newer worker's checkpoint.
  Future<bool> renew(
    String collectionId,
    String owner,
    DateTime now, {
    Duration duration = const Duration(minutes: 5),
  }) => database.transaction(() async {
    if (duration <= Duration.zero) {
      throw ArgumentError('Invalid lease duration');
    }
    final row = await database
        .customSelect(
          'SELECT lease_owner,lease_until FROM dav_collections WHERE id=?',
          variables: [Variable(collectionId)],
        )
        .getSingle();
    if (row.readNullable<String>('lease_owner') != owner ||
        (row.readNullable<int>('lease_until') ?? 0) <=
            now.millisecondsSinceEpoch) {
      return false;
    }
    await database.customStatement(
      'UPDATE dav_collections SET lease_until=? WHERE id=? AND lease_owner=?',
      [now.add(duration).millisecondsSinceEpoch, collectionId, owner],
    );
    return true;
  });

  /// Only the oldest job of each resource may run. Fresh jobs acquire the latest
  /// acknowledged base; interrupted jobs retain their original request snapshot.
  Future<ResourceJob?> claim(String collectionId, String owner, DateTime now) =>
      database.transaction(() async {
        await _assertLease(collectionId, owner, now);
        final parent = await collection(collectionId);
        if (!parent.available || !parent.writable || !parent.accountEnabled) {
          return null;
        }
        final row = await database
            .customSelect(
              '''SELECT j.*,r.href,r.base_body AS current_body,r.base_etag AS current_etag
      FROM dav_jobs j JOIN dav_resources r ON r.id=j.resource_id
      WHERE r.collection_id=? AND j.retry_at<=?
      AND (?=0 OR CASE WHEN j.body IS NULL THEN ? WHEN r.base_body IS NULL THEN ? ELSE ? END=1)
      AND NOT EXISTS(SELECT 1 FROM dav_conflicts c WHERE c.resource_id=r.id)
      AND NOT EXISTS(SELECT 1 FROM dav_jobs older WHERE older.resource_id=r.id AND older.revision<j.revision)
      ORDER BY j.rowid LIMIT 1''',
              variables: [
                Variable(collectionId),
                Variable(now.millisecondsSinceEpoch),
                Variable(parent.privilegesKnown ? 1 : 0),
                Variable(parent.canDelete ? 1 : 0),
                Variable(parent.canCreate ? 1 : 0),
                Variable(parent.canModify ? 1 : 0),
              ],
            )
            .getSingleOrNull();
        if (row == null) return null;
        final verify = row.read<String>('phase') == 'writing';
        final baseBody = row.readNullable<String>(
          verify ? 'base_body' : 'current_body',
        );
        final baseEtag = row.readNullable<String>(
          verify ? 'base_etag' : 'current_etag',
        );
        if (baseBody != null &&
            (baseEtag == null || baseEtag.startsWith('W/'))) {
          throw StateError('A remote mutation needs a persisted strong ETag');
        }
        final attempts = row.read<int>('attempts') + 1;
        await database.customStatement(
          "UPDATE dav_jobs SET phase='writing',base_body=?,base_etag=?,attempts=?,error_code=NULL WHERE id=?",
          [baseBody, baseEtag, attempts, row.read<String>('id')],
        );
        return ResourceJob(
          id: row.read('id'),
          resourceId: row.read('resource_id'),
          href: row.read('href'),
          revision: row.read('revision'),
          attempts: attempts,
          verifyFirst: verify,
          body: row.readNullable('body'),
          baseBody: baseBody,
          baseEtag: baseEtag,
        );
      });

  Future<void> acknowledge(
    String collectionId,
    String owner,
    DateTime now,
    ResourceJob job, {
    required String? body,
    required String? etag,
  }) => database.transaction(() async {
    await _assertLease(collectionId, owner, now);
    final current = await resource(job.resourceId);
    await _assertJob(job, collectionId);
    _validateBody(body);
    if ((body == null) != (etag == null)) {
      throw StateError('Remote acknowledgement has no ETag');
    }
    await database.customStatement(
      '''UPDATE dav_resources SET base_body=?,base_etag=?,synced_revision=?,
      body=CASE WHEN revision=? THEN ? ELSE body END WHERE id=?''',
      [body, etag, job.revision, job.revision, body, current!.id],
    );
    await database.customStatement('DELETE FROM dav_jobs WHERE id=?', [job.id]);
  });

  Future<void> postpone(
    String collectionId,
    String owner,
    DateTime now,
    ResourceJob job, {
    required DateTime retryAt,
    required String errorCode,
  }) => database.transaction(() async {
    await _assertLease(collectionId, owner, now);
    await _assertJob(job, collectionId);
    // Remain "writing": the next attempt must verify even if the server failed
    // after committing and no response reached us.
    await database.customStatement(
      'UPDATE dav_jobs SET retry_at=?,error_code=? WHERE id=?',
      [retryAt.millisecondsSinceEpoch, errorCode, job.id],
    );
  });

  Future<void> _assertJob(ResourceJob job, String collectionId) async {
    final row = await database
        .customSelect(
          '''SELECT j.revision,j.attempts,j.phase FROM dav_jobs j
      JOIN dav_resources r ON r.id=j.resource_id WHERE j.id=? AND j.resource_id=? AND r.collection_id=?''',
          variables: [
            Variable(job.id),
            Variable(job.resourceId),
            Variable(collectionId),
          ],
        )
        .getSingleOrNull();
    if (row == null ||
        row.read<int>('revision') != job.revision ||
        row.read<int>('attempts') != job.attempts ||
        row.read<String>('phase') != 'writing') {
      throw const LeaseLost();
    }
  }

  Future<ResourceConflict?> conflict(String id) async {
    final row = await database
        .customSelect(
          'SELECT * FROM dav_conflicts WHERE resource_id=?',
          variables: [Variable(id)],
        )
        .getSingleOrNull();
    return row == null
        ? null
        : ResourceConflict(
            resourceId: id,
            reason: row.read('reason'),
            baseBody: row.readNullable('base_body'),
            localBody: row.readNullable('local_body'),
            remoteBody: row.readNullable('remote_body'),
            remoteEtag: row.readNullable('remote_etag'),
          );
  }

  Future<void> recordConflict(
    String collectionId,
    String owner,
    DateTime now,
    ResourceJob job, {
    required String? remoteBody,
    required String? remoteEtag,
    required String reason,
  }) => database.transaction(() async {
    await _assertLease(collectionId, owner, now);
    await _assertJob(job, collectionId);
    await _conflict(
      (await resource(job.resourceId))!,
      remoteBody,
      remoteEtag,
      reason,
    );
  });

  Future<void> _conflict(
    StoredResource current,
    String? remoteBody,
    String? remoteEtag,
    String reason,
  ) => database.customStatement(
    '''INSERT INTO dav_conflicts(resource_id,base_body,local_body,remote_body,remote_etag,reason)
    VALUES(?,?,?,?,?,?) ON CONFLICT(resource_id) DO UPDATE SET remote_body=excluded.remote_body,remote_etag=excluded.remote_etag,reason=excluded.reason''',
    [
      current.id,
      current.baseBody,
      current.body,
      remoteBody,
      remoteEtag,
      reason,
    ],
  );

  /// Apply an entire downloaded page and its token atomically. An inventory
  /// supplies authoritative hrefs only after every requested document succeeded.
  Future<void> applyRemotePage(
    String collectionId,
    String owner,
    DateTime now, {
    required List<RemoteResourceChange> changes,
    String? token,
    Set<String>? inventory,
  }) => database.transaction(() async {
    await _assertLease(collectionId, owner, now);
    final parent = await collection(collectionId);
    final seen = <String>{};
    for (final change in changes) {
      _validateHref(parent.href, change.href);
      _validateBody(change.body);
      if (!seen.add(change.href)) throw ArgumentError('Duplicate remote href');
      if ((change.body == null) != (change.etag == null)) {
        throw StateError('Remote resource has no ETag');
      }
      final row = await database
          .customSelect(
            'SELECT * FROM dav_resources WHERE collection_id=? AND href=?',
            variables: [Variable(collectionId), Variable(change.href)],
          )
          .getSingleOrNull();
      await _ingest(collectionId, row == null ? null : _resource(row), change);
    }
    if (inventory != null) {
      for (final href in inventory) {
        _validateHref(parent.href, href);
      }
      final known = await database
          .customSelect(
            'SELECT id,href FROM dav_resources WHERE collection_id=? AND base_body IS NOT NULL',
            variables: [Variable(collectionId)],
          )
          .get();
      for (final row in known) {
        final href = row.read<String>('href');
        if (!inventory.contains(href) && !seen.contains(href)) {
          final current = (await resource(row.read<String>('id')))!;
          await _ingest(
            collectionId,
            current,
            RemoteResourceChange(current.href, null, null),
          );
        }
      }
    }
    if (token != null) {
      await database.customStatement(
        'UPDATE dav_collections SET token=? WHERE id=?',
        [token, collectionId],
      );
    }
  });

  Future<void> _ingest(
    String collectionId,
    StoredResource? current,
    RemoteResourceChange change,
  ) async {
    if (current == null) {
      if (change.body == null) return;
      await database.customStatement(
        '''INSERT INTO dav_resources(id,collection_id,href,base_body,base_etag,body,revision,synced_revision)
        VALUES(?,?,?,?,?,?,1,1)''',
        [
          newId(),
          collectionId,
          change.href,
          change.body,
          change.etag,
          change.body,
        ],
      );
      return;
    }
    if (change.body == current.baseBody) {
      await database.customStatement(
        'UPDATE dav_resources SET base_etag=? WHERE id=?',
        [change.etag, current.id],
      );
      return;
    }
    final uncertain = await database
        .customSelect(
          "SELECT id FROM dav_jobs WHERE resource_id=? AND phase='writing' LIMIT 1",
          variables: [Variable(current.id)],
        )
        .getSingleOrNull();
    if (uncertain != null && await conflict(current.id) == null) {
      // This may be our own committed request with a lost response. The durable
      // job will GET the latest resource when its backoff expires. Advancing a
      // collection token here cannot bypass that mandatory verification.
      return;
    }
    if (current.dirty || await conflict(current.id) != null) {
      await _conflict(
        current,
        change.body,
        change.etag,
        change.body == null ? 'remote-delete' : 'concurrent-edit',
      );
      return;
    }
    await database.customStatement(
      '''UPDATE dav_resources SET base_body=?,base_etag=?,body=?,
      revision=revision+1,synced_revision=revision+1 WHERE id=?''',
      [change.body, change.etag, change.body, current.id],
    );
  }

  /// Resolution never writes the server directly. Keeping local data queues a
  /// new conditional intent against the remote snapshot shown to the user.
  Future<void> resolve(
    String id, {
    required int expectedRevision,
    required String? expectedRemoteEtag,
    required bool keepLocal,
  }) => database.transaction(() async {
    final current = await resource(id);
    final stored = await conflict(id);
    if (current == null ||
        stored == null ||
        current.revision != expectedRevision ||
        stored.remoteEtag != expectedRemoteEtag) {
      throw RevisionConflict(id);
    }
    await database.customStatement('DELETE FROM dav_jobs WHERE resource_id=?', [
      id,
    ]);
    await database.customStatement(
      'DELETE FROM dav_conflicts WHERE resource_id=?',
      [id],
    );
    final revision = current.revision + 1;
    await database.customStatement(
      '''UPDATE dav_resources SET base_body=?,base_etag=?,body=?,revision=?,synced_revision=? WHERE id=?''',
      [
        stored.remoteBody,
        stored.remoteEtag,
        keepLocal ? current.body : stored.remoteBody,
        revision,
        keepLocal ? current.syncedRevision : revision,
        id,
      ],
    );
    if (keepLocal) {
      await database.customStatement(
        'INSERT INTO dav_jobs(id,resource_id,revision,body) VALUES(?,?,?,?)',
        [newId(), id, revision, current.body],
      );
    }
  });

  static StoredResource _resource(QueryRow row) => StoredResource(
    id: row.read('id'),
    collectionId: row.read('collection_id'),
    href: row.read('href'),
    body: row.readNullable('body'),
    baseBody: row.readNullable('base_body'),
    baseEtag: row.readNullable('base_etag'),
    revision: row.read('revision'),
    syncedRevision: row.read('synced_revision'),
  );

  static void _validateBody(String? body) {
    if (body != null &&
        (body.isEmpty || utf8.encode(body).length > 4 * 1024 * 1024)) {
      throw ArgumentError('Invalid resource body size');
    }
  }

  static void _validateHref(String parent, String value) {
    final collection = Uri.parse(parent), href = Uri.parse(value);
    if (!href.hasAuthority ||
        href.origin != collection.origin ||
        href.hasFragment ||
        href.userInfo.isNotEmpty ||
        href.hasQuery ||
        !href.path.startsWith(collection.path) ||
        href.path == collection.path ||
        href.path.substring(collection.path.length).contains('/')) {
      throw ArgumentError('Resource href must belong to its collection');
    }
  }
}

final class RemoteResourceChange {
  const RemoteResourceChange(this.href, this.body, this.etag);
  final String href;
  final String? body, etag;
}
