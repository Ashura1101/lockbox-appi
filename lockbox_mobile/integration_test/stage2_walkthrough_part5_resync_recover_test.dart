import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:lockbox_mobile/controllers/auth_controller.dart';
import 'package:lockbox_mobile/main.dart';

import 'stage2_helpers.dart';

/// ETAPA 2 — CORRIDA 5 (PASOS 23, 24a y 25):
/// Tras restaurar `adb reverse tcp:5000 tcp:5000`:
/// - Paso 23: Sincronización de cambios pendientes (`pendingMutationCount == 0`, `'Sincronizada'`).
/// - Paso 24a: Cero duplicados y escaneo forense de bytes crudos en `vault_<username>.db`.
/// - Paso 25: Recuperación real con Recovery Key + nueva contraseña maestra vigente +
///   rechazo de contraseña antigua + relogin vigente + bloqueo final de la bóveda.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const username = String.fromEnvironment('STAGE2_USERNAME');
  const masterPwd = String.fromEnvironment('STAGE2_MASTER_PWD');
  const newMasterPwd = String.fromEnvironment('STAGE2_NEW_MASTER_PWD');
  const recoveryKey = String.fromEnvironment('STAGE2_RECOVERY_KEY');

  testWidgets('Etapa 2 Parte 5 — Pasos 23, 24a y 25 resync, forense SQLite y Recovery Key', (tester) async {
    expect(username.isNotEmpty, isTrue);
    expect(masterPwd.isNotEmpty, isTrue);
    expect(newMasterPwd.isNotEmpty, isTrue);
    expect(recoveryKey.length, equals(64));

    await tester.pumpWidget(const LockboxApp());
    await pumpUntilFound(
      tester,
      find.text('Bóveda bloqueada'),
      timeout: const Duration(seconds: 25),
      debugLabel: 'BiometricLockScreen paso 23',
    );
    await fillAndSubmitLockPassword(tester, masterPwd);
    await pumpUntilFound(
      tester,
      find.text('Mi Bóveda'),
      timeout: const Duration(seconds: 35),
      debugLabel: 'VaultScreen paso 23',
    );

    // PASO 23: Pulsar 'Sincronizar' y esperar estado Sincronizada con 0 pendientes
    await safeTap(tester, find.byTooltip('Sincronizar'));
    await pumpUntilCondition(
      tester,
      () {
        final a = readAuth(tester);
        return a.syncStatus == VaultSyncStatus.synced && a.pendingMutationCount == 0;
      },
      timeout: const Duration(seconds: 35),
      debugLabel: 'Sincronizada con 0 pendientes',
    );
    expect(find.text('Sincronizada'), findsOneWidget);
    // ignore: avoid_print
    print('[STAGE2_STEP_23] PASS Sincronizacion completada: pending=0 estado=Sincronizada');

    // PASO 24a: Cero duplicados y análisis forense de bytes crudos de SQLite en el teléfono
    final auth = readAuth(tester);
    expect(auth.credentials.length, equals(2));
    final sites = auth.credentials.map((c) => c.sitioWeb).toSet();
    expect(sites, equals({'synth-vault-02.lockbox.test', 'synth-offline-03.lockbox.test'}));

    final dbPath = await auth.e2eeClient.resolveDbPath(username);
    expect(File(dbPath).existsSync(), isTrue);
    final rawBytes = File(dbPath).readAsBytesSync();
    final dump = latin1.decode(rawBytes);

    final forbiddenPlaintexts = <String>[
      'CredTwo#Persist2026!',
      'CredThree#Offline2026!',
      'CredOne#Strong2026!%',
      'CredOne#Edited2026!%',
      'CredFour#TempDel2026!',
      'synth-vault-02.lockbox.test',
      'synth-offline-03.lockbox.test',
      'Editada offline en paso 21',
      'Creada totalmente offline',
      'Cloud Privado',
      masterPwd,
      newMasterPwd,
      recoveryKey,
    ];
    for (final secret in forbiddenPlaintexts) {
      expect(
        dump.contains(secret),
        isFalse,
        reason: 'Texto plano prohibido detectado en SQLite local',
      );
    }
    // ignore: avoid_print
    print('[STAGE2_STEP_24_SQLITE] PASS 2 credenciales activas sin duplicados; SQLite (${rawBytes.length} bytes) con 0 secretos ni categorias en claro');

    // PASO 25: Recuperación con Recovery Key y nueva contraseña maestra vigente
    await logoutFromVault(tester);
    await safeTap(tester, find.text('Recuperar cuenta con Recovery Key'));
    await pumpUntilFound(tester, find.text('Recuperar bóveda E2EE'), debugLabel: 'RecoveryScreen');

    await tester.enterText(
      find.widgetWithText(TextField, 'Nombre de usuario'),
      username,
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Recovery Key (hexadecimal)'),
      recoveryKey,
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Nueva contraseña maestra'),
      newMasterPwd,
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Confirmar nueva contraseña'),
      newMasterPwd,
    );
    await tester.pump(const Duration(milliseconds: 100));
    await safeTap(tester, find.widgetWithText(FilledButton, 'Recuperar bóveda'));

    await pumpUntilFound(
      tester,
      find.text('Mi Bóveda'),
      timeout: const Duration(seconds: 50),
      debugLabel: 'VaultScreen tras recovery',
    );
    await pumpUntilCondition(
      tester,
      () => readAuth(tester).credentials.length == 2,
      timeout: const Duration(seconds: 25),
      debugLabel: '2 credenciales recuperadas con la misma VEK',
    );
    expect(find.text('synth-vault-02.lockbox.test'), findsOneWidget);
    expect(find.text('synth-offline-03.lockbox.test'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, 'Cloud Privado'), findsOneWidget);

    // Verificar rechazo de la contraseña maestra antigua tras recuperación
    await logoutFromVault(tester);
    await fillAndSubmitLogin(tester, username: username, password: masterPwd);
    await pumpUntilCondition(
      tester,
      () => !readAuth(tester).isLoading,
      timeout: const Duration(seconds: 35),
      debugLabel: 'Fin intento con clave antigua',
    );
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('LOCKBOX'), findsOneWidget);
    expect(find.text('Mi Bóveda'), findsNothing);

    // Iniciar sesión con la nueva contraseña maestra vigente
    await fillAndSubmitLogin(tester, username: username, password: newMasterPwd);
    await pumpUntilFound(
      tester,
      find.text('Mi Bóveda'),
      timeout: const Duration(seconds: 45),
      debugLabel: 'VaultScreen con nueva clave vigente',
    );
    expect(find.text('synth-vault-02.lockbox.test'), findsOneWidget);
    expect(find.text('synth-offline-03.lockbox.test'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, 'Cloud Privado'), findsOneWidget);

    // Re-guardar 'Cloud Privado' cifrada en vault_meta de la bóveda recién recuperada
    await readAuth(tester).addCustomCategory('Cloud Privado');
    // Verificar escaneo forense final tras recuperación
    final rawAfterRec = File(dbPath).readAsBytesSync();
    final dumpAfterRec = latin1.decode(rawAfterRec);
    expect(dumpAfterRec.contains('Cloud Privado'), isFalse);
    expect(dumpAfterRec.contains('CredTwo#Persist2026!'), isFalse);
    expect(dumpAfterRec.contains(newMasterPwd), isFalse);

    // Bloquear bóveda para dejar la cuenta protegida y lista en el teléfono
    await safeTap(tester, find.byTooltip('Bloquear bóveda'));
    await pumpUntilFound(tester, find.text('Bóveda bloqueada'), debugLabel: 'Lock final');
    expect(readAuth(tester).isLocked, isTrue);
    expect(readAuth(tester).e2eeClient.isVaultUnlocked, isFalse);

    // ignore: avoid_print
    print('[STAGE2_STEP_25] PASS Recovery Key verificada, clave antigua rechazada, nueva clave vigente activa y boveda bloqueada');
  });
}
