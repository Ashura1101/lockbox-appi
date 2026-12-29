/// LOCKBOX E2EE LOCAL VAULT SERVICE (DART / FLUTTER)
/// Módulo de almacenamiento local cifrado SQLite para arquitectura Zero-Knowledge E2EE en Android.
///
/// Principios de seguridad:
/// - 0 campos sensibles en plano en columnas de SQLite (sitio_web, usuario, password, notas, categoria van cifrados).
/// - Cifrado autenticado AES-256-GCM con VEK (Vault Encryption Key).
/// - AAD canónico de registro: `lockbox:item:v1:{usuario_id}:{item_id}:{version}`.
/// - Manejo transaccional ACID y seguimiento de mutaciones locales (SYNCED, DIRTY_CREATE, DIRTY_UPDATE, DIRTY_DELETE).
library e2ee_local_vault_service;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../core/crypto/crypto_e2ee.dart';

// ============================================================================
// EXCEPCIONES
// ============================================================================

class VaultException implements Exception {
  final String message;
  VaultException(this.message);
  @override
  String toString() => 'VaultException: $message';
}

class VaultLockedException extends VaultException {
  VaultLockedException(super.message);
}

class AuthenticationFailedException extends VaultException {
  AuthenticationFailedException(super.message);
}

class ItemNotFoundException extends VaultException {
  ItemNotFoundException(super.message);
}

class VaultIntegrityException extends VaultException {
  VaultIntegrityException(super.message);
}

// ============================================================================
// HELPERS
// ============================================================================

const _uuid = Uuid();
final _secureRandom = Random.secure();

