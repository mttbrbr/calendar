library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

import 'src/digest.dart';

part 'src/discovery.dart';

const _dav = 'DAV:';
const _cal = 'urn:ietf:params:xml:ns:caldav';

final class DavFailure implements Exception {
  const DavFailure(this.status, this.operation);
  final int status;
  final String operation;
  bool get isConflict => status == 412;
  bool get isAuthentication => status == 401;
  bool get retryable => status == 429 || status >= 500;
  @override
  String toString() => 'DavFailure($operation, HTTP $status)';
}

final class DavObject {
  const DavObject(this.href, this.etag, this.body);
  final Uri href;
  final String? etag;
  final String body;
}

final class DavCollection {
  const DavCollection({
    required this.href,
    required this.name,
    required this.components,
    required this.writable,
    required this.reports,
    this.syncToken,
    this.privileges,
    this.unrestrictedComponents = false,
  });
  final Uri href;
  final String name;
  final Set<String> components, reports;
  final bool writable;
  final String? syncToken;
  final DavPrivileges? privileges;
  final bool unrestrictedComponents;
  bool supports(String component) =>
      unrestrictedComponents || components.contains(component.toUpperCase());
}

final class DavMember {
  const DavMember(this.href, this.status, this.etag);
  final Uri href;
  final int status;
  final String? etag;
  bool get deleted => status == 404;
}

final class DavSyncPage {
  const DavSyncPage(this.members, this.token, this.truncated);
  final List<DavMember> members;
  final String token;
  final bool truncated;
}

final class DavMultigetResult {
  DavMultigetResult(Iterable<DavObject> objects, Map<Uri, int> failures)
    : objects = List.unmodifiable(objects),
      failures = Map.unmodifiable(failures);
  final List<DavObject> objects;

  /// Per-resource HTTP failures. Omitted report members are verified with GET.
  final Map<Uri, int> failures;
}

/// A narrowly scoped CalDAV transport. Credentials never follow redirects.
/// Supports Basic over HTTPS and challenge-based Digest without downgrade.
/// Wire operations needed by the durable coordinator. Implementations must keep
/// conditional request semantics and must not infer deletion from omission.
abstract interface class DavTransport {
  Future<DavObject> get(Uri href);
  Future<String?> put(Uri href, String body, {String? etag});
  Future<void> delete(Uri href, {required String etag});
  Future<List<DavMember>> inventory(Uri collection);
  Future<DavMultigetResult> multiget(
    Uri collection,
    Iterable<Uri> hrefs, {
    int batchSize = 100,
  });
  Future<DavSyncPage> sync(Uri collection, {String token = ''});
}

final class CalDavClient implements DavTransport {
  CalDavClient({
    required this.origin,
    required String username,
    required String password,
    http.Client? client,
    this.allowInsecureLoopback = false,
    this.allowPlainHttp = false,
    this.timeout = const Duration(seconds: 20),
    this._nonceGenerator,
  }) : _username = username,
       _password = password,
       _authorization =
           'Basic ${base64Encode(utf8.encode('$username:$password'))}',
       _client = client ?? http.Client() {
    if (username.contains(':') || origin.userInfo.isNotEmpty) {
      throw ArgumentError('Invalid account URL or username');
    }
    _checkUri(origin);
  }
  final Uri origin;
  final String _authorization;
  final String _username, _password;
  final String Function()? _nonceGenerator;
  DigestAuth? _digest;
  final http.Client _client;
  final bool allowInsecureLoopback;

  /// Explicit user opt-in for an `http://` origin, e.g. a server reachable only
  /// through an encrypted overlay network. The origin check still forbids any
  /// switch of scheme, host or port, so HTTPS is never downgraded implicitly.
  final bool allowPlainHttp;
  final Duration timeout;

  void _checkUri(Uri uri) {
    final loopback = const ['127.0.0.1', 'localhost', '::1'].contains(uri.host);
    if ((uri.scheme != 'https' &&
            !(uri.scheme == 'http' &&
                (allowPlainHttp || allowInsecureLoopback && loopback))) ||
        uri.origin != origin.origin ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      throw ArgumentError('DAV URL must use the configured secure origin');
    }
  }

