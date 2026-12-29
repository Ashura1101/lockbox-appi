/// LOCKBOX E2EE CLIENT COORDINATOR (DART / FLUTTER)
/// Servicio principal que coordina autenticación Ed25519, derivación Argon2id/HKDF,
/// identidad de dispositivo Android, bóveda SQLite cifrada, sincronización PUSH/PULL,
/// recuperación con Recovery Key y migración legada Fernet → E2EE.
///
/// Alineado 1:1 con los dominios criptográficos y contratos del backend Flask y el cliente Windows.
library e2ee_client_service;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../core/crypto/crypto_e2ee.dart';
import '../models/credential.dart';
import 'android_device_identity_service.dart';
import 'e2ee_api_service.dart';
import 'e2ee_local_vault_service.dart';
import 'legacy_migration_service.dart';
import 'token_storage_service.dart';

// Constantes canónicas de dominio criptográfico (idénticas a auth_service.py y windows_client.py)
const String domainAccountAuth = 'LOCKBOX_ACCOUNT_AUTH_V2';
const String domainAccountRegister = 'LOCKBOX_ACCOUNT_REGISTER_V2';
const String domainAccountEnroll = 'LOCKBOX_ACCOUNT_ENROLL_V2';
const String domainAccountRecover = 'LOCKBOX_ACCOUNT_RECOVER_V2';
const String domainDevicePopLogin = 'LOCKBOX_DEVICE_POP_V2';
const String domainDevicePopRefresh = 'LOCKBOX_DEVICE_REFRESH_V2';

class E2EEClientException implements Exception {
  final String message;
  final dynamic cause;
  E2EEClientException(this.message, [this.cause]);
  @override
  String toString() => 'E2EEClientException: $message${cause != null ? ' ($cause)' : ''}';
}

class E2EERegisterResult {
  final String username;
  final String usuarioId;
  final String recoveryKeyHex;
  final String accessToken;
  final String refreshToken;
  final String? refreshChallenge;
  final String deviceId;
  final bool isLocalOnly;

  E2EERegisterResult({
    required this.username,
    required this.usuarioId,
    required this.recoveryKeyHex,
    required this.accessToken,
    required this.refreshToken,
    this.refreshChallenge,
    required this.deviceId,
    this.isLocalOnly = false,
  });
}

class E2EELoginResult {
  final bool isE2EE;
  final bool isLegacy;
  final bool isOffline;
  final String usuarioId;
  final String username;
  final String? accessToken;
  final String? refreshToken;
  final String? refreshChallenge;
  final String? legacyToken;
  final String? migrationStatus;

  E2EELoginResult({
    required this.isE2EE,
    this.isLegacy = false,
    this.isOffline = false,
    required this.usuarioId,
    required this.username,
    this.accessToken,
    this.refreshToken,
    this.refreshChallenge,
    this.legacyToken,
    this.migrationStatus,
  });
}

class E2EERecoverResult {
  final String username;
  final String usuarioId;
  final int authVersion;
  final String message;
  final String? accessToken;
  final String? refreshToken;
  final bool isLocalOnly;

  E2EERecoverResult({
    required this.username,
    required this.usuarioId,
    required this.authVersion,
    required this.message,
    this.accessToken,
    this.refreshToken,
    this.isLocalOnly = false,
  });
}

class SyncSummary {
  final bool synced;
  final int pulledCount;
  final int pushedCount;
  final int conflictCount;
  final bool requiresMasterPasswordForPairing;
  final String? error;

  SyncSummary({
    required this.synced,
    this.pulledCount = 0,
    this.pushedCount = 0,
    this.conflictCount = 0,
    this.requiresMasterPasswordForPairing = false,
    this.error,
  });
}

class E2EEClientService {
  final E2EEApiService _api;
  final AndroidDeviceIdentityService _deviceIdentity;
  final TokenStorageService _tokenStorage;
  final LegacyMigrationService _migrationService;
  final Uuid _uuid;

  E2EELocalVaultService? _vault;
  String? _username;
  String? _usuarioId;
  String? _customDbDirectory;
  bool _isOffline = false;

  E2EEClientService({
    required E2EEApiService api,
    required AndroidDeviceIdentityService deviceIdentity,
    required TokenStorageService tokenStorage,
    LegacyMigrationService? migrationService,
    Uuid? uuid,
    String? customDbDirectory,
  })  : _api = api,
        _deviceIdentity = deviceIdentity,
        _tokenStorage = tokenStorage,
        _migrationService = migrationService ??
            LegacyMigrationService(api: api, deviceIdentity: deviceIdentity),
        _uuid = uuid ?? const Uuid(),
        _customDbDirectory = customDbDirectory {
    // Registrar callback de firma Ed25519 PoP para rotación automática de Refresh Token
    _api.signRefreshCallback = _signRefreshPop;
  }

  E2EEApiService get api => _api;
  AndroidDeviceIdentityService get deviceIdentity => _deviceIdentity;
  TokenStorageService get tokenStorage => _tokenStorage;
  LegacyMigrationService get migrationService => _migrationService;
  Uuid get uuid => _uuid;
  E2EELocalVaultService? get vault => _vault;
  bool get isVaultUnlocked => _vault != null && _vault!.isUnlocked;
  bool get isOffline => _isOffline;
  String? get username => _username;
  String? get usuarioId => _usuarioId;

  /// Determina si un error corresponde estrictamente a indisponibilidad de red
  /// (nunca a rechazos HTTP 4xx/5xx de autenticación como `E2EEApiException`).
  bool _isNetworkError(Object e) {
    if (e is E2EEApiException) return false;
    return e is SocketException || e is http.ClientException || e is TimeoutException;
  }

  /// Devuelve el hex de la VEK actualmente abierta en RAM (null si la bóveda está bloqueada).
  String? get currentVekHex {
    final v = _vault;
    if (v == null || !v.isUnlocked || v.vek == null) return null;
    return _bytesToHex(v.vek!);
  }

  void setCustomDbDirectory(String dir) {
    _customDbDirectory = dir;
  }

  Future<String> _signRefreshPop(String refreshToken, String refreshChallenge) async {
    final payload = _decodeJwtUnverified(refreshToken);
    final tokenJti = payload['jti']?.toString() ?? '';
    final deviceId = await _deviceIdentity.getDeviceId();
    final canonicalMsg = '$domainDevicePopRefresh:$tokenJti:$refreshChallenge:$deviceId';
    return await _deviceIdentity.signUtf8(canonicalMsg);
  }

  static Map<String, dynamic> _decodeJwtUnverified(String jwtStr) {
    final parts = jwtStr.split('.');
    if (parts.length != 3) {
      throw E2EEClientException('Token JWT malformado');
    }
    var payloadB64 = parts[1].replaceAll('-', '+').replaceAll('_', '/');
    while (payloadB64.length % 4 != 0) {
      payloadB64 += '=';
    }
    final raw = utf8.decode(base64.decode(payloadB64));
    return json.decode(raw) as Map<String, dynamic>;
  }

