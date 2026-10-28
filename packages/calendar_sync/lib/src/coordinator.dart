import 'dart:math';

import 'package:calendar_caldav/calendar_caldav.dart';
import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_store/calendar_store.dart';

final class SyncSummary {
  const SyncSummary({
    required this.sent,
    required this.received,
    required this.conflicts,
    required this.moreWork,
    required this.alreadyRunning,
  });
  final int sent, received, conflicts;
  final bool moreWork, alreadyRunning;
}

/// A bounded foreground/background pass. No promise of continuous background
/// execution: every network boundary is recoverable from persisted state.
final class SyncCoordinator {
  SyncCoordinator({
    required this.store,
    required this.transport,
    this.clock = const SystemClock(),
    Random? random,
  }) : _random = random ?? Random.secure();
  final DavResourceStore store;
  final DavTransport transport;
  final Clock clock;
  final Random _random;

  Future<SyncSummary> synchronize(
    String collectionId, {
    int maxWrites = 100,
    int maxPages = 20,
  }) async {
    if (maxWrites < 1 || maxPages < 1) {
      throw ArgumentError('A sync pass needs a positive budget');
    }
    final configured = await store.collection(collectionId);
    if (!configured.available || !configured.accountEnabled) {
      return SyncSummary(
        sent: 0,
        received: 0,
        conflicts: (await store.queueStatus(collectionId)).conflicts,
        moreWork: false,
        alreadyRunning: false,
      );
    }
    final owner = newId();
    if (!await store.acquire(collectionId, owner, clock.now())) {
      return const SyncSummary(
        sent: 0,
        received: 0,
        conflicts: 0,
        moreWork: true,
        alreadyRunning: true,
      );
    }
    var sent = 0, received = 0, more = false;
    Future<void> renew() async {
      if (!await store.renew(collectionId, owner, clock.now())) {
        throw const LeaseLost();
      }
    }

    try {
      for (var i = 0; i < maxWrites; i++) {
        await renew();
        final job = await store.claim(collectionId, owner, clock.now());
        if (job == null) break;
        try {
          final conflict = await _send(collectionId, owner, job, renew);
          if (!conflict) {
            sent++;
          }
        } on LeaseLost {
          rethrow;
        } on Exception catch (error) {
          await renew();
          // A response may have been lost after the server committed. Preserve
          // the writing snapshot so recovery always verifies before replaying.
          final cap = min(900, 2 * (1 << min(job.attempts - 1, 9)));
          final delay = Duration(
            milliseconds: cap * 500 + _random.nextInt(cap * 500 + 1),
          );
          await store.postpone(
            collectionId,
            owner,
            clock.now(),
            job,
            retryAt: clock.now().add(delay),
            errorCode: error is DavFailure
                ? 'http-${error.status}'
                : 'transport',
          );
          rethrow;
        }
      }
      var collection = await store.collection(collectionId);
      final uri = Uri.parse(collection.href);
      if (collection.incremental) {
        var nextToken = collection.token;
        Future<String> resetToken() async {
          // Capture a checkpoint BEFORE the inventory. Changes (including
          // deletions) racing with the scan are replayed from this checkpoint.
          final checkpoint = await transport.sync(uri);
          received += await _inventory(collectionId, owner, uri, renew);
          return checkpoint.token;
        }

        nextToken ??= await resetToken();
        for (var pageNumber = 0; pageNumber < maxPages; pageNumber++) {
          await renew();
          DavSyncPage page;
          try {
            page = await transport.sync(uri, token: nextToken!);
          } on DavFailure catch (error) {
            if (error.status != 403 || collection.token == null) rethrow;
            // Invalid sync tokens are recovered with a complete inventory, not
            // an empty-token REPORT: the latter cannot identify old deletions.
            nextToken = await resetToken();
            page = await transport.sync(uri, token: nextToken);
          }
          received += await _downloadAndApply(
            collectionId,
            owner,
            uri,
            page.members,
            renew,
            token: page.token,
          );
          if (!page.truncated) break;
          if (page.token == nextToken) {
            throw const FormatException('Truncated sync page made no progress');
          }
          collection = await store.collection(collectionId);
          nextToken = collection.token!;
          if (pageNumber == maxPages - 1) more = true;
        }
      } else {
        received += await _inventory(collectionId, owner, uri, renew);
      }
      final status = await store.queueStatus(collectionId);
      return SyncSummary(
        sent: sent,
        received: received,
        conflicts: status.conflicts,
        moreWork: more || status.pending > status.blocked,
        alreadyRunning: false,
      );
    } finally {
      await store.release(collectionId, owner);
    }
  }

  Future<int> _inventory(
    String collectionId,
    String owner,
    Uri uri,
    Future<void> Function() renew,
  ) async {
    final members = await transport.inventory(uri);
    final filtered = members.where((m) => m.href != uri).toList();
    return _downloadAndApply(
      collectionId,
      owner,
      uri,
      filtered,
      renew,
      inventory: filtered
          .where((m) => !m.deleted)
          .map((m) => m.href.toString())
          .toSet(),
    );
  }

