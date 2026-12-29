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
    final (isLoading, enrolledUser) =
        context.select<AuthController, (bool, String?)>(
      (a) => (a.isLoading, a.enrolledBiometricUsername),
    );
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;
    final screenSize = MediaQuery.sizeOf(context);
    final isCompactHeight = screenSize.height < 740;
    final isWideDesktop = screenSize.width >= 560;
    final compactInputPadding = isCompactHeight
        ? const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: 11)
        : null;
    final footerLinkStyle = isCompactHeight
        ? TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.xs,
              vertical: AppSpacing.xxs,
            ),
            minimumSize: const Size(0, 34),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          )
        : null;

    return Scaffold(
      body: NordicAtmosphericBackdrop(
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: EdgeInsets.symmetric(
                horizontal: AppSpacing.xl,
                vertical: isCompactHeight ? AppSpacing.xs : AppSpacing.md,
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: isWideDesktop ? 540 : AppSizes.maxFormWidth,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LockboxBrandMark(
                      icon: Icons.shield_outlined,
                      size: isCompactHeight
                          ? (_biometricAvailable ? 38 : 50)
                          : 72,
                    ),
                    SizedBox(height: isCompactHeight ? 2 : AppSpacing.sm),
                    Text(
                      'LOCKBOX',
                      style: textTheme.headlineMedium?.copyWith(
                        letterSpacing: 3.0,
                        fontSize: isCompactHeight ? 22 : null,
                      ),
                    ),
                    SizedBox(height: isCompactHeight ? 2 : AppSpacing.xxs + 2),
                    SecurityStatusPill(
                      label: 'Cifrado Zero-Knowledge · 100% Local',
                      color: colors.success,
                    ),
                    SizedBox(
                      height: isCompactHeight ? AppSpacing.xs : AppSpacing.lg,
                    ),
                    ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: AppSizes.maxFormWidth,
                      ),
                      child: LockboxSectionCard(
                        padding: EdgeInsets.all(
                          isCompactHeight ? AppSpacing.sm : AppSpacing.md + 2,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TextField(
                              controller: _usernameController,
                              textInputAction: TextInputAction.next,
                              autocorrect: false,
                              decoration: InputDecoration(
                                labelText: 'Nombre de usuario',
                                prefixIcon:
                                    const Icon(Icons.person_outline_rounded),
                                isDense: isCompactHeight,
                                contentPadding: compactInputPadding,
                              ),
                            ),
                            SizedBox(
                              height: isCompactHeight
                                  ? AppSpacing.xs + 2
                                  : AppSpacing.md,
                            ),
                            TextField(
                              controller: _passwordController,
                              obscureText: _obscurePassword,
                              textInputAction: TextInputAction.done,
                              onSubmitted: (_) {
                                if (!isLoading) _submit();
                              },
                              decoration: InputDecoration(
                                labelText: 'Contraseña maestra',
                                prefixIcon: const Icon(Icons.key_rounded),
                                isDense: isCompactHeight,
                                contentPadding: compactInputPadding,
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
                                    () =>
                                        _obscurePassword = !_obscurePassword,
                                  ),
                                ),
                              ),
                            ),
                            if (_biometricAvailable) ...[
                              SizedBox(
                                height: isCompactHeight
                                    ? AppSpacing.xxs
                                    : AppSpacing.xs,
                              ),
                              CheckboxListTile(
                                value: _enableBiometric,
                                onChanged: (v) =>
                                    _onToggleEnableBiometric(v ?? false),
                                dense: isCompactHeight,
                                minTileHeight: isCompactHeight ? 36 : null,
                                visualDensity: isCompactHeight
                                    ? VisualDensity.compact
                                    : VisualDensity.standard,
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
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                              ),
                            ],
                            AnimatedSize(
                              duration: AppMotion.fast,
                              curve: AppMotion.curveOut,
                              child: _error != null
                                  ? Padding(
                                      padding: EdgeInsets.only(
                                        top: isCompactHeight
                                            ? AppSpacing.xs
                                            : AppSpacing.sm,
                                      ),
                                      child:
                                          LockboxAlertBanner(message: _error!),
                                    )
                                  : const SizedBox.shrink(),
                            ),
                            SizedBox(
                              height: isCompactHeight
                                  ? AppSpacing.sm
                                  : AppSpacing.md,
                            ),
                            SizedBox(
                              width: double.infinity,
                              child: FilledButton(
                                style: isCompactHeight
                                    ? FilledButton.styleFrom(
                                        minimumSize: const Size(
                                          AppSizes.minTouchTarget,
                                          46,
                                        ),
                                      )
                                    : null,
                                onPressed: isLoading ? null : _submit,
                                child: isLoading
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
                    ),
                    if (_biometricAvailable) ...[
                      SizedBox(
                        height: isCompactHeight ? AppSpacing.xs : AppSpacing.lg,
                      ),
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
                          iconSize: isCompactHeight ? 26 : 34,
                          padding: EdgeInsets.all(isCompactHeight ? 9 : 14),
                          constraints: isCompactHeight
                              ? const BoxConstraints(
                                  minWidth: 44,
                                  minHeight: 44,
                                )
                              : null,
                          onPressed:
                              _biometricBusy ? null : _quickBiometricLogin,
                          icon: _biometricBusy
                              ? const SizedBox(
                                  width: 24,
                                  height: 24,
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
                        const SizedBox(height: AppSpacing.xxs),
                        Text(
                          'Entrar con huella ($enrolledUser)',
                          textAlign: TextAlign.center,
                          style: textTheme.bodySmall?.copyWith(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        TextButton(
                          style: footerLinkStyle,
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
                    SizedBox(
                      height: isCompactHeight ? AppSpacing.xs : AppSpacing.md,
                    ),
                    ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: AppSizes.maxFormWidth,
                      ),
                      child: SizedBox(
                        width: double.infinity,
                        child: OutlinedButton(
                          style: isCompactHeight
                              ? OutlinedButton.styleFrom(
                                  minimumSize: const Size(
                                    AppSizes.minTouchTarget,
                                    44,
                                  ),
                                )
                              : null,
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
                    ),
                    SizedBox(
                      height: isCompactHeight ? AppSpacing.xxs : AppSpacing.xs,
                    ),
                    Divider(height: isCompactHeight ? 8 : 12),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: AppSpacing.xs,
                      runSpacing: isCompactHeight ? 2 : 0,
                      children: [
                        TextButton(
                          style: footerLinkStyle,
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
                          style: footerLinkStyle,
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
