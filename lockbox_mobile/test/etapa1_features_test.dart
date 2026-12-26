import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';

import 'package:lockbox_mobile/controllers/auth_controller.dart';
import 'package:lockbox_mobile/repositories/vault_repository.dart';
import 'package:lockbox_mobile/screens/biometric_lock_screen.dart';
import 'package:lockbox_mobile/screens/login_screen.dart';
import 'package:lockbox_mobile/screens/register_screen.dart';
import 'package:lockbox_mobile/screens/vault_screen.dart';
import 'package:lockbox_mobile/services/android_device_identity_service.dart';
import 'package:lockbox_mobile/services/api_service.dart';
import 'package:lockbox_mobile/services/biometric_service.dart';
import 'package:lockbox_mobile/services/e2ee_api_service.dart';
import 'package:lockbox_mobile/services/e2ee_client_service.dart';
import 'package:lockbox_mobile/services/e2ee_local_vault_service.dart';
import 'package:lockbox_mobile/services/token_storage_service.dart';

class _FakeBiometricService extends BiometricService {
  bool hardwareAvailable;
  bool enrolledInOs;
  bool shouldAuthenticate;
  int authenticateCalls = 0;

  _FakeBiometricService({
    this.hardwareAvailable = true,
    this.enrolledInOs = true,
    this.shouldAuthenticate = true,
  });

  @override
  Future<bool> isBiometricAvailable() async => hardwareAvailable;

  @override
  Future<bool> hasEnrolledBiometrics() async => hardwareAvailable && enrolledInOs;

  @override
  Future<BiometricAuthResult> authenticateWithResult({
    String reason = 'Autentícate para acceder a tu bóveda Lockbox',
  }) async {
    authenticateCalls++;
    if (!hardwareAvailable) return BiometricAuthResult.notAvailable;
    if (!enrolledInOs) return BiometricAuthResult.notEnrolled;
    return shouldAuthenticate
        ? BiometricAuthResult.authenticated
        : BiometricAuthResult.canceledOrFailed;
  }

  @override
  Future<bool> authenticate({
    String reason = 'Autentícate para acceder a tu bóveda Lockbox',
  }) async {
    return (await authenticateWithResult(reason: reason)) ==
        BiometricAuthResult.authenticated;
  }
}

/// Servidor HTTP E2EE en memoria con interruptor de fallos de red simulados
/// (`SocketException`, `http.ClientException`, `TimeoutException`) y registro
/// real de mutaciones para verificar sincronización sin duplicados.
class _SimulatedE2EEBackend {
  Object? pullError;
  Object? pushError;
  Object? challengeError;

  final Map<String, Map<String, dynamic>> accounts = {};
  final Map<String, Map<String, dynamic>> items = {};
  int serverSeq = 0;
  int pushRequests = 0;
  final Set<String> seenMutationIds = {};

