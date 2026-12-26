/// LOCKBOX E2EE CRYPTOGRAPHIC CORE (DART / FLUTTER)
/// Módulo criptográfico para arquitectura Zero-Knowledge E2EE en Android/Flutter.
///
/// Implementa:
/// - KDF: Argon2id (RFC 9106)
/// - Subclave KDF: HKDF-SHA256 (RFC 5869)
/// - Firma asimétrica de autenticación: Ed25519 (RFC 8032)
/// - Cifrado autenticado: AES-256-GCM
/// - Serialización canónica JSON con prefijo de longitud y padding a múltiplos de 256 bytes
/// - Envoltura y desenvoltura de Vault Encryption Key (VEK)
/// - Derivación de clave Ed25519 de recuperación
library crypto_e2ee;

import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

class CryptoException implements Exception {
  final String message;
  CryptoException(this.message);
  @override
  String toString() => 'CryptoException: $message';
}

class AuthenticationException extends CryptoException {
  AuthenticationException(super.message);
}

class PaddingException extends CryptoException {
  PaddingException(super.message);
}

class InvalidParameterException extends CryptoException {
  InvalidParameterException(super.message);
}

/// Parámetros para perfil de KDF Argon2id
class Argon2Profile {
  final int memoryCost; // en KiB
  final int timeCost;   // iteraciones
  final int parallelism;
  final int hashLength;

  const Argon2Profile({
    required this.memoryCost,
    required this.timeCost,
    required this.parallelism,
    required this.hashLength,
  });
}

const argon2ProfileA = Argon2Profile(
  memoryCost: 19456, // 19 MiB
  timeCost: 2,
  parallelism: 1,
  hashLength: 32,
);

const argon2ProfileB = Argon2Profile(
  memoryCost: 32768, // 32 MiB
  timeCost: 3,
  parallelism: 1,
  hashLength: 32,
);

final List<int> hkdfInfoKek = utf8.encode('lockbox:v1:kek');
final List<int> hkdfInfoAuthEd25519 = utf8.encode('lockbox:v1:auth-ed25519');
final List<int> hkdfInfoRecoveryKek = utf8.encode('lockbox:v1:recovery-kek');
final List<int> hkdfInfoRecoveryAuth = utf8.encode('lockbox:v1:recovery-auth-ed25519');

class MasterSecretDerivedKeys {
  final List<int> kek;
  final List<int> authSeed;

  MasterSecretDerivedKeys({required this.kek, required this.authSeed});
}

class EncryptedResult {
  final List<int> ciphertext; // Incluye tag de 16 bytes al final (concatenado)
  final List<int> nonce;      // 12 bytes

  EncryptedResult({required this.ciphertext, required this.nonce});
}

final _secureRandom = Random.secure();

List<int> _generateRandomBytes(int length) {
  final bytes = Uint8List(length);
  for (int i = 0; i < length; i++) {
    bytes[i] = _secureRandom.nextInt(256);
  }
  return bytes;
}

// ============================================================================
// 1. DERIVACIÓN INICIAL (Argon2id RFC 9106)
// ============================================================================

Future<List<int>> _argon2Worker(
  List<int> passwordBytes,
  List<int> saltBytes,
  int memory,
  int iterations,
  int parallelism,
) async {
  final argon2id = Argon2id(
    parallelism: parallelism,
    memory: memory,
    iterations: iterations,
    hashLength: 32,
  );
  final derivedKey = await argon2id.deriveKey(
    secretKey: SecretKey(passwordBytes),
    nonce: saltBytes,
  );
  return await derivedKey.extractBytes();
}

Future<List<int>> deriveMasterSecret(
  String masterPassword,
  List<int> salt, {
  String profile = 'A',
  int? memoryCost,
  int? timeCost,
  int? parallelism,
  bool useIsolate = true,
}) async {
  if (salt.length != 16) {
    throw InvalidParameterException('salt debe tener exactamente 16 bytes');
  }

  int m;
  int t;
  int p;

  if (memoryCost != null && timeCost != null && parallelism != null) {
    m = memoryCost;
    t = timeCost;
    p = parallelism;
  } else if (profile == 'A') {
    m = argon2ProfileA.memoryCost;
    t = argon2ProfileA.timeCost;
    p = argon2ProfileA.parallelism;
  } else if (profile == 'B') {
    m = argon2ProfileB.memoryCost;
    t = argon2ProfileB.timeCost;
    p = argon2ProfileB.parallelism;
  } else {
    throw InvalidParameterException('Perfil de KDF desconocido: $profile');
  }

  final passwordBytes = utf8.encode(masterPassword);
  final saltCopy = List<int>.from(salt);

  if (useIsolate) {
    return await Isolate.run(() => _argon2Worker(passwordBytes, saltCopy, m, t, p));
  }
  return await _argon2Worker(passwordBytes, saltCopy, m, t, p);
}

