import 'dart:async';
import 'dart:typed_data';

import 'package:calendar_caldav/calendar_caldav.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

final _origin = Uri.parse('https://calendar.example.test');
String _response(String href, String properties) =>
    '<d:response><d:href>$href</d:href><d:propstat><d:prop>$properties</d:prop>'
    '<d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>';
String _multi(String responses) =>
    '<d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:f="urn:foreign">$responses</d:multistatus>';
String _home(String href) =>
    '<c:calendar-home-set><d:href>$href</d:href></c:calendar-home-set>';
String _calendar(String href, String extras) => _response(
  href,
  '<d:resourcetype><d:collection/><c:calendar/></d:resourcetype><d:displayname>Calendar</d:displayname>$extras',
);
CalDavClient _client(Future<http.Response> Function(http.Request) handler) =>
    CalDavClient(
      origin: _origin,
      username: 'fixture-user',
      password: 'fixture-password',
      client: MockClient(handler),
    );

final class _AbortClient extends http.BaseClient {
  final aborted = Completer<void>();
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    expect(request, isA<http.AbortableRequest>());
    await (request as http.AbortableRequest).abortTrigger;
    aborted.complete();
    throw http.RequestAbortedException(request.url);
  }
}

void main() {
  test('well-known redirects, principal identity and multiple home sets use effective URLs', () async {
    final seen = <http.Request>[];
    final client = _client((request) async {
      seen.add(request);
      expect(request.followRedirects, false);
      expect(request.url.origin, _origin.origin);
      switch (request.url.path) {
        case '/.well-known/caldav':
          return http.Response('', 303, headers: {'location': '/service/'});
        case '/service/':
          return http.Response('', 301, headers: {'location': '/canonical/'});
        case '/canonical/':
          if (request.method == 'GET') return http.Response('service', 200);
          return http.Response(
            _multi(
              _response(
                '/canonical/',
                '<d:current-user-principal><d:href>/principals/user/</d:href></d:current-user-principal>',
              ),
            ),
            207,
          );
        case '/principals/user/':
          return http.Response(
            _multi(
              _response(
                '/principals/user/',
                '<c:calendar-home-set><d:href>/home/one/</d:href><d:href>../../shared/user/</d:href></c:calendar-home-set>',
              ),
            ),
            207,
          );
        case '/home/one/':
          expect(request.headers['Depth'], '1');
          return http.Response(
            _multi(
              _calendar(
                'events/',
                '<c:supported-calendar-component-set><c:comp name="VEVENT"/></c:supported-calendar-component-set>',
              ),
            ),
            207,
          );
        case '/shared/user/':
          return http.Response(
            _multi(
              _calendar(
                'tasks/',
                '<c:supported-calendar-component-set><c:comp name="VTODO"/></c:supported-calendar-component-set>',
              ),
            ),
            207,
          );
        default:
          throw StateError('Unexpected fixture path');
      }
    });
    addTearDown(client.close);
    final account = await client.discoverAccount(_origin.resolve('/'));
    expect(account.serviceUri, _origin.resolve('/canonical/'));
    expect(account.principalUri, _origin.resolve('/principals/user/'));
    expect(account.homeSets, [
      _origin.resolve('/home/one/'),
      _origin.resolve('/shared/user/'),
    ]);
    expect(account.collections.map((c) => c.href), [
      _origin.resolve('/home/one/events/'),
      _origin.resolve('/shared/user/tasks/'),
    ]);
    expect(seen.first.method, 'GET');
  });
  test('missing component restriction means all types are accepted while partial ACL stays explicit', () async {
    var call = 0;
    final client = _client((request) async {
      if (++call == 1) {
        return http.Response(_multi(_response('/dav/', _home('/home/'))), 207);
      }
      return http.Response(
        _multi(
          _calendar(
            '/home/tasks/',
            '<d:current-user-privilege-set><d:privilege><d:write-content/></d:privilege></d:current-user-privilege-set>',
          ),
        ),
        207,
      );
    });
    addTearDown(client.close);
    final discovery = await client.discoverAccount(_origin.resolve('/dav/'));
    expect(discovery.principalUri, isNull);
    expect(discovery.identityUri, _origin.resolve('/home/'));
    final collection = discovery.collections.single;
    expect(collection.unrestrictedComponents, true);
    expect(collection.supports('VEVENT'), true);
    expect(collection.supports('VTODO'), true);
    expect(collection.supports('X-FUTURE'), true);
    expect(collection.privileges!.modify, true);
    expect(collection.privileges!.create, false);
    expect(collection.privileges!.delete, false);
  });
  test(
    'unrelated report and privilege namespaces cannot grant capabilities',
    () async {
      var call = 0;
      final client = _client((_) async {
        if (++call == 1) {
          return http.Response(
            _multi(_response('/dav/', _home('/home/'))),
            207,
          );
        }
        return http.Response(
          _multi(
            _calendar(
              '/home/events/',
              '<d:current-user-privilege-set><d:privilege><f:write/></d:privilege></d:current-user-privilege-set>'
                  '<d:supported-report-set><d:supported-report><d:report><c:sync-collection/></d:report></d:supported-report></d:supported-report-set>',
            ),
          ),
          207,
        );
      });
      addTearDown(client.close);
      final collection = (await client.discover(_origin.resolve('/dav/')))
          .single;
      expect(collection.writable, false);
      expect(collection.reports, isNot(contains('sync-collection')));
      expect(
        collection.reports,
        contains('{urn:ietf:params:xml:ns:caldav}sync-collection'),
      );
    },
  );
  test('cross-origin discovery redirects are surfaced without forwarding credentials', () async {
    var calls = 0;
    final client = _client((_) async {
      calls++;
      return http.Response(
        '',
        302,
        headers: {'location': 'https://other.example.test/dav/'},
      );
    });
    addTearDown(client.close);
    await expectLater(
      client.discoverAccount(_origin.resolve('/')),
      throwsA(
        isA<DavOriginRedirect>()
            .having(
              (e) => e.target.origin,
              'new origin',
              'https://other.example.test',
            )
            .having(
              (e) => e.toString().contains('fixture-password'),
              'redaction',
              false,
            ),
      ),
    );
    expect(calls, 1);
  });
  test('TLS downgrades and redirect loops stop during discovery', () async {
    final downgrade = _client(
      (_) async => http.Response(
        '',
        301,
        headers: {'location': 'http://calendar.example.test/dav/'},
      ),
    );
    final loop = _client(
      (request) async =>
          http.Response('', 307, headers: {'location': request.url.toString()}),
    );
    addTearDown(downgrade.close);
    addTearDown(loop.close);
    await expectLater(
      downgrade.discoverAccount(_origin.resolve('/')),
      throwsFormatException,
    );
    await expectLater(
      loop.discoverAccount(_origin.resolve('/dav/')),
      throwsFormatException,
    );
  });
  test('missing well-known falls back to the provided root endpoint', () async {
    final client = _client((request) async {
      if (request.url.path == '/.well-known/caldav') {
        return http.Response('', 404);
      }
      if (request.url.path == '/') {
        return http.Response(_multi(_response('/', _home('/home/'))), 207);
      }
      return http.Response(_multi(_calendar('/home/events/', '')), 207);
    });
    addTearDown(client.close);
    expect((await client.discover(_origin.resolve('/'))), hasLength(1));
  });
  test(
    '303 metadata redirect retrieves with GET before a fresh PROPFIND',
    () async {
      final methods = <String>[];
      final client = _client((request) async {
        methods.add(request.method);
        if (request.url.path == '/dav/') {
          return http.Response('', 303, headers: {'location': '/resolved/'});
        }
        if (request.method == 'GET') return http.Response('service', 200);
        if (request.url.path == '/resolved/') {
          return http.Response(
            _multi(_response('/resolved/', _home('/home/'))),
            207,
          );
        }
        return http.Response(_multi(_calendar('/home/events/', '')), 207);
      });
      addTearDown(client.close);
      await client.discover(_origin.resolve('/dav/'));
      expect(methods, ['PROPFIND', 'GET', 'PROPFIND', 'PROPFIND']);
    },
  );
  test('conditional writes never follow even same-origin redirects', () async {
    var calls = 0;
    final client = _client((_) async {
      calls++;
      return http.Response('', 307, headers: {'location': '/elsewhere.ics'});
    });
    addTearDown(client.close);
    await expectLater(
      client.put(_origin.resolve('/home/one.ics'), 'fixture', etag: '"base"'),
      throwsA(isA<DavFailure>().having((e) => e.status, 'status', 307)),
    );
    expect(calls, 1);
  });
  test(
    'request timeout aborts the transport while preserving an uncertain result',
    () async {
      final transport = _AbortClient();
      final client = CalDavClient(
        origin: _origin,
        username: 'fixture',
        password: 'fixture',
        client: transport,
        timeout: const Duration(milliseconds: 20),
      );
      addTearDown(client.close);
      await expectLater(
        client.get(_origin.resolve('/home/one.ics')),
        throwsA(isA<TimeoutException>()),
      );
      await transport.aborted.future.timeout(const Duration(seconds: 1));
    },
  );
  test('invalid XML and UTF8 errors never retain response bodies', () async {
    final xml = _client(
      (_) async => http.Response('<broken>fixture-private-body', 207),
    );
    final utf8 = _client(
      (_) async =>
          http.Response.bytes([102, 105, 120, 116, 117, 114, 101, 255], 200),
    );
    addTearDown(xml.close);
    addTearDown(utf8.close);
    for (final operation in [
      () => xml.discover(_origin.resolve('/dav/')),
      () => utf8.get(_origin.resolve('/home/one.ics')),
    ]) {
      try {
        await operation();
        fail('Expected invalid input');
      } on FormatException catch (error) {
        expect(error.toString(), isNot(contains('fixture')));
        expect(error.source, isNull);
      }
    }
  });
  test(
    'GET resources are bounded independently from XML report batches',
    () async {
      final client = _client(
        (_) async => http.Response.bytes(Uint8List(4 * 1024 * 1024 + 1), 200),
      );
      addTearDown(client.close);
      await expectLater(
        client.get(_origin.resolve('/home/one.ics')),
        throwsFormatException,
      );
    },
  );
}
