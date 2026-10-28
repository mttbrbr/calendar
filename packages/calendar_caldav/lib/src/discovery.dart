part of '../calendar_caldav.dart';

final class DavPrivileges {
  const DavPrivileges({
    required this.create,
    required this.modify,
    required this.delete,
  });
  final bool create, modify, delete;
  bool get writable => create || modify || delete;
}

final class DavAccountDiscovery {
  DavAccountDiscovery({
    required this.serviceUri,
    required this.principalUri,
    required Iterable<Uri> homeSets,
    required Iterable<DavCollection> collections,
  }) : homeSets = List.unmodifiable(homeSets),
       collections = List.unmodifiable(collections) {
    if (this.homeSets.isEmpty) {
      throw ArgumentError('Account needs a calendar home');
    }
  }
  final Uri serviceUri;
  final Uri? principalUri;
  final List<Uri> homeSets;
  final List<DavCollection> collections;

  /// Older servers may provide the home directly without RFC 5397 principal
  /// discovery. Retain that distinction instead of inventing a principal URL.
  Uri get identityUri =>
      principalUri ??
      (homeSets.toList()..sort((a, b) => a.toString().compareTo(b.toString())))
          .first;
}

/// Discovering another origin is not authorization to send it credentials.
final class DavOriginRedirect implements Exception {
  const DavOriginRedirect(this.target);
  final Uri target;
  @override
  String toString() => 'DAV discovery requires a different trusted origin';
}

final class _DiscoveryRedirect implements Exception {
  const _DiscoveryRedirect(this.status, this.target);
  final int status;
  final Uri target;
}

XmlDocument _parseDavXml(List<int> bytes) {
  final text = _decodeDavUtf8(bytes);
  if (RegExp(r'<!\s*(DOCTYPE|ENTITY)', caseSensitive: false).hasMatch(text)) {
    throw const FormatException('External XML declarations are not supported');
  }
  try {
    final document = XmlDocument.parse(text);
    if (document.rootElement.name.namespaceUri != _dav ||
        document.rootElement.name.local != 'multistatus') {
      throw const FormatException('Expected DAV multistatus');
    }
    return document;
  } on XmlException {
    throw const FormatException('Invalid DAV XML');
  }
}

void _discoveryTarget(CalDavClient client, Uri target) {
  if (target.userInfo.isNotEmpty ||
      target.hasFragment ||
      !target.hasAuthority) {
    throw const FormatException('Unsafe discovery redirect');
  }
  if (target.origin != client.origin.origin) {
    if (target.scheme != 'https') {
      throw const FormatException('Discovery cannot downgrade TLS');
    }
    throw DavOriginRedirect(target);
  }
  client._checkUri(target);
}

String _decodeDavUtf8(List<int> bytes) {
  try {
    return utf8.decode(bytes);
  } on FormatException {
    throw const FormatException('Invalid UTF-8 DAV document');
  }
}

String _reportName(XmlElement element) {
  final name = element.name.local, namespace = element.name.namespaceUri;
  if (namespace == _dav && name == 'sync-collection') return name;
  if (namespace == _cal &&
      const {
        'calendar-multiget',
        'calendar-query',
        'free-busy-query',
      }.contains(name)) {
    return name;
  }
  return '{$namespace}$name';
}

Future<Uri> _discoveryGet(CalDavClient client, Uri initial) async {
  var uri = initial;
  final visited = <Uri>{};
  for (var hop = 0; hop < 8; hop++) {
    if (!visited.add(uri)) {
      throw const FormatException('Discovery redirect loop');
    }
    try {
      await client._request(
        'GET',
        uri,
        discoveryRedirects: true,
        maxResponseBytes: 1024 * 1024,
      );
      return uri;
    } on _DiscoveryRedirect catch (redirect) {
      _discoveryTarget(client, redirect.target);
      uri = redirect.target;
    }
  }
  throw const FormatException('Too many discovery redirects');
}

Future<({Uri uri, XmlDocument document})> _discoveryXml(
  CalDavClient client,
  Uri initial,
  String body, {
  String depth = '0',
}) async {
  var uri = initial;
  final visited = <Uri>{};
  for (var hop = 0; hop < 8; hop++) {
    if (!visited.add(uri)) {
      throw const FormatException('Discovery redirect loop');
    }
    try {
      final response = await client._request(
        'PROPFIND',
        uri,
        body: body,
        discoveryRedirects: true,
        headers: {
          'Content-Type': 'application/xml; charset=utf-8',
          'Depth': depth,
        },
      );
      return (uri: uri, document: _parseDavXml(response.bodyBytes));
    } on _DiscoveryRedirect catch (redirect) {
      _discoveryTarget(client, redirect.target);
      // A 303 response changes the retrieval method to GET. Once its location
      // is resolved, start a new read-only metadata discovery at that URI.
      uri = redirect.status == 303
          ? await _discoveryGet(client, redirect.target)
          : redirect.target;
    }
  }
  throw const FormatException('Too many discovery redirects');
}

