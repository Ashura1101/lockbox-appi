import 'dart:ffi';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

import 'package:lockbox_mobile/core/crypto/crypto_e2ee.dart';
import 'package:lockbox_mobile/core/crypto/fernet.dart';
import 'package:lockbox_mobile/services/e2ee_local_vault_service.dart';

List<int> hexToBytes(String hex) {
  final clean = hex.replaceAll(' ', '').trim();
  final bytes = <int>[];
  for (int i = 0; i < clean.length; i += 2) {
    bytes.add(int.parse(clean.substring(i, i + 2), radix: 16));
  }
  return bytes;
}

String bytesToHex(List<int> bytes) {
  final sb = StringBuffer();
  for (final b in bytes) {
    sb.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return sb.toString();
}

void main() {
  setUpAll(() {
    if (Platform.isWindows) {
      try {
        DynamicLibrary.open('sqlite3.dll');
      } catch (_) {
        try {
          DynamicLibrary.open(
            r'C:\Users\yefer\AppData\Local\Programs\Python\Python311\DLLs\sqlite3.dll',
          );
        } catch (_) {}
      }
    }
  });

  group('Cross-Platform Interoperability & Recovery Tests (Mobile / Dart)', () {
    test('1. Dart Opens & Decrypts Real SQLite Vault Created by Python', () async {
      final possiblePaths = [
        '../lockbox_desktop/tests/vectors/cross_vault_py_to_dart.db',
        'lockbox_desktop/tests/vectors/cross_vault_py_to_dart.db',
        '../../lockbox_desktop/tests/vectors/cross_vault_py_to_dart.db',
      ];
      String? dbPath;
      for (final p in possiblePaths) {
        if (File(p).existsSync()) {
          dbPath = p;
          break;
        }
      }
      expect(dbPath, isNotNull, reason: 'No se encontró cross_vault_py_to_dart.db');

      const masterPassword = 'CrossPlatformMasterPass#2026!';
      const usuarioId = 'cross_platform_user_01';

      // Crear copia temporal para no mutar el vector base
      final tempDir = Directory.systemTemp.createTempSync('lockbox_cross_test_');
      final testCopyPath = '${tempDir.path}/cross_test.db';
      File(dbPath!).copySync(testCopyPath);

      final vault = await E2EELocalVaultService.openVault(
        dbPath: testCopyPath,
        masterPassword: masterPassword,
      );

      expect(vault.isUnlocked, isTrue);
      expect(vault.usuarioId, equals(usuarioId));

      final items = await vault.listCredentials();
      expect(items.length, greaterThanOrEqualTo(2));

      final bySite = {for (var i in items) i['sitio_web']: i};
      expect(bySite.containsKey('https://github.com'), isTrue);
      expect(bySite['https://github.com']!['login_user'], equals('python_dev'));
      expect(bySite['https://github.com']!['password'], equals('PythonGeneratedPass#1'));
      expect(bySite['https://github.com']!['categoria'], equals('Codigo'));

      expect(bySite.containsKey('https://google.com'), isTrue);
      expect(bySite['https://google.com']!['login_user'], equals('admin@google.com'));
      expect(bySite['https://google.com']!['password'], equals('PythonGeneratedPass#2'));

      // Modificar credencial desde Dart
      final updated = await vault.updateCredential(
        bySite['https://google.com']!['id'] as String,
        password: 'PasswordUpdatedByMobileDart#2026',
        notas: 'Editado desde cliente Android Dart',
      );
      expect(updated['password'], equals('PasswordUpdatedByMobileDart#2026'));
      expect(updated['notas'], equals('Editado desde cliente Android Dart'));
      expect(updated['version'], equals((bySite['https://google.com']!['version'] as int) + 1));

      vault.close();
      tempDir.deleteSync(recursive: true);
    });

    test('2. Zero-Knowledge Account Recovery: Recovery Key -> VEK -> New Master Password', () async {
      const usuarioId = 'bob_recovery_user';
      const oldPassword = 'OldForgottenPassword#2026';
      const newPassword = 'NewMasterPassword#2026!';

      // 1. Configuración inicial de la cuenta
      final vek = generateVek();
      final oldSalt = generateVek().sublist(0, 16);
      final oldSecret = await deriveMasterSecret(oldPassword, oldSalt, profile: 'A');
      final oldDerived = await deriveKeysFromMasterSecret(oldSecret);

      final recoveryKey = generateRecoveryKey();
      final rkek = await deriveRkekFromRecoveryKey(recoveryKey);

      // Envolver VEK con Master KEK y con Recovery RKEK
      await wrapVekMaster(vek, oldDerived.kek, usuarioId);
      final wrappedRecovery = await wrapVekRecovery(vek, rkek, usuarioId);

      // 2. Olvido de contraseña: Desenrollar VEK usando ÚNICAMENTE la Recovery Key
      final recoveredVek = await unwrapVekRecovery(
        wrappedRecovery.ciphertext,
        wrappedRecovery.nonce,
        rkek,
        usuarioId,
      );
      expect(recoveredVek, equals(vek));

      // 3. Establecer nueva contraseña maestra
      final newSalt = generateVek().sublist(0, 16);
      final newSecret = await deriveMasterSecret(newPassword, newSalt, profile: 'A');
      final newDerived = await deriveKeysFromMasterSecret(newSecret);

      // Re-envolver VEK bajo nueva KEK
      final newWrappedMaster = await wrapVekMaster(recoveredVek, newDerived.kek, usuarioId);

      // 4. Verificar que la nueva contraseña desbloquea la VEK
      final unlockedVek = await unwrapVekMaster(
        newWrappedMaster.ciphertext,
        newWrappedMaster.nonce,
        newDerived.kek,
        usuarioId,
      );
      expect(unlockedVek, equals(vek));

      // Verificar que la contraseña antigua ya no funciona con el nuevo wrapped_master
      expect(
        () async => await unwrapVekMaster(
          newWrappedMaster.ciphertext,
          newWrappedMaster.nonce,
          oldDerived.kek,
          usuarioId,
        ),
        throwsA(isA<AuthenticationException>()),
      );
    });

    test('3. Fernet to E2EE Full Re-Encryption Cycle', () async {
      // Simula el ciclo de migración para una credencial legada
      const rawKeyHex = '205864fe43072c0d56c75daf0d825421609413d35c869bc2b2b0b5a5ba32d573';
      const legacyTokenB64 =
          'gAAAAABq87NwCVwXApovS5I_RPo9cIUIz_fj9bsUqT0I0fdgic2YmnYMS63zp3eIEzRnBa01TKNLsFiYybyO823BzrRFBwzxB92YeHkd-k19oTKqvra4Qso=';

      // 1. Descifrar Fernet con la clave derivada
      final rawKey = hexToBytes(rawKeyHex);
      final decryptedPassword = await decryptFernetBase64(legacyTokenB64, rawKey);
      expect(decryptedPassword, equals('MiSuperPasswordLegado!99'));

      // 2. Re-cifrar bajo VEK con AES-256-GCM + AAD canónico
      final vek = generateVek();
      const usuarioId = 'migrated_user_01';
      const itemId = 'cred_legacy_001';
      final record = {
        'sitio_web': 'https://legacy-site.com',
        'login_user': 'old_user',
        'password': decryptedPassword,
        'categoria': 'Migrados',
        'notas': 'Migrado automáticamente a E2EE',
      };

      final enc = await encryptVaultRecord(record, vek, usuarioId, itemId, 1);

      // 3. Descifrar bajo el nuevo formato E2EE
      final restored = await decryptVaultRecord(
        enc.ciphertext,
        enc.nonce,
        vek,
        usuarioId,
        itemId,
        1,
      );

      expect(restored['password'], equals('MiSuperPasswordLegado!99'));
      expect(restored['sitio_web'], equals('https://legacy-site.com'));
      expect(restored['categoria'], equals('Migrados'));
    });
  });
}
