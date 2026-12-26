import 'dart:ffi';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'package:lockbox_mobile/services/e2ee_local_vault_service.dart';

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

  group('E2EE Local Vault SQLite Tests (Mobile / Dart)', () {
    late Directory tempDir;
    late String dbPath;
    const usuarioId = 'android_vault_user';
    const masterPassword = 'MasterPassword#2026!';
    const deviceId = 'dev_android_test_01';

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('lockbox_test_vault_');
      dbPath = '${tempDir.path}/test_vault.db';
    });

    tearDown(() {
      try {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    });

    test('1. Initialize New Vault & Verify 0 Sensitive Fields in SQLite Schema', () async {
      final initRes = await E2EELocalVaultService.initializeNewVault(
        dbPath: dbPath,
        usuarioId: usuarioId,
        masterPassword: masterPassword,
        deviceId: deviceId,
      );

      expect(initRes.vault.isUnlocked, isTrue);
      expect(initRes.recoveryKey.length, equals(32));

      // Agregar credencial
      const secretPass = 'UltraSecret123!';
      const secretSite = 'https://secure-bank.example.com';
      const secretUser = 'super_bank_user';
      const secretNotes = 'Notas confidenciales sobre la cuenta';

      final itemId = await initRes.vault.addCredential(
        sitioWeb: secretSite,
        loginUser: secretUser,
        password: secretPass,
        categoria: 'Bancos',
        notas: secretNotes,
      );

      // Comprobación directa en bajo nivel de SQLite: 0 campos en claro
      final rawDb = sqlite3.open(dbPath);
      final rawRows = rawDb.select('SELECT * FROM local_vault_items WHERE id = ?', [itemId]);
      expect(rawRows.length, equals(1));

      final row = rawRows.first;
      final columnNames = row.keys.toList();

      // Ninguna de estas palabras puede existir como nombre de columna
      expect(columnNames.contains('sitio_web'), isFalse);
      expect(columnNames.contains('title'), isFalse);
      expect(columnNames.contains('login_user'), isFalse);
      expect(columnNames.contains('password'), isFalse);
      expect(columnNames.contains('notas'), isFalse);
      expect(columnNames.contains('categoria'), isFalse);

      // Comprobar que los textos sensibles no aparecen en claro en ningún valor crudo de la fila
      for (final val in row.values) {
        final strVal = val?.toString() ?? '';
        expect(strVal.contains(secretPass), isFalse);
        expect(strVal.contains(secretSite), isFalse);
        expect(strVal.contains(secretUser), isFalse);
        expect(strVal.contains(secretNotes), isFalse);
      }
      rawDb.close();

      initRes.vault.close();
    });

    test('2. Complete Offline CRUD & Dirty Status Tracking', () async {
      final initRes = await E2EELocalVaultService.initializeNewVault(
        dbPath: dbPath,
        usuarioId: usuarioId,
        masterPassword: masterPassword,
        deviceId: deviceId,
      );
      final vault = initRes.vault;

      // CREATE -> DIRTY_CREATE
      final itemId = await vault.addCredential(
        sitioWeb: 'https://github.com',
        loginUser: 'octocat',
        password: 'GithubPassword#1',
        categoria: 'Trabajo',
      );

      var item = await vault.getCredential(itemId);
      expect(item['sync_status'], equals('DIRTY_CREATE'));
      expect(item['version'], equals(1));
      expect(item['password'], equals('GithubPassword#1'));

      // Mark SYNCED
      vault.markSynced(itemId, 101, 1);
      item = await vault.getCredential(itemId);
      expect(item['sync_status'], equals('SYNCED'));
      expect(item['server_seq'], equals(101));

      // UPDATE -> DIRTY_UPDATE
      final updated = await vault.updateCredential(
        itemId,
        password: 'UpdatedGithubPassword#2',
        notas: 'Clave rotada',
      );
      expect(updated['sync_status'], equals('DIRTY_UPDATE'));
      expect(updated['version'], equals(2));
      expect(updated['password'], equals('UpdatedGithubPassword#2'));
      expect(updated['notas'], equals('Clave rotada'));

      // DELETE -> DIRTY_DELETE
      await vault.deleteCredential(itemId);
      final pending = vault.getPendingMutations();
      expect(pending.length, equals(1));
      expect(pending.first['sync_status'], equals('DIRTY_DELETE'));
      expect(pending.first['deleted_at'], isNotNull);

      // Item ya no aparece en listCredentials()
      final activeList = await vault.listCredentials();
      expect(activeList.isEmpty, isTrue);

      vault.close();
    });

    test('3. In-Memory Search Without Plaintext Index', () async {
      final initRes = await E2EELocalVaultService.initializeNewVault(
        dbPath: dbPath,
        usuarioId: usuarioId,
        masterPassword: masterPassword,
        deviceId: deviceId,
      );
      final vault = initRes.vault;

      await vault.addCredential(
        sitioWeb: 'https://paypal.com',
        loginUser: 'payer@example.com',
        password: 'PaypalPassword#1',
        categoria: 'Finanzas',
      );
      await vault.addCredential(
        sitioWeb: 'https://gitlab.com',
        loginUser: 'developer',
        password: 'GitlabPassword#2',
        categoria: 'Trabajo',
      );

      final searchPay = await vault.searchCredentials('paypal');
      expect(searchPay.length, equals(1));
      expect(searchPay.first['sitio_web'], equals('https://paypal.com'));

      final searchDev = await vault.searchCredentials('developer');
      expect(searchDev.length, equals(1));
      expect(searchDev.first['login_user'], equals('developer'));

      vault.close();
    });

    test('4. Lock, Unlock & Wrong Password Rejection', () async {
      final initRes = await E2EELocalVaultService.initializeNewVault(
        dbPath: dbPath,
        usuarioId: usuarioId,
        masterPassword: masterPassword,
        deviceId: deviceId,
      );
      final vault = initRes.vault;

      final itemId = await vault.addCredential(
        sitioWeb: 'https://test.com',
        loginUser: 'user',
        password: 'Pass',
      );

      // Bloquear bóveda
      vault.lock();
      expect(vault.isUnlocked, isFalse);
      expect(
        () async => await vault.getCredential(itemId),
        throwsA(isA<VaultLockedException>()),
      );
      vault.close();

      // Abrir con contraseña incorrecta
      expect(
        () async => await E2EELocalVaultService.openVault(
          dbPath: dbPath,
          masterPassword: 'WrongPassword!',
        ),
        throwsA(isA<AuthenticationFailedException>()),
      );

      // Abrir con contraseña correcta
      final reopened = await E2EELocalVaultService.openVault(
        dbPath: dbPath,
        masterPassword: masterPassword,
      );
      expect(reopened.isUnlocked, isTrue);
      final item = await reopened.getCredential(itemId);
      expect(item['password'], equals('Pass'));
      reopened.close();
    });

    test('5. Remote Sync Item Application (PULL & CAS)', () async {
      final initRes = await E2EELocalVaultService.initializeNewVault(
        dbPath: dbPath,
        usuarioId: usuarioId,
        masterPassword: masterPassword,
        deviceId: deviceId,
      );
      final vault = initRes.vault;

      // Aplicar mutación remota desde el servidor
      const remoteItemId = 'remote-item-uuid-999';
      final applied = vault.applyRemoteItem(
        itemId: remoteItemId,
        version: 1,
        nonce: '00112233445566778899aabb',
        ciphertext: 'deadbeefcafebabe',
        serverSeq: 55,
      );
      expect(applied, isTrue);

      final rawDb = sqlite3.open(dbPath);
      final rows = rawDb.select('SELECT * FROM local_vault_items WHERE id = ?', [remoteItemId]);
      expect(rows.length, equals(1));
      expect(rows.first['server_seq'], equals(55));
      expect(rows.first['sync_status'], equals('SYNCED'));
      rawDb.close();

      vault.close();
    });
  });
}
