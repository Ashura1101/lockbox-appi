import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:provider/provider.dart';

import 'package:lockbox_mobile/controllers/auth_controller.dart';
import 'package:lockbox_mobile/repositories/vault_repository.dart';
import 'package:lockbox_mobile/screens/add_credential_screen.dart';
import 'package:lockbox_mobile/screens/biometric_lock_screen.dart';
import 'package:lockbox_mobile/screens/credential_detail_screen.dart';
import 'package:lockbox_mobile/screens/login_screen.dart';
import 'package:lockbox_mobile/screens/migration_screen.dart';
import 'package:lockbox_mobile/screens/password_generator_dialog.dart';
import 'package:lockbox_mobile/screens/recovery_screen.dart';
import 'package:lockbox_mobile/screens/register_screen.dart';
import 'package:lockbox_mobile/screens/vault_screen.dart';
import 'package:lockbox_mobile/services/android_device_identity_service.dart';
import 'package:lockbox_mobile/services/api_service.dart';
import 'package:lockbox_mobile/services/biometric_service.dart';
import 'package:lockbox_mobile/services/e2ee_api_service.dart';
import 'package:lockbox_mobile/services/e2ee_client_service.dart';
import 'package:lockbox_mobile/services/token_storage_service.dart';

class _NoPromptBiometricService extends BiometricService {
  @override
  Future<bool> isBiometricAvailable() async => true;

  @override
  Future<bool> hasEnrolledBiometrics() async => false;

  @override
  Future<BiometricAuthResult> authenticateWithResult({
    String reason = 'Test',
  }) async =>
      BiometricAuthResult.notEnrolled;
}

