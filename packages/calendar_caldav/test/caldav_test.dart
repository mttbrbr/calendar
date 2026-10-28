import 'package:calendar_caldav/calendar_caldav.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

void main() {
  final origin = Uri.parse('https://calendar.example.test');
  CalDavClient client(Future<http.Response> Function(http.Request) handle) =>
      CalDavClient(
        origin: origin,
        username: 'user',
        password: 'private-password',
        client: MockClient(handle),
      );

  test(
    'plain HTTP needs an explicit opt-in and never changes origin',
    () async {
      final plain = Uri.parse('http://calendar.example.test/dav.php/');
      expect(
        () => CalDavClient(origin: plain, username: 'user', password: 'p'),
        throwsArgumentError,
      );
      final requests = <Uri>[];
      final dav = CalDavClient(
        origin: plain,
        username: 'user',
        password: 'p',
        allowPlainHttp: true,
        client: MockClient((request) async {
          requests.add(request.url);
          return http.Response(
            '<d:multistatus xmlns:d="DAV:"><d:sync-token>t1</d:sync-token></d:multistatus>',
            207,
          );
        }),
      );
      addTearDown(dav.close);
      await dav.sync(plain.resolve('calendars/user/events/'));
      expect(requests.single.scheme, 'http');
      // An HTTPS URL on the same host is another origin for this account.
      await expectLater(
        dav.sync(Uri.parse('https://calendar.example.test/dav.php/x/')),
        throwsArgumentError,
      );
      await expectLater(
        dav.sync(Uri.parse('http://other.example.test/dav.php/x/')),
        throwsArgumentError,
      );
      expect(requests, hasLength(1));
    },
  );

  test('Digest matches the published MD5 qop=auth example', () async {
    var calls = 0;
    final dav = CalDavClient(
      origin: Uri.parse('https://www.example.test'),
      username: 'Mufasa',
      password: 'Circle Of Life',
      nonceGenerator: () => '0a4f113b',
      client: MockClient((request) async {
        calls++;
        if (calls == 1) {
          return http.Response(
            '',
            401,
            headers: {
              'www-authenticate': 'Digest realm="testrealm@host.com", qop="auth,auth-int", nonce="dcd98b7102dd2f0e8b11d0f600bfb0c093", opaque="5ccc069c403ebaf9f0171e9517f40e41"',
            },
          );
        }
        final header = request.headers['Authorization']!;
        expect(header, contains('response="6629fae49393a05397450978507c4ef1"'));
        expect(header, contains('nc=00000001'));
        expect(header, contains('qop=auth'));
        return http.Response('calendar', 200);
      }),
    );
    addTearDown(dav.close);
    await dav.get(Uri.parse('https://www.example.test/dir/index.html'));
    expect(calls, 2);
  });

  test('creation and update use distinct conditional headers', () async {
    final seen = <http.Request>[];
    final dav = client((request) async {
      seen.add(request);
      return http.Response('', 201, headers: {'etag': '"2"'});
    });
    addTearDown(dav.close);
    final href = origin.resolve('/cal/a.ics');
    await dav.put(href, 'BEGIN:VCALENDAR');
    await dav.put(href, 'updated', etag: '"1"');
    expect(seen[0].headers['If-None-Match'], '*');
    expect(seen[0].headers.containsKey('If-Match'), isFalse);
    expect(seen[1].headers['If-Match'], '"1"');
    expect(seen[1].headers.containsKey('If-None-Match'), isFalse);
  });
  test(
    'credential transport refuses another origin and insecure non-loopback',
    () async {
      var calls = 0;
      final dav = client((_) async {
        calls++;
        return http.Response('', 200);
      });
      addTearDown(dav.close);
      await expectLater(
        dav.get(Uri.parse('https://evil.example.test/a.ics')),
        throwsArgumentError,
      );
      expect(calls, 0);
      expect(
        () => CalDavClient(
          origin: Uri.parse('http://calendar.example.test'),
          username: 'u',
          password: 'p',
        ),
        throwsArgumentError,
      );
    },
  );
  test('redirects cannot carry credentials to a different origin', () async {
    final dav = client((request) async {
      expect(request.followRedirects, isFalse);
      return http.Response(
        '',
        302,
        headers: {'location': 'https://evil.example.test'},
      );
    });
    addTearDown(dav.close);
    await expectLater(
      dav.get(origin.resolve('/cal/a.ics')),
      throwsA(isA<DavFailure>().having((e) => e.status, 'status', 302)),
    );
  });
  test(
    'conditional conflict is typed without leaking response or credentials',
    () async {
      final dav = client((_) async => http.Response('secret event body', 412));
      addTearDown(dav.close);
      try {
        await dav.put(origin.resolve('/a.ics'), 'private event', etag: '"1"');
        fail('Expected conflict');
      } on DavFailure catch (error) {
        expect(error.isConflict, isTrue);
        expect(error.toString(), isNot(contains('secret')));
        expect(error.toString(), isNot(contains('private-password')));
      }
    },
  );
  test(
    'discovery respects namespace URI, supported components and ACL',
    () async {
      var call = 0;
      final dav = client((request) async {
        call++;
        if (call == 1) {
          return http.Response(
            '''<x:multistatus xmlns:x="DAV:" xmlns:y="urn:ietf:params:xml:ns:caldav">
        <x:response><x:href>/dav/</x:href><x:propstat><x:prop>
        <y:calendar-home-set><x:href>/cal/user/</x:href></y:calendar-home-set>
        </x:prop><x:status>HTTP/1.1 200 OK</x:status></x:propstat></x:response></x:multistatus>''',
            207,
          );
        }
        expect(request.headers['Depth'], '1');
        return http.Response(
          '''<x:multistatus xmlns:x="DAV:" xmlns:y="urn:ietf:params:xml:ns:caldav">
        <x:response><x:href>/cal/user/tasks/</x:href><x:propstat><x:prop>
          <x:resourcetype><x:collection/><y:calendar/></x:resourcetype><x:displayname>Tasks</x:displayname>
          <y:supported-calendar-component-set><y:comp name="VTODO"/></y:supported-calendar-component-set>
          <x:current-user-privilege-set><x:privilege><x:read/></x:privilege></x:current-user-privilege-set>
        </x:prop><x:status>HTTP/1.1 200 OK</x:status></x:propstat></x:response></x:multistatus>''',
          207,
        );
      });
      addTearDown(dav.close);
      final collection = (await dav.discover(origin.resolve('/dav/'))).single;
      expect(collection.components, {'VTODO'});
      expect(collection.writable, isFalse);
      expect(
        collection.href.toString(),
        'https://calendar.example.test/cal/user/tasks/',
      );
    },
  );
  test(
    'incremental response exposes deletions, token and truncated page',
    () async {
      final dav = client((request) async {
        expect(request.body, contains('old&amp;token'));
        return http.Response('''<d:multistatus xmlns:d="DAV:">
        <d:response><d:href>/cal/a.ics</d:href><d:status>HTTP/1.1 404 Not Found</d:status></d:response>
        <d:response><d:href>/cal/</d:href><d:status>HTTP/1.1 507 Insufficient Storage</d:status></d:response>
        <d:sync-token>new-token</d:sync-token></d:multistatus>''', 207);
      });
      addTearDown(dav.close);
      final page = await dav.sync(origin.resolve('/cal/'), token: 'old&token');
      expect(page.members.single.deleted, isTrue);
      expect(page.truncated, isTrue);
      expect(page.token, 'new-token');
    },
  );
  test(
    'DTD responses are rejected instead of resolving external entities',
    () async {
      final dav = client(
        (_) async => http.Response(
          '<!DOCTYPE x [<!ENTITY secret SYSTEM "file:///etc/passwd">]><x/>',
          207,
        ),
      );
      addTearDown(dav.close);
      await expectLater(
        dav.inventory(origin.resolve('/cal/')),
        throwsFormatException,
      );
    },
  );
}