  Future<http.Response> _request(
    String method,
    Uri uri, {
    String? body,
    Map<String, String> headers = const {},
    bool discoveryRedirects = false,
    int maxResponseBytes = 16 * 1024 * 1024,
  }) async {
    _checkUri(uri);
    final abort = Completer<void>();
    return (() async {
      for (var attempt = 0; attempt < 3; attempt++) {
        final authorization =
            _digest?.authorization(
              username: _username,
              password: _password,
              method: method,
              uri: uri,
              body: body ?? '',
            ) ??
            _authorization;
        final request =
            http.AbortableRequest(method, uri, abortTrigger: abort.future)
              ..followRedirects = false
              ..headers.addAll({'Authorization': authorization, ...headers});
        if (body != null) request.body = body;
        final response = await _client.send(request);
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response.stream) {
          if (bytes.length + chunk.length > maxResponseBytes) {
            throw const FormatException('DAV response exceeds the size limit');
          }
          bytes.add(chunk);
        }
        final result = http.Response.bytes(
          bytes.takeBytes(),
          response.statusCode,
          headers: response.headers,
        );
        final challenge = result.headers['www-authenticate'];
        if (result.statusCode == 401 &&
            challenge != null &&
            RegExp(r'\bDigest\s', caseSensitive: false).hasMatch(challenge) &&
            attempt < 2) {
          _digest = DigestAuth(challenge, nonceGenerator: _nonceGenerator);
          continue;
        }
        if (discoveryRedirects &&
            const [301, 302, 303, 307, 308].contains(result.statusCode)) {
          final location = result.headers['location'];
          if (location == null || location.isEmpty) {
            throw const FormatException('Discovery redirect without Location');
          }
          throw _DiscoveryRedirect(result.statusCode, uri.resolve(location));
        }
        if (result.statusCode < 200 || result.statusCode >= 300) {
          throw DavFailure(result.statusCode, method);
        }
        return result;
      }
      throw DavFailure(401, method);
    })().timeout(
      timeout,
      onTimeout: () {
        if (!abort.isCompleted) abort.complete();
        throw TimeoutException('DAV request timed out');
      },
    );
  }

  @override
  Future<DavObject> get(Uri href) async {
    final response = await _request(
      'GET',
      href,
      maxResponseBytes: 4 * 1024 * 1024,
    );
    if (response.statusCode != 200) {
      throw const FormatException('Expected a complete GET response');
    }
    return DavObject(
      href,
      response.headers['etag'],
      _decodeDavUtf8(response.bodyBytes),
    );
  }

  @override
  Future<String?> put(Uri href, String body, {String? etag}) async {
    final response = await _request(
      'PUT',
      href,
      body: body,
      headers: {
        'Content-Type': 'text/calendar; charset=utf-8',
        if (etag == null) 'If-None-Match': '*' else 'If-Match': etag,
      },
    );
    return response.headers['etag'];
  }

  @override
  Future<void> delete(Uri href, {required String etag}) async {
    if (etag.isEmpty) throw ArgumentError('A deletion requires an ETag');
    await _request('DELETE', href, headers: {'If-Match': etag});
  }

  Future<XmlDocument> _xml(
    String method,
    Uri uri,
    String body, {
    String? depth = '0',
  }) async {
    final response = await _request(
      method,
      uri,
      body: body,
      headers: {
        'Content-Type': 'application/xml; charset=utf-8',
        'Depth': ?depth,
      },
    );
    return _parseDavXml(response.bodyBytes);
  }

  Future<List<DavCollection>> discover(Uri endpoint) async =>
      (await discoverAccount(endpoint)).collections;
  Future<DavAccountDiscovery> discoverAccount(
    Uri endpoint, {
    bool useWellKnown = true,
  }) => _discoverAccount(this, endpoint, useWellKnown: useWellKnown);

  @override
  Future<List<DavMember>> inventory(Uri collection) async {
    final document = await _xml(
      'PROPFIND',
      collection,
      _propfind('<d:getetag/><d:resourcetype/>'),
      depth: '1',
    );
    return _members(
      document,
      collection,
    ).where((m) => m.href.path != collection.path).toList();
  }

  @override
  Future<DavMultigetResult> multiget(
    Uri collection,
    Iterable<Uri> hrefs, {
    int batchSize = 100,
  }) async {
    _checkUri(collection);
    if (batchSize < 1 || batchSize > 1000) {
      throw ArgumentError.value(batchSize, 'batchSize');
    }
    final requested = hrefs.toSet().toList();
    final prefix = collection.path.endsWith('/')
        ? collection.path
        : '${collection.path}/';
    for (final href in requested) {
      _checkUri(href);
      if (!href.path.startsWith(prefix) || href.path == prefix) {
        throw ArgumentError('Multiget resources must belong to the collection');
      }
    }
    final objects = <DavObject>[];
    final failures = <Uri, int>{};
    for (var start = 0; start < requested.length; start += batchSize) {
      final batch = requested.skip(start).take(batchSize).toSet();
      final body =
          '''<c:calendar-multiget xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
        <d:prop><d:getetag/><c:calendar-data/></d:prop>
        ${batch.map((u) => '<d:href>${XmlText(u.toString()).toXmlString()}</d:href>').join()}
        </c:calendar-multiget>''';
      final document = await _xml('REPORT', collection, body, depth: null);
      final seen = <Uri>{};
      for (final response in _elements(
        document.rootElement,
        _dav,
        'response',
      )) {
        final raw = _child(response, _dav, 'href')?.innerText;
        if (raw == null) {
          throw const FormatException('Multiget response without href');
        }
        final href = collection.resolve(raw);
        if (!batch.contains(href) || !seen.add(href)) {
          throw const FormatException(
            'Unexpected or duplicate multiget resource',
          );
        }
        final direct = _child(response, _dav, 'status');
        if (direct != null && _status(direct.innerText) != 200) {
          failures[href] = _status(direct.innerText);
          continue;
        }
        final props = _successfulProps(response);
        final data = props['{$_cal}calendar-data'];
        if (data == null) {
          int? failure;
          for (final propstat in response.childElements.where(
            (e) => e.name.local == 'propstat' && e.name.namespaceUri == _dav,
          )) {
            final prop = _child(propstat, _dav, 'prop');
            final status = _child(propstat, _dav, 'status');
            if (prop != null &&
                _child(prop, _cal, 'calendar-data') != null &&
                status != null) {
              failure = _status(status.innerText);
            }
          }
          if (failure == null || failure == 200) {
            throw const FormatException('Missing calendar-data');
          }
          failures[href] = failure;
        } else {
          objects.add(
            DavObject(href, props['{$_dav}getetag']?.innerText, data.innerText),
          );
        }
      }
      // Some sabre/dav versions omit missing nodes from a multiget report.
      // Never infer deletion from omission: verify every absent href explicitly.
      for (final href in batch.difference(seen)) {
        try {
          objects.add(await get(href));
        } on DavFailure catch (error) {
          if (error.status == 404 ||
              error.status == 403 ||
              error.status == 410) {
            failures[href] = error.status;
          } else {
            rethrow;
          }
        }
      }
    }
    return DavMultigetResult(objects, failures);
  }

  @override
  Future<DavSyncPage> sync(Uri collection, {String token = ''}) async {
    final escaped = XmlText(token).toXmlString();
    final document = await _xml(
      'REPORT',
      collection,
      '''
      <d:sync-collection xmlns:d="DAV:"><d:sync-token>$escaped</d:sync-token>
      <d:sync-level>1</d:sync-level><d:prop><d:getetag/></d:prop></d:sync-collection>''',
    );
    final next = _child(document.rootElement, _dav, 'sync-token')?.innerText;
    if (next == null || next.isEmpty) {
      throw const FormatException('Missing sync token');
    }
    final members = _members(document, collection);
    final truncated = members.any(
      (m) => m.href.path == collection.path && m.status == 507,
    );
    return DavSyncPage(
      members.where((m) => m.href.path != collection.path).toList(),
      next,
      truncated,
    );
  }

  List<DavMember> _members(XmlDocument document, Uri base) => [
    for (final response in _elements(document.rootElement, _dav, 'response'))
      _member(response, base),
  ];
  DavMember _member(XmlElement response, Uri base) {
    final href = _child(response, _dav, 'href')?.innerText;
    if (href == null) throw const FormatException('DAV response without href');
    final uri = base.resolve(href);
    _checkUri(uri);
    final status = _child(response, _dav, 'status');
    final props = _successfulProps(response);
    if (status == null && props.isEmpty) {
      throw const FormatException('DAV response without successful properties');
    }
    return DavMember(
      uri,
      status == null ? 200 : _status(status.innerText),
      props['{$_dav}getetag']?.innerText,
    );
  }

  void close() => _client.close();
}