// ============================================================================
// 2. SEPARACIÓN DE SUBCLAVES (HKDF-SHA256 RFC 5869)
// ============================================================================

Future<List<int>> hkdfExpand(
  List<int> ikm,
  List<int> info, {
  int length = 32,
  List<int>? salt,
}) async {
  if (ikm.length < 16) {
    throw InvalidParameterException('ikm debe tener al menos 16 bytes de entropía');
  }

  final hkdf = Hkdf(
    hmac: Hmac.sha256(),
    outputLength: length,
  );

  final derivedKey = await hkdf.deriveKey(
    secretKey: SecretKey(ikm),
    info: info,
    nonce: salt ?? List<int>.filled(32, 0),
  );

  return await derivedKey.extractBytes();
}

Future<MasterSecretDerivedKeys> deriveKeysFromMasterSecret(List<int> masterSecret) async {
  if (masterSecret.length != 32) {
    throw InvalidParameterException('masterSecret debe tener exactamente 32 bytes');
  }
  final kek = await hkdfExpand(masterSecret, hkdfInfoKek, length: 32);
  final authSeed = await hkdfExpand(masterSecret, hkdfInfoAuthEd25519, length: 32);
  return MasterSecretDerivedKeys(kek: kek, authSeed: authSeed);
}

Future<List<int>> deriveRkekFromRecoveryKey(List<int> recoveryKey) async {
  if (recoveryKey.length != 32) {
    throw InvalidParameterException('recoveryKey debe tener exactamente 32 bytes');
  }
  return await hkdfExpand(recoveryKey, hkdfInfoRecoveryKek, length: 32);
}

Future<SimpleKeyPair> deriveRecoveryAuthKeyPair(List<int> recoveryKey) async {
  if (recoveryKey.length != 32) {
    throw InvalidParameterException('recoveryKey debe tener exactamente 32 bytes');
  }
  final recoverySeed = await hkdfExpand(recoveryKey, hkdfInfoRecoveryAuth, length: 32);
  return await deriveEd25519KeyPair(recoverySeed);
}

// ============================================================================
// 3. CLAVES Y FIRMA Ed25519 (RFC 8032)
// ============================================================================

Future<SimpleKeyPair> deriveEd25519KeyPair(List<int> authSeed) async {
  if (authSeed.length != 32) {
    throw InvalidParameterException('authSeed debe tener exactamente 32 bytes');
  }
  final algorithm = Ed25519();
  return await algorithm.newKeyPairFromSeed(authSeed);
}

Future<SimpleKeyPair> generateRandomEd25519KeyPair() async {
  final algorithm = Ed25519();
  return await algorithm.newKeyPair();
}

Future<List<int>> getEd25519PublicKeyBytes(SimpleKeyPair keyPair) async {
  final pub = await keyPair.extractPublicKey();
  return pub.bytes;
}

Future<List<int>> signEd25519(SimpleKeyPair keyPair, List<int> message) async {
  final algorithm = Ed25519();
  final signature = await algorithm.sign(message, keyPair: keyPair);
  return signature.bytes;
}

Future<bool> verifyEd25519(
  List<int> publicKeyBytes,
  List<int> message,
  List<int> signature,
) async {
  if (publicKeyBytes.length != 32 || signature.length != 64) {
    return false;
  }
  final algorithm = Ed25519();
  final pubKey = SimplePublicKey(publicKeyBytes, type: KeyPairType.ed25519);
  final sig = Signature(signature, publicKey: pubKey);
  try {
    return await algorithm.verify(message, signature: sig);
  } catch (_) {
    return false;
  }
}

// ============================================================================
// 4. VAULT ENCRYPTION KEY (VEK) Y ENVOLTURA (AES-256-GCM)
// ============================================================================

List<int> generateVek() {
  return _generateRandomBytes(32);
}

List<int> generateRecoveryKey() {
  return _generateRandomBytes(32);
}

List<int> canonicalWrapAad(String scope, String usuarioId) {
  final cleanUid = usuarioId.trim().toLowerCase();
  return utf8.encode('lockbox:v1:wrapped-vek:$scope:$cleanUid');
}

