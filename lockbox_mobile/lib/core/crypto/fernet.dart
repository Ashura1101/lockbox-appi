/// LOCKBOX FERNET DECRYPTION (DART / FLUTTER)
/// Módulo en Dart puro para descifrar blobs legados cifrados con Fernet (cryptography de Python).
///
/// Especificación Fernet:
/// - Clave cruda: 32 bytes (16 bytes signing_key + 16 bytes encryption_key).
/// - Estructura de token:
///     Version (1 byte: 0x80)
///     Timestamp (8 bytes big-endian)
///     IV (16 bytes)
///     Ciphertext (AES-128-CBC PKCS#7)
///     HMAC-SHA256 (32 bytes sobre Version + Timestamp + IV + Ciphertext)
///
/// Rendimiento:
/// - La derivación PBKDF2-HMAC-SHA256 (600.000 iteraciones) se ejecuta dentro de
///   `Isolate.run` para evitar bloquear el hilo principal de la interfaz Flutter.
library fernet;

import 'dart:convert';
import 'dart:isolate';

import 'package:cryptography/cryptography.dart';

class FernetException implements Exception {
  final String message;
  FernetException(this.message);
  @override
  String toString() => 'FernetException: $message';
}

class FernetAuthException extends FernetException {
  FernetAuthException(super.message);
}

/// Ejecución interna de PBKDF2-HMAC-SHA256 para invocación en Isolate.
Future<List<int>> _pbkdf2Worker(
  String masterPassword,
  List<int> salt,
  int iterations,
) async {
  final pbkdf2 = Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: iterations,
    bits: 256,
  );

  final secretKey = SecretKey(utf8.encode(masterPassword));
  final derived = await pbkdf2.deriveKey(
    secretKey: secretKey,
    nonce: salt,
  );

  return await derived.extractBytes();
}

/// Deriva la clave cruda Fernet de 32 bytes usando PBKDF2-HMAC-SHA256 con 600.000 iteraciones.
/// Se ejecuta en un Isolate separado por defecto (`useIsolate: true`) para no bloquear el UI thread.
Future<List<int>> deriveLegacyFernetRawKey(
  String masterPassword,
  List<int> salt, {
  int iterations = 600000,
  bool useIsolate = true,
}) async {
  final saltCopy = List<int>.from(salt);
  if (useIsolate) {
    return await Isolate.run(
      () => _pbkdf2Worker(masterPassword, saltCopy, iterations),
    );
  }
  return await _pbkdf2Worker(masterPassword, saltCopy, iterations);
}

/// Descifra un token Fernet crudo (bytes) utilizando la clave cruda de 32 bytes.
Future<String> decryptFernetToken(
  List<int> tokenBytes,
  List<int> rawKey32,
) async {
  if (rawKey32.length != 32) {
    throw FernetException('La clave Fernet debe tener exactamente 32 bytes');
  }

  // Mínimo tamaño: 1 (version) + 8 (timestamp) + 16 (iv) + 16 (min aes block) + 32 (hmac) = 73 bytes
  if (tokenBytes.length < 73) {
    throw FernetException('Token Fernet demasiado corto (${tokenBytes.length} bytes)');
  }

  // 1. Validar versión 0x80
  final version = tokenBytes[0];
  if (version != 0x80) {
    throw FernetException('Versión Fernet no soportada: 0x${version.toRadixString(16)}');
  }

  final signingKey = rawKey32.sublist(0, 16);
  final encryptionKey = rawKey32.sublist(16, 32);

  final payloadForHmac = tokenBytes.sublist(0, tokenBytes.length - 32);
  final expectedHmac = tokenBytes.sublist(tokenBytes.length - 32);

  // 2. Verificar HMAC-SHA256 en tiempo constante
  final hmacAlgorithm = Hmac.sha256();
  final computedMac = await hmacAlgorithm.calculateMac(
    payloadForHmac,
    secretKey: SecretKey(signingKey),
  );

  if (!_constantTimeEquals(computedMac.bytes, expectedHmac)) {
    throw FernetAuthException('Firma HMAC de token Fernet inválida o corrupta');
  }

  // 3. Extraer IV y Ciphertext
  final iv = tokenBytes.sublist(9, 25);
  final ciphertext = tokenBytes.sublist(25, tokenBytes.length - 32);

  if (ciphertext.length % 16 != 0) {
    throw FernetException('Longitud de ciphertext AES-128-CBC no es múltiplo de 16');
  }

  // 4. Descifrar con AES-128-CBC
  final aesCbc = AesCbc.with128bits(macAlgorithm: MacAlgorithm.empty);
  final decryptedBytes = await aesCbc.decrypt(
    SecretBox(
      ciphertext,
      nonce: iv,
      mac: Mac.empty,
    ),
    secretKey: SecretKey(encryptionKey),
  );

  return utf8.decode(decryptedBytes);
}

/// Descifra un token Fernet codificado en base64 o base64url.
/// Soporta tanto tokens Fernet directos (`gAAAA...`) como blobs exportados por
/// `/api/v2/migrate/export` donde `password_cifrada` (ya en base64url de Python Fernet)
/// se transporta codificado en base64 (`base64(ascii("gAAAA..."))`).
Future<String> decryptFernetBase64(
  String base64Token,
  List<int> rawKey32,
) async {
  List<int> decodeB64(String input) {
    String normalized = input.trim().replaceAll('-', '+').replaceAll('_', '/');
    while (normalized.length % 4 != 0) {
      normalized += '=';
    }
    return base64.decode(normalized);
  }

  var tokenBytes = decodeB64(base64Token);
  // Si el resultado es el token ASCII Fernet de Python (`gAAAA...`, byte 0 == 0x67 'g'),
  // decodificar la capa base64url propia de Fernet para obtener los bytes binarios (0x80...)
  if (tokenBytes.length >= 6 &&
      tokenBytes[0] == 0x67 &&
      tokenBytes[1] == 0x41 &&
      tokenBytes[2] == 0x41 &&
      tokenBytes[3] == 0x41) {
    final innerTokenStr = utf8.decode(tokenBytes);
    tokenBytes = decodeB64(innerTokenStr);
  }

  return await decryptFernetToken(tokenBytes, rawKey32);
}

/// Comparación en tiempo constante para evitar ataques de temporización
bool _constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  int diff = 0;
  for (int i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}
