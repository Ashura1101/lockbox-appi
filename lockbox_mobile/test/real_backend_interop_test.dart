/// PRUEBA DE INTEGRACIÓN REAL CONTRA FLASK LOCAL + POSTGRESQL 18 + INTEROPERABILIDAD WINDOWS <-> ANDROID
///
/// Se ejecuta mediante el orquestador aislado:
///   `.\venv\Scripts\python.exe e2ee_lab/backend/run_android_windows_interop_isolated.py`
///
/// Cuando `LOCKBOX_REAL_TEST_URL` no está definida (ejecución estándar de `flutter test`),
/// la suite se omite de forma limpia para no requerir servidor externo.
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'package:lockbox_mobile/services/android_device_identity_service.dart';
import 'package:lockbox_mobile/services/e2ee_api_service.dart';
import 'package:lockbox_mobile/services/e2ee_client_service.dart';
import 'package:lockbox_mobile/services/token_storage_service.dart';

String _bytesToHex(List<int> bytes) {
  final sb = StringBuffer();
  for (final b in bytes) {
    sb.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return sb.toString();
}

void main() {
  final realUrl = Platform.environment['LOCKBOX_REAL_TEST_URL'];
  final contextPath = Platform.environment['LOCKBOX_INTEROP_CONTEXT'];
  final resultOutPath = Platform.environment['LOCKBOX_INTEROP_RESULT'];

  if (realUrl == null || realUrl.isEmpty) {
    test('Real Backend & Windows-Android Interop (requiere LOCKBOX_REAL_TEST_URL)', () {
      // Omitida en ejecución unitaria standalone; se ejecuta vía run_android_windows_interop_isolated.py
    }, skip: 'Requiere servidor local Flask + PostgreSQL 18 (run_android_windows_interop_isolated.py)');
    return;
  }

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

  TestWidgetsFlutterBinding.ensureInitialized();
  // Restaurar sockets HTTP reales de dart:io para conectar con Flask local (127.0.0.1)
  HttpOverrides.global = null;

  group('REAL Flask + PostgreSQL 18 Backend & Windows<->Android Interop', () {
    late Map<String, dynamic> ctx;
    late Directory tempDir;

    setUpAll(() {
      expect(contextPath, isNotNull, reason: 'Falta LOCKBOX_INTEROP_CONTEXT');
      ctx = json.decode(File(contextPath!).readAsStringSync()) as Map<String, dynamic>;
      tempDir = Directory.systemTemp.createTempSync('lockbox_real_android_interop_');
    });

    tearDownAll(() {
      try {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    });

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
    });

    test('1. Real Backend: Registro E2EE, Metadata, CRUD, PUSH, PULL, Refresh PoP y Dispositivos', () async {
      final api = E2EEApiService(baseUrl: realUrl);
      final devIdentity = AndroidDeviceIdentityService();
      final tokenStorage = TokenStorageService();
      final client = E2EEClientService(
        api: api,
        deviceIdentity: devIdentity,
        tokenStorage: tokenStorage,
        customDbDirectory: tempDir.path,
      );

      final uname = 'android_real_${DateTime.now().millisecondsSinceEpoch}';
      const masterPwd = 'AndroidRealMaster#2026!';

      // Registro E2EE real
      final reg = await client.register(
        username: uname,
        masterPassword: masterPwd,
        deviceName: 'Android Real Integration Test',
      );
      expect(reg.usuarioId.isNotEmpty, isTrue);
      expect(reg.recoveryKeyHex.length, equals(64));
      expect(client.isVaultUnlocked, isTrue);

      // Consultar /api/v2/vault/metadata real
      final meta = await api.getVaultMetadata();
      expect(meta['usuario_id'], equals(reg.usuarioId));
      expect(meta['username'], equals(uname));
      expect(meta['wrapped_vek_master'], isNotNull);

      // Listar dispositivos real (GET /api/v2/devices)
      final devices = await client.listDevices();
      expect(devices.length, equals(1));
      expect(devices.first['device_id'], equals(reg.deviceId));
      expect(devices.first['platform'], equals('android'));

      // Probar rotación real de Refresh Token con firma Ed25519 PoP (POST /api/v2/auth/refresh)
      final oldAccess = api.accessToken;
      final refreshed = await api.tryRefreshSession();
      expect(refreshed, isTrue);
      expect(api.accessToken, isNot(equals(oldAccess)));

      // CRUD real + PUSH
      final itemId = await client.addCredential(
        sitioWeb: 'https://real-android.example.com',
        loginUser: 'real_android_user',
        password: 'RealAndroidSecret#777',
        categoria: 'Trabajo',
        notas: 'Sincronizado con PostgreSQL 18 real',
      );
      expect(client.pendingMutationCount, equals(0));

      // Editar + PUSH
      await client.updateCredential(
        id: itemId,
        password: 'RealAndroidSecretUpdated#888',
      );
      expect(client.pendingMutationCount, equals(0));

      final creds = await client.getCredentials();
      expect(creds.length, equals(1));
      expect(creds.first.password, equals('RealAndroidSecretUpdated#888'));

      // Seguridad en disco SQLite: 0 secretos en plano, 0 VEK en plano
      final dbPath = await client.resolveDbPath(uname);
      final rawBytes = File(dbPath).readAsBytesSync();
      final rawAscii = String.fromCharCodes(rawBytes.where((b) => b >= 32 && b <= 126));
      expect(rawAscii.contains('RealAndroidSecretUpdated#888'), isFalse);
      expect(rawAscii.contains('https://real-android.example.com'), isFalse);
      expect(rawAscii.contains(masterPwd), isFalse);
      final vekHex = _bytesToHex(client.vault!.vek!);
      expect(rawAscii.contains(vekHex), isFalse);

      // Bloqueo y reinicio simulado
      client.lock();
      expect(client.isVaultUnlocked, isFalse);
      expect(client.vault!.vek, isNull);
      final unlocked = await client.unlockLocalVault(username: uname, masterPassword: masterPwd);
      expect(unlocked, isTrue);
      final credsAfterRestart = await client.getCredentials();
      expect(credsAfterRestart.first.password, equals('RealAndroidSecretUpdated#888'));

      // Eliminar (tombstone) + PUSH
      await client.deleteCredential(itemId);
      expect((await client.getCredentials()).isEmpty, isTrue);

      client.close();
      api.dispose();
    });

    test('2. Interoperabilidad Prueba A (Windows -> Android) y Prueba B (Android -> Windows)', () async {
      final winUser = ctx['win_username'] as String;
      final winPassword = ctx['win_password'] as String;
      final expectedUid = ctx['win_usuario_id'] as String;
      final expectedVekHex = ctx['win_vek_hex'] as String;
      final expectedWinItem = ctx['win_credential'] as Map<String, dynamic>;

      final api = E2EEApiService(baseUrl: realUrl);
      final devIdentity = AndroidDeviceIdentityService();
      final tokenStorage = TokenStorageService();
      final androidClient = E2EEClientService(
        api: api,
        deviceIdentity: devIdentity,
        tokenStorage: tokenStorage,
        customDbDirectory: tempDir.path,
      );

      // Enrolar dispositivo Android en la cuenta creada por Windows (POST /api/v2/devices/enroll)
      final enrollRes = await androidClient.enrollDevice(
        username: winUser,
        masterPassword: winPassword,
        deviceName: 'Pixel 6 Interop Test',
      );
      expect(enrollRes.isE2EE, isTrue);
      expect(enrollRes.usuarioId, equals(expectedUid));
      expect(androidClient.isVaultUnlocked, isTrue);

      // Verificar que Android derivó/desenvolvió EXACTAMENTE la misma VEK de 32 bytes que Windows
      final androidVekHex = _bytesToHex(androidClient.vault!.vek!);
      expect(androidVekHex, equals(expectedVekHex),
          reason: 'La VEK desenvuelta en Android debe ser idéntica byte-a-byte a la de Windows');

      // --- PRUEBA A: Verificar credencial creada en Windows y descargada/descifrada en Android ---
      final pulledFromWindows = await androidClient.vault!.getCredential(expectedWinItem['id'] as String);
      expect(pulledFromWindows['id'], equals(expectedWinItem['id']));
      expect(pulledFromWindows['usuario_id'], equals(expectedUid));
      expect(pulledFromWindows['version'], equals(expectedWinItem['version']));
      expect(pulledFromWindows['sitio_web'], equals(expectedWinItem['sitio_web']));
      expect(pulledFromWindows['login_user'], equals(expectedWinItem['login_user']));
      expect(pulledFromWindows['password'], equals(expectedWinItem['password']));
      expect(pulledFromWindows['categoria'], equals(expectedWinItem['categoria']));
      expect(pulledFromWindows['notas'], equals(expectedWinItem['notas']));

      // --- PRUEBA B (Parte Android): Crear credencial en Android, cifrar con Dart y subir al backend ---
      const androidSite = 'https://android-origin.lockbox.test';
      const androidLoginUser = 'android_bob@test.local';
      const androidPass = 'AndroidSecret!#2026_GCM_Interop';
      const androidCat = 'Trabajo';
      const androidNotes = 'Cifrado en Android Dart para descifrado en Windows Python';

      final androidItemId = await androidClient.addCredential(
        sitioWeb: androidSite,
        loginUser: androidLoginUser,
        password: androidPass,
        categoria: androidCat,
        notas: androidNotes,
      );
      expect(androidClient.pendingMutationCount, equals(0));

      // Guardar metadatos para que el orquestador Windows descargue y descifre esta credencial
      if (resultOutPath != null && resultOutPath.isNotEmpty) {
        final rawDb = sqlite3.open(await androidClient.resolveDbPath(winUser));
        final row = rawDb.select('SELECT * FROM local_vault_items WHERE id = ?', [androidItemId]).first;
        rawDb.close();

        File(resultOutPath).writeAsStringSync(json.encode({
          'android_device_id': await devIdentity.getDeviceId(),
          'android_vek_hex': androidVekHex,
          'android_item': {
            'id': androidItemId,
            'usuario_id': expectedUid,
            'version': row['version'],
            'nonce': row['nonce'],
            'ciphertext': row['ciphertext'],
            'sitio_web': androidSite,
            'login_user': androidLoginUser,
            'password': androidPass,
            'categoria': androidCat,
            'notas': androidNotes,
          },
        }));
      }

      androidClient.close();
      api.dispose();
    });

    test('3. Real Backend: Recuperación de Cuenta E2EE con Recovery Key y Conservación de VEK', () async {
      final api = E2EEApiService(baseUrl: realUrl);
      final devIdentity = AndroidDeviceIdentityService();
      final tokenStorage = TokenStorageService();
      final client = E2EEClientService(
        api: api,
        deviceIdentity: devIdentity,
        tokenStorage: tokenStorage,
        customDbDirectory: tempDir.path,
      );

      final uname = 'android_rec_${DateTime.now().millisecondsSinceEpoch}';
      const oldPwd = 'OldForgottenPwd#2026!';
      const newPwd = 'NewRecoveredPwd#2026!';

      final reg = await client.register(username: uname, masterPassword: oldPwd);
      final originalVekHex = _bytesToHex(client.vault!.vek!);

      final itemId = await client.addCredential(
        sitioWeb: 'https://preserved-after-recovery.test',
        loginUser: 'rec_user',
        password: 'PreservedSecret#999',
        categoria: 'Bancos',
      );
      expect(client.pendingMutationCount, equals(0));

      // Recuperar con Recovery Key real contra Flask + PostgreSQL 18
      final recRes = await client.recoverAccount(
        username: uname,
        recoveryKeyHex: reg.recoveryKeyHex,
        newMasterPassword: newPwd,
        autoLoginAfterRecovery: true,
      );
      expect(recRes.authVersion, greaterThanOrEqualTo(2));
      expect(client.isVaultUnlocked, isTrue);

      // Confirmar que la VEK permanece idéntica tras la recuperación
      final recoveredVekHex = _bytesToHex(client.vault!.vek!);
      expect(recoveredVekHex, equals(originalVekHex));

      // Confirmar que la credencial previa se descargó y descifró intacta
      final restored = await client.vault!.getCredential(itemId);
      expect(restored['password'], equals('PreservedSecret#999'));
      expect(restored['sitio_web'], equals('https://preserved-after-recovery.test'));

      // Confirmar que la contraseña anterior ya es rechazada
      client.close();
      await expectLater(
        () => client.login(username: uname, masterPassword: oldPwd, allowLegacyDetection: false),
        throwsA(isA<E2EEApiException>()),
      );

      api.dispose();
    });

    test('4. Real Backend: Migración Legada Fernet -> E2EE en Dart (Isolate PBKDF2 600k + UUID intacto)', () async {
      final legacyUser = ctx['legacy_username'] as String;
      final legacyPassword = ctx['legacy_password'] as String;
      final expectedLegacyUid = ctx['legacy_usuario_id'] as String;
      final expectedLegacyCreds = (ctx['legacy_credentials'] as List<dynamic>)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();

      final api = E2EEApiService(baseUrl: realUrl);
      final devIdentity = AndroidDeviceIdentityService();
      final tokenStorage = TokenStorageService();
      final client = E2EEClientService(
        api: api,
        deviceIdentity: devIdentity,
        tokenStorage: tokenStorage,
        customDbDirectory: tempDir.path,
      );

      // 1. Login detecta cuenta legada
      final detectRes = await client.login(username: legacyUser, masterPassword: legacyPassword);
      expect(detectRes.isLegacy, isTrue);
      expect(detectRes.isE2EE, isFalse);

      // 2. Ejecutar migración completa Fernet -> E2EE contra Flask + PostgreSQL 18 real
      final migRes = await client.migrateLegacyAccount(
        username: legacyUser,
        legacyPassword: legacyPassword,
      );
      expect(migRes.status, equals('E2EE_ACTIVE'));
      expect(migRes.usuarioId, equals(expectedLegacyUid));
      expect(migRes.migratedCount, equals(expectedLegacyCreds.length));
      expect(migRes.recoveryKeyHex.length, equals(64));

      // 3. Verificar que todas las credenciales migradas están descifradas en SQLite local
      final migratedItems = await client.getCredentials();
      expect(migratedItems.length, equals(expectedLegacyCreds.length));
      final byId = {for (final c in migratedItems) c.id: c};
      for (final expected in expectedLegacyCreds) {
        final actual = byId[expected['id']];
        expect(actual, isNotNull, reason: 'Falta credencial migrada ${expected['id']}');
        expect(actual!.sitioWeb, equals(expected['sitio_web']));
        expect(actual.loginUser, equals(expected['login_user']));
        expect(actual.password, equals(expected['password']));
      }

      // 4. Confirmar que el login legado /api/login ahora es rechazado (401/403 E2EE)
      await expectLater(
        () => api.loginLegacy(username: legacyUser, masterPassword: legacyPassword),
        throwsA(predicate((e) =>
            e is E2EEApiException &&
            (e.statusCode == 401 || e.statusCode == 403) &&
            e.message.toLowerCase().contains('e2ee'))),
      );

      client.close();
      api.dispose();
    });
  });
}