String _bytesToHex(List<int> bytes) {
  final sb = StringBuffer();
  for (final b in bytes) {
    sb.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return sb.toString();
}

Uint8List _hexToBytes(String hex) {
  final clean = hex.replaceAll(' ', '').trim();
  final len = clean.length;
  final result = Uint8List(len ~/ 2);
  for (int i = 0; i < len; i += 2) {
    result[i ~/ 2] = int.parse(clean.substring(i, i + 2), radix: 16);
  }
  return result;
}

List<int> _generateRandomBytes(int length) {
  final bytes = Uint8List(length);
  for (int i = 0; i < length; i++) {
    bytes[i] = _secureRandom.nextInt(256);
  }
  return bytes;
}

void _ensureSqliteInitialized() {
  if (Platform.isWindows) {
    try {
      DynamicLibrary.open('sqlite3.dll');
    } catch (_) {
      try {
        DynamicLibrary.open(
          r'C:\Users\yefer\AppData\Local\Programs\Python\Python311\DLLs\sqlite3.dll',
        );
      } catch (_) {}
    }
  } else if (Platform.isAndroid) {
    try {
      DynamicLibrary.open('libsqlite3.so');
    } catch (_) {}
  }
}

String _utcNowIso() {
  return DateTime.now().toUtc().toIso8601String();
}

Future<Map<String, Object?>> _decryptRowsBatchIsolate(
  List<Map<String, Object?>> rawRows,
  Uint8List vekBytes,
  List<String> uidCandidates,
) async {
  final items = <Map<String, dynamic>>[];
  final repairs = <Map<String, Object>>[];

  for (final row in rawRows) {
    final itemId = row['id'] as String;
    final version = row['version'] as int;
    final nonce = _hexToBytes(row['nonce'] as String);
    final ciphertext = _hexToBytes(row['ciphertext'] as String);

    Map<String, String>? decrypted;
    AuthenticationException? lastErr;

    for (final uid in uidCandidates) {
      try {
        decrypted = await decryptVaultRecord(
          ciphertext,
          nonce,
          vekBytes,
          uid,
          itemId,
          version,
        );
        break;
      } on AuthenticationException catch (e) {
        lastErr = e;
      }
    }

    int effectiveVersion = version;
    if (decrypted == null) {
      for (int vCand = 1; vCand <= 64; vCand++) {
        if (vCand == version) continue;
        for (final uid in uidCandidates) {
          try {
            decrypted = await decryptVaultRecord(
              ciphertext,
              nonce,
              vekBytes,
              uid,
              itemId,
              vCand,
            );
            effectiveVersion = vCand;
            repairs.add({'id': itemId, 'version': vCand});
            break;
          } on AuthenticationException {
            continue;
          }
        }
        if (decrypted != null) break;
      }
    }

    if (decrypted == null) {
      return {
        'error':
            'Corrupción en registro $itemId: ${lastErr ?? AuthenticationException('Fallo de autenticación AES-GCM')}',
      };
    }

    final syncStatus = row['sync_status'] as String;
    final baseVersion = (syncStatus == 'SYNCED' && effectiveVersion != version)
        ? effectiveVersion
        : row['base_version'] as int;

    items.add({
      'id': itemId,
      'usuario_id': row['usuario_id'] as String,
      'version': effectiveVersion,
      'base_version': baseVersion,
      'sync_status': syncStatus,
      'last_mutation_id': row['last_mutation_id'] as String,
      'server_seq': row['server_seq'] as int,
      'updated_at': row['updated_at'] as String,
      'deleted_at': row['deleted_at'] as String?,
      ...decrypted,
    });
  }

  return {'items': items, 'repairs': repairs};
}

// ============================================================================
// RESULTADOS ESTRUCTURADOS
// ============================================================================

class VaultInitResult {
  final E2EELocalVaultService vault;
  final List<int> recoveryKey;

  VaultInitResult({required this.vault, required this.recoveryKey});
}

// ============================================================================
// CLASE PRINCIPAL: E2EELocalVaultService
// ============================================================================

class E2EELocalVaultService {
  final String _dbPath;
  final Database _db;
  bool _isUnlocked = false;
  bool _isClosed = false;
  List<int>? _vek;
  String? _usuarioId;
  String? _username;
  String? _deviceId;
  Map<String, dynamic>? _kdfParams;

  E2EELocalVaultService._(this._dbPath, this._db);

  bool get isUnlocked => _isUnlocked;
  String? get usuarioId => _usuarioId;
  String? get username => _username;
  String? get deviceId => _deviceId;
  String get dbPath => _dbPath;
  List<int>? get vek => _vek;
  Map<String, dynamic>? get kdfParams => _kdfParams;

  // ========================================================================
  // ESQUEMA SQLITE (Compatible 1:1 con Python LocalVault)
  // ========================================================================

  static void _createSchema(Database db) {
    db.execute('''
      CREATE TABLE IF NOT EXISTS local_user_context (
          usuario_id TEXT PRIMARY KEY,
          kdf_type TEXT NOT NULL,
          kdf_salt TEXT NOT NULL,
          kdf_memory_kb INTEGER NOT NULL,
          kdf_iterations INTEGER NOT NULL,
          kdf_parallelism INTEGER NOT NULL,
          wrapped_vek_master TEXT NOT NULL,
          wrapped_vek_recovery TEXT,
          last_server_seq INTEGER DEFAULT 0,
          device_id TEXT NOT NULL,
          username TEXT,
          recovery_pub_key TEXT
      );

      CREATE TABLE IF NOT EXISTS local_vault_items (
          id TEXT PRIMARY KEY,
          usuario_id TEXT NOT NULL,
          schema_version INTEGER DEFAULT 1,
          version INTEGER DEFAULT 1,
          base_version INTEGER DEFAULT 0,
          nonce TEXT NOT NULL,
          ciphertext TEXT NOT NULL,
          deleted_at TEXT,
          sync_status TEXT NOT NULL,
          last_mutation_id TEXT NOT NULL,
          server_seq INTEGER DEFAULT 0,
          updated_at TEXT NOT NULL
      );

      CREATE INDEX IF NOT EXISTS idx_vault_items_user ON local_vault_items(usuario_id);
      CREATE INDEX IF NOT EXISTS idx_vault_items_sync ON local_vault_items(sync_status);

      CREATE TABLE IF NOT EXISTS vault_meta (
          key TEXT PRIMARY KEY,
          value TEXT NOT NULL
      );
    ''');

    // Migración no destructiva: agregar columnas username / recovery_pub_key si faltaran
    final cols = db.select('PRAGMA table_info(local_user_context)');
    final hasUsername = cols.any((r) => r['name'] == 'username');
    if (!hasUsername) {
      db.execute('ALTER TABLE local_user_context ADD COLUMN username TEXT;');
    }
    final hasRecPub = cols.any((r) => r['name'] == 'recovery_pub_key');
    if (!hasRecPub) {
      db.execute('ALTER TABLE local_user_context ADD COLUMN recovery_pub_key TEXT;');
    }
  }

  // ========================================================================
  // INICIALIZACIÓN NUEVA BÓVEDA
  // ========================================================================

  static Future<VaultInitResult> initializeNewVault({
    required String dbPath,
    required String usuarioId,
    required String masterPassword,
    required String deviceId,
    String kdfProfile = 'A',
    List<int>? recoveryKey,
    String? username,
  }) async {
    _ensureSqliteInitialized();

    final cleanUid = usuarioId.trim().toLowerCase();
    final unameClean = username?.trim().toLowerCase();
    if (cleanUid.isEmpty) throw VaultException('usuarioId no puede ser vacío');
    if (masterPassword.isEmpty) throw VaultException('masterPassword no puede ser vacía');
    if (deviceId.isEmpty) throw VaultException('deviceId no puede ser vacío');

    Argon2Profile profile = (kdfProfile == 'B') ? argon2ProfileB : argon2ProfileA;

    final salt = _generateRandomBytes(16);
    final masterSecret = await deriveMasterSecret(
      masterPassword,
      salt,
      profile: kdfProfile,
    );
    final derivedKeys = await deriveKeysFromMasterSecret(masterSecret);

    final vek = generateVek();

    final wrappedMaster = await wrapVekMaster(vek, derivedKeys.kek, cleanUid);
    final wrappedMasterJson = json.encode({
      'nonce': _bytesToHex(wrappedMaster.nonce),
      'ciphertext': _bytesToHex(wrappedMaster.ciphertext),
    });

    final actualRecoveryKey = recoveryKey ?? generateRecoveryKey();
    final rkek = await deriveRkekFromRecoveryKey(actualRecoveryKey);
    final wrappedRec = await wrapVekRecovery(vek, rkek, cleanUid);
    final wrappedRecJson = json.encode({
      'nonce': _bytesToHex(wrappedRec.nonce),
      'ciphertext': _bytesToHex(wrappedRec.ciphertext),
    });

    final db = sqlite3.open(dbPath);
    _createSchema(db);

    db.execute(
      '''
      INSERT OR REPLACE INTO local_user_context (
          usuario_id, kdf_type, kdf_salt, kdf_memory_kb,
          kdf_iterations, kdf_parallelism, wrapped_vek_master,
          wrapped_vek_recovery, last_server_seq, device_id, username
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?)
      ''',
      [
        cleanUid,
        'Argon2id',
        _bytesToHex(salt),
        profile.memoryCost,
        profile.timeCost,
        profile.parallelism,
        wrappedMasterJson,
        wrappedRecJson,
        deviceId,
        unameClean,
      ],
    );

    final vault = E2EELocalVaultService._(dbPath, db);
    vault._isUnlocked = true;
    vault._vek = vek;
    vault._usuarioId = cleanUid;
    vault._username = unameClean;
    vault._deviceId = deviceId;
    vault._kdfParams = {
      'type': 'Argon2id',
      'salt': salt,
      'memoryCost': profile.memoryCost,
      'timeCost': profile.timeCost,
      'parallelism': profile.parallelism,
    };

    return VaultInitResult(vault: vault, recoveryKey: actualRecoveryKey);
  }

  // ========================================================================
  // INICIALIZACIÓN DESDE METADATOS REMOTOS (REGISTRO / LOGIN / ENROLAMIENTO)
  // ========================================================================

  static Future<E2EELocalVaultService> initializeFromMetadata({
    required String dbPath,
    required String usuarioId,
    required String deviceId,
    required String saltHex,
    required Map<String, dynamic> kdfParams,
    required String wrappedVekMasterJson,
    String? wrappedVekRecoveryJson,
    required String masterPassword,
    String? username,
    String? recoveryPubKeyHex,
  }) async {
    _ensureSqliteInitialized();

    final cleanUid = usuarioId.trim().toLowerCase();
    final unameClean = username?.trim().toLowerCase();
    final salt = _hexToBytes(saltHex);
    final memCost = (kdfParams['memory_cost'] as num?)?.toInt() ?? 19456;
    final timeCost = (kdfParams['time_cost'] as num?)?.toInt() ?? 2;
    final parallelism = (kdfParams['parallelism'] as num?)?.toInt() ?? 1;

    final wrappedData = json.decode(wrappedVekMasterJson) as Map<String, dynamic>;
    final masterNonce = _hexToBytes(wrappedData['nonce'] as String);
    final wrappedMasterCt = _hexToBytes(wrappedData['ciphertext'] as String);

    final masterSecret = await deriveMasterSecret(
      masterPassword,
      salt,
      memoryCost: memCost,
      timeCost: timeCost,
      parallelism: parallelism,
    );
    final derivedKeys = await deriveKeysFromMasterSecret(masterSecret);

    final candidates = <String>[];
    if (unameClean != null && unameClean.isNotEmpty) {
      candidates.add(unameClean);
    }
    candidates.add(cleanUid);

    List<int>? vek;
    dynamic lastExc;
    for (final cid in candidates) {
      try {
        vek = await unwrapVekMaster(
          wrappedMasterCt,
          masterNonce,
          derivedKeys.kek,
          cid,
        );
        break;
      } catch (e) {
        lastExc = e;
      }
    }

    if (vek == null) {
      throw AuthenticationFailedException(
        'Contraseña maestra incorrecta o fallo al desenvolver VEK: $lastExc',
      );
    }

    final db = sqlite3.open(dbPath);
    _createSchema(db);

    db.execute(
      '''
      INSERT OR REPLACE INTO local_user_context (
          usuario_id, kdf_type, kdf_salt, kdf_memory_kb,
          kdf_iterations, kdf_parallelism, wrapped_vek_master,
          wrapped_vek_recovery, last_server_seq, device_id, username,
          recovery_pub_key
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?)
      ''',
      [
        cleanUid,
        kdfParams['algorithm'] ?? 'Argon2id',
        saltHex,
        memCost,
        timeCost,
        parallelism,
        wrappedVekMasterJson,
        wrappedVekRecoveryJson ?? '',
        deviceId,
        unameClean,
        recoveryPubKeyHex,
      ],
    );

    final vault = E2EELocalVaultService._(dbPath, db);
    vault._isUnlocked = true;
    vault._vek = vek;
    vault._usuarioId = cleanUid;
    vault._username = unameClean;
    vault._deviceId = deviceId;
    vault._kdfParams = {
      'type': 'Argon2id',
      'salt': salt,
      'memoryCost': memCost,
      'timeCost': timeCost,
      'parallelism': parallelism,
    };
    return vault;
  }

  // ========================================================================
  // APERTURA DE BÓVEDA EXISTENTE (MODO OFFLINE / REANUDACIÓN)
  // ========================================================================

  static Future<E2EELocalVaultService> openVault({
    required String dbPath,
    required String masterPassword,
    String? username,
  }) async {
    _ensureSqliteInitialized();

    if (!File(dbPath).existsSync()) {
      throw VaultException('Archivo de base de datos no encontrado: $dbPath');
    }

    final db = sqlite3.open(dbPath);
    _createSchema(db);
    ResultSet rows;
    try {
      rows = db.select('SELECT * FROM local_user_context LIMIT 1');
    } catch (e) {
      db.close();
      throw VaultException('Estructura de bóveda local inválida: $e');
    }

    if (rows.isEmpty) {
      db.close();
      throw VaultException('No se encontró contexto de usuario en la base de datos local');
    }

    final row = rows.first;
    final usuarioId = row['usuario_id'] as String;
    final storedUsername = row.keys.contains('username') ? row['username'] as String? : null;
    final effectiveUsername = (username?.trim().isNotEmpty == true)
        ? username!.trim().toLowerCase()
        : storedUsername?.trim().toLowerCase();
    final salt = _hexToBytes(row['kdf_salt'] as String);
    final memCost = row['kdf_memory_kb'] as int;
    final timeCost = row['kdf_iterations'] as int;
    final parallelism = row['kdf_parallelism'] as int;
    final wrappedMasterJson = row['wrapped_vek_master'] as String;
    final deviceId = row['device_id'] as String;

    Map<String, dynamic> wrappedData;
    List<int> masterNonce;
    List<int> wrappedMasterCt;
    try {
      wrappedData = json.decode(wrappedMasterJson) as Map<String, dynamic>;
      masterNonce = _hexToBytes(wrappedData['nonce'] as String);
      wrappedMasterCt = _hexToBytes(wrappedData['ciphertext'] as String);
    } catch (e) {
      db.close();
      throw VaultIntegrityException('Formato inválido de wrapped_vek_master: $e');
    }

    final masterSecret = await deriveMasterSecret(
      masterPassword,
      salt,
      memoryCost: memCost,
      timeCost: timeCost,
      parallelism: parallelism,
    );
    final derivedKeys = await deriveKeysFromMasterSecret(masterSecret);

    final candidates = <String>[];
    if (effectiveUsername != null && effectiveUsername.isNotEmpty) {
      candidates.add(effectiveUsername);
    }
    candidates.add(usuarioId);

    List<int>? vek;
    for (final cid in candidates) {
      try {
        vek = await unwrapVekMaster(
          wrappedMasterCt,
          masterNonce,
          derivedKeys.kek,
          cid,
        );
        break;
      } catch (_) {}
    }

    if (vek == null) {
      db.close();
      throw AuthenticationFailedException('Contraseña maestra incorrecta');
    }

    final vault = E2EELocalVaultService._(dbPath, db);
    vault._isUnlocked = true;
    vault._vek = vek;
    vault._usuarioId = usuarioId;
    vault._username = effectiveUsername;
    vault._deviceId = deviceId;
    vault._kdfParams = {
      'type': row['kdf_type'],
      'salt': salt,
      'memoryCost': memCost,
      'timeCost': timeCost,
      'parallelism': parallelism,
    };
    return vault;
  }

  /// Abre una bóveda existente en disco usando una VEK previamente protegida en
  /// Android Keystore (exclusivamente tras autenticación biométrica exitosa).
  /// Nunca persiste ni lee la contraseña maestra en claro.
  static Future<E2EELocalVaultService> openVaultWithVek({
    required String dbPath,
    required List<int> vek,
    String? username,
  }) async {
    _ensureSqliteInitialized();

    if (vek.length != 32) {
      throw VaultException('VEK inválida: debe tener exactamente 32 bytes');
    }
    if (!File(dbPath).existsSync()) {
      throw VaultException('Archivo de base de datos no encontrado: $dbPath');
    }

    final db = sqlite3.open(dbPath);
    _createSchema(db);
    ResultSet rows;
    try {
      rows = db.select('SELECT * FROM local_user_context LIMIT 1');
    } catch (e) {
      db.close();
      throw VaultException('Estructura de bóveda local inválida: $e');
    }

    if (rows.isEmpty) {
      db.close();
      throw VaultException('No se encontró contexto de usuario en la base de datos local');
    }

    final row = rows.first;
    final usuarioId = row['usuario_id'] as String;
    final storedUsername = row.keys.contains('username') ? row['username'] as String? : null;
    final effectiveUsername = (username?.trim().isNotEmpty == true)
        ? username!.trim().toLowerCase()
        : storedUsername?.trim().toLowerCase();

    final vault = E2EELocalVaultService._(dbPath, db);
    vault._isUnlocked = true;
    vault._vek = List<int>.from(vek);
    vault._usuarioId = usuarioId;
    vault._username = effectiveUsername;
    vault._deviceId = row['device_id'] as String;
    vault._kdfParams = {
      'type': row['kdf_type'],
      'salt': _hexToBytes(row['kdf_salt'] as String),
      'memoryCost': row['kdf_memory_kb'] as int,
      'timeCost': row['kdf_iterations'] as int,
      'parallelism': row['kdf_parallelism'] as int,
    };

    // Validar que la VEK descifra al menos un registro existente si la bóveda no está vacía
    final sample = db.select(
      'SELECT id, version, nonce, ciphertext FROM local_vault_items WHERE usuario_id = ? LIMIT 1',
      [usuarioId],
    );
    if (sample.isNotEmpty) {
      final r = sample.first;
      try {
        await vault._decryptItem(
          ciphertext: _hexToBytes(r['ciphertext'] as String),
          nonce: _hexToBytes(r['nonce'] as String),
          vek: vault._vek!,
          itemId: r['id'] as String,
          version: r['version'] as int,
        );
      } catch (e) {
        vault.close();
        throw AuthenticationFailedException('La VEK biométrica no corresponde a esta bóveda: $e');
      }
    }

    return vault;
  }

  // ========================================================================
  // RECUPERACIÓN 100% LOCAL CON RECOVERY KEY (SIN SERVIDOR)
  // ========================================================================

  /// Recupera una bóveda local SQLite usando la Recovery Key de 32 bytes (64 hex)
  /// sin requerir conexión a ningún servidor.
  /// Re-envuelve la MISMA VEK bajo una nueva KEK derivada de [newMasterPassword]
  /// con un nuevo salt Argon2id (19456 / 2 / 1), preservando todas las credenciales
  /// y categorías personalizadas cifradas.
  static Future<E2EELocalVaultService> recoverVaultLocally({
    required String dbPath,
    required String username,
    required String recoveryKeyHex,
    required String newMasterPassword,
  }) async {
    _ensureSqliteInitialized();

    if (!File(dbPath).existsSync()) {
      throw VaultException(
        'No se encontró una bóveda local para este usuario en este teléfono.',
      );
    }

    final recKeyClean = recoveryKeyHex.trim().replaceAll(RegExp(r'[\s\-]'), '');
    if (recKeyClean.length != 64 || !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(recKeyClean)) {
      throw VaultException(
        'La Recovery Key debe tener 64 caracteres hexadecimales (32 bytes).',
      );
    }
    final recoveryKeyBytes = _hexToBytes(recKeyClean);
    final unameClean = username.trim().toLowerCase();

    final db = sqlite3.open(dbPath);
    _createSchema(db);
    ResultSet rows;
    try {
      rows = db.select('SELECT * FROM local_user_context LIMIT 1');
    } catch (e) {
      db.close();
      throw VaultException('Estructura de bóveda local inválida: $e');
    }

    if (rows.isEmpty) {
      db.close();
      throw VaultException('No se encontró contexto de usuario en la base de datos local.');
    }

    final row = rows.first;
    final usuarioId = row['usuario_id'] as String;
    final deviceId = row['device_id'] as String;
    final storedUsername = row.keys.contains('username') ? row['username'] as String? : null;
    final wrappedRecJson = row['wrapped_vek_recovery'] as String?;

    if (wrappedRecJson == null || wrappedRecJson.trim().isEmpty) {
      db.close();
      throw VaultException('Esta bóveda local no tiene un blob de recuperación configurado.');
    }

    Map<String, dynamic> wrappedData;
    List<int> recNonce;
    List<int> recCt;
    try {
      wrappedData = json.decode(wrappedRecJson) as Map<String, dynamic>;
      recNonce = _hexToBytes(wrappedData['nonce'] as String);
      recCt = _hexToBytes(wrappedData['ciphertext'] as String);
    } catch (e) {
      db.close();
      throw VaultIntegrityException('Formato inválido de wrapped_vek_recovery: $e');
    }

    final rkek = await deriveRkekFromRecoveryKey(recoveryKeyBytes);

    final candidates = <String>[];
    for (final c in [unameClean, storedUsername?.trim().toLowerCase() ?? '', usuarioId]) {
      if (c.isNotEmpty && !candidates.contains(c)) {
        candidates.add(c);
      }
    }

    List<int>? vek;
    for (final cid in candidates) {
      try {
        vek = await unwrapVekRecovery(recCt, recNonce, rkek, cid);
        break;
      } catch (_) {}
    }

    if (vek == null) {
      db.close();
      throw AuthenticationFailedException('Recovery Key incorrecta para esta bóveda.');
    }

    // Generar nuevo salt de 16 bytes y re-envolver la MISMA VEK bajo la nueva KEK
    final newSaltBytes = _generateRandomBytes(16);
    final newSaltHex = _bytesToHex(newSaltBytes);
    const memCost = 19456;
    const timeCost = 2;
    const parallelism = 1;

    final newMasterSecret = await deriveMasterSecret(
      newMasterPassword,
      newSaltBytes,
      memoryCost: memCost,
      timeCost: timeCost,
      parallelism: parallelism,
    );
    final newDerived = await deriveKeysFromMasterSecret(newMasterSecret);
    final newWrapped = await wrapVekMaster(vek, newDerived.kek, unameClean);
    final newWrappedMasterJson = json.encode({
      'nonce': _bytesToHex(newWrapped.nonce),
      'ciphertext': _bytesToHex(newWrapped.ciphertext),
    });

    db.execute('BEGIN TRANSACTION;');
    try {
      db.execute(
        '''
        UPDATE local_user_context
        SET kdf_type = ?,
            kdf_salt = ?,
            kdf_memory_kb = ?,
            kdf_iterations = ?,
            kdf_parallelism = ?,
            wrapped_vek_master = ?
        WHERE usuario_id = ?
        ''',
        [
          'argon2id',
          newSaltHex,
          memCost,
          timeCost,
          parallelism,
          newWrappedMasterJson,
          usuarioId,
        ],
      );
      db.execute('COMMIT;');
    } catch (e) {
      db.execute('ROLLBACK;');
      db.close();
      rethrow;
    }

    final vault = E2EELocalVaultService._(dbPath, db);
    vault._isUnlocked = true;
    vault._vek = vek;
    vault._usuarioId = usuarioId;
    vault._username = unameClean;
    vault._deviceId = deviceId;
    vault._kdfParams = {
      'type': 'argon2id',
      'salt': newSaltBytes,
      'memoryCost': memCost,
      'timeCost': timeCost,
      'parallelism': parallelism,
    };
    return vault;
  }

  /// Verifica en modo 100% solo lectura si [recoveryKeyHex] desenvuelve la
  /// clave de la bóveda (`wrapped_vek_recovery`) actual sin escribir nada en
  /// SQLite ni modificar la contraseña maestra ni ninguna credencial.
  Future<bool> verifyRecoveryKey(String recoveryKeyHex) async {
    if (!_isUnlocked || _isClosed || _vek == null) {
      throw VaultException(
        'La bóveda debe estar desbloqueada para verificar la Recovery Key.',
      );
    }

    final recKeyClean =
        recoveryKeyHex.trim().replaceAll(RegExp(r'[\s\-]'), '');
    if (recKeyClean.length != 64 ||
        !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(recKeyClean)) {
      throw const FormatException(
        'La Recovery Key debe tener 64 caracteres hexadecimales.',
      );
    }

    final rows = _db.select(
      'SELECT usuario_id, username, wrapped_vek_recovery FROM local_user_context LIMIT 1',
    );
    if (rows.isEmpty) {
      throw VaultException(
        'No se encontró contexto de usuario en la base de datos local.',
      );
    }

    final row = rows.first;
    final usuarioId = row['usuario_id'] as String?;
    final storedUsername = row['username'] as String?;
    final wrappedRecJson = row['wrapped_vek_recovery'] as String?;
    if (wrappedRecJson == null || wrappedRecJson.trim().isEmpty) {
      throw VaultException(
        'Esta bóveda local no tiene una Recovery Key configurada.',
      );
    }

    final Map<String, dynamic> wrappedData;
    final List<int> recNonce;
    final List<int> recCt;
    try {
      wrappedData = json.decode(wrappedRecJson) as Map<String, dynamic>;
      recNonce = _hexToBytes(wrappedData['nonce'] as String);
      recCt = _hexToBytes(wrappedData['ciphertext'] as String);
    } catch (e) {
      throw VaultIntegrityException(
        'Formato inválido de wrapped_vek_recovery: $e',
      );
    }

    final candidates = <String>[];
    for (final c in [
      _username?.trim().toLowerCase() ?? '',
      storedUsername?.trim().toLowerCase() ?? '',
      usuarioId?.trim() ?? '',
    ]) {
      if (c.isNotEmpty && !candidates.contains(c)) {
        candidates.add(c);
      }
    }

    List<int>? recoveryKeyBytes;
    List<int>? rkek;
    List<int>? unwrapped;
    try {
      recoveryKeyBytes = _hexToBytes(recKeyClean);
      rkek = await deriveRkekFromRecoveryKey(recoveryKeyBytes);

      for (final cid in candidates) {
        try {
          unwrapped = await unwrapVekRecovery(recCt, recNonce, rkek, cid);
          break;
        } catch (_) {}
      }

      if (unwrapped == null) {
        return false;
      }

      final currentVek = _vek!;
      if (unwrapped.length != currentVek.length) {
        return false;
      }
      var diff = 0;
      for (var i = 0; i < currentVek.length; i++) {
        diff |= unwrapped[i] ^ currentVek[i];
      }
      return diff == 0;
    } finally {
      void safeZero(List<int>? buf) {
        if (buf == null) return;
        try {
          buf.fillRange(0, buf.length, 0);
        } catch (_) {}
      }

      safeZero(recoveryKeyBytes);
      safeZero(rkek);
      safeZero(unwrapped);
    }
  }

  // ========================================================================
  // METADATOS CIFRADOS EN VAULT_META (CATEGORÍAS PERSONALIZADAS ZERO-KNOWLEDGE)
  // ========================================================================

  static const String _metaCustomCategoriesKey = 'encrypted_custom_categories';
  static const String metaNeedsPcBootstrapKey = 'needs_account_bootstrap_on_pc';

  /// Guarda una bandera de estado en `vault_meta` (no sensible).
  void setMetaFlag(String key, String value) {
    _db.execute(
      'INSERT OR REPLACE INTO vault_meta (key, value) VALUES (?, ?)',
      [key, value],
    );
  }

  /// Lee una bandera de estado desde `vault_meta`.
  String? getMetaFlag(String key) {
    final rows = _db.select(
      'SELECT value FROM vault_meta WHERE key = ?',
      [key],
    );
    if (rows.isEmpty) return null;
    return rows.first['value'] as String?;
  }

  /// Devuelve los metadatos públicos/cifrados de la bóveda necesarios para
  /// vincular (bootstrap) una bóveda creada localmente con el puente del PC.
  Map<String, dynamic> getLocalAuthBootstrapContext() {
    final rows = _db.select('SELECT * FROM local_user_context LIMIT 1');
    if (rows.isEmpty) {
      throw VaultException('No se encontró contexto de usuario en la bóveda local');
    }
    return Map<String, dynamic>.from(rows.first);
  }

  /// Lee el blob JSON cifrado crudo (`{nonce, ciphertext}`) de categorías personalizadas.
  String? getRawEncryptedCustomCategoriesBlob() {
    return getMetaFlag(_metaCustomCategoriesKey);
  }

  /// Descifra en memoria un blob remoto de categorías personalizadas bajo la VEK actual.
  Future<List<String>> decryptCustomCategoriesBlob(Map<String, dynamic> blob) async {
    final vek = _ensureUnlocked();
    final nonceHex = blob['nonce'] as String?;
    final ctHex = blob['ciphertext'] as String?;
    if (nonceHex == null || ctHex == null) return [];
    final nonce = _hexToBytes(nonceHex);
    final combined = _hexToBytes(ctHex);
    if (nonce.length != 12 || combined.length < 16) {
      throw VaultIntegrityException('Longitudes inválidas en categorías personalizadas');
    }
    final rawCt = combined.sublist(0, combined.length - 16);
    final macBytes = combined.sublist(combined.length - 16);
    final aesGcm = AesGcm.with256bits();
    try {
      final decrypted = await aesGcm.decrypt(
        SecretBox(rawCt, nonce: nonce, mac: Mac(macBytes)),
        secretKey: SecretKey(vek),
        aad: _customCategoriesAad(),
      );
      final map = json.decode(utf8.decode(decrypted)) as Map<String, dynamic>;
      final rawList = (map['categories'] as List<dynamic>?) ?? [];
      return rawList.map((e) => e.toString().trim()).where((s) => s.isNotEmpty).toList();
    } on SecretBoxAuthenticationError {
      throw VaultIntegrityException('Fallo de autenticación AES-GCM en categorías remotas');
    }
  }

  List<int> _customCategoriesAad() {
    final cleanUid = _usuarioId!.trim().toLowerCase();
    return utf8.encode('lockbox:meta:v1:$cleanUid:custom_categories');
  }

  /// Guarda la lista de categorías personalizadas cifrada con AES-256-GCM bajo la VEK
  /// y AAD vinculado al usuario. Cero texto plano en SQLite.
  Future<void> saveCustomCategories(List<String> categories) async {
    final vek = _ensureUnlocked();
    final cleaned = <String>[];
    final seenLower = <String>{};
    for (final raw in categories) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      final lower = trimmed.toLowerCase();
      if (seenLower.add(lower)) {
        cleaned.add(trimmed);
      }
    }

    final plaintext = utf8.encode(json.encode({'categories': cleaned}));
    final nonce = _generateRandomBytes(12);
    final aad = _customCategoriesAad();

    final aesGcm = AesGcm.with256bits();
    final secretBox = await aesGcm.encrypt(
      plaintext,
      secretKey: SecretKey(vek),
      nonce: nonce,
      aad: aad,
    );
    final combined = Uint8List(secretBox.cipherText.length + secretBox.mac.bytes.length)
      ..setAll(0, secretBox.cipherText)
      ..setAll(secretBox.cipherText.length, secretBox.mac.bytes);

    final blob = json.encode({
      'nonce': _bytesToHex(nonce),
      'ciphertext': _bytesToHex(combined),
    });

    _db.execute('BEGIN TRANSACTION;');
    try {
      _db.execute(
        'INSERT OR REPLACE INTO vault_meta (key, value) VALUES (?, ?)',
        [_metaCustomCategoriesKey, blob],
      );
      _db.execute('COMMIT;');
    } catch (e) {
      _db.execute('ROLLBACK;');
      rethrow;
    }
  }

  /// Lee y descifra en memoria la lista de categorías personalizadas almacenada en `vault_meta`.
  Future<List<String>> getCustomCategories() async {
    final vek = _ensureUnlocked();
    final rows = _db.select(
      'SELECT value FROM vault_meta WHERE key = ?',
      [_metaCustomCategoriesKey],
    );
    if (rows.isEmpty) return [];

    try {
      final blob = json.decode(rows.first['value'] as String) as Map<String, dynamic>;
      final nonce = _hexToBytes(blob['nonce'] as String);
      final combined = _hexToBytes(blob['ciphertext'] as String);
      if (combined.length < 16) {
        throw VaultIntegrityException('Tag GCM ausente en categorías personalizadas');
      }

      final rawCt = combined.sublist(0, combined.length - 16);
      final macBytes = combined.sublist(combined.length - 16);
      final aesGcm = AesGcm.with256bits();
      final decrypted = await aesGcm.decrypt(
        SecretBox(rawCt, nonce: nonce, mac: Mac(macBytes)),
        secretKey: SecretKey(vek),
        aad: _customCategoriesAad(),
      );
      final map = json.decode(utf8.decode(decrypted)) as Map<String, dynamic>;
      final rawList = (map['categories'] as List<dynamic>?) ?? [];
      return rawList.map((e) => e.toString()).where((s) => s.trim().isNotEmpty).toList();
    } on SecretBoxAuthenticationError {
      throw VaultIntegrityException('Fallo de autenticación AES-GCM en categorías personalizadas');
    } catch (e) {
      if (e is VaultIntegrityException) rethrow;
      throw VaultIntegrityException('Error leyendo categorías personalizadas cifradas: $e');
    }
  }

  // ========================================================================
  // DESCIFRADO DE REGISTROS CON COMPATIBILIDAD CANÓNICA
  // ========================================================================

  Future<Map<String, String>> _decryptItem({
    required List<int> ciphertext,
    required List<int> nonce,
    required List<int> vek,
    required String itemId,
    required int version,
  }) async {
    final candidates = <String>[_usuarioId!];
    if (_username != null && _username!.isNotEmpty && _username != _usuarioId) {
      candidates.add(_username!);
    }

    AuthenticationException? lastErr;
    for (final uid in candidates) {
      try {
        return await decryptVaultRecord(
          ciphertext,
          nonce,
          vek,
          uid,
          itemId,
          version,
        );
      } on AuthenticationException catch (e) {
        lastErr = e;
      }
    }

    // Auto-reparación AEAD: si una edición offline previa al primer sync dejó
    // `version` degradada en SQLite (ej. 1 en vez de 2..64), el tag AES-256-GCM
    // de 128 bits verifica de forma autenticada la versión real.
    for (int vCand = 1; vCand <= 64; vCand++) {
      if (vCand == version) continue;
      for (final uid in candidates) {
        try {
          final decrypted = await decryptVaultRecord(
            ciphertext,
            nonce,
            vek,
            uid,
            itemId,
            vCand,
          );
          _db.execute(
            '''
            UPDATE local_vault_items
            SET version = ?,
                base_version = CASE WHEN sync_status = 'SYNCED' THEN ? ELSE base_version END
            WHERE id = ? AND usuario_id = ?
            ''',
            [vCand, vCand, itemId, _usuarioId],
          );
          return decrypted;
        } on AuthenticationException {
          continue;
        }
      }
    }

    throw lastErr ?? AuthenticationException('Fallo de autenticación AES-GCM');
  }

  // ========================================================================
  // CICLO DE VIDA Y BLOQUEO
  // ========================================================================

  void lock() {
    if (_vek != null) {
      // Borrado best-effort en memoria
      for (int i = 0; i < _vek!.length; i++) {
        _vek![i] = 0;
      }
    }
    _isUnlocked = false;
    _vek = null;
  }

  void close() {
    lock();
    if (_isClosed) return;
    _isClosed = true;
    _db.close();
  }

  List<int> _ensureUnlocked() {
    if (!_isUnlocked || _vek == null) {
      throw VaultLockedException('La bóveda está bloqueada');
    }
    return _vek!;
  }

  // ========================================================================
  // OPERACIONES CRUD EN MEMORIA
  // ========================================================================

  Future<String> addCredential({
    required String sitioWeb,
    required String loginUser,
    required String password,
    String categoria = '',
    String notas = '',
    String? itemId,
  }) async {
    final vek = _ensureUnlocked();
    final id = itemId ?? _uuid.v4();
    final mutationId = _uuid.v4();
    const version = 1;
    const baseVersion = 0;
    final nowIso = _utcNowIso();

    final payload = {
      'sitio_web': sitioWeb,
      'login_user': loginUser,
      'password': password,
      'categoria': categoria,
      'notas': notas,
    };

    final encResult = await encryptVaultRecord(
      payload,
      vek,
      _usuarioId!,
      id,
      version,
    );

    _db.execute('BEGIN TRANSACTION;');
    try {
      _db.execute(
        '''
        INSERT INTO local_vault_items (
            id, usuario_id, schema_version, version, base_version,
            nonce, ciphertext, deleted_at, sync_status,
            last_mutation_id, server_seq, updated_at
        ) VALUES (?, ?, 1, ?, ?, ?, ?, NULL, 'DIRTY_CREATE', ?, 0, ?)
        ''',
        [
          id,
          _usuarioId,
          version,
          baseVersion,
          _bytesToHex(encResult.nonce),
          _bytesToHex(encResult.ciphertext),
          mutationId,
          nowIso,
        ],
      );
      _db.execute('COMMIT;');
    } catch (e) {
      _db.execute('ROLLBACK;');
      rethrow;
    }

    return id;
  }

  Future<Map<String, dynamic>> getCredential(
    String itemId, {
    bool includeDeleted = false,
  }) async {
    final vek = _ensureUnlocked();
    final rows = _db.select(
      '''
      SELECT * FROM local_vault_items
      WHERE id = ? AND usuario_id = ?
      ''',
      [itemId, _usuarioId],
    );

    if (rows.isEmpty) {
      throw ItemNotFoundException('Registro no encontrado: $itemId');
    }

    final row = rows.first;
    final deletedAt = row['deleted_at'] as String?;
    if (deletedAt != null && !includeDeleted) {
      throw ItemNotFoundException('Registro eliminado lógicamente: $itemId');
    }

    final nonce = _hexToBytes(row['nonce'] as String);
    final ciphertext = _hexToBytes(row['ciphertext'] as String);
    final version = row['version'] as int;

    Map<String, String> decrypted;
    try {
      decrypted = await _decryptItem(
        ciphertext: ciphertext,
        nonce: nonce,
        vek: vek,
        itemId: itemId,
        version: version,
      );
    } on AuthenticationException catch (e) {
      throw VaultIntegrityException('Alerta de seguridad: AAD o datos corruptos en $itemId: $e');
    }

    return {
      'id': row['id'] as String,
      'usuario_id': row['usuario_id'] as String,
      'version': row['version'] as int,
      'base_version': row['base_version'] as int,
      'sync_status': row['sync_status'] as String,
      'last_mutation_id': row['last_mutation_id'] as String,
      'server_seq': row['server_seq'] as int,
      'updated_at': row['updated_at'] as String,
      'deleted_at': row['deleted_at'] as String?,
      ...decrypted,
    };
  }

  Future<Map<String, dynamic>> updateCredential(
    String itemId, {
    String? sitioWeb,
    String? loginUser,
    String? password,
    String? categoria,
    String? notas,
  }) async {
    final vek = _ensureUnlocked();
    final current = await getCredential(itemId, includeDeleted: false);

    final newSitio = sitioWeb ?? (current['sitio_web'] as String);
    final newUser = loginUser ?? (current['login_user'] as String);
    final newPass = password ?? (current['password'] as String);
    final newCat = categoria ?? (current['categoria'] as String);
    final newNotas = notas ?? (current['notas'] as String);

    final newVersion = (current['version'] as int) + 1;
    final baseVersion = current['base_version'] as int;
    final mutationId = _uuid.v4();
    final nowIso = _utcNowIso();

    final currentSync = current['sync_status'] as String;
    final newSync = (currentSync == 'DIRTY_CREATE') ? 'DIRTY_CREATE' : 'DIRTY_UPDATE';

    final payload = {
      'sitio_web': newSitio,
      'login_user': newUser,
      'password': newPass,
      'categoria': newCat,
      'notas': newNotas,
    };

    final encResult = await encryptVaultRecord(
      payload,
      vek,
      _usuarioId!,
      itemId,
      newVersion,
    );

    _db.execute('BEGIN TRANSACTION;');
    try {
      _db.execute(
        '''
        UPDATE local_vault_items
        SET version = ?,
            base_version = ?,
            nonce = ?,
            ciphertext = ?,
            sync_status = ?,
            last_mutation_id = ?,
            updated_at = ?
        WHERE id = ? AND usuario_id = ?
        ''',
        [
          newVersion,
          baseVersion,
          _bytesToHex(encResult.nonce),
          _bytesToHex(encResult.ciphertext),
          newSync,
          mutationId,
          nowIso,
          itemId,
          _usuarioId,
        ],
      );
      _db.execute('COMMIT;');
    } catch (e) {
      _db.execute('ROLLBACK;');
      rethrow;
    }

    return getCredential(itemId);
  }

  Future<void> deleteCredential(String itemId) async {
    final vek = _ensureUnlocked();
    final current = await getCredential(itemId, includeDeleted: false);

    final newVersion = (current['version'] as int) + 1;
    final baseVersion = current['base_version'] as int;
    final mutationId = _uuid.v4();
    final nowIso = _utcNowIso();
    const newSync = 'DIRTY_DELETE';

    final payload = {
      'sitio_web': current['sitio_web'] as String,
      'login_user': current['login_user'] as String,
      'password': current['password'] as String,
      'categoria': current['categoria'] as String,
      'notas': current['notas'] as String,
    };

    final encResult = await encryptVaultRecord(
      payload,
      vek,
      _usuarioId!,
      itemId,
      newVersion,
    );

    _db.execute('BEGIN TRANSACTION;');
    try {
      _db.execute(
        '''
        UPDATE local_vault_items
        SET version = ?,
            base_version = ?,
            nonce = ?,
            ciphertext = ?,
            deleted_at = ?,
            sync_status = ?,
            last_mutation_id = ?,
            updated_at = ?
        WHERE id = ? AND usuario_id = ?
        ''',
        [
          newVersion,
          baseVersion,
          _bytesToHex(encResult.nonce),
          _bytesToHex(encResult.ciphertext),
          nowIso,
          newSync,
          mutationId,
          nowIso,
          itemId,
          _usuarioId,
        ],
      );
      _db.execute('COMMIT;');
    } catch (e) {
      _db.execute('ROLLBACK;');
      rethrow;
    }
  }

  Future<List<Map<String, dynamic>>> listCredentials({
    bool includeDeleted = false,
    bool useIsolate = true,
  }) async {
    final vek = _ensureUnlocked();
    String query = 'SELECT * FROM local_vault_items WHERE usuario_id = ?';
    if (!includeDeleted) {
      query += ' AND deleted_at IS NULL';
    }
    query += ' ORDER BY updated_at DESC';

    final rows = _db.select(query, [_usuarioId]);
    if (rows.isEmpty) return [];

    final rawRows = <Map<String, Object?>>[
      for (final row in rows)
        {
          'id': row['id'] as String,
          'usuario_id': row['usuario_id'] as String,
          'version': row['version'] as int,
          'base_version': row['base_version'] as int,
          'sync_status': row['sync_status'] as String,
          'last_mutation_id': row['last_mutation_id'] as String,
          'server_seq': row['server_seq'] as int,
          'updated_at': row['updated_at'] as String,
          'deleted_at': row['deleted_at'] as String?,
          'nonce': row['nonce'] as String,
          'ciphertext': row['ciphertext'] as String,
        },
    ];

    final candidates = <String>[
      _usuarioId!,
      if (_username != null &&
          _username!.isNotEmpty &&
          _username != _usuarioId)
        _username!,
    ];
    final vekBytes = Uint8List.fromList(vek);

    final Map<String, Object?> result;
    if (useIsolate && rawRows.length >= 4) {
      result = await Isolate.run(
        () => _decryptRowsBatchIsolate(rawRows, vekBytes, candidates),
      );
    } else {
      result = await _decryptRowsBatchIsolate(rawRows, vekBytes, candidates);
    }

    final repairs =
        (result['repairs'] as List?)?.cast<Map<String, Object>>() ?? const [];
    for (final repair in repairs) {
      final vCand = repair['version'] as int;
      final itemId = repair['id'] as String;
      _db.execute(
        '''
        UPDATE local_vault_items
        SET version = ?,
            base_version = CASE WHEN sync_status = 'SYNCED' THEN ? ELSE base_version END
        WHERE id = ? AND usuario_id = ?
        ''',
        [vCand, vCand, itemId, _usuarioId],
      );
    }

    final error = result['error'] as String?;
    if (error != null) {
      throw VaultIntegrityException(error);
    }

    final rawItems = result['items'] as List<dynamic>? ?? const [];
    return rawItems
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }

  Future<List<Map<String, dynamic>>> searchCredentials(
    String query, {
    bool includeDeleted = false,
  }) async {
    final q = query.trim().toLowerCase();
    final allItems = await listCredentials(includeDeleted: includeDeleted);
    if (q.isEmpty) return allItems;

    final matches = <Map<String, dynamic>>[];
    for (final item in allItems) {
      final inSite = (item['sitio_web'] as String? ?? '').toLowerCase().contains(q);
      final inUser = (item['login_user'] as String? ?? '').toLowerCase().contains(q);
      final inCat = (item['categoria'] as String? ?? '').toLowerCase().contains(q);
      final inNotes = (item['notas'] as String? ?? '').toLowerCase().contains(q);

      if (inSite || inUser || inCat || inNotes) {
        matches.add(item);
      }
    }
    return matches;
  }

  // ========================================================================
  // SINCRONIZACIÓN PUSH/PULL
  // ========================================================================

  List<Map<String, dynamic>> getPendingMutations() {
    final rows = _db.select(
      '''
      SELECT * FROM local_vault_items
      WHERE usuario_id = ? AND sync_status != 'SYNCED'
      ORDER BY updated_at ASC
      ''',
      [_usuarioId],
    );
    return rows.map((r) => Map<String, dynamic>.from(r)).toList();
  }

  void markSynced(String itemId, int serverSeq, int resultingVersion) {
    _db.execute('BEGIN TRANSACTION;');
    try {
      _db.execute(
        '''
        UPDATE local_vault_items
        SET sync_status = 'SYNCED',
            server_seq = ?,
            version = ?,
            base_version = ?
        WHERE id = ? AND usuario_id = ?
        ''',
        [serverSeq, resultingVersion, resultingVersion, itemId, _usuarioId],
      );
      _db.execute('COMMIT;');
    } catch (e) {
      _db.execute('ROLLBACK;');
      rethrow;
    }
  }

  int getLastServerSeq() {
    final rows = _db.select(
      'SELECT last_server_seq FROM local_user_context WHERE usuario_id = ?',
      [_usuarioId],
    );
    if (rows.isEmpty) return 0;
    return (rows.first['last_server_seq'] as int?) ?? 0;
  }

  void setLastServerSeq(int seq) {
    _db.execute('BEGIN TRANSACTION;');
    try {
      _db.execute(
        'UPDATE local_user_context SET last_server_seq = ? WHERE usuario_id = ?',
        [seq, _usuarioId],
      );
      _db.execute('COMMIT;');
    } catch (e) {
      _db.execute('ROLLBACK;');
      rethrow;
    }
  }

  bool applyRemoteItem({
    required String itemId,
    required int version,
    required String nonce,
    required String ciphertext,
    String? deletedAt,
    required int serverSeq,
    String? updatedAt,
  }) {
    final rows = _db.select(
      'SELECT version, sync_status, nonce, ciphertext FROM local_vault_items WHERE id = ? AND usuario_id = ?',
      [itemId, _usuarioId],
    );
    final nowIso = updatedAt ?? _utcNowIso();

    if (rows.isNotEmpty) {
      final localVersion = rows.first['version'] as int;
      final localSync = rows.first['sync_status'] as String;

      // Si hay cambio local no sincronizado y versión remota no es superior, no pisar
      if (localSync != 'SYNCED' && version <= localVersion) {
        return false;
      }

      var effectiveVersion = version;
      if (localSync == 'SYNCED' &&
          rows.first['nonce'] == nonce &&
          rows.first['ciphertext'] == ciphertext &&
          version < localVersion) {
        effectiveVersion = localVersion;
      }

      _db.execute('BEGIN TRANSACTION;');
      try {
        _db.execute(
          '''
          UPDATE local_vault_items
          SET version = ?,
              base_version = ?,
              nonce = ?,
              ciphertext = ?,
              deleted_at = ?,
              sync_status = 'SYNCED',
              server_seq = ?,
              updated_at = ?
          WHERE id = ? AND usuario_id = ?
          ''',
          [
            effectiveVersion,
            effectiveVersion,
            nonce,
            ciphertext,
            deletedAt,
            serverSeq,
            nowIso,
            itemId,
            _usuarioId,
          ],
        );
        _db.execute('COMMIT;');
      } catch (e) {
        _db.execute('ROLLBACK;');
        rethrow;
      }
    } else {
      final mutationId = _uuid.v4();
      _db.execute('BEGIN TRANSACTION;');
      try {
        _db.execute(
          '''
          INSERT INTO local_vault_items (
              id, usuario_id, schema_version, version, base_version,
              nonce, ciphertext, deleted_at, sync_status,
              last_mutation_id, server_seq, updated_at
          ) VALUES (?, ?, 1, ?, ?, ?, ?, ?, 'SYNCED', ?, ?, ?)
          ''',
          [
            itemId,
            _usuarioId,
            version,
            version,
            nonce,
            ciphertext,
            deletedAt,
            mutationId,
            serverSeq,
            nowIso,
          ],
        );
        _db.execute('COMMIT;');
      } catch (e) {
        _db.execute('ROLLBACK;');
        rethrow;
      }
    }
    return true;
  }
}
