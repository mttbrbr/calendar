import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Native errors can contain platform diagnostics or key material. Retain no
/// native message/cause at the app boundary, including on unsupported platforms.
final class CredentialVaultFailure implements Exception {
  const CredentialVaultFailure();
  @override
  String toString() => 'Secure credential storage is unavailable';
}

abstract interface class CredentialVault {
  Future<void> write(String accountId, String password);
  Future<String?> read(String accountId);
  Future<void> delete(String accountId);
}

/// Only the opaque account key and password enter the OS vault. Credentials
/// never enter preferences, SQLite, backups, logs or a proprietary server.
final class DeviceCredentialVault implements CredentialVault {
  const DeviceCredentialVault({this._storage = secureStorage});
  static const secureStorage = FlutterSecureStorage(
    aOptions: AndroidOptions(
      resetOnError: false,
      migrateOnAlgorithmChange: false,
      storageNamespace: 'calendar.credentials.v1',
    ),
    iOptions: IOSOptions(
      accountName: 'calendar.credentials.v1',
      accessibility: KeychainAccessibility.first_unlock_this_device,
      synchronizable: false,
    ),
  );
  final FlutterSecureStorage _storage;
  Future<T> _guard<T>(Future<T> Function() operation) async {
    try {
      return await operation();
    } on Exception {
      throw const CredentialVaultFailure();
    }
  }

  String _key(String accountId) {
    if (!RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_-]{0,127}$').hasMatch(accountId)) {
      throw ArgumentError('Invalid account identity');
    }
    return 'caldav.$accountId.password';
  }

  @override
  Future<void> write(String accountId, String password) {
    final key = _key(accountId);
    return _guard(() => _storage.write(key: key, value: password));
  }

  @override
  Future<String?> read(String accountId) {
    final key = _key(accountId);
    return _guard(() => _storage.read(key: key));
  }

  @override
  Future<void> delete(String accountId) {
    final key = _key(accountId);
    return _guard(() => _storage.delete(key: key));
  }
}