  MockClient createClient() {
    return MockClient((request) async {
      final path = request.url.path;

      if (path.endsWith('/api/v2/auth/register/challenge')) {
        if (challengeError != null) throw challengeError!;
        final body = json.decode(request.body) as Map<String, dynamic>;
        return _jsonResponse({
          'challenge_id': 'reg-chal-01',
          'challenge_nonce':
              'aa11bb22cc33dd44ee55ff6600112233aa11bb22cc33dd44ee55ff6600112233',
          'expires_at': DateTime.now()
              .toUtc()
              .add(const Duration(minutes: 5))
              .toIso8601String(),
          'username': body['username'],
        });
      }

      if (path.endsWith('/api/v2/auth/register')) {
        if (challengeError != null) throw challengeError!;
        final body = json.decode(request.body) as Map<String, dynamic>;
        final uname = (body['username'] as String).trim().toLowerCase();
        accounts[uname] = {
          'usuario_id': 'uid-$uname-0001',
          'username': uname,
          'kdf_salt': body['salt'] ?? body['kdf_salt'],
          'kdf_params': body['kdf_params'],
          'wrapped_vek_master': body['wrapped_vek_master'],
          'wrapped_vek_recovery': body['wrapped_vek_recovery'],
          'account_pub_key': body['account_pub_key'],
          'vault_version': 1,
        };
        return _jsonResponse({
          'usuario_id': 'uid-$uname-0001',
          'username': uname,
          'access_token': 'acc-tok-$uname',
          'refresh_token': 'ref-tok-$uname',
          'refresh_challenge': 'ref-chal-$uname',
          'device_id': body['device_id'],
        }, status: 201);
      }

      if (path.endsWith('/api/v2/auth/challenge')) {
        if (challengeError != null) throw challengeError!;
        final body = json.decode(request.body) as Map<String, dynamic>;
        final uname = (body['username'] as String).trim().toLowerCase();
        final acc = accounts[uname];
        if (acc == null) {
          return _jsonResponse({'error': 'Usuario no encontrado'}, status: 404);
        }
        return _jsonResponse({
          'challenge_id': 'login-chal-01',
          'challenge_nonce':
              '11223344556677889900aabbccddeeff11223344556677889900aabbccddeeff',
          'salt': acc['kdf_salt'],
          'kdf_salt': acc['kdf_salt'],
          'kdf_params': acc['kdf_params'],
          'account_pub_key': acc['account_pub_key'],
        });
      }

      if (path.endsWith('/api/v2/auth/login')) {
        if (challengeError != null) throw challengeError!;
        final body = json.decode(request.body) as Map<String, dynamic>;
        final uname = (body['username'] as String).trim().toLowerCase();
        final acc = accounts[uname]!;
        return _jsonResponse({
          'usuario_id': acc['usuario_id'],
          'username': uname,
          'access_token': 'acc-tok-$uname-login',
          'refresh_token': 'ref-tok-$uname-login',
          'refresh_challenge': 'ref-chal-$uname-login',
        });
      }

      if (path.endsWith('/api/v2/vault/metadata')) {
        if (challengeError != null) throw challengeError!;
        final acc = accounts.values.first;
        return _jsonResponse({
          'usuario_id': acc['usuario_id'],
          'salt': acc['kdf_salt'],
          'kdf_salt': acc['kdf_salt'],
          'kdf_params': acc['kdf_params'],
          'wrapped_vek_master': acc['wrapped_vek_master'],
          'wrapped_vek_recovery': acc['wrapped_vek_recovery'],
          'vault_version': acc['vault_version'],
        });
      }

      if (path.endsWith('/api/v2/sync/pull')) {
        if (pullError != null) throw pullError!;
        final afterSeq =
            int.tryParse(request.url.queryParameters['after_seq'] ?? '0') ?? 0;
        final changes = items.values
            .where((it) => (it['server_seq'] as int) > afterSeq)
            .toList();
        return _jsonResponse({
          'changes': changes,
          'next_seq': serverSeq,
          'has_more': false,
        });
      }

      if (path.endsWith('/api/v2/sync/push')) {
        if (pushError != null) throw pushError!;
        pushRequests++;
        final body = json.decode(request.body) as Map<String, dynamic>;
        final mutations = (body['mutations'] as List<dynamic>?) ?? [];
        final results = <Map<String, dynamic>>[];

        for (final raw in mutations) {
          final m = raw as Map<String, dynamic>;
          final mutId = m['client_mutation_id'] as String;
          final itemId = m['item_id'] as String;
          final existing = items[itemId];

          if (seenMutationIds.contains(mutId) && existing != null) {
            results.add({
              'item_id': itemId,
              'status': 'IDEMPOTENT',
              'server_seq': existing['server_seq'],
              'version': existing['version'],
            });
            continue;
          }

          seenMutationIds.add(mutId);
          serverSeq++;
          final nextVersion = (existing == null)
              ? 1
              : ((existing['version'] as int) + 1);
          items[itemId] = {
            'item_id': itemId,
            'server_seq': serverSeq,
            'version': nextVersion,
            'deleted_at': m['deleted_at'],
            'ciphertext': m['ciphertext'],
            'nonce': m['nonce'],
            'schema_version': m['schema_version'] ?? 1,
          };
          results.add({
            'item_id': itemId,
            'status': 'APPLIED',
            'server_seq': serverSeq,
            'version': nextVersion,
          });
        }

        return _jsonResponse({'results': results});
      }

      return _jsonResponse({'error': 'Not found: $path'}, status: 404);
    });
  }

