/// LOCKBOX LEGACY MIGRATION SERVICE (DART / FLUTTER)
/// Módulo cliente para migrar cuentas legadas Fernet → E2EE de forma Zero-Knowledge.
///
/// Flujo:
/// 1. Autentica con credenciales legadas para obtener token de sesión temporal.
/// 2. Exporta blobs Fernet sin descifrarlos en el servidor.
/// 3. Descifra localmente en memoria mediante PBKDF2-HMAC-SHA256 (600.000 iteraciones en Isolate) + Fernet.
/// 4. Genera el nuevo material criptográfico E2EE (Argon2id, KEK, VEK, Recovery Key, Ed25519).
/// 5. Cifra cada credencial bajo la nueva VEK con AES-256-GCM y AAD canónico.
/// 6. Sube los registros cifrados mediante PUSH.
/// 7. Verifica el 100% de integridad del manifiesto y activa la cuenta E2EE.
///
/// Nota: No ejecuta purga de datos legados (protección estricta de datos originales).
library legacy_migration_service;

import 'dart:convert';
import 'package:uuid/uuid.dart';

import '../core/crypto/crypto_e2ee.dart';
import '../core/crypto/fernet.dart';
import 'android_device_identity_service.dart';
import 'e2ee_api_service.dart';

class MigrationException implements Exception {
  final String message;
  MigrationException(this.message);
  @override
  String toString() => 'MigrationException: $message';
}

class MigrationResult {
  final String status;
  final String usuarioId;
  final String username;
  final int migratedCount;
  final String recoveryKeyHex;
  final List<int> vek;
  final String saltHex;
  final Map<String, dynamic> kdfParams;
  final String wrappedVekMasterJson;
  final String wrappedVekRecoveryJson;
  final String accountPubKeyHex;
  final String deviceId;
  final String devicePubKeyHex;
  final String accessToken;
  final String refreshToken;
  final String? refreshChallenge;
  final List<Map<String, dynamic>> decryptedRecords;

  MigrationResult({
    required this.status,
    required this.usuarioId,
    required this.username,
    required this.migratedCount,
    required this.recoveryKeyHex,
    required this.vek,
    required this.saltHex,
    required this.kdfParams,
    required this.wrappedVekMasterJson,
    required this.wrappedVekRecoveryJson,
    required this.accountPubKeyHex,
    required this.deviceId,
    required this.devicePubKeyHex,
    required this.accessToken,
    required this.refreshToken,
    this.refreshChallenge,
    required this.decryptedRecords,
  });
}

class LegacyMigrationService {
  final E2EEApiService _api;
  final AndroidDeviceIdentityService _deviceIdentity;
  final Uuid _uuid;

  LegacyMigrationService({
    required E2EEApiService api,
    required AndroidDeviceIdentityService deviceIdentity,
    Uuid? uuid,
  })  : _api = api,
        _deviceIdentity = deviceIdentity,
        _uuid = uuid ?? const Uuid();

