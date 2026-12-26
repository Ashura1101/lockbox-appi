import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../controllers/auth_controller.dart';
import '../core/error_messages.dart';
import '../theme/app_colors.dart';
import '../theme/app_tokens.dart';
import '../widgets/lockbox_section_card.dart';
import '../widgets/recovery_key_card.dart';

/// Asistente de migración de cuentas legadas (Fernet) → Zero-Knowledge E2EE.
class MigrationScreen extends StatefulWidget {
  final String? initialUsername;
  final String? initialPassword;

  const MigrationScreen({
    super.key,
    this.initialUsername,
    this.initialPassword,
  });

  @override
  State<MigrationScreen> createState() => _MigrationScreenState();
}

class _MigrationScreenState extends State<MigrationScreen> {
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _isMigrating = false;
  bool _confirmedBackup = false;
  bool _obscurePassword = true;
  String? _error;
  String? _recoveryKey;
  int _migratedCount = 0;

  @override
  void initState() {
    super.initState();
    if (widget.initialUsername != null) {
      _usernameController.text = widget.initialUsername!;
    }
    if (widget.initialPassword != null) {
      _passwordController.text = widget.initialPassword!;
    }
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _startMigration() async {
    final username = _usernameController.text.trim();
    final password = _passwordController.text;

    setState(() => _error = null);
    if (username.isEmpty || password.isEmpty) {
      setState(
        () => _error = 'Ingresa tu usuario y contraseña maestra actual.',
      );
      return;
    }

    setState(() => _isMigrating = true);
    try {
      final res = await context.read<AuthController>().migrateLegacyAccount(
            username: username,
            legacyPassword: password,
          );
      if (mounted) {
        setState(() {
          _recoveryKey = res.recoveryKeyHex;
          _migratedCount = res.migratedCount;
          _confirmedBackup = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(
          () => _error = mensajeDeError(e, accion: 'migrar la cuenta a E2EE'),
        );
      }
    } finally {
      if (mounted) setState(() => _isMigrating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;
    final auth = context.watch<AuthController>();

    return Scaffold(
      appBar: AppBar(title: const Text('Migrar cuenta a E2EE')),
      body: NordicAtmosphericBackdrop(
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(AppSpacing.xl),
              child: ConstrainedBox(
                constraints:
                    const BoxConstraints(maxWidth: AppSizes.maxFormWidth),
                child: AnimatedSwitcher(
                  duration: AppMotion.normal,
                  child: _recoveryKey != null
                      ? RecoveryKeyBackupView(
                          key: const ValueKey('migration_done'),
                          title: '¡Migración completada!',
                          subtitle:
                              '$_migratedCount credenciales migradas a cifrado Zero-Knowledge E2EE.',
                          keyCaption:
                              'Tu nueva Clave de Recuperación (Recovery Key):',
                          recoveryKey: _recoveryKey!,
                          confirmed: _confirmedBackup,
                          checkboxLabel:
                              'Confirmo que guardé mi Clave de Recuperación',
                          onConfirmedChanged: (v) =>
                              setState(() => _confirmedBackup = v),
                          onContinue: () {
                            context
                                .read<AuthController>()
                                .confirmRecoveryKeyBackedUp();
                            Navigator.of(context)
                                .popUntil((route) => route.isFirst);
                          },
                        )
                      : Column(
                          key: const ValueKey('migration_form'),
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const LockboxBrandMark(
                              icon: Icons.enhanced_encryption_rounded,
                              size: 76,
                            ),
                            const SizedBox(height: AppSpacing.md),
                            Text(
                              'Actualiza tu cuenta legada a cifrado Zero-Knowledge E2EE. Tus datos se descifrarán localmente en este dispositivo y se volverán a cifrar antes de sincronizarse.',
                              textAlign: TextAlign.center,
                              style: textTheme.bodyMedium?.copyWith(
                                color: colors.textSecondary,
                              ),
                            ),
                            const SizedBox(height: AppSpacing.lg),
                            LockboxSectionCard(
                              padding: const EdgeInsets.all(AppSpacing.lg),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  TextField(
                                    controller: _usernameController,
                                    enabled: !_isMigrating,
                                    textInputAction: TextInputAction.next,
                                    autocorrect: false,
                                    decoration: const InputDecoration(
                                      labelText: 'Nombre de usuario',
                                      prefixIcon:
                                          Icon(Icons.person_outline_rounded),
                                    ),
                                  ),
                                  const SizedBox(height: AppSpacing.md),
                                  TextField(
                                    controller: _passwordController,
                                    obscureText: _obscurePassword,
                                    enabled: !_isMigrating,
                                    textInputAction: TextInputAction.done,
                                    decoration: InputDecoration(
                                      labelText: 'Contraseña maestra actual',
                                      prefixIcon: const Icon(Icons.key_rounded),
                                      suffixIcon: IconButton(
                                        tooltip: _obscurePassword
                                            ? 'Mostrar contraseña'
                                            : 'Ocultar contraseña',
                                        icon: Icon(
                                          _obscurePassword
                                              ? Icons.visibility_outlined
                                              : Icons.visibility_off_outlined,
                                        ),
                                        onPressed: () => setState(
                                          () => _obscurePassword =
                                              !_obscurePassword,
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (_isMigrating) ...[
                                    const SizedBox(height: AppSpacing.lg),
                                    ClipRRect(
                                      borderRadius: AppRadius.pillAll,
                                      child: LinearProgressIndicator(
                                        minHeight: 8,
                                        value: auth.migrationProgress / 100.0,
                                      ),
                                    ),
                                    const SizedBox(height: AppSpacing.xs),
                                    Text(
                                      auth.migrationStep ??
                                          'Migrando credenciales...',
                                      textAlign: TextAlign.center,
                                      style: textTheme.bodySmall,
                                    ),
                                  ],
                                  AnimatedSize(
                                    duration: AppMotion.fast,
                                    child: _error != null
                                        ? Padding(
                                            padding: const EdgeInsets.only(
                                              top: AppSpacing.md,
                                            ),
                                            child: LockboxAlertBanner(
                                              message: _error!,
                                            ),
                                          )
                                        : const SizedBox.shrink(),
                                  ),
                                  const SizedBox(height: AppSpacing.lg),
                                  SizedBox(
                                    width: double.infinity,
                                    child: FilledButton(
                                      onPressed:
                                          _isMigrating ? null : _startMigration,
                                      child:
                                          const Text('Iniciar migración E2EE'),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