  Future<String> resolveDbPath(String username) async {
    final clean = username.trim().toLowerCase().replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '_');
    String baseDir;
    if (_customDbDirectory != null) {
      baseDir = _customDbDirectory!;
    } else {
      try {
        final supportDir = await getApplicationSupportDirectory();
        baseDir = '${supportDir.path}/Lockbox';
      } catch (_) {
        baseDir = '${Directory.current.path}/.lockbox_data';
      }
    }
    final dir = Directory(baseDir);
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    final primaryPath = '${dir.path}/vault_$clean.db';
    if (_customDbDirectory == null &&
        Platform.isWindows &&
        !File(primaryPath).existsSync()) {
      final appData = Platform.environment['APPDATA'];
      final localAppData = Platform.environment['LOCALAPPDATA'];
      final candidates = <String>[
        if (appData != null && appData.isNotEmpty)
          '$appData\\com.example\\lockbox_mobile\\Lockbox\\vault_$clean.db',
        if (localAppData != null && localAppData.isNotEmpty)
          '$localAppData\\Lockbox\\vault_$clean.db',
      ];
      for (final candidate in candidates) {
        if (File(candidate).existsSync()) {
          return candidate;
        }
      }
    }
    return primaryPath;
  }

  // ========================================================================
  // 1. REGISTRO E2EE (LOCAL-FIRST + SINCRONIZACIÓN OPCIONAL CON PUENTE PC)
  // ========================================================================

  Future<E2EERegisterResult> register({
    required String username,
    required String masterPassword,
    String? deviceName,
    bool preferLocalOnly = false,
  }) async {
    final unameClean = username.trim().toLowerCase();
    final dbPath = await resolveDbPath(unameClean);

    // 1. Generar salt Argon2id (16 bytes) y claves localmente (siempre Zero-Knowledge)
    final saltBytes = generateVek().sublist(0, 16);
    final saltHex = _bytesToHex(saltBytes);
    const kdfParams = <String, dynamic>{
      'algorithm': 'argon2id',
      'memory_cost': 19456,
      'time_cost': 2,
      'parallelism': 1,
      'hash_len': 32,
    };

    final masterSecret = await deriveMasterSecret(
      masterPassword,
      saltBytes,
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

    // Envolturas con AAD canónico = unameClean (idéntico al puente de PC)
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

    await _deviceIdentity.ensureInitialized(defaultDeviceName: deviceName);
    final deviceId = await _deviceIdentity.getDeviceId();
    final devicePubHex = await _deviceIdentity.getDevicePublicKeyHex();
    final effectiveDeviceName = deviceName ?? await _deviceIdentity.getDeviceName();

    Future<E2EERegisterResult> completeLocalRegistration() async {
      if (File(dbPath).existsSync()) {
        throw E2EEClientException(
          'Ya existe una bóveda local con ese nombre de usuario en este teléfono.',
        );
      }
      final localUid = const Uuid().v4();
      _vault?.close();
      _vault = null;
      _vault = await E2EELocalVaultService.initializeFromMetadata(
        dbPath: dbPath,
        usuarioId: localUid,
        deviceId: deviceId,
        saltHex: saltHex,
        kdfParams: kdfParams,
        wrappedVekMasterJson: wrappedMasterJson,
        wrappedVekRecoveryJson: wrappedRecJson,
        masterPassword: masterPassword,
        username: unameClean,
        recoveryPubKeyHex: recPubHex,
      );
      _vault!.setMetaFlag(
        E2EELocalVaultService.metaNeedsPcBootstrapKey,
        '1',
      );

      _username = unameClean;
      _usuarioId = localUid;
      _isOffline = true;
      await _tokenStorage.saveTokens(E2EEApiService.offlineSessionMarker, '');

      return E2EERegisterResult(
        username: unameClean,
        usuarioId: localUid,
        recoveryKeyHex: recoveryKeyHex,
        accessToken: E2EEApiService.offlineSessionMarker,
        refreshToken: '',
        deviceId: deviceId,
        isLocalOnly: true,
      );
    }

    if (preferLocalOnly) {
      return await completeLocalRegistration();
    }

    // Intentar registro contra el puente local del PC; ante fallo de red, crear 100% local
    try {
      final chRes = await _api.requestRegisterChallenge(unameClean);
      final challengeId = chRes['challenge_id'] as String;
      final challengeNonce = chRes['challenge_nonce'] as String;

      final canonicalAccMsg =
          '$domainAccountRegister:$challengeId:$challengeNonce:$unameClean:$accPubHex:$deviceId:$devicePubHex';
      final accSigBytes = await signEd25519(accKeyPair, utf8.encode(canonicalAccMsg));
      final accSigHex = _bytesToHex(accSigBytes);

      final canonicalDevMsg = '$domainDevicePopLogin:$challengeId:$challengeNonce:$deviceId';
      final devSigHex = await _deviceIdentity.signUtf8(canonicalDevMsg);

      final regRes = await _api.register(
        username: unameClean,
        challengeId: challengeId,
        saltHex: saltHex,
        kdfParams: kdfParams,
        accountPubKeyHex: accPubHex,
        wrappedVekMasterJson: wrappedMasterJson,
        wrappedVekRecoveryJson: wrappedRecJson,
        recoveryPubKeyHex: recPubHex,
        deviceId: deviceId,
        deviceName: effectiveDeviceName,
        platform: 'android',
        devicePubKeyHex: devicePubHex,
        accountSignatureHex: accSigHex,
        deviceSignatureHex: devSigHex,
      );

      final usuarioId = regRes['usuario_id'] as String;
      final accessToken = regRes['access_token'] as String;
      final refreshToken = regRes['refresh_token'] as String;
      final refreshChallenge = regRes['refresh_challenge'] as String?;

      if (File(dbPath).existsSync()) {
        try {
          _vault?.close();
          _vault = null;
          File(dbPath).deleteSync();
        } catch (_) {}
      }

      _vault = await E2EELocalVaultService.initializeFromMetadata(
        dbPath: dbPath,
        usuarioId: usuarioId,
        deviceId: deviceId,
        saltHex: saltHex,
        kdfParams: kdfParams,
        wrappedVekMasterJson: wrappedMasterJson,
        wrappedVekRecoveryJson: wrappedRecJson,
        masterPassword: masterPassword,
        username: unameClean,
      );

      _username = unameClean;
      _usuarioId = usuarioId;
      _isOffline = false;
      await _tokenStorage.saveTokens(accessToken, refreshToken);

      return E2EERegisterResult(
        username: unameClean,
        usuarioId: usuarioId,
        recoveryKeyHex: recoveryKeyHex,
        accessToken: accessToken,
        refreshToken: refreshToken,
        refreshChallenge: refreshChallenge,
        deviceId: deviceId,
        isLocalOnly: false,
      );
    } catch (e) {
      if (_isNetworkError(e)) {
        return await completeLocalRegistration();
      }
      rethrow;
    }
  }

  // ========================================================================
  // 2. LOGIN E2EE (CHALLENGE-RESPONSE ED25519) + DETECCIÓN LEGADA / OFFLINE
  // ========================================================================

  Future<E2EELoginResult> login({
    required String username,
    required String masterPassword,
    bool allowLegacyDetection = true,
  }) async {
    final unameClean = username.trim().toLowerCase();

    // 1. Obtener identidad de dispositivo local
    await _deviceIdentity.ensureInitialized();
    final deviceId = await _deviceIdentity.getDeviceId();
    final devicePubHex = await _deviceIdentity.getDevicePublicKeyHex();
    final deviceName = await _deviceIdentity.getDeviceName();

    // 2. Intentar autenticación E2EE v2
    E2EEApiException? e2eeErr;
    try {
      final chRes = await _api.requestAuthChallenge(unameClean);
      final challengeId = chRes['challenge_id'] as String;
      final challengeNonce = chRes['challenge_nonce'] as String;
      final saltHex = chRes['salt'] as String;
      final kdfParams = (chRes['kdf_params'] as Map<String, dynamic>?) ?? {};

      final saltBytes = _hexToBytes(saltHex);
      final memCost = (kdfParams['memory_cost'] as num?)?.toInt() ?? 19456;
      final timeCost = (kdfParams['time_cost'] as num?)?.toInt() ?? 2;
      final parallelism = (kdfParams['parallelism'] as num?)?.toInt() ?? 1;

      final masterSecret = await deriveMasterSecret(
        masterPassword,
        saltBytes,
        memoryCost: memCost,
        timeCost: timeCost,
        parallelism: parallelism,
      );
      final derivedKeys = await deriveKeysFromMasterSecret(masterSecret);
      final accKeyPair = await deriveEd25519KeyPair(derivedKeys.authSeed);

      // Mensajes canónicos exactos
      final canonicalAccMsg =
          '$domainAccountAuth:$challengeId:$challengeNonce:$unameClean:$deviceId:$devicePubHex';
      final accSigBytes = await signEd25519(accKeyPair, utf8.encode(canonicalAccMsg));
      final accSigHex = _bytesToHex(accSigBytes);

      final canonicalDevMsg = '$domainDevicePopLogin:$challengeId:$challengeNonce:$deviceId';
      final devSigHex = await _deviceIdentity.signUtf8(canonicalDevMsg);

      final loginRes = await _api.login(
        username: unameClean,
        challengeId: challengeId,
        deviceId: deviceId,
        deviceName: deviceName,
        platform: 'android',
        devicePubKeyHex: devicePubHex,
        accountSignatureHex: accSigHex,
        deviceSignatureHex: devSigHex,
      );

      final finalUid = loginRes['usuario_id'] as String;
      final accToken = loginRes['access_token'] as String;
      final refToken = loginRes['refresh_token'] as String;
      final refChallenge = loginRes['refresh_challenge'] as String?;

      // Abrir o inicializar SQLite local descargando /api/v2/vault/metadata
      await _openOrInitLocalVault(
        username: unameClean,
        usuarioId: finalUid,
        deviceId: deviceId,
        masterPassword: masterPassword,
      );

      _username = unameClean;
      _usuarioId = finalUid;
      _isOffline = false;
      await _tokenStorage.saveTokens(accToken, refToken);

      // Sincronización inicial
      try {
        await sync();
      } catch (e) {
        debugPrint('[E2EE] Sincronización inicial diferida');
      }

      return E2EELoginResult(
        isE2EE: true,
        usuarioId: finalUid,
        username: unameClean,
        accessToken: accToken,
        refreshToken: refToken,
        refreshChallenge: refChallenge,
      );
    } on E2EEApiException catch (e) {
      e2eeErr = e;
      // Si el dispositivo está revocado, no caer a legado
      if (e.statusCode == 403 || e.code == 'DEVICE_REVOKED') {
        rethrow;
      }
    } catch (e) {
      if (_isNetworkError(e)) {
        // Intento de apertura offline si existe bóveda local para este usuario.
        // Si la contraseña maestra es incorrecta, `_tryOfflineUnlock` propaga
        // `AuthenticationFailedException` (jamás mensaje genérico de red).
        final offlineRes = await _tryOfflineUnlock(unameClean, masterPassword);
        if (offlineRes != null) return offlineRes;
        throw E2EEClientException(
          'No se encontró una bóveda local para "$unameClean". Crea una cuenta o importa un respaldo (.lockbox).',
          e,
        );
      }
      rethrow;
    }

    // 3. Si E2EE falló (p.ej. usuario todavía en formato legado), detectar cuenta legada
    if (allowLegacyDetection) {
      try {
        final legRes = await _api.loginLegacy(
          username: unameClean,
          masterPassword: masterPassword,
        );
        final legacyToken = legRes['access_token'] as String;
        String migStatus = 'LEGACY';
        try {
          final stRes = await _api.getMigrationStatus(legacyToken);
          migStatus = stRes['status']?.toString() ?? 'LEGACY';
        } catch (_) {}

        final uid = (legRes['id'] ?? legRes['usuario_id'] ?? unameClean).toString();
        return E2EELoginResult(
          isE2EE: false,
          isLegacy: true,
          usuarioId: uid,
          username: unameClean,
          legacyToken: legacyToken,
          migrationStatus: migStatus,
        );
      } on E2EEApiException catch (legErr) {
        // Si el backend dice explícitamente que la cuenta ya es E2EE activa (401/403), mostrar error claro
        if (legErr.statusCode == 403 || legErr.message.toLowerCase().contains('e2ee')) {
          throw E2EEClientException(
            'Contraseña maestra incorrecta para tu cuenta E2EE.',
            legErr,
          );
        }
        throw e2eeErr;
      }
    }

    throw e2eeErr;
  }

  /// Desbloquea una bóveda local existente sin contactar ningún servidor.
  /// Retorna `null` si no existe archivo SQLite local para [username].
  /// Propaga [AuthenticationFailedException] si la contraseña maestra es incorrecta.
  Future<E2EELoginResult?> tryLocalLogin({
    required String username,
    required String masterPassword,
  }) async {
    final unameClean = username.trim().toLowerCase();
    return await _tryOfflineUnlock(unameClean, masterPassword);
  }

  Future<E2EELoginResult?> _tryOfflineUnlock(String unameClean, String masterPassword) async {
    final dbPath = await resolveDbPath(unameClean);
    if (!File(dbPath).existsSync()) return null;
    try {
      _vault?.close();
      _vault = null;
      _vault = await E2EELocalVaultService.openVault(
        dbPath: dbPath,
        masterPassword: masterPassword,
        username: unameClean,
      );
      _username = unameClean;
      _usuarioId = _vault!.usuarioId;
      _isOffline = true;
      return E2EELoginResult(
        isE2EE: true,
        isOffline: true,
        usuarioId: _usuarioId!,
        username: unameClean,
      );
    } on AuthenticationFailedException {
      rethrow;
    } catch (_) {
      return null;
    }
  }

  /// Desbloqueo puramente offline de una bóveda local existente usando la contraseña maestra.
  Future<bool> unlockLocalVault({
    required String username,
    required String masterPassword,
  }) async {
    final unameClean = username.trim().toLowerCase();
    final dbPath = await resolveDbPath(unameClean);
    if (!File(dbPath).existsSync()) return false;
    try {
      _vault?.close();
      _vault = null;
      _vault = await E2EELocalVaultService.openVault(
        dbPath: dbPath,
        masterPassword: masterPassword,
        username: unameClean,
      );
      _username = unameClean;
      _usuarioId = _vault!.usuarioId;
      return true;
    } catch (e) {
      debugPrint('[E2EE] unlockLocalVault falló: ${e.runtimeType}');
      return false;
    }
  }

  /// Desbloqueo offline usando la VEK protegida en Android Keystore tras biometría exitosa.
  Future<bool> unlockLocalVaultWithVekHex({
    required String username,
    required String vekHex,
  }) async {
    final unameClean = username.trim().toLowerCase();
    final dbPath = await resolveDbPath(unameClean);
    if (!File(dbPath).existsSync()) return false;
    try {
      final vekBytes = _hexToBytes(vekHex);
      _vault?.close();
      _vault = null;
      _vault = await E2EELocalVaultService.openVaultWithVek(
        dbPath: dbPath,
        vek: vekBytes,
        username: unameClean,
      );
      _username = unameClean;
      _usuarioId = _vault!.usuarioId;
      return true;
    } catch (e) {
      debugPrint('[E2EE] unlockLocalVault falló: ${e.runtimeType}');
      return false;
    }
  }

  /// Lee las categorías personalizadas cifradas en `vault_meta`.
  Future<List<String>> getCustomCategories() async {
    final v = _vault;
    if (v == null || !v.isUnlocked) return [];
    return await v.getCustomCategories();
  }

  /// Guarda las categorías personalizadas cifradas con AES-256-GCM bajo la VEK.
  Future<void> saveCustomCategories(List<String> categories) async {
    final v = _vault;
    if (v == null || !v.isUnlocked) {
      throw E2EEClientException('Bóveda no disponible o bloqueada');
    }
    await v.saveCustomCategories(categories);
  }

  Future<void> _openOrInitLocalVault({
    required String username,
    required String usuarioId,
    required String deviceId,
    required String masterPassword,
    Map<String, dynamic>? prefetchedMetadata,
  }) async {
    final dbPath = await resolveDbPath(username);
    if (File(dbPath).existsSync()) {
      try {
        _vault?.close();
        _vault = await E2EELocalVaultService.openVault(
          dbPath: dbPath,
          masterPassword: masterPassword,
          username: username,
        );
        return;
      } catch (_) {
        // Metadatos rotados tras recuperación o archivo previo incompatible -> re-descargar
      }
    }

    final meta = prefetchedMetadata ?? await _api.getVaultMetadata();
    _vault?.close();
    _vault = await E2EELocalVaultService.initializeFromMetadata(
      dbPath: dbPath,
      usuarioId: usuarioId,
      deviceId: deviceId,
      saltHex: meta['salt'] as String,
      kdfParams: (meta['kdf_params'] as Map<String, dynamic>?) ?? {},
      wrappedVekMasterJson: meta['wrapped_vek_master'] as String,
      wrappedVekRecoveryJson: meta['wrapped_vek_recovery'] as String?,
      masterPassword: masterPassword,
      username: (meta['username'] as String?) ?? username,
    );
  }

  // ========================================================================
  // 3. ENROLAMIENTO EXPLÍCITO DE DISPOSITIVO ADICIONAL
  // ========================================================================

  Future<E2EELoginResult> enrollDevice({
    required String username,
    required String masterPassword,
    String? deviceName,
  }) async {
    final unameClean = username.trim().toLowerCase();
    await _deviceIdentity.ensureInitialized(defaultDeviceName: deviceName);
    final deviceId = await _deviceIdentity.getDeviceId();
    final devicePubHex = await _deviceIdentity.getDevicePublicKeyHex();
    final effectiveDeviceName = deviceName ?? await _deviceIdentity.getDeviceName();

    final chRes = await _api.requestAuthChallenge(unameClean);
    final challengeId = chRes['challenge_id'] as String;
    final challengeNonce = chRes['challenge_nonce'] as String;
    final saltHex = chRes['salt'] as String;
    final kdfParams = (chRes['kdf_params'] as Map<String, dynamic>?) ?? {};

    final saltBytes = _hexToBytes(saltHex);
    final masterSecret = await deriveMasterSecret(
      masterPassword,
      saltBytes,
      memoryCost: (kdfParams['memory_cost'] as num?)?.toInt() ?? 19456,
      timeCost: (kdfParams['time_cost'] as num?)?.toInt() ?? 2,
      parallelism: (kdfParams['parallelism'] as num?)?.toInt() ?? 1,
    );
    final derivedKeys = await deriveKeysFromMasterSecret(masterSecret);
    final accKeyPair = await deriveEd25519KeyPair(derivedKeys.authSeed);

    // DOMAIN_ACCOUNT_ENROLL:challenge_id:challenge_nonce:username:device_id:device_pub_key
    final canonicalEnrollMsg =
        '$domainAccountEnroll:$challengeId:$challengeNonce:$unameClean:$deviceId:$devicePubHex';
    final accSigBytes = await signEd25519(accKeyPair, utf8.encode(canonicalEnrollMsg));
    final accSigHex = _bytesToHex(accSigBytes);

    final canonicalDevMsg = '$domainDevicePopLogin:$challengeId:$challengeNonce:$deviceId';
    final devSigHex = await _deviceIdentity.signUtf8(canonicalDevMsg);

    final res = await _api.enrollDevice(
      username: unameClean,
      challengeId: challengeId,
      deviceId: deviceId,
      deviceName: effectiveDeviceName,
      platform: 'android',
      devicePubKeyHex: devicePubHex,
      accountSignatureHex: accSigHex,
      deviceSignatureHex: devSigHex,
    );

    final usuarioId = res['usuario_id'] as String;
    final accToken = res['access_token'] as String;
    final refToken = res['refresh_token'] as String;
    final refChallenge = res['refresh_challenge'] as String?;
    final vaultMeta = res['vault_metadata'] as Map<String, dynamic>?;

    await _openOrInitLocalVault(
      username: unameClean,
      usuarioId: usuarioId,
      deviceId: deviceId,
      masterPassword: masterPassword,
      prefetchedMetadata: vaultMeta,
    );

    _username = unameClean;
    _usuarioId = usuarioId;
    _isOffline = false;
    await _tokenStorage.saveTokens(accToken, refToken);

    try {
      await sync();
    } catch (_) {}

    return E2EELoginResult(
      isE2EE: true,
      usuarioId: usuarioId,
      username: unameClean,
      accessToken: accToken,
      refreshToken: refToken,
      refreshChallenge: refChallenge,
    );
  }

  // ========================================================================
  // 4. RECUPERACIÓN DE CUENTA CON RECOVERY KEY (LOCAL-FIRST + SERVIDOR OPCIONAL)
  // ========================================================================

  Future<E2EERecoverResult> _recoverLocalOnly({
    required String unameClean,
    required String recKeyClean,
    required String newMasterPassword,
  }) async {
    final dbPath = await resolveDbPath(unameClean);
    if (!File(dbPath).existsSync()) {
      throw E2EEClientException(
        'No se encontró una bóveda local para este usuario en este teléfono.',
      );
    }

    _vault?.close();
    _vault = null;
    try {
      _vault = await E2EELocalVaultService.recoverVaultLocally(
        dbPath: dbPath,
        username: unameClean,
        recoveryKeyHex: recKeyClean,
        newMasterPassword: newMasterPassword,
      );
    } on AuthenticationFailedException {
      throw E2EEClientException('Recovery Key incorrecta para esta bóveda.');
    } on VaultException catch (e) {
      throw E2EEClientException(e.message);
    }

    final finalUid = _vault!.usuarioId!;
    _username = unameClean;
    _usuarioId = finalUid;
    _isOffline = true;
    await _tokenStorage.saveTokens(E2EEApiService.offlineSessionMarker, '');

    return E2EERecoverResult(
      username: unameClean,
      usuarioId: finalUid,
      authVersion: 2,
      message: 'Bóveda local recuperada con éxito.',
      accessToken: E2EEApiService.offlineSessionMarker,
      refreshToken: '',
      isLocalOnly: true,
    );
  }

  Future<E2EERecoverResult> recoverAccount({
    required String username,
    required String recoveryKeyHex,
    required String newMasterPassword,
    bool autoLoginAfterRecovery = true,
    bool preferLocalOnly = false,
  }) async {
    final unameClean = username.trim().toLowerCase();
    final recKeyClean = recoveryKeyHex.trim().replaceAll(RegExp(r'[\s\-]'), '');
    if (recKeyClean.length != 64 || !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(recKeyClean)) {
      throw E2EEClientException('La Recovery Key debe tener 64 caracteres hexadecimales (32 bytes).');
    }

    if (preferLocalOnly) {
      return await _recoverLocalOnly(
        unameClean: unameClean,
        recKeyClean: recKeyClean,
        newMasterPassword: newMasterPassword,
      );
    }

    final recoveryKey = _hexToBytes(recKeyClean);

    // 1. Solicitar challenge de recuperación al puente PC; ante fallo de red, recuperar 100% local
    final Map<String, dynamic> chRes;
    try {
      chRes = await _api.requestRecoverChallenge(unameClean);
    } catch (e) {
      if (_isNetworkError(e)) {
        final dbPath = await resolveDbPath(unameClean);
        if (File(dbPath).existsSync()) {
          return await _recoverLocalOnly(
            unameClean: unameClean,
            recKeyClean: recKeyClean,
            newMasterPassword: newMasterPassword,
          );
        }
      }
      rethrow;
    }

    final challengeId = chRes['challenge_id'] as String;
    final challengeNonce = chRes['challenge_nonce'] as String;
    final wrappedVekRecoveryJson = chRes['wrapped_vek_recovery'] as String;

    // 2. Derivar RKEK y par Ed25519 de recuperación
    final rkek = await deriveRkekFromRecoveryKey(recoveryKey);
    final recKeyPair = await deriveRecoveryAuthKeyPair(recoveryKey);

    // 3. Desenvolver la misma VEK con RKEK
    final wrappedData = json.decode(wrappedVekRecoveryJson) as Map<String, dynamic>;
    final nonce = _hexToBytes(wrappedData['nonce'] as String);
    final ct = _hexToBytes(wrappedData['ciphertext'] as String);

    List<int>? vek;
    for (final cid in [unameClean, chRes['usuario_id'] as String? ?? '']) {
      if (cid.isEmpty) continue;
      try {
        vek = await unwrapVekRecovery(ct, nonce, rkek, cid);
        break;
      } catch (_) {}
    }
    if (vek == null) {
      throw E2EEClientException('Recovery Key incorrecta para esta bóveda.');
    }

    // 4. Derivar nuevos parámetros KDF y nueva clave de cuenta Ed25519
    final newSaltBytes = generateVek().sublist(0, 16);
    final newSaltHex = _bytesToHex(newSaltBytes);
    const newKdfParams = <String, dynamic>{
      'algorithm': 'argon2id',
      'memory_cost': 19456,
      'time_cost': 2,
      'parallelism': 1,
      'hash_len': 32,
    };

    final newMasterSecret = await deriveMasterSecret(
      newMasterPassword,
      newSaltBytes,
      profile: 'A',
    );
    final newDerived = await deriveKeysFromMasterSecret(newMasterSecret);
    final newAccKeyPair = await deriveEd25519KeyPair(newDerived.authSeed);
    final newAccPubBytes = await getEd25519PublicKeyBytes(newAccKeyPair);
    final newAccPubHex = _bytesToHex(newAccPubBytes);

    // Re-envolver la MISMA VEK bajo la nueva KEK
    final newWMaster = await wrapVekMaster(vek, newDerived.kek, unameClean);
    final newWrappedMasterJson = json.encode({
      'nonce': _bytesToHex(newWMaster.nonce),
      'ciphertext': _bytesToHex(newWMaster.ciphertext),
    });

    // 5. Firmar mensaje canónico exacto de recuperación (auth_service.py)
    final canonicalRecMsg =
        '$domainAccountRecover:$challengeId:$challengeNonce:$unameClean:'
        '${newAccPubHex.toLowerCase()}:$newSaltHex:${newWrappedMasterJson.trim()}';
    final recSigBytes = await signEd25519(recKeyPair, utf8.encode(canonicalRecMsg));
    final recSigHex = _bytesToHex(recSigBytes);

    // 6. Enviar recuperación atómica al servidor
    final recRes = await _api.recoverAccount(
      username: unameClean,
      challengeId: challengeId,
      newAccountPubKeyHex: newAccPubHex,
      newSaltHex: newSaltHex,
      newKdfParams: newKdfParams,
      newWrappedVekMasterJson: newWrappedMasterJson,
      recoverySignatureHex: recSigHex,
    );

    final finalUid = recRes['usuario_id'] as String;
    final authVersion = (recRes['auth_version'] as num?)?.toInt() ?? 2;
    final msg = recRes['message']?.toString() ?? 'Cuenta recuperada con éxito.';

    // Eliminar archivo local obsoleto para re-inicializar con el nuevo wrapped_vek_master
    final dbPath = await resolveDbPath(unameClean);
    if (File(dbPath).existsSync()) {
      try {
        _vault?.close();
        _vault = null;
        File(dbPath).deleteSync();
      } catch (_) {}
    }

    String? accessToken;
    String? refreshToken;
    if (autoLoginAfterRecovery) {
      final loginRes = await login(
        username: unameClean,
        masterPassword: newMasterPassword,
        allowLegacyDetection: false,
      );
      accessToken = loginRes.accessToken;
      refreshToken = loginRes.refreshToken;
    }

    return E2EERecoverResult(
      username: unameClean,
      usuarioId: finalUid,
      authVersion: authVersion,
      message: msg,
      accessToken: accessToken,
      refreshToken: refreshToken,
      isLocalOnly: false,
    );
  }

  /// Comprueba en modo 100% solo lectura si [recoveryKeyHex] corresponde a
  /// la bóveda local actualmente desbloqueada.
  Future<bool> verifyRecoveryKey(String recoveryKeyHex) async {
    final v = _vault;
    if (v == null || !v.isUnlocked) {
      throw E2EEClientException(
        'La bóveda debe estar desbloqueada para verificar la Recovery Key.',
      );
    }
    return await v.verifyRecoveryKey(recoveryKeyHex);
  }

  // ========================================================================
  // 5. MIGRACIÓN DE CUENTA LEGADA A E2EE
  // ========================================================================

  Future<MigrationResult> migrateLegacyAccount({
    required String username,
    required String legacyPassword,
    String? newMasterPassword,
    void Function(String step, int progress)? onProgress,
  }) async {
    final result = await _migrationService.migrate(
      username: username,
      legacyPassword: legacyPassword,
      newMasterPassword: newMasterPassword,
      onProgress: onProgress,
    );

    final newPwd = newMasterPassword ?? legacyPassword;
    final dbPath = await resolveDbPath(result.username);
    if (File(dbPath).existsSync()) {
      try {
        _vault?.close();
        File(dbPath).deleteSync();
      } catch (_) {}
    }

    // Inicializar bóveda local SQLite con los metadatos E2EE recién activados
    _vault = await E2EELocalVaultService.initializeFromMetadata(
      dbPath: dbPath,
      usuarioId: result.usuarioId,
      deviceId: result.deviceId,
      saltHex: result.saltHex,
      kdfParams: result.kdfParams,
      wrappedVekMasterJson: result.wrappedVekMasterJson,
      wrappedVekRecoveryJson: result.wrappedVekRecoveryJson,
      masterPassword: newPwd,
      username: result.username,
    );

    _username = result.username;
    _usuarioId = result.usuarioId;
    _isOffline = false;
    await _tokenStorage.saveTokens(result.accessToken, result.refreshToken);

    // PULL para descargar todas las credenciales migradas del servidor a SQLite local
    await sync();

    return result;
  }

  // ========================================================================
  // 6. SINCRONIZACIÓN BI-DIRECCIONAL (PULL + PUSH CON CAS Y DELTAS)
  // ========================================================================

  Future<SyncSummary> sync() async {
    final v = _vault;
    if (v == null || !v.isUnlocked) {
      return SyncSummary(synced: false, error: 'Bóveda no disponible o bloqueada');
    }

    // Si la sesión actual es puramente local (sin JWT del puente PC),
    // comprobar si el PC está encendido antes de pedir contraseña de vinculación.
    if (_api.accessToken == null || _api.accessToken!.isEmpty) {
      final alive = await _api.checkBridgeHealth();
      if (!alive) {
        _isOffline = true;
        return SyncSummary(synced: false, error: 'Sin conexión');
      }
      return SyncSummary(
        synced: false,
        requiresMasterPasswordForPairing: true,
        error: 'Se requiere vincular con tu PC',
      );
    }

    int pulledCount = 0;
    int pushedCount = 0;
    int conflictCount = 0;

    // --- FASE 1: PULL (bucle paginado mientras has_more == true) ---
    try {
      bool hasMore = true;
      while (hasMore) {
        final afterSeq = v.getLastServerSeq();
        final pullRes = await _api.syncPull(afterSeq: afterSeq, limit: 100);
        final changes = (pullRes['changes'] as List<dynamic>?) ?? [];
        final nextSeq = (pullRes['next_seq'] as num?)?.toInt() ?? afterSeq;

        for (final ch in changes) {
          final map = ch as Map<String, dynamic>;
          v.applyRemoteItem(
            itemId: map['item_id'] as String,
            version: (map['version'] as num).toInt(),
            nonce: map['nonce'] as String,
            ciphertext: map['ciphertext'] as String,
            deletedAt: map['deleted_at'] as String?,
            serverSeq: (map['server_seq'] as num).toInt(),
            updatedAt: (map['created_at'] ?? map['updated_at']) as String?,
          );
          pulledCount++;
        }

        v.setLastServerSeq(nextSeq);
        hasMore = (pullRes['has_more'] == true) && changes.isNotEmpty;
      }
      _isOffline = false;
    } on E2EEApiException catch (e) {
      if (e.statusCode == 401) {
        return SyncSummary(
          synced: false,
          requiresMasterPasswordForPairing: true,
          error: 'Sesión con el PC expirada o no vinculada',
        );
      }
      rethrow;
    } catch (e) {
      if (_isNetworkError(e)) {
        _isOffline = true;
        return SyncSummary(synced: false, error: 'Sin conexión');
      }
      rethrow;
    }

    // --- FASE 2: PUSH ---
    final pending = v.getPendingMutations();
    if (pending.isNotEmpty) {
      final mutations = pending.map((p) {
        return {
          'client_mutation_id': p['last_mutation_id'] as String,
          'item_id': p['id'] as String,
          'base_version': (p['base_version'] as num).toInt(),
          'version': (p['version'] as num).toInt(),
          'nonce': p['nonce'] as String,
          'ciphertext': p['ciphertext'] as String,
          'deleted_at': p['deleted_at'],
          'schema_version': (p['schema_version'] as num?)?.toInt() ?? 1,
        };
      }).toList();

      try {
        final pushRes = await _api.syncPush(mutations);
        final results = (pushRes['results'] as List<dynamic>?) ?? [];

        for (final r in results) {
          final rmap = r as Map<String, dynamic>;
          final status = rmap['status'] as String?;
          final itemId = rmap['item_id'] as String?;
          final serverSeq = (rmap['server_seq'] as num?)?.toInt() ?? 0;
          final version = (rmap['version'] as num?)?.toInt() ?? 1;

          if (status == 'APPLIED' || status == 'IDEMPOTENT') {
            if (itemId != null) {
              v.markSynced(itemId, serverSeq, version);
              pushedCount++;
            }
          } else if (status == 'CONFLICT') {
            conflictCount++;
          }
        }
        _isOffline = false;
      } on E2EEApiException catch (e) {
        if (e.statusCode == 401) {
          return SyncSummary(
            synced: false,
            requiresMasterPasswordForPairing: true,
            error: 'Sesión con el PC expirada o no vinculada',
          );
        }
        rethrow;
      } catch (e) {
        if (_isNetworkError(e)) {
          _isOffline = true;
          return SyncSummary(
            synced: false,
            pulledCount: pulledCount,
            pushedCount: pushedCount,
            conflictCount: conflictCount,
            error: 'Sin conexión durante envío de cambios',
          );
        }
        rethrow;
      }
    }

    // --- FASE 3: Sincronización cifrada de categorías personalizadas ---
    try {
      await _syncEncryptedCustomCategories(v);
    } catch (_) {
      // No bloquear la sincronización de credenciales si el puente no soporta aún categorías
    }

    return SyncSummary(
      synced: true,
      pulledCount: pulledCount,
      pushedCount: pushedCount,
      conflictCount: conflictCount,
    );
  }

  Future<void> _syncEncryptedCustomCategories(E2EELocalVaultService v) async {
    final localCats = await v.getCustomCategories();
    final remoteBlob = await _api.getEncryptedCustomCategories();
    List<String> remoteCats = [];
    if (remoteBlob != null) {
      remoteCats = await v.decryptCustomCategoriesBlob(remoteBlob);
    }

    final merged = <String>[];
    final seen = <String>{};
    for (final raw in [...localCats, ...remoteCats]) {
      final clean = raw.trim();
      if (clean.isNotEmpty && seen.add(clean.toLowerCase())) {
        merged.add(clean);
      }
    }

    final localSet = localCats.map((e) => e.trim().toLowerCase()).toSet();
    final remoteSet = remoteCats.map((e) => e.trim().toLowerCase()).toSet();
    final mergedSet = merged.map((e) => e.trim().toLowerCase()).toSet();

    if (!setEquals(localSet, mergedSet)) {
      await v.saveCustomCategories(merged);
    }
    final rawLocalBlob = v.getRawEncryptedCustomCategoriesBlob();
    if (rawLocalBlob != null && (!setEquals(remoteSet, mergedSet) || remoteBlob == null)) {
      final map = json.decode(rawLocalBlob) as Map<String, dynamic>;
      await _api.putEncryptedCustomCategories(
        nonce: map['nonce'] as String,
        ciphertext: map['ciphertext'] as String,
      );
    }
  }

  /// Vincula una bóveda local del teléfono con el puente local de Lockbox PC
  /// conservando exactamente el mismo `usuario_id` (y por tanto los mismos AAD)
  /// para que todas las contraseñas ya guardadas se descifren en Windows al instante.
  Future<SyncSummary> pairWithPcAndSync({
    required String masterPassword,
    String? deviceName,
  }) async {
    final v = _vault;
    if (v == null || !v.isUnlocked) {
      throw E2EEClientException('La bóveda debe estar desbloqueada para vincular con tu PC.');
    }

    final ctx = v.getLocalAuthBootstrapContext();
    final localUid = (ctx['usuario_id'] as String).trim().toLowerCase();
    final unameClean = ((ctx['username'] as String?) ?? _username ?? '')
        .trim()
        .toLowerCase();
    if (unameClean.isEmpty) {
      throw E2EEClientException('No se pudo determinar el usuario de la bóveda local.');
    }

    final saltHex = ctx['kdf_salt'] as String;
    final memCost = (ctx['kdf_memory_kb'] as num).toInt();
    final timeCost = (ctx['kdf_iterations'] as num).toInt();
    final parallelism = (ctx['kdf_parallelism'] as num).toInt();
    final wrappedMasterJson = ctx['wrapped_vek_master'] as String;
    final wrappedRecoveryJson = (ctx['wrapped_vek_recovery'] as String?) ?? '';
    final recoveryPubKeyHex = ctx['recovery_pub_key'] as String?;

    // 1. Verificar localmente que masterPassword desenvuelve nuestra VEK abierta
    final saltBytes = _hexToBytes(saltHex);
    final masterSecret = await deriveMasterSecret(
      masterPassword,
      saltBytes,
      memoryCost: memCost,
      timeCost: timeCost,
      parallelism: parallelism,
    );
    final derivedKeys = await deriveKeysFromMasterSecret(masterSecret);
    final wrappedData = json.decode(wrappedMasterJson) as Map<String, dynamic>;
    final mNonce = _hexToBytes(wrappedData['nonce'] as String);
    final mCt = _hexToBytes(wrappedData['ciphertext'] as String);

    List<int>? verifiedVek;
    for (final cid in [unameClean, localUid]) {
      if (cid.isEmpty) continue;
      try {
        verifiedVek = await unwrapVekMaster(mCt, mNonce, derivedKeys.kek, cid);
        break;
      } catch (_) {}
    }
    if (verifiedVek == null ||
        v.vek == null ||
        _bytesToHex(verifiedVek) != _bytesToHex(v.vek!)) {
      throw AuthenticationFailedException('Contraseña maestra incorrecta.');
    }

    final accKeyPair = await deriveEd25519KeyPair(derivedKeys.authSeed);
    final accPubHex = _bytesToHex(await getEd25519PublicKeyBytes(accKeyPair));

    await _deviceIdentity.ensureInitialized(defaultDeviceName: deviceName);
    final deviceId = await _deviceIdentity.getDeviceId();
    final devicePubHex = await _deviceIdentity.getDevicePublicKeyHex();
    final effectiveDeviceName = deviceName ?? await _deviceIdentity.getDeviceName();

    // 2. Comprobar si la cuenta ya existe en el puente del PC o registrarla conservando localUid
    bool alreadyExistsOnPc = false;
    try {
      final chRes = await _api.requestRegisterChallenge(unameClean);
      final challengeId = chRes['challenge_id'] as String;
      final challengeNonce = chRes['challenge_nonce'] as String;

      final canonicalAccMsg =
          '$domainAccountRegister:$challengeId:$challengeNonce:$unameClean:$accPubHex:$deviceId:$devicePubHex';
      final accSigHex = _bytesToHex(
        await signEd25519(accKeyPair, utf8.encode(canonicalAccMsg)),
      );
      final canonicalDevMsg =
          '$domainDevicePopLogin:$challengeId:$challengeNonce:$deviceId';
      final devSigHex = await _deviceIdentity.signUtf8(canonicalDevMsg);

      final regRes = await _api.register(
        username: unameClean,
        challengeId: challengeId,
        saltHex: saltHex,
        kdfParams: {
          'algorithm': 'argon2id',
          'memory_cost': memCost,
          'time_cost': timeCost,
          'parallelism': parallelism,
          'hash_len': 32,
        },
        accountPubKeyHex: accPubHex,
        wrappedVekMasterJson: wrappedMasterJson,
        wrappedVekRecoveryJson: wrappedRecoveryJson,
        recoveryPubKeyHex: recoveryPubKeyHex,
        usuarioId: localUid,
        deviceId: deviceId,
        deviceName: effectiveDeviceName,
        platform: 'android',
        devicePubKeyHex: devicePubHex,
        accountSignatureHex: accSigHex,
        deviceSignatureHex: devSigHex,
      );

      final accToken = regRes['access_token'] as String;
      final refToken = regRes['refresh_token'] as String;
      v.setMetaFlag(E2EELocalVaultService.metaNeedsPcBootstrapKey, '0');
      await _tokenStorage.saveTokens(accToken, refToken);
      _isOffline = false;
    } on E2EEApiException catch (e) {
      if (e.statusCode == 409 || e.code == 'USERNAME_ALREADY_EXISTS') {
        alreadyExistsOnPc = true;
      } else {
        rethrow;
      }
    }

    if (alreadyExistsOnPc) {
      // Autenticar o enrolar contra la cuenta existente en el PC verificando que sea la MISMA VEK
      final chRes = await _api.requestAuthChallenge(unameClean);
      final challengeId = chRes['challenge_id'] as String;
      final challengeNonce = chRes['challenge_nonce'] as String;
      final pcSaltHex = chRes['salt'] as String;
      final pcKdf = (chRes['kdf_params'] as Map<String, dynamic>?) ?? {};

      final pcMasterSecret = await deriveMasterSecret(
        masterPassword,
        _hexToBytes(pcSaltHex),
        memoryCost: (pcKdf['memory_cost'] as num?)?.toInt() ?? 19456,
        timeCost: (pcKdf['time_cost'] as num?)?.toInt() ?? 2,
        parallelism: (pcKdf['parallelism'] as num?)?.toInt() ?? 1,
      );
      final pcDerived = await deriveKeysFromMasterSecret(pcMasterSecret);
      final pcAccKeyPair = await deriveEd25519KeyPair(pcDerived.authSeed);

      final canonicalAccMsg =
          '$domainAccountAuth:$challengeId:$challengeNonce:$unameClean:$deviceId:$devicePubHex';
      final accSigHex = _bytesToHex(
        await signEd25519(pcAccKeyPair, utf8.encode(canonicalAccMsg)),
      );
      final canonicalDevMsg =
          '$domainDevicePopLogin:$challengeId:$challengeNonce:$deviceId';
      final devSigHex = await _deviceIdentity.signUtf8(canonicalDevMsg);

      final loginRes = await _api.login(
        username: unameClean,
        challengeId: challengeId,
        deviceId: deviceId,
        deviceName: effectiveDeviceName,
        platform: 'android',
        devicePubKeyHex: devicePubHex,
        accountSignatureHex: accSigHex,
        deviceSignatureHex: devSigHex,
      );

      // Comprobar que la bóveda del PC comparte la misma VEK (no mezclar dos bóvedas distintas)
      final pcMeta = await _api.getVaultMetadata();
      final pcWrapped =
          json.decode(pcMeta['wrapped_vek_master'] as String) as Map<String, dynamic>;
      List<int>? pcVek;
      for (final cid in [unameClean, (pcMeta['usuario_id'] as String?) ?? '']) {
        if (cid.isEmpty) continue;
        try {
          pcVek = await unwrapVekMaster(
            _hexToBytes(pcWrapped['ciphertext'] as String),
            _hexToBytes(pcWrapped['nonce'] as String),
            pcDerived.kek,
            cid,
          );
          break;
        } catch (_) {}
      }
      if (pcVek == null || _bytesToHex(pcVek) != _bytesToHex(v.vek!)) {
        _api.clearTokens();
        throw E2EEClientException(
          'El usuario "$unameClean" ya existe en tu PC con una bóveda distinta. '
          'Para evitar mezclar datos, usa un respaldo .lockbox o inicia sesión con la cuenta del PC.',
        );
      }

      v.setMetaFlag(E2EELocalVaultService.metaNeedsPcBootstrapKey, '0');
      await _tokenStorage.saveTokens(
        loginRes['access_token'] as String,
        loginRes['refresh_token'] as String,
      );
      _isOffline = false;
    }

    return await sync();
  }

  // ========================================================================
  // 7. GESTIÓN DE DISPOSITIVOS
  // ========================================================================

  Future<List<Map<String, dynamic>>> listDevices() async {
    final res = await _api.listDevices();
    final raw = (res['devices'] as List<dynamic>?) ?? [];
    return raw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  Future<Map<String, dynamic>> revokeDevice(String deviceId) async {
    return await _api.revokeDevice(deviceId);
  }

  // ========================================================================
  // 8. OPERACIONES CRUD EN BÓVEDA
  // ========================================================================

  Future<List<Credential>> getCredentials() async {
    final v = _vault;
    if (v == null || !v.isUnlocked) return [];

    final rawList = await v.listCredentials(includeDeleted: false);
    return rawList
        .map((r) => Credential(
              id: r['id'] as String,
              sitioWeb: r['sitio_web'] as String? ?? '',
              loginUser: r['login_user'] as String? ?? '',
              password: r['password'] as String? ?? '',
              categoria: r['categoria'] as String?,
              notas: r['notas'] as String?,
            ))
        .toList();
  }

  Future<List<Credential>> searchCredentials(String query) async {
    final v = _vault;
    if (v == null || !v.isUnlocked) return [];

    final rawList = await v.searchCredentials(query, includeDeleted: false);
    return rawList
        .map((r) => Credential(
              id: r['id'] as String,
              sitioWeb: r['sitio_web'] as String? ?? '',
              loginUser: r['login_user'] as String? ?? '',
              password: r['password'] as String? ?? '',
              categoria: r['categoria'] as String?,
              notas: r['notas'] as String?,
            ))
        .toList();
  }

  Future<String> addCredential({
    required String sitioWeb,
    required String loginUser,
    required String password,
    String? categoria,
    String? notas,
    String? itemId,
    bool syncAfter = true,
  }) async {
    final v = _vault;
    if (v == null || !v.isUnlocked) {
      throw E2EEClientException('Bóveda no disponible o bloqueada');
    }

    final id = await v.addCredential(
      sitioWeb: sitioWeb,
      loginUser: loginUser,
      password: password,
      categoria: categoria ?? '',
      notas: notas ?? '',
      itemId: itemId,
    );

    if (syncAfter) {
      try {
        await sync();
      } catch (_) {
        _isOffline = true;
      }
    }

    return id;
  }

  Future<void> updateCredential({
    required String id,
    String? sitioWeb,
    String? loginUser,
    String? password,
    String? categoria,
    String? notas,
    bool syncAfter = true,
  }) async {
    final v = _vault;
    if (v == null || !v.isUnlocked) {
      throw E2EEClientException('Bóveda no disponible o bloqueada');
    }

    await v.updateCredential(
      id,
      sitioWeb: sitioWeb,
      loginUser: loginUser,
      password: password,
      categoria: categoria,
      notas: notas,
    );

    if (syncAfter) {
      try {
        await sync();
      } catch (_) {
        _isOffline = true;
      }
    }
  }

  Future<void> deleteCredential(
    String id, {
    bool syncAfter = true,
  }) async {
    final v = _vault;
    if (v == null || !v.isUnlocked) {
      throw E2EEClientException('Bóveda no disponible o bloqueada');
    }

    await v.deleteCredential(id);

    if (syncAfter) {
      try {
        await sync();
      } catch (_) {
        _isOffline = true;
      }
    }
  }

  int get pendingMutationCount => _vault?.getPendingMutations().length ?? 0;

  void lock() {
    _vault?.lock();
  }

  void close() {
    _vault?.close();
    _vault = null;
    _api.clearTokens();
    _username = null;
    _usuarioId = null;
    _isOffline = false;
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
