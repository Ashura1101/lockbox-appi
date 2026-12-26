import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lockbox_mobile/core/crypto/crypto_e2ee.dart';
import 'package:lockbox_mobile/services/android_device_identity_service.dart';

List<int> hexToBytes(String hex) {
  final clean = hex.replaceAll(' ', '').trim();
  final bytes = <int>[];
  for (int i = 0; i < clean.length; i += 2) {
    bytes.add(int.parse(clean.substring(i, i + 2), radix: 16));
  }
  return bytes;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Android Device Identity Tests (Mobile / Dart)', () {
    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
    });

    test('1. Generate & Persist Ed25519 Android Device Identity', () async {
      final service = AndroidDeviceIdentityService();
      await service.ensureInitialized(defaultDeviceName: 'Pixel 6 Android');

      final deviceId = await service.getDeviceId();
      final pubHex = await service.getDevicePublicKeyHex();
      final name = await service.getDeviceName();

      expect(deviceId.startsWith('dev_'), isTrue);
      expect(pubHex.length, equals(64)); // 32 bytes hex
      expect(name, equals('Pixel 6 Android'));
    });

    test('2. Deterministic Persistence: Reloading Identity Preserves Key and ID', () async {
      final service1 = AndroidDeviceIdentityService();
      await service1.ensureInitialized(defaultDeviceName: 'Samsung S24');

      final deviceId1 = await service1.getDeviceId();
      final pubHex1 = await service1.getDevicePublicKeyHex();

      // Nueva instancia de servicio apuntando al mismo almacenamiento
      final service2 = AndroidDeviceIdentityService();
      await service2.ensureInitialized();

      final deviceId2 = await service2.getDeviceId();
      final pubHex2 = await service2.getDevicePublicKeyHex();

      expect(deviceId2, equals(deviceId1));
      expect(pubHex2, equals(pubHex1));
    });

    test('3. Challenge Signing & RFC 8032 Verification', () async {
      final service = AndroidDeviceIdentityService();
      await service.ensureInitialized();

      final pubHex = await service.getDevicePublicKeyHex();
      const challengeHex = '00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff';

      final sigHex = await service.signChallengeHex(challengeHex);
      expect(sigHex.length, equals(128)); // 64 bytes hex

      final pubBytes = hexToBytes(pubHex);
      final challengeBytes = hexToBytes(challengeHex);
      final sigBytes = hexToBytes(sigHex);

      // Verificación exitosa
      final verified = await verifyEd25519(pubBytes, challengeBytes, sigBytes);
      expect(verified, isTrue);

      // Verificación falla con challenge alterado
      final tamperedChallenge = List<int>.from(challengeBytes)..[0] ^= 0x01;
      final failChal = await verifyEd25519(pubBytes, tamperedChallenge, sigBytes);
      expect(failChal, isFalse);

      // Verificación falla con firma alterada
      final tamperedSig = List<int>.from(sigBytes)..[0] ^= 0x01;
      final failSig = await verifyEd25519(pubBytes, challengeBytes, tamperedSig);
      expect(failSig, isFalse);
    });

    test('4. Safety: Inconsistent Storage Throws Exception Without Silent Wipe', () async {
      // Simular almacenamiento alterado o inconsistente
      FlutterSecureStorage.setMockInitialValues({
        'lockbox_device_id': 'dev_corrupted_id',
        'lockbox_device_pub_hex': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        'lockbox_device_priv_seed_hex': 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
      });

      final service = AndroidDeviceIdentityService();
      expect(
        () async => await service.ensureInitialized(),
        throwsA(isA<DeviceIdentityException>()),
      );
    });
  });
}
