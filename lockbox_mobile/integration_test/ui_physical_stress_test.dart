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
import 'package:lockbox_mobile/screens/biometric_lock_screen.dart';
import 'package:lockbox_mobile/screens/vault_screen.dart';
import 'package:lockbox_mobile/services/android_device_identity_service.dart';
import 'package:lockbox_mobile/services/api_service.dart';
import 'package:lockbox_mobile/services/biometric_service.dart';
import 'package:lockbox_mobile/services/e2ee_api_service.dart';
import 'package:lockbox_mobile/services/e2ee_client_service.dart';
import 'package:lockbox_mobile/services/token_storage_service.dart';

class _NoPromptBiometricService extends BiometricService {
  @override
  Future<bool> isBiometricAvailable() async => false;

  @override
  Future<bool> hasEnrolledBiometrics() async => false;
}

Future<void> _pumpAndAssertClean(
  WidgetTester tester, {
  Duration? duration,
}) async {
  if (duration != null) {
    await tester.pump(duration);
  } else {
    await tester.pump();
  }
  expect(tester.takeException(), isNull);
}

Future<void> _closeDialogClean(WidgetTester tester) async {
  await _pumpAndAssertClean(tester);
  await _pumpAndAssertClean(tester, duration: const Duration(milliseconds: 60));
  await _pumpAndAssertClean(tester, duration: const Duration(milliseconds: 120));
  await _pumpAndAssertClean(tester, duration: const Duration(milliseconds: 220));
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

Future<void> _safeTap(WidgetTester tester, Finder finder) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pump(const Duration(milliseconds: 100));
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 100));
  await tester.tap(finder);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const isolatedStorage = FlutterSecureStorage(
    aOptions: AndroidOptions(
      storageNamespace: 'lockbox_ui_stress_isolated',
      resetOnError: false,
    ),
  );

  testWidgets(
    'Estrés físico UI en Impeller (aislado): categorías, generador, CRUD, bloqueo y desbloqueo',
    (tester) async {
      final supportDir = await getApplicationSupportDirectory();
      final tempVaultDir = Directory(
        '${supportDir.path}/ui_stress_isolated_${DateTime.now().millisecondsSinceEpoch}',
      );
      tempVaultDir.createSync(recursive: true);

      await isolatedStorage.deleteAll();

      final tokenStorage = TokenStorageService(storage: isolatedStorage);
      final devIdentity = AndroidDeviceIdentityService(storage: isolatedStorage);
      final e2eeApi = E2EEApiService(baseUrl: 'http://127.0.0.1:5000');
      final e2eeClient = E2EEClientService(
        api: e2eeApi,
        deviceIdentity: devIdentity,
        tokenStorage: tokenStorage,
        customDbDirectory: tempVaultDir.path,
      );
      final auth = AuthController(
        api: ApiService(),
        tokenStorage: tokenStorage,
        biometric: _NoPromptBiometricService(),
        vault: VaultRepository(),
        e2eeClient: e2eeClient,
      );

      const synthUser = 'stress_ui_isolated';
      const synthPwd = 'StressMasterPass!2026';

      try {
        // Registrar e inicializar bóveda en el namespace aislado SIN tocar SecureStorageService por defecto
        final reg = await e2eeClient.register(
          username: synthUser,
          masterPassword: synthPwd,
          preferLocalOnly: true,
        );
        await tokenStorage.saveSession(
          AuthSession(
            accessToken: reg.accessToken,
            refreshToken: reg.refreshToken,
            username: reg.username,
          ),
        );
        e2eeClient.lock();
        await auth.restoreSession();

        await tester.pumpWidget(
          ChangeNotifierProvider<AuthController>.value(
            value: auth,
            child: MaterialApp(
              theme: ThemeData(
                colorScheme: ColorScheme.fromSeed(
                  seedColor: const Color(0xFF6366F1),
                  brightness: Brightness.dark,
                ),
                useMaterial3: true,
              ),
              home: Consumer<AuthController>(
                builder: (_, ctrl, __) => ctrl.isLocked
                    ? const BiometricLockScreen()
                    : const VaultScreen(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        // Desbloquear la bóveda aislada recién creada desde BiometricLockScreen
        expect(find.text('Bóveda bloqueada'), findsOneWidget);
        await tester.enterText(
          find.widgetWithText(TextField, 'Contraseña maestra'),
          synthPwd,
        );
        await _safeTap(
          tester,
          find.widgetWithText(FilledButton, 'Desbloquear bóveda'),
        );
        await tester.pumpAndSettle();
        expect(find.text('Mi Bóveda'), findsOneWidget);
        expect(find.text('Bóveda local protegida'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // 1. VaultScreen -> AddCredentialScreen -> '+' Nueva categoría (crear y cancelar)
        await _safeTap(tester, find.byType(FloatingActionButton));
        await tester.pumpAndSettle();
        expect(find.text('Nueva credencial'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await _safeTap(tester, find.byTooltip('Nueva categoría'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'Nombre de la categoría'),
          'Finanzas Test',
        );
        await tester.tap(find.widgetWithText(FilledButton, 'Crear'));
        await _closeDialogClean(tester);
        expect(find.text('Finanzas Test'), findsOneWidget);

        await _safeTap(tester, find.byTooltip('Nueva categoría'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'Nombre de la categoría'),
          'Cancelar Test',
        );
        await tester.tap(find.widgetWithText(TextButton, 'Cancelar'));
        await _closeDialogClean(tester);

        // 2. PasswordGeneratorDialog -> regenerar -> aceptar
        await _safeTap(tester, find.byTooltip('Generar contraseña segura'));
        await tester.pumpAndSettle();
        await tester.drag(find.byType(Slider), const Offset(100, 0));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Regenerar'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.widgetWithText(FilledButton, 'Usar esta contraseña'),
        );
        await _closeDialogClean(tester);

        // 3. Guardar credencial
        await tester.enterText(
          find.widgetWithText(TextField, 'Sitio web / aplicación'),
          'stress-bank.test',
        );
        await tester.enterText(
          find.widgetWithText(TextField, 'Usuario / correo'),
          'stress@test.local',
        );
        await tester.enterText(
          find.widgetWithText(TextField, 'Notas (opcional)'),
          'Nota física estrés Impeller',
        );
        await _safeTap(
          tester,
          find.widgetWithText(FilledButton, 'Guardar credencial'),
        );
        await tester.pumpAndSettle();
        expect(find.text('stress-bank.test'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // 4. CredentialDetailScreen -> Editar credencial
        await _safeTap(tester, find.text('stress-bank.test'));
        await tester.pumpAndSettle();
        expect(find.text('Detalle de credencial'), findsOneWidget);
        await _safeTap(tester, find.byTooltip('Editar credencial'));
        await tester.pumpAndSettle();
        expect(find.text('Editar Credencial'), findsOneWidget);
        await tester.enterText(
          find.widgetWithText(TextField, 'Notas (opcional)'),
          'Nota editada estrés Impeller',
        );
        await _safeTap(
          tester,
          find.widgetWithText(FilledButton, 'Guardar Cambios'),
        );
        await tester.pumpAndSettle();
        expect(find.text('Nota editada estrés Impeller'), findsOneWidget);
        await _safeTap(tester, find.byType(BackButton));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // 5. _ManageCategoriesDialog (crear, renombrar, eliminar)
        await _safeTap(tester, find.widgetWithText(ActionChip, 'Categorías'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'Nueva categoría...'),
          'Salud Test',
        );
        await tester.tap(find.widgetWithText(FilledButton, 'Crear'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Salud Test'),
          ),
          findsOneWidget,
        );

        await tester.tap(find.byTooltip('Renombrar').last);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'Nuevo nombre'),
          'Salud Renombrada',
        );
        await tester.tap(find.widgetWithText(FilledButton, 'Renombrar'));
        await _closeDialogClean(tester);
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Salud Renombrada'),
          ),
          findsOneWidget,
        );

        await tester.tap(find.byTooltip('Eliminar').last);
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Eliminar'));
        await _closeDialogClean(tester);
        expect(find.text('Salud Renombrada'), findsNothing);

        await tester.tap(find.widgetWithText(TextButton, 'Cerrar'));
        await _closeDialogClean(tester);

        // 6. Bloquear y desbloquear bóveda
        await _safeTap(tester, find.byTooltip('Bloquear bóveda'));
        await tester.pumpAndSettle();
        expect(find.text('Bóveda bloqueada'), findsOneWidget);
        await tester.enterText(
          find.widgetWithText(TextField, 'Contraseña maestra'),
          synthPwd,
        );
        await _safeTap(
          tester,
          find.widgetWithText(FilledButton, 'Desbloquear bóveda'),
        );
        await tester.pumpAndSettle();
        expect(find.text('Mi Bóveda'), findsOneWidget);
        expect(find.text('stress-bank.test'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // ignore: avoid_print
        print('[UI_PHYSICAL_STRESS] PASS_ALL_FLOWS_ZERO_EXCEPTIONS');
      } finally {
        e2eeClient.close();
        e2eeApi.dispose();
        await isolatedStorage.deleteAll();
        if (tempVaultDir.existsSync()) {
          tempVaultDir.deleteSync(recursive: true);
        }
      }
    },
  );
}
