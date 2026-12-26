import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../controllers/auth_controller.dart';
import '../core/error_messages.dart';
import '../services/biometric_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_tokens.dart';
import '../widgets/lockbox_section_card.dart';
import 'migration_screen.dart';
import 'recovery_screen.dart';
import 'register_screen.dart';

/// Pantalla de inicio de sesión E2EE con diseño "Nordic Air", soporte de
/// biometría post-logout/offline, recuperación con Recovery Key y migración.
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _enableBiometric = false;
  bool _biometricAvailable = false;
  bool _hasEnrolledBiometrics = false;
  bool _biometricBusy = false;
  bool _obscurePassword = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _initBiometrics());
  }

  Future<void> _initBiometrics() async {
    final auth = context.read<AuthController>();
    final available = await auth.isBiometricAvailable();
    final enrolledInOs = await auth.hasEnrolledBiometrics();
    final enrolledUser = await auth.loadEnrolledBiometricUsername();
    if (!mounted) return;
    setState(() {
      _biometricAvailable = available;
      _hasEnrolledBiometrics = enrolledInOs;
      if (enrolledUser != null &&
          enrolledUser.isNotEmpty &&
          _usernameController.text.trim().isEmpty) {
        _usernameController.text = enrolledUser;
      }
    });
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _onToggleEnableBiometric(bool value) async {
    if (value) {
      final auth = context.read<AuthController>();
      final enrolledInOs = await auth.hasEnrolledBiometrics();
      if (!mounted) return;
      setState(() => _hasEnrolledBiometrics = enrolledInOs);
      if (!enrolledInOs) {
        setState(() {
          _enableBiometric = false;
          _error = biometricResultMessage(BiometricAuthResult.notEnrolled);
        });
        return;
      }
    }
    setState(() {
      _enableBiometric = value;
      _error = null;
    });
  }

  Future<void> _submit() async {
    final auth = context.read<AuthController>();
    final username = _usernameController.text.trim();
    final password = _passwordController.text;
    setState(() => _error = null);

    try {
      final res = await auth.login(
        username: username,
        masterPassword: password,
        enableBiometric: _enableBiometric && _biometricAvailable,
      );

      if (mounted &&
          auth.lastBiometricError != null &&
          auth.lastBiometricError!.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(auth.lastBiometricError!)),
        );
      }

      if (res.isLegacy && mounted) {
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => MigrationScreen(
              initialUsername: username,
              initialPassword: password,
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = mensajeDeError(e, accion: 'iniciar sesión'));
      }
    }
  }

  Future<void> _quickBiometricLogin() async {
    final auth = context.read<AuthController>();
    setState(() {
      _biometricBusy = true;
      _error = null;
    });

    final status = await auth.quickBiometricAccessWithResult();

    if (!mounted) return;
    setState(() => _biometricBusy = false);

    switch (status) {
      case QuickBiometricStatus.success:
        break;
      case QuickBiometricStatus.noEnrolledAccount:
        setState(
          () => _error =
              "Primero inicia sesión con tu contraseña y marca 'Usar biometría en próximos accesos'.",
        );
        break;
      case QuickBiometricStatus.notEnrolledInOs:
        setState(
          () => _error =
              biometricResultMessage(BiometricAuthResult.notEnrolled),
        );
        break;
      case QuickBiometricStatus.passcodeNotSet:
        setState(
          () => _error =
              biometricResultMessage(BiometricAuthResult.passcodeNotSet),
        );
        break;
      case QuickBiometricStatus.notAvailable:
        setState(
          () => _error =
              biometricResultMessage(BiometricAuthResult.notAvailable),
        );
        break;
      case QuickBiometricStatus.lockedOut:
        setState(
          () => _error = biometricResultMessage(BiometricAuthResult.lockedOut),
        );
        break;
      case QuickBiometricStatus.vaultUnlockFailed:
        setState(
          () => _error =
              'No se pudo abrir la bóveda local con la clave biométrica guardada. Inicia sesión con tu contraseña maestra.',
        );
        break;
      case QuickBiometricStatus.canceledOrFailed:
        setState(
          () => _error =
              biometricResultMessage(BiometricAuthResult.canceledOrFailed),
        );
        break;
    }
  }

  Future<void> _forgetBiometric() async {
    final auth = context.read<AuthController>();
    await auth.forgetBiometricEnrollment();
    if (!mounted) return;
    setState(() {
      _enableBiometric = false;
      _error = null;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Huella desvinculada de este dispositivo.'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthController>();
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;
    final enrolledUser = auth.enrolledBiometricUsername;

    return Scaffold(
      body: NordicAtmosphericBackdrop(
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.xl,
                vertical: AppSpacing.md,
              ),
              child: ConstrainedBox(
                constraints:
                    const BoxConstraints(maxWidth: AppSizes.maxFormWidth),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const LockboxBrandMark(
                      icon: Icons.shield_outlined,
                      size: 72,
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      'LOCKBOX',
                      style: textTheme.headlineMedium?.copyWith(
                        letterSpacing: 3.0,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xxs + 2),
                    SecurityStatusPill(
                      label: 'Cifrado Zero-Knowledge · 100% Local',
                      color: colors.success,
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    LockboxSectionCard(
                      padding: const EdgeInsets.all(AppSpacing.md + 2),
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
                            controller: _passwordController,
                            obscureText: _obscurePassword,
                            textInputAction: TextInputAction.done,
                            onSubmitted: (_) {
                              if (!auth.isLoading) _submit();
                            },
                            decoration: InputDecoration(
                              labelText: 'Contraseña maestra',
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
                                  () => _obscurePassword = !_obscurePassword,
                                ),
                              ),
                            ),
                          ),
                          if (_biometricAvailable) ...[
                            const SizedBox(height: AppSpacing.xs),
                            CheckboxListTile(
                              value: _enableBiometric,
                              onChanged: (v) =>
                                  _onToggleEnableBiometric(v ?? false),
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                'Usar biometría en próximos accesos',
                                style: textTheme.bodyMedium?.copyWith(
                                  fontSize: 13.5,
                                ),
                              ),
                              subtitle: !_hasEnrolledBiometrics
                                  ? Text(
                                      'Sin huellas registradas en Ajustes de Android',
                                      style: textTheme.bodySmall?.copyWith(
                                        color: colors.warning,
                                        fontSize: 12,
                                      ),
                                    )
                                  : null,
                              controlAffinity: ListTileControlAffinity.leading,
                            ),
                          ],
                          AnimatedSize(
                            duration: AppMotion.fast,
                            curve: AppMotion.curveOut,
                            child: _error != null
                                ? Padding(
                                    padding: const EdgeInsets.only(
                                      top: AppSpacing.sm,
                                    ),
                                    child: LockboxAlertBanner(message: _error!),
                                  )
                                : const SizedBox.shrink(),
                          ),
                          const SizedBox(height: AppSpacing.md),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton(
                              onPressed: auth.isLoading ? null : _submit,
                              child: auth.isLoading
                                  ? SizedBox(
                                      width: 22,
                                      height: 22,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2.2,
                                        color: colors.onBrandPrimary,
                                      ),
                                    )
                                  : const Text('Iniciar sesión'),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (_biometricAvailable) ...[
                      const SizedBox(height: AppSpacing.lg),
                      Container(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: enrolledUser != null
                              ? colors.brandContainer
                              : colors.surfaceCard,
                          border: Border.all(
                            color: enrolledUser != null
                                ? colors.brandPrimary.withValues(alpha: 0.45)
                                : colors.borderSubtle,
                          ),
                        ),
                        child: IconButton(
                          tooltip: enrolledUser != null
                              ? 'Entrar con huella ($enrolledUser)'
                              : 'Entrar con biometría',
                          iconSize: 34,
                          padding: const EdgeInsets.all(14),
                          onPressed:
                              _biometricBusy ? null : _quickBiometricLogin,
                          icon: _biometricBusy
                              ? const SizedBox(
                                  width: 28,
                                  height: 28,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.5,
                                  ),
                                )
                              : Icon(
                                  Icons.fingerprint_rounded,
                                  color: enrolledUser != null
                                      ? colors.brandPrimary
                                      : colors.textSecondary,
                                ),
                        ),
                      ),
                      if (enrolledUser != null) ...[
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          'Entrar con huella ($enrolledUser)',
                          textAlign: TextAlign.center,
                          style: textTheme.bodySmall?.copyWith(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        TextButton(
                          onPressed: _biometricBusy ? null : _forgetBiometric,
                          child: Text(
                            'Desvincular huella',
                            style: textTheme.bodySmall?.copyWith(
                              color: colors.textTertiary,
                            ),
                          ),
                        ),
                      ],
                    ],
                    const SizedBox(height: AppSpacing.md),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton(
                        onPressed: () {
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const RegisterScreen(),
                            ),
                          );
                        },
                        child: const Text('¿No tienes cuenta? Regístrate'),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    const Divider(height: 12),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: AppSpacing.xs,
                      children: [
                        TextButton(
                          onPressed: () {
                            Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => RecoveryScreen(
                                  initialUsername:
                                      _usernameController.text.trim(),
                                ),
                              ),
                            );
                          },
                          child: Text(
                            'Recuperar cuenta con Recovery Key',
                            style: textTheme.bodySmall?.copyWith(
                              color: colors.textSecondary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: () {
                            Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => MigrationScreen(
                                  initialUsername:
                                      _usernameController.text.trim(),
                                ),
                              ),
                            );
                          },
                          child: Text(
                            'Migrar cuenta legada a E2EE',
                            style: textTheme.bodySmall?.copyWith(
                              color: colors.textTertiary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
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
