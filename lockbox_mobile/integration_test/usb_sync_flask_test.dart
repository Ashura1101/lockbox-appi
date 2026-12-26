import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

import 'package:lockbox_mobile/services/android_device_identity_service.dart';
import 'package:lockbox_mobile/services/e2ee_api_service.dart';
import 'package:lockbox_mobile/services/e2ee_client_service.dart';
import 'package:lockbox_mobile/services/token_storage_service.dart';

/// PRUEBA DE SINCRONIZACIÓN FÍSICA (TELÉFONO <-> FLASK LOCAL + PG18 POR USB `adb reverse tcp:5000 tcp:5000`)
/// Ejecuta registro E2EE, login challenge-response Ed25519 con Keystore real del teléfono,
/// creación local de credencial sintética, PUSH, borrado local, PULL y verificación de descifrado.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const apiUrl = String.fromEnvironment(
    'LOCKBOX_API_URL',
    defaultValue: 'http://127.0.0.1:5000',
  );

  const usbSyncStorage = FlutterSecureStorage(
    aOptions: AndroidOptions(
      sharedPreferencesName: 'lockbox_phase272_usb_sync',
      resetOnError: false,
    ),
  );

  testWidgets('Physical Phone <-> Local Flask USB Sync E2EE End-to-End', (tester) async {
    final supportDir = await getApplicationSupportDirectory();
    final testVaultDir = Directory(
      '${supportDir.path}/phase272_usb_sync_${DateTime.now().millisecondsSinceEpoch}',
    );
    testVaultDir.createSync(recursive: true);

    await usbSyncStorage.deleteAll();

    final api = E2EEApiService(baseUrl: apiUrl);
    final devIdentity = AndroidDeviceIdentityService(storage: usbSyncStorage);
    final tokenStorage = TokenStorageService(storage: usbSyncStorage);
    final client = E2EEClientService(
      api: api,
      deviceIdentity: devIdentity,
      tokenStorage: tokenStorage,
      customDbDirectory: testVaultDir.path,
    );

    final username = 'usb_phys_${DateTime.now().millisecondsSinceEpoch}';
    const masterPwd = 'UsbPhysicalMaster!#2026';
    const credSite = 'https://usb-physical-sync.lockbox.test';
    const credUser = 'usb_phone_user';
    const credPass = 'UsbPhysicalSecret!#2026';

    try {
      // 1. Registro E2EE real desde el teléfono físico
      final reg = await client.register(
        username: username,
        masterPassword: masterPwd,
        deviceName: 'Xiaomi POCO Physical USB',
      );
      expect(reg.usuarioId.isNotEmpty, isTrue);
      expect(reg.recoveryKeyHex.length, equals(64));

      // 2. Cerrar sesión local y ejecutar login Ed25519 challenge-response real con la misma identidad Keystore
      client.close();
      final loginRes = await client.login(
        username: username,
        masterPassword: masterPwd,
        allowLegacyDetection: false,
      );
      expect(loginRes.isE2EE, isTrue);
      expect(loginRes.usuarioId, equals(reg.usuarioId));

      // 3. Crear credencial sintética -> PUSH automático al Flask local
      final itemId = await client.addCredential(
        sitioWeb: credSite,
        loginUser: credUser,
        password: credPass,
        categoria: 'Trabajo',
        notas: 'Sincronizado por USB adb reverse',
      );
      expect(client.pendingMutationCount, equals(0));

      // 4. Eliminar archivo SQLite temporal local, re-autenticar y verificar PULL + descifrado
      final dbPath = await client.resolveDbPath(username);
      client.close();
      if (File(dbPath).existsSync()) File(dbPath).deleteSync();

      final relogin = await client.login(
        username: username,
        masterPassword: masterPwd,
        allowLegacyDetection: false,
      );
      expect(relogin.isE2EE, isTrue);

      final pulled = await client.vault!.getCredential(itemId);
      expect(pulled['sitio_web'], equals(credSite));
      expect(pulled['login_user'], equals(credUser));
      expect(pulled['password'], equals(credPass));
      expect(pulled['notas'], equals('Sincronizado por USB adb reverse'));

      // ignore: avoid_print
      print('[PHASE_272_USB_SYNC] PASS username=$username usuario_id=${reg.usuarioId} item_id=$itemId');
    } finally {
      client.close();
      api.dispose();
      await usbSyncStorage.deleteAll();
      if (testVaultDir.existsSync()) testVaultDir.deleteSync(recursive: true);
    }
  });
}