  Future<MigrationResult> migrate({
    required String username,
    required String legacyPassword,
    String? newMasterPassword,
    void Function(String step, int progress)? onProgress,
  }) async {
    final unameClean = username.trim().toLowerCase();
    final newPwd = newMasterPassword ?? legacyPassword;

    onProgress?.call('Autenticando cuenta legada...', 10);

    // 1. Login legado para obtener token temporal
    final loginRes = await _api.loginLegacy(
      username: unameClean,
      masterPassword: legacyPassword,
    );
    final legacyToken = loginRes['access_token'] as String;

    onProgress?.call('Exportando credenciales cifradas...', 25);

    // 2. Exportación de la bóveda legada cifrada con Fernet
    final exportRes = await _api.exportLegacy(legacyToken);
    final usuarioId = exportRes['usuario_id'] as String;
    final saltDerivacionHex = exportRes['salt_derivacion_hex'] as String;
    final manifestHash = exportRes['manifest_hash'] as String;
    final rawCredentials = (exportRes['credentials'] as List<dynamic>?) ?? [];

    onProgress?.call('Derivando clave legada en segundo plano...', 40);

    // 3. Descifrado local en memoria con la clave Fernet derivada (PBKDF2 600k en Isolate)
    final saltBytes = _hexToBytes(saltDerivacionHex);
    final fernetRawKey = await deriveLegacyFernetRawKey(legacyPassword, saltBytes);

    final decryptedList = <Map<String, dynamic>>[];
    for (final cred in rawCredentials) {
      final map = cred as Map<String, dynamic>;
      final b64Encrypted = map['password_cifrada_b64'] as String;
      final plainPassword = await decryptFernetBase64(b64Encrypted, fernetRawKey);

      decryptedList.add({
        'id': map['id']?.toString() ?? _uuid.v4(),
        'sitio_web': map['sitio_web']?.toString() ?? '',
        'login_user': map['login_user']?.toString() ?? '',
        'password': plainPassword,
        'categoria': map['categoria']?.toString() ?? '',
        'notas': '',
      });
    }

    onProgress?.call('Generando claves Zero-Knowledge E2EE...', 55);

    // 4. Generación del nuevo material criptográfico E2EE
    final saltE2ee = generateVek().sublist(0, 16);
    final saltE2eeHex = _bytesToHex(saltE2ee);
    const kdfParams = <String, dynamic>{
      'algorithm': 'argon2id',
      'memory_cost': 19456,
      'time_cost': 2,
      'parallelism': 1,
      'hash_len': 32,
    };

    final masterSecret = await deriveMasterSecret(
      newPwd,
      saltE2ee,
      profile: 'A',
    );
    final derivedKeys = await deriveKeysFromMasterSecret(masterSecret);
    final accKeyPair = await deriveEd25519KeyPair(derivedKeys.authSeed);
    final accPubBytes = await getEd25519PublicKeyBytes(accKeyPair);
    final accPubHex = _bytesToHex(accPubBytes);

    final recoveryKey = generateRecoveryKey();
    final recoveryKeyHex = _bytesToHex(recoveryKey);
    final rkek = await deriveRkekFromRecoveryKey(recoveryKey);
    final recKeyPair = await deriveRecoveryAuthKeyPair(recoveryKey);
    final recPubBytes = await getEd25519PublicKeyBytes(recKeyPair);
    final recPubHex = _bytesToHex(recPubBytes);

    final vek = generateVek();
    final wMaster = await wrapVekMaster(vek, derivedKeys.kek, unameClean);
    final wRec = await wrapVekRecovery(vek, rkek, unameClean);

    final wrappedMasterJson = json.encode({
      'nonce': _bytesToHex(wMaster.nonce),
      'ciphertext': _bytesToHex(wMaster.ciphertext),
    });
    final wrappedRecJson = json.encode({
      'nonce': _bytesToHex(wRec.nonce),
      'ciphertext': _bytesToHex(wRec.ciphertext),
    });

    // Identidad del dispositivo Android
    await _deviceIdentity.ensureInitialized();
    final deviceId = await _deviceIdentity.getDeviceId();
    final devicePubHex = await _deviceIdentity.getDevicePublicKeyHex();
    final deviceName = await _deviceIdentity.getDeviceName();

    // Firmas de posesión exactas según MigrationService.initialize_e2ee_for_migration
    final msgAcc = 'lockbox:v2:migrate-init:$usuarioId:$unameClean:$accPubHex:$deviceId:$devicePubHex';
    final sigAccBytes = await signEd25519(accKeyPair, utf8.encode(msgAcc));
    final sigAccHex = _bytesToHex(sigAccBytes);

    final msgDev = 'lockbox:v2:migrate-device-pop:$usuarioId:$deviceId:$devicePubHex';
    final sigDevHex = await _deviceIdentity.signUtf8(msgDev);

    onProgress?.call('Inicializando perfil E2EE...', 70);

    // 5. Inicialización de la cuenta E2EE en backend
    final initPayload = {
      'salt': saltE2eeHex,
      'kdf_params': kdfParams,
      'account_pub_key': accPubHex,
      'wrapped_vek_master': wrappedMasterJson,
      'wrapped_vek_recovery': wrappedRecJson,
      'recovery_pub_key': recPubHex,
      'device_id': deviceId,
      'device_name': deviceName,
      'platform': 'android',
      'device_pub_key': devicePubHex,
      'account_signature': sigAccHex,
      'device_signature': sigDevHex,
    };

    final initRes = await _api.initializeMigration(
      legacyToken: legacyToken,
      initPayload: initPayload,
    );

    final e2eeToken = initRes['access_token'] as String;
    final e2eeRefresh = (initRes['refresh_token'] as String?) ?? '';
    final e2eeRefreshChallenge = initRes['refresh_challenge'] as String?;

    onProgress?.call('Cifrando y subiendo credenciales...', 82);

    // 6. Cifrar cada credencial con AES-256-GCM + AAD (usuarioId UUID canónico) y subir por PUSH
    final mutations = <Map<String, dynamic>>[];
    for (final d in decryptedList) {
      final itemId = d['id'] as String;
      final payload = {
        'sitio_web': d['sitio_web'],
        'login_user': d['login_user'],
        'password': d['password'],
        'categoria': d['categoria'],
        'notas': '',
      };
      final enc = await encryptVaultRecord(
        payload,
        vek,
        usuarioId,
        itemId,
        1,
      );

      mutations.add({
        'client_mutation_id': _uuid.v4(),
        'item_id': itemId,
        'base_version': 0,
        'nonce': _bytesToHex(enc.nonce),
        'ciphertext': _bytesToHex(enc.ciphertext),
        'schema_version': 1,
      });
    }

    if (mutations.isNotEmpty) {
      final pushRes = await _api.syncPush(mutations);
      final results = (pushRes['results'] as List<dynamic>?) ?? [];
      for (final r in results) {
        final st = (r as Map<String, dynamic>)['status'] as String?;
        if (st != 'APPLIED' && st != 'IDEMPOTENT') {
          throw MigrationException('Mutación rechazada durante migración: $r');
        }
      }
    }

    onProgress?.call('Verificando integridad y activando E2EE...', 95);

    // 7. Verificación del 100% y activación
    final actRes = await _api.verifyAndActivateMigration(
      e2eeToken: e2eeToken,
      expectedCount: decryptedList.length,
      manifestHash: manifestHash,
    );

    onProgress?.call('Migración completada', 100);

    return MigrationResult(
      status: actRes['status']?.toString() ?? 'E2EE_ACTIVE',
      usuarioId: usuarioId,
      username: unameClean,
      migratedCount: decryptedList.length,
      recoveryKeyHex: recoveryKeyHex,
      vek: vek,
      saltHex: saltE2eeHex,
      kdfParams: kdfParams,
      wrappedVekMasterJson: wrappedMasterJson,
      wrappedVekRecoveryJson: wrappedRecJson,
      accountPubKeyHex: accPubHex,
      deviceId: deviceId,
      devicePubKeyHex: devicePubHex,
      accessToken: e2eeToken,
      refreshToken: e2eeRefresh,
      refreshChallenge: e2eeRefreshChallenge,
      decryptedRecords: decryptedList,
    );
  }

  static List<int> _hexToBytes(String hex) {
    final clean = hex.replaceAll(' ', '').trim();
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
