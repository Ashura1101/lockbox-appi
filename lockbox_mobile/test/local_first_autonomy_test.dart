import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:provider/provider.dart';

import 'package:lockbox_mobile/controllers/auth_controller.dart';
import 'package:lockbox_mobile/repositories/vault_repository.dart';
import 'package:lockbox_mobile/screens/vault_screen.dart';
import 'package:lockbox_mobile/services/android_device_identity_service.dart';
import 'package:lockbox_mobile/services/api_service.dart';
import 'package:lockbox_mobile/services/biometric_service.dart';
import 'package:lockbox_mobile/services/e2ee_api_service.dart';
import 'package:lockbox_mobile/services/e2ee_client_service.dart';
import 'package:lockbox_mobile/services/e2ee_local_vault_service.dart';
import 'package:lockbox_mobile/services/token_storage_service.dart';

class _StubBiometricService extends BiometricService {
  @override
  Future<bool> isBiometricAvailable() async => true;

  @override
  Future<bool> hasEnrolledBiometrics() async => true;

  @override
  Future<BiometricAuthResult> authenticateWithResult({
    String reason = 'Test',
  }) async =>
      BiometricAuthResult.authenticated;
}

void main() {
  setUpAll(() {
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
    }
  });

  TestWidgetsFlutterBinding.ensureInitialized();

  group('Arquitectura 100% Local-First (Cero Render / Cero Nube)', () {
    late Directory tempDir;
    late int httpCallsCount;

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      tempDir = Directory.systemTemp.createTempSync('lockbox_local_first_');
      httpCallsCount = 0;
    });

    tearDown(() {
      try {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    });

    AuthController createOfflineAuthController() {
      // Cliente HTTP que falla inmediatamente y contabiliza cualquier intento de red
      final failClient = MockClient((request) async {
        httpCallsCount++;
        throw const SocketException('PC no conectada');
      });

      final tokenStorage = TokenStorageService();
      final e2eeApi = E2EEApiService(
        baseUrl: 'http://127.0.0.1:5000',
        client: failClient,
      );
      final e2eeClient = E2EEClientService(
        api: e2eeApi,
        deviceIdentity: AndroidDeviceIdentityService(),
        tokenStorage: tokenStorage,
        customDbDirectory: tempDir.path,
      );

      return AuthController(
        api: ApiService(client: failClient),
        tokenStorage: tokenStorage,
        biometric: _StubBiometricService(),
        vault: VaultRepository(),
        e2eeClient: e2eeClient,
      );
    }

    test('1. Registro 100% local, credenciales y categorías cifradas, login local y rechazo de clave errónea (0 HTTP)', () async {
      final auth = createOfflineAuthController();
      const uname = 'local_owner_01';
      const pwd = 'LocalMaster#2026!Zero';

      // Registro 100% local sin servidor
      final recoveryKey = await auth.register(
        username: uname,
        masterPassword: pwd,
      );
      expect(recoveryKey.length, equals(64));
      expect(RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(recoveryKey), isTrue);
      expect(httpCallsCount, equals(0));

      // Bandera para futura sincronización bootstrap con PC
      expect(
        auth.e2eeClient.vault?.getMetaFlag(
          E2EELocalVaultService.metaNeedsPcBootstrapKey,
        ),
        equals('1'),
      );

      // Confirmar respaldo y entrar directo a bóveda
      await auth.completeRegistrationAfterBackup(enterVaultDirectly: true);
      expect(auth.isAuthenticated, isTrue);
      expect(auth.syncStatus, equals(VaultSyncStatus.localProtected));
      expect(auth.syncStatusLabel, equals('Bóveda local protegida'));

      // Rechaza duplicado local con mismo username
      await expectLater(
        () => auth.e2eeClient.register(
          username: uname,
          masterPassword: pwd,
          preferLocalOnly: true,
        ),
        throwsA(isA<E2EEClientException>()),
      );

      // Crear categoría personalizada y credencial en SQLite local (0 HTTP)
      await auth.addCustomCategory('CajaFuerteLocal');
      await auth.addCredential(
        sitioWeb: 'bancolocal.priv',
        loginUser: 'titular@local',
        password: 'BancoLocal#Password77!',
        categoria: 'CajaFuerteLocal',
        notas: 'Token fisico en casa',
      );
      expect(httpCallsCount, equals(0));
      expect(auth.syncStatusLabel, equals('Bóveda local protegida'));

      // Verificar forense: 0 texto plano en SQLite
      final dbPath = await auth.e2eeClient.resolveDbPath(uname);
      final dump = latin1.decode(File(dbPath).readAsBytesSync());
      expect(dump.contains('CajaFuerteLocal'), isFalse);
      expect(dump.contains('BancoLocal#Password77!'), isFalse);
      expect(dump.contains('Token fisico en casa'), isFalse);

      // Cerrar sesión y verificar rechazo de clave errónea + login local válido (0 HTTP)
      await auth.logout();
      expect(auth.isAuthenticated, isFalse);

      await expectLater(
        () => auth.login(
          username: uname,
          masterPassword: 'WrongPassword#000',
        ),
        throwsA(isA<AuthenticationFailedException>()),
      );

      final loginOk = await auth.login(
        username: uname,
        masterPassword: pwd,
        enableBiometric: true,
      );
      expect(loginOk.isE2EE, isTrue);
      expect(loginOk.isOffline, isTrue);
      expect(httpCallsCount, equals(0));
      expect(auth.credentials.single.sitioWeb, equals('bancolocal.priv'));
      expect(auth.allCategories, contains('CajaFuerteLocal'));

      await auth.logout(clearBiometric: true);
    });

    test('2. Recuperación 100% local con Recovery Key sin servidor conserva credenciales y categorías cifradas', () async {
      final auth = createOfflineAuthController();
      const uname = 'local_recover_01';
      const oldPwd = 'OldLocalMaster#2026!';
      const newPwd = r'NewLocalMaster#2026$';

      final recoveryKey = await auth.register(
        username: uname,
        masterPassword: oldPwd,
      );
      await auth.completeRegistrationAfterBackup(enterVaultDirectly: true);

      await auth.addCustomCategory('ServidoresCasa');
      await auth.addCredential(
        sitioWeb: 'nas.home.lan',
        loginUser: 'admin_nas',
        password: 'NasStrongPassword#99',
        categoria: 'ServidoresCasa',
        notas: 'RAID5 respaldo local',
      );
      expect(await auth.setBiometricUnlockEnabled(true), isTrue);
      await auth.logout();

      // Recovery Key errónea debe rechazarse
      const wrongRk = '00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff';
      await expectLater(
        () => auth.recoverAccount(
          username: uname,
          recoveryKeyHex: wrongRk,
          newMasterPassword: newPwd,
        ),
        throwsA(isA<E2EEClientException>()),
      );

      // Recovery Key válida recupera la bóveda 100% local (0 HTTP)
      final recRes = await auth.recoverAccount(
        username: uname,
        recoveryKeyHex: recoveryKey,
        newMasterPassword: newPwd,
      );
      expect(recRes.isLocalOnly, isTrue);
      expect(httpCallsCount, equals(0));
      expect(auth.isAuthenticated, isTrue);
      expect(auth.syncStatusLabel, equals('Bóveda local protegida'));
      expect(auth.credentials.single.sitioWeb, equals('nas.home.lan'));
      expect(auth.credentials.single.password, equals('NasStrongPassword#99'));
      expect(auth.allCategories, contains('ServidoresCasa'));

      // El vínculo biométrico anterior debe quedar limpiado tras rotación
      expect(await auth.tokenStorage.getBiometricVekHex(uname), isNull);

      // Cerrar sesión: contraseña antigua rechazada, nueva vigente aceptada
      await auth.logout();
      await expectLater(
        () => auth.login(username: uname, masterPassword: oldPwd),
        throwsA(isA<AuthenticationFailedException>()),
      );

      final relogin = await auth.login(username: uname, masterPassword: newPwd);
      expect(relogin.isE2EE, isTrue);
      expect(auth.credentials.single.notas, equals('RAID5 respaldo local'));
      expect(auth.allCategories, contains('ServidoresCasa'));
      expect(httpCallsCount, equals(0));

      await auth.logout(clearBiometric: true);
    });

    testWidgets('3. VaultScreen muestra "Bóveda local protegida" y aviso amigable al pulsar "Sincronizar con PC" sin PC', (tester) async {
      final auth = createOfflineAuthController();
      await tester.runAsync(() async {
        await auth.register(
          username: 'ux_local_user',
          masterPassword: 'UxLocalMaster#2026!',
        );
        await auth.completeRegistrationAfterBackup(enterVaultDirectly: true);
        await auth.addCredential(
          sitioWeb: 'privado.local',
          loginUser: 'user@local',
          password: 'PrivadoPassword#1!',
        );
      });

      await tester.pumpWidget(
        ChangeNotifierProvider<AuthController>.value(
          value: auth,
          child: MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: const VaultScreen(),
          ),
        ),
      );
      await tester.runAsync(() async => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();

      // Estado normal local: "Bóveda local protegida" (nunca "Sin conexión") y 0 llamadas HTTP automáticas
      expect(find.text('Bóveda local protegida'), findsOneWidget);
      expect(find.textContaining('Sin conexión'), findsNothing);
      expect(httpCallsCount, equals(0));

      // Pulsar manualmente "Sincronizar con PC" sin PC conectada
      await tester.tap(find.byTooltip('Sincronizar con PC'));
      await tester.runAsync(() async => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pumpAndSettle();

      expect(httpCallsCount, greaterThan(0));
      expect(
        find.text(
          'PC no detectada en el puente local. Tus contraseñas siguen guardadas y protegidas en este teléfono.',
        ),
        findsOneWidget,
      );
      expect(find.text('Bóveda local protegida'), findsOneWidget);

      await tester.runAsync(() => auth.logout(clearBiometric: true));
    });
  });
}
