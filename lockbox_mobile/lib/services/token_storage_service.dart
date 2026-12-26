import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/auth_session.dart';

/// Almacena de forma segura los tokens JWT, la preferencia de biometría y,
/// opcionalmente para cuentas E2EE con biometría habilitada explícitamente,
/// la VEK protegida por Android Keystore / iOS Keychain (nunca la contraseña maestra en E2EE).
class TokenStorageService {
  static const _accessTokenKey = 'lockbox_access_token';
  static const _refreshTokenKey = 'lockbox_refresh_token';
  static const _usernameKey = 'lockbox_username';
  static const _masterPasswordKey = 'lockbox_master_password';
  static const _masterPasswordHashKey = 'lockbox_master_password_hash';
  static const _biometricEnabledKey = 'lockbox_biometric_enabled';
  static const _biometricUserKey = 'lockbox_biometric_username';
  static const _biometricVekPrefix = 'lockbox_biometric_vek_';
  static const _pcBridgeUrlKey = 'lockbox_pc_bridge_url';

  final FlutterSecureStorage _storage;

  TokenStorageService({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  String _biometricVekKey(String username) {
    final clean =
        username.trim().toLowerCase().replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '_');
    return '$_biometricVekPrefix$clean';
  }

  Future<void> saveSession(
    AuthSession session, {
    String? masterPassword,
    String? masterPasswordHash,
  }) async {
    await _storage.write(key: _accessTokenKey, value: session.accessToken);
    await _storage.write(key: _refreshTokenKey, value: session.refreshToken);
    await _storage.write(key: _usernameKey, value: session.username);
    if (masterPassword != null) {
      await _storage.write(key: _masterPasswordKey, value: masterPassword);
    }
    if (masterPasswordHash != null) {
      await _storage.write(
        key: _masterPasswordHashKey,
        value: masterPasswordHash,
      );
    }
  }

  Future<void> saveTokens(String accessToken, String refreshToken) async {
    await _storage.write(key: _accessTokenKey, value: accessToken);
    await _storage.write(key: _refreshTokenKey, value: refreshToken);
  }

  Future<void> saveMasterPasswordHash(String hash) async {
    await _storage.write(key: _masterPasswordHashKey, value: hash);
  }

  Future<void> saveBiometricVekHex(String username, String vekHex) async {
    await _storage.write(key: _biometricVekKey(username), value: vekHex);
  }

  Future<String?> getBiometricVekHex(String username) async {
    return await _storage.read(key: _biometricVekKey(username));
  }

  Future<void> clearBiometricVek(String username) async {
    await _storage.delete(key: _biometricVekKey(username));
  }

  Future<void> saveBiometricUsername(String username) async {
    final clean = username.trim().toLowerCase();
    await _storage.write(key: _biometricUserKey, value: clean);
  }

  Future<String?> get biometricUsername => _storage.read(key: _biometricUserKey);

  Future<void> savePcBridgeUrl(String url) async {
    await _storage.write(key: _pcBridgeUrlKey, value: url.trim());
  }

  Future<String> getPcBridgeUrl() async {
    final stored = await _storage.read(key: _pcBridgeUrlKey);
    if (stored == null || stored.trim().isEmpty) {
      return 'http://127.0.0.1:5000';
    }
    return stored.trim();
  }

  Future<String?> get accessToken => _storage.read(key: _accessTokenKey);
  Future<String?> get refreshToken => _storage.read(key: _refreshTokenKey);
  Future<String?> get username => _storage.read(key: _usernameKey);
  Future<String?> get masterPassword => _storage.read(key: _masterPasswordKey);
  Future<String?> get masterPasswordHash =>
      _storage.read(key: _masterPasswordHashKey);

  Future<bool> isBiometricEnabled() async {
    final value = await _storage.read(key: _biometricEnabledKey);
    return value == 'true';
  }

  Future<void> setBiometricEnabled(bool enabled) async {
    await _storage.write(key: _biometricEnabledKey, value: enabled.toString());
  }

  /// Borra explícitamente el enrolamiento biométrico guardado (VEK en Keystore,
  /// bandera y usuario vinculado). Se invoca al desactivar/desvincular biometría,
  /// al agotar `maxFailedAttempts` o tras recuperación con Recovery Key.
  Future<void> clearBiometricEnrollment({String? explicitUsername}) async {
    final savedBioUser = await biometricUsername;
    if (explicitUsername != null && explicitUsername.trim().isNotEmpty) {
      await clearBiometricVek(explicitUsername);
    }
    if (savedBioUser != null &&
        savedBioUser.trim().isNotEmpty &&
        savedBioUser.trim().toLowerCase() !=
            explicitUsername?.trim().toLowerCase()) {
      await clearBiometricVek(savedBioUser);
    }
    await _storage.delete(key: _biometricEnabledKey);
    await _storage.delete(key: _biometricUserKey);
  }

  /// Limpia la sesión activa (tokens y credenciales de sesión).
  /// Por defecto conserva el enrolamiento biométrico (`preserveBiometricEnrollment: true`)
  /// para que el usuario pueda reingresar con huella desde `LoginScreen` tras `logout()`.
  Future<void> clearSession({
    String? explicitUsername,
    bool preserveBiometricEnrollment = true,
  }) async {
    final user = explicitUsername ?? await username;
    if (!preserveBiometricEnrollment) {
      await clearBiometricEnrollment(explicitUsername: user);
    }
    await _storage.delete(key: _accessTokenKey);
    await _storage.delete(key: _refreshTokenKey);
    await _storage.delete(key: _usernameKey);
    await _storage.delete(key: _masterPasswordKey);
    await _storage.delete(key: _masterPasswordHashKey);
  }
}
