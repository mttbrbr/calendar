import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:calendar_caldav/calendar_caldav.dart';
import 'package:calendar_store/calendar_store.dart';
import 'package:calendar_sync/calendar_sync.dart';
import 'package:flutter/foundation.dart';

import 'credential_vault.dart';

/// Owns foreground network scheduling. Local writes return after durable staging,
/// never after a network request. OS background execution is not assumed.
class CalendarRuntime extends ChangeNotifier {
  CalendarRuntime(
    CalendarDatabase database, {
    this.vault = const DeviceCredentialVault(),
    this.clientFactory = _client,
  }) : accounts = DavAccountStore(database, allowPlainHttp: true),
       resources = DavResourceStore(database) {
    documents = DavDocumentRepository(resources, accounts, onChanged: _edited);
    repository = LocalCalendarRepository(database, remote: documents);
  }
  final CredentialVault vault;
  final CalDavClient Function(Uri, String, String) clientFactory;
  final DavAccountStore accounts;
  final DavResourceStore resources;
  late final DavDocumentRepository documents;
  late final LocalCalendarRepository repository;
  List<StoredAccount> configured = const [];
  Map<String, ResourceQueueStatus> queues = const {};
  final Map<String, String> errors = {};
  final Set<String> _authRequired = {}, _syncedAccounts = {};
  Future<void>? _running;
  Timer? _timer;
  bool _foreground = true, connecting = false, _disposed = false;
  int _failures = 0;
  bool _moreWork = false;
  bool get syncing => _running != null;
  int get pending => queues.values.fold(0, (n, s) => n + s.pending);
  int get conflicts => queues.values.fold(0, (n, s) => n + s.conflicts);
  String get label => syncing
      ? 'Syncing…'
      : errors.isNotEmpty
      ? 'Sync needs attention'
      : conflicts > 0
      ? '$conflicts conflicts to resolve'
      : pending > 0
      ? 'Saved on this device · $pending pending'
      : _moreWork
      ? 'Sync not finished'
      : configured.isEmpty
      ? 'On this device'
      : configured.every((a) => !a.enabled)
      ? 'Sync paused'
      : configured
            .where((a) => a.enabled)
            .any((a) => !_syncedAccounts.contains(a.id))
      ? 'Ready to sync'
      : 'Synced';

  Future<void> initialize() async {
    final preferences = await repository.readPreferences();
    for (final entry in {
      'caldav.auth_required': _authRequired,
      'caldav.synced_accounts': _syncedAccounts,
    }.entries) {
      try {
        final ids = jsonDecode(preferences[entry.key] ?? '[]');
        if (ids is List) entry.value.addAll(ids.whereType<String>());
      } on FormatException {
        /* Keep the archive and retry access normally. */
      }
    }
    await refresh();
    for (final id in _authRequired) {
      errors[id] = 'Sign in again to update your credentials.';
    }
  }

  Future<void> refresh() async {
    configured = await accounts.accounts();
    await documents.readItems();
    final statuses = <String, ResourceQueueStatus>{};
    for (final collection in documents.collections) {
      statuses[collection.id] = await resources.queueStatus(collection.id);
    }
    queues = Map.unmodifiable(statuses);
    repository.refresh();
    if (!_disposed) notifyListeners();
  }

  void _edited() {
    // Queue status is refreshed asynchronously, while the committed item can
    // already repaint. Debouncing coalesces consecutive drag/editor operations.
    unawaited(
      refresh().catchError((Object _) {
        errors['archive'] = 'Could not update the storage status.';
        if (!_disposed) notifyListeners();
      }),
    );
    _schedule(const Duration(milliseconds: 1200));
  }

  void _schedule(Duration delay) {
    _timer?.cancel();
    if (_foreground && !_disposed && !connecting) {
      _timer = Timer(delay, () => unawaited(synchronize()));
    }
  }

  void foreground(bool value) {
    _foreground = value;
    if (value) {
      _schedule(const Duration(milliseconds: 250));
    } else {
      _timer?.cancel();
    }
  }

  Future<void> connect({
    required Uri endpoint,
    required String username,
    required String password,
    String? expectedAccountId,
  }) async {
    if (connecting) throw StateError('Connection already running');
    // HTTP is only reachable through parseEndpoint(allowHttp: true), i.e. the
    // explicit switch in the connection form.
    if (endpoint.scheme != 'https' && endpoint.scheme != 'http' ||
        endpoint.host.isEmpty ||
        endpoint.userInfo.isNotEmpty ||
        endpoint.hasQuery ||
        endpoint.hasFragment ||
        username.trim().isEmpty ||
        username.contains(':') ||
        password.isEmpty) {
      throw const FormatException('Use an HTTPS DAV URL and credentials');
    }
    connecting = true;
    _timer?.cancel();
    notifyListeners();
    await _running;
    CalDavClient? client;
    try {
      client = clientFactory(endpoint, username, password);
      final discovery = await _discover(client, endpoint);
      if (discovery.collections.isEmpty) {
        throw const FormatException('No calendars discovered');
      }
      final id = accountIdForDiscovery(discovery, username);
      if (expectedAccountId != null && id != expectedAccountId) {
        throw const FormatException('Account identity changed');
      }
      final old = await accounts.account(id);
      final previous = await vault.read(id);
      await vault.write(id, password);
      try {
        await persistDiscoveredAccount(
          store: accounts,
          discovery: discovery,
          username: username,
          expectedRevision: old?.revision,
        );
      } catch (_) {
        if (previous != null) {
          await vault.write(id, previous);
        } else {
          await vault.delete(id);
        }
        rethrow;
      }
      _authRequired.remove(id);
      errors.remove(id);
      await repository.writePreference(
        'caldav.auth_required',
        jsonEncode(_authRequired.toList()),
      );
      await refresh();
    } finally {
      client?.close();
      connecting = false;
      _schedule(const Duration(minutes: 3));
      if (!_disposed) notifyListeners();
    }
    _schedule(Duration.zero);
  }

