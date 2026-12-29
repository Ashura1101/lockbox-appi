import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:provider/provider.dart';

import 'package:lockbox_mobile/controllers/auth_controller.dart';
import 'package:lockbox_mobile/repositories/vault_repository.dart';
import 'package:lockbox_mobile/screens/biometric_lock_screen.dart';
import 'package:lockbox_mobile/screens/credential_detail_screen.dart';
import 'package:lockbox_mobile/screens/login_screen.dart';
import 'package:lockbox_mobile/screens/password_generator_dialog.dart';
import 'package:lockbox_mobile/screens/vault_screen.dart';
import 'package:lockbox_mobile/services/android_device_identity_service.dart';
import 'package:lockbox_mobile/services/api_service.dart';
import 'package:lockbox_mobile/services/biometric_service.dart';
import 'package:lockbox_mobile/services/e2ee_api_service.dart';
import 'package:lockbox_mobile/services/e2ee_client_service.dart';
import 'package:lockbox_mobile/services/token_storage_service.dart';
import 'package:lockbox_mobile/theme/app_colors.dart';
import 'package:lockbox_mobile/theme/app_theme.dart';
import 'package:lockbox_mobile/theme/app_tokens.dart';
import 'package:lockbox_mobile/widgets/kinetic_vault_widgets.dart';
import 'package:lockbox_mobile/widgets/lockbox_section_card.dart';
import 'package:lockbox_mobile/widgets/password_strength.dart';

double _contrastRatio(Color a, Color b) {
  final l1 = a.computeLuminance();
  final l2 = b.computeLuminance();
  final lighter = math.max(l1, l2);
  final darker = math.min(l1, l2);
  return (lighter + 0.05) / (darker + 0.05);
}

class _KineticTestBiometric extends BiometricService {
  final bool enrolled;

  _KineticTestBiometric({this.enrolled = true});

  @override
  Future<bool> isBiometricAvailable() async => true;

  @override
  Future<bool> hasEnrolledBiometrics() async => enrolled;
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

  group('Kinetic Vault (Revolut x Linear Mobile) UI System', () {
    late Directory tempDir;

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      tempDir = Directory.systemTemp.createTempSync('lockbox_kinetic_ui_');
    });

