import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:sqlite3/sqlite3.dart';

import 'package:lockbox_mobile/controllers/auth_controller.dart';
import 'package:lockbox_mobile/repositories/vault_repository.dart';
import 'package:lockbox_mobile/screens/vault_screen.dart';
import 'package:lockbox_mobile/services/android_device_identity_service.dart';
import 'package:lockbox_mobile/services/api_service.dart';
import 'package:lockbox_mobile/services/biometric_service.dart';
import 'package:lockbox_mobile/services/e2ee_api_service.dart';
import 'package:lockbox_mobile/services/e2ee_client_service.dart';
import 'package:lockbox_mobile/services/token_storage_service.dart';

class _NoopBiometricService extends BiometricService {
  @override
  Future<bool> isBiometricAvailable() async => false;

  @override
  Future<bool> hasEnrolledBiometrics() async => false;
}

class _FakeVaultRepository extends VaultRepository {
  @override
  Future<List<Map<String, dynamic>>> getVaultItems() async => [];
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

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
  });

  test('normalizeAndValidateLocalBridgeUrl permite solo red local privada y bloquea nube pública', () {
    expect(
      E2EEApiService.normalizeAndValidateLocalBridgeUrl('127.0.0.1:5000'),
      'http://127.0.0.1:5000',
    );
    expect(
      E2EEApiService.normalizeAndValidateLocalBridgeUrl('192.168.1.45'),
      'http://192.168.1.45:5000',
    );
    expect(
      E2EEApiService.normalizeAndValidateLocalBridgeUrl('http://10.0.0.8:5050/'),
      'http://10.0.0.8:5050',
    );
    expect(
      E2EEApiService.normalizeAndValidateLocalBridgeUrl('http://172.16.5.2:5000'),
      'http://172.16.5.2:5000',
    );
    expect(
      E2EEApiService.normalizeAndValidateLocalBridgeUrl('localhost:5000'),
      'http://localhost:5000',
    );

    // Prohibidos: Internet pública / dominios en la nube / 172 fuera de rango RFC1918
    expect(
      () => E2EEApiService.normalizeAndValidateLocalBridgeUrl('https://lockbox-appi.onrender.com'),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => E2EEApiService.normalizeAndValidateLocalBridgeUrl('https://xyz.supabase.co'),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => E2EEApiService.normalizeAndValidateLocalBridgeUrl('http://8.8.8.8:5000'),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => E2EEApiService.normalizeAndValidateLocalBridgeUrl('http://172.32.0.1:5000'),
      throwsA(isA<FormatException>()),
    );
  });

  testWidgets('Diálogo Configurar conexión con PC abre, escribe, rechaza URL pública y cierra sin pantalla roja', (tester) async {
    final tmpDir = Directory.systemTemp.createTempSync('lockbox_pc_dlg_');
    addTearDown(() {
      try {
        tmpDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final tokenStorage = TokenStorageService();
    final e2eeClient = E2EEClientService(
      api: E2EEApiService(baseUrl: 'http://127.0.0.1:5000'),
      deviceIdentity: AndroidDeviceIdentityService(),
      tokenStorage: tokenStorage,
      customDbDirectory: tmpDir.path,
    );
    final auth = AuthController(
      api: ApiService(),
      tokenStorage: tokenStorage,
      biometric: _NoopBiometricService(),
      vault: _FakeVaultRepository(),
      e2eeClient: e2eeClient,
    );

    await tester.pumpWidget(
      ChangeNotifierProvider<AuthController>.value(
        value: auth,
        child: const MaterialApp(home: VaultScreen()),
      ),
    );
    await tester.pumpAndSettle();

    // Abrir menú ⋮ -> Configurar conexión con PC
    await tester.tap(find.byTooltip('Opciones de bóveda'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Configurar conexión con PC'));
    await tester.pumpAndSettle();

    expect(find.text('Conexión local con PC'), findsOneWidget);

    // Probar bloqueo de URL pública
    await tester.enterText(
      find.byType(TextField).last,
      'https://lockbox-appi.onrender.com',
    );
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();
    expect(find.textContaining('solo permite conectarse a tu PC en red local'), findsOneWidget);

    // Guardar IP Wi-Fi privada válida
    await tester.enterText(find.byType(TextField).last, '192.168.1.42:5000');
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();

    expect(auth.pcBridgeUrl, 'http://192.168.1.42:5000');
    expect(tester.takeException(), isNull);
    e2eeClient.close();
  });

  test('E2EEClientService envía version real en PUSH offline y auto-repara version degradada en SQLite', () async {
    final tmpDir = Directory.systemTemp.createTempSync('lockbox_heal_dart_');
    addTearDown(() {
      try {
        tmpDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    List<dynamic>? capturedMutations;
    final mockClient = MockClient((request) async {
      if (request.url.path == '/api/v2/sync/pull') {
        return http.Response(
          json.encode({
            'changes': [],
            'after_seq': 0,
            'next_seq': 0,
            'current_server_seq': 0,
            'has_more': false,
            'count': 0,
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.url.path == '/api/v2/sync/push') {
        final body = json.decode(request.body) as Map<String, dynamic>;
        capturedMutations = body['mutations'] as List<dynamic>;
        final first = capturedMutations!.first as Map<String, dynamic>;
        return http.Response(
          json.encode({
            'results': [
              {
                'status': 'APPLIED',
                'client_mutation_id': first['client_mutation_id'],
                'item_id': first['item_id'],
                'version': first['version'],
                'server_seq': 1,
              }
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.url.path == '/api/v2/vault/custom-categories') {
        return http.Response(
          json.encode({'encrypted_custom_categories': null}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('{}', 200, headers: {'content-type': 'application/json'});
    });

    final api = E2EEApiService(baseUrl: 'http://127.0.0.1:5000', client: mockClient);
    final tokenStorage = TokenStorageService();
    final client = E2EEClientService(
      api: api,
      deviceIdentity: AndroidDeviceIdentityService(),
      tokenStorage: tokenStorage,
      customDbDirectory: tmpDir.path,
    );

    await client.register(
      username: 'heal_dart',
      masterPassword: 'HealDartPassword#2026',
      preferLocalOnly: true,
    );

    // Crear y editar 2 veces offline -> version=3, base_version=0
    final itemId = await client.addCredential(
      sitioWeb: 'banco.test',
      loginUser: 'u1',
      password: 'p1',
      categoria: 'Bancos',
      syncAfter: false,
    );
    await client.updateCredential(id: itemId, notas: 'edit1', syncAfter: false);
    await client.updateCredential(id: itemId, notas: 'edit2', syncAfter: false);

    // Simular token activo y hacer sync(): debe enviar version == 3
    api.setTokens(accessToken: 'fake-jwt-for-mock');
    final summary = await client.sync();
    expect(summary.synced, isTrue);
    expect(capturedMutations, isNotNull);
    expect((capturedMutations!.first as Map<String, dynamic>)['version'], 3);

    // Simular corrupción/degradación de columna version (3 -> 1) en SQLite (estado real reportado)
    final dbPath = await client.resolveDbPath('heal_dart');
    client.close();
    final rawDb = sqlite3.open(dbPath);
    rawDb.execute(
      'UPDATE local_vault_items SET version = 1, base_version = 1 WHERE id = ?',
      [itemId],
    );
    rawDb.close();

    // Reabrir y leer: debe auto-repararse a version=3 sin lanzar VaultException
    final loginRes = await client.tryLocalLogin(
      username: 'heal_dart',
      masterPassword: 'HealDartPassword#2026',
    );
    expect(loginRes, isNotNull);
    final creds = await client.getCredentials();
    expect(creds.length, 1);
    expect(creds.first.notas, 'edit2');

    // Confirmar que SQLite quedó persistido con version=3 y base_version=3
    final checkDb = sqlite3.open(dbPath);
    final row = checkDb.select(
      'SELECT version, base_version FROM local_vault_items WHERE id = ?',
      [itemId],
    ).first;
    checkDb.close();
    expect(row['version'], 3);
    expect(row['base_version'], 3);

    client.close();
    api.dispose();
  });
}