Future<EncryptedResult> wrapVek(
  List<int> vek,
  List<int> wrappingKey,
  String scope,
  String usuarioId, {
  List<int>? nonce,
}) async {
  if (vek.length != 32) {
    throw InvalidParameterException('VEK debe tener exactamente 32 bytes');
  }
  if (wrappingKey.length != 32) {
    throw InvalidParameterException('wrappingKey debe tener exactamente 32 bytes');
  }
  final n = nonce ?? _generateRandomBytes(12);
  if (n.length != 12) {
    throw InvalidParameterException('nonce debe tener exactamente 12 bytes');
  }

  final aad = canonicalWrapAad(scope, usuarioId);
  final aesGcm = AesGcm.with256bits();
  final secretBox = await aesGcm.encrypt(
    vek,
    secretKey: SecretKey(wrappingKey),
    nonce: n,
    aad: aad,
  );

  // Concatenar ciphertext + 16 bytes tag para compatibilidad exacta con Python
  final combined = Uint8List(secretBox.cipherText.length + secretBox.mac.bytes.length)
    ..setAll(0, secretBox.cipherText)
    ..setAll(secretBox.cipherText.length, secretBox.mac.bytes);

  return EncryptedResult(ciphertext: combined, nonce: n);
}

Future<List<int>> unwrapVek(
  List<int> wrappedVek,
  List<int> nonce,
  List<int> wrappingKey,
  String scope,
  String usuarioId,
) async {
  if (wrappingKey.length != 32) {
    throw InvalidParameterException('wrappingKey debe tener exactamente 32 bytes');
  }
  if (nonce.length != 12) {
    throw InvalidParameterException('nonce debe tener exactamente 12 bytes');
  }
  if (wrappedVek.length < 16) {
    throw AuthenticationException('wrappedVek no contiene tag de autenticación');
  }

  final aad = canonicalWrapAad(scope, usuarioId);
  final aesGcm = AesGcm.with256bits();

  final rawCt = wrappedVek.sublist(0, wrappedVek.length - 16);
  final macBytes = wrappedVek.sublist(wrappedVek.length - 16);

  try {
    final decrypted = await aesGcm.decrypt(
      SecretBox(rawCt, nonce: nonce, mac: Mac(macBytes)),
      secretKey: SecretKey(wrappingKey),
      aad: aad,
    );
    if (decrypted.length != 32) {
      throw CryptoException('La VEK desenvuelta no tiene 32 bytes');
    }
    return decrypted;
  } on SecretBoxAuthenticationError {
    throw AuthenticationException('Fallo de autenticación al desenvolver VEK (scope=$scope)');
  }
}

Future<EncryptedResult> wrapVekMaster(
  List<int> vek,
  List<int> kek,
  String usuarioId, {
  List<int>? nonce,
}) {
  return wrapVek(vek, kek, 'master', usuarioId, nonce: nonce);
}

Future<List<int>> unwrapVekMaster(
  List<int> wrappedVek,
  List<int> nonce,
  List<int> kek,
  String usuarioId,
) {
  return unwrapVek(wrappedVek, nonce, kek, 'master', usuarioId);
}

Future<EncryptedResult> wrapVekRecovery(
  List<int> vek,
  List<int> rkek,
  String usuarioId, {
  List<int>? nonce,
}) {
  return wrapVek(vek, rkek, 'recovery', usuarioId, nonce: nonce);
}

Future<List<int>> unwrapVekRecovery(
  List<int> wrappedVek,
  List<int> nonce,
  List<int> rkek,
  String usuarioId,
) {
  return unwrapVek(wrappedVek, nonce, rkek, 'recovery', usuarioId);
}

// ============================================================================
// 5. SERIALIZACIÓN CANÓNICA, PADDING Y CIFRADO DE REGISTROS (AES-256-GCM)
// ============================================================================

List<int> canonicalRecordJson(Map<String, dynamic> record) {
  final map = <String, String>{
    'categoria': record['categoria']?.toString() ?? '',
    'login_user': record['login_user']?.toString() ?? '',
    'notas': record['notas']?.toString() ?? '',
    'password': record['password']?.toString() ?? '',
    'sitio_web': record['sitio_web']?.toString() ?? '',
  };
  return utf8.encode(json.encode(map));
}

