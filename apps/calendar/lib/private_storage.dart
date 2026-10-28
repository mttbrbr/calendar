import 'package:flutter/services.dart';

const _channel = MethodChannel('calendar/private-storage');

/// Called before opening SQLite, including its WAL and shared-memory files.
/// A native failure must preserve the archive and stop accepting new writes.
Future<void> prepareIosPrivateStorage() async {
  final protected = await _channel
      .invokeMethod<bool>('excludeApplicationSupportFromBackup')
      .timeout(const Duration(seconds: 5));
  if (protected != true) throw StateError('Private storage is not prepared');
}
