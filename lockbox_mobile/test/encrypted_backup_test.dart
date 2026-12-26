import 'dart:convert';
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
import 'package:lockbox_mobile/screens/vault_screen.dart';
import 'package:lockbox_mobile/services/android_device_identity_service.dart';
import 'package:lockbox_mobile/services/api_service.dart';
import 'package:lockbox_mobile/services/backup_file_platform_service.dart';
import 'package:lockbox_mobile/services/biometric_service.dart';
import 'package:lockbox_mobile/services/e2ee_api_service.dart';
import 'package:lockbox_mobile/services/e2ee_client_service.dart';
import 'package:lockbox_mobile/services/encrypted_backup_service.dart';
import 'package:lockbox_mobile/services/token_storage_service.dart';

class _NoPromptBio extends BiometricService {
  @override
  Future<bool> isBiometricAvailable() async => false;

  @override
  Future<bool> hasEnrolledBiometrics() async => false;
}

Future<void> _pumpCloseFrames(WidgetTester tester) async {
  await tester.pump();
  expect(tester.takeException(), isNull);
  await tester.pump(const Duration(milliseconds: 50));
  expect(tester.takeException(), isNull);
  await tester.pump(const Duration(milliseconds: 100));
  expect(tester.takeException(), isNull);
  await tester.pump(const Duration(milliseconds: 200));
  expect(tester.takeException(), isNull);
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 100)),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

