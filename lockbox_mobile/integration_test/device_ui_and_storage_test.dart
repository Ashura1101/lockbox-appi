import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:sqlite3/sqlite3.dart';

import 'package:lockbox_mobile/controllers/auth_controller.dart';
import 'package:lockbox_mobile/core/crypto/crypto_e2ee.dart';
import 'package:lockbox_mobile/repositories/vault_repository.dart';
import 'package:lockbox_mobile/screens/biometric_lock_screen.dart';
import 'package:lockbox_mobile/screens/login_screen.dart';
import 'package:lockbox_mobile/screens/vault_screen.dart';
import 'package:lockbox_mobile/services/android_device_identity_service.dart';
import 'package:lockbox_mobile/services/api_service.dart';
import 'package:lockbox_mobile/services/biometric_service.dart';
import 'package:lockbox_mobile/services/e2ee_api_service.dart';
import 'package:lockbox_mobile/services/e2ee_client_service.dart';
import 'package:lockbox_mobile/services/e2ee_local_vault_service.dart';
import 'package:lockbox_mobile/services/token_storage_service.dart';

String _bytesToHex(List<int> bytes) {
  final sb = StringBuffer();
  for (final b in bytes) {
    sb.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return sb.toString();
}

List<int> _hexToBytes(String hex) {
  final clean = hex.replaceAll(' ', '').trim();
  final out = <int>[];
  for (int i = 0; i < clean.length; i += 2) {
    out.add(int.parse(clean.substring(i, i + 2), radix: 16));
  }
  return out;
}

class _NoPromptBiometricService extends BiometricService {
  @override
  Future<bool> isBiometricAvailable() async => false;

  @override
  Future<bool> authenticate({String reason = ''}) async => false;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const testStorageKeystore = FlutterSecureStorage(
    aOptions: AndroidOptions(
      sharedPreferencesName: 'lockbox_phase272_keystore_test',
      resetOnError: false,
    ),
  );
  const testStorageCorrupt = FlutterSecureStorage(
    aOptions: AndroidOptions(
      sharedPreferencesName: 'lockbox_phase272_keystore_corrupt',
      resetOnError: false,
    ),
  );

  group('Phase 2.7.2 Physical Device Validation: UI, Keystore & Native SQLite', () {
    tearDownAll(() async {
      await testStorageKeystore.deleteAll();
      await testStorageCorrupt.deleteAll();
    });

    testWidgets('1. UI Navigation & Rendering on Physical Phone (No Render Calls)', (tester) async {
      final offlineMockHttp = MockClient((_) async => http.Response('{"error":"offline"}', 503));
      final tempDir = await getTemporaryDirectory();
      final uiTestDir = Directory('${tempDir.path}/phase272_ui_vault');
      if (!uiTestDir.existsSync()) uiTestDir.createSync(recursive: true);

      final e2eeApi = E2EEApiService(baseUrl: 'http://127.0.0.1:59999', client: offlineMockHttp);
      final devId = AndroidDeviceIdentityService(storage: testStorageKeystore);
      final tokenStorage = TokenStorageService(storage: testStorageKeystore);
      final e2eeClient = E2EEClientService(
        api: e2eeApi,
        deviceIdentity: devId,
        tokenStorage: tokenStorage,
        customDbDirectory: uiTestDir.path,
      );
      final authController = AuthController(
        api: ApiService(client: offlineMockHttp),
        tokenStorage: tokenStorage,
        biometric: _NoPromptBiometricService(),
        vault: VaultRepository(),
        e2eeClient: e2eeClient,
      );

      Widget wrap(Widget home, String keyName) {
        return ChangeNotifierProvider<AuthController>.value(
          value: authController,
          child: MaterialApp(
            key: ValueKey(keyName),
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
      }

      // 1A. LoginScreen
      await tester.pumpWidget(wrap(const LoginScreen(), 'login'));
      await tester.pumpAndSettle();
      expect(find.text('LOCKBOX'), findsOneWidget);
      expect(find.text('Iniciar sesión'), findsOneWidget);
      expect(find.text('¿No tienes cuenta? Regístrate'), findsOneWidget);
      expect(find.text('Recuperar cuenta con Recovery Key'), findsOneWidget);
      expect(find.text('Migrar cuenta legada a E2EE'), findsOneWidget);

      // 1B. Navigate to RegisterScreen & back (no network call)
      await tester.tap(find.text('¿No tienes cuenta? Regístrate'));
      await tester.pumpAndSettle();
      expect(find.text('Registrarse (E2EE)'), findsOneWidget);
      expect(find.text('Crear cuenta E2EE'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      // 1C. Navigate to RecoveryScreen & back
      await tester.tap(find.text('Recuperar cuenta con Recovery Key'));
      await tester.pumpAndSettle();
      expect(find.text('Recuperar bóveda E2EE'), findsOneWidget);
      expect(find.text('Recuperar bóveda'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      // 1D. Navigate to MigrationScreen & verify no purge button
      await tester.tap(find.text('Migrar cuenta legada a E2EE'));
      await tester.pumpAndSettle();
      expect(find.text('Migrar cuenta a E2EE'), findsOneWidget);
      expect(find.text('Iniciar migración E2EE'), findsOneWidget);
      expect(find.textContaining('Purgar'), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();

      // 1E. VaultScreen & AddCredentialScreen + Password Generator
      await tester.pumpWidget(wrap(const VaultScreen(), 'vault'));
      await tester.pumpAndSettle();
      expect(find.text('Mi Bóveda'), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsOneWidget);
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      expect(find.text('Nueva credencial'), findsOneWidget);
      expect(find.text('Guardar credencial'), findsOneWidget);

      // Open password generator dialog
      await tester.tap(find.byTooltip('Generar contraseña segura'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget);
      Navigator.of(tester.element(find.byType(Dialog))).pop();
      await tester.pumpAndSettle();

      // 1F. BiometricLockScreen (render check without triggering destructive auth)
      await tester.pumpWidget(wrap(const BiometricLockScreen(), 'lock'));
      await tester.pumpAndSettle();
      expect(find.text('Bóveda bloqueada'), findsOneWidget);
      expect(find.text('Desbloquear bóveda'), findsOneWidget);

      e2eeClient.close();
      if (uiTestDir.existsSync()) uiTestDir.deleteSync(recursive: true);
      // ignore: avoid_print
      print('[PHASE_272_UI] ALL_SCREENS_RENDERED_AND_NAVIGATED_OK');
    });

    testWidgets('2. REAL Android Keystore: Ed25519 Creation, Signing & Corruption Rejection (NO MOCKS)',
        (tester) async {
      await testStorageKeystore.deleteAll();
      await testStorageCorrupt.deleteAll();

      // 2A. Creation & real RFC 8032 signing backed by real Android Keystore
      final identity = AndroidDeviceIdentityService(storage: testStorageKeystore);
      await identity.ensureInitialized(defaultDeviceName: 'Phase272 Physical Phone');
      final deviceId = await identity.getDeviceId();
      final pubHex = await identity.getDevicePublicKeyHex();
      expect(deviceId.startsWith('dev_'), isTrue);
      expect(pubHex.length, equals(64));

      const chalHex = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
      final sigChalHex = await identity.signChallengeHex(chalHex);
      expect(sigChalHex.length, equals(128));
      expect(
        await verifyEd25519(_hexToBytes(pubHex), _hexToBytes(chalHex), _hexToBytes(sigChalHex)),
        isTrue,
      );

      const utf8Msg = 'LOCKBOX_DEVICE_POP_V2:physical-device-check';
      final sigUtf8Hex = await identity.signUtf8(utf8Msg);
      expect(
        await verifyEd25519(_hexToBytes(pubHex), utf8.encode(utf8Msg), _hexToBytes(sigUtf8Hex)),
        isTrue,
      );

      // Reload from real storage in a fresh instance
      final reloaded = AndroidDeviceIdentityService(storage: testStorageKeystore);
      await reloaded.ensureInitialized();
      expect(await reloaded.getDeviceId(), equals(deviceId));
      expect(await reloaded.getDevicePublicKeyHex(), equals(pubHex));

      // 2B. Corruption rejection without silent regeneration or wipe
      final corruptInit = AndroidDeviceIdentityService(storage: testStorageCorrupt);
      await corruptInit.ensureInitialized(defaultDeviceName: 'Corrupt Test');
      final origCorruptId = await corruptInit.getDeviceId();
      // Deliberately corrupt public key in isolated namespace
      await testStorageCorrupt.write(
        key: 'lockbox_device_pub_hex',
        value: 'ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff',
      );

      final corruptReload = AndroidDeviceIdentityService(storage: testStorageCorrupt);
      await expectLater(
        () => corruptReload.ensureInitialized(),
        throwsA(isA<DeviceIdentityException>()),
      );
      // Confirm device_id was NOT silently regenerated or wiped
      final stillStoredId = await testStorageCorrupt.read(key: 'lockbox_device_id');
      expect(stillStoredId, equals(origCorruptId));

      // ignore: avoid_print
      print('[PHASE_272_KEYSTORE] REAL_KEYSTORE_CREATE_SIGN_CORRUPT_OK device_id=$deviceId');
    });

    testWidgets('3. Native SQLite (libsqlite3.so ARM64): Encrypt, AAD Tamper, Lock/Reopen & Forensic Scan',
        (tester) async {
      final supportDir = await getApplicationSupportDirectory();
      final dbPath =
          '${supportDir.path}/phase272_sqlite_test_${DateTime.now().millisecondsSinceEpoch}.db';
      const syntheticUid = 'phase272-arm64-user-0001';
      const syntheticMaster = 'Arm64MasterPass!#2026';
      const syntheticSite = 'https://arm64-physical.lockbox.test';
      const syntheticUser = 'arm64_synth_user';
      const syntheticPass = 'Arm64PhysicalSecret!#2026';
      const syntheticNotes = 'Nota sintetica ARM64';

      try {
        // 3A. Create vault & encrypt credential using real libsqlite3.so on ARM64
        final initRes = await E2EELocalVaultService.initializeNewVault(
          dbPath: dbPath,
          usuarioId: syntheticUid,
          masterPassword: syntheticMaster,
          deviceId: 'dev_arm64_phys_01',
          username: 'arm64_tester',
        );
        final vault = initRes.vault;
        final vekHex = _bytesToHex(vault.vek!);
        expect(vault.isUnlocked, isTrue);

        final itemId = await vault.addCredential(
          sitioWeb: syntheticSite,
          loginUser: syntheticUser,
          password: syntheticPass,
          categoria: 'Trabajo',
          notas: syntheticNotes,
        );
        final fetched = await vault.getCredential(itemId);
        expect(fetched['password'], equals(syntheticPass));
        expect(fetched['sitio_web'], equals(syntheticSite));

        // 3B. Lock (VEK cleared from RAM) -> Close -> Reopen from flash storage
        vault.lock();
        expect(vault.isUnlocked, isFalse);
        expect(vault.vek, isNull);
        vault.close();

        // Wrong password must fail
        await expectLater(
          () => E2EELocalVaultService.openVault(dbPath: dbPath, masterPassword: 'WrongPassword!'),
          throwsA(isA<AuthenticationFailedException>()),
        );

        // Correct password reopens & decrypts
        final reopened = await E2EELocalVaultService.openVault(
          dbPath: dbPath,
          masterPassword: syntheticMaster,
        );
        final afterReopen = await reopened.getCredential(itemId);
        expect(afterReopen['password'], equals(syntheticPass));
        expect(afterReopen['notas'], equals(syntheticNotes));

        // 3C. Forensic raw-byte inspection of .db file on phone flash
        final rawBytes = File(dbPath).readAsBytesSync();
        final rawAscii = String.fromCharCodes(rawBytes.where((b) => b >= 32 && b <= 126));
        expect(rawAscii.contains(syntheticPass), isFalse);
        expect(rawAscii.contains(syntheticSite), isFalse);
        expect(rawAscii.contains(syntheticUser), isFalse);
        expect(rawAscii.contains(syntheticNotes), isFalse);
        expect(rawAscii.contains(syntheticMaster), isFalse);
        expect(rawAscii.contains(vekHex), isFalse);

        // 3D. Tamper ciphertext in raw SQLite and confirm AES-GCM/AAD integrity rejection
        final rawDb = sqlite3.open(dbPath);
        final row = rawDb.select('SELECT ciphertext FROM local_vault_items WHERE id = ?', [itemId]).first;
        final origCt = row['ciphertext'] as String;
        final flippedFirstChar = origCt.startsWith('a') ? 'b' : 'a';
        final tamperedCt = '$flippedFirstChar${origCt.substring(1)}';
        rawDb.execute('UPDATE local_vault_items SET ciphertext = ? WHERE id = ?', [tamperedCt, itemId]);
        rawDb.close();

        await expectLater(
          () => reopened.getCredential(itemId),
          throwsA(isA<VaultIntegrityException>()),
        );

        reopened.close();
        // ignore: avoid_print
        print('[PHASE_272_SQLITE] ARM64_NATIVE_SQLITE_FORENSIC_AND_TAMPER_OK db_bytes=${rawBytes.length}');
      } finally {
        final f = File(dbPath);
        if (f.existsSync()) f.deleteSync();
      }
    });
  });
}
