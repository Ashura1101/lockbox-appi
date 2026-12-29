import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:provider/provider.dart';

import 'package:lockbox_mobile/controllers/auth_controller.dart';
import 'package:lockbox_mobile/models/credential.dart';
import 'package:lockbox_mobile/repositories/vault_repository.dart';
import 'package:lockbox_mobile/screens/add_credential_screen.dart';
import 'package:lockbox_mobile/screens/biometric_lock_screen.dart';
import 'package:lockbox_mobile/screens/credential_detail_screen.dart';
import 'package:lockbox_mobile/screens/login_screen.dart';
import 'package:lockbox_mobile/screens/vault_screen.dart';
import 'package:lockbox_mobile/services/android_device_identity_service.dart';
import 'package:lockbox_mobile/services/api_service.dart';
import 'package:lockbox_mobile/services/biometric_service.dart';
import 'package:lockbox_mobile/services/e2ee_api_service.dart';
import 'package:lockbox_mobile/services/e2ee_client_service.dart';
import 'package:lockbox_mobile/services/e2ee_local_vault_service.dart';
import 'package:lockbox_mobile/services/token_storage_service.dart';
import 'package:lockbox_mobile/theme/app_theme.dart';
import 'package:lockbox_mobile/theme/theme_controller.dart';

class _DesktopTestBiometric extends BiometricService {
  @override
  Future<bool> isBiometricAvailable() async => false;

  @override
  Future<bool> hasEnrolledBiometrics() async => false;
}

class _BiometricAvailableDesktop extends BiometricService {
  @override
  Future<bool> isBiometricAvailable() async => true;

  @override
  Future<bool> hasEnrolledBiometrics() async => true;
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

  group('Windows Desktop Performance & Layout Optimization', () {
    late Directory tempDir;

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      tempDir = Directory.systemTemp.createTempSync('lockbox_win_opt_');
    });

