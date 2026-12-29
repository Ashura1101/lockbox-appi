import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:bcrypt/bcrypt.dart';
import 'package:flutter/foundation.dart';

import '../models/auth_session.dart';
import '../models/credential.dart';
import '../repositories/vault_repository.dart';
import '../services/android_device_identity_service.dart';
import '../services/api_service.dart';
import '../services/biometric_service.dart';
import '../services/e2ee_api_service.dart';
import '../services/e2ee_client_service.dart';
import '../services/encrypted_backup_service.dart';
import '../services/legacy_migration_service.dart';
import '../services/secure_storage_service.dart';
import '../services/token_storage_service.dart';

/// Estados comprensibles de la bóveda y sincronización para la interfaz.
enum VaultSyncStatus {
  locked,
  unlocked,
  localProtected,
  offline,
  pendingSync,
  syncing,
  synced,
  conflict,
  migrating,
  migrated,
  recovering,
}

/// Resultado detallado del acceso biométrico rápido desde `LoginScreen`.
enum QuickBiometricStatus {
  success,
  noEnrolledAccount,
  notEnrolledInOs,
  passcodeNotSet,
  notAvailable,
  lockedOut,
  canceledOrFailed,
  vaultUnlockFailed,
}

/// Resultado detallado de un intento de sincronización manual con Lockbox PC.
enum SyncOutcomeStatus {
  synced,
  offline,
  requiresPairingPassword,
  conflict,
  error,
}

class SyncOutcome {
  final SyncOutcomeStatus status;
  final String? message;

  const SyncOutcome(this.status, {this.message});
}

/// Estado global de autenticación y bóveda gestionado con Provider.
/// Integra el flujo completo Zero-Knowledge E2EE (`E2EEClientService`) manteniendo
/// compatibilidad para detectar y migrar cuentas legadas Fernet → E2EE.
class AuthController extends ChangeNotifier {
  final ApiService api;
  final TokenStorageService tokenStorage;
  final BiometricService biometric;
  final VaultRepository vault;
  final E2EEClientService e2eeClient;

  AuthController({
    required this.api,
    required this.tokenStorage,
    required this.biometric,
    required this.vault,
    E2EEClientService? e2eeClient,
  }) : e2eeClient = e2eeClient ??
            E2EEClientService(
              api: E2EEApiService(),
              deviceIdentity: AndroidDeviceIdentityService(),
              tokenStorage: tokenStorage,
            );

  static const List<String> defaultCategories = [
    'Trabajo',
    'Redes Sociales',
    'Bancos',
    'Juegos',
    'Otros',
  ];

  bool _isLoading = false;
  bool _isLocked = false;
  bool _isE2EE = false;
  bool _biometricEnabled = false;
  bool _requiresLegacyMigration = false;
  bool _externalFilePickerActive = false;
  int _failedUnlockAttempts = 0;
  String? _username;
  String? _enrolledBiometricUsername;
  String? _lastBiometricError;
  String? _pendingRegisteredUsername;
  String? _pendingLegacyUsername;
  String? _pendingRecoveryKeyBackup;
  String _pcBridgeUrl = 'http://127.0.0.1:5000';
  List<Credential> _credentials = [];
  List<String> _customCategories = [];

  VaultSyncStatus _syncStatus = VaultSyncStatus.locked;
  int _migrationProgress = 0;
  String? _migrationStep;

  static const int maxFailedAttempts = 5;

  // ---------------------------------------------------------------
  // Single-flight sync & concurrency tracking
  // ---------------------------------------------------------------
  bool _syncInFlight = false;
  bool _syncPending = false;
  Completer<void>? _syncCompleter;
  int _mutationVersion = 0;
  Timer? _syncTimer;

  bool get isLoading => _isLoading;
  String? get username => _username;
  List<Credential> get credentials => _credentials;
  List<String> get customCategories => List.unmodifiable(_customCategories);

  /// Categorías base + categorías personalizadas cifradas + categorías presentes en credenciales.
  List<String> get allCategories {
    final result = <String>[];
    final seen = <String>{};
    void addUnique(String? raw) {
      if (raw == null) return;
      final clean = raw.trim();
      if (clean.isEmpty) return;
      final key = clean.toLowerCase();
      if (seen.add(key)) {
        result.add(clean);
      }
    }

    for (final c in defaultCategories) {
      addUnique(c);
    }
    for (final c in _customCategories) {
      addUnique(c);
    }
    for (final cred in _credentials) {
      addUnique(cred.categoria);
    }
    return List.unmodifiable(result);
  }

  bool isDefaultCategory(String name) {
    final lower = name.trim().toLowerCase();
    return defaultCategories.any((c) => c.toLowerCase() == lower);
  }

  bool get isAuthenticated => _username != null;
  bool get isLocked => _isLocked;
  bool get isE2EE => _isE2EE;
  bool get isExternalFilePickerActive => _externalFilePickerActive;

  /// Evita que el auto-lock por segundo plano bloquee la bóveda mientras el
  /// usuario elige una carpeta o memoria USB en el selector nativo de Android.
  Future<T> runWithExternalPickerGuard<T>(Future<T> Function() action) async {
    _externalFilePickerActive = true;
    try {
      return await action();
    } finally {
      _externalFilePickerActive = false;
    }
  }
  bool get isBiometricEnabled => _biometricEnabled;
  String? get enrolledBiometricUsername => _enrolledBiometricUsername;
  String? get lastBiometricError => _lastBiometricError;
  bool get requiresLegacyMigration => _requiresLegacyMigration;
  String? get pendingLegacyUsername => _pendingLegacyUsername;
  String? get pendingRecoveryKeyBackup => _pendingRecoveryKeyBackup;
  VaultSyncStatus get syncStatus => _syncStatus;
  int get migrationProgress => _migrationProgress;
  String? get migrationStep => _migrationStep;
  int get pendingMutationCount => e2eeClient.pendingMutationCount;
  int get failedUnlockAttempts => _failedUnlockAttempts;
  int get remainingUnlockAttempts =>
      (maxFailedAttempts - _failedUnlockAttempts).clamp(0, maxFailedAttempts);
  String get pcBridgeUrl => _pcBridgeUrl;

  /// Carga y aplica la URL del puente local de Lockbox PC guardada en almacenamiento seguro.
  Future<String> loadPcBridgeUrl() async {
    final stored = await tokenStorage.getPcBridgeUrl();
    try {
      final normalized = E2EEApiService.normalizeAndValidateLocalBridgeUrl(stored);
      _pcBridgeUrl = normalized;
    } catch (_) {
      _pcBridgeUrl = 'http://127.0.0.1:5000';
    }
    e2eeClient.api.setBaseUrl(_pcBridgeUrl);
    notifyListeners();
    return _pcBridgeUrl;
  }

