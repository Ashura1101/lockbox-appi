import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:lockbox_mobile/main.dart';
import 'package:lockbox_mobile/services/biometric_service.dart';

import 'stage2_helpers.dart';

/// ETAPA 2 — CORRIDA 1 (PASOS 1 A 16) EN TELÉFONO FÍSICO REAL
/// 0 mocks: usa LockboxApp() real, FlutterSecureStorage por defecto real,
/// Android Keystore real y SQLite ARM64 nativo conectado por USB a Flask+PG18.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const username = String.fromEnvironment('STAGE2_USERNAME');
  const masterPwd = String.fromEnvironment('STAGE2_MASTER_PWD');

  testWidgets('Etapa 2 Parte 1 — Pasos 1 a 16 en telefono fisico real', (tester) async {
    expect(username.isNotEmpty, isTrue, reason: 'STAGE2_USERNAME requerido via --dart-define');
    expect(masterPwd.isNotEmpty, isTrue, reason: 'STAGE2_MASTER_PWD requerido via --dart-define');

    // PASO 1: Abrir Lockbox real e iniciar limpio en LoginScreen
    await tester.pumpWidget(const LockboxApp());
    await ensureOnLoginScreen(tester);
    // ignore: avoid_print
    print('[STAGE2_STEP_01] PASS Lockbox iniciado en LoginScreen');

    // PASO 2: Registrarse desde UI real (RegisterScreen)
    await safeTap(tester, find.text('¿No tienes cuenta? Regístrate'));
    await pumpUntilFound(tester, find.text('Registrarse (E2EE)'), debugLabel: 'RegisterScreen');
    await tester.enterText(find.widgetWithText(TextField, 'Nombre de usuario'), username);
    await tester.enterText(find.widgetWithText(TextField, 'Contraseña maestra'), masterPwd);
    await tester.enterText(find.widgetWithText(TextField, 'Confirmar contraseña'), masterPwd);
    await tester.pump(const Duration(milliseconds: 100));
    await safeTap(tester, find.widgetWithText(FilledButton, 'Crear cuenta E2EE'));

    // PASO 3: Obtener Recovery Key renderizada en pantalla, marcar checkbox y continuar
    await pumpUntilFound(
      tester,
      find.text('¡Cuenta E2EE creada!'),
      timeout: const Duration(seconds: 45),
      debugLabel: 'RecoveryKeyView',
    );
    final selectableFinder = find.byType(SelectableText);
    expect(selectableFinder, findsOneWidget);
    final rkText = (tester.widget<SelectableText>(selectableFinder).data ?? '').trim();
    expect(rkText.length, equals(64), reason: 'Recovery Key debe tener 64 caracteres hex');
    expect(RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(rkText), isTrue);

    // Emitir marcador solo a stdout en memoria para el orquestador padre (jamás a archivo)
    // ignore: avoid_print
    print('STAGE2_CAPTURE_RK=$rkText');
    // ignore: avoid_print
    print('[STAGE2_STEP_02] PASS Registro E2EE completado via UI');

    // Verificar que el botón está deshabilitado antes de confirmar respaldo
    final continueBtn = find.widgetWithText(FilledButton, 'Ir a mi bóveda E2EE');
    expect(tester.widget<FilledButton>(continueBtn).onPressed, isNull);

    await safeTap(tester, find.byType(CheckboxListTile));
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.widget<FilledButton>(continueBtn).onPressed, isNotNull);

    await safeTap(tester, continueBtn);
    await pumpUntilFound(tester, find.text('Mi Bóveda'), debugLabel: 'VaultScreen post-registro');
    // ignore: avoid_print
    print('[STAGE2_STEP_03] PASS Recovery Key (64 hex) verificada y respaldo confirmado');

    // PASO 4: Cerrar sesión
    await logoutFromVault(tester);
    // ignore: avoid_print
    print('[STAGE2_STEP_04] PASS Cierre de sesion verificado');

    // PASO 5: Iniciar sesión con credenciales válidas
    await fillAndSubmitLogin(tester, username: username, password: masterPwd);
    await pumpUntilFound(
      tester,
      find.text('Mi Bóveda'),
      timeout: const Duration(seconds: 45),
      debugLabel: 'VaultScreen tras login valido',
    );
    // ignore: avoid_print
    print('[STAGE2_STEP_05] PASS Inicio de sesion E2EE valido');

    // PASO 6: Rechazar credenciales incorrectas
    await logoutFromVault(tester);
    await fillAndSubmitLogin(
      tester,
      username: username,
      password: 'WrongMasterPassword#999999!',
    );
    await pumpUntilCondition(
      tester,
      () => !readAuth(tester).isLoading,
      timeout: const Duration(seconds: 35),
      debugLabel: 'Fin intento login incorrecto',
    );
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('LOCKBOX'), findsOneWidget);
    expect(find.text('Mi Bóveda'), findsNothing);
    // ignore: avoid_print
    print('[STAGE2_STEP_06] PASS Credenciales incorrectas rechazadas en LoginScreen');

    // PASO 7: Volver a iniciar sesión correctamente
    await fillAndSubmitLogin(tester, username: username, password: masterPwd);
    await pumpUntilFound(
      tester,
      find.text('Mi Bóveda'),
      timeout: const Duration(seconds: 45),
      debugLabel: 'VaultScreen paso 7',
    );
    // ignore: avoid_print
    print('[STAGE2_STEP_07] PASS Re-inicio de sesion correcto');

    // PASO 8: Crear credencial sintética #1 con notas
    await safeTap(tester, find.byType(FloatingActionButton));
    await pumpUntilFound(tester, find.text('Nueva credencial'), debugLabel: 'AddCredentialScreen #1');
    await tester.enterText(
      find.widgetWithText(TextField, 'Sitio web / aplicación'),
      'synth-portal-01.lockbox.test',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Usuario / correo'),
      'ops_alpha@synth.test',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Contraseña'),
      'CredOne#Strong2026!%',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Notas (opcional)'),
      'Nota inicial credencial 1',
    );
    await safeTap(tester, find.widgetWithText(FilledButton, 'Guardar credencial'));
    await pumpUntilFound(
      tester,
      find.text('synth-portal-01.lockbox.test'),
      debugLabel: 'Credencial #1 en lista',
    );
    // ignore: avoid_print
    print('[STAGE2_STEP_08] PASS Credencial #1 creada y cifrada');

    // PASO 9: Consultar detalles (contraseña oculta, Mostrar/Ocultar, notas y Copiar clave)
    await safeTap(tester, find.text('synth-portal-01.lockbox.test'));
    await pumpUntilFound(tester, find.text('Detalle de credencial'), debugLabel: 'CredentialDetailScreen #1');
    expect(find.text('••••••••••••'), findsOneWidget);
    expect(find.text('CredOne#Strong2026!%'), findsNothing);
    expect(find.text('Nota inicial credencial 1'), findsOneWidget);

    await safeTap(tester, find.text('Mostrar'));
    await pumpUntilFound(tester, find.text('CredOne#Strong2026!%'), debugLabel: 'Password revelada');
    await safeTap(tester, find.text('Ocultar'));
    await pumpUntilFound(tester, find.text('••••••••••••'), debugLabel: 'Password oculta nuevamente');

    await safeTap(tester, find.text('Copiar clave'));
    await pumpUntilFound(tester, find.textContaining('30 segundos'), debugLabel: 'Snackbar portapapeles');
    // ignore: avoid_print
    print('[STAGE2_STEP_09] PASS Consulta de detalles, Mostrar/Ocultar, notas y copia segura');

    // PASO 10: Editar credencial #1 desde CredentialDetailScreen y verificar actualización en vivo
    await safeTap(tester, find.byTooltip('Editar credencial'));
    await pumpUntilFound(tester, find.text('Editar Credencial'), debugLabel: 'Editar credencial #1');
    await tester.enterText(
      find.widgetWithText(TextField, 'Usuario / correo'),
      'ops_alpha_v2@synth.test',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Contraseña'),
      'CredOne#Edited2026!%',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Notas (opcional)'),
      'Nota editada credencial 1',
    );
    await safeTap(tester, find.widgetWithText(FilledButton, 'Guardar Cambios'));
    await pumpUntilFound(tester, find.text('Detalle de credencial'), debugLabel: 'Regreso a detalle');
    expect(find.text('ops_alpha_v2@synth.test'), findsOneWidget);
    expect(find.text('Nota editada credencial 1'), findsOneWidget);

    // Regresar a VaultScreen y verificar lista actualizada
    await safeTap(tester, find.byType(BackButton));
    await pumpUntilFound(tester, find.text('Mi Bóveda'), debugLabel: 'Regreso a VaultScreen');
    expect(find.text('ops_alpha_v2@synth.test'), findsOneWidget);
    // ignore: avoid_print
    print('[STAGE2_STEP_10] PASS Edicion en vivo reflejada en detalle y lista');

    // PASO 11: Crear y renombrar categoría personalizada + asignarla y filtrar
    await safeTap(tester, find.byTooltip('Opciones de bóveda'));
    await pumpUntilFound(tester, find.text('Administrar categorías'), debugLabel: 'Menu Administrar categorias');
    await safeTap(tester, find.text('Administrar categorías'));
    await pumpUntilFound(tester, find.text('Categorías personalizadas'), debugLabel: 'Dialogo categorias');
    await tester.enterText(
      find.widgetWithText(TextField, 'Nueva categoría...'),
      'Infraestructura Cloud',
    );
    await safeTap(tester, find.widgetWithText(FilledButton, 'Crear'));
    await pumpUntilFound(tester, find.text('Infraestructura Cloud'), debugLabel: 'Categoria creada');

    await safeTap(tester, find.byTooltip('Renombrar'));
    await pumpUntilFound(tester, find.text('Renombrar categoría'), debugLabel: 'Dialogo renombrar');
    await tester.enterText(
      find.widgetWithText(TextField, 'Nuevo nombre'),
      'Cloud Privado',
    );
    await safeTap(tester, find.widgetWithText(FilledButton, 'Renombrar'));
    await pumpUntilFound(tester, find.text('Cloud Privado'), debugLabel: 'Categoria renombrada');
    await safeTap(tester, find.text('Cerrar'));
    await pumpUntilCondition(
      tester,
      () => find.text('Categorías personalizadas').evaluate().isEmpty,
      debugLabel: 'Cierre dialogo categorias',
    );

    // Asignar 'Cloud Privado' a credencial #1
    await safeTap(tester, find.text('synth-portal-01.lockbox.test'));
    await pumpUntilFound(tester, find.text('Detalle de credencial'));
    await safeTap(tester, find.byTooltip('Editar credencial'));
    await pumpUntilFound(tester, find.text('Editar Credencial'));
    await safeTap(tester, find.byType(DropdownButtonFormField<String>));
    await pumpUntilFound(tester, find.text('Cloud Privado').last, debugLabel: 'Item Cloud Privado');
    await safeTap(tester, find.text('Cloud Privado').last);
    await safeTap(tester, find.widgetWithText(FilledButton, 'Guardar Cambios'));
    await pumpUntilFound(tester, find.text('Detalle de credencial'));
    await safeTap(tester, find.byType(BackButton));
    await pumpUntilFound(tester, find.text('Mi Bóveda'));

    // Filtrar por chip 'Cloud Privado'
    await safeTap(tester, find.widgetWithText(ChoiceChip, 'Cloud Privado'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('synth-portal-01.lockbox.test'), findsOneWidget);
    await safeTap(tester, find.widgetWithText(ChoiceChip, 'Todas'));
    // ignore: avoid_print
    print('[STAGE2_STEP_11] PASS Categoria personalizada creada, renombrada a Cloud Privado, asignada y filtrada');

    // PASO 12: Buscar credencial (por notas y sin resultados) y limpiar búsqueda
    final searchField = find.widgetWithText(TextField, 'Buscar credenciales...');
    await tester.enterText(searchField, 'Nota editada');
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('synth-portal-01.lockbox.test'), findsOneWidget);

    await tester.enterText(searchField, 'zzz_no_existe_999');
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Sin resultados para la búsqueda.'), findsOneWidget);

    await tester.enterText(searchField, '');
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('synth-portal-01.lockbox.test'), findsOneWidget);
    // ignore: avoid_print
    print('[STAGE2_STEP_12] PASS Busqueda positiva, negativa y limpieza verificadas');

    // PASO 13: Eliminar credencial #1 y crear credencial #2 en 'Cloud Privado'
    await safeTap(tester, find.text('synth-portal-01.lockbox.test'));
    await pumpUntilFound(tester, find.text('Detalle de credencial'));
    await safeTap(tester, find.byTooltip('Eliminar credencial'));
    await pumpUntilFound(tester, find.text('Eliminar credencial'));
    await safeTap(tester, find.widgetWithText(FilledButton, 'Eliminar'));
    await pumpUntilFound(tester, find.text('Mi Bóveda'));
    await pumpUntilCondition(
      tester,
      () => find.text('synth-portal-01.lockbox.test').evaluate().isEmpty,
      debugLabel: 'Credencial #1 eliminada',
    );

    // Crear credencial sintética #2 en 'Cloud Privado'
    await safeTap(tester, find.byType(FloatingActionButton));
    await pumpUntilFound(tester, find.text('Nueva credencial'));
    await tester.enterText(
      find.widgetWithText(TextField, 'Sitio web / aplicación'),
      'synth-vault-02.lockbox.test',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Usuario / correo'),
      'admin_beta@synth.test',
    );
    await safeTap(tester, find.byType(DropdownButtonFormField<String>));
    await pumpUntilFound(tester, find.text('Cloud Privado').last);
    await safeTap(tester, find.text('Cloud Privado').last);
    await tester.enterText(
      find.widgetWithText(TextField, 'Contraseña'),
      'CredTwo#Persist2026!',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Notas (opcional)'),
      'Nota persistente credencial 2',
    );
    await safeTap(tester, find.widgetWithText(FilledButton, 'Guardar credencial'));
    await pumpUntilFound(tester, find.text('synth-vault-02.lockbox.test'));
    // ignore: avoid_print
    print('[STAGE2_STEP_13] PASS Credencial #1 eliminada y Credencial #2 creada en Cloud Privado');

    // PASO 14: Bloquear bóveda y confirmar VEK limpiada de RAM
    await safeTap(tester, find.byTooltip('Bloquear bóveda'));
    await pumpUntilFound(tester, find.text('Bóveda bloqueada'), debugLabel: 'BiometricLockScreen paso 14');
    expect(readAuth(tester).isLocked, isTrue);
    expect(readAuth(tester).e2eeClient.isVaultUnlocked, isFalse);
    // ignore: avoid_print
    print('[STAGE2_STEP_14] PASS Boveda bloqueada y VEK purgada de RAM');

    // PASO 15: Desbloquear: primero rechazar clave errónea, luego abrir con clave maestra correcta
    await fillAndSubmitLockPassword(tester, 'WrongUnlock#999!');
    await pumpUntilFound(
      tester,
      find.textContaining('Intentos restantes: 4'),
      timeout: const Duration(seconds: 30),
      debugLabel: 'Error intentos restantes',
    );
    await fillAndSubmitLockPassword(tester, masterPwd);
    await pumpUntilFound(
      tester,
      find.text('Mi Bóveda'),
      timeout: const Duration(seconds: 35),
      debugLabel: 'VaultScreen tras unlock',
    );
    expect(find.text('synth-vault-02.lockbox.test'), findsOneWidget);
    // ignore: avoid_print
    print('[STAGE2_STEP_15] PASS Rechazo de clave erronea y desbloqueo correcto en BiometricLockScreen');

    // PASO 16: Consultar hardware biométrico real (sin simular huella)
    final bioService = BiometricService();
    final hwAvailable = await bioService.isBiometricAvailable();
    final enrolledTypes = await bioService.getAvailableBiometrics();
    final typesStr = enrolledTypes.map((e) => e.name).join(',');
    // ignore: avoid_print
    print('STAGE2_BIOMETRIC_HW available=$hwAvailable types=[$typesStr]');
    // ignore: avoid_print
    print('[STAGE2_STEP_16] PASS Estado real de biometria consultado (desbloqueo fisico queda pendiente de prueba manual del propietario)');
  });
}
