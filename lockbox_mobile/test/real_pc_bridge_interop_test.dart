// PRUEBA DE INTEROPERABILIDAD REAL DART <-> PYTHON (`lockbox_desktop`)
// Verifica por HTTP real contra `LocalSyncBridgeServer` y archivos `.lockbox` reales en disco:
// 1. Bóveda creada 100% local en Android -> bootstrap `pairWithPcAndSync` hacia `DesktopService`.
// 2. Credenciales + categorías personalizadas cifradas enviadas y recibidas en ambos sentidos.
// 3. Archivo `.lockbox` exportado por Python descifrado por Dart, y viceversa.
//
// Ejecutar mediante:
//   `.\venv\Scripts\python.exe lockbox_desktop/tests/run_real_dart_py_interop.py`
import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lockbox_mobile/services/android_device_identity_service.dart';
import 'package:lockbox_mobile/services/e2ee_api_service.dart';
import 'package:lockbox_mobile/services/e2ee_client_service.dart';
import 'package:lockbox_mobile/services/encrypted_backup_service.dart';
import 'package:lockbox_mobile/services/token_storage_service.dart';

void main() {
  final bridgeUrl = Platform.environment['LOCKBOX_PC_BRIDGE_URL'];
  final sharedDir = Platform.environment['LOCKBOX_INTEROP_DIR'];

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

  test(
    'Real Dart <-> Python DesktopService bootstrap sync y respaldo .lockbox cruzado',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final tmpDir = Directory('$sharedDir/dart_vault')..createSync(recursive: true);

      final api = E2EEApiService(baseUrl: bridgeUrl!);
      final tokenStorage = TokenStorageService();
      final client = E2EEClientService(
        api: api,
        deviceIdentity: AndroidDeviceIdentityService(),
        tokenStorage: tokenStorage,
        customDbDirectory: tmpDir.path,
      );

      const username = 'interop_owner';
      const masterPwd = 'InteropMaster#2026!';
      const backupPwd = 'InteropUsbBackup#2026!';

      // 1. Registrar 100% local en Android (preferLocalOnly: true)
      final reg = await client.register(
        username: username,
        masterPassword: masterPwd,
        preferLocalOnly: true,
      );
      expect(reg.isLocalOnly, isTrue);

      await client.saveCustomCategories(['ViajesTel']);
      await client.addCredential(
        sitioWeb: 'aerolinea.test',
        loginUser: 'pasajero@tel.test',
        password: 'TicketSecret!77',
        categoria: 'ViajesTel',
        notas: 'reserva local',
        syncAfter: false,
      );

      // 2. Detectar que el puente local responde y exige contraseña para vinculación inicial
      final preSync = await client.sync();
      expect(preSync.synced, isFalse);
      expect(preSync.requiresMasterPasswordForPairing, isTrue);

      // 3. Ejecutar pairWithPcAndSync (conserva usuario_id exacto de Android)
      final pairedSync = await client.pairWithPcAndSync(masterPassword: masterPwd);
      expect(pairedSync.synced, isTrue);
      expect(pairedSync.pushedCount, 1);

      // 4. Siguiente sync funciona sin volver a pedir contraseña maestra
      final followSync = await client.sync();
      expect(followSync.synced, isTrue);
      expect(followSync.requiresMasterPasswordForPairing, isFalse);

      // Guardar usuario_id y exportar .lockbox desde Dart para Python
      File('$sharedDir/dart_uid.txt').writeAsStringSync(reg.usuarioId);
      final dartCreds = await client.getCredentials();
      final dartCats = await client.getCustomCategories();
      final dartBackup = await EncryptedBackupService.exportEncryptedBackup(
        credentials: dartCreds,
        customCategories: dartCats,
        backupPassword: backupPwd,
        useIsolate: false,
      );
      File('$sharedDir/from_dart.lockbox').writeAsStringSync(dartBackup);

      // Descifrar respaldo .lockbox generado por Python si ya existe
      final pyBackupFile = File('$sharedDir/from_python.lockbox');
      if (pyBackupFile.existsSync()) {
        final decoded = await EncryptedBackupService.importEncryptedBackup(
          rawContent: pyBackupFile.readAsStringSync(),
          backupPassword: backupPwd,
          useIsolate: false,
        );
        expect(decoded.credentials.length, 1);
        expect(decoded.credentials.first.sitioWeb, 'banco-pc.test');
        expect(decoded.credentials.first.password, 'PcBancoSecret!88');
        expect(decoded.customCategories, contains('FinanzasPC'));
      }

      client.close();
      api.dispose();
    },
    skip: (bridgeUrl == null || sharedDir == null)
        ? 'Requiere LOCKBOX_PC_BRIDGE_URL y LOCKBOX_INTEROP_DIR'
        : false,
  );
}