    tearDown(() {
      try {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    });

    AuthController buildIsolatedAuth() {
      final offlineClient = MockClient((_) async {
        throw const SocketException('Offline desktop test');
      });
      final tokenStorage = TokenStorageService();
      final e2eeClient = E2EEClientService(
        api: E2EEApiService(
          baseUrl: 'http://127.0.0.1:5000',
          client: offlineClient,
        ),
        deviceIdentity: AndroidDeviceIdentityService(),
        tokenStorage: tokenStorage,
        customDbDirectory: tempDir.path,
      );
      return AuthController(
        api: ApiService(client: offlineClient),
        tokenStorage: tokenStorage,
        biometric: _DesktopTestBiometric(),
        vault: VaultRepository(),
        e2eeClient: e2eeClient,
      );
    }

    Widget wrapWithApp(AuthController auth, Widget home) {
      final themeController = ThemeController(ThemeMode.dark);
      return MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthController>.value(value: auth),
        ],
        child: LockboxThemeScope(
          controller: themeController,
          child: MaterialApp(
            theme: LockboxTheme.light(),
            darkTheme: LockboxTheme.dark(),
            themeMode: ThemeMode.dark,
            home: home,
          ),
        ),
      );
    }

    void expectWithinViewport(
      WidgetTester tester,
      Finder finder,
      Size viewport,
    ) {
      expect(finder, findsOneWidget);
      final rect = tester.getRect(finder);
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.top, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(viewport.width + 0.5));
      expect(rect.bottom, lessThanOrEqualTo(viewport.height + 0.5));
    }

    test('Isolate batch decryption preserves exact compatibility across reopen',
        () async {
      final dbPath = '${tempDir.path}/vault_iso.db';
      const password = 'MasterPass#2026!Iso';

      final init = await E2EELocalVaultService.initializeNewVault(
        dbPath: dbPath,
        usuarioId: 'user-iso-1',
        username: 'usuario_iso',
        masterPassword: password,
        deviceId: 'dev-win-1',
      );
      final vault = init.vault;

      final expected = <Map<String, String>>[];
      for (var i = 0; i < 10; i++) {
        final site = 'servicio-$i.example.com';
        final user = 'cuenta_$i@correo.local';
        final pass = 'Clav€Segura#$i!${i * 7}';
        final cat = i.isEven ? 'Bancos' : 'Servidores';
        final notes = 'Nota cifrada con acentos áéíóú ñ #$i';
        await vault.addCredential(
          sitioWeb: site,
          loginUser: user,
          password: pass,
          categoria: cat,
          notas: notes,
        );
        expected.add({
          'sitio_web': site,
          'login_user': user,
          'password': pass,
          'categoria': cat,
          'notas': notes,
        });
      }

      final isoList = await vault.listCredentials(useIsolate: true);
      final syncList = await vault.listCredentials(useIsolate: false);

      expect(isoList.length, 10);
      expect(syncList.length, 10);

      for (var i = 0; i < isoList.length; i++) {
        expect(isoList[i]['id'], equals(syncList[i]['id']));
        expect(isoList[i]['sitio_web'], equals(syncList[i]['sitio_web']));
        expect(isoList[i]['login_user'], equals(syncList[i]['login_user']));
        expect(isoList[i]['password'], equals(syncList[i]['password']));
        expect(isoList[i]['categoria'], equals(syncList[i]['categoria']));
        expect(isoList[i]['notas'], equals(syncList[i]['notas']));
      }

      vault.close();

      final reopened = await E2EELocalVaultService.openVault(
        dbPath: dbPath,
        masterPassword: password,
        username: 'usuario_iso',
      );
      final reopenedList = await reopened.listCredentials(useIsolate: true);
      expect(reopenedList.length, 10);
      for (final exp in expected) {
        final found = reopenedList.firstWhere(
          (item) => item['sitio_web'] == exp['sitio_web'],
        );
        expect(found['login_user'], equals(exp['login_user']));
        expect(found['password'], equals(exp['password']));
        expect(found['categoria'], equals(exp['categoria']));
        expect(found['notas'], equals(exp['notas']));
      }
      reopened.close();
    });

    test('AuthController in-memory CRUD stays 100% consistent with SQLite',
        () async {
      final auth = buildIsolatedAuth();
      await auth.register(
        username: 'desktop_crud',
        masterPassword: 'DesktopPass#2026!',
        preferLocalOnly: true,
      );
      await auth.completeRegistrationAfterBackup(enterVaultDirectly: true);

      for (var i = 0; i < 6; i++) {
        await auth.addCredential(
          sitioWeb: 'site$i.com',
          loginUser: 'user$i',
          password: 'Pass#$i!2026',
          categoria: 'Trabajo',
          notas: 'nota $i',
        );
      }
      expect(auth.credentials.length, 6);

      final target = auth.credentials.firstWhere((c) => c.sitioWeb == 'site2.com');
      await auth.updateCredential(
        id: target.id,
        sitioWeb: 'site2-updated.com',
        loginUser: 'user2-updated',
        password: 'NewPass#2026!',
        categoria: 'Bancos',
        notas: 'nota actualizada',
      );
      final updatedInMem =
          auth.credentials.firstWhere((c) => c.id == target.id);
      expect(updatedInMem.sitioWeb, 'site2-updated.com');
      expect(updatedInMem.loginUser, 'user2-updated');
      expect(updatedInMem.password, 'NewPass#2026!');
      expect(updatedInMem.categoria, 'Bancos');
      expect(updatedInMem.notas, 'nota actualizada');

      final toDelete =
          auth.credentials.firstWhere((c) => c.sitioWeb == 'site4.com');
      await auth.deleteCredential(toDelete.id);
      expect(auth.credentials.length, 5);
      expect(auth.credentials.any((c) => c.id == toDelete.id), isFalse);

      final snapshot = List<Credential>.from(auth.credentials);
      await auth.loadCredentials();
      expect(auth.credentials.length, snapshot.length);
      for (final memCred in snapshot) {
        final dbCred = auth.credentials.firstWhere((c) => c.id == memCred.id);
        expect(dbCred.sitioWeb, memCred.sitioWeb);
        expect(dbCred.loginUser, memCred.loginUser);
        expect(dbCred.password, memCred.password);
        expect(dbCred.categoria, memCred.categoria);
        expect(dbCred.notas, memCred.notas);
      }

      auth.e2eeClient.close();
    });

    for (final size in const [
      Size(900, 650),
      Size(1024, 720),
      Size(1280, 720),
      Size(800, 600),
    ]) {
      testWidgets(
          'Desktop viewport ${size.width.toInt()}x${size.height.toInt()} has zero overflow and visible controls',
          (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        late AuthController auth;
        await tester.runAsync(() async {
          auth = buildIsolatedAuth();
          await auth.register(
            username: 'desktop_layout',
            masterPassword: 'DesktopPass#2026!',
            preferLocalOnly: true,
          );
          await auth.completeRegistrationAfterBackup(enterVaultDirectly: true);
          await auth.addCustomCategory('Servidores Casa');
          for (var i = 0; i < 12; i++) {
            await auth.addCredential(
              sitioWeb: 'servicio-desktop-$i.example.org',
              loginUser: 'admin_$i@empresa.local',
              password: 'UltraPass#$i!2026',
              categoria: i.isEven ? 'Trabajo' : 'Servidores Casa',
              notas: 'Nota $i',
            );
          }
        });

        // 1. LoginScreen
        await tester.pumpWidget(wrapWithApp(auth, const LoginScreen()));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expectWithinViewport(
          tester,
          find.widgetWithText(FilledButton, 'Iniciar sesión'),
          size,
        );
        expectWithinViewport(
          tester,
          find.text('¿No tienes cuenta? Regístrate'),
          size,
        );

        // 2. VaultScreen (chips en Wrap, grilla, FAB, botones topbar)
        await tester.pumpWidget(wrapWithApp(auth, const VaultScreen()));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expectWithinViewport(
          tester,
          find.byTooltip('Sincronizar con PC'),
          size,
        );
        expectWithinViewport(
          tester,
          find.byTooltip('Opciones de bóveda'),
          size,
        );
        expectWithinViewport(
          tester,
          find.byType(FloatingActionButton),
          size,
        );
        expectWithinViewport(tester, find.text('Servidores Casa'), size);

        // Abrir diálogo de Categorías personalizadas
        await tester.tap(find.text('Categorías'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expectWithinViewport(tester, find.text('Cerrar'), size);
        await tester.tap(find.text('Cerrar'));
        await tester.pumpAndSettle();

        // 3. CredentialDetailScreen
        await tester.pumpWidget(
          wrapWithApp(
            auth,
            CredentialDetailScreen(credential: auth.credentials.first),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expectWithinViewport(tester, find.text('Mostrar'), size);
        expectWithinViewport(tester, find.text('Copiar clave'), size);

        // 4. AddCredentialScreen + PasswordGeneratorDialog
        await tester.pumpWidget(wrapWithApp(auth, const AddCredentialScreen()));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(find.byTooltip('Generar contraseña segura'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expectWithinViewport(tester, find.text('Usar esta contraseña'), size);
        expectWithinViewport(tester, find.text('Cancelar'), size);

        await tester.tap(find.text('Frase temática'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expectWithinViewport(tester, find.text('Usar esta contraseña'), size);
        expectWithinViewport(tester, find.text('Cancelar'), size);
        await tester.tap(find.text('Cancelar'));
        await tester.pumpAndSettle();

        auth.e2eeClient.close();
      });
    }

    testWidgets(
        'LoginScreen with Windows Hello and error banner fits 1280x660 without clipping footer links',
        (tester) async {
      const viewport = Size(1280, 660);
      tester.view.physicalSize = viewport;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final offlineClient = MockClient((_) async {
        throw const SocketException('Offline desktop test');
      });
      final tokenStorage = TokenStorageService();
      final e2eeClient = E2EEClientService(
        api: E2EEApiService(
          baseUrl: 'http://127.0.0.1:5000',
          client: offlineClient,
        ),
        deviceIdentity: AndroidDeviceIdentityService(),
        tokenStorage: tokenStorage,
        customDbDirectory: tempDir.path,
      );
      final auth = AuthController(
        api: ApiService(client: offlineClient),
        tokenStorage: tokenStorage,
        biometric: _BiometricAvailableDesktop(),
        vault: VaultRepository(),
        e2eeClient: e2eeClient,
      );
      addTearDown(() => auth.e2eeClient.close());

      await tester.pumpWidget(wrapWithApp(auth, const LoginScreen()));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).at(0), 'yeferpan');
      await tester.enterText(find.byType(TextField).at(1), 'secretpass');
      await tester.tap(find.widgetWithText(FilledButton, 'Iniciar sesión'));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expectWithinViewport(
        tester,
        find.text('Recuperar cuenta con Recovery Key'),
        viewport,
      );
      expectWithinViewport(
        tester,
        find.text('Migrar cuenta legada a E2EE'),
        viewport,
      );
    });

    testWidgets(
        'Offline-First startup and unlock succeed 100% locally when network fails',
        (tester) async {
      late AuthController seedAuth;
      await tester.runAsync(() async {
        seedAuth = buildIsolatedAuth();
        await seedAuth.register(
          username: 'offline_user',
          masterPassword: 'OfflinePass#2026!',
          preferLocalOnly: true,
        );
        await seedAuth.completeRegistrationAfterBackup(
          enterVaultDirectly: true,
        );
        await seedAuth.addCredential(
          sitioWeb: 'banco.local',
          loginUser: 'cliente@banco.local',
          password: 'BancoPass#2026!',
          categoria: 'Bancos',
        );
        await seedAuth.addCredential(
          sitioWeb: 'correo.local',
          loginUser: 'user@correo.local',
          password: 'CorreoPass#2026!',
          categoria: 'Correo',
        );
        await seedAuth.logout();
        seedAuth.e2eeClient.close();
      });

      var httpCalls = 0;
      final failingNetClient = MockClient((_) async {
        httpCalls++;
        throw const SocketException('Network unreachable');
      });
      final tokenStorage = TokenStorageService();
      final offlineClient = E2EEClientService(
        api: E2EEApiService(
          baseUrl: 'http://127.0.0.1:5000',
          client: failingNetClient,
        ),
        deviceIdentity: AndroidDeviceIdentityService(),
        tokenStorage: tokenStorage,
        customDbDirectory: tempDir.path,
      );
      final auth = AuthController(
        api: ApiService(client: failingNetClient),
        tokenStorage: tokenStorage,
        biometric: _DesktopTestBiometric(),
        vault: VaultRepository(),
        e2eeClient: offlineClient,
      );
      addTearDown(() => auth.e2eeClient.close());

      await tester.pumpWidget(wrapWithApp(auth, const LoginScreen()));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).at(0), 'offline_user');
      await tester.enterText(find.byType(TextField).at(1), 'OfflinePass#2026!');
      await tester.tap(find.widgetWithText(FilledButton, 'Iniciar sesión'));
      await tester.pump();
      for (int i = 0; i < 60 && !auth.isAuthenticated; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(httpCalls, equals(0));
      expect(auth.isAuthenticated, isTrue);
      expect(auth.isLocked, isFalse);
      expect(find.textContaining('Sin conexión a internet'), findsNothing);

      await tester.pumpWidget(wrapWithApp(auth, const VaultScreen()));
      await tester.pumpAndSettle();
      expect(find.text('banco.local'), findsOneWidget);
      expect(find.text('correo.local'), findsOneWidget);

      auth.lock();
      await tester.pumpWidget(wrapWithApp(auth, const BiometricLockScreen()));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'OfflinePass#2026!');
      await tester.tap(find.text('Desbloquear bóveda'));
      await tester.pump();
      for (int i = 0; i < 60 && auth.isLocked; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(httpCalls, equals(0));
      expect(auth.isLocked, isFalse);
      expect(find.textContaining('Sin conexión a internet'), findsNothing);
    });

    testWidgets(
        'Missing local user without network shows clear local message instead of internet error',
        (tester) async {
      final failingNetClient = MockClient((_) async {
        throw const SocketException('Network unreachable');
      });
      final tokenStorage = TokenStorageService();
      final offlineClient = E2EEClientService(
        api: E2EEApiService(
          baseUrl: 'http://127.0.0.1:5000',
          client: failingNetClient,
        ),
        deviceIdentity: AndroidDeviceIdentityService(),
        tokenStorage: tokenStorage,
        customDbDirectory: tempDir.path,
      );
      final auth = AuthController(
        api: ApiService(client: failingNetClient),
        tokenStorage: tokenStorage,
        biometric: _DesktopTestBiometric(),
        vault: VaultRepository(),
        e2eeClient: offlineClient,
      );
      addTearDown(() => auth.e2eeClient.close());

      await tester.pumpWidget(wrapWithApp(auth, const LoginScreen()));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byType(TextField).at(0),
        'usuario_inexistente',
      );
      await tester.enterText(find.byType(TextField).at(1), 'Pass#2026!');
      await tester.tap(find.widgetWithText(FilledButton, 'Iniciar sesión'));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Sin conexión a internet'), findsNothing);
      expect(
        find.textContaining('No se encontró una bóveda local'),
        findsOneWidget,
      );
    });
  });
}