    tearDown(() {
      try {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    });

    AuthController buildAuth({BiometricService? biometric}) {
      final offlineClient = MockClient((_) async {
        throw const SocketException('Offline Kinetic UI test');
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
        biometric: biometric ?? _KineticTestBiometric(enrolled: false),
        vault: VaultRepository(),
        e2eeClient: e2eeClient,
      );
    }

    test('Kinetic Vault palette tokens and WCAG AA contrast >= 4.5:1', () {
      expect(LockboxColors.dark.background, const Color(0xFF08090A));
      expect(LockboxColors.dark.surfaceCard, const Color(0xFF111316));
      expect(LockboxColors.dark.borderSubtle, const Color(0xFF23262E));
      expect(LockboxColors.dark.inputSurface, const Color(0xFF181B20));
      expect(LockboxColors.dark.inputBorder, const Color(0xFF2A2E37));
      expect(LockboxColors.dark.ctaPrimary, const Color(0xFFFFFFFF));
      expect(LockboxColors.dark.onCtaPrimary, const Color(0xFF08090A));
      expect(LockboxColors.dark.brandPrimary, const Color(0xFF6E7BF2));
      expect(LockboxColors.dark.syntaxDigit, const Color(0xFF818CF8));
      expect(LockboxColors.dark.syntaxSymbol, const Color(0xFF34D399));

      expect(LockboxColors.light.background, const Color(0xFFF4F5F7));
      expect(LockboxColors.light.surfaceCard, const Color(0xFFFFFFFF));
      expect(LockboxColors.light.borderSubtle, const Color(0xFFE4E7EC));
      expect(LockboxColors.light.ctaPrimary, const Color(0xFF0B0D12));
      expect(LockboxColors.light.onCtaPrimary, const Color(0xFFFFFFFF));
      expect(LockboxColors.light.brandPrimary, const Color(0xFF4F5BD5));

      expect(AppRadius.lg, equals(18));
      expect(AppRadius.md, equals(14));
      expect(AppRadius.pill, equals(999));

      for (final (name, colors) in [
        ('dark', LockboxColors.dark),
        ('light', LockboxColors.light),
      ]) {
        expect(
          _contrastRatio(colors.textPrimary, colors.background),
          greaterThanOrEqualTo(4.5),
          reason: '$name textPrimary/background',
        );
        expect(
          _contrastRatio(colors.textPrimary, colors.surfaceCard),
          greaterThanOrEqualTo(4.5),
          reason: '$name textPrimary/surfaceCard',
        );
        expect(
          _contrastRatio(colors.textSecondary, colors.surfaceCard),
          greaterThanOrEqualTo(4.5),
          reason: '$name textSecondary/surfaceCard',
        );
        expect(
          _contrastRatio(colors.onCtaPrimary, colors.ctaPrimary),
          greaterThanOrEqualTo(4.5),
          reason: '$name onCtaPrimary/ctaPrimary',
        );
        expect(
          _contrastRatio(colors.onBrandPrimary, colors.brandPrimary),
          greaterThanOrEqualTo(4.5),
          reason: '$name onBrandPrimary/brandPrimary',
        );
        expect(
          _contrastRatio(colors.onDanger, colors.danger),
          greaterThanOrEqualTo(4.5),
          reason: '$name onDanger/danger',
        );
      }
    });

    test('Pure vault health & entropy helpers reflect real passwords only', () {
      expect(computeVaultHealthPercent(const []), equals(100));
      expect(computeVaultHealthPercent(const ['weak']), equals(25));
      expect(
        computeVaultHealthPercent(const ['StrongPass#2026!', 'AnotherStrong#99']),
        equals(100),
      );
      expect(
        estimatePasswordEntropyBits('N8#kR2!xV5@mP9'),
        greaterThan(80),
      );
    });

    testWidgets('LockboxBrandMark renders Kinetic shield-cube painter in dark and light',
        (tester) async {
      for (final theme in [LockboxTheme.dark(), LockboxTheme.light()]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: const Scaffold(
              body: Center(child: LockboxBrandMark(size: 80)),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(CustomPaint), findsWidgets);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets(
        'VaultScreen renders Bento health, Revolut quick actions, and Liquid Glass dock switching to Generator',
        (tester) async {
      final auth = buildAuth();
      addTearDown(() => auth.e2eeClient.close());
      await tester.runAsync(() async {
        await auth.register(
          username: 'kinetic_user',
          masterPassword: 'KineticPass#2026!',
          preferLocalOnly: true,
        );
        await auth.completeRegistrationAfterBackup(enterVaultDirectly: true);
        await auth.addCredential(
          sitioWeb: 'github.com',
          loginUser: 'dev@kinetic.io',
          password: 'N8#kR2!xV5@mP9',
          categoria: 'Trabajo',
        );
      });

      await tester.pumpWidget(
        ChangeNotifierProvider<AuthController>.value(
          value: auth,
          child: MaterialApp(
            theme: LockboxTheme.light(),
            darkTheme: LockboxTheme.dark(),
            themeMode: ThemeMode.dark,
            home: const VaultScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(KineticVaultHealthBento), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);
      expect(find.text('Salud de bóveda · 1 clave'), findsOneWidget);
      expect(find.byType(KineticQuickActionButton), findsNWidgets(4));
      expect(find.byType(KineticLiquidDock), findsOneWidget);
      expect(find.byType(BackdropFilter), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Cambiar a pestaña Generador en el dock Liquid Glass
      await tester.tap(
        find.descendant(
          of: find.byType(KineticLiquidDock),
          matching: find.text('Generador'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(KineticPasswordGeneratorContent), findsOneWidget);
      expect(find.text('Copiar contraseña'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Volver a Bóveda
      await tester.tap(
        find.descendant(
          of: find.byType(KineticLiquidDock),
          matching: find.text('Bóveda'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('github.com'), findsOneWidget);

      // Abrir pestaña completa de Ajustes desde el dock (no BottomSheet)
      await tester.tap(
        find.descendant(
          of: find.byType(KineticLiquidDock),
          matching: find.text('Ajustes'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('BÓVEDA Y CONEXIÓN'), findsOneWidget);
      expect(find.text('RESPALDOS CIFRADOS'), findsOneWidget);
      expect(find.text('Cerrar sesión'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'VaultScreen displays strength micro-pills per row and toggles weak/medium filter from health bento',
        (tester) async {
      final auth = buildAuth();
      addTearDown(() => auth.e2eeClient.close());
      await tester.runAsync(() async {
        await auth.register(
          username: 'kinetic_strength_pills',
          masterPassword: 'KineticPass#2026!',
          preferLocalOnly: true,
        );
        await auth.completeRegistrationAfterBackup(enterVaultDirectly: true);
        await auth.addCredential(
          sitioWeb: 'github.com',
          loginUser: 'dev@kinetic.io',
          password: 'N8#kR2!xV5@mP9',
          categoria: 'Trabajo',
        );
        await auth.addCredential(
          sitioWeb: 'foro-viejo.local',
          loginUser: 'user@foro.local',
          password: 'abc',
          categoria: 'Otros',
        );
      });

      await tester.pumpWidget(
        ChangeNotifierProvider<AuthController>.value(
          value: auth,
          child: MaterialApp(
            theme: LockboxTheme.dark(),
            home: const VaultScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('github.com'), findsOneWidget);
      expect(find.text('foro-viejo.local'), findsOneWidget);
      expect(find.text('Fuerte'), findsOneWidget);
      expect(find.text('Débil'), findsOneWidget);
      expect(find.text('1/2 fuertes'), findsOneWidget);

      // Tocar la tarjeta de salud para aislar las contraseñas por mejorar
      await tester.tap(find.byType(KineticVaultHealthBento));
      await tester.pumpAndSettle();
      expect(find.text('github.com'), findsNothing);
      expect(find.text('foro-viejo.local'), findsOneWidget);
      expect(
        find.text('Mostrando débiles y medias · Toca para ver todas'),
        findsOneWidget,
      );

      // Volver a tocar para restaurar todas
      await tester.tap(find.byType(KineticVaultHealthBento));
      await tester.pumpAndSettle();
      expect(find.text('github.com'), findsOneWidget);
      expect(find.text('foro-viejo.local'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'ManageCategoriesDialog shows both custom categories and default system categories with counts',
        (tester) async {
      final auth = buildAuth();
      addTearDown(() => auth.e2eeClient.close());
      await tester.runAsync(() async {
        await auth.register(
          username: 'kinetic_categories_user',
          masterPassword: 'KineticPass#2026!',
          preferLocalOnly: true,
        );
        await auth.completeRegistrationAfterBackup(enterVaultDirectly: true);
        await auth.addCustomCategory('Proyectos');
        await auth.addCredential(
          sitioWeb: 'github.com',
          loginUser: 'dev@kinetic.io',
          password: 'N8#kR2!xV5@mP9',
          categoria: 'Proyectos',
        );
      });

      await tester.pumpWidget(
        ChangeNotifierProvider<AuthController>.value(
          value: auth,
          child: MaterialApp(
            theme: LockboxTheme.dark(),
            home: const VaultScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.descendant(
          of: find.byType(KineticLiquidDock),
          matching: find.text('Ajustes'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('1 personalizadas · 5 del sistema'), findsOneWidget);

      await tester.tap(find.text('Administrar categorías'));
      await tester.pumpAndSettle();

      expect(find.text('PERSONALIZADAS (1)'), findsOneWidget);
      expect(find.text('DEL SISTEMA (5)'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Proyectos'),
        ),
        findsOneWidget,
      );
      for (final def in ['Trabajo', 'Redes Sociales', 'Bancos', 'Juegos', 'Otros']) {
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text(def),
          ),
          findsOneWidget,
        );
      }
      expect(find.text('Sistema'), findsNWidgets(5));
      expect(find.byTooltip('Renombrar'), findsOneWidget);
      expect(find.byTooltip('Eliminar'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'Verify Recovery Key validates real key read-only without mutating vault or credentials',
        (tester) async {
      final auth = buildAuth();
      addTearDown(() => auth.e2eeClient.close());
      late String realRecoveryKey;
      await tester.runAsync(() async {
        realRecoveryKey = await auth.register(
          username: 'kinetic_verify_rk',
          masterPassword: 'KineticPass#2026!',
          preferLocalOnly: true,
        );
        await auth.completeRegistrationAfterBackup(enterVaultDirectly: true);
        await auth.addCredential(
          sitioWeb: 'github.com',
          loginUser: 'dev@kinetic.io',
          password: 'N8#kR2!xV5@mP9',
          categoria: 'Trabajo',
        );
      });

      final beforeMutations = auth.pendingMutationCount;
      final formattedKey =
          '${realRecoveryKey.substring(0, 32).toUpperCase()}-${realRecoveryKey.substring(32)}';
      expect(await auth.verifyRecoveryKey(realRecoveryKey), isTrue);
      expect(await auth.verifyRecoveryKey(formattedKey), isTrue);
      expect(await auth.verifyRecoveryKey('0' * 64), isFalse);
      expect(auth.credentials.length, equals(1));
      expect(auth.credentials.single.password, equals('N8#kR2!xV5@mP9'));
      expect(auth.pendingMutationCount, equals(beforeMutations));

      await tester.pumpWidget(
        ChangeNotifierProvider<AuthController>.value(
          value: auth,
          child: MaterialApp(
            theme: LockboxTheme.dark(),
            home: const VaultScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.descendant(
          of: find.byType(KineticLiquidDock),
          matching: find.text('Ajustes'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Verificar Recovery Key'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);

      // 1. Probar clave incorrecta
      await tester.enterText(
        find.widgetWithText(TextField, 'Recovery Key (64 hex)'),
        'a' * 64,
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Verificar'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('NO corresponde a tu bóveda actual'),
        findsOneWidget,
      );

      // 2. Probar la clave real
      await tester.enterText(
        find.widgetWithText(TextField, 'Recovery Key (64 hex)'),
        realRecoveryKey,
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Verificar'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Válida: esta Recovery Key corresponde'),
        findsOneWidget,
      );

      await tester.tap(find.widgetWithText(TextButton, 'Cerrar'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'CredentialDetailScreen displays real Bento metrics, syntax-colored toggle, and single white copy CTA',
        (tester) async {
      final auth = buildAuth();
      addTearDown(() => auth.e2eeClient.close());
      await tester.runAsync(() async {
        await auth.register(
          username: 'kinetic_detail',
          masterPassword: 'KineticPass#2026!',
          preferLocalOnly: true,
        );
        await auth.completeRegistrationAfterBackup(enterVaultDirectly: true);
        await auth.addCredential(
          sitioWeb: 'stripe.com',
          loginUser: 'pagos@estudio.io',
          password: 'N8#kR2!xV5@mP9',
          categoria: 'Trabajo',
          notas: 'Cuenta principal',
        );
      });

      await tester.pumpWidget(
        ChangeNotifierProvider<AuthController>.value(
          value: auth,
          child: MaterialApp(
            theme: LockboxTheme.dark(),
            home: CredentialDetailScreen(credential: auth.credentials.first),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(KineticBentoMetricTile), findsNWidgets(2));
      expect(find.textContaining('bits'), findsOneWidget);
      expect(find.text('14 caracteres'), findsOneWidget);
      expect(find.text('Copiar clave'), findsOneWidget);
      expect(find.text('••••••••••••'), findsOneWidget);
      expect(find.text('N8#kR2!xV5@mP9'), findsNothing);

      await tester.tap(find.text('Mostrar'));
      await tester.pumpAndSettle();
      expect(find.text('N8#kR2!xV5@mP9'), findsOneWidget);
      expect(find.text('Ocultar'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'Responsive 360x640 & 320x568 stress check across Kinetic screens in Dark and Light',
        (tester) async {
      final auth = buildAuth();
      addTearDown(() => auth.e2eeClient.close());
      await tester.runAsync(() async {
        await auth.register(
          username: 'kinetic_resp',
          masterPassword: 'KineticPass#2026!',
          preferLocalOnly: true,
        );
        await auth.completeRegistrationAfterBackup(enterVaultDirectly: true);
        await auth.addCredential(
          sitioWeb: 'linear.app',
          loginUser: 'team@linear.app',
          password: 'Q4!vL8#mX2@kR7',
          categoria: 'Trabajo',
        );
      });
      final cred = auth.credentials.first;

      for (final viewport in const [Size(320, 568), Size(360, 640)]) {
        tester.view.physicalSize = viewport;
        tester.view.devicePixelRatio = 1.0;

        final mq = MediaQueryData(
          size: viewport,
          devicePixelRatio: 1.0,
          textScaler: TextScaler.linear(viewport.width <= 320 ? 1.25 : 1.0),
        );

        for (final theme in [LockboxTheme.dark(), LockboxTheme.light()]) {
          for (final screen in [
            const LoginScreen(),
            const BiometricLockScreen(),
            const VaultScreen(),
            CredentialDetailScreen(credential: cred),
          ]) {
            await tester.pumpWidget(
              MediaQuery(
                data: mq,
                child: ChangeNotifierProvider<AuthController>.value(
                  value: auth,
                  child: MaterialApp(theme: theme, home: screen),
                ),
              ),
            );
            await tester.pumpAndSettle();
            final ex = tester.takeException();
            expect(
              ex,
              isNull,
              reason:
                  'Unexpected exception on ${screen.runtimeType} at $viewport: $ex',
            );
          }
        }
      }
      tester.view.reset();
    });
  });
}
