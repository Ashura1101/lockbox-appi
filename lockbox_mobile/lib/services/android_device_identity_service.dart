/// LOCKBOX ANDROID DEVICE IDENTITY SERVICE
/// Gestiona la identidad criptográfica Ed25519 del dispositivo Android con persistencia segura.
///
/// En Android 6.0+ a 14 (API 23-34), Android Keystore no soporta la generación de claves Ed25519
/// de forma nativa en hardware (introducido en Android 15 API 35). Por lo tanto:
/// - Se genera el par Ed25519 RFC 8032 mediante `crypto_e2ee.dart`.
/// - La clave privada se protege cifrada mediante AES-256-GCM respaldado por Android Keystore
///   (usando EncryptedSharedPreferences a través de FlutterSecureStorage).
/// - Si ocurre un error de lectura, NUNCA se sobrescribe silenciosamente la identidad existente.
library android_device_identity_service;

import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

import '../core/crypto/crypto_e2ee.dart';

class DeviceIdentityException implements Exception {
  final String message;
  DeviceIdentityException(this.message);
  @override
  String toString() => 'DeviceIdentityException: $message';
}

class AndroidDeviceIdentityService {
  static const String _keyDeviceId = 'lockbox_device_id';
  static const String _keyDevicePubHex = 'lockbox_device_pub_hex';
  static const String _keyDevicePrivSeedHex = 'lockbox_device_priv_seed_hex';
  static const String _keyDeviceName = 'lockbox_device_name';

  final FlutterSecureStorage _storage;
  final Uuid _uuid;

  String? _cachedDeviceId;
  String? _cachedDevicePubHex;
  SimpleKeyPair? _cachedKeyPair;

  AndroidDeviceIdentityService({FlutterSecureStorage? storage, Uuid? uuid})
      : _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(
                resetOnError: false,
              ),
            ),
        _uuid = uuid ?? const Uuid();

  /// Inicializa o carga la identidad del dispositivo.
  /// Si no existe previa, genera un par nuevo y lo persiste.
  /// Si ocurre un fallo en almacenamiento, no genera claves temporales ni sobrescribe.
  Future<void> ensureInitialized({String? defaultDeviceName}) async {
    if (_cachedKeyPair != null && _cachedDeviceId != null) {
      return;
    }

    try {
      final storedDeviceId = await _storage.read(key: _keyDeviceId);
      final storedPubHex = await _storage.read(key: _keyDevicePubHex);
      final storedPrivHex = await _storage.read(key: _keyDevicePrivSeedHex);

      if (storedDeviceId != null &&
          storedPubHex != null &&
          storedPrivHex != null &&
          storedDeviceId.isNotEmpty &&
          storedPrivHex.isNotEmpty) {
        // Cargar clave existente
        final seedBytes = _hexToBytes(storedPrivHex);
        final keyPair = await deriveEd25519KeyPair(seedBytes);
        final pubBytes = await getEd25519PublicKeyBytes(keyPair);
        final computedPubHex = _bytesToHex(pubBytes);

        if (computedPubHex.toLowerCase() != storedPubHex.toLowerCase()) {
          throw DeviceIdentityException(
            'Inconsistencia en clave pública almacenada del dispositivo',
          );
        }

        _cachedDeviceId = storedDeviceId;
        _cachedDevicePubHex = computedPubHex;
        _cachedKeyPair = keyPair;
        return;
      }

      // Si no existe ninguna identidad, generamos una nueva
      await _createNewIdentity(defaultDeviceName: defaultDeviceName);
    } catch (e) {
      if (e is DeviceIdentityException) rethrow;
      throw DeviceIdentityException(
        'Fallo crítico al acceder a la identidad segura en Android Keystore: $e',
      );
    }
  }

  Future<void> _createNewIdentity({String? defaultDeviceName}) async {
    final deviceId = 'dev_${_uuid.v4().replaceAll('-', '').substring(0, 16)}';
    final seedBytes = generateVek(); // 32 bytes de entropía segura
    final keyPair = await deriveEd25519KeyPair(seedBytes);
    final pubBytes = await getEd25519PublicKeyBytes(keyPair);
    final pubHex = _bytesToHex(pubBytes);
    final seedHex = _bytesToHex(seedBytes);
    final deviceName = defaultDeviceName ?? 'Android Device';

    await _storage.write(key: _keyDeviceId, value: deviceId);
    await _storage.write(key: _keyDevicePubHex, value: pubHex);
    await _storage.write(key: _keyDevicePrivSeedHex, value: seedHex);
    await _storage.write(key: _keyDeviceName, value: deviceName);

    _cachedDeviceId = deviceId;
    _cachedDevicePubHex = pubHex;
    _cachedKeyPair = keyPair;
  }

  /// Retorna el ID único del dispositivo registrado.
  Future<String> getDeviceId() async {
    await ensureInitialized();
    return _cachedDeviceId!;
  }

  /// Retorna la clave pública Ed25519 del dispositivo en formato hexadecimal.
  Future<String> getDevicePublicKeyHex() async {
    await ensureInitialized();
    return _cachedDevicePubHex!;
  }

  /// Retorna el nombre legible del dispositivo.
  Future<String> getDeviceName() async {
    final name = await _storage.read(key: _keyDeviceName);
    return name ?? 'Android Device';
  }

  /// Establece un nuevo nombre para el dispositivo.
  Future<void> setDeviceName(String name) async {
    await _storage.write(key: _keyDeviceName, value: name);
  }

  /// Firma un challenge o mensaje binario recibido desde el backend.
  Future<String> signChallengeHex(String challengeHex) async {
    await ensureInitialized();
    final challengeBytes = _hexToBytes(challengeHex);
    final signatureBytes = await signEd25519(_cachedKeyPair!, challengeBytes);
    return _bytesToHex(signatureBytes);
  }

  /// Firma un mensaje de texto UTF-8 arbitrario con la clave del dispositivo.
  Future<String> signUtf8(String message) async {
    await ensureInitialized();
    final msgBytes = utf8.encode(message);
    final signatureBytes = await signEd25519(_cachedKeyPair!, msgBytes);
    return _bytesToHex(signatureBytes);
  }

  /// Permite inyectar o importar una clave de dispositivo (usado en tests y enrolamiento).
  Future<void> importDeviceIdentity({
    required String deviceId,
    required List<int> seedBytes,
    String? deviceName,
  }) async {
    final keyPair = await deriveEd25519KeyPair(seedBytes);
    final pubBytes = await getEd25519PublicKeyBytes(keyPair);
    final pubHex = _bytesToHex(pubBytes);
    final seedHex = _bytesToHex(seedBytes);

    await _storage.write(key: _keyDeviceId, value: deviceId);
    await _storage.write(key: _keyDevicePubHex, value: pubHex);
    await _storage.write(key: _keyDevicePrivSeedHex, value: seedHex);
    if (deviceName != null) {
      await _storage.write(key: _keyDeviceName, value: deviceName);
    }

    _cachedDeviceId = deviceId;
    _cachedDevicePubHex = pubHex;
    _cachedKeyPair = keyPair;
  }

  static List<int> _hexToBytes(String hex) {
    final clean = hex.replaceAll(' ', '');
    final bytes = <int>[];
    for (int i = 0; i < clean.length; i += 2) {
      bytes.add(int.parse(clean.substring(i, i + 2), radix: 16));
    }
    return bytes;
  }

  static String _bytesToHex(List<int> bytes) {
    final sb = StringBuffer();
    for (final b in bytes) {
      sb.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }
}
