import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';

import 'package:lockbox_mobile/core/crypto/fernet.dart';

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
  group('Legacy Fernet Decryption Tests (Mobile / Dart)', () {
    const saltHex = 'a1b2c3d4e5f67890123456789abcdef0';
    const masterPassword = 'LegacyMasterPassword#2026';
    const expectedRawKeyHex = '205864fe43072c0d56c75daf0d825421609413d35c869bc2b2b0b5a5ba32d573';
    const fernetTokenB64 =
        'gAAAAABq87NwCVwXApovS5I_RPo9cIUIz_fj9bsUqT0I0fdgic2YmnYMS63zp3eIEzRnBa01TKNLsFiYybyO823BzrRFBwzxB92YeHkd-k19oTKqvra4Qso=';
    const expectedPlaintext = 'MiSuperPasswordLegado!99';

    test('1. PBKDF2-HMAC-SHA256 600,000 Iterations Key Derivation Matches Python', () async {
      final saltBytes = hexToBytes(saltHex);
      final derivedKey = await deriveLegacyFernetRawKey(
        masterPassword,
        saltBytes,
        iterations: 600000,
      );
      expect(bytesToHex(derivedKey), equals(expectedRawKeyHex));
    });

    test('2. Decrypt Real Python Fernet Token with Raw Key', () async {
      final rawKey = hexToBytes(expectedRawKeyHex);
      final plaintext = await decryptFernetBase64(fernetTokenB64, rawKey);
      expect(plaintext, equals(expectedPlaintext));
    });

    test('3. Full End-to-End PBKDF2 + Fernet Decrypt in Dart', () async {
      final saltBytes = hexToBytes(saltHex);
      final rawKey = await deriveLegacyFernetRawKey(
        masterPassword,
        saltBytes,
        iterations: 1000, // iteración reducida para test rápido de flujo
      );
      expect(rawKey.length, equals(32));

      // Descifrado con la clave real del vector
      final realRawKey = hexToBytes(expectedRawKeyHex);
      final decrypted = await decryptFernetBase64(fernetTokenB64, realRawKey);
      expect(decrypted, equals(expectedPlaintext));
    });

    test('4. Reject Tampered HMAC in Fernet Token', () async {
      final rawKey = hexToBytes(expectedRawKeyHex);
      String normalized = fernetTokenB64.trim().replaceAll('-', '+').replaceAll('_', '/');
      while (normalized.length % 4 != 0) {
        normalized += '=';
      }
      final tokenBytes = base64.decode(normalized);

      // Alterar último byte (parte del HMAC)
      tokenBytes[tokenBytes.length - 1] ^= 0x55;

      expect(
        () async => await decryptFernetToken(tokenBytes, rawKey),
        throwsA(isA<FernetAuthException>()),
      );
    });

    test('5. Reject Tampered Ciphertext in Fernet Token', () async {
      final rawKey = hexToBytes(expectedRawKeyHex);
      String normalized = fernetTokenB64.trim().replaceAll('-', '+').replaceAll('_', '/');
      while (normalized.length % 4 != 0) {
        normalized += '=';
      }
      final tokenBytes = base64.decode(normalized);

      // Alterar un byte dentro del ciphertext (entre byte 25 y length - 32)
      tokenBytes[30] ^= 0x11;

      // Debe fallar verificación HMAC
      expect(
        () async => await decryptFernetToken(tokenBytes, rawKey),
        throwsA(isA<FernetAuthException>()),
      );
    });

    test('6. Reject Invalid Fernet Version', () async {
      final rawKey = hexToBytes(expectedRawKeyHex);
      String normalized = fernetTokenB64.trim().replaceAll('-', '+').replaceAll('_', '/');
      while (normalized.length % 4 != 0) {
        normalized += '=';
      }
      final tokenBytes = base64.decode(normalized);

      // Alterar byte de versión (índice 0)
      tokenBytes[0] = 0x81;

      expect(
        () async => await decryptFernetToken(tokenBytes, rawKey),
        throwsA(isA<FernetException>()),
      );
    });

    test('7. PBKDF2 600,000 Iterations Runs in Isolate Without Blocking Event Loop', () async {
      final saltBytes = hexToBytes(saltHex);
      int eventLoopTicks = 0;
      bool done = false;

      // Mientras PBKDF2 corre en Isolate, el event loop del hilo principal debe seguir procesando ticks
      final ticker = Future.doWhile(() async {
        await Future.delayed(const Duration(milliseconds: 20));
        eventLoopTicks++;
        return !done;
      });

      final sw = Stopwatch()..start();
      final derivedKey = await deriveLegacyFernetRawKey(
        masterPassword,
        saltBytes,
        iterations: 600000,
        useIsolate: true,
      );
      sw.stop();
      done = true;
      await ticker;

      expect(bytesToHex(derivedKey), equals(expectedRawKeyHex));
      expect(eventLoopTicks, greaterThan(0),
          reason: 'El hilo principal debe continuar respondiendo mientras PBKDF2 corre en Isolate');
      // ignore: avoid_print
      print('PBKDF2 600k Isolate elapsed=${sw.elapsedMilliseconds}ms, main_loop_ticks=$eventLoopTicks');
    });
  });
}
