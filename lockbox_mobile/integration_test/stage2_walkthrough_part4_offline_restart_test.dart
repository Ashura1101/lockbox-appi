import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:lockbox_mobile/controllers/auth_controller.dart';
import 'package:lockbox_mobile/main.dart';

import 'stage2_helpers.dart';

/// ETAPA 2 — CORRIDA 4 (PASO 21b): Reinicio forzado y reapertura aún OFFLINE.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const masterPwd = String.fromEnvironment('STAGE2_MASTER_PWD');

  testWidgets('Etapa 2 Parte 4 — Paso 21b persistencia de cambios offline tras reinicio', (tester) async {
    expect(masterPwd.isNotEmpty, isTrue);

    await tester.pumpWidget(const LockboxApp());
    await pumpUntilFound(
      tester,
      find.text('Bóveda bloqueada'),
      timeout: const Duration(seconds: 25),
      debugLabel: 'BiometricLockScreen offline restart',
    );

    await fillAndSubmitLockPassword(tester, masterPwd);
    await pumpUntilFound(
      tester,
      find.text('Mi Bóveda'),
      timeout: const Duration(seconds: 35),
      debugLabel: 'VaultScreen offline restart',
    );

    await pumpUntilCondition(
      tester,
      () => readAuth(tester).syncStatus == VaultSyncStatus.offline,
      timeout: const Duration(seconds: 15),
    );

    final auth = readAuth(tester);
    expect(auth.credentials.length, equals(2));
    expect(find.text('synth-vault-02.lockbox.test'), findsOneWidget);
    expect(find.text('admin_beta_offline@synth.test'), findsOneWidget);
    expect(find.text('synth-offline-03.lockbox.test'), findsOneWidget);
    expect(find.text('synth-temp-del-04.lockbox.test'), findsNothing);
    expect(find.widgetWithText(ChoiceChip, 'Cloud Privado'), findsOneWidget);
    expect(auth.pendingMutationCount, greaterThan(0));

    // ignore: avoid_print
    print('[STAGE2_STEP_21B] PASS Reapertura offline tras force-stop conserva 2 credenciales y pending=${auth.pendingMutationCount}');
  });
}
