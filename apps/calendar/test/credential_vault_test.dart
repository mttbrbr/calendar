import 'package:calendar_app/accounts/credential_vault.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  test('native errors do not expose credentials or diagnostics', () async {
    const vault = DeviceCredentialVault(storage: _BrokenStorage());
    await expectLater(
      vault.read('first'),
      throwsA(
        isA<CredentialVaultFailure>().having(
          (error) => error.toString(),
          'redacted message',
          isNot(contains('fixture-secret')),
        ),
      ),
    );
  });
  test(
    'credential keys are isolated per account and delete only that credential',
    () async {
      const vault = DeviceCredentialVault();
      await vault.write('first', 'fixture-first');
      await vault.write('second', 'fixture-second');
      expect(await vault.read('first'), 'fixture-first');
      expect(await vault.read('second'), 'fixture-second');
      await vault.delete('first');
      expect(await vault.read('first'), isNull);
      expect(await vault.read('second'), 'fixture-second');
    },
  );
  test('credential identifiers cannot be raw URLs or contain other namespace paths', () async {
    const vault = DeviceCredentialVault();
    expect(
      () => vault.read('https://example.test/dav.php/'),
      throwsArgumentError,
    );
    expect(() => vault.write('../other', 'fixture'), throwsArgumentError);
    expect(() => vault.delete(''), throwsArgumentError);
  });
  test(
    'OS profile disables automatic key reset and cross-device keychain sync',
    () {
      final storage = DeviceCredentialVault.secureStorage;
      expect(storage.aOptions.toMap()['resetOnError'], 'false');
      expect(storage.aOptions.toMap()['migrateOnAlgorithmChange'], 'false');
      expect(storage.iOptions.toMap()['synchronizable'], 'false');
      expect(
        storage.iOptions.toMap()['accessibility'],
        'first_unlock_this_device',
      );
    },
  );
}

class _BrokenStorage extends FlutterSecureStorage {
  const _BrokenStorage();
  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    throw PlatformException(
      code: 'fixture-secret',
      message: 'fixture-secret',
      details: 'fixture-secret',
    );
  }
}
