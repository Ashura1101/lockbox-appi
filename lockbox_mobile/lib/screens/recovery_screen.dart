import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../controllers/auth_controller.dart';
import '../core/error_messages.dart';
import '../theme/app_colors.dart';
import '../theme/app_tokens.dart';
import '../widgets/lockbox_section_card.dart';
import '../widgets/password_strength.dart';

/// Pantalla de recuperación de cuenta Zero-Knowledge E2EE mediante Recovery Key.
class RecoveryScreen extends StatefulWidget {
  final String? initialUsername;

  const RecoveryScreen({super.key, this.initialUsername});

  @override
  State<RecoveryScreen> createState() => _RecoveryScreenState();
}

class _RecoveryScreenState extends State<RecoveryScreen> {
  final _usernameController = TextEditingController();
  final _recoveryKeyController = TextEditingController();
  final _newPasswordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  bool _isLoading = false;
  bool _obscureNew = true;
  bool _obscureConfirm = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.initialUsername != null) {
      _usernameController.text = widget.initialUsername!;
    }
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _recoveryKeyController.dispose();
    _newPasswordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final username = _usernameController.text.trim();
    final recoveryKey = _recoveryKeyController.text.trim();
    final newPassword = _newPasswordController.text;
    final confirmPassword = _confirmPasswordController.text;

    setState(() => _error = null);

    if (username.isEmpty || recoveryKey.isEmpty || newPassword.isEmpty) {
      setState(() => _error = 'Completa todos los campos.');
      return;
    }
    if (newPassword.length < 8) {
      setState(
        () => _error =
            'La nueva contraseña maestra debe tener al menos 8 caracteres.',
      );
      return;
    }
    if (newPassword != confirmPassword) {
      setState(() => _error = 'Las contraseñas no coinciden.');
      return;
    }

    setState(() => _isLoading = true);
    try {
      await context.read<AuthController>().recoverAccount(
            username: username,
            recoveryKeyHex: recoveryKey,
            newMasterPassword: newPassword,
          );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Bóveda recuperada con éxito.')),
        );
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
    } catch (e) {
      if (mounted) {
        setState(
          () => _error = mensajeDeError(e, accion: 'recuperar la cuenta'),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;
    final isCompactHeight = MediaQuery.sizeOf(context).height < 680;

    return Scaffold(
      appBar: AppBar(title: const Text('Recuperar bóveda E2EE')),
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
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LockboxBrandMark(
                      icon: Icons.vpn_key_rounded,
                      size: isCompactHeight ? 58 : 76,
                    ),
                    SizedBox(
                      height: isCompactHeight ? AppSpacing.sm : AppSpacing.md,
                    ),
                    Text(
                      'Introduce tu Recovery Key de 64 caracteres para desenvolver tu bóveda y establecer una nueva contraseña maestra.',
                      textAlign: TextAlign.center,
                      style: textTheme.bodyMedium?.copyWith(
                        color: colors.textSecondary,
                      ),
                    ),
                    SizedBox(
                      height: isCompactHeight ? AppSpacing.md : AppSpacing.lg,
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
                              prefixIcon: Icon(Icons.person_outline_rounded),
                            ),
                          ),
                          const SizedBox(height: AppSpacing.md),
                          TextField(
                            controller: _recoveryKeyController,
                            maxLines: 2,
                            style: context.monoTextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w500,
                            ),
                            decoration: const InputDecoration(
                              labelText: 'Recovery Key (hexadecimal)',
                              prefixIcon: Icon(Icons.key_rounded),
                              alignLabelWithHint: true,
                            ),
                          ),
                          const SizedBox(height: AppSpacing.md),
                          TextField(
                            controller: _newPasswordController,
                            obscureText: _obscureNew,
                            textInputAction: TextInputAction.next,
                            decoration: InputDecoration(
                              labelText: 'Nueva contraseña maestra',
                              prefixIcon: const Icon(Icons.lock_reset_rounded),
                              suffixIcon: IconButton(
                                tooltip: _obscureNew
                                    ? 'Mostrar contraseña'
                                    : 'Ocultar contraseña',
                                icon: Icon(
                                  _obscureNew
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                ),
                                onPressed: () =>
                                    setState(() => _obscureNew = !_obscureNew),
                              ),
                            ),
                          ),
                          ValueListenableBuilder<TextEditingValue>(
                            valueListenable: _newPasswordController,
                            builder: (context, passValue, _) =>
                                PasswordStrengthIndicator(
                              password: passValue.text,
                            ),
                          ),
                          const SizedBox(height: AppSpacing.md),
                          TextField(
                            controller: _confirmPasswordController,
                            obscureText: _obscureConfirm,
                            textInputAction: TextInputAction.done,
                            onSubmitted: (_) {
                              if (!_isLoading) _submit();
                            },
                            decoration: InputDecoration(
                              labelText: 'Confirmar nueva contraseña',
                              prefixIcon: const Icon(Icons.verified_outlined),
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
                                  () => _obscureConfirm = !_obscureConfirm,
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
                                    child: LockboxAlertBanner(message: _error!),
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
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2.2,
                                        color: colors.onBrandPrimary,
                                      ),
                                    )
                                  : const Text('Recuperar bóveda'),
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
    );
  }
}
