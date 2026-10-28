import 'package:calendar_caldav/calendar_caldav.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:xml/xml.dart';

void main() {
  final origin = Uri.parse('https://calendar.example.test');
  final collection = origin.resolve('/cal/');
  CalDavClient client(Future<http.Response> Function(http.Request) handler) =>
      CalDavClient(
        origin: origin,
        username: 'test',
        password: 'test',
        client: MockClient(handler),
      );

  test('omitted missing resources are verified with an actual GET', () async {
    final methods = <String>[];
    final href = collection.resolve('omitted.ics');
    final dav = client((request) async {
      methods.add(request.method);
      if (request.method == 'REPORT') {
        return http.Response('<d:multistatus xmlns:d="DAV:"/>', 207);
      }
      expect(request.url, href);
      return http.Response('', 404);
    });
    addTearDown(dav.close);
    final result = await dav.multiget(collection, [href]);
    expect(methods, ['REPORT', 'GET']);
    expect(result.objects, isEmpty);
    expect(result.failures, {href: 404});
  });

  test(
    'omitted existing resources are recovered instead of marked deleted',
    () async {
      final href = collection.resolve('exists.ics');
      final dav = client((request) async {
        if (request.method == 'REPORT') {
          return http.Response('<d:multistatus xmlns:d="DAV:"/>', 207);
        }
        return http.Response(
          'BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n',
          200,
          headers: {'etag': '"2"'},
        );
      });
      addTearDown(dav.close);
      final result = await dav.multiget(collection, [href]);
      expect(result.failures, isEmpty);
      expect(result.objects.single.href, href);
      expect(result.objects.single.etag, '"2"');
    },
  );

  test('failed verification does not become a remote deletion', () async {
    final dav = client((request) async {
      if (request.method == 'REPORT') {
        return http.Response('<d:multistatus xmlns:d="DAV:"/>', 207);
      }
      return http.Response('', 503);
    });
    addTearDown(dav.close);
    await expectLater(
      dav.multiget(collection, [collection.resolve('uncertain.ics')]),
      throwsA(isA<DavFailure>().having((e) => e.status, 'status', 503)),
    );
  });

  test('multiget batches and deduplicates resources without a Depth header', () async {
    var calls = 0;
    final dav = client((request) async {
      calls++;
      expect(request.method, 'REPORT');
      expect(request.headers.containsKey('Depth'), isFalse);
      final hrefs = XmlDocument.parse(request.body).descendants
          .whereType<XmlElement>()
          .where((e) => e.name.local == 'href')
          .map((e) => e.innerText)
          .toList();
      expect(hrefs.length, lessThanOrEqualTo(2));
      return http.Response(
        '<d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">'
        '${hrefs.map((href) => '<d:response><d:href>${XmlText(href).toXmlString()}</d:href>'
            '<d:propstat><d:prop><d:getetag>"1"</d:getetag><c:calendar-data>BEGIN:VCALENDAR\nSUMMARY:A &amp; B\nEND:VCALENDAR</c:calendar-data>'
            '</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>').join()}'
        '</d:multistatus>',
        207,
      );
    });
    addTearDown(dav.close);
    final hrefs = [
      'a.ics',
      'b%20c.ics',
      'd.ics',
    ].map(collection.resolve).toList();
    final result = await dav.multiget(collection, [
      ...hrefs,
      hrefs.first,
    ], batchSize: 2);
    expect(calls, 2);
    expect(result.failures, isEmpty);
    expect(result.objects.map((o) => o.href), hrefs);
    expect(result.objects.first.body, contains('SUMMARY:A & B'));
    expect(result.objects.first.etag, '"1"');
  });

  test(
    'multiget exposes per-resource errors without treating them as content',
    () async {
      final a = collection.resolve('missing.ics'),
          b = collection.resolve('denied.ics');
      final dav = client(
        (_) async => http.Response(
          '''<d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
      <d:response><d:href>/cal/missing.ics</d:href><d:status>HTTP/1.1 404 Not Found</d:status></d:response>
      <d:response><d:href>/cal/denied.ics</d:href><d:propstat><d:prop><c:calendar-data/></d:prop>
      <d:status>HTTP/1.1 403 Forbidden</d:status></d:propstat></d:response></d:multistatus>''',
          207,
        ),
      );
      addTearDown(dav.close);
      final result = await dav.multiget(collection, [a, b]);
      expect(result.objects, isEmpty);
      expect(result.failures, {a: 404, b: 403});
    },
  );

  test('an omitted resource requires a valid complete GET response', () async {
    final dav = client(
      (_) async => http.Response('<d:multistatus xmlns:d="DAV:"/>', 207),
    );
    addTearDown(dav.close);
    await expectLater(
      dav.multiget(collection, [collection.resolve('a.ics')]),
      throwsFormatException,
    );
  });

  test('an unexpected resource in a response is rejected', () async {
    final dav = client(
      (_) async => http.Response(
        '''<d:multistatus xmlns:d="DAV:">
      <d:response><d:href>/other/a.ics</d:href><d:status>HTTP/1.1 404 Not Found</d:status></d:response></d:multistatus>''',
        207,
      ),
    );
    addTearDown(dav.close);
    await expectLater(
      dav.multiget(collection, [collection.resolve('a.ics')]),
      throwsFormatException,
    );
  });

  test(
    'resources outside the requested collection never reach the transport',
    () async {
      var calls = 0;
      final dav = client((_) async {
        calls++;
        return http.Response('', 500);
      });
      addTearDown(dav.close);
      await expectLater(
        dav.multiget(collection, [origin.resolve('/other/a.ics')]),
        throwsArgumentError,
      );
      await expectLater(
        dav.multiget(collection, [
          Uri.parse('https://evil.example.test/a.ics'),
        ]),
        throwsArgumentError,
      );
      expect(calls, 0);
      expect((await dav.multiget(collection, [])).objects, isEmpty);
      expect(calls, 0);
    },
  );
}