  http.Response _jsonResponse(Map<String, dynamic> body, {int status = 200}) {
    return http.Response(
      json.encode(body),
      status,
      headers: {'content-type': 'application/json'},
    );
  }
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

  group('Etapa 1 — Categorías Zero-Knowledge, Offline Resiliente, Biometría E2EE y Navegación', () {
    late Directory tempDir;

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      tempDir = Directory.systemTemp.createTempSync('lockbox_etapa1_test_');
    });

    tearDown(() {
      try {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    });

    Future<AuthController> createRegisteredController(
      _SimulatedE2EEBackend backend, {
      _FakeBiometricService? biometric,
      String username = 'etapa1_user',
      String masterPassword = 'MasterPassword#2026!',
    }) async {
      final tokenStorage = TokenStorageService();
      final e2eeApi = E2EEApiService(
        baseUrl: 'http://127.0.0.1:5000',
        client: backend.createClient(),
      );
      final e2eeClient = E2EEClientService(
        api: e2eeApi,
        deviceIdentity: AndroidDeviceIdentityService(),
        tokenStorage: tokenStorage,
        customDbDirectory: tempDir.path,
      );
      final controller = AuthController(
        api: ApiService(),
        tokenStorage: tokenStorage,
        biometric: biometric ?? _FakeBiometricService(),
        vault: VaultRepository(),
        e2eeClient: e2eeClient,
      );

      await controller.register(
        username: username,
        masterPassword: masterPassword,
        preferLocalOnly: false,
      );
      await controller.completeRegistrationAfterBackup(enterVaultDirectly: true);
      return controller;
    }

    test('1. Categorías personalizadas se cifran con VEK en SQLite (0 texto plano en .db) y propagan renombrado/eliminación', () async {
      final backend = _SimulatedE2EEBackend();
      final auth = await createRegisteredController(backend);

      const secretCat = 'CriptoColdWallet_ZK99';
      const renamedCat = 'BovedaFriaRenamed_ZK88';

      await auth.addCustomCategory(secretCat);
      expect(auth.allCategories, contains(secretCat));

      await auth.addCredential(
        sitioWeb: 'ledger.local',
        loginUser: 'satoshi@local',
        password: 'UltraSecret#Password99',
        categoria: secretCat,
        notas: 'Seed guardada en caja fuerte física',
      );
      expect(auth.credentials.single.categoria, equals(secretCat));
      expect(auth.credentials.single.notas, equals('Seed guardada en caja fuerte física'));

      // Verificación forense: el nombre de la categoría personalizada y las notas
      // NO pueden aparecer en texto plano en los bytes del archivo .db de SQLite.
      final dbPath = await auth.e2eeClient.resolveDbPath('etapa1_user');
      final rawBytes = File(dbPath).readAsBytesSync();
      final latin1Dump = latin1.decode(rawBytes);
      expect(latin1Dump.contains(secretCat), isFalse,
          reason: 'El nombre de la categoría personalizada no debe existir en claro en SQLite');
      expect(latin1Dump.contains('Seed guardada en caja fuerte'), isFalse,
          reason: 'Las notas no deben existir en claro en SQLite');
      expect(latin1Dump.contains('UltraSecret#Password99'), isFalse,
          reason: 'La contraseña no debe existir en claro en SQLite');

      // Renombrar categoría personalizada en modo offline para comprobar DIRTY_UPDATE
      backend.pullError = const SocketException('Sin red');
      backend.pushError = const SocketException('Sin red');

      await auth.renameCustomCategory(secretCat, renamedCat);
      expect(auth.allCategories, contains(renamedCat));
      expect(auth.allCategories, isNot(contains(secretCat)));
      expect(auth.credentials.single.categoria, equals(renamedCat));
      expect(auth.credentials.single.notas, equals('Seed guardada en caja fuerte física'));
      expect(auth.pendingMutationCount, equals(1));
      expect(auth.syncStatusLabel, equals('Bóveda local protegida'));

      // Verificar también persistencia al bloquear y desbloquear la bóveda
      auth.lock();
      final unlocked = await auth.unlockWithMasterPassword('MasterPassword#2026!');
      expect(unlocked, isTrue);
      expect(auth.allCategories, contains(renamedCat));

      // Eliminar categoría personalizada reasigna a "Otros"
      await auth.deleteCustomCategory(renamedCat);
      expect(auth.allCategories, isNot(contains(renamedCat)));
      expect(auth.credentials.single.categoria, equals('Otros'));

      // Comprobar forense tras renombrado/eliminación
      final rawBytesAfter = File(dbPath).readAsBytesSync();
      expect(latin1.decode(rawBytesAfter).contains(renamedCat), isFalse);

      await auth.logout();
    });

    test('2. Modo offline resiliente ante SocketException, ClientException y TimeoutException sin duplicados al reconectar', () async {
      final backend = _SimulatedE2EEBackend();
      final auth = await createRegisteredController(backend);

      // Simular desconexión con SocketException durante CRUD
      backend.pullError = const SocketException('Connection refused');
      backend.pushError = const SocketException('Connection refused');

      await auth.addCredential(
        sitioWeb: 'offline-site-1.test',
        loginUser: 'offline1@test',
        password: 'OfflinePass#1',
        categoria: 'Trabajo',
        notas: 'Creada sin internet',
      );
      expect(auth.syncStatus, equals(VaultSyncStatus.localProtected));
      expect(auth.pendingMutationCount, equals(1));
      expect(auth.syncStatusLabel, equals('Bóveda local protegida'));

      // Simular ClientException durante edición offline
      backend.pullError = http.ClientException('Failed host lookup');
      backend.pushError = http.ClientException('Failed host lookup');
      final credId = auth.credentials.single.id;
      await auth.updateCredential(
        id: credId,
        sitioWeb: 'offline-site-1.test',
        loginUser: 'offline1-edit@test',
        password: null,
        categoria: 'Trabajo',
        notas: 'Editada sin internet',
      );
      expect(auth.syncStatus, equals(VaultSyncStatus.localProtected));
      expect(auth.pendingMutationCount, equals(1));

      // Simular TimeoutException en segunda credencial offline
      backend.pullError = TimeoutException('Request timed out');
      backend.pushError = TimeoutException('Request timed out');
      await auth.addCredential(
        sitioWeb: 'offline-site-2.test',
        loginUser: 'offline2@test',
        password: 'OfflinePass#2',
        categoria: 'Bancos',
        notas: 'Segunda offline',
      );
      expect(auth.pendingMutationCount, equals(2));
      expect(auth.syncStatusLabel, equals('Bóveda local protegida'));

      // Intentar sincronización manual con PC desconectada -> retorna false y conserva etiqueta local
      final failedSync = await auth.refreshCredentials();
      expect(failedSync, isFalse);
      expect(auth.syncStatus, equals(VaultSyncStatus.localProtected));
      expect(auth.syncStatusLabel, equals('Bóveda local protegida'));
      expect(auth.pendingMutationCount, equals(2));

      // Login offline con contraseña incorrecta debe propagar AuthenticationFailedException
      // para los 3 tipos de error de red (jamás mensaje genérico de red).
      for (final netErr in <Object>[
        const SocketException('Connection refused'),
        http.ClientException('Connection closed'),
        TimeoutException('Timed out'),
      ]) {
        backend.challengeError = netErr;
        await expectLater(
          () => auth.e2eeClient.login(
            username: 'etapa1_user',
            masterPassword: 'WrongMasterPassword!',
          ),
          throwsA(isA<AuthenticationFailedException>()),
        );

        // Con contraseña correcta debe desbloquear offline
        final okOffline = await auth.e2eeClient.login(
          username: 'etapa1_user',
          masterPassword: 'MasterPassword#2026!',
        );
        expect(okOffline.isE2EE, isTrue);
        expect(okOffline.isOffline, isTrue);
      }

      // Recuperar conexión y sincronizar varias veces -> 0 pendientes y sin duplicados en servidor
      backend.challengeError = null;
      backend.pullError = null;
      backend.pushError = null;

      final okSync = await auth.refreshCredentials();
      expect(okSync, isTrue);
      expect(auth.syncStatus, equals(VaultSyncStatus.synced));
      expect(auth.syncStatusLabel, equals('Sincronizada con PC'));
      expect(auth.pendingMutationCount, equals(0));
      expect(backend.items.length, equals(2));

      // Una segunda sincronización no debe duplicar ni volver a empujar mutaciones ya confirmadas
      final pushesBefore = backend.pushRequests;
      await auth.refreshCredentials();
      expect(backend.pushRequests, equals(pushesBefore));
      expect(backend.items.length, equals(2));

      await auth.logout();
    });

    test('3. Desbloqueo biométrico E2EE honesto usando VEK protegida y limpieza en logout', () async {
      final backend = _SimulatedE2EEBackend();
      final fakeBio = _FakeBiometricService(
        hardwareAvailable: true,
        shouldAuthenticate: true,
      );
      final auth = await createRegisteredController(backend, biometric: fakeBio);

      await auth.addCredential(
        sitioWeb: 'bio.test',
        loginUser: 'bio@test',
        password: 'BioPassword#123',
        categoria: 'Otros',
      );

      // Por defecto biometría no habilitada
      expect(await auth.canUseBiometricUnlock(), isFalse);

      // Activar biometría guarda VEK hex en secure storage (NUNCA la contraseña maestra)
      final enabled = await auth.setBiometricUnlockEnabled(true);
      expect(enabled, isTrue);
      expect(await auth.tokenStorage.masterPassword, isNull);
      expect(await auth.tokenStorage.getBiometricVekHex('etapa1_user'), isNotNull);

      // Bloquear limpia la VEK de RAM; unlock() autentica biometría y reabre bóveda con VEK
      auth.lock();
      expect(auth.isLocked, isTrue);
      expect(auth.e2eeClient.isVaultUnlocked, isFalse);

      final unlocked = await auth.unlock();
      expect(unlocked, isTrue);
      expect(auth.isLocked, isFalse);
      expect(auth.e2eeClient.isVaultUnlocked, isTrue);
      expect(auth.credentials.single.sitioWeb, equals('bio.test'));
      expect(fakeBio.authenticateCalls, equals(1));

      // openVaultWithVek rechaza una VEK incorrecta
      final dbPath = await auth.e2eeClient.resolveDbPath('etapa1_user');
      await expectLater(
        () => E2EELocalVaultService.openVaultWithVek(
          dbPath: dbPath,
          vek: List<int>.filled(32, 0xAB),
          username: 'etapa1_user',
        ),
        throwsA(isA<AuthenticationFailedException>()),
      );

      // Al hacer logout normal se preserva el enrolamiento biométrico para LoginScreen;
      // al desactivar/olvidar explícitamente (o logout(clearBiometric: true)) sí se elimina.
      await auth.logout();
      expect(await auth.tokenStorage.getBiometricVekHex('etapa1_user'), isNotNull);
      expect(await auth.tokenStorage.isBiometricEnabled(), isTrue);

      await auth.forgetBiometricEnrollment();
      expect(await auth.tokenStorage.getBiometricVekHex('etapa1_user'), isNull);
      expect(await auth.tokenStorage.isBiometricEnabled(), isFalse);
      expect(await auth.tokenStorage.biometricUsername, isNull);
    });

    testWidgets('4. Navegación VaultScreen -> CredentialDetailScreen -> AddCredentialScreen (notas y categoría personalizada)', (tester) async {
      final backend = _SimulatedE2EEBackend();
      late AuthController auth;
      await tester.runAsync(() async {
        auth = await createRegisteredController(backend);
        await auth.addCustomCategory('Servidores');
        await auth.addCredential(
          sitioWeb: 'proxmox.internal',
          loginUser: 'root@pam',
          password: 'RootPass#2026!',
          categoria: 'Servidores',
          notas: 'Nodo principal rack A',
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

      // 1. VaultScreen muestra la tarjeta y el chip de la categoría personalizada
      expect(find.text('proxmox.internal'), findsOneWidget);
      expect(find.text('Servidores'), findsOneWidget);

      // 2. Tocar la tarjeta navega a CredentialDetailScreen (no directo a AddCredentialScreen)
      await tester.tap(find.text('proxmox.internal'));
      await tester.pumpAndSettle();

      expect(find.text('Detalle de credencial'), findsOneWidget);
      expect(find.text('Nodo principal rack A'), findsOneWidget);
      expect(find.text('••••••••••••'), findsOneWidget);
      expect(find.text('RootPass#2026!'), findsNothing);

      // Mostrar contraseña revela el secreto (desplazar el ListView si el viewport es compacto)
      await tester.drag(find.byType(ListView), const Offset(0, -300));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mostrar'));
      await tester.pumpAndSettle();
      expect(find.text('RootPass#2026!'), findsOneWidget);

      // 3. Tocar botón Editar abre AddCredentialScreen preservando categoría "Servidores" y notas
      await tester.tap(find.byTooltip('Editar credencial'));
      await tester.pumpAndSettle();

      expect(find.text('Editar Credencial'), findsOneWidget);
      expect(find.text('Servidores'), findsOneWidget);
      expect(find.text('Nodo principal rack A'), findsOneWidget);

      // Editar las notas y guardar
      final notesField = find.widgetWithText(TextField, 'Nodo principal rack A');
      await tester.enterText(notesField, 'Nodo principal rack A - Actualizado');
      await tester.ensureVisible(find.text('Guardar Cambios'));
      await tester.tap(find.text('Guardar Cambios'));
      await tester.runAsync(() async => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pumpAndSettle();

      // 4. Al volver a CredentialDetailScreen refleja el cambio en vivo sin datos obsoletos
      expect(find.text('Detalle de credencial'), findsOneWidget);
      expect(find.text('Nodo principal rack A - Actualizado'), findsOneWidget);
      expect(auth.credentials.single.categoria, equals('Servidores'));

      await tester.runAsync(() => auth.logout());
    });

    testWidgets('5. BiometricLockScreen muestra mensaje veraz para E2EE cuando hardware existe pero requiere contraseña maestra', (tester) async {
      final backend = _SimulatedE2EEBackend();
      final fakeBio = _FakeBiometricService(hardwareAvailable: true);
      late AuthController auth;
      await tester.runAsync(() async {
        auth = await createRegisteredController(backend, biometric: fakeBio);
      });
      auth.lock();

      await tester.pumpWidget(
        ChangeNotifierProvider<AuthController>.value(
          value: auth,
          child: MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: const BiometricLockScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Ingresa tu contraseña maestra para desbloquear tu bóveda E2EE.'),
        findsOneWidget,
      );
      expect(
        find.textContaining('La biometría no está disponible'),
        findsNothing,
      );

      // Probar rechazo de contraseña incorrecta y posterior desbloqueo correcto en BiometricLockScreen
      await tester.enterText(
        find.widgetWithText(TextField, 'Contraseña maestra'),
        'WrongPass#999!',
      );
      await tester.tap(find.text('Desbloquear bóveda'));
      await tester.pump();
      for (int i = 0; i < 60 && auth.failedUnlockAttempts == 0; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(find.textContaining('Intentos restantes: 4'), findsOneWidget);
      expect(auth.isLocked, isTrue);

      await tester.enterText(
        find.widgetWithText(TextField, 'Contraseña maestra'),
        'MasterPassword#2026!',
      );
      await tester.tap(find.text('Desbloquear bóveda'));
      await tester.pump();
      for (int i = 0; i < 60 && auth.isLocked; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(auth.isLocked, isFalse);
      expect(auth.e2eeClient.isVaultUnlocked, isTrue);

      await tester.runAsync(() => auth.logout());
    });

    testWidgets('6. RegisterScreen muestra Recovery Key de 64 hex, exige confirmación y transiciona sin residuos', (tester) async {
      final backend = _SimulatedE2EEBackend();
      final tokenStorage = TokenStorageService();
      final e2eeClient = E2EEClientService(
        api: E2EEApiService(
          baseUrl: 'http://127.0.0.1:5000',
          client: backend.createClient(),
        ),
        deviceIdentity: AndroidDeviceIdentityService(),
        tokenStorage: tokenStorage,
        customDbDirectory: tempDir.path,
      );
      final auth = AuthController(
        api: ApiService(),
        tokenStorage: tokenStorage,
        biometric: _FakeBiometricService(),
        vault: VaultRepository(),
        e2eeClient: e2eeClient,
      );

      await tester.pumpWidget(
        ChangeNotifierProvider<AuthController>.value(
          value: auth,
          child: MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: const RegisterScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), 'reg_clean_user');
      await tester.enterText(fields.at(1), 'SuperSecure#2026');
      await tester.enterText(fields.at(2), 'SuperSecure#2026');

      await tester.tap(find.text('Crear cuenta E2EE'));
      await tester.pump();
      for (int i = 0;
          i < 60 && (auth.pendingRecoveryKeyBackup == null || auth.isLoading);
          i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      // Debe mostrar Recovery Key de 64 caracteres hex y botón deshabilitado hasta confirmar checkbox
      expect(find.text('¡Cuenta E2EE creada!'), findsOneWidget);
      final recKey = auth.pendingRecoveryKeyBackup;
      expect(recKey, isNotNull);
      expect(recKey!.length, equals(64));

      final continueBtnFinder = find.widgetWithText(FilledButton, 'Ir a mi bóveda E2EE');
      expect(tester.widget<FilledButton>(continueBtnFinder).onPressed, isNull);

      // Marcar confirmación y continuar
      await tester.ensureVisible(find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(continueBtnFinder).onPressed, isNotNull);

      await tester.ensureVisible(continueBtnFinder);
      await tester.pumpAndSettle();
      await tester.tap(continueBtnFinder);
      await tester.runAsync(() async => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();

      // Estado final consistente: autenticado, desbloqueado, sin Recovery Key en memoria
      expect(auth.isAuthenticated, isTrue);
      expect(auth.username, equals('reg_clean_user'));
      expect(auth.isE2EE, isTrue);
      expect(auth.isLocked, isFalse);
      expect(auth.pendingRecoveryKeyBackup, isNull);

      // Logout + posterior login funciona a la primera sin residuos
      await tester.runAsync(() async {
        await auth.logout();
        expect(auth.isAuthenticated, isFalse);

        final relogin = await auth.login(
          username: 'reg_clean_user',
          masterPassword: 'SuperSecure#2026',
        );
        expect(relogin.isE2EE, isTrue);
        expect(auth.isAuthenticated, isTrue);

        await auth.logout();
      });
    });

    test('7. Parche 1 — Login Offline con biometría -> Crear credencial -> logout() -> quickBiometricAccess() entra directo Offline conservando credencial', () async {
      final backend = _SimulatedE2EEBackend();
      final fakeBio = _FakeBiometricService(
        hardwareAvailable: true,
        enrolledInOs: true,
        shouldAuthenticate: true,
      );
      final auth = await createRegisteredController(backend, biometric: fakeBio);

      // Salir para reproducir el flujo exacto del usuario en Modo Offline
      await auth.logout();
      backend.challengeError = const SocketException('Connection refused');
      backend.pullError = const SocketException('Connection refused');
      backend.pushError = const SocketException('Connection refused');

      // 1. Login Offline marcando "Usar biometría en próximos accesos"
      final offlineLogin = await auth.login(
        username: 'etapa1_user',
        masterPassword: 'MasterPassword#2026!',
        enableBiometric: true,
      );
      expect(offlineLogin.isE2EE, isTrue);
      expect(offlineLogin.isOffline, isTrue);
      expect(await auth.tokenStorage.username, equals('etapa1_user'));
      expect(await auth.tokenStorage.biometricUsername, equals('etapa1_user'));
      expect(await auth.tokenStorage.getBiometricVekHex('etapa1_user'), isNotNull);
      // Confirmar que E2EEApiService nunca expone ni envía el marcador offline como Bearer
      expect(auth.e2eeClient.api.accessToken, isNull);

      // 2. Crear una credencial nueva en Modo Offline
      await auth.addCredential(
        sitioWeb: 'manual-offline-cred.test',
        loginUser: 'owner@local',
        password: 'OwnerOffline#2026!',
        categoria: 'Otros',
        notas: 'Creada manualmente offline',
      );
      expect(auth.credentials.length, equals(1));

      // 3. Cerrar sesión normal -> el vínculo biométrico se conserva para LoginScreen
      await auth.logout();
      expect(auth.isAuthenticated, isFalse);
      expect(auth.enrolledBiometricUsername, equals('etapa1_user'));
      expect(await auth.tokenStorage.getBiometricVekHex('etapa1_user'), isNotNull);

      // 4. Tocar huella en LoginScreen (quickBiometricAccessWithResult) en Modo Offline
      final status = await auth.quickBiometricAccessWithResult();
      expect(status, equals(QuickBiometricStatus.success));
      expect(fakeBio.authenticateCalls, equals(1));
      expect(auth.isAuthenticated, isTrue);
      expect(auth.isLocked, isFalse);
      expect(auth.username, equals('etapa1_user'));
      expect(auth.credentials.length, equals(1));
      expect(auth.credentials.single.sitioWeb, equals('manual-offline-cred.test'));
      expect(auth.credentials.single.notas, equals('Creada manualmente offline'));

      await auth.logout(clearBiometric: true);
    });

    test('8. Parche 1 — Desactivar biometría / Desvincular huella borra lockbox_biometric_vek_<user> y evita abrir sensor', () async {
      final backend = _SimulatedE2EEBackend();
      final fakeBio = _FakeBiometricService(
        hardwareAvailable: true,
        enrolledInOs: true,
      );
      final auth = await createRegisteredController(backend, biometric: fakeBio);

      expect(await auth.setBiometricUnlockEnabled(true), isTrue);
      expect(await auth.tokenStorage.getBiometricVekHex('etapa1_user'), isNotNull);

      // Desactivar desde VaultScreen -> borra VEK y usuario vinculado
      expect(await auth.setBiometricUnlockEnabled(false), isTrue);
      expect(await auth.tokenStorage.getBiometricVekHex('etapa1_user'), isNull);
      expect(await auth.tokenStorage.biometricUsername, isNull);
      expect(await auth.tokenStorage.isBiometricEnabled(), isFalse);

      await auth.logout();
      final callsBefore = fakeBio.authenticateCalls;
      final status = await auth.quickBiometricAccessWithResult();
      expect(status, equals(QuickBiometricStatus.noEnrolledAccount));
      // No debe siquiera abrir el prompt del sensor si no hay cuenta vinculada
      expect(fakeBio.authenticateCalls, equals(callsBefore));
    });

    testWidgets('9. Parche 1 — Respuesta clara cuando Android devuelve NotEnrolled (sin huellas en Ajustes)', (tester) async {
      final backend = _SimulatedE2EEBackend();
      final noFingerBio = _FakeBiometricService(
        hardwareAvailable: true,
        enrolledInOs: false,
      );
      late AuthController auth;
      await tester.runAsync(() async {
        auth = await createRegisteredController(backend, biometric: noFingerBio);
      });

      // 1. Mapeo exacto de PlatformException.code de local_auth
      expect(
        BiometricService.mapPlatformExceptionCode('NotEnrolled'),
        equals(BiometricAuthResult.notEnrolled),
      );
      expect(
        BiometricService.mapPlatformExceptionCode('PasscodeNotSet'),
        equals(BiometricAuthResult.passcodeNotSet),
      );
      expect(
        BiometricService.mapPlatformExceptionCode('LockedOut'),
        equals(BiometricAuthResult.lockedOut),
      );

      // 2. Activar biometría desde VaultScreen debe fallar con diagnóstico claro
      late bool enabledOk;
      await tester.runAsync(() async {
        enabledOk = await auth.setBiometricUnlockEnabled(true);
      });
      expect(enabledOk, isFalse);
      expect(
        auth.lastBiometricError,
        contains('No tienes ninguna huella registrada en los Ajustes de Android'),
      );

      // 3. En LoginScreen, intentar marcar "Usar biometría" informa de inmediato
      await tester.runAsync(() => auth.logout());
      await tester.pumpWidget(
        ChangeNotifierProvider<AuthController>.value(
          value: auth,
          child: MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: const LoginScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Sin huellas registradas en Ajustes de Android'),
        findsOneWidget,
      );
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('No tienes ninguna huella registrada en los Ajustes de Android'),
        findsOneWidget,
      );
    });
  });
}