  /// Valida y guarda una nueva dirección local/LAN del puente PC (solo IPs privadas).
  Future<String> setPcBridgeUrl(String rawUrl) async {
    final normalized = E2EEApiService.normalizeAndValidateLocalBridgeUrl(rawUrl);
    await tokenStorage.savePcBridgeUrl(normalized);
    _pcBridgeUrl = normalized;
    e2eeClient.api.setBaseUrl(normalized);
    notifyListeners();
    return normalized;
  }

  /// Prueba si Lockbox PC responde en [overrideUrl] o en la URL configurada.
  Future<bool> testPcBridgeConnection({String? overrideUrl}) async {
    final target = overrideUrl != null
        ? E2EEApiService.normalizeAndValidateLocalBridgeUrl(overrideUrl)
        : _pcBridgeUrl;
    return await e2eeClient.api.checkBridgeHealth(overrideBaseUrl: target);
  }

  /// Etiqueta legible del estado actual para la interfaz Android (Local-First).
  String get syncStatusLabel {
    switch (_syncStatus) {
      case VaultSyncStatus.locked:
        return 'Bóveda bloqueada';
      case VaultSyncStatus.unlocked:
      case VaultSyncStatus.localProtected:
      case VaultSyncStatus.offline:
      case VaultSyncStatus.pendingSync:
        return 'Bóveda local protegida';
      case VaultSyncStatus.syncing:
        return 'Sincronizando con PC...';
      case VaultSyncStatus.synced:
        return 'Sincronizada con PC';
      case VaultSyncStatus.conflict:
        return 'Conflicto de sincronización';
      case VaultSyncStatus.migrating:
        return 'Migración en curso';
      case VaultSyncStatus.migrated:
        return 'Migración completada';
      case VaultSyncStatus.recovering:
        return 'Recuperando cuenta';
    }
  }

  /// Retorna si el hardware soporta biometría.
  Future<bool> isBiometricAvailable() => biometric.isBiometricAvailable();

  /// Retorna si el dispositivo tiene biometría soportada Y al menos una huella/rostro enrolado en el SO.
  Future<bool> hasEnrolledBiometrics() => biometric.hasEnrolledBiometrics();

  /// Carga el usuario vinculado a huella en Lockbox (persiste tras logout normal).
  Future<String?> loadEnrolledBiometricUsername() async {
    final enabled = await tokenStorage.isBiometricEnabled();
    final bioUser = await tokenStorage.biometricUsername;
    if (!enabled || bioUser == null || bioUser.trim().isEmpty) {
      _enrolledBiometricUsername = null;
      _biometricEnabled = false;
      notifyListeners();
      return null;
    }
    final cleanUser = bioUser.trim().toLowerCase();
    final vekHex = await tokenStorage.getBiometricVekHex(cleanUser);
    final dbPath = await e2eeClient.resolveDbPath(cleanUser);
    final hasVault = await _fileExists(dbPath);
    if (vekHex != null && vekHex.isNotEmpty && hasVault) {
      _enrolledBiometricUsername = cleanUser;
      _biometricEnabled = true;
    } else {
      _enrolledBiometricUsername = null;
      _biometricEnabled = false;
    }
    notifyListeners();
    return _enrolledBiometricUsername;
  }

  /// Elimina explícitamente el enrolamiento biométrico guardado en Android Keystore.
  Future<void> forgetBiometricEnrollment() async {
    final target = _username ?? _enrolledBiometricUsername;
    await tokenStorage.clearBiometricEnrollment(explicitUsername: target);
    _biometricEnabled = false;
    _enrolledBiometricUsername = null;
    _lastBiometricError = null;
    notifyListeners();
  }

  /// Retorna si el desbloqueo biométrico está habilitado y listo para usarse en la sesión actual.
  Future<bool> canUseBiometricUnlock() async {
    if (!await biometric.hasEnrolledBiometrics()) return false;
    final enabled = await tokenStorage.isBiometricEnabled();
    _biometricEnabled = enabled;
    if (!enabled) return false;
    if (_isE2EE) {
      if (e2eeClient.isVaultUnlocked) return true;
      if (_username == null) return false;
      final storedVek = await tokenStorage.getBiometricVekHex(_username!);
      return storedVek != null && storedVek.isNotEmpty;
    }
    return true;
  }

  /// Activa o desactiva el desbloqueo biométrico seguro para la cuenta actual.
  /// En cuentas E2EE guarda únicamente la VEK actual en FlutterSecureStorage
  /// (respaldado por Android Keystore), jamás la contraseña maestra en texto claro.
  Future<bool> setBiometricUnlockEnabled(bool enabled) async {
    _lastBiometricError = null;
    if (enabled) {
      if (!await biometric.isBiometricAvailable()) {
        _lastBiometricError =
            biometricResultMessage(BiometricAuthResult.notAvailable);
        notifyListeners();
        return false;
      }
      if (!await biometric.hasEnrolledBiometrics()) {
        _lastBiometricError =
            biometricResultMessage(BiometricAuthResult.notEnrolled);
        notifyListeners();
        return false;
      }
      if (_isE2EE) {
        final vekHex = e2eeClient.currentVekHex;
        if (_username == null || vekHex == null) {
          _lastBiometricError =
              'La bóveda debe estar desbloqueada para activar biometría.';
          notifyListeners();
          return false;
        }
        await tokenStorage.saveBiometricVekHex(_username!, vekHex);
        await tokenStorage.saveBiometricUsername(_username!);
        _enrolledBiometricUsername = _username!.trim().toLowerCase();
      }
      await tokenStorage.setBiometricEnabled(true);
      _biometricEnabled = true;
      notifyListeners();
      return true;
    } else {
      await forgetBiometricEnrollment();
      return true;
    }
  }

  /// Confirma que el usuario respaldó la Recovery Key y libera la referencia en memoria.
  void confirmRecoveryKeyBackedUp() {
    _pendingRecoveryKeyBackup = null;
    notifyListeners();
  }

  /// Finaliza la transición post-registro tras confirmar el respaldo de la Recovery Key.
  /// Si [enterVaultDirectly] es true y la bóveda local sigue abierta, entra directo a VaultScreen;
  /// de lo contrario cierra limpiamente cualquier residuo para iniciar sesión desde cero.
  Future<void> completeRegistrationAfterBackup({
    bool enterVaultDirectly = true,
  }) async {
    if (enterVaultDirectly &&
        _pendingRegisteredUsername != null &&
        e2eeClient.isVaultUnlocked) {
      _username = _pendingRegisteredUsername;
      _pendingRegisteredUsername = null;
      _pendingRecoveryKeyBackup = null;
      _isE2EE = true;
      _isLocked = false;
      _credentials = await e2eeClient.getCredentials();
      await _loadCustomCategories();
      _syncStatus = VaultSyncStatus.localProtected;
      notifyListeners();
      return;
    }
    await logout();
  }

