import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import 'package:lockbox_mobile/controllers/auth_controller.dart';
import 'package:lockbox_mobile/models/auth_session.dart';
import 'package:lockbox_mobile/repositories/vault_repository.dart';
import 'package:lockbox_mobile/screens/migration_screen.dart';
import 'package:lockbox_mobile/services/android_device_identity_service.dart';
import 'package:lockbox_mobile/services/api_service.dart';
import 'package:lockbox_mobile/services/biometric_service.dart';
import 'package:lockbox_mobile/services/e2ee_api_service.dart';
import 'package:lockbox_mobile/services/e2ee_client_service.dart';
import 'package:lockbox_mobile/services/legacy_migration_service.dart';
import 'package:lockbox_mobile/services/token_storage_service.dart';

import 'stage2_helpers.dart';

/// Subclase aislada de AuthController para probar MigrationScreen en el teléfono
/// sin tocar `SecureStorageService` (namespace por defecto) de la cuenta principal.
class _IsolatedMigrationAuthController extends AuthController {
  int _isoProgress = 0;
  String? _isoStep;
  String? _isoRecoveryKey;

  _IsolatedMigrationAuthController({
    required super.api,
    required super.tokenStorage,
    required super.biometric,
    required super.vault,
    required super.e2eeClient,
  });

  @override
  int get migrationProgress => _isoProgress;

  @override
  String? get migrationStep => _isoStep;

  @override
  String? get pendingRecoveryKeyBackup => _isoRecoveryKey;

  @override
  void confirmRecoveryKeyBackedUp() {
    _isoRecoveryKey = null;
    notifyListeners();
  }

  @override
  Future<MigrationResult> migrateLegacyAccount({
    required String username,
    required String legacyPassword,
    String? newMasterPassword,
  }) async {
    _isoProgress = 0;
    _isoStep = 'Iniciando migración aislada...';
    notifyListeners();

    final res = await e2eeClient.migrateLegacyAccount(
      username: username,
      legacyPassword: legacyPassword,
      newMasterPassword: newMasterPassword,
      onProgress: (step, progress) {
        _isoStep = step;
        _isoProgress = progress;
        notifyListeners();
      },
    );

    _isoRecoveryKey = res.recoveryKeyHex;
    // Guardar solo en el tokenStorage aislado (jamás en SecureStorageService por defecto)
    await tokenStorage.saveSession(
      AuthSession(
        accessToken: res.accessToken,
        refreshToken: res.refreshToken,
        username: res.username,
      ),
    );
    notifyListeners();
    return res;
  }
}

/// ETAPA 2 — PRUEBA AISLADA DE MIGRACIÓN LEGADA FERNET -> E2EE EN TELÉFONO FÍSICO
/// Usa storageNamespace='lockbox_stage2_mig_isolated' y directorio SQLite temporal
/// sin tocar jamás la cuenta principal ni el FlutterSecureStorage por defecto.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const apiUrl = String.fromEnvironment(
    'LOCKBOX_API_URL',
    defaultValue: 'http://127.0.0.1:5000',
  );
  const migUser = String.fromEnvironment('STAGE2_MIG_USER');
  const migPwd = String.fromEnvironment('STAGE2_MIG_PWD');

  const isolatedStorage = FlutterSecureStorage(
    aOptions: AndroidOptions(
      storageNamespace: 'lockbox_stage2_mig_isolated',
      resetOnError: false,
    ),
  );

  testWidgets('Etapa 2 — Prueba fisica aislada de MigrationScreen Fernet -> E2EE', (tester) async {
    expect(migUser.isNotEmpty, isTrue);
    expect(migPwd.isNotEmpty, isTrue);

    final supportDir = await getApplicationSupportDirectory();
    final tempVaultDir = Directory(
      '${supportDir.path}/stage2_mig_isolated_${DateTime.now().millisecondsSinceEpoch}',
    );
    tempVaultDir.createSync(recursive: true);

    await isolatedStorage.deleteAll();

    final e2eeApi = E2EEApiService(baseUrl: apiUrl);
    final devId = AndroidDeviceIdentityService(storage: isolatedStorage);
    final tokStore = TokenStorageService(storage: isolatedStorage);
    final migSvc = LegacyMigrationService(api: e2eeApi, deviceIdentity: devId);
    final e2eeClient = E2EEClientService(
      api: e2eeApi,
      deviceIdentity: devId,
      tokenStorage: tokStore,
      migrationService: migSvc,
      customDbDirectory: tempVaultDir.path,
    );
    final isoAuth = _IsolatedMigrationAuthController(
      api: ApiService(),
      tokenStorage: tokStore,
      biometric: BiometricService(),
      vault: VaultRepository(),
      e2eeClient: e2eeClient,
    );

    try {
      await tester.pumpWidget(
        ChangeNotifierProvider<AuthController>.value(
          value: isoAuth,
          child: MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: const MigrationScreen(
              initialUsername: migUser,
              initialPassword: migPwd,
            ),
          ),
        ),
      );

      await pumpUntilFound(tester, find.text('Migrar cuenta a E2EE'));
      // Confirmar ausencia total de botones de purga
      expect(find.textContaining('Purgar'), findsNothing);
      expect(find.textContaining('purga'), findsNothing);

      await safeTap(tester, find.widgetWithText(FilledButton, 'Iniciar migración E2EE'));

      // Esperar finalización real (PBKDF2 600k en Isolate + Argon2id + PUSH + verificación)
      await pumpUntilFound(
        tester,
        find.text('¡Migración completada!'),
        timeout: const Duration(seconds: 60),
        debugLabel: 'Migracion completada',
      );

      expect(find.textContaining('2 credenciales migradas'), findsOneWidget);
      final rkWidget = tester.widget<SelectableText>(find.byType(SelectableText));
      expect((rkWidget.data ?? '').trim().length, equals(64));

      // Confirmar ausencia de controles de purga tras completar migración
      expect(find.textContaining('Purgar'), findsNothing);

      // Confirmar respaldo y verificar descifrado E2EE real de las 2 credenciales migradas
      await safeTap(tester, find.byType(CheckboxListTile));
      await safeTap(tester, find.widgetWithText(FilledButton, 'Ir a mi bóveda E2EE'));

      final decrypted = await e2eeClient.getCredentials();
      expect(decrypted.length, equals(2));
      final sites = decrypted.map((c) => c.sitioWeb).toSet();
      expect(sites.contains('legacy-bank.synth.test'), isTrue);
      expect(sites.contains('legacy-mail.synth.test'), isTrue);
      final pwds = decrypted.map((c) => c.password).toSet();
      expect(pwds.contains('LegacyBank#Secret11!'), isTrue);
      expect(pwds.contains('LegacyMail#Secret22!'), isTrue);

      // ignore: avoid_print
      print('[STAGE2_MIGRATION_ISOLATED] PASS 2 credenciales legadas Fernet migradas y descifradas en E2EE (0 purgas)');
    } finally {
      e2eeClient.close();
      e2eeApi.dispose();
      await isolatedStorage.deleteAll();
      if (tempVaultDir.existsSync()) {
        tempVaultDir.deleteSync(recursive: true);
      }
    }
  });
}