String _flipOneHexChar(String hex) {
  final first = hex[0].toLowerCase();
  final flipped = first == 'a' ? 'b' : 'a';
  return '$flipped${hex.substring(1)}';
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

  group('Respaldo Cifrado Portable (.lockbox) — Criptografía y UI', () {
    late Directory tempDir;

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      tempDir = Directory.systemTemp.createTempSync('lockbox_backup_test_');
    });

    tearDown(() {
      try {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    });

    AuthController createAuth(Directory dbDir) {
      final failClient = MockClient((_) async {
        throw const SocketException('Offline backup test');
      });
      final tok = TokenStorageService();
      final api = E2EEApiService(
        baseUrl: 'http://127.0.0.1:5000',
        client: failClient,
      );
      final client = E2EEClientService(
        api: api,
        deviceIdentity: AndroidDeviceIdentityService(),
        tokenStorage: tok,
        customDbDirectory: dbDir.path,
      );
      return AuthController(
        api: ApiService(client: failClient),
        tokenStorage: tok,
        biometric: _NoPromptBio(),
        vault: VaultRepository(),
        e2eeClient: client,
      );
    }

    test(
      '1. Forense 0 texto plano en .lockbox + rechazo de clave errónea y adulteración de ciphertext/nonce/salt/AAD',
      () async {
        const backupPwd = 'UsbBackupMaster!2026#Strong';
        const creds = [
          Credential(
            id: 'cred-bank-001',
            sitioWeb: 'https://mi-banco-real.test',
            loginUser: 'titular_secreto@correo.test',
            password: 'ClaveBancariaUltraSecreta#987',
            categoria: 'Bancos VIP',
            notas: 'PIN cajero y pregunta seguridad',
          ),
          Credential(
            id: 'cred-mail-002',
            sitioWeb: 'https://gmail-personal.test',
            loginUser: 'mi_gmail_real@test.local',
            password: 'GmailSuperClave#456!',
            categoria: 'Trabajo',
            notas: 'Recuperación 2FA',
          ),
        ];

        final exported = await EncryptedBackupService.exportEncryptedBackup(
          credentials: creds,
          customCategories: const ['Bancos VIP'],
          backupPassword: backupPwd,
          useIsolate: false,
        );

        expect(EncryptedBackupService.isValidBackupEnvelope(exported), isTrue);
        expect(EncryptedBackupService.isValidBackupEnvelope('no json'), isFalse);
        expect(
          EncryptedBackupService.isValidBackupEnvelope('{"magic":"OTHER"}'),
          isFalse,
        );

        // Escaneo forense: 0 secretos en texto plano
        for (final forbidden in [
          'mi-banco-real.test',
          'titular_secreto@correo.test',
          'ClaveBancariaUltraSecreta#987',
          'Bancos VIP',
          'PIN cajero y pregunta seguridad',
          'gmail-personal.test',
          'GmailSuperClave#456!',
          'Recuperación 2FA',
          backupPwd,
        ]) {
          expect(exported.contains(forbidden), isFalse, reason: forbidden);
        }

        // Contraseña equivocada -> BackupAuthException
        await expectLater(
          () => EncryptedBackupService.importEncryptedBackup(
            rawContent: exported,
            backupPassword: 'WrongBackupPassword#2026',
            useIsolate: false,
          ),
          throwsA(isA<BackupAuthException>()),
        );

        // Adulterar ciphertext
        final env = json.decode(exported) as Map<String, dynamic>;
        final tamperedCt = Map<String, dynamic>.from(env)
          ..['ciphertext'] = _flipOneHexChar(env['ciphertext'] as String);
        await expectLater(
          () => EncryptedBackupService.importEncryptedBackup(
            rawContent: json.encode(tamperedCt),
            backupPassword: backupPwd,
            useIsolate: false,
          ),
          throwsA(isA<BackupAuthException>()),
        );

        // Adulterar nonce
        final tamperedNonce = Map<String, dynamic>.from(env)
          ..['nonce'] = _flipOneHexChar(env['nonce'] as String);
        await expectLater(
          () => EncryptedBackupService.importEncryptedBackup(
            rawContent: json.encode(tamperedNonce),
            backupPassword: backupPwd,
            useIsolate: false,
          ),
          throwsA(isA<BackupAuthException>()),
        );

        // Adulterar salt
        final kdf = Map<String, dynamic>.from(env['kdf'] as Map<String, dynamic>);
        kdf['salt'] = _flipOneHexChar(kdf['salt'] as String);
        final tamperedSalt = Map<String, dynamic>.from(env)..['kdf'] = kdf;
        await expectLater(
          () => EncryptedBackupService.importEncryptedBackup(
            rawContent: json.encode(tamperedSalt),
            backupPassword: backupPwd,
            useIsolate: false,
          ),
          throwsA(isA<BackupAuthException>()),
        );

        // Adulterar exported_at (incluido en AAD)
        final tamperedAad = Map<String, dynamic>.from(env)
          ..['exported_at'] = '2020-01-01T00:00:00.000Z';
        await expectLater(
          () => EncryptedBackupService.importEncryptedBackup(
            rawContent: json.encode(tamperedAad),
            backupPassword: backupPwd,
            useIsolate: false,
          ),
          throwsA(isA<BackupAuthException>()),
        );
      },
    );

    test(
      '2. Restauración completa en bóveda nueva desde cero + re-importación idempotente (0 duplicados)',
      () async {
        final dirA = Directory('${tempDir.path}/vault_a')..createSync();
        final dirB = Directory('${tempDir.path}/vault_b')..createSync();
        final authA = createAuth(dirA);
        addTearDown(() => authA.e2eeClient.close());

        await authA.register(
          username: 'user_origin',
          masterPassword: 'OriginPassword!2026',
        );
        await authA.completeRegistrationAfterBackup(enterVaultDirectly: true);
        await authA.addCustomCategory('Cuentas Ahorro');
        await authA.addCredential(
          sitioWeb: 'banco-a.test',
          loginUser: 'user_a@test.local',
          password: 'BankAPassword!2026',
          categoria: 'Cuentas Ahorro',
          notas: 'Nota original A',
        );
        await authA.addCredential(
          sitioWeb: 'gmail-a.test',
          loginUser: 'mail_a@test.local',
          password: 'MailAPassword!2026',
          categoria: 'Otros',
          notas: 'Nota original B',
        );

        const backupPwd = 'PortableUsbKey!2026';
        final backupJson = await authA.createEncryptedBackupContent(
          backupPwd,
          useIsolate: false,
        );
        authA.e2eeClient.close();

        // Nueva instalación limpia (otro teléfono/bóveda)
        FlutterSecureStorage.setMockInitialValues({});
        final authB = createAuth(dirB);
        addTearDown(() => authB.e2eeClient.close());
        await authB.register(
          username: 'user_restored',
          masterPassword: 'RestoredPassword!2026',
        );
        await authB.completeRegistrationAfterBackup(enterVaultDirectly: true);

        final firstImport = await authB.importEncryptedBackupContent(
          backupJson,
          backupPwd,
          useIsolate: false,
        );
        expect(firstImport.importedCredentials, equals(2));
        expect(firstImport.skippedDuplicates, equals(0));
        expect(firstImport.importedCategories, equals(1));
        expect(authB.credentials.length, equals(2));
        expect(authB.customCategories, contains('Cuentas Ahorro'));

        // Re-importar el mismo archivo -> 0 duplicados
        final secondImport = await authB.importEncryptedBackupContent(
          backupJson,
          backupPwd,
          useIsolate: false,
        );
        expect(secondImport.importedCredentials, equals(0));
        expect(secondImport.skippedDuplicates, equals(2));
        expect(secondImport.importedCategories, equals(0));
        expect(authB.credentials.length, equals(2));
      },
    );

    testWidgets(
      '3. UI VaultScreen: diálogos Exportar/Importar (.lockbox) sin Pantalla Roja en pantalla compacta 320x568 con teclado',
      (tester) async {
        final auth = createAuth(tempDir);
        addTearDown(() => auth.e2eeClient.close());
        await tester.runAsync(() async {
          await auth.register(
            username: 'ui_backup_user',
            masterPassword: 'UiBackupPassword!2026',
          );
          await auth.completeRegistrationAfterBackup(enterVaultDirectly: true);
          await auth.addCredential(
            sitioWeb: 'ui-bank.test',
            loginUser: 'uibank@test.local',
            password: 'UiBankSecret!2026',
            categoria: 'Bancos',
          );
        });

        String? savedFileName;
        String? savedContent;
        bool pickerGuardSeenTrueOnSave = false;
        bool pickerGuardSeenTrueOnOpen = false;

        final fakePlatform = BackupFilePlatformService(
          saveOverride: (name, content) async {
            pickerGuardSeenTrueOnSave = auth.isExternalFilePickerActive;
            savedFileName = name;
            savedContent = content;
            return true;
          },
          openOverride: () async {
            pickerGuardSeenTrueOnOpen = auth.isExternalFilePickerActive;
            return savedContent;
          },
        );

        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        const compactMq = MediaQueryData(
          size: Size(320, 568),
          devicePixelRatio: 1.0,
          viewInsets: EdgeInsets.only(bottom: 300),
          textScaler: TextScaler.linear(1.2),
        );

        await tester.pumpWidget(
          MediaQuery(
            data: compactMq,
            child: ChangeNotifierProvider<AuthController>.value(
              value: auth,
              child: MaterialApp(
                theme: ThemeData.dark(useMaterial3: true),
                home: VaultScreen(backupFileService: fakePlatform),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Abrir menú ⋮ -> Exportar respaldo (.lockbox)
        await tester.tap(find.byTooltip('Opciones de bóveda'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Exportar respaldo (.lockbox)'));
        await tester.pumpAndSettle();
        expect(find.text('Exportar respaldo cifrado'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Probar validación y luego exportar
        await tester.tap(find.widgetWithText(FilledButton, 'Exportar'));
        await tester.pump();
        expect(
          find.text('Usa una contraseña de al menos 8 caracteres.'),
          findsOneWidget,
        );

        await tester.enterText(
          find.widgetWithText(TextField, 'Contraseña del respaldo'),
          'ExportDialogPass!2026',
        );
        await tester.enterText(
          find.widgetWithText(TextField, 'Confirmar contraseña'),
          'ExportDialogPass!2026',
        );
        await tester.tap(find.widgetWithText(FilledButton, 'Exportar'));
        await _pumpCloseFrames(tester);
        await tester.runAsync(() async {
          for (int i = 0; i < 100 && savedContent == null; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
        });
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);

        expect(pickerGuardSeenTrueOnSave, isTrue);
        expect(auth.isExternalFilePickerActive, isFalse);
        expect(savedFileName, startsWith('lockbox_respaldo_'));
        expect(savedFileName, endsWith('.lockbox'));
        expect(savedContent, isNotNull);
        expect(EncryptedBackupService.isValidBackupEnvelope(savedContent!), isTrue);

        // Descartar SnackBar del resultado de exportación antes de reabrir el menú en 320x568 con teclado
        ScaffoldMessenger.of(tester.element(find.byType(VaultScreen)))
            .clearSnackBars();
        await tester.pumpAndSettle();

        // Abrir menú ⋮ -> Importar respaldo (.lockbox)
        await tester.tap(find.byTooltip('Opciones de bóveda'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Importar respaldo (.lockbox)'));
        await tester.pumpAndSettle();
        expect(find.text('Importar respaldo cifrado'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.enterText(
          find.widgetWithText(TextField, 'Contraseña del respaldo'),
          'ExportDialogPass!2026',
        );
        await tester.tap(find.widgetWithText(FilledButton, 'Importar'));
        await _pumpCloseFrames(tester);
        await tester.runAsync(() async {
          for (int i = 0; i < 100; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 100));
            if (i >= 15 && !auth.isExternalFilePickerActive) break;
          }
        });
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);

        expect(pickerGuardSeenTrueOnOpen, isTrue);
        expect(auth.isExternalFilePickerActive, isFalse);
        expect(find.textContaining('omitidas por existir'), findsOneWidget);
        expect(auth.credentials.length, equals(1));
      },
    );
  });
}
