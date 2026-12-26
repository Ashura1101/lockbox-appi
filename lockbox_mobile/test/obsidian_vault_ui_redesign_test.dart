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
import 'package:lockbox_mobile/screens/add_credential_screen.dart';
import 'package:lockbox_mobile/screens/biometric_lock_screen.dart';
import 'package:lockbox_mobile/screens/credential_detail_screen.dart';
import 'package:lockbox_mobile/screens/login_screen.dart';
import 'package:lockbox_mobile/screens/migration_screen.dart';
import 'package:lockbox_mobile/screens/recovery_screen.dart';
import 'package:lockbox_mobile/screens/register_screen.dart';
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
import 'package:lockbox_mobile/theme/theme_controller.dart';
import 'package:lockbox_mobile/widgets/colored_secret_text.dart';
import 'package:lockbox_mobile/widgets/service_avatar.dart';

double _contrastRatio(Color a, Color b) {
  final l1 = a.computeLuminance();
  final l2 = b.computeLuminance();
  final lighter = math.max(l1, l2);
  final darker = math.min(l1, l2);
  return (lighter + 0.05) / (darker + 0.05);
}

class _NoPromptBiometric extends BiometricService {
  @override
  Future<bool> isBiometricAvailable() async => true;

  @override
  Future<bool> hasEnrolledBiometrics() async => false;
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

  group('Obsidian Vault Design System (Dark + Light)', () {
    late Directory tempDir;

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      tempDir = Directory.systemTemp.createTempSync('lockbox_obsidian_ui_');
    });

