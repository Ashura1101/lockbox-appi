import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:lockbox_mobile/main.dart';

import 'stage2_helpers.dart';

/// ETAPA 2 — CORRIDA 2 (PASO 18): Persistencia tras reinicio real (`am force-stop`).
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const masterPwd = String.fromEnvironment('STAGE2_MASTER_PWD');

  testWidgets('Etapa 2 Parte 2 — Paso 18 persistencia tras reinicio completo', (tester) async {
    expect(masterPwd.isNotEmpty, isTrue);

    await tester.pumpWidget(const LockboxApp());

    // Al reiniciar proceso con sesión E2EE guardada, debe arrancar en BiometricLockScreen
    await pumpUntilFound(
      tester,
      find.text('Bóveda bloqueada'),
      timeout: const Duration(seconds: 25),
      debugLabel: 'BiometricLockScreen tras force-stop',
    );

    await fillAndSubmitLockPassword(tester, masterPwd);
    await pumpUntilFound(
      tester,
      find.text('Mi Bóveda'),
      timeout: const Duration(seconds: 35),
      debugLabel: 'VaultScreen tras reinicio',
    );

    expect(find.text('synth-vault-02.lockbox.test'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, 'Cloud Privado'), findsOneWidget);

    // ignore: avoid_print
    print('[STAGE2_STEP_18] PASS Persistencia verificada tras force-stop: Credencial #2 y Cloud Privado intactos');
  });
}
