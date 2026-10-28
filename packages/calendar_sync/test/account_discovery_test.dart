import 'package:calendar_caldav/calendar_caldav.dart';
import 'package:calendar_store/calendar_store.dart';
import 'package:calendar_sync/calendar_sync.dart';
import 'package:test/test.dart';

DavAccountDiscovery _discovery({
  String service = '/dav/',
  String principal = '/principal/user/',
  List<String> homes = const ['/home/'],
  bool includePrincipal = true,
}) => DavAccountDiscovery(
  serviceUri: Uri.parse('https://example.test$service'),
  principalUri: includePrincipal
      ? Uri.parse('https://example.test$principal')
      : null,
  homeSets: homes.map((path) => Uri.parse('https://example.test$path')),
  collections: [
    DavCollection(
      href: Uri.parse('https://example.test/home/events/'),
      name: 'Events',
      components: const {'VEVENT'},
      writable: true,
      reports: const {'sync-collection'},
      privileges: const DavPrivileges(
        create: true,
        modify: true,
        delete: false,
      ),
    ),
  ],
);

void main() {
  test('principal scope is stable across devices, aliases and discovery URL changes', () {
    final first = accountIdForDiscovery(_discovery(), 'user');
    final second = accountIdForDiscovery(
      _discovery(service: '/redirected/'),
      'alias',
    );
    expect(first, second);
    expect(
      first,
      isNot(
        accountIdForDiscovery(
          _discovery(principal: '/principal/other/'),
          'user',
        ),
      ),
    );
    final href = Uri.parse('https://example.test/home/events/');
    expect(collectionIdForHref(first, href), collectionIdForHref(second, href));
    expect(
      collectionIdForHref(first, href),
      isNot(collectionIdForHref(first, href.resolve('../tasks/'))),
    );
  });
  test('fallback identity is home-order independent and scopes shared homes by login', () {
    final first = _discovery(
      includePrincipal: false,
      homes: ['/home/z/', '/home/a/'],
    );
    final second = _discovery(
      includePrincipal: false,
      homes: ['/home/a/', '/home/z/'],
    );
    expect(
      accountIdForDiscovery(first, 'user'),
      accountIdForDiscovery(second, 'user'),
    );
    expect(
      accountIdForDiscovery(first, 'user'),
      isNot(accountIdForDiscovery(first, 'other')),
    );
  });
  test('discovery adapter persists operation-specific ACL and ignores discovery sync token', () async {
    final db = CalendarDatabase.memory();
    addTearDown(db.close);
    final account = await persistDiscoveredAccount(
      store: DavAccountStore(db),
      discovery: _discovery(),
      username: 'user',
    );
    expect(account.revision, 1);
    expect(account.credentialKey, account.id);
    final collection = (await DavResourceStore(db).collections(account.id))
        .single;
    expect(collection.privilegesKnown, true);
    expect(collection.canCreate, true);
    expect(collection.canModify, true);
    expect(collection.canDelete, false);
    expect(collection.incremental, true);
    expect(collection.token, isNull);
    final refreshed = await persistDiscoveredAccount(
      store: DavAccountStore(db),
      discovery: _discovery(service: '/new/'),
      username: 'alias',
      expectedRevision: 1,
    );
    expect(refreshed.id, account.id);
    expect(refreshed.username, 'alias');
    expect(refreshed.revision, 2);
    await DavAccountStore(db)
        .setEnabled(account.id, expectedRevision: 2, enabled: false);
    final disabled = await persistDiscoveredAccount(
      store: DavAccountStore(db),
      discovery: _discovery(),
      username: 'user',
      expectedRevision: 3,
    );
    expect(disabled.enabled, false);
  });
}
