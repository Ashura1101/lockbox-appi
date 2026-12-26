import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

import 'package:lockbox_mobile/core/crypto/crypto_e2ee.dart';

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
  group('E2EE Crypto Core Tests (Mobile / Dart)', () {
    late Map<String, dynamic> vectors;

    setUpAll(() {
      final possiblePaths = [
        '../lockbox_desktop/tests/vectors/crypto_vectors.json',
        'lockbox_desktop/tests/vectors/crypto_vectors.json',
        '../../lockbox_desktop/tests/vectors/crypto_vectors.json',
      ];
      String? jsonStr;
      for (final p in possiblePaths) {
        final f = File(p);
        if (f.existsSync()) {
          jsonStr = f.readAsStringSync();
          break;
        }
      }
      expect(jsonStr, isNotNull, reason: 'No se encontró crypto_vectors.json');
      vectors = json.decode(jsonStr!) as Map<String, dynamic>;
    });

    test('1. Argon2id Determinism & Profile A / B Vectors', () async {
      final aData = vectors['argon2id'] as Map<String, dynamic>;
      final pwd = aData['password'] as String;
      final salt = hexToBytes(aData['salt_hex'] as String);

      final profA = aData['profile_a'] as Map<String, dynamic>;
      final derivedA = await deriveMasterSecret(pwd, salt, profile: 'A');
      expect(bytesToHex(derivedA), equals(profA['output_hex']));

      final profB = aData['profile_b'] as Map<String, dynamic>;
      final derivedB = await deriveMasterSecret(pwd, salt, profile: 'B');
      expect(bytesToHex(derivedB), equals(profB['output_hex']));
    });

    test('2. HKDF-SHA256 Subkey Separation & Domain Separation', () async {
      final hData = vectors['hkdf'] as Map<String, dynamic>;
      final masterSecret = hexToBytes(hData['master_secret_hex'] as String);
      final expectedKek = hData['kek_hex'] as String;
      final expectedAuthSeed = hData['auth_seed_hex'] as String;

      final derived = await deriveKeysFromMasterSecret(masterSecret);
      expect(bytesToHex(derived.kek), equals(expectedKek));
      expect(bytesToHex(derived.authSeed), equals(expectedAuthSeed));

      final recKey = hexToBytes(hData['recovery_key_hex'] as String);
      final rkek = await deriveRkekFromRecoveryKey(recKey);
      expect(bytesToHex(rkek), equals(hData['rkek_hex']));

      // Recovery Auth Ed25519 domain separation
      final recKeyPair = await deriveRecoveryAuthKeyPair(recKey);
      final recPub = await getEd25519PublicKeyBytes(recKeyPair);
      expect(recPub.length, equals(32));
    });

    test('3. Ed25519 RFC 8032 Signature & Tamper Detection', () async {
      final edData = vectors['ed25519'] as Map<String, dynamic>;
      final authSeed = hexToBytes(edData['auth_seed_hex'] as String);
      final expectedPub = edData['public_key_hex'] as String;
      final message = utf8.encode(edData['message_utf8'] as String);
      final expectedSig = edData['signature_hex'] as String;

      final keyPair = await deriveEd25519KeyPair(authSeed);
      final pubBytes = await getEd25519PublicKeyBytes(keyPair);
      expect(bytesToHex(pubBytes), equals(expectedPub));

      final sig = await signEd25519(keyPair, message);
      expect(bytesToHex(sig), equals(expectedSig));

      final ok = await verifyEd25519(pubBytes, message, sig);
      expect(ok, isTrue);

      // Verificación falla con mensaje alterado
      final tampered = List<int>.from(message)..[0] ^= 0x01;
      expect(await verifyEd25519(pubBytes, tampered, sig), isFalse);

      // Verificación falla con firma alterada
      final tamperedSig = List<int>.from(sig)..[0] ^= 0x01;
      expect(await verifyEd25519(pubBytes, message, tamperedSig), isFalse);
    });

    test('4. Master & Recovery VEK Wrapping (AES-256-GCM)', () async {
      const usuarioId = 'android_test_user';
      final vek = generateVek();
      final masterSecret = await deriveMasterSecret('TestPass#123!', generateVek().sublist(0, 16));
      final derivedKeys = await deriveKeysFromMasterSecret(masterSecret);

      // Wrap Master
      final wrappedMaster = await wrapVekMaster(vek, derivedKeys.kek, usuarioId);
      final unwrappedMaster = await unwrapVekMaster(
        wrappedMaster.ciphertext,
        wrappedMaster.nonce,
        derivedKeys.kek,
        usuarioId,
      );
      expect(unwrappedMaster, equals(vek));

      // Wrap Recovery
      final recoveryKey = generateRecoveryKey();
      final rkek = await deriveRkekFromRecoveryKey(recoveryKey);
      final wrappedRec = await wrapVekRecovery(vek, rkek, usuarioId);
      final unwrappedRec = await unwrapVekRecovery(
        wrappedRec.ciphertext,
        wrappedRec.nonce,
        rkek,
        usuarioId,
      );
      expect(unwrappedRec, equals(vek));

      // Rechazo con usuario incorrecto (AAD mismatch)
      expect(
        () async => await unwrapVekMaster(
          wrappedMaster.ciphertext,
          wrappedMaster.nonce,
          derivedKeys.kek,
          'wrong_user',
        ),
        throwsA(isA<AuthenticationException>()),
      );

      // Rechazo con KEK incorrecta
      final wrongKek = generateVek();
      expect(
        () async => await unwrapVekMaster(
          wrappedMaster.ciphertext,
          wrappedMaster.nonce,
          wrongKek,
          usuarioId,
        ),
        throwsA(isA<AuthenticationException>()),
      );
    });

    test('5. Vault Record Encryption, Padding & Tamper Rejection', () async {
      const usuarioId = 'alice_android';
      const itemId = 'item_secret_001';
      const version = 1;
      final vek = generateVek();

      final record = {
        'sitio_web': 'https://banking.example.com',
        'login_user': 'alice_bank',
        'password': 'SuperSecretPassword#2026',
        'categoria': 'Bancos',
        'notas': 'Cuenta principal de ahorros',
      };

      final enc = await encryptVaultRecord(record, vek, usuarioId, itemId, version);
      expect(enc.nonce.length, equals(12));
      // Ciphertext debe ser múltiplo de 256 bytes + 16 bytes tag
      expect((enc.ciphertext.length - 16) % 256, equals(0));

      final decrypted = await decryptVaultRecord(
        enc.ciphertext,
        enc.nonce,
        vek,
        usuarioId,
        itemId,
        version,
      );
      expect(decrypted['sitio_web'], equals(record['sitio_web']));
      expect(decrypted['login_user'], equals(record['login_user']));
      expect(decrypted['password'], equals(record['password']));
      expect(decrypted['categoria'], equals(record['categoria']));
      expect(decrypted['notas'], equals(record['notas']));

      // Rechazo ante manipulación de AAD (versión diferente)
      expect(
        () async => await decryptVaultRecord(
          enc.ciphertext,
          enc.nonce,
          vek,
          usuarioId,
          itemId,
          version + 1,
        ),
        throwsA(isA<AuthenticationException>()),
      );

      // Rechazo ante manipulación de AAD (usuario diferente)
      expect(
        () async => await decryptVaultRecord(
          enc.ciphertext,
          enc.nonce,
          vek,
          'attacker_user',
          itemId,
          version,
        ),
        throwsA(isA<AuthenticationException>()),
      );

      // Rechazo ante manipulación de ciphertext
      final tamperedCt = List<int>.from(enc.ciphertext)..[10] ^= 0x42;
      expect(
        () async => await decryptVaultRecord(
          tamperedCt,
          enc.nonce,
          vek,
          usuarioId,
          itemId,
          version,
        ),
        throwsA(isA<AuthenticationException>()),
      );
    });
  });
}
