/// Servicio criptográfico Zero-Knowledge para exportar e importar respaldos
/// portables `.lockbox` cifrados con Argon2id + HKDF-SHA256 + AES-256-GCM.
///
/// Independiente del dispositivo: permite guardar una copia en una memoria USB
/// o en la PC y restaurarla en cualquier instalación limpia de Lockbox.
library encrypted_backup_service;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../core/crypto/crypto_e2ee.dart';
import '../models/credential.dart';

class BackupFormatException implements Exception {
  final String message;
  const BackupFormatException(this.message);

  @override
  String toString() => message;
}

class BackupAuthException implements Exception {
  final String message;
  const BackupAuthException(this.message);

  @override
  String toString() => message;
}

class DecryptedBackupPayload {
  final String exportedAt;
  final List<String> customCategories;
  final List<Credential> credentials;

  const DecryptedBackupPayload({
    required this.exportedAt,
    required this.customCategories,
    required this.credentials,
  });
}

class BackupImportSummary {
  final int importedCredentials;
  final int skippedDuplicates;
  final int importedCategories;

  const BackupImportSummary({
    required this.importedCredentials,
    required this.skippedDuplicates,
    required this.importedCategories,
  });
}

class EncryptedBackupService {
  static const String magicHeader = 'LOCKBOX_ENCRYPTED_BACKUP_V1';
  static const int formatVersion = 1;
  static const String payloadSchema = 'lockbox_vault_payload_v1';
  static const String _hkdfInfo = 'lockbox:v1:encrypted-backup-aes256gcm';

  static final Random _secureRandom = Random.secure();

