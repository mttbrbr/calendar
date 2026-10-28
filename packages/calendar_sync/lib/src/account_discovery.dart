import 'dart:convert';

import 'package:calendar_caldav/calendar_caldav.dart';
import 'package:calendar_store/calendar_store.dart';
import 'package:crypto/crypto.dart';

/// Wire relationship scope must be repeatable on another device. Never use a
/// random installation identifier, credential value or display name here.
String accountIdForDiscovery(DavAccountDiscovery discovery, String username) =>
    'account-${sha256.convert(utf8.encode(jsonEncode([
      'account-v1', discovery.identityUri.toString(),
      // Without a principal, the home may be shared by multiple users. Such
      // servers require the same login spelling/home configuration on devices.
      if (discovery.principalUri == null) username,
    ])))}';

String collectionIdForHref(String accountId, Uri href) =>
    'collection-${sha256.convert(utf8.encode(jsonEncode(['collection-v1', accountId, href.toString()])))}';

/// This adapter persists no credentials and performs no I/O. The composition
/// root must first store the secret under account.id in its OS vault.
Future<StoredAccount> persistDiscoveredAccount({
  required DavAccountStore store,
  required DavAccountDiscovery discovery,
  required String username,
  int? expectedRevision,
}) async {
  final id = accountIdForDiscovery(discovery, username);
  final previous = await store.account(id);
  final account = StoredAccount(
    id: id,
    identityUri: discovery.identityUri.toString(),
    endpoint: discovery.serviceUri.toString(),
    username: username,
    credentialKey: id,
    enabled: previous?.enabled ?? true,
  );
  await store.register(account, [
    for (final collection in discovery.collections)
      StoredCollection(
        id: collectionIdForHref(id, collection.href),
        accountId: id,
        href: collection.href.toString(),
        incremental: collection.reports.contains('sync-collection'),
        writable: collection.writable,
        name: collection.name,
        components: collection.components,
        unrestrictedComponents: collection.unrestrictedComponents,
        privilegesKnown: collection.privileges != null,
        canCreate: collection.privileges?.create ?? false,
        canModify: collection.privileges?.modify ?? false,
        canDelete: collection.privileges?.delete ?? false,
      ),
  ], expectedRevision: expectedRevision);
  return (await store.account(id))!;
}