  Future<int> _downloadAndApply(
    String collectionId,
    String owner,
    Uri collection,
    List<DavMember> members,
    Future<void> Function() renew, {
    String? token,
    Set<String>? inventory,
  }) async {
    // Validate the report before progressively committing bodies. Sixteen
    // resources at a time bound the working set independently of archive size.
    final hrefs = <Uri>{};
    for (final member in members) {
      if (!hrefs.add(member.href)) {
        throw const FormatException('Duplicate sync member');
      }
      if (member.status != 200 && member.status != 404) {
        throw DavFailure(member.status, 'sync member');
      }
    }
    var received = 0;
    for (var offset = 0; offset < members.length; offset += 16) {
      await renew();
      final changes = await _download(
        collection,
        members.sublist(offset, min(offset + 16, members.length)),
      );
      await renew();
      await store.applyRemotePage(
        collectionId,
        owner,
        clock.now(),
        changes: changes,
      );
      received += changes.length;
    }
    await renew();
    // A crash before this commit leaves the old token. Already downloaded
    // resources replay idempotently; absence-based deletion only happens here.
    await store.applyRemotePage(
      collectionId,
      owner,
      clock.now(),
      changes: const [],
      token: token,
      inventory: inventory,
    );
    return received;
  }

  Future<List<RemoteResourceChange>> _download(
    Uri collection,
    List<DavMember> members,
  ) async {
    final seen = <Uri>{};
    for (final member in members) {
      if (!seen.add(member.href)) {
        throw const FormatException('Duplicate sync member');
      }
      if (member.status != 200 && member.status != 404) {
        throw DavFailure(member.status, 'sync member');
      }
    }
    final batch = await transport.multiget(
      collection,
      members.where((m) => !m.deleted).map((m) => m.href),
    );
    for (final status in batch.failures.values) {
      if (status != 404) throw DavFailure(status, 'download member');
    }
    final objects = {for (final object in batch.objects) object.href: object};
    return [
      for (final member in members)
        if (member.deleted || batch.failures[member.href] == 404)
          RemoteResourceChange(member.href.toString(), null, null)
        else if (objects[member.href] case final object?)
          RemoteResourceChange(object.href.toString(), object.body, object.etag)
        else
          throw const FormatException('Incomplete download batch'),
    ];
  }

  Future<DavObject?> _get(Uri href) async {
    try {
      return await transport.get(href);
    } on DavFailure catch (error) {
      if (error.status == 404) return null;
      rethrow;
    }
  }

  Future<bool> _send(
    String collectionId,
    String owner,
    ResourceJob job,
    Future<void> Function() renew,
  ) async {
    final href = Uri.parse(job.href);
    Future<bool?> verify() async {
      final remote = await _get(href);
      await renew();
      if (_same(remote?.body, job.body)) {
        await store.acknowledge(
          collectionId,
          owner,
          clock.now(),
          job,
          body: remote?.body,
          etag: remote?.etag,
        );
        return false;
      }
      if (!_same(remote?.body, job.baseBody) ||
          (remote != null && remote.etag != job.baseEtag)) {
        await store.recordConflict(
          collectionId,
          owner,
          clock.now(),
          job,
          remoteBody: remote?.body,
          remoteEtag: remote?.etag,
          reason: remote == null ? 'remote-delete' : 'concurrent-edit',
        );
        return true;
      }
      return null; // The original base is still present; replay is safe.
    }

    if (job.verifyFirst || (job.body == null && job.baseBody == null)) {
      final result = await verify();
      if (result != null) return result;
    }
    try {
      if (job.body == null) {
        if (job.baseEtag == null) {
          throw StateError('Deletion requires a persisted base');
        }
        await transport.delete(href, etag: job.baseEtag!);
      } else {
        await transport.put(href, job.body!, etag: job.baseEtag);
      }
    } on DavFailure catch (error) {
      if (error.status != 412 && !(error.status == 404 && job.body == null)) {
        rethrow;
      }
      final result = await verify();
      if (result != null) return result;
      // A server rejecting the current ETag is not permission to overwrite it.
      throw const DavFailure(412, 'conditional mutation');
    }
    // The server may normalize the document or omit ETag on PUT. GET becomes
    // the new persisted base, and also closes the lost-response recovery loop.
    final result = await verify();
    if (result != null) return result;
    throw const DavFailure(503, 'write not yet observable');
  }
}

bool _same(String? a, String? b) {
  String? unfold(String? value) => value
      ?.replaceAll(RegExp(r'\r\n|\r'), '\n')
      .replaceAll(RegExp(r'\n[ \t]'), '')
      .trimRight();
  return unfold(a) == unfold(b);
}