  /// Bloquea la bóveda manualmente o por auto-lock del lifecycle observer.
  /// Borra la VEK de la memoria RAM inmediatamente.
  void lock() {
    if (!isAuthenticated) return;
    if (_isE2EE) {
      e2eeClient.lock();
    }
    _isLocked = true;
    _syncStatus = VaultSyncStatus.locked;
    notifyListeners();
  }

  /// Restaura la sesión guardada al abrir la app.
  /// Para cuentas E2EE, la bóveda inicia bloqueada hasta que se desbloquee con la contraseña maestra
  /// (ya que la VEK nunca se almacena en claro en disco).
  Future<void> restoreSession() async {
    await loadPcBridgeUrl();
    final storedUser = await tokenStorage.username;
    final storedAccess = await tokenStorage.accessToken;
    final storedRefresh = await tokenStorage.refreshToken;
    final savedBioUser = await tokenStorage.biometricUsername;
    final bioEnabled = await tokenStorage.isBiometricEnabled();
    _biometricEnabled = bioEnabled;
    _enrolledBiometricUsername =
        (bioEnabled && savedBioUser != null && savedBioUser.isNotEmpty)
            ? savedBioUser
            : null;

    if (storedUser != null && storedAccess != null) {
      if (!E2EEApiService.isOfflineMarker(storedAccess)) {
        api.setTokens(accessToken: storedAccess, refreshToken: storedRefresh);
      }
      e2eeClient.api.setTokens(
        accessToken: storedAccess,
        refreshToken: storedRefresh,
      );
      _username = storedUser;

      // Comprobar si existe una bóveda E2EE local para este usuario
      final dbPath = await e2eeClient.resolveDbPath(storedUser);
      final hasLocalE2EE = await _fileExists(dbPath);
      if (hasLocalE2EE) {
        _isE2EE = true;
        // La VEK no se guarda en claro en SQLite: al reiniciar siempre inicia bloqueada
        _isLocked = true;
        _syncStatus = VaultSyncStatus.locked;
        notifyListeners();
        return;
      }

      // Ruta legada (solo si aún no migrada)
      final storedHash = await tokenStorage.masterPasswordHash;
      if (storedHash == null) {
        final storedPassword = await tokenStorage.masterPassword;
        if (storedPassword != null && storedPassword.isNotEmpty) {
          final newHash = await Isolate.run(
            () => BCrypt.hashpw(storedPassword, BCrypt.gensalt(logRounds: 10)),
          );
          await tokenStorage.saveMasterPasswordHash(newHash);
        }
      }

      final biometricEnabled = await tokenStorage.isBiometricEnabled();
      _isLocked = biometricEnabled;
      _syncStatus = _isLocked ? VaultSyncStatus.locked : VaultSyncStatus.unlocked;
      notifyListeners();
    } else if (_enrolledBiometricUsername != null) {
      notifyListeners();
    }
  }

  Future<bool> _fileExists(String path) async {
    try {
      return File(path).existsSync();
    } catch (_) {
      return false;
    }
  }

  /// Autentica con biometría si está habilitada. Retorna true si continúa.
  Future<bool> authenticateWithBiometrics() async {
    if (!await tokenStorage.isBiometricEnabled()) return true;
    if (!await biometric.isBiometricAvailable()) return false;
    try {
      return await biometric.authenticate();
    } catch (_) {
      return false;
    }
  }

  /// Desbloquea la bóveda solicitando autenticación biométrica con resultado tipado.
  /// En modo E2EE, tras verificar biometría exitosamente, lee la VEK almacenada
  /// de forma segura en FlutterSecureStorage (Android Keystore) y abre la bóveda local.
  Future<BiometricAuthResult> unlockWithResult() async {
    if (!await biometric.isBiometricAvailable()) {
      return BiometricAuthResult.notAvailable;
    }
    if (!await biometric.hasEnrolledBiometrics()) {
      return BiometricAuthResult.notEnrolled;
    }
    if (!await canUseBiometricUnlock()) {
      return BiometricAuthResult.canceledOrFailed;
    }

    final result = await biometric.authenticateWithResult();
    if (result != BiometricAuthResult.authenticated) {
      return result;
    }

    if (!await SecureStorageService.hasToken()) {
      await _clearLocalSession(preserveBiometricEnrollment: true);
      return BiometricAuthResult.canceledOrFailed;
    }

    if (_isE2EE && !e2eeClient.isVaultUnlocked) {
      if (_username == null) return BiometricAuthResult.canceledOrFailed;
      final vekHex = await tokenStorage.getBiometricVekHex(_username!);
      if (vekHex == null || vekHex.isEmpty) {
        return BiometricAuthResult.canceledOrFailed;
      }
      final opened = await e2eeClient.unlockLocalVaultWithVekHex(
        username: _username!,
        vekHex: vekHex,
      );
      if (!opened) {
        await forgetBiometricEnrollment();
        return BiometricAuthResult.canceledOrFailed;
      }
      _credentials = await e2eeClient.getCredentials();
      await _loadCustomCategories();
      _failedUnlockAttempts = 0;
      _isLocked = false;
      _syncStatus = VaultSyncStatus.localProtected;
      notifyListeners();
      return BiometricAuthResult.authenticated;
    }

    _failedUnlockAttempts = 0;
    _isLocked = false;
    _syncStatus = VaultSyncStatus.unlocked;
    notifyListeners();
    return BiometricAuthResult.authenticated;
  }

  /// Compatibilidad booleana de [unlockWithResult].
  Future<bool> unlock() async {
    return (await unlockWithResult()) == BiometricAuthResult.authenticated;
  }

  /// Desbloquea la bóveda verificando la contraseña maestra localmente.
  /// - En modo E2EE: desenvuelve la VEK desde SQLite local mediante Argon2id + AES-256-GCM (offline).
  /// - En modo legado: valida contra hash bcrypt local.
  Future<bool> unlockWithMasterPassword(String password) async {
    if (_failedUnlockAttempts >= maxFailedAttempts) {
      await logout(clearBiometric: true);
      return false;
    }

    if (_failedUnlockAttempts >= 3) {
      final delaySeconds = (_failedUnlockAttempts - 2) * 2;
      await Future.delayed(Duration(seconds: delaySeconds));
    }

    bool isValid = false;

    if (_isE2EE && _username != null) {
      isValid = await e2eeClient.unlockLocalVault(
        username: _username!,
        masterPassword: password,
      );
      if (isValid) {
        _failedUnlockAttempts = 0;
        _isLocked = false;
        _credentials = await e2eeClient.getCredentials();
        await _loadCustomCategories();
        _syncStatus = VaultSyncStatus.localProtected;
        notifyListeners();
        return true;
      }
    } else {
      final hash = await tokenStorage.masterPasswordHash;
      if (hash != null) {
        isValid = await Isolate.run(() => BCrypt.checkpw(password, hash));
      } else {
        final storedPassword = await tokenStorage.masterPassword;
        isValid = storedPassword != null && storedPassword == password;
        if (isValid) {
          final newHash = await Isolate.run(
            () => BCrypt.hashpw(password, BCrypt.gensalt(logRounds: 10)),
          );
          await tokenStorage.saveMasterPasswordHash(newHash);
        }
      }

      if (isValid) {
        _failedUnlockAttempts = 0;
        if (!await SecureStorageService.hasToken()) {
          await _clearLocalSession();
          return false;
        }
        _isLocked = false;
        _syncStatus = VaultSyncStatus.unlocked;
        notifyListeners();
        return true;
      }
    }

    _failedUnlockAttempts++;
    notifyListeners();

    if (_failedUnlockAttempts >= maxFailedAttempts) {
      await logout(clearBiometric: true);
    }

    return false;
  }