List<String> _hrefProperties(
  XmlDocument document,
  String namespace,
  String name,
) => [
  for (final response in _elements(document.rootElement, _dav, 'response'))
    if (_successfulProps(response)['{$namespace}$name'] case final property?)
      for (final href in property.childElements)
        if (href.name.namespaceUri == _dav && href.name.local == 'href')
          href.innerText.trim(),
];

Future<DavAccountDiscovery> _discoverAccount(
  CalDavClient client,
  Uri endpoint, {
  required bool useWellKnown,
}) async {
  client._checkUri(endpoint);
  var service = endpoint;
  if (useWellKnown &&
      (endpoint.path.isEmpty || endpoint.path == '/') &&
      !endpoint.hasQuery) {
    try {
      // RFC 6764 bootstrapping starts at well-known. Follow only the configured
      // origin; the caller must review a different server before reconnecting.
      service = await _discoveryGet(
        client,
        endpoint.resolve('/.well-known/caldav'),
      );
    } on DavFailure catch (error) {
      if (error.status != 404 && error.status != 405) rethrow;
    }
  }
  final first = await _discoveryXml(
    client,
    service,
    _propfind(
      '<d:current-user-principal/><c:calendar-home-set/><d:resourcetype/>',
    ),
  );
  final principal = _hrefProperty(
    first.document,
    _dav,
    'current-user-principal',
  );
  Uri? principalUri = principal == null
      ? null
      : first.uri.resolve(principal.trim());
  if (principalUri != null) client._checkUri(principalUri);
  var homes = _hrefProperties(
    first.document,
    _cal,
    'calendar-home-set',
  ).map(first.uri.resolve).toSet();
  if (homes.isEmpty) {
    if (principalUri == null) {
      throw const FormatException('No current-user-principal');
    }
    final found = await _discoveryXml(
      client,
      principalUri,
      _propfind('<c:calendar-home-set/>'),
    );
    principalUri = found.uri;
    homes = _hrefProperties(
      found.document,
      _cal,
      'calendar-home-set',
    ).map(found.uri.resolve).toSet();
  }
  if (homes.isEmpty) throw const FormatException('No calendar-home-set');
  if (homes.length > 32) {
    throw const FormatException('Calendar home limit exceeded');
  }
  final collections = <Uri, DavCollection>{};
  final canonicalHomes = <Uri>[];
  for (final home in homes) {
    client._checkUri(home);
    final listing = await _discoveryXml(
      client,
      home,
      _propfind(
        '''
      <d:resourcetype/><d:displayname/><c:supported-calendar-component-set/>
      <d:current-user-privilege-set/><d:supported-report-set/><d:sync-token/>''',
      ),
      depth: '1',
    );
    canonicalHomes.add(listing.uri);
    for (final response in _elements(
      listing.document.rootElement,
      _dav,
      'response',
    )) {
      final props = _successfulProps(response),
          type = props['{$_dav}resourcetype'];
      if (type == null || _elements(type, _cal, 'calendar').isEmpty) continue;
      final href = _child(response, _dav, 'href')?.innerText.trim();
      if (href == null || href.isEmpty) {
        throw const FormatException('Collection without href');
      }
      final target = listing.uri.resolve(href);
      client._checkUri(target);
      final componentProperty =
          props['{$_cal}supported-calendar-component-set'];
      final components = componentProperty == null
          ? {'VEVENT', 'VTODO'}
          : <String>{
              for (final value in _elements(componentProperty, _cal, 'comp'))
                if (value.getAttribute('name') case final name?)
                  name.toUpperCase(),
            };
      if (components.isEmpty) {
        throw const FormatException('Empty supported component property');
      }
      final privilegeProperty = props['{$_dav}current-user-privilege-set'];
      bool has(String name) =>
          privilegeProperty != null &&
          _elements(privilegeProperty, _dav, name).isNotEmpty;
      final all = has('all') || has('write');
      final privileges = DavPrivileges(
        create: all || has('bind'),
        modify: all || has('write-content'),
        delete: all || has('unbind'),
      );
      final reports = props['{$_dav}supported-report-set'];
      collections.putIfAbsent(
        target,
        () => DavCollection(
          href: target,
          name: props['{$_dav}displayname']?.innerText ?? target.path,
          components: Set.unmodifiable(components),
          unrestrictedComponents: componentProperty == null,
          writable: privileges.writable,
          privileges: privilegeProperty == null ? null : privileges,
          reports: {
            if (reports != null)
              for (final report in _elements(reports, _dav, 'report'))
                for (final child in report.childElements) _reportName(child),
          },
          syncToken: props['{$_dav}sync-token']?.innerText,
        ),
      );
    }
  }
  return DavAccountDiscovery(
    serviceUri: first.uri,
    principalUri: principalUri,
    homeSets: canonicalHomes.toSet(),
    collections: collections.values,
  );
}
