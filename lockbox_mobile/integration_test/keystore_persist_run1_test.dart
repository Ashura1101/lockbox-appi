import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:lockbox_mobile/core/crypto/crypto_e2ee.dart';
import 'package:lockbox_mobile/services/android_device_identity_service.dart';

List<int> _hexToBytes(String hex) {
  final clean = hex.replaceAll(' ', '').trim();
  final out = <int>[];
  for (int i = 0; i < clean.length; i += 2) {
    out.add(int.parse(clean.substring(i, i + 2), radix: 16));
  }
  return out;
}

/// EJECUCIÓN 1 (PROCESO INDEPENDIENTE 1):
/// Crea y persiste una identidad Ed25519 en Android Keystore real dentro del
/// namespace aislado `lockbox_phase272_persist_test` (NO borra el namespace al terminar
/// para que la Ejecución 2 verifique la persistencia tras reinicio completo de proceso).
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const persistStorage = FlutterSecureStorage(
    aOptions: AndroidOptions(
      sharedPreferencesName: 'lockbox_phase272_persist_test',
      resetOnError: false,
    ),
  );

  testWidgets('Keystore Persistence Run 1: Create Ed25519 Identity in Real Android Keystore',
      (tester) async {
    // Limpiar solo el namespace aislado de prueba antes de crear la identidad de la Corrida 1
    await persistStorage.deleteAll();

    final service = AndroidDeviceIdentityService(storage: persistStorage);
    await service.ensureInitialized(defaultDeviceName: 'Phase272 Persist Phone');

    final deviceId = await service.getDeviceId();
    final pubHex = await service.getDevicePublicKeyHex();

    expect(deviceId.startsWith('dev_'), isTrue);
    expect(pubHex.length, equals(64));

    // Verificar firma real en Run 1
    const msg = 'phase272-persist-run1-challenge';
    final sigHex = await service.signUtf8(msg);
    expect(
      await verifyEd25519(_hexToBytes(pubHex), utf8.encode(msg), _hexToBytes(sigHex)),
      isTrue,
    );

    // Imprimir ÚNICAMENTE metadatos públicos (NUNCA la semilla privada)
    // ignore: avoid_print
    print('PERSIST_RUN1_DEVICE_ID=$deviceId');
    // ignore: avoid_print
    print('PERSIST_RUN1_PUB_HEX=$pubHex');
  });
}
