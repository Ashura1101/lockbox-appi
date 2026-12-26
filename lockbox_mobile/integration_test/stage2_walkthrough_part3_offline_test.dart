import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:lockbox_mobile/controllers/auth_controller.dart';
import 'package:lockbox_mobile/main.dart';

import 'stage2_helpers.dart';

/// ETAPA 2 — CORRIDA 3 (PASOS 20 y 21a): Desbloqueo y CRUD 100% OFFLINE
/// (ejecutado tras `adb reverse --remove-all` + `am force-stop`).
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const masterPwd = String.fromEnvironment('STAGE2_MASTER_PWD');

  testWidgets('Etapa 2 Parte 3 — Pasos 20 y 21a funcionamiento y CRUD offline', (tester) async {
    expect(masterPwd.isNotEmpty, isTrue);

    await tester.pumpWidget(const LockboxApp());
    await pumpUntilFound(
      tester,
      find.text('Bóveda bloqueada'),
      timeout: const Duration(seconds: 25),
      debugLabel: 'BiometricLockScreen offline',
    );

    // PASO 20: Medir desbloqueo offline (Argon2id local + fallo rápido de conexión sin colgar)
    final sw = Stopwatch()..start();
    await fillAndSubmitLockPassword(tester, masterPwd);
    await pumpUntilFound(
      tester,
      find.text('Mi Bóveda'),
      timeout: const Duration(seconds: 25),
      debugLabel: 'VaultScreen offline',
    );
    sw.stop();

    await pumpUntilCondition(
      tester,
      () => readAuth(tester).syncStatus == VaultSyncStatus.offline,
      timeout: const Duration(seconds: 15),
      debugLabel: 'Estado Sin conexion',
    );
    expect(find.textContaining('Sin conexión'), findsOneWidget);
    expect(find.text('synth-vault-02.lockbox.test'), findsOneWidget);
    // ignore: avoid_print
    print('[STAGE2_STEP_20] PASS Desbloqueo offline exitoso en ${sw.elapsedMilliseconds}ms con estado Sin conexion');

    // PASO 21a: Crear credencial #3 offline en 'Cloud Privado'
    await safeTap(tester, find.byType(FloatingActionButton));
    await pumpUntilFound(tester, find.text('Nueva credencial'));
    await tester.enterText(
      find.widgetWithText(TextField, 'Sitio web / aplicación'),
      'synth-offline-03.lockbox.test',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Usuario / correo'),
      'offline_gamma@synth.test',
    );
    await safeTap(tester, find.byType(DropdownButtonFormField<String>));
    await pumpUntilFound(tester, find.text('Cloud Privado').last);
    await safeTap(tester, find.text('Cloud Privado').last);
    await tester.enterText(
      find.widgetWithText(TextField, 'Contraseña'),
      'CredThree#Offline2026!',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Notas (opcional)'),
      'Creada totalmente offline',
    );
    await safeTap(tester, find.widgetWithText(FilledButton, 'Guardar credencial'));
    await pumpUntilFound(tester, find.text('synth-offline-03.lockbox.test'));

    // Editar credencial #2 offline
    await safeTap(tester, find.text('synth-vault-02.lockbox.test'));
    await pumpUntilFound(tester, find.text('Detalle de credencial'));
    await safeTap(tester, find.byTooltip('Editar credencial'));
    await pumpUntilFound(tester, find.text('Editar Credencial'));
    await tester.enterText(
      find.widgetWithText(TextField, 'Usuario / correo'),
      'admin_beta_offline@synth.test',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Notas (opcional)'),
      'Editada offline en paso 21',
    );
    await safeTap(tester, find.widgetWithText(FilledButton, 'Guardar Cambios'));
    await pumpUntilFound(tester, find.text('Detalle de credencial'));
    expect(find.text('Editada offline en paso 21'), findsOneWidget);
    await safeTap(tester, find.byType(BackButton));
    await pumpUntilFound(tester, find.text('Mi Bóveda'));

    // Crear credencial #4 offline y eliminarla offline
    await safeTap(tester, find.byType(FloatingActionButton));
    await pumpUntilFound(tester, find.text('Nueva credencial'));
    await tester.enterText(
      find.widgetWithText(TextField, 'Sitio web / aplicación'),
      'synth-temp-del-04.lockbox.test',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Usuario / correo'),
      'temp_delta@synth.test',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Contraseña'),
      'CredFour#TempDel2026!',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Notas (opcional)'),
      'Temporal para eliminar offline',
    );
    await safeTap(tester, find.widgetWithText(FilledButton, 'Guardar credencial'));
    await pumpUntilFound(tester, find.text('synth-temp-del-04.lockbox.test'));

    await safeTap(tester, find.text('synth-temp-del-04.lockbox.test'));
    await pumpUntilFound(tester, find.text('Detalle de credencial'));
    await safeTap(tester, find.byTooltip('Eliminar credencial'));
    await pumpUntilFound(tester, find.text('Eliminar credencial'));
    await safeTap(tester, find.widgetWithText(FilledButton, 'Eliminar'));
    await pumpUntilFound(tester, find.text('Mi Bóveda'));
    await pumpUntilCondition(
      tester,
      () => find.text('synth-temp-del-04.lockbox.test').evaluate().isEmpty,
      debugLabel: 'Credencial #4 eliminada offline',
    );

    final auth = readAuth(tester);
    expect(auth.pendingMutationCount, greaterThan(0));
    expect(auth.syncStatusLabel, contains('Sin conexión'));
    expect(auth.syncStatusLabel, contains('pendientes'));

    // ignore: avoid_print
    print('[STAGE2_STEP_21A] PASS CRUD offline completado: pending=${auth.pendingMutationCount} label="${auth.syncStatusLabel}"');
  });
}