  /// Comprueba rápidamente si el contenido corresponde a un archivo `.lockbox` válido
  /// antes de solicitar la contraseña al usuario.
  static bool isValidBackupEnvelope(String rawContent) {
    try {
      final decoded = json.decode(rawContent);
      if (decoded is! Map<String, dynamic>) return false;
      if (decoded['magic'] != magicHeader) return false;
      if (decoded['version'] != formatVersion) return false;
      if (decoded['cipher'] != 'aes-256-gcm') return false;
      if (decoded['kdf'] is! Map<String, dynamic>) return false;
      if (decoded['nonce'] is! String || decoded['ciphertext'] is! String) {
        return false;
      }
      if (decoded['exported_at'] is! String) return false;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Cifra credenciales y categorías personalizadas en un archivo JSON `.lockbox`
  /// con cero texto plano y autenticación AEAD vinculada a `salt` y `exported_at`.
  static Future<String> exportEncryptedBackup({
    required List<Credential> credentials,
    required List<String> customCategories,
    required String backupPassword,
    bool useIsolate = true,
  }) async {
    if (backupPassword.length < 8) {
      throw const BackupFormatException(
        'La contraseña del respaldo debe tener al menos 8 caracteres.',
      );
    }

    final salt = _randomBytes(16);
    final saltHex = _bytesToHex(salt);
    final nonce = _randomBytes(12);
    final exportedAt = DateTime.now().toUtc().toIso8601String();

    final backupKey = await _deriveBackupKey(
      backupPassword: backupPassword,
      salt: salt,
      memoryCost: argon2ProfileA.memoryCost,
      timeCost: argon2ProfileA.timeCost,
      parallelism: argon2ProfileA.parallelism,
      useIsolate: useIsolate,
    );

    final payload = <String, dynamic>{
      'schema': payloadSchema,
      'exported_at': exportedAt,
      'custom_categories': customCategories
          .map((c) => c.trim())
          .where((c) => c.isNotEmpty)
          .toList(),
      'credentials': credentials
          .map(
            (c) => <String, dynamic>{
              'id': c.id,
              'sitio_web': c.sitioWeb,
              'login_user': c.loginUser,
              'password': c.password,
              'categoria': c.categoria ?? 'Otros',
              'notas': c.notas ?? '',
            },
          )
          .toList(),
    };

    final aad = _buildBackupAad(saltHex, exportedAt);
    final aesGcm = AesGcm.with256bits();
    final secretBox = await aesGcm.encrypt(
      utf8.encode(json.encode(payload)),
      secretKey: SecretKey(backupKey),
      nonce: nonce,
      aad: aad,
    );

    final combined = Uint8List(
      secretBox.cipherText.length + secretBox.mac.bytes.length,
    )
      ..setAll(0, secretBox.cipherText)
      ..setAll(secretBox.cipherText.length, secretBox.mac.bytes);

    final envelope = <String, dynamic>{
      'magic': magicHeader,
      'version': formatVersion,
      'exported_at': exportedAt,
      'kdf': <String, dynamic>{
        'algorithm': 'argon2id',
        'salt': saltHex,
        'memory_cost': argon2ProfileA.memoryCost,
        'time_cost': argon2ProfileA.timeCost,
        'parallelism': argon2ProfileA.parallelism,
        'hash_len': 32,
      },
      'cipher': 'aes-256-gcm',
      'nonce': _bytesToHex(nonce),
      'ciphertext': _bytesToHex(combined),
    };

    return json.encode(envelope);
  }

  /// Descifra y verifica íntegramente un archivo `.lockbox`.
  /// Lanza [BackupFormatException] si el archivo está malformado o
  /// [BackupAuthException] si la contraseña es incorrecta o el archivo fue adulterado.
  static Future<DecryptedBackupPayload> importEncryptedBackup({
    required String rawContent,
    required String backupPassword,
    bool useIsolate = true,
  }) async {
    if (backupPassword.isEmpty) {
      throw const BackupAuthException('Ingresa la contraseña del respaldo.');
    }

    final Map<String, dynamic> envelope;
    try {
      final decoded = json.decode(rawContent);
      if (decoded is! Map<String, dynamic>) {
        throw const BackupFormatException(
          'El archivo no tiene el formato de respaldo Lockbox.',
        );
      }
      envelope = decoded;
    } catch (e) {
      if (e is BackupFormatException) rethrow;
      throw const BackupFormatException(
        'El archivo seleccionado no es un respaldo Lockbox válido.',
      );
    }

    if (envelope['magic'] != magicHeader ||
        envelope['version'] != formatVersion ||
        envelope['cipher'] != 'aes-256-gcm') {
      throw const BackupFormatException(
        'Formato o versión de respaldo no compatible.',
      );
    }

    final exportedAt = envelope['exported_at'];
    final kdf = envelope['kdf'];
    final nonceHex = envelope['nonce'];
    final ciphertextHex = envelope['ciphertext'];
    if (exportedAt is! String ||
        kdf is! Map<String, dynamic> ||
        nonceHex is! String ||
        ciphertextHex is! String) {
      throw const BackupFormatException('Metadatos de respaldo incompletos.');
    }

    final saltHex = kdf['salt'];
    final memoryCost = (kdf['memory_cost'] as num?)?.toInt();
    final timeCost = (kdf['time_cost'] as num?)?.toInt();
    final parallelism = (kdf['parallelism'] as num?)?.toInt();
    if (kdf['algorithm'] != 'argon2id' ||
        saltHex is! String ||
        memoryCost == null ||
        timeCost == null ||
        parallelism == null ||
        memoryCost < 8192 ||
        timeCost < 1 ||
        parallelism < 1) {
      throw const BackupFormatException('Parámetros KDF del respaldo inválidos.');
    }

    final List<int> salt;
    final List<int> nonce;
    final List<int> combined;
    try {
      salt = _hexToBytes(saltHex);
      nonce = _hexToBytes(nonceHex);
      combined = _hexToBytes(ciphertextHex);
    } catch (_) {
      throw const BackupFormatException(
        'Codificación hexadecimal corrupta en el respaldo.',
      );
    }

    if (salt.length != 16 || nonce.length != 12 || combined.length < 16) {
      throw const BackupFormatException(
        'Longitudes criptográficas inválidas en el respaldo.',
      );
    }

    final backupKey = await _deriveBackupKey(
      backupPassword: backupPassword,
      salt: salt,
      memoryCost: memoryCost,
      timeCost: timeCost,
      parallelism: parallelism,
      useIsolate: useIsolate,
    );

    final rawCt = combined.sublist(0, combined.length - 16);
    final macBytes = combined.sublist(combined.length - 16);
    final aad = _buildBackupAad(saltHex, exportedAt);
    final aesGcm = AesGcm.with256bits();

    final List<int> plaintext;
    try {
      plaintext = await aesGcm.decrypt(
        SecretBox(rawCt, nonce: nonce, mac: Mac(macBytes)),
        secretKey: SecretKey(backupKey),
        aad: aad,
      );
    } on SecretBoxAuthenticationError {
      throw const BackupAuthException(
        'Contraseña de respaldo incorrecta o archivo modificado.',
      );
    }

    final Map<String, dynamic> payload;
    try {
      final decodedPayload = json.decode(utf8.decode(plaintext));
      if (decodedPayload is! Map<String, dynamic> ||
          decodedPayload['schema'] != payloadSchema) {
        throw const BackupFormatException(
          'Estructura interna del respaldo inválida.',
        );
      }
      payload = decodedPayload;
    } catch (e) {
      if (e is BackupFormatException) rethrow;
      throw const BackupFormatException(
        'Contenido interno del respaldo corrupto.',
      );
    }

    final rawCategories = (payload['custom_categories'] as List<dynamic>?) ?? [];
    final categories = rawCategories
        .map((e) => e.toString().trim())
        .where((s) => s.isNotEmpty)
        .toList();

    final rawCredentials = (payload['credentials'] as List<dynamic>?) ?? [];
    final credentials = <Credential>[];
    for (final item in rawCredentials) {
      if (item is! Map<String, dynamic>) continue;
      credentials.add(
        Credential(
          id: item['id']?.toString() ?? '',
          sitioWeb: item['sitio_web']?.toString() ?? '',
          loginUser: item['login_user']?.toString() ?? '',
          password: item['password']?.toString() ?? '',
          categoria: item['categoria']?.toString(),
          notas: item['notas']?.toString(),
        ),
      );
    }

    return DecryptedBackupPayload(
      exportedAt: payload['exported_at']?.toString() ?? exportedAt,
      customCategories: categories,
      credentials: credentials,
    );
  }

  static Future<List<int>> _deriveBackupKey({
    required String backupPassword,
    required List<int> salt,
    required int memoryCost,
    required int timeCost,
    required int parallelism,
    required bool useIsolate,
  }) async {
    final masterSecret = await deriveMasterSecret(
      backupPassword,
      salt,
      memoryCost: memoryCost,
      timeCost: timeCost,
      parallelism: parallelism,
      useIsolate: useIsolate,
    );
    final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
    final subkey = await hkdf.deriveKey(
      secretKey: SecretKey(masterSecret),
      nonce: const <int>[],
      info: utf8.encode(_hkdfInfo),
    );
    return await subkey.extractBytes();
  }

  static List<int> _buildBackupAad(String saltHex, String exportedAt) {
    return utf8.encode('lockbox:backup:v1:${saltHex.toLowerCase()}:$exportedAt');
  }

  static List<int> _randomBytes(int length) {
    final bytes = Uint8List(length);
    for (int i = 0; i < length; i++) {
      bytes[i] = _secureRandom.nextInt(256);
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

  static List<int> _hexToBytes(String hex) {
    final clean = hex.trim();
    if (clean.isEmpty || clean.length.isOdd) {
      throw const FormatException('Hexadecimal inválido');
    }
    final bytes = <int>[];
    for (int i = 0; i < clean.length; i += 2) {
      bytes.add(int.parse(clean.substring(i, i + 2), radix: 16));
    }
    return bytes;
  }
}
