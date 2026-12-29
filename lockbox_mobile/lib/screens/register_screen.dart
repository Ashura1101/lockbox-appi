import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../controllers/auth_controller.dart';
import '../core/error_messages.dart';
import '../theme/app_colors.dart';
import '../theme/app_tokens.dart';
import '../widgets/lockbox_section_card.dart';
import '../widgets/password_strength.dart';
import '../widgets/recovery_key_card.dart';

/// Pantalla de registro de una nueva cuenta Zero-Knowledge E2EE.
class RegisterScreen extends StatefulWidget {
  const RegisterScreen({super.key});

  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();
  bool _isLoading = false;
  bool _confirmedBackup = false;
  bool _obscurePassword = true;
  bool _obscureConfirm = true;
  String? _error;
  String? _recoveryKey;

  @override
  void initState() {
    super.initState();
    final pending = context.read<AuthController>().pendingRecoveryKeyBackup;
    if (pending != null && pending.isNotEmpty) {
      _recoveryKey = pending;
    }
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final auth = context.read<AuthController>();
    final username = _usernameController.text.trim();
    final password = _passwordController.text;
    final confirm = _confirmController.text;

    setState(() => _error = null);

    if (username.isEmpty || password.isEmpty) {
      setState(() => _error = 'Completa todos los campos.');
      return;
    }
    if (password.length < 8) {
      setState(
        () => _error =
            'La contraseña maestra debe tener al menos 8 caracteres.',
      );
      return;
    }
    if (password != confirm) {
      setState(() => _error = 'Las contraseñas no coinciden.');
      return;
    }

    setState(() => _isLoading = true);
    try {
      final recoveryKey = await auth.register(
        username: username,
        masterPassword: password,
      );
      if (mounted) {
        setState(() {
          _recoveryKey = recoveryKey;
          _confirmedBackup = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = mensajeDeError(e, accion: 'crear la cuenta'));
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _finishRegistration() async {
    final auth = context.read<AuthController>();
    await auth.completeRegistrationAfterBackup(enterVaultDirectly: true);
    if (!mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;
    final mustConfirmBackup = _recoveryKey != null && !_confirmedBackup;
    final isCompactHeight = MediaQuery.sizeOf(context).height < 680;

    return PopScope(
      canPop: !mustConfirmBackup,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Registrarse (E2EE)'),
          automaticallyImplyLeading: !mustConfirmBackup,
        ),
        body: NordicAtmosphericBackdrop(
          child: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: EdgeInsets.symmetric(
                  horizontal: AppSpacing.xl,
                  vertical: isCompactHeight ? AppSpacing.md : AppSpacing.xl,
                ),
                child: ConstrainedBox(
                  constraints:
                      const BoxConstraints(maxWidth: AppSizes.maxFormWidth),
                  child: AnimatedSwitcher(
                    duration: AppMotion.normal,
                    child: _recoveryKey != null
                        ? RecoveryKeyBackupView(
                            key: const ValueKey('recovery_step'),
                            title: '¡Cuenta E2EE creada!',
                            recoveryKey: _recoveryKey!,
                            confirmed: _confirmedBackup,
                            checkboxLabel:
                                'Confirmo que guardé mi Clave de Recuperación en un lugar seguro',
                            onConfirmedChanged: (v) =>
                                setState(() => _confirmedBackup = v),
                            onContinue: _finishRegistration,
                          )
                        : Column(
                            key: const ValueKey('form_step'),
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              LockboxBrandMark(
                                icon: Icons.person_add_alt_1_rounded,
                                size: isCompactHeight ? 58 : 76,
                              ),
                              SizedBox(
                                height:
                                    isCompactHeight ? AppSpacing.sm : AppSpacing.md,
                              ),
                              Text(
                                'Tus claves se generan únicamente en este dispositivo. Nadie más puede leer tu bóveda.',
                                textAlign: TextAlign.center,
                                style: textTheme.bodyMedium?.copyWith(
                                  color: colors.textSecondary,
                                ),
                              ),
                              SizedBox(
                                height:
                                    isCompactHeight ? AppSpacing.md : AppSpacing.lg,
                              ),
                              LockboxSectionCard(
                                padding: EdgeInsets.all(
                                  isCompactHeight ? AppSpacing.md : AppSpacing.lg,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    TextField(
                                      controller: _usernameController,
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
                                      textInputAction: TextInputAction.next,
                                      decoration: InputDecoration(
                                        labelText: 'Contraseña maestra',
                                        prefixIcon:
                                            const Icon(Icons.key_rounded),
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
                                    ValueListenableBuilder<TextEditingValue>(
                                      valueListenable: _passwordController,
                                      builder: (context, passValue, _) =>
                                          PasswordStrengthIndicator(
                                        password: passValue.text,
                                      ),
                                    ),
                                    const SizedBox(height: AppSpacing.md),
                                    TextField(
                                      controller: _confirmController,
                                      obscureText: _obscureConfirm,
                                      textInputAction: TextInputAction.done,
                                      onSubmitted: (_) {
                                        if (!_isLoading) _submit();
                                      },
                                      decoration: InputDecoration(
                                        labelText: 'Confirmar contraseña',
                                        prefixIcon: const Icon(
                                          Icons.verified_outlined,
                                        ),
                                        suffixIcon: IconButton(
                                          tooltip: _obscureConfirm
                                              ? 'Mostrar confirmación'
                                              : 'Ocultar confirmación',
                                          icon: Icon(
                                            _obscureConfirm
                                                ? Icons.visibility_outlined
                                                : Icons.visibility_off_outlined,
                                          ),
                                          onPressed: () => setState(
                                            () => _obscureConfirm =
                                                !_obscureConfirm,
                                          ),
                                        ),
                                      ),
                                    ),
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
                                        onPressed: _isLoading ? null : _submit,
                                        child: _isLoading
                                            ? SizedBox(
                                                width: 22,
                                                height: 22,
                                                child:
                                                    CircularProgressIndicator(
                                                  strokeWidth: 2.2,
                                                  color: colors.onBrandPrimary,
                                                ),
                                              )
                                            : const Text('Crear cuenta E2EE'),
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
      ),
    );
  }
}
