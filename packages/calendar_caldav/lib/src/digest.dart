import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

final class DigestAuth {
  DigestAuth(String header, {String Function()? nonceGenerator})
    : cnonce = (nonceGenerator ?? _randomNonce)() {
    final start = RegExp(
      r'\bDigest\s+',
      caseSensitive: false,
    ).firstMatch(header);
    if (start == null) {
      throw const FormatException('No supported authentication challenge');
    }
    final text = header
        .substring(start.end)
        .split(
          RegExp(r',\s*(?:Basic|Bearer|Negotiate)\s', caseSensitive: false),
        )
        .first;
    final pattern = RegExp(
      r'([a-zA-Z][a-zA-Z0-9_-]*)\s*=\s*(?:"((?:[^"\\]|\\.)*)"|([^,\s]+))',
    );
    for (final match in pattern.allMatches(text)) {
      parameters[match
          .group(1)!
          .toLowerCase()] = (match.group(2) ?? match.group(3)!)
          .replaceAllMapped(RegExp(r'\\(.)'), (m) => m.group(1)!);
    }
    if (!parameters.containsKey('realm') || !parameters.containsKey('nonce')) {
      throw const FormatException('Incomplete Digest challenge');
    }
    final algorithm = (parameters['algorithm'] ?? 'MD5').toUpperCase();
    if (!const {
      'MD5',
      'MD5-SESS',
      'SHA-256',
      'SHA-256-SESS',
    }.contains(algorithm)) {
      throw const FormatException('Unsupported Digest algorithm');
    }
    final qops = parameters['qop']?.split(',').map((v) => v.trim()).toSet();
    if (qops != null && !qops.contains('auth') && !qops.contains('auth-int')) {
      throw const FormatException('Unsupported Digest protection');
    }
  }
  final parameters = <String, String>{};
  final String cnonce;
  int _count = 0;

  String authorization({
    required String username,
    required String password,
    required String method,
    required Uri uri,
    required String body,
  }) {
    final realm = parameters['realm']!, nonce = parameters['nonce']!;
    final algorithm = (parameters['algorithm'] ?? 'MD5').toUpperCase();
    final hash = algorithm.startsWith('SHA-256') ? sha256 : md5;
    String h(String value) => hash.convert(utf8.encode(value)).toString();
    final target =
        '${uri.path.isEmpty ? '/' : uri.path}${uri.hasQuery ? '?${uri.query}' : ''}';
    final qop = parameters['qop'] == null
        ? null
        : parameters['qop']!.split(',').map((s) => s.trim()).contains('auth')
        ? 'auth'
        : 'auth-int';
    final nc = (++_count).toRadixString(16).padLeft(8, '0');
    var a1 = h('$username:$realm:$password');
    if (algorithm.endsWith('-SESS')) a1 = h('$a1:$nonce:$cnonce');
    final a2 = h('$method:$target${qop == 'auth-int' ? ':${h(body)}' : ''}');
    final response = qop == null
        ? h('$a1:$nonce:$a2')
        : h('$a1:$nonce:$nc:$cnonce:$qop:$a2');
    final userhash = parameters['userhash'] == 'true';
    return 'Digest ${[
      'username=${_quote(userhash ? h('$username:$realm') : username)}',
      'realm=${_quote(realm)}',
      'nonce=${_quote(nonce)}',
      'uri=${_quote(target)}',
      'response=${_quote(response)}',
      'algorithm=$algorithm',
      if (qop != null) ...['qop=$qop', 'nc=$nc', 'cnonce=${_quote(cnonce)}'] else if (algorithm.endsWith('-SESS')) 'cnonce=${_quote(cnonce)}',
      if (parameters['opaque'] != null) 'opaque=${_quote(parameters['opaque']!)}',
      if (userhash) 'userhash=true',
    ].join(', ')}';
  }
}

String _quote(String value) =>
    '"${value.replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"';
String _randomNonce() =>
    base64UrlEncode(List.generate(24, (_) => Random.secure().nextInt(256)));