  /// Acceso rápido desde `LoginScreen` con huella dactilar / biometría.
  /// Funciona tras un `logout()` normal e incluso 100% OFFLINE usando la VEK
  /// vinculada y protegida en Android Keystore.
  Future<QuickBiometricStatus> quickBiometricAccessWithResult() async {
    final enabled = await tokenStorage.isBiometricEnabled();
    final candidateUser =
        (await tokenStorage.biometricUsername) ?? (await tokenStorage.username);

    String? vekHex;
    bool hasLocalVault = false;
    if (candidateUser != null && candidateUser.trim().isNotEmpty) {
      final cleanUser = candidateUser.trim().toLowerCase();
      vekHex = await tokenStorage.getBiometricVekHex(cleanUser);
      final dbPath = await e2eeClient.resolveDbPath(cleanUser);
      hasLocalVault = await _fileExists(dbPath);
    }

    final hasLegacySession = await SecureStorageService.hasToken() &&
        (await tokenStorage.username) != null;

    // Si no hay cuenta E2EE vinculada a biometría (ni sesión legada), no abrir el prompt del sensor
    if (!enabled ||
        ((vekHex == null || vekHex.isEmpty || !hasLocalVault) &&
            !hasLegacySession)) {
      return QuickBiometricStatus.noEnrolledAccount;
    }

    final bioRes = await biometric.authenticateWithResult();
    if (bioRes != BiometricAuthResult.authenticated) {
      switch (bioRes) {
        case BiometricAuthResult.notEnrolled:
          return QuickBiometricStatus.notEnrolledInOs;
        case BiometricAuthResult.passcodeNotSet:
          return QuickBiometricStatus.passcodeNotSet;
        case BiometricAuthResult.notAvailable:
          return QuickBiometricStatus.notAvailable;
        case BiometricAuthResult.lockedOut:
          return QuickBiometricStatus.lockedOut;
        case BiometricAuthResult.canceledOrFailed:
        case BiometricAuthResult.authenticated:
          return QuickBiometricStatus.canceledOrFailed;
      }
    }

    // Ruta E2EE: abrir bóveda local directamente con VEK protegida (100% compatible con modo offline y post-logout)
    if (candidateUser != null &&
        candidateUser.trim().isNotEmpty &&
        vekHex != null &&
        vekHex.isNotEmpty &&
        hasLocalVault) {
      final cleanUser = candidateUser.trim().toLowerCase();
      final opened = await e2eeClient.unlockLocalVaultWithVekHex(
        username: cleanUser,
        vekHex: vekHex,
      );
      if (!opened) {
        return QuickBiometricStatus.vaultUnlockFailed;
      }

      final existingAccess = await tokenStorage.accessToken;
      final existingRefresh = await tokenStorage.refreshToken;
      final effectiveAccess =
          (existingAccess != null && existingAccess.isNotEmpty)
              ? existingAccess
              : E2EEApiService.offlineSessionMarker;

      await SecureStorageService.saveToken(effectiveAccess);
      await tokenStorage.saveSession(
        AuthSession(
          accessToken: effectiveAccess,
          refreshToken: existingRefresh ?? '',
          username: cleanUser,
        ),
      );
      e2eeClient.api.setTokens(
        accessToken: effectiveAccess,
        refreshToken: existingRefresh,
      );

      _username = cleanUser;
      _isE2EE = true;
      _isLocked = false;
      _biometricEnabled = true;
      _enrolledBiometricUsername = cleanUser;
      _failedUnlockAttempts = 0;
      _credentials = await e2eeClient.getCredentials();
      await _loadCustomCategories();
      _syncStatus = VaultSyncStatus.localProtected;
      notifyListeners();
      return QuickBiometricStatus.success;
    }

    // Ruta legada (fallback solo si aún existe sesión legada)
    if (!await SecureStorageService.hasToken()) {
      return QuickBiometricStatus.noEnrolledAccount;
    }
    await restoreSession();
    if (_username == null) return QuickBiometricStatus.noEnrolledAccount;

    _isLocked = false;
    _syncStatus = VaultSyncStatus.unlocked;
    notifyListeners();
    return QuickBiometricStatus.success;
  }

  /// Compatibilidad booleana de [quickBiometricAccessWithResult].
  Future<bool> quickBiometricAccess() async {
    return (await quickBiometricAccessWithResult()) ==
        QuickBiometricStatus.success;
  }

  // ---------------------------------------------------------------
  // Registro, Login, Migración y Recuperación E2EE
  // ---------------------------------------------------------------