Future<void> _pumpDialogCloseFrames(WidgetTester tester) async {
  await tester.pump();
  expect(tester.takeException(), isNull);
  await tester.pump(const Duration(milliseconds: 50));
  expect(tester.takeException(), isNull);
  await tester.pump(const Duration(milliseconds: 100));
  expect(tester.takeException(), isNull);
  await tester.pump(const Duration(milliseconds: 200));
  expect(tester.takeException(), isNull);
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 80)),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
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

  group('Anti-Pantalla-Roja: Ciclos de vida de diálogos y estrés de layout', () {
    late Directory tempDir;

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      tempDir = Directory.systemTemp.createTempSync('lockbox_ui_guard_');
    });

    tearDown(() {
      try {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    });

    AuthController buildAuthController() {
      final offlineClient = MockClient((_) async {
        throw const SocketException('Offline guard test');
      });
      final tokenStorage = TokenStorageService();
      final e2eeApi = E2EEApiService(
        baseUrl: 'http://127.0.0.1:5000',
        client: offlineClient,
      );
      final e2eeClient = E2EEClientService(
        api: e2eeApi,
        deviceIdentity: AndroidDeviceIdentityService(),
        tokenStorage: tokenStorage,
        customDbDirectory: tempDir.path,
      );
      return AuthController(
        api: ApiService(client: offlineClient),
        tokenStorage: tokenStorage,
        biometric: _NoPromptBiometricService(),
        vault: VaultRepository(),
        e2eeClient: e2eeClient,
      );
    }

    Widget wrapApp(
      AuthController auth,
      Widget home, {
      MediaQueryData? mediaQuery,
    }) {
      Widget app = ChangeNotifierProvider<AuthController>.value(
        value: auth,
        child: MaterialApp(
          theme: ThemeData(
            colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFF6366F1),
              brightness: Brightness.dark,
            ),
            useMaterial3: true,
          ),
          home: home,
        ),
      );
      if (mediaQuery != null) {
        app = MediaQuery(data: mediaQuery, child: app);
      }
      return app;
    }

    testWidgets(
      'AddCredentialScreen: crear, cancelar y descartar diálogo de categoría sin usar controller liberado',
      (tester) async {
        final auth = buildAuthController();
        addTearDown(() => auth.e2eeClient.close());
        await tester.runAsync(() async {
          await auth.register(
            username: 'ui_guard_quick_cat',
            masterPassword: 'GuardMasterPassword!2026',
          );
          await auth.completeRegistrationAfterBackup(enterVaultDirectly: true);
        });

        await tester.pumpWidget(wrapApp(auth, const AddCredentialScreen()));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // 1. Abrir diálogo '+' y crear categoría con validación vacía previa y foco activo
        await tester.tap(find.byTooltip('Nueva categoría'));
        await tester.pumpAndSettle();
        expect(find.text('Nueva categoría'), findsOneWidget);

        await tester.tap(find.widgetWithText(FilledButton, 'Crear'));
        await tester.pump();
        expect(find.text('Ingresa un nombre válido.'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.enterText(
          find.widgetWithText(TextField, 'Nombre de la categoría'),
          'Banca Personal',
        );
        await tester.tap(find.widgetWithText(FilledButton, 'Crear'));
        await _pumpDialogCloseFrames(tester);
        expect(find.text('Banca Personal'), findsOneWidget);

        // 2. Abrir diálogo '+' y cancelar
        await tester.tap(find.byTooltip('Nueva categoría'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'Nombre de la categoría'),
          'No Guardar',
        );
        await tester.tap(find.widgetWithText(TextButton, 'Cancelar'));
        await _pumpDialogCloseFrames(tester);
        expect(auth.customCategories, isNot(contains('No Guardar')));

        // 3. Abrir diálogo '+' y cerrar tocando fuera (barrierDismissible)
        await tester.tap(find.byTooltip('Nueva categoría'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'Nombre de la categoría'),
          'Barrier Dismiss',
        );
        await tester.tapAt(const Offset(5, 5));
        await _pumpDialogCloseFrames(tester);
        expect(auth.customCategories, isNot(contains('Barrier Dismiss')));
      },
    );

    testWidgets(
      'AddCredentialScreen: categorías largas (90 chars) y variantes mayúsculas/minúsculas sin overflow ni error de Dropdown',
      (tester) async {
        final auth = buildAuthController();
        addTearDown(() => auth.e2eeClient.close());
        final longCategory = 'Cat_${'X' * 86}';
        expect(longCategory.length, equals(90));
        await tester.runAsync(() async {
          await auth.register(
            username: 'ui_guard_long_cat',
            masterPassword: 'GuardMasterPassword!2026',
          );
          await auth.completeRegistrationAfterBackup(enterVaultDirectly: true);
          await auth.addCustomCategory(longCategory);
          await auth.addCredential(
            sitioWeb: 'banco-largo.test',
            loginUser: 'user@banco.test',
            password: 'SuperStrongPassword!2026',
            categoria: longCategory.toLowerCase(),
            notas: 'Variante en minusculas',
          );
        });

        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          wrapApp(
            auth,
            AddCredentialScreen(credential: auth.credentials.first),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.tap(find.byType(DropdownButtonFormField<String>));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tapAt(const Offset(5, 5));
        await _pumpDialogCloseFrames(tester);
      },
    );

    testWidgets(
      'VaultScreen: _ManageCategoriesDialog crear, renombrar (confirmar y cancelar), eliminar (confirmar y cancelar) y cerrar',
      (tester) async {
        final auth = buildAuthController();
        addTearDown(() => auth.e2eeClient.close());
        await tester.runAsync(() async {
          await auth.register(
            username: 'ui_guard_manage_cat',
            masterPassword: 'GuardMasterPassword!2026',
          );
          await auth.completeRegistrationAfterBackup(enterVaultDirectly: true);
        });

        await tester.pumpWidget(wrapApp(auth, const VaultScreen()));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Abrir diálogo de categorías
        final categoriesChip = find.widgetWithText(ActionChip, 'Categorías');
        await tester.ensureVisible(categoriesChip);
        await tester.pumpAndSettle();
        await tester.tap(categoriesChip);
        await tester.pumpAndSettle();
        expect(find.text('Categorías personalizadas'), findsOneWidget);

        // Crear categoría
        await tester.enterText(
          find.widgetWithText(TextField, 'Nueva categoría...'),
          'Inversiones',
        );
        await tester.tap(find.widgetWithText(FilledButton, 'Crear'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Inversiones'),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        // Renombrar -> cancelar
        await tester.tap(find.byTooltip('Renombrar'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'Nuevo nombre'),
          'Cancelada',
        );
        await tester.tap(find.widgetWithText(TextButton, 'Cancelar'));
        await _pumpDialogCloseFrames(tester);
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Inversiones'),
          ),
          findsOneWidget,
        );

        // Renombrar -> confirmar
        await tester.tap(find.byTooltip('Renombrar'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'Nuevo nombre'),
          'Portafolio VIP',
        );
        await tester.tap(find.widgetWithText(FilledButton, 'Renombrar'));
        await _pumpDialogCloseFrames(tester);
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Portafolio VIP'),
          ),
          findsOneWidget,
        );

        // Eliminar -> cancelar
        await tester.tap(find.byTooltip('Eliminar'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(TextButton, 'Cancelar'));
        await _pumpDialogCloseFrames(tester);
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Portafolio VIP'),
          ),
          findsOneWidget,
        );

        // Eliminar -> confirmar
        await tester.tap(find.byTooltip('Eliminar'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Eliminar'));
        await _pumpDialogCloseFrames(tester);
        expect(find.text('Portafolio VIP'), findsNothing);

        // Cerrar diálogo
        await tester.tap(find.widgetWithText(TextButton, 'Cerrar'));
        await _pumpDialogCloseFrames(tester);
      },
    );

    testWidgets(
      'PasswordGeneratorDialog: slider, todos los switches apagados, regenerar, cancelar y aceptar',
      (tester) async {
        String? picked;

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () async {
                      picked = await showPasswordGeneratorDialog(context);
                    },
                    child: const Text('Abrir gen'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Abrir -> mover slider -> apagar los 4 switches -> regenerar disabled -> reactivar -> cancelar
        await tester.tap(find.text('Abrir gen'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.drag(find.byType(Slider), const Offset(150, 0));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        for (final label in [
          'Mayúsculas (A-Z)',
          'Minúsculas (a-z)',
          'Números (0-9)',
          'Símbolos (!@#\$%^&*)',
        ]) {
          await tester.tap(find.widgetWithText(SwitchListTile, label));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }

        expect(find.text('Selecciona al menos un grupo'), findsOneWidget);
        final useBtn = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Usar esta contraseña'),
        );
        expect(useBtn.onPressed, isNull);

        await tester.tap(find.widgetWithText(TextButton, 'Cancelar'));
        await _pumpDialogCloseFrames(tester);
        expect(picked, isNull);

        // Abrir -> regenerar -> aceptar
        await tester.tap(find.text('Abrir gen'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Regenerar'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.widgetWithText(FilledButton, 'Usar esta contraseña'),
        );
        await _pumpDialogCloseFrames(tester);
        expect(picked, isNotNull);
        expect(picked!.isNotEmpty, isTrue);
      },
    );

    testWidgets(
      'Estrés de layout compacto (320x568, teclado 300px, TextScaler 1.3) en todas las pantallas',
      (tester) async {
        final auth = buildAuthController();
        addTearDown(() => auth.e2eeClient.close());
        await tester.runAsync(() async {
          await auth.register(
            username: 'ui_guard_layout',
            masterPassword: 'GuardMasterPassword!2026',
          );
        });
        final rk = auth.pendingRecoveryKeyBackup;
        expect(rk, isNotNull);

        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        const compactMq = MediaQueryData(
          size: Size(320, 568),
          devicePixelRatio: 1.0,
          viewInsets: EdgeInsets.only(bottom: 300),
          textScaler: TextScaler.linear(1.3),
        );

        // RegisterScreen mostrando la vista de Recovery Key
        await tester.pumpWidget(
          wrapApp(auth, const RegisterScreen(), mediaQuery: compactMq),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.runAsync(() async {
          await auth.completeRegistrationAfterBackup(enterVaultDirectly: true);
          await auth.addCredential(
            sitioWeb: 'layout-stress.lockbox.test',
            loginUser: 'compact_user@test.local',
            password: 'CompactPassword!2026',
            categoria: 'Bancos',
            notas: 'Nota de estrés compacto',
          );
        });
        final sampleCred = auth.credentials.first;

        final screens = <Widget>[
          const LoginScreen(),
          const RecoveryScreen(initialUsername: 'ui_guard_layout'),
          const MigrationScreen(initialUsername: 'ui_guard_layout'),
          const BiometricLockScreen(),
          const VaultScreen(),
          const AddCredentialScreen(),
          CredentialDetailScreen(credential: sampleCred),
        ];

        for (final screen in screens) {
          await tester.pumpWidget(wrapApp(auth, screen, mediaQuery: compactMq));
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: 'Excepción o overflow en ${screen.runtimeType}',
          );
        }

        // RegisterScreen en modo formulario limpio (sin Recovery Key pendiente)
        await tester.runAsync(() => auth.logout());
        await tester.pumpWidget(
          wrapApp(auth, const RegisterScreen(), mediaQuery: compactMq),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  });
}
