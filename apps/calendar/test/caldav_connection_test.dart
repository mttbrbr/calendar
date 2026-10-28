import 'dart:convert';

import 'package:calendar_caldav/calendar_caldav.dart';
import 'package:calendar_store/calendar_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:calendar_app/accounts/accounts_page.dart';
import 'package:calendar_app/accounts/credential_vault.dart';
import 'package:calendar_app/accounts/runtime.dart';

class _Vault implements CredentialVault {
  final values = <String, String>{};
  @override
  Future<void> write(String id, String password) async {
    values[id] = password;
  }

  @override
  Future<String?> read(String id) async => values[id];
  @override
  Future<void> delete(String id) async {
    values.remove(id);
  }
}

String _response(String href, String properties) =>
    '<d:response><d:href>$href</d:href><d:propstat><d:prop>$properties</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>';
String _multi(String content) =>
    '<d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">$content</d:multistatus>';

void main() {
  testWidgets(
    'connect form discovers calendars, stores only vault secret and suspends rejected credentials',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final vault = _Vault();
      var reject = false, requests = 0;
      final runtime = CalendarRuntime(
        CalendarDatabase.memory(),
        vault: vault,
        clientFactory: (endpoint, username, password) => CalDavClient(
          origin: endpoint,
          username: username,
          password: password,
          client: MockClient((request) async {
            requests++;
            if (reject) return http.Response('', 401);
            expect(
              request.headers['authorization'],
              'Basic ${base64Encode(utf8.encode('fixture-user:fixture-secret'))}',
            );
            final properties = switch (request.url.path) {
              '/dav/' => _response(
                '/dav/',
                '<d:current-user-principal><d:href>/principal/</d:href></d:current-user-principal>',
              ),
              '/principal/' => _response(
                '/principal/',
                '<c:calendar-home-set><d:href>/home/</d:href></c:calendar-home-set>',
              ),
              '/home/' => _response(
                '/home/events/',
                '<d:resourcetype><d:collection/><c:calendar/></d:resourcetype><d:displayname>My Baikal</d:displayname><c:supported-calendar-component-set><c:comp name="VEVENT"/></c:supported-calendar-component-set><d:current-user-privilege-set><d:privilege><d:all/></d:privilege></d:current-user-privilege-set>',
              ),
              _ => '',
            };
            return http.Response(_multi(properties), 207);
          }),
        ),
      );
      runtime.foreground(false);
      await runtime.initialize();
      await tester.pumpWidget(
        MaterialApp(home: AccountsPage(runtime: runtime)),
      );
      await tester.tap(find.text('Collega account CalDAV'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextFormField).at(0),
        'https://example.test/dav/',
      );
      await tester.enterText(find.byType(TextFormField).at(1), 'fixture-user');
      await tester.enterText(
        find.byType(TextFormField).at(2),
        'fixture-secret',
      );
      await tester.ensureVisible(find.text('Connetti e trova calendari'));
      await tester.tap(find.text('Connetti e trova calendari'));
      await tester.pumpAndSettle();
      expect(find.text('My Baikal'), findsOneWidget);
      expect(runtime.configured, hasLength(1));
      expect(vault.values.values, ['fixture-secret']);
      expect(runtime.label, 'Pronto da sincronizzare');
      expect(
        (await runtime.repository.readPreferences()).values,
        isNot(contains('fixture-secret')),
      );
      reject = true;
      await runtime.synchronize();
      expect(runtime.errors.values.single, contains('credenziali'));
      final before = requests;
      await runtime.synchronize();
      expect(requests, before);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      runtime.dispose();
      await runtime.repository.close();
    },
  );
  test('server addresses accept a bare host but never a downgrade', () {
    expect(
      parseEndpoint(' calendar.example.org '),
      Uri.parse('https://calendar.example.org/'),
    );
    expect(
      parseEndpoint('https://calendar.example.org/dav.php/'),
      Uri.parse('https://calendar.example.org/dav.php/'),
    );
    expect(parseEndpoint('http://calendar.example.org/'), isNull);
    // HTTP only with the explicit switch; a bare host then uses HTTP, while an
    // explicit https:// is kept as typed.
    expect(
      parseEndpoint('baikal.tailnet.example', allowHttp: true),
      Uri.parse('http://baikal.tailnet.example/'),
    );
    expect(
      parseEndpoint('http://100.64.0.1:8080/dav.php/', allowHttp: true),
      Uri.parse('http://100.64.0.1:8080/dav.php/'),
    );
    expect(
      parseEndpoint('https://calendar.example.org/', allowHttp: true),
      Uri.parse('https://calendar.example.org/'),
    );
    expect(parseEndpoint('https://user:secret@calendar.example.org/'), isNull);
    expect(parseEndpoint('https://calendar.example.org/?a=b'), isNull);
    expect(parseEndpoint(''), isNull);
    expect(
      discoveryCandidates(Uri.parse('https://calendar.example.org/dav/')),
      [Uri.parse('https://calendar.example.org/dav/')],
    );
  });

  group('bare Baïkal origin', () {
    Future<(CalendarRuntime, List<String>)> connect({
      bool reject = false,
    }) async {
      final paths = <String>[];
      final runtime = CalendarRuntime(
        CalendarDatabase.memory(),
        vault: _Vault(),
        clientFactory: (endpoint, username, password) => CalDavClient(
          origin: endpoint,
          username: username,
          password: password,
          client: MockClient((request) async {
            paths.add('${request.method} ${request.url.path}');
            if (reject) return http.Response('', 401);
            final properties = switch (request.url.path) {
              '/.well-known/caldav' => null,
              '/' => null,
              '/dav.php/' => _response(
                '/dav.php/',
                '<d:current-user-principal><d:href>/dav.php/principals/u/</d:href></d:current-user-principal>',
              ),
              '/dav.php/principals/u/' => _response(
                '/dav.php/principals/u/',
                '<c:calendar-home-set><d:href>/dav.php/calendars/u/</d:href></c:calendar-home-set>',
              ),
              '/dav.php/calendars/u/' => _response(
                '/dav.php/calendars/u/default/',
                '<d:resourcetype><d:collection/><c:calendar/></d:resourcetype><d:displayname>Default</d:displayname><c:supported-calendar-component-set><c:comp name="VEVENT"/></c:supported-calendar-component-set><d:current-user-privilege-set><d:privilege><d:all/></d:privilege></d:current-user-privilege-set>',
              ),
              _ => '',
            };
            if (properties == null) {
              return http.Response('', request.url.path == '/' ? 405 : 404);
            }
            return http.Response(_multi(properties), 207);
          }),
        ),
      );
      runtime.foreground(false);
      await runtime.initialize();
      return (runtime, paths);
    }

    test('falls back to dav.php on the same origin', () async {
      final (runtime, paths) = await connect();
      await runtime.connect(
        endpoint: parseEndpoint('baikal.example.test')!,
        username: 'u',
        password: 'p',
      );
      expect(runtime.configured, hasLength(1));
      expect(runtime.documents.collections.single.name, 'Default');
      expect(paths, contains('PROPFIND /dav.php/'));
      runtime.dispose();
      await runtime.repository.close();
    });

    test('rejected credentials are not retried on another path', () async {
      final (runtime, paths) = await connect(reject: true);
      await expectLater(
        runtime.connect(
          endpoint: parseEndpoint('baikal.example.test')!,
          username: 'u',
          password: 'p',
        ),
        throwsA(isA<DavFailure>()),
      );
      expect(paths.where((p) => p.contains('dav.php')), isEmpty);
      expect(runtime.configured, isEmpty);
      runtime.dispose();
      await runtime.repository.close();
    });
  });
  testWidgets('HTTP server connects only after the explicit switch', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final schemes = <String>{};
    final runtime = CalendarRuntime(
      CalendarDatabase.memory(),
      vault: _Vault(),
      clientFactory: (endpoint, username, password) => CalDavClient(
        origin: endpoint,
        username: username,
        password: password,
        allowPlainHttp: endpoint.scheme == 'http',
        client: MockClient((request) async {
          schemes.add(request.url.scheme);
          final properties = switch (request.url.path) {
            '/dav.php/' => _response(
              '/dav.php/',
              '<d:current-user-principal><d:href>/p/</d:href></d:current-user-principal><c:calendar-home-set><d:href>/home/</d:href></c:calendar-home-set>',
            ),
            '/home/' => _response(
              '/home/events/',
              '<d:resourcetype><d:collection/><c:calendar/></d:resourcetype><d:displayname>Tailnet</d:displayname><c:supported-calendar-component-set><c:comp name="VEVENT"/></c:supported-calendar-component-set><d:current-user-privilege-set><d:privilege><d:all/></d:privilege></d:current-user-privilege-set>',
            ),
            _ => null,
          };
          return properties == null
              ? http.Response('', 404)
              : http.Response(_multi(properties), 207);
        }),
      ),
    );
    runtime.foreground(false);
    await runtime.initialize();
    await tester.pumpWidget(
      MaterialApp(home: ConnectAccountPage(runtime: runtime)),
    );
    await tester.enterText(
      find.byType(TextFormField).at(0),
      'http://baikal.tailnet.example/dav.php/',
    );
    await tester.enterText(find.byType(TextFormField).at(1), 'user');
    await tester.enterText(find.byType(TextFormField).at(2), 'secret');
    await tester.ensureVisible(find.text('Connetti e trova calendari'));
    await tester.tap(find.text('Connetti e trova calendari'));
    await tester.pumpAndSettle();
    expect(find.textContaining('attiva “Connessione HTTP”'), findsOneWidget);
    expect(schemes, isEmpty);
    await tester.ensureVisible(find.byKey(const ValueKey('allow-http')));
    await tester.tap(find.byKey(const ValueKey('allow-http')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Connetti e trova calendari'));
    await tester.pumpAndSettle();
    expect(runtime.configured.single.endpoint, startsWith('http://'));
    expect(runtime.documents.collections.single.name, 'Tailnet');
    expect(schemes, {'http'});
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    runtime.dispose();
    await runtime.repository.close();
  });
}
