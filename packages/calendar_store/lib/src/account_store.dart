import 'dart:convert';

import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_store/calendar_store.dart' show CalendarDatabase;
import 'package:drift/drift.dart';

import 'resource_store.dart';

/// Only non-secret connection metadata. The credential key refers to the OS
/// vault; neither a password nor an authorization header belongs here.
final class StoredAccount {
  const StoredAccount({
    required this.id,
    required this.identityUri,
    required this.endpoint,
    required this.username,
    required this.credentialKey,
    this.enabled = true,
    this.revision = 0,
  });
  final String id, identityUri, endpoint, username, credentialKey;
  final bool enabled;
  final int revision;
}

/// Discovery is committed as one complete snapshot. Missing collections become
/// unavailable, retaining their bodies, queued edits, conflicts and checkpoints.
final class DavAccountStore {
  const DavAccountStore(
    this.database, {
    this.allowInsecureLoopback = false,
    this.allowPlainHttp = false,
  });
  final CalendarDatabase database;
  final bool allowInsecureLoopback;

  /// Accepts `http://` endpoints chosen explicitly by the user. The stored
  /// endpoint scheme is the durable record of that choice.
  final bool allowPlainHttp;

  Future<List<StoredAccount>> accounts() async => [
    for (final row
        in await database
            .customSelect('SELECT * FROM dav_accounts ORDER BY id')
            .get())
      _account(row),
  ];

  Future<StoredAccount?> account(String id) async {
    final row = await database
        .customSelect(
          'SELECT * FROM dav_accounts WHERE id=?',
          variables: [Variable(id)],
        )
        .getSingleOrNull();
    return row == null ? null : _account(row);
  }

  Future<void> register(
    StoredAccount account,
    List<StoredCollection> collections, {
    required int? expectedRevision,
  }) async {
    final endpoint = _uri(account.endpoint),
        identity = _uri(account.identityUri);
    if (endpoint.origin != identity.origin ||
        account.username.contains(':') ||
        account.username.isEmpty ||
        !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_-]{0,127}$').hasMatch(account.id) ||
        account.credentialKey != account.id) {
      throw ArgumentError('Invalid account metadata');
    }
    final ids = <String>{}, hrefs = <String>{};
    for (final collection in collections) {
      final href = _uri(collection.href);
      if (collection.accountId != account.id ||
          href.origin != endpoint.origin ||
          !href.path.endsWith('/') ||
          !ids.add(collection.id) ||
          !hrefs.add(collection.href) ||
          collection.id.isEmpty ||
          collection.components.any(
            (type) => !RegExp(r'^[A-Z][A-Z0-9-]{0,63}$').hasMatch(type),
          )) {
        throw ArgumentError('Invalid discovered collection');
      }
    }
    await database.transaction(() async {
      final current = await this.account(account.id);
      if (current?.revision != expectedRevision) {
        throw RevisionConflict(account.id);
      }
      if (current != null &&
          (current.identityUri != account.identityUri ||
              current.credentialKey != account.credentialKey)) {
        throw ArgumentError('Account identity cannot change');
      }
      await database.customStatement(
        '''INSERT INTO dav_accounts(id,identity_uri,endpoint,username,credential_key,enabled,revision)
        VALUES(?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET endpoint=excluded.endpoint,username=excluded.username,
        enabled=excluded.enabled,revision=excluded.revision''',
        [
          account.id,
          account.identityUri,
          account.endpoint,
          account.username,
          account.credentialKey,
          account.enabled ? 1 : 0,
          (current?.revision ?? 0) + 1,
        ],
      );
      await database.customStatement(
        'UPDATE dav_collections SET available=0 WHERE account_id=?',
        [account.id],
      );
      for (final collection in collections) {
        final existing = await database
            .customSelect(
              'SELECT account_id,href FROM dav_collections WHERE id=?',
              variables: [Variable(collection.id)],
            )
            .getSingleOrNull();
        if (existing != null &&
            (existing.read<String>('account_id') != account.id ||
                existing.read<String>('href') != collection.href)) {
          throw ArgumentError('Collection identity cannot change');
        }
        await database.customStatement(
          '''INSERT INTO dav_collections(id,account_id,href,incremental,writable,display_name,components,
          unrestricted_components,privileges_known,can_create,can_modify,can_delete,available)
          VALUES(?,?,?,?,?,?,?,?,?,?,?,?,1) ON CONFLICT(id) DO UPDATE SET incremental=excluded.incremental,
          writable=excluded.writable,display_name=excluded.display_name,components=excluded.components,
          unrestricted_components=excluded.unrestricted_components,privileges_known=excluded.privileges_known,
          can_create=excluded.can_create,can_modify=excluded.can_modify,can_delete=excluded.can_delete,available=1''',
          [
            collection.id,
            account.id,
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
          ],
        );
      }
    });
  }

  /// Disconnect pauses I/O; it does not discard unsent edits or key material.
  Future<void> setEnabled(
    String id, {
    required int expectedRevision,
    required bool enabled,
  }) => database.transaction(() async {
    final current = await account(id);
    if (current == null || current.revision != expectedRevision) {
      throw RevisionConflict(id);
    }
    await database.customStatement(
      'UPDATE dav_accounts SET enabled=?,revision=revision+1 WHERE id=?',
      [enabled ? 1 : 0, id],
    );
  });

  Uri _uri(String value) {
    final uri = Uri.tryParse(value);
    final loopback =
        uri != null &&
        const ['127.0.0.1', 'localhost', '::1'].contains(uri.host);
    if (uri == null ||
        !uri.hasAuthority ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.scheme != 'https' &&
            !(uri.scheme == 'http' &&
                (allowPlainHttp || allowInsecureLoopback && loopback)))) {
      throw ArgumentError('Account requires a secure absolute DAV URL');
    }
    return uri;
  }

  static StoredAccount _account(QueryRow row) => StoredAccount(
    id: row.read('id'),
    identityUri: row.read('identity_uri'),
    endpoint: row.read('endpoint'),
    username: row.read('username'),
    credentialKey: row.read('credential_key'),
    enabled: row.read<int>('enabled') == 1,
    revision: row.read('revision'),
  );
}
