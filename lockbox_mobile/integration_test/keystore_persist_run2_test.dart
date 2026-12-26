import 'dart:convert';
import 'dart:io';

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

/// EJECUCIÓN 2 (PROCESO INDEPENDIENTE 2 TRAS REINICIO COMPLETO):
/// Recarga la identidad desde Android Keystore real en `lockbox_phase272_persist_test`,
/// verifica igualdad bit a bit con Run 1, firma un nuevo challenge y limpia el namespace temporal.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const expectedDeviceId = String.fromEnvironment('EXPECTED_DEVICE_ID');
  const expectedPubHex = String.fromEnvironment('EXPECTED_PUB_HEX');

  const persistStorage = FlutterSecureStorage(
    aOptions: AndroidOptions(
      sharedPreferencesName: 'lockbox_phase272_persist_test',
      resetOnError: false,
    ),
  );

  testWidgets('Keystore Persistence Run 2: Reload & Verify Bit-for-Bit After Process Restart',
      (tester) async {
    expect(expectedDeviceId.isNotEmpty, isTrue, reason: 'Falta EXPECTED_DEVICE_ID');
    expect(expectedPubHex.isNotEmpty, isTrue, reason: 'Falta EXPECTED_PUB_HEX');

    try {
      final service = AndroidDeviceIdentityService(storage: persistStorage);
      await service.ensureInitialized();

      final loadedDeviceId = await service.getDeviceId();
      final loadedPubHex = await service.getDevicePublicKeyHex();

      expect(loadedDeviceId, equals(expectedDeviceId));
      expect(loadedPubHex, equals(expectedPubHex));

      // Firmar un nuevo challenge tras reinicio de proceso y validar con la clave pública de Run 1
      const newMsg = 'phase272-persist-run2-fresh-challenge';
      final sigHex = await service.signUtf8(newMsg);
      final ok = await verifyEd25519(
        _hexToBytes(expectedPubHex),
        utf8.encode(newMsg),
        _hexToBytes(sigHex),
      );
      expect(ok, isTrue);

      // Inspección forense directa del XML físico en shared_prefs/ desde el propio UID de la app
      final prefsDir = Directory('/data/data/com.example.lockbox_mobile/shared_prefs');
      final xmlFile = File('${prefsDir.path}/lockbox_phase272_persist_test.xml');
      final xmlExists = xmlFile.existsSync();
      expect(xmlExists, isTrue, reason: 'El archivo XML de FlutterSecureStorage debe existir en disco');
      final xmlContent = xmlFile.readAsStringSync();
      expect(xmlContent.isNotEmpty, isTrue);
      expect(xmlContent.contains(expectedDeviceId), isFalse,
          reason: 'device_id NO debe aparecer en claro en el XML de disco');
      expect(xmlContent.contains(expectedPubHex), isFalse,
          reason: 'pubKeyHex NO debe aparecer en claro en el XML de disco');
      final entryMatches = RegExp(r'<string name="([^"]+)">([^<]+)</string>').allMatches(xmlContent).toList();
      expect(entryMatches.length, greaterThanOrEqualTo(3));

      // ignore: avoid_print
      print('FORENSIC_XML_EXISTS=$xmlExists XML_BYTES=${xmlContent.length} ENTRIES=${entryMatches.length} PLAIN_ID=false PLAIN_PUB=false');
      for (final m in entryMatches) {
        final keyName = m.group(1)!;
        final valLen = m.group(2)!.length;
        // ignore: avoid_print
        print('FORENSIC_XML_ENTRY key=$keyName encrypted_b64_len=$valLen');
      }

      // ignore: avoid_print
      print('PERSIST_RUN2_DEVICE_ID=$loadedDeviceId');
      // ignore: avoid_print
      print('PERSIST_RUN2_PUB_HEX=$loadedPubHex');
      // ignore: avoid_print
      print('PERSIST_RUN2_MATCH=TRUE');
    } finally {
      // Limpiar ÚNICAMENTE el namespace temporal de prueba
      await persistStorage.deleteAll();
    }
  });
}
