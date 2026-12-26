import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:lockbox_mobile/core/crypto/crypto_e2ee.dart';
import 'package:lockbox_mobile/main.dart';
import 'package:lockbox_mobile/services/android_device_identity_service.dart';
import 'package:lockbox_mobile/services/e2ee_api_service.dart';
import 'package:lockbox_mobile/services/e2ee_client_service.dart';
import 'package:lockbox_mobile/services/legacy_migration_service.dart';
import 'package:lockbox_mobile/services/token_storage_service.dart';

List<int> hexToBytes(String hex) {
  final clean = hex.replaceAll(' ', '').trim();
  final bytes = <int>[];
  for (int i = 0; i < clean.length; i += 2) {
    bytes.add(int.parse(clean.substring(i, i + 2), radix: 16));
  }
  return bytes;
}

String bytesToHex(List<int> bytes) {
  final sb = StringBuffer();
  for (final b in bytes) {
    sb.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return sb.toString();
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

  group('E2EE Client Service & GUI Integration Tests (Aligned with Real Backend Contracts)', () {
    late Directory tempDir;
    late String testDbDir;

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      tempDir = Directory.systemTemp.createTempSync('lockbox_e2ee_client_test_');
      testDbDir = tempDir.path;
    });

    tearDown(() {
      try {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    });

    test('1. Full E2EE Registration (Real Canonical Signatures & Shared VEK)', () async {
      const username = 'android_user_reg';
      const masterPassword = 'MasterPassword#2026!';
      const challengeId = 'reg-chal-uuid-001';
      const challengeNonce = '11223344556677889900aabbccddeeff11223344556677889900aabbccddeeff';

      String? serverWrappedMaster;
      String? serverAccountPub;
      String? serverDevicePub;

      final mockClient = MockClient((request) async {
        final uri = request.url.path;

        if (uri.endsWith('/api/v2/auth/register/challenge')) {
          return http.Response(
            json.encode({
              'challenge_id': challengeId,
              'challenge_nonce': challengeNonce,
              'expires_at': DateTime.now().toUtc().add(const Duration(minutes: 3)).toIso8601String(),
              'username': username,
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }

        if (uri.endsWith('/api/v2/auth/register')) {
          final body = json.decode(request.body) as Map<String, dynamic>;
          expect(body['username'], equals(username));
          expect(body['challenge_id'], equals(challengeId));
          expect(body['platform'], equals('android'));
          serverWrappedMaster = body['wrapped_vek_master'] as String;
          serverAccountPub = body['account_pub_key'] as String;
          serverDevicePub = body['device_pub_key'] as String;
          final devId = body['device_id'] as String;

          // Verificar firma canónica de cuenta
          final accMsg = utf8.encode(
            '$domainAccountRegister:$challengeId:$challengeNonce:$username:$serverAccountPub:$devId:$serverDevicePub',
          );
          final accOk = await verifyEd25519(
            hexToBytes(serverAccountPub!),
            accMsg,
            hexToBytes(body['account_signature'] as String),
          );
          expect(accOk, isTrue);

          // Verificar firma canónica de dispositivo
          final devMsg = utf8.encode('$domainDevicePopLogin:$challengeId:$challengeNonce:$devId');
          final devOk = await verifyEd25519(
            hexToBytes(serverDevicePub!),
            devMsg,
            hexToBytes(body['device_signature'] as String),
          );
          expect(devOk, isTrue);

          return http.Response(
            json.encode({
              'status': 'REGISTERED',
              'usuario_id': 'usr_android_12345',
              'username': username,
              'device_id': devId,
              'access_token': 'jwt_access_token_abc',
              'refresh_token': 'jwt_refresh_token_xyz',
              'refresh_challenge': 'ref_chal_001',
            }),
            201,
            headers: {'content-type': 'application/json'},
          );
        }

        return http.Response(json.encode({'error': 'Not found'}), 404);
      });

      final api = E2EEApiService(client: mockClient);
      final devIdentity = AndroidDeviceIdentityService();
      final tokenStorage = TokenStorageService();

      final clientService = E2EEClientService(
        api: api,
        deviceIdentity: devIdentity,
        tokenStorage: tokenStorage,
        customDbDirectory: testDbDir,
      );

      final result = await clientService.register(
        username: username,
        masterPassword: masterPassword,
        deviceName: 'Pixel 6 Android',
      );

      expect(result.username, equals(username));
      expect(result.usuarioId, equals('usr_android_12345'));
      expect(result.recoveryKeyHex.length, equals(64));
      expect(clientService.isVaultUnlocked, isTrue);
      expect(serverWrappedMaster, isNotNull);

      // Agregar credencial en la nueva bóveda
      final itemId = await clientService.addCredential(
        sitioWeb: 'https://proton.me',
        loginUser: 'android_user',
        password: 'SecretProtonPassword#1',
        categoria: 'Correo',
      );
      expect(itemId.isNotEmpty, isTrue);

      final creds = await clientService.getCredentials();
      expect(creds.length, equals(1));
      expect(creds.first.sitioWeb, equals('https://proton.me'));
      expect(creds.first.password, equals('SecretProtonPassword#1'));

      clientService.close();
    });

    test('2. Full E2EE Challenge-Response Login, Vault Metadata & Sync PULL/PUSH', () async {
      const username = 'sync_user';
      const usuarioId = 'usr_sync_01';
      const masterPassword = 'SyncMasterPassword#2026!';
      final saltBytes = generateVek().sublist(0, 16);
      final saltHex = bytesToHex(saltBytes);

      final masterSecret = await deriveMasterSecret(masterPassword, saltBytes, profile: 'A');
      final derivedKeys = await deriveKeysFromMasterSecret(masterSecret);
      final accKeyPair = await deriveEd25519KeyPair(derivedKeys.authSeed);
      final accPubHex = bytesToHex(await getEd25519PublicKeyBytes(accKeyPair));
      final vek = generateVek();
      final wrappedMaster = await wrapVekMaster(vek, derivedKeys.kek, username);
      final wrappedMasterJson = json.encode({
        'nonce': bytesToHex(wrappedMaster.nonce),
        'ciphertext': bytesToHex(wrappedMaster.ciphertext),
      });

      const challengeId = 'login-chal-01';
      const challengeNonce = '001122334455667788990011223344556677889900112233445566778899aabb';

      final remoteRecord = {
        'sitio_web': 'https://remote-sync.com',
        'login_user': 'remote_admin',
        'password': 'RemoteSecretPass#999',
        'categoria': 'Servidores',
        'notas': 'Creado en Windows',
      };
      final remoteEnc = await encryptVaultRecord(remoteRecord, vek, usuarioId, 'remote_item_01', 1);

      bool metadataCalled = false;
      bool pushCalled = false;

      final mockClient = MockClient((request) async {
        final uri = request.url.path;

        if (uri.endsWith('/api/v2/auth/challenge')) {
          return http.Response(
            json.encode({
              'challenge_id': challengeId,
              'challenge_nonce': challengeNonce,
              'salt': saltHex,
              'kdf_params': {'algorithm': 'argon2id', 'memory_cost': 19456, 'time_cost': 2, 'parallelism': 1},
              'username': username,
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }

        if (uri.endsWith('/api/v2/auth/login')) {
          final body = json.decode(request.body) as Map<String, dynamic>;
          final devId = body['device_id'] as String;
          final devPub = body['device_pub_key'] as String;

          final accMsg = utf8.encode(
            '$domainAccountAuth:$challengeId:$challengeNonce:$username:$devId:$devPub',
          );
          final accOk = await verifyEd25519(
            hexToBytes(accPubHex),
            accMsg,
            hexToBytes(body['account_signature'] as String),
          );
          expect(accOk, isTrue);

          return http.Response(
            json.encode({
              'usuario_id': usuarioId,
              'device_id': devId,
              'access_token': 'sync_jwt_access',
              'refresh_token': 'sync_jwt_refresh',
              'refresh_challenge': 'sync_ref_chal_1',
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }

        if (uri.endsWith('/api/v2/vault/metadata')) {
          metadataCalled = true;
          return http.Response(
            json.encode({
              'usuario_id': usuarioId,
              'username': username,
              'salt': saltHex,
              'account_pub_key': accPubHex,
              'kdf_params': {'algorithm': 'argon2id', 'memory_cost': 19456, 'time_cost': 2, 'parallelism': 1},
              'wrapped_vek_master': wrappedMasterJson,
              'wrapped_vek_recovery': null,
              'vault_version': 1,
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }

        if (uri.endsWith('/api/v2/sync/pull')) {
          final afterSeq = int.tryParse(request.url.queryParameters['after_seq'] ?? '0') ?? 0;
          if (afterSeq >= 12) {
            return http.Response(
              json.encode({
                'changes': [],
                'after_seq': afterSeq,
                'next_seq': afterSeq,
                'current_server_seq': 12,
                'has_more': false,
                'count': 0,
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response(
            json.encode({
              'changes': [
                {
                  'item_id': 'remote_item_01',
                  'version': 1,
                  'nonce': bytesToHex(remoteEnc.nonce),
                  'ciphertext': bytesToHex(remoteEnc.ciphertext),
                  'deleted_at': null,
                  'server_seq': 12,
                  'created_at': DateTime.now().toUtc().toIso8601String(),
                }
              ],
              'after_seq': 0,
              'next_seq': 12,
              'current_server_seq': 12,
              'has_more': false,
              'count': 1,
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }

        if (uri.endsWith('/api/v2/sync/push')) {
          pushCalled = true;
          final body = json.decode(request.body) as Map<String, dynamic>;
          final mutations = body['mutations'] as List<dynamic>;

          return http.Response(
            json.encode({
              'processed_count': mutations.length,
              'has_conflicts': false,
              'has_invalid': false,
              'results': mutations.map((m) {
                final mmap = m as Map<String, dynamic>;
                return {
                  'client_mutation_id': mmap['client_mutation_id'],
                  'item_id': mmap['item_id'],
                  'status': 'APPLIED',
                  'server_seq': 13,
                  'version': 1,
                };
              }).toList(),
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }

        return http.Response(json.encode({'error': 'Not found'}), 404);
      });

      final api = E2EEApiService(client: mockClient);
      final devIdentity = AndroidDeviceIdentityService();
      final tokenStorage = TokenStorageService();

      final clientService = E2EEClientService(
        api: api,
        deviceIdentity: devIdentity,
        tokenStorage: tokenStorage,
        customDbDirectory: testDbDir,
      );

      final loginRes = await clientService.login(username: username, masterPassword: masterPassword);
      expect(loginRes.isE2EE, isTrue);
      expect(metadataCalled, isTrue);

      final credsAfterPull = await clientService.getCredentials();
      expect(credsAfterPull.length, equals(1));
      expect(credsAfterPull.first.id, equals('remote_item_01'));
      expect(credsAfterPull.first.sitioWeb, equals('https://remote-sync.com'));
      expect(credsAfterPull.first.password, equals('RemoteSecretPass#999'));

      await clientService.addCredential(
        sitioWeb: 'https://local-mobile.com',
        loginUser: 'mobile_user',
        password: 'MobilePass#2026',
        categoria: 'Móvil',
      );
      expect(pushCalled, isTrue);

      final allCreds = await clientService.getCredentials();
      expect(allCreds.length, equals(2));

      clientService.close();
    });

    test('3. Full Account Recovery via Recovery Key (Exact Canonical Signature)', () async {
      const username = 'recovery_user';
      const usuarioId = 'usr_rec_99';
      const newMasterPassword = 'BrandNewMasterPassword#2026!';
      final recoveryKey = generateRecoveryKey();
      final recoveryKeyHex = bytesToHex(recoveryKey);
      final rkek = await deriveRkekFromRecoveryKey(recoveryKey);
      final recKeyPair = await deriveRecoveryAuthKeyPair(recoveryKey);
      final recPubHex = bytesToHex(await getEd25519PublicKeyBytes(recKeyPair));

      final vek = generateVek();
      final wrappedRec = await wrapVekRecovery(vek, rkek, username);
      final wrappedRecJson = json.encode({
        'nonce': bytesToHex(wrappedRec.nonce),
        'ciphertext': bytesToHex(wrappedRec.ciphertext),
      });

      const recChallengeId = 'rec-chal-01';
      const recChallengeNonce = 'ccddeeff00112233445566778899aabbccddeeff00112233445566778899aabb';

      final mockClient = MockClient((request) async {
        final uri = request.url.path;

        if (uri.endsWith('/api/v2/auth/recover/challenge')) {
          return http.Response(
            json.encode({
              'challenge_id': recChallengeId,
              'challenge_nonce': recChallengeNonce,
              'username': username,
              'wrapped_vek_recovery': wrappedRecJson,
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }

        if (uri.endsWith('/api/v2/auth/recover')) {
          final body = json.decode(request.body) as Map<String, dynamic>;
          final newAccPub = (body['new_account_pub_key'] as String).toLowerCase();
          final newSalt = body['new_salt'] as String;
          final newWrapped = (body['new_wrapped_vek_master'] as String).trim();

          final canonicalMsg = utf8.encode(
            '$domainAccountRecover:$recChallengeId:$recChallengeNonce:$username:$newAccPub:$newSalt:$newWrapped',
          );
          final sigOk = await verifyEd25519(
            hexToBytes(recPubHex),
            canonicalMsg,
            hexToBytes(body['recovery_signature'] as String),
          );
          expect(sigOk, isTrue);

          return http.Response(
            json.encode({
              'status': 'RECOVERED',
              'usuario_id': usuarioId,
              'username': username,
              'auth_version': 2,
              'message': 'Bóveda recuperada con éxito.',
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }

        return http.Response(json.encode({'error': 'Not found'}), 404);
      });

      final api = E2EEApiService(client: mockClient);
      final devIdentity = AndroidDeviceIdentityService();
      final tokenStorage = TokenStorageService();

      final clientService = E2EEClientService(
        api: api,
        deviceIdentity: devIdentity,
        tokenStorage: tokenStorage,
        customDbDirectory: testDbDir,
      );

      final recResult = await clientService.recoverAccount(
        username: username,
        recoveryKeyHex: recoveryKeyHex,
        newMasterPassword: newMasterPassword,
        autoLoginAfterRecovery: false,
      );

      expect(recResult.usuarioId, equals(usuarioId));
      expect(recResult.authVersion, equals(2));
      clientService.close();
    });

    test('4. Full End-to-End Legacy Fernet Migration (PBKDF2 Isolate + E2EE PUSH)', () async {
      const username = 'migrated_user';
      const legacyPassword = 'LegacyMasterPassword#2026';
      const saltHex = 'a1b2c3d4e5f67890123456789abcdef0';
      const legacyTokenB64 =
          'gAAAAABq87NwCVwXApovS5I_RPo9cIUIz_fj9bsUqT0I0fdgic2YmnYMS63zp3eIEzRnBa01TKNLsFiYybyO823BzrRFBwzxB92YeHkd-k19oTKqvra4Qso=';

      bool initMigrationCalled = false;
      bool pushCalled = false;
      bool verifyCalled = false;

      final mockClient = MockClient((request) async {
        final uri = request.url.path;

        if (uri.endsWith('/api/login')) {
          return http.Response(
            json.encode({
              'access_token': 'legacy_temp_token_11',
              'token_type': 'bearer',
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }

        if (uri.endsWith('/api/v2/migrate/export')) {
          return http.Response(
            json.encode({
              'usuario_id': 'usr_migrated_77',
              'salt_derivacion_hex': saltHex,
              'manifest_hash': 'sha256_manifest_hash_val_abc',
              'credentials': [
                {
                  'id': 'cred_legacy_001',
                  'sitio_web': 'https://legacy-bank.com',
                  'login_user': 'bank_admin',
                  'password_cifrada_b64': legacyTokenB64,
                  'categoria': 'Bancos',
                }
              ],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }

        if (uri.endsWith('/api/v2/migrate/initialize')) {
          initMigrationCalled = true;
          return http.Response(
            json.encode({
              'status': 'MIGRATION_INITIALIZED',
              'access_token': 'e2ee_migrated_access_token',
              'refresh_token': 'e2ee_migrated_refresh_token',
            }),
            201,
            headers: {'content-type': 'application/json'},
          );
        }

        if (uri.endsWith('/api/v2/sync/push')) {
          pushCalled = true;
          return http.Response(
            json.encode({
              'processed_count': 1,
              'has_conflicts': false,
              'results': [
                {
                  'client_mutation_id': 'mut_1',
                  'item_id': 'cred_legacy_001',
                  'status': 'APPLIED',
                  'server_seq': 100,
                  'version': 1,
                }
              ],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }

        if (uri.endsWith('/api/v2/migrate/verify-and-activate')) {
          verifyCalled = true;
          final body = json.decode(request.body) as Map<String, dynamic>;
          expect(body['expected_count'], equals(1));
          expect(body['manifest_hash'], equals('sha256_manifest_hash_val_abc'));

          return http.Response(
            json.encode({
              'status': 'E2EE_ACTIVE',
              'migrated_count': 1,
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }

        return http.Response(json.encode({'error': 'Not found'}), 404);
      });

      final api = E2EEApiService(client: mockClient);
      final devIdentity = AndroidDeviceIdentityService();
      final migService = LegacyMigrationService(api: api, deviceIdentity: devIdentity);

      final progressEvents = <int>[];
      final migResult = await migService.migrate(
        username: username,
        legacyPassword: legacyPassword,
        onProgress: (_, p) => progressEvents.add(p),
      );

      expect(migResult.status, equals('E2EE_ACTIVE'));
      expect(migResult.migratedCount, equals(1));
      expect(migResult.decryptedRecords.first['password'], equals('MiSuperPasswordLegado!99'));
      expect(progressEvents.last, equals(100));
      expect(initMigrationCalled, isTrue);
      expect(pushCalled, isTrue);
      expect(verifyCalled, isTrue);
    });

    testWidgets('5. GUI Wiring: LoginScreen exposes E2EE Register, Recovery & Migration flows',
        (WidgetTester tester) async {
      await tester.pumpWidget(const LockboxApp());
      await tester.pump();

      expect(find.text('LOCKBOX'), findsOneWidget);
      expect(find.text('¿No tienes cuenta? Regístrate'), findsOneWidget);
      expect(find.text('Recuperar cuenta con Recovery Key'), findsOneWidget);
      expect(find.text('Migrar cuenta legada a E2EE'), findsOneWidget);

      // Navegar a pantalla de recuperación
      await tester.tap(find.text('Recuperar cuenta con Recovery Key'));
      await tester.pumpAndSettle();
      expect(find.text('Recuperar bóveda E2EE'), findsOneWidget);

      // Volver y navegar a pantalla de migración
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Migrar cuenta legada a E2EE'));
      await tester.pumpAndSettle();
      expect(find.text('Migrar cuenta a E2EE'), findsOneWidget);
      expect(find.text('Iniciar migración E2EE'), findsOneWidget);
      // Confirmar que NO existe botón de purga en la interfaz
      expect(find.textContaining('Purgar'), findsNothing);
    });
  });
}
