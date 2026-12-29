import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'controllers/auth_controller.dart';
import 'core/lifecycle/app_lifecycle_observer.dart';
import 'repositories/vault_repository.dart';
import 'screens/biometric_lock_screen.dart';
import 'screens/login_screen.dart';
import 'screens/vault_screen.dart';
import 'services/android_device_identity_service.dart';
import 'services/api_service.dart';
import 'services/biometric_service.dart';
import 'services/e2ee_api_service.dart';
import 'services/e2ee_client_service.dart';
import 'services/legacy_migration_service.dart';
import 'services/token_storage_service.dart';
import 'theme/app_theme.dart';
import 'theme/app_tokens.dart';
import 'theme/theme_controller.dart';

const String _defaultE2EEBaseUrl = String.fromEnvironment(
  'LOCKBOX_API_URL',
  defaultValue: 'http://127.0.0.1:5000',
);

class _LockboxScrollBehavior extends MaterialScrollBehavior {
  const _LockboxScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.stylus,
        PointerDeviceKind.invertedStylus,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.unknown,
      };
}

void main() {
  runApp(const LockboxApp());
}

class LockboxApp extends StatefulWidget {
  final E2EEClientService? e2eeClientOverride;

  const LockboxApp({super.key, this.e2eeClientOverride});

  @override
  State<LockboxApp> createState() => _LockboxAppState();
}

class _LockboxAppState extends State<LockboxApp> {
  final ThemeController _themeController = ThemeController(ThemeMode.dark);

  @override
  void dispose() {
    _themeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<TokenStorageService>(
          create: (_) => TokenStorageService(),
        ),
        Provider<AndroidDeviceIdentityService>(
          create: (_) => AndroidDeviceIdentityService(),
        ),
        Provider<ApiService>(
          create: (context) => ApiService(
            onTokensRefreshed: (access, refresh) =>
                context.read<TokenStorageService>().saveTokens(access, refresh),
          ),
          dispose: (_, api) => api.dispose(),
        ),
        Provider<E2EEApiService>(
          create: (context) => E2EEApiService(
            baseUrl: _defaultE2EEBaseUrl,
            onTokensRefreshed: (access, refresh, _) =>
                context.read<TokenStorageService>().saveTokens(access, refresh),
          ),
          dispose: (_, api) => api.dispose(),
        ),
        Provider<LegacyMigrationService>(
          create: (context) => LegacyMigrationService(
            api: context.read<E2EEApiService>(),
            deviceIdentity: context.read<AndroidDeviceIdentityService>(),
          ),
        ),
        Provider<E2EEClientService>(
          create: (context) =>
              widget.e2eeClientOverride ??
              E2EEClientService(
                api: context.read<E2EEApiService>(),
                deviceIdentity: context.read<AndroidDeviceIdentityService>(),
                tokenStorage: context.read<TokenStorageService>(),
                migrationService: context.read<LegacyMigrationService>(),
              ),
          dispose: (_, client) => client.close(),
        ),
        Provider<BiometricService>(
          create: (_) => BiometricService(),
        ),
        Provider<VaultRepository>(
          create: (_) => VaultRepository(),
        ),
        ChangeNotifierProvider<AuthController>(
          create: (context) => AuthController(
            api: context.read<ApiService>(),
            tokenStorage: context.read<TokenStorageService>(),
            biometric: context.read<BiometricService>(),
            vault: context.read<VaultRepository>(),
            e2eeClient: context.read<E2EEClientService>(),
          )..restoreSession(),
        ),
      ],
      child: LockboxThemeScope(
        controller: _themeController,
        child: ValueListenableBuilder<ThemeMode>(
          valueListenable: _themeController,
          builder: (context, themeMode, _) => MaterialApp(
            title: 'Lockbox',
            debugShowCheckedModeBanner: false,
            scrollBehavior: const _LockboxScrollBehavior(),
            theme: LockboxTheme.light(),
            darkTheme: LockboxTheme.dark(),
            themeMode: themeMode,
            home: const _AuthGate(),
          ),
        ),
      ),
    );
  }
}

class _AuthGate extends StatefulWidget {
  const _AuthGate();

  @override
  State<_AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<_AuthGate> {
  late final LockboxLifecycleObserver _lifecycleObserver;

  @override
  void initState() {
    super.initState();
    _lifecycleObserver = LockboxLifecycleObserver(
      onLock: () {
        final auth = context.read<AuthController>();
        if (!auth.isExternalFilePickerActive) {
          auth.lock();
        }
      },
    );
    WidgetsBinding.instance.addObserver(_lifecycleObserver);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(_lifecycleObserver);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final (isAuthenticated, isLocked) =
        context.select<AuthController, (bool, bool)>(
      (a) => (a.isAuthenticated, a.isLocked),
    );

    final Widget child;
    if (!isAuthenticated) {
      child = const LoginScreen(key: ValueKey('auth_login'));
    } else if (isLocked) {
      child = const BiometricLockScreen(key: ValueKey('auth_locked'));
    } else {
      child = const VaultScreen(key: ValueKey('auth_vault'));
    }

    return AnimatedSwitcher(
      duration: AppMotion.normal,
      switchInCurve: AppMotion.curveOut,
      switchOutCurve: AppMotion.curveInOut,
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: child,
      ),
      child: child,
    );
  }
}