  /// Registra una nueva cuenta E2EE 100% local por defecto (sin requerir PC ni nube).
  /// Retorna la Recovery Key hexadecimal de 32 bytes para respaldo obligatorio del usuario.
  Future<String> register({
    required String username,
    required String masterPassword,
    bool preferLocalOnly = true,
  }) async {
    _isLoading = true;
    notifyListeners();
    try {
      final res = await e2eeClient.register(
        username: username,
        masterPassword: masterPassword,
        preferLocalOnly: preferLocalOnly,
      );
      _pendingRegisteredUsername = res.username;
      _pendingRecoveryKeyBackup = res.recoveryKeyHex;
      await SecureStorageService.saveToken(res.accessToken);
      await tokenStorage.saveSession(
        AuthSession(
          accessToken: res.accessToken,
          refreshToken: res.refreshToken,
          username: res.username,
        ),
      );
      return res.recoveryKeyHex;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Inicia sesión de forma Local-First: si ya existe bóveda SQLite local para [username],
  /// desbloquea instantáneamente con 0 tráfico HTTP. Si no existe localmente, consulta el
  /// puente local del PC (para sincronizar o detectar cuentas legadas por migrar).
  Future<E2EELoginResult> login({
    required String username,
    required String masterPassword,
    bool enableBiometric = false,
    bool preferLocalOnly = true,
  }) async {
    _isLoading = true;
    _requiresLegacyMigration = false;
    _pendingLegacyUsername = null;
    notifyListeners();
    try {
      E2EELoginResult res;
      if (preferLocalOnly) {
        final localRes = await e2eeClient.tryLocalLogin(
          username: username,
          masterPassword: masterPassword,
        );
        if (localRes != null) {
          res = localRes;
        } else {
          res = await e2eeClient.login(
            username: username,
            masterPassword: masterPassword,
          );
        }
      } else {
        res = await e2eeClient.login(
          username: username,
          masterPassword: masterPassword,
        );
      }

      if (res.isE2EE) {
        _isE2EE = true;
        _username = res.username;
        _isLocked = false;
        _lastBiometricError = null;

        // Persistir contexto de sesión tanto Online (JWT real) como Local (marcador seguro local)
        final String effectiveAccessToken;
        final String effectiveRefreshToken;
        if (res.accessToken != null && res.accessToken!.isNotEmpty) {
          effectiveAccessToken = res.accessToken!;
          effectiveRefreshToken = res.refreshToken ?? '';
        } else {
          final prevAccess = await tokenStorage.accessToken;
          final prevRefresh = await tokenStorage.refreshToken;
          effectiveAccessToken = (prevAccess != null && prevAccess.isNotEmpty)
              ? prevAccess
              : E2EEApiService.offlineSessionMarker;
          effectiveRefreshToken = prevRefresh ?? '';
        }

        await SecureStorageService.saveToken(effectiveAccessToken);
        await tokenStorage.saveSession(
          AuthSession(
            accessToken: effectiveAccessToken,
            refreshToken: effectiveRefreshToken,
            username: res.username,
          ),
          // En E2EE NUNCA se persiste la contraseña maestra en texto claro
        );
        e2eeClient.api.setTokens(
          accessToken: effectiveAccessToken,
          refreshToken: effectiveRefreshToken,
        );

        if (enableBiometric) {
          if (!await biometric.hasEnrolledBiometrics()) {
            _lastBiometricError =
                biometricResultMessage(BiometricAuthResult.notEnrolled);
          } else if (e2eeClient.currentVekHex != null) {
            await tokenStorage.saveBiometricVekHex(
              res.username,
              e2eeClient.currentVekHex!,
            );
            await tokenStorage.saveBiometricUsername(res.username);
            await tokenStorage.setBiometricEnabled(true);
            _biometricEnabled = true;
            _enrolledBiometricUsername = res.username.trim().toLowerCase();
          }
        } else {
          _biometricEnabled = await tokenStorage.isBiometricEnabled();
          _enrolledBiometricUsername = _biometricEnabled
              ? await tokenStorage.biometricUsername
              : null;
        }
        _credentials = await e2eeClient.getCredentials();
        await _loadCustomCategories();
        _syncStatus = res.isOffline
            ? VaultSyncStatus.localProtected
            : VaultSyncStatus.synced;
        return res;
      }

      if (res.isLegacy) {
        _requiresLegacyMigration = true;
        _pendingLegacyUsername = res.username;
        return res;
      }

      return res;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Migra una cuenta legada Fernet → E2EE de forma Zero-Knowledge.
  /// Retorna el resultado incluyendo la Recovery Key para respaldo obligatorio.
  Future<MigrationResult> migrateLegacyAccount({
    required String username,
    required String legacyPassword,
    String? newMasterPassword,
  }) async {
    _isLoading = true;
    _syncStatus = VaultSyncStatus.migrating;
    _migrationProgress = 0;
    _migrationStep = 'Iniciando migración...';
    notifyListeners();

    try {
      final result = await e2eeClient.migrateLegacyAccount(
        username: username,
        legacyPassword: legacyPassword,
        newMasterPassword: newMasterPassword,
        onProgress: (step, progress) {
          _migrationStep = step;
          _migrationProgress = progress;
          notifyListeners();
        },
      );

      _pendingRecoveryKeyBackup = result.recoveryKeyHex;
      _requiresLegacyMigration = false;
      _pendingLegacyUsername = null;
      _isE2EE = true;
      _username = result.username;
      _isLocked = false;
      _syncStatus = VaultSyncStatus.migrated;

      await SecureStorageService.saveToken(result.accessToken);
      await tokenStorage.saveSession(
        AuthSession(
          accessToken: result.accessToken,
          refreshToken: result.refreshToken,
          username: result.username,
        ),
      );
      _credentials = await e2eeClient.getCredentials();
      await _loadCustomCategories();
      return result;
    } catch (_) {
      _syncStatus = VaultSyncStatus.locked;
      rethrow;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Recupera una cuenta E2EE olvidada utilizando la Recovery Key de 32 bytes.
  /// Por defecto opera 100% local sobre SQLite sin requerir PC encendido ni nube.
  Future<E2EERecoverResult> recoverAccount({
    required String username,
    required String recoveryKeyHex,
    required String newMasterPassword,
    bool preferLocalOnly = true,
  }) async {
    _isLoading = true;
    _syncStatus = VaultSyncStatus.recovering;
    notifyListeners();

    try {
      final res = await e2eeClient.recoverAccount(
        username: username,
        recoveryKeyHex: recoveryKeyHex,
        newMasterPassword: newMasterPassword,
        autoLoginAfterRecovery: true,
        preferLocalOnly: preferLocalOnly,
      );

      _isE2EE = true;
      _username = res.username;
      _isLocked = false;
      _syncStatus = res.isLocalOnly
          ? VaultSyncStatus.localProtected
          : VaultSyncStatus.synced;

      if (res.accessToken != null && res.accessToken!.isNotEmpty) {
        await SecureStorageService.saveToken(res.accessToken!);
        await tokenStorage.saveSession(
          AuthSession(
            accessToken: res.accessToken!,
            refreshToken: res.refreshToken ?? '',
            username: res.username,
          ),
        );
      }

      // Tras rotación de claves por Recovery Key, limpiar vínculo biométrico previo
      await tokenStorage.clearBiometricEnrollment(explicitUsername: res.username);
      _biometricEnabled = false;
      _enrolledBiometricUsername = null;

      _credentials = await e2eeClient.getCredentials();
      await _loadCustomCategories();
      return res;
    } catch (_) {
      _syncStatus = VaultSyncStatus.locked;
      rethrow;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Comprueba en modo 100% solo lectura si [recoveryKeyHex] corresponde a
  /// la bóveda E2EE actualmente desbloqueada sin modificar ningún dato.
  Future<bool> verifyRecoveryKey(String recoveryKeyHex) async {
    if (!_isE2EE || !e2eeClient.isVaultUnlocked) {
      throw E2EEClientException(
        'La bóveda debe estar desbloqueada para verificar la Recovery Key.',
      );
    }
    return await e2eeClient.verifyRecoveryKey(recoveryKeyHex);
  }

  /// Cierra sesión, borra VEK en RAM, cierra SQLite y elimina tokens de sesión activa.
  /// Por defecto conserva el enrolamiento biométrico (`clearBiometric: false`) para que
  /// el usuario pueda reingresar desde `LoginScreen` con su huella dactilar.
  Future<void> logout({bool clearBiometric = false}) async {
    _syncTimer?.cancel();
    _syncTimer = null;
    if (_isE2EE) {
      e2eeClient.close();
    } else {
      await api.logout();
    }
    await _clearLocalSession(preserveBiometricEnrollment: !clearBiometric);
  }

  /// Limpia la sesión local: token seguro, sesión persistida y estado global.
  /// Solo borra la VEK biométrica en Keystore cuando [preserveBiometricEnrollment] es `false`.
  Future<void> _clearLocalSession({
    bool preserveBiometricEnrollment = true,
  }) async {
    _syncTimer?.cancel();
    _syncTimer = null;
    final previousUser = _username ?? _pendingRegisteredUsername;
    e2eeClient.close();
    await SecureStorageService.deleteToken();
    await tokenStorage.clearSession(
      explicitUsername: previousUser,
      preserveBiometricEnrollment: preserveBiometricEnrollment,
    );
    _username = null;
    _pendingRegisteredUsername = null;
    _isE2EE = false;
    if (!preserveBiometricEnrollment) {
      _biometricEnabled = false;
      _enrolledBiometricUsername = null;
    } else {
      _biometricEnabled = await tokenStorage.isBiometricEnabled();
      _enrolledBiometricUsername = _biometricEnabled
          ? await tokenStorage.biometricUsername
          : null;
    }
    _requiresLegacyMigration = false;
    _pendingLegacyUsername = null;
    _pendingRecoveryKeyBackup = null;
    _credentials = [];
    _customCategories = [];
    _isLocked = false;
    _syncStatus = VaultSyncStatus.locked;
    _failedUnlockAttempts = 0;
    notifyListeners();
  }

  // ---------------------------------------------------------------
  // Categorías Personalizadas Zero-Knowledge (cifradas en SQLite con VEK)
  // ---------------------------------------------------------------

  Future<void> _loadCustomCategories() async {
    if (!_isE2EE || !e2eeClient.isVaultUnlocked) return;
    final stored = await e2eeClient.getCustomCategories();
    final filtered = <String>[];
    final seen = <String>{};
    for (final cat in stored) {
      final clean = cat.trim();
      if (clean.isEmpty || isDefaultCategory(clean)) continue;
      if (seen.add(clean.toLowerCase())) {
        filtered.add(clean);
      }
    }
    _customCategories = filtered;
  }

  /// Crea una nueva categoría personalizada y la persiste cifrada con la VEK.
  Future<String> addCustomCategory(String name) async {
    final clean = name.trim();
    if (clean.isEmpty) {
      throw ArgumentError('El nombre de la categoría no puede estar vacío.');
    }
    if (isDefaultCategory(clean)) {
      return defaultCategories.firstWhere(
        (c) => c.toLowerCase() == clean.toLowerCase(),
      );
    }
    final existingIdx = _customCategories.indexWhere(
      (c) => c.toLowerCase() == clean.toLowerCase(),
    );
    if (existingIdx != -1) {
      return _customCategories[existingIdx];
    }
    _customCategories = [..._customCategories, clean];
    if (_isE2EE && e2eeClient.isVaultUnlocked) {
      await e2eeClient.saveCustomCategories(_customCategories);
    }
    notifyListeners();
    return clean;
  }

  /// Renombra una categoría personalizada y actualiza (como DIRTY_UPDATE E2EE)
  /// todas las credenciales que la utilizaban.
  Future<void> renameCustomCategory(String oldName, String newName) async {
    final cleanOld = oldName.trim();
    final cleanNew = newName.trim();
    if (cleanOld.isEmpty || cleanNew.isEmpty) {
      throw ArgumentError('El nombre de la categoría no puede estar vacío.');
    }
    if (isDefaultCategory(cleanOld)) {
      throw ArgumentError('No se pueden renombrar las categorías predeterminadas.');
    }
    final oldLower = cleanOld.toLowerCase();
    final newLower = cleanNew.toLowerCase();
    if (oldLower != newLower &&
        allCategories.any((c) => c.toLowerCase() == newLower)) {
      throw ArgumentError('Ya existe una categoría llamada "$cleanNew".');
    }

    final updated = <String>[];
    bool replaced = false;
    for (final cat in _customCategories) {
      if (cat.toLowerCase() == oldLower) {
        if (!isDefaultCategory(cleanNew)) {
          updated.add(cleanNew);
        }
        replaced = true;
      } else {
        updated.add(cat);
      }
    }
    if (!replaced && !isDefaultCategory(cleanNew)) {
      updated.add(cleanNew);
    }
    _customCategories = updated;
    if (_isE2EE && e2eeClient.isVaultUnlocked) {
      await e2eeClient.saveCustomCategories(_customCategories);
    }

    final affected = _credentials
        .where((c) => (c.categoria ?? '').trim().toLowerCase() == oldLower)
        .toList();
    for (final cred in affected) {
      await updateCredential(
        id: cred.id,
        sitioWeb: cred.sitioWeb,
        loginUser: cred.loginUser,
        password: null,
        categoria: cleanNew,
        notas: cred.notas,
      );
    }
    notifyListeners();
  }

  /// Elimina una categoría personalizada y reasigna sus credenciales a [fallbackCategory]
  /// (por defecto `'Otros'`), marcándolas `DIRTY_UPDATE` para sincronización E2EE.
  Future<void> deleteCustomCategory(
    String name, {
    String fallbackCategory = 'Otros',
  }) async {
    final clean = name.trim();
    if (clean.isEmpty) return;
    if (isDefaultCategory(clean)) {
      throw ArgumentError('No se pueden eliminar las categorías predeterminadas.');
    }
    final lower = clean.toLowerCase();
    _customCategories =
        _customCategories.where((c) => c.toLowerCase() != lower).toList();
    if (_isE2EE && e2eeClient.isVaultUnlocked) {
      await e2eeClient.saveCustomCategories(_customCategories);
    }

    final affected = _credentials
        .where((c) => (c.categoria ?? '').trim().toLowerCase() == lower)
        .toList();
    for (final cred in affected) {
      await updateCredential(
        id: cred.id,
        sitioWeb: cred.sitioWeb,
        loginUser: cred.loginUser,
        password: null,
        categoria: fallbackCategory,
        notas: cred.notas,
      );
    }
    notifyListeners();
  }

  // ---------------------------------------------------------------
  // Carga y Sincronización
  // ---------------------------------------------------------------

  /// Carga las credenciales descifradas desde la bóveda SQLite local (0 tráfico HTTP automático).
  Future<void> loadCredentials() async {
    if (_isE2EE) {
      if (e2eeClient.isVaultUnlocked) {
        _credentials = await e2eeClient.getCredentials();
        await _loadCustomCategories();
        if (_syncStatus != VaultSyncStatus.synced &&
            _syncStatus != VaultSyncStatus.conflict) {
          _syncStatus = VaultSyncStatus.localProtected;
        }
        notifyListeners();
      }
      return;
    }

    if (_credentials.isEmpty) {
      await _readLocalCredentials();
    }
  }

  /// Sincronización manual explícita con el puente local del PC (botón o pull-to-refresh).
  /// Retorna `true` si la PC respondió y sincronizó, o `false` si no está conectada.
  Future<bool> refreshCredentials() async {
    final outcome = await syncWithPc();
    return outcome.status == SyncOutcomeStatus.synced;
  }

  /// Sincroniza con el puente local de Lockbox PC.
  /// Si es la primera vez tras crear la bóveda localmente en el teléfono, devuelve
  /// [SyncOutcomeStatus.requiresPairingPassword] para pedir una sola vez la Contraseña Maestra.
  Future<SyncOutcome> syncWithPc({String? masterPassword}) async {
    _syncTimer?.cancel();
    _syncTimer = null;
    if (!_isE2EE || !e2eeClient.isVaultUnlocked) {
      return const SyncOutcome(SyncOutcomeStatus.offline);
    }

    _syncStatus = VaultSyncStatus.syncing;
    notifyListeners();
    try {
      await loadPcBridgeUrl();
      final summary = masterPassword != null
          ? await e2eeClient.pairWithPcAndSync(masterPassword: masterPassword)
          : await e2eeClient.sync();

      _credentials = await e2eeClient.getCredentials();
      await _loadCustomCategories();

      if (summary.requiresMasterPasswordForPairing) {
        _syncStatus = VaultSyncStatus.localProtected;
        notifyListeners();
        return const SyncOutcome(SyncOutcomeStatus.requiresPairingPassword);
      }
      if (!summary.synced) {
        _syncStatus = VaultSyncStatus.localProtected;
        notifyListeners();
        return SyncOutcome(
          SyncOutcomeStatus.offline,
          message: summary.error,
        );
      }
      if (summary.conflictCount > 0) {
        _syncStatus = VaultSyncStatus.conflict;
        notifyListeners();
        return SyncOutcome(
          SyncOutcomeStatus.conflict,
          message: 'Se detectaron ${summary.conflictCount} conflicto(s).',
        );
      }
      _syncStatus = VaultSyncStatus.synced;
      final acc = e2eeClient.api.accessToken;
      if (acc != null && acc.isNotEmpty) {
        await SecureStorageService.saveToken(acc);
      }
      notifyListeners();
      return const SyncOutcome(SyncOutcomeStatus.synced);
    } catch (e) {
      _syncStatus = VaultSyncStatus.localProtected;
      notifyListeners();
      return SyncOutcome(
        SyncOutcomeStatus.error,
        message: e.toString().replaceFirst('E2EEClientException: ', ''),
      );
    }
  }

  Future<void> _readLocalCredentials() async {
    final items = await vault.getVaultItems();
    _credentials = items
        .map((item) => Credential(
              id: (item['remote_id'] as String?) ?? 'local-${item['id']}',
              sitioWeb: item['title'] as String? ?? '',
              loginUser: item['username'] as String? ?? '',
              password: item['encrypted_password'] as String? ?? '',
              categoria: item['categoria'] as String?,
            ))
        .toList();
    notifyListeners();
  }

  Future<void> _requestSync() async {
    if (_syncInFlight) {
      _syncPending = true;
      await (_syncCompleter?.future ?? Future.value());
      return;
    }
    await _runSync();
  }

  Future<bool> _runSync() async {
    _syncInFlight = true;
    _syncPending = false;
    final completer = Completer<void>();
    _syncCompleter = completer;

    bool syncedOk = false;
    try {
      syncedOk = await _syncWithServer();
    } finally {
      _syncInFlight = false;
      if (!completer.isCompleted) {
        completer.complete();
      }
      _syncCompleter = null;

      if (_syncPending) {
        unawaited(_runSync());
      }
    }
    return syncedOk;
  }

  Future<bool> _syncWithServer() async {
    if (_isE2EE) {
      if (!e2eeClient.isVaultUnlocked) return false;
      _syncStatus = VaultSyncStatus.syncing;
      notifyListeners();
      bool ok = false;
      try {
        final summary = await e2eeClient.sync();
        _credentials = await e2eeClient.getCredentials();
        await _loadCustomCategories();
        if (!summary.synced) {
          _syncStatus = VaultSyncStatus.localProtected;
        } else if (summary.conflictCount > 0) {
          _syncStatus = VaultSyncStatus.conflict;
        } else if (e2eeClient.pendingMutationCount > 0) {
          _syncStatus = VaultSyncStatus.localProtected;
        } else {
          _syncStatus = VaultSyncStatus.synced;
          ok = true;
        }
      } catch (_) {
        _syncStatus = VaultSyncStatus.localProtected;
      }
      notifyListeners();
      return ok;
    }

    final user = _username;
    final masterPassword = await tokenStorage.masterPassword;
    if (user == null || masterPassword == null) return false;

    final startVersion = _mutationVersion;
    try {
      final serverCredentials = await api.getCredentials(
        username: user,
        masterPassword: masterPassword,
      );

      if (_mutationVersion != startVersion) return false;

      await vault.syncCredentials(
        serverCredentials.map((c) => c.toJson()).toList(),
      );

      if (_mutationVersion != startVersion) return false;

      if (!listEquals(_credentials, serverCredentials)) {
        _credentials = serverCredentials;
        notifyListeners();
      }
      return true;
    } catch (_) {
      debugPrint('Puente local no disponible para sincronización');
      return false;
    }
  }

  void _scheduleSync() {
    _syncTimer?.cancel();
    _syncTimer = Timer(const Duration(milliseconds: 1500), () {
      _syncTimer = null;
      unawaited(_requestSync());
    });
  }

  // ---------------------------------------------------------------
  // Mutaciones de Credenciales (Cifrado Local E2EE + Sync)
  // ---------------------------------------------------------------

  Future<void> addCredential({
    required String sitioWeb,
    required String loginUser,
    required String password,
    String? categoria,
    String? notas,
    bool confirmDuplicate = false,
  }) async {
    if (_isE2EE) {
      final newId = await e2eeClient.addCredential(
        sitioWeb: sitioWeb,
        loginUser: loginUser,
        password: password,
        categoria: categoria,
        notas: notas,
        syncAfter: false,
      );
      _mutationVersion++;
      final created = Credential(
        id: newId,
        sitioWeb: sitioWeb,
        loginUser: loginUser,
        password: password,
        categoria: categoria ?? '',
        notas: notas ?? '',
      );
      _credentials = [created, ..._credentials.where((c) => c.id != newId)];
      _syncStatus = VaultSyncStatus.localProtected;
      notifyListeners();
      return;
    }

    final user = _username;
    final masterPassword = await tokenStorage.masterPassword;
    if (user == null || masterPassword == null) return;

    final realId = await api.addCredential(
      username: user,
      masterPassword: masterPassword,
      sitioWeb: sitioWeb,
      loginUser: loginUser,
      password: password,
      categoria: categoria,
      confirmDuplicate: confirmDuplicate,
    );

    _mutationVersion++;
    final newCredential = Credential(
      id: realId,
      sitioWeb: sitioWeb,
      loginUser: loginUser,
      password: password,
      categoria: categoria,
      notas: notas,
    );

    _credentials = [newCredential, ..._credentials.where((c) => c.id != realId)];
    notifyListeners();
    _scheduleSync();
  }

  Future<void> updateCredential({
    required String id,
    required String sitioWeb,
    required String loginUser,
    String? password,
    String? categoria,
    String? notas,
    bool confirmDuplicate = false,
  }) async {
    if (_isE2EE) {
      await e2eeClient.updateCredential(
        id: id,
        sitioWeb: sitioWeb,
        loginUser: loginUser,
        password: password,
        categoria: categoria,
        notas: notas,
        syncAfter: false,
      );
      _mutationVersion++;
      final idx = _credentials.indexWhere((c) => c.id == id);
      if (idx >= 0) {
        final prev = _credentials[idx];
        final updated = Credential(
          id: id,
          sitioWeb: sitioWeb,
          loginUser: loginUser,
          password: password ?? prev.password,
          categoria: categoria ?? prev.categoria,
          notas: notas ?? prev.notas,
        );
        _credentials = [
          updated,
          for (final c in _credentials)
            if (c.id != id) c,
        ];
      } else {
        _credentials = await e2eeClient.getCredentials();
      }
      _syncStatus = VaultSyncStatus.localProtected;
      notifyListeners();
      return;
    }

    final user = _username;
    final masterPassword = await tokenStorage.masterPassword;
    if (user == null || masterPassword == null) return;

    await api.updateCredential(
      id: id,
      username: user,
      masterPassword: masterPassword,
      sitioWeb: sitioWeb,
      loginUser: loginUser,
      password: password,
      categoria: categoria,
      confirmDuplicate: confirmDuplicate,
    );

    _mutationVersion++;
    _credentials = _credentials.map((c) {
      if (c.id == id) {
        return Credential(
          id: id,
          sitioWeb: sitioWeb,
          loginUser: loginUser,
          password: password ?? c.password,
          categoria: categoria,
          notas: notas ?? c.notas,
        );
      }
      return c;
    }).toList();

    notifyListeners();
    _scheduleSync();
  }

  Future<void> deleteCredential(String id) async {
    if (_isE2EE) {
      await e2eeClient.deleteCredential(id, syncAfter: false);
      _mutationVersion++;
      _credentials = _credentials.where((c) => c.id != id).toList();
      _syncStatus = VaultSyncStatus.localProtected;
      notifyListeners();
      return;
    }

    final user = _username;
    final masterPassword = await tokenStorage.masterPassword;
    if (user == null || masterPassword == null) return;

    await api.deleteCredential(
      id: id,
      username: user,
      masterPassword: masterPassword,
    );

    _mutationVersion++;
    _credentials = _credentials.where((c) => c.id != id).toList();
    notifyListeners();
    _scheduleSync();
  }

  // ---------------------------------------------------------------
  // Exportación e Importación de Respaldo Cifrado Portable (.lockbox)
  // ---------------------------------------------------------------

  /// Genera el contenido JSON cifrado (Argon2id + HKDF + AES-256-GCM) del
  /// respaldo portable `.lockbox` con todas las credenciales y categorías.
  Future<String> createEncryptedBackupContent(
    String backupPassword, {
    bool useIsolate = true,
  }) async {
    if (!isAuthenticated || _isLocked || (_isE2EE && !e2eeClient.isVaultUnlocked)) {
      throw const BackupFormatException(
        'Desbloquea tu bóveda antes de exportar un respaldo.',
      );
    }
    return await EncryptedBackupService.exportEncryptedBackup(
      credentials: List<Credential>.from(_credentials),
      customCategories: List<String>.from(_customCategories),
      backupPassword: backupPassword,
      useIsolate: useIsolate,
    );
  }

  /// Descifra e importa credenciales y categorías personalizadas desde un
  /// respaldo `.lockbox`, omitiendo duplicados por `id` o por `(sitio, usuario, password)`.
  Future<BackupImportSummary> importEncryptedBackupContent(
    String rawContent,
    String backupPassword, {
    bool useIsolate = true,
  }) async {
    if (!isAuthenticated || _isLocked || (_isE2EE && !e2eeClient.isVaultUnlocked)) {
      throw const BackupFormatException(
        'Desbloquea tu bóveda antes de importar un respaldo.',
      );
    }

    final payload = await EncryptedBackupService.importEncryptedBackup(
      rawContent: rawContent,
      backupPassword: backupPassword,
      useIsolate: useIsolate,
    );

    // 1. Importar categorías personalizadas nuevas
    int importedCategories = 0;
    final existingCatLower =
        allCategories.map((c) => c.trim().toLowerCase()).toSet();
    for (final cat in payload.customCategories) {
      final clean = cat.trim();
      if (clean.isEmpty || isDefaultCategory(clean)) continue;
      if (existingCatLower.add(clean.toLowerCase())) {
        await addCustomCategory(clean);
        importedCategories++;
      }
    }

    // 2. Importar credenciales evitando duplicados
    final existingIds = _credentials
        .map((c) => c.id.trim())
        .where((id) => id.isNotEmpty)
        .toSet();
    final existingSignatures = _credentials
        .map(
          (c) =>
              '${c.sitioWeb.trim().toLowerCase()}\x00${c.loginUser.trim().toLowerCase()}\x00${c.password}',
        )
        .toSet();

    int importedCredentials = 0;
    int skippedDuplicates = 0;

    for (final cred in payload.credentials) {
      final id = cred.id.trim();
      final sig =
          '${cred.sitioWeb.trim().toLowerCase()}\x00${cred.loginUser.trim().toLowerCase()}\x00${cred.password}';
      if ((id.isNotEmpty && existingIds.contains(id)) ||
          existingSignatures.contains(sig)) {
        skippedDuplicates++;
        continue;
      }

      final catClean = cred.categoria?.trim();
      if (catClean != null &&
          catClean.isNotEmpty &&
          !isDefaultCategory(catClean) &&
          existingCatLower.add(catClean.toLowerCase())) {
        await addCustomCategory(catClean);
        importedCategories++;
      }

      await addCredential(
        sitioWeb: cred.sitioWeb,
        loginUser: cred.loginUser,
        password: cred.password,
        categoria: (catClean == null || catClean.isEmpty) ? 'Otros' : catClean,
        notas: cred.notas,
      );
      if (id.isNotEmpty) existingIds.add(id);
      existingSignatures.add(sig);
      importedCredentials++;
    }

    return BackupImportSummary(
      importedCredentials: importedCredentials,
      skippedDuplicates: skippedDuplicates,
      importedCategories: importedCategories,
    );
  }
}