List<int> padPayload(List<int> payloadBytes, {List<int>? fixedPadBytes}) {
  final n = payloadBytes.length;
  final bdata = ByteData(4)..setUint32(0, n, Endian.big);
  final prefix = bdata.buffer.asUint8List();

  final currentLen = 4 + n;
  final remainder = currentLen % 256;
  final padLen = remainder == 0 ? 256 : (256 - remainder);

  List<int> pad;
  if (fixedPadBytes != null) {
    if (fixedPadBytes.length != padLen) {
      throw InvalidParameterException('fixedPadBytes debe tener longitud $padLen');
    }
    pad = fixedPadBytes;
  } else {
    pad = _generateRandomBytes(padLen);
  }

  final result = Uint8List(4 + n + padLen);
  result.setAll(0, prefix);
  result.setAll(4, payloadBytes);
  result.setAll(4 + n, pad);
  return result;
}

List<int> unpadPayload(List<int> paddedData) {
  if (paddedData.length < 256 || paddedData.length % 256 != 0) {
    throw PaddingException('Longitud inválida del bloque con padding: ${paddedData.length}');
  }
  final bdata = ByteData.sublistView(Uint8List.fromList(paddedData.sublist(0, 4)));
  final n = bdata.getUint32(0, Endian.big);
  if (n > paddedData.length - 4) {
    throw PaddingException('Longitud declarada en prefijo ($n) excede el tamaño disponible');
  }
  return paddedData.sublist(4, 4 + n);
}

List<int> canonicalItemAad(String usuarioId, String itemId, int version) {
  final cleanUid = usuarioId.trim().toLowerCase();
  final cleanIid = itemId.trim().toLowerCase();
  return utf8.encode('lockbox:item:v1:$cleanUid:$cleanIid:$version');
}

Future<EncryptedResult> encryptVaultRecord(
  Map<String, dynamic> record,
  List<int> vek,
  String usuarioId,
  String itemId,
  int version, {
  List<int>? nonce,
  List<int>? fixedPadBytes,
}) async {
  if (vek.length != 32) {
    throw InvalidParameterException('VEK debe tener exactamente 32 bytes');
  }
  final n = nonce ?? _generateRandomBytes(12);
  if (n.length != 12) {
    throw InvalidParameterException('nonce debe tener exactamente 12 bytes');
  }

  final jsonBytes = canonicalRecordJson(record);
  final paddedPlaintext = padPayload(jsonBytes, fixedPadBytes: fixedPadBytes);
  final aad = canonicalItemAad(usuarioId, itemId, version);

  final aesGcm = AesGcm.with256bits();
  final secretBox = await aesGcm.encrypt(
    paddedPlaintext,
    secretKey: SecretKey(vek),
    nonce: n,
    aad: aad,
  );

  final combined = Uint8List(secretBox.cipherText.length + secretBox.mac.bytes.length)
    ..setAll(0, secretBox.cipherText)
    ..setAll(secretBox.cipherText.length, secretBox.mac.bytes);

  return EncryptedResult(ciphertext: combined, nonce: n);
}

Future<Map<String, String>> decryptVaultRecord(
  List<int> ciphertext,
  List<int> nonce,
  List<int> vek,
  String usuarioId,
  String itemId,
  int version,
) async {
  if (vek.length != 32) {
    throw InvalidParameterException('VEK debe tener exactamente 32 bytes');
  }
  if (nonce.length != 12) {
    throw InvalidParameterException('nonce debe tener exactamente 12 bytes');
  }
  if (ciphertext.length < 16) {
    throw AuthenticationException('ciphertext no contiene tag GCM');
  }

  final aad = canonicalItemAad(usuarioId, itemId, version);
  final aesGcm = AesGcm.with256bits();

  final rawCt = ciphertext.sublist(0, ciphertext.length - 16);
  final macBytes = ciphertext.sublist(ciphertext.length - 16);

  List<int> paddedPlaintext;
  try {
    paddedPlaintext = await aesGcm.decrypt(
      SecretBox(rawCt, nonce: nonce, mac: Mac(macBytes)),
      secretKey: SecretKey(vek),
      aad: aad,
    );
  } on SecretBoxAuthenticationError {
    throw AuthenticationException('Fallo de autenticación AES-GCM (ciphertext, tag o AAD corruptos)');
  }

  final jsonBytes = unpadPayload(paddedPlaintext);
  final dynamic decoded = json.decode(utf8.decode(jsonBytes));
  if (decoded is! Map) {
    throw CryptoException('JSON decodificado no es un mapa');
  }

  return {
    'categoria': decoded['categoria']?.toString() ?? '',
    'login_user': decoded['login_user']?.toString() ?? '',
    'notas': decoded['notas']?.toString() ?? '',
    'password': decoded['password']?.toString() ?? '',
    'sitio_web': decoded['sitio_web']?.toString() ?? '',
  };
}
