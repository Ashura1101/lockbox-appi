import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:lockbox_mobile/controllers/auth_controller.dart';

/// Espera activamente bombeando frames hasta que [finder] encuentre al menos un widget.
Future<void> pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 35),
  String? debugLabel,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 120));
    if (finder.evaluate().isNotEmpty) {
      await tester.pump(const Duration(milliseconds: 150));
      return;
    }
  }
  String diag = '';
  try {
    final a = readAuth(tester);
    final texts = find
        .byType(Text)
        .evaluate()
        .map((e) => (e.widget as Text).data ?? '')
        .where((s) => s.isNotEmpty && s.length < 90)
        .take(12)
        .join(' | ');
    diag =
        ' [auth: isAuth=${a.isAuthenticated} isLocked=${a.isLocked} isE2EE=${a.isE2EE} '
        'unlocked=${a.e2eeClient.isVaultUnlocked} failed=${a.failedUnlockAttempts} '
        'texts=($texts)]';
  } catch (_) {}
  throw TestFailure(
    'Tiempo agotado esperando widget (${debugLabel ?? finder.toString()})$diag',
  );
}

/// Espera activamente hasta que [condition] devuelva true.
Future<void> pumpUntilCondition(
  WidgetTester tester,
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 35),
  String? debugLabel,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 120));
    if (condition()) {
      await tester.pump(const Duration(milliseconds: 150));
      return;
    }
  }
  throw TestFailure(
    'Tiempo agotado esperando condición (${debugLabel ?? 'custom'})',
  );
}

/// Obtiene el AuthController vivo del árbol de widgets actual.
AuthController readAuth(WidgetTester tester) {
  final ctx = tester.element(find.byType(Scaffold).first);
  return Provider.of<AuthController>(ctx, listen: false);
}

/// Desplaza si es necesario, oculta teclado/SnackBars si bloquean el botón, toca el widget y bombea frames.
Future<void> safeTap(WidgetTester tester, Finder finder) async {
  await pumpUntilFound(tester, finder);
  // Ocultar teclado virtual y limpiar SnackBars flotantes que puedan interceptar el toque
  FocusManager.instance.primaryFocus?.unfocus();
  try {
    final scaffoldEls = find.byType(Scaffold).evaluate();
    if (scaffoldEls.isNotEmpty) {
      ScaffoldMessenger.maybeOf(scaffoldEls.last)?.clearSnackBars();
    }
  } catch (_) {}
  await tester.pump(const Duration(milliseconds: 220));
  try {
    await tester.ensureVisible(finder.first);
    await tester.pump(const Duration(milliseconds: 150));
  } catch (_) {}
  await tester.tap(finder.first);
  await tester.pump(const Duration(milliseconds: 220));
}

/// Cierra sesión limpiamente desde VaultScreen o BiometricLockScreen para llegar a LoginScreen.
Future<void> ensureOnLoginScreen(WidgetTester tester) async {
  // Dar tiempo a restoreSession()
  for (int i = 0; i < 15; i++) {
    await tester.pump(const Duration(milliseconds: 150));
  }

  if (find.text('LOCKBOX').evaluate().isNotEmpty) {
    return;
  }

  if (find.text('Bóveda bloqueada').evaluate().isNotEmpty) {
    await safeTap(tester, find.text('Cerrar sesión'));
    await pumpUntilFound(tester, find.text('LOCKBOX'), debugLabel: 'LoginScreen tras lock logout');
    return;
  }

  if (find.text('Mi Bóveda').evaluate().isNotEmpty) {
    await logoutFromVault(tester);
    return;
  }

  await pumpUntilFound(tester, find.text('LOCKBOX'), debugLabel: 'LoginScreen');
}

/// Cierra sesión desde VaultScreen usando el PopupMenuButton 'Opciones de bóveda'.
Future<void> logoutFromVault(WidgetTester tester) async {
  await safeTap(tester, find.byTooltip('Opciones de bóveda'));
  await pumpUntilFound(tester, find.text('Cerrar sesión'), debugLabel: 'Menu Cerrar sesión');
  await safeTap(tester, find.text('Cerrar sesión'));
  await pumpUntilFound(tester, find.text('LOCKBOX'), debugLabel: 'LoginScreen tras logout');
}

/// Inicia sesión desde LoginScreen.
Future<void> fillAndSubmitLogin(
  WidgetTester tester, {
  required String username,
  required String password,
}) async {
  await pumpUntilFound(tester, find.text('LOCKBOX'), debugLabel: 'LoginScreen');
  await tester.enterText(
    find.widgetWithText(TextField, 'Nombre de usuario'),
    username,
  );
  await tester.enterText(
    find.widgetWithText(TextField, 'Contraseña maestra'),
    password,
  );
  await tester.pump(const Duration(milliseconds: 100));
  await safeTap(tester, find.widgetWithText(FilledButton, 'Iniciar sesión'));
}

/// Desbloquea la bóveda desde BiometricLockScreen con contraseña maestra.
Future<void> fillAndSubmitLockPassword(
  WidgetTester tester,
  String password,
) async {
  await pumpUntilFound(
    tester,
    find.text('Bóveda bloqueada'),
    debugLabel: 'BiometricLockScreen',
  );
  // Si estuviera en modo biometría, cambiar a contraseña maestra
  if (find.text('Usar contraseña maestra').evaluate().isNotEmpty) {
    await safeTap(tester, find.text('Usar contraseña maestra'));
  }
  final pwdField = find.widgetWithText(TextField, 'Contraseña maestra');
  await pumpUntilFound(
    tester,
    pwdField,
    debugLabel: 'Campo contraseña en lock',
  );
  await tester.tap(pwdField);
  await tester.pump(const Duration(milliseconds: 100));
  await tester.enterText(pwdField, password);
  await tester.pump(const Duration(milliseconds: 150));
  await safeTap(tester, find.text('Desbloquear bóveda'));
}