String _propfind(String properties) => '''<d:propfind xmlns:d="DAV:"
 xmlns:c="urn:ietf:params:xml:ns:caldav"><d:prop>$properties</d:prop></d:propfind>''';
Iterable<XmlElement> _elements(XmlNode root, String ns, String local) => root
    .descendants
    .whereType<XmlElement>()
    .where((e) => e.name.local == local && e.name.namespaceUri == ns);
XmlElement? _child(XmlNode root, String ns, String local) => root.children
    .whereType<XmlElement>()
    .where((e) => e.name.local == local && e.name.namespaceUri == ns)
    .firstOrNull;
int _status(String value) {
  final match = RegExp(r'^HTTP/\S+\s+(\d{3})(?:\s|$)').firstMatch(value.trim());
  if (match == null) {
    throw const FormatException('Invalid HTTP status in DAV response');
  }
  return int.parse(match.group(1)!);
}

Map<String, XmlElement> _successfulProps(XmlElement response) {
  final result = <String, XmlElement>{};
  for (final propstat in response.childElements.where(
    (e) => e.name.local == 'propstat' && e.name.namespaceUri == _dav,
  )) {
    final status = _child(propstat, _dav, 'status');
    if (status == null) throw const FormatException('Missing property status');
    if (_status(status.innerText) != 200) continue;
    for (final p
        in _child(propstat, _dav, 'prop')?.childElements ?? <XmlElement>[]) {
      result['{${p.name.namespaceUri}}${p.name.local}'] = p;
    }
  }
  return result;
}

String? _hrefProperty(XmlDocument document, String ns, String name) {
  for (final response in _elements(document.rootElement, _dav, 'response')) {
    final property = _successfulProps(response)['{$ns}$name'];
    if (property != null) return _child(property, _dav, 'href')?.innerText;
  }
  return null;
}