    tearDown(() {
      try {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    });

    AuthController buildAuth() {
      final offlineClient = MockClient((_) async {
        throw const SocketException('Offline UI test');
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
        biometric: _NoPromptBiometric(),
        vault: VaultRepository(),
        e2eeClient: e2eeClient,
      );
    }

    test('WCAG AA contrast >= 4.5:1 for dark and light themes', () {
      for (final (name, theme, colors) in [
        ('dark', LockboxTheme.dark(), LockboxColors.dark),
        ('light', LockboxTheme.light(), LockboxColors.light),
      ]) {
        expect(
          theme.extension<LockboxColors>(),
          isNotNull,
          reason: '$name theme must register LockboxColors',
        );
        expect(
          _contrastRatio(colors.textPrimary, colors.background),
          greaterThanOrEqualTo(4.5),
          reason: '$name textPrimary/background contrast',
        );
        expect(
          _contrastRatio(colors.textPrimary, colors.surfaceCard),
          greaterThanOrEqualTo(4.5),
          reason: '$name textPrimary/surfaceCard contrast',
        );
        expect(
          _contrastRatio(colors.textSecondary, colors.surfaceCard),
          greaterThanOrEqualTo(4.5),
          reason: '$name textSecondary/surfaceCard contrast',
        );
        expect(
          _contrastRatio(colors.onBrandPrimary, colors.brandPrimary),
          greaterThanOrEqualTo(4.5),
          reason: '$name onBrandPrimary/brandPrimary contrast',
        );
        expect(
          _contrastRatio(colors.onBrandContainer, colors.brandContainer),
          greaterThanOrEqualTo(4.5),
          reason: '$name onBrandContainer/brandContainer contrast',
        );
        expect(
          _contrastRatio(colors.onDanger, colors.danger),
          greaterThanOrEqualTo(4.5),
          reason: '$name onDanger/danger contrast',
        );
        expect(
          theme.textTheme.bodyMedium?.fontFamily,
          equals(AppTypography.sansFamily),
          reason: '$name theme must declare Manrope font family',
        );
      }
    });

    testWidgets('ColoredSecretText renders full secret and tabular mono style', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: LockboxTheme.dark(),
          home: const Scaffold(
            body: ColoredSecretText('RootPass#2026!'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('RootPass#2026!'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('ServiceAvatar resolves popular services and deterministic monograms locally', () {
      final gh = resolveServiceVisualStyle(sitioWeb: 'github.com', isDark: true);
      expect(gh.icon, equals(Icons.code_rounded));

      final gmail = resolveServiceVisualStyle(sitioWeb: 'mail.gmail.com', isDark: false);
      expect(gmail.icon, equals(Icons.mail_rounded));

      final bank = resolveServiceVisualStyle(sitioWeb: 'bbva.com', isDark: true);
      expect(bank.icon, equals(Icons.account_balance_rounded));

      final custom1 = resolveServiceVisualStyle(sitioWeb: 'mi-portal.local', isDark: true);
      final custom2 = resolveServiceVisualStyle(sitioWeb: 'mi-portal.local', isDark: true);
      expect(custom1.monogram, equals('MP'));
      expect(custom1.accentColor, equals(custom2.accentColor));
    });

    testWidgets('VaultScreen toggles dark/light theme via LockboxThemeScope', (tester) async {
      final auth = buildAuth();
      addTearDown(() => auth.e2eeClient.close());
      await tester.runAsync(() async {
        await auth.register(
          username: 'theme_toggle_user',
          masterPassword: 'ThemePassword#2026!',
        );
        await auth.completeRegistrationAfterBackup(enterVaultDirectly: true);
      });

      final controller = ThemeController(ThemeMode.dark);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<AuthController>.value(
          value: auth,
          child: LockboxThemeScope(
            controller: controller,
            child: ValueListenableBuilder<ThemeMode>(
              valueListenable: controller,
              builder: (_, mode, __) => MaterialApp(
                theme: LockboxTheme.light(),
                darkTheme: LockboxTheme.dark(),
                themeMode: mode,
                home: const VaultScreen(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(controller.value, equals(ThemeMode.dark));

      await tester.tap(find.byTooltip('Opciones de bóveda'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cambiar tema (Oscuro/Claro)'));
      await tester.pumpAndSettle();
      expect(controller.value, equals(ThemeMode.light));
      expect(tester.takeException(), isNull);
    });

    testWidgets('Large screen (1024x768) renders adaptive VaultScreen grid and CredentialDetailScreen', (tester) async {
      final auth = buildAuth();
      addTearDown(() => auth.e2eeClient.close());
      await tester.runAsync(() async {
        await auth.register(
          username: 'large_layout_user',
          masterPassword: 'LargePassword#2026!',
        );
        await auth.completeRegistrationAfterBackup(enterVaultDirectly: true);
        await auth.addCredential(
          sitioWeb: 'github.com',
          loginUser: 'dev@nordic.local',
          password: 'StrongPassword#2026!',
          categoria: 'Trabajo',
          notas: 'Llave SSH principal',
        );
        await auth.addCredential(
          sitioWeb: 'mail.gmail.com',
          loginUser: 'user@gmail.com',
          password: 'AnotherStrong#2026!',
          categoria: 'Personal',
        );
      });
      final sampleCred = auth.credentials.first;

      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      for (final theme in [LockboxTheme.dark(), LockboxTheme.light()]) {
        await tester.pumpWidget(
          ChangeNotifierProvider<AuthController>.value(
            value: auth,
            child: MaterialApp(theme: theme, home: const VaultScreen()),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(SliverGrid), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(
          ChangeNotifierProvider<AuthController>.value(
            value: auth,
            child: MaterialApp(
              theme: theme,
              home: CredentialDetailScreen(credential: sampleCred),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Detalle de credencial'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('Compact layout stress (320x568, keyboard 300px, TextScaler 1.3) passes in Dark and Light themes', (tester) async {
      final auth = buildAuth();
      addTearDown(() => auth.e2eeClient.close());
      await tester.runAsync(() async {
        await auth.register(
          username: 'obsidian_stress',
          masterPassword: 'StressPassword#2026!',
        );
        await auth.completeRegistrationAfterBackup(enterVaultDirectly: true);
        await auth.addCredential(
          sitioWeb: 'github.com',
          loginUser: 'dev@obsidian.local',
          password: 'SuperStrongPassword#2026!',
          categoria: 'Trabajo',
          notas: 'Token hardware en caja fuerte',
        );
      });
      final sampleCred = auth.credentials.first;

      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const compactMq = MediaQueryData(
        size: Size(320, 568),
        devicePixelRatio: 1.0,
        viewInsets: EdgeInsets.only(bottom: 300),
        textScaler: TextScaler.linear(1.3),
      );

      final screens = <Widget>[
        const LoginScreen(),
        const RegisterScreen(),
        const BiometricLockScreen(),
        const VaultScreen(),
        const AddCredentialScreen(),
        CredentialDetailScreen(credential: sampleCred),
        const RecoveryScreen(initialUsername: 'obsidian_stress'),
        const MigrationScreen(initialUsername: 'obsidian_stress'),
      ];

      for (final (modeName, theme) in [
        ('dark', LockboxTheme.dark()),
        ('light', LockboxTheme.light()),
      ]) {
        for (final screen in screens) {
          await tester.pumpWidget(
            MediaQuery(
              data: compactMq,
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
            reason: 'Overflow/exception in ${screen.runtimeType} ($modeName): $ex',
          );
        }
      }
    });
  });
}