  /// A bare origin is tried first (RFC 6764 well-known), then Baïkal's
  /// conventional `dav.php` endpoint on the same origin. Authentication, TLS
  /// and cross-origin failures stop immediately instead of probing further.
  Future<DavAccountDiscovery> _discover(
    CalDavClient client,
    Uri endpoint,
  ) async {
    Object? first;
    for (final candidate in discoveryCandidates(endpoint)) {
      try {
        final discovery = await client.discoverAccount(candidate);
        if (discovery.collections.isNotEmpty) return discovery;
        first ??= const FormatException('No calendars discovered');
      } on DavFailure catch (error) {
        if (!const {404, 405, 501}.contains(error.status)) rethrow;
        first ??= error;
      } on FormatException catch (error) {
        first ??= error;
      } on ArgumentError catch (error) {
        first ??= error;
      }
    }
    throw first!;
  }

  Future<void> setEnabled(StoredAccount account, bool enabled) async {
    await _running;
    await accounts.setEnabled(
      account.id,
      enabled: enabled,
      expectedRevision: account.revision,
    );
    await refresh();
    if (enabled) _schedule(Duration.zero);
  }

  Future<void> synchronize() {
    if (connecting || _disposed) return Future.value();
    if (_running != null) return _running!;
    final completer = Completer<void>();
    _running = completer.future;
    notifyListeners();
    unawaited(() async {
      var failed = false;
      _moreWork = false;
      try {
        for (final account in await accounts.accounts()) {
          if (!account.enabled || _authRequired.contains(account.id)) continue;
          CalDavClient? client;
          try {
            final password = await vault.read(account.credentialKey);
            if (password == null) throw const CredentialVaultFailure();
            client = clientFactory(
              Uri.parse(account.endpoint),
              account.username,
              password,
            );
            final coordinator = SyncCoordinator(
              store: resources,
              transport: client,
            );
            for (final collection in await resources.collections(account.id)) {
              final result = await coordinator.synchronize(collection.id);
              _moreWork |= result.moreWork;
              await refresh(); // Progressive collection visibility, not every packet.
            }
            errors.remove(account.id);
            _syncedAccounts.add(account.id);
            await repository.writePreference(
              'caldav.synced_accounts',
              jsonEncode(_syncedAccounts.toList()),
            );
          } catch (error) {
            failed = true;
            errors[account.id] = connectionError(error);
            if (error is DavFailure && error.isAuthentication ||
                error is CredentialVaultFailure) {
              _authRequired.add(account.id);
              await repository.writePreference(
                'caldav.auth_required',
                jsonEncode(_authRequired.toList()),
              );
            }
          } finally {
            client?.close();
          }
        }
        await refresh();
      } catch (_) {
        failed = true;
        errors['archive'] = 'Storage unavailable. Your data has been kept.';
      } finally {
        _running = null;
        if (!_disposed) notifyListeners();
        completer.complete();
        _failures = failed ? (_failures + 1).clamp(0, 5) : 0;
        // Low frequency foreground refresh; backoff does not bypass durable job retryAt.
        _schedule(
          Duration(
            seconds: failed
                ? 30 * (1 << _failures)
                : pending > 0 || _moreWork
                ? 15
                : 180,
          ),
        );
      }
    }());
    return completer.future;
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}

/// Same-origin endpoints worth probing for a user-supplied DAV URL.
List<Uri> discoveryCandidates(Uri endpoint) => [
  endpoint,
  if (endpoint.path.isEmpty || endpoint.path == '/')
    endpoint.replace(path: '/dav.php/'),
];

/// Accepts a host typed without scheme. `http://` requires [allowHttp]; with it
/// a bare host uses HTTP, while an explicit `https://` is always kept.
Uri? parseEndpoint(String input, {bool allowHttp = false}) {
  final text = input.trim();
  if (text.isEmpty) return null;
  final uri = Uri.tryParse(
    text.contains('://') ? text : '${allowHttp ? 'http' : 'https'}://$text',
  );
  if (uri == null ||
      !(uri.scheme == 'https' || allowHttp && uri.scheme == 'http') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    return null;
  }
  return uri.path.isEmpty ? uri.replace(path: '/') : uri;
}

String connectionError(Object error) {
  if (error is DavFailure) {
    if (error.status == 401) {
      return 'Invalid username or password. Update your credentials.';
    }
    if (error.status == 403) {
      return 'The server does not allow this operation. Check the permissions.';
    }
    if (error.status == 404) {
      return 'CalDAV address not found. Check the server URL.';
    }
    return 'The server is unavailable (HTTP ${error.status}). Local data is safe.';
  }
  if (error is DavOriginRedirect) {
    return 'The server redirects to another domain. Enter its HTTPS URL directly after verifying it.';
  }
  if (error is HandshakeException) {
    return 'Invalid or untrusted HTTPS certificate. Check the server certificate.';
  }
  if (error is CredentialVaultFailure) {
    return 'Secure storage unavailable or credentials missing. Unlock the device and sign in again.';
  }
  if (error is FormatException || error is ArgumentError) {
    return 'Invalid configuration or no calendars found. Check the HTTPS URL and account.';
  }
  return 'Connection failed. Check the network and server; your changes stay on the device.';
}

/// A stored `http://` endpoint exists only after the user's explicit opt-in.
CalDavClient _client(Uri endpoint, String username, String password) =>
    CalDavClient(
      origin: endpoint,
      username: username,
      password: password,
      allowPlainHttp: endpoint.scheme == 'http',
    );
