import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../controllers/auth_controller.dart';
import '../services/biometric_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_tokens.dart';
import '../widgets/lockbox_section_card.dart';

/// Pantalla que bloquea el acceso a la bóveda hasta que el usuario se
/// autentique con huella dactilar / Face ID o mediante su contraseña maestra,
/// diseñada con la estética Kinetic Vault (obsidiana mate, emblema escudo-cubo
/// y acciones inferiores alcanzables con el pulgar).
class BiometricLockScreen extends StatefulWidget {
  const BiometricLockScreen({super.key});

  @override
  State<BiometricLockScreen> createState() => _BiometricLockScreenState();
}

class _BiometricLockScreenState extends State<BiometricLockScreen> {
  final _passwordController = TextEditingController();
  bool _authenticating = false;
  bool _hardwareBiometricAvailable = true;
  bool _canUseBiometric = false;
  bool _showPasswordFallback = true;
  bool _obscurePassword = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _initLockScreen());
  }

  @override
  void dispose() {
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _initLockScreen() async {
    final auth = context.read<AuthController>();
    final hwAvailable = await auth.isBiometricAvailable();
    final canBiometric = await auth.canUseBiometricUnlock();

    if (!mounted) return;

    setState(() {
      _hardwareBiometricAvailable = hwAvailable;
      _canUseBiometric = canBiometric;
      _showPasswordFallback = !canBiometric;
    });

    if (canBiometric) {
      _unlockBiometric();
    }
  }

  Future<void> _unlockBiometric() async {
    setState(() {
      _authenticating = true;
      _error = null;
    });

    final auth = context.read<AuthController>();
    BiometricAuthResult result = BiometricAuthResult.canceledOrFailed;
    try {
      result = await auth.unlockWithResult();
    } catch (_) {
      result = BiometricAuthResult.canceledOrFailed;
    }

    if (mounted) {
      setState(() {
        _authenticating = false;
        if (result != BiometricAuthResult.authenticated) {
          _error = biometricResultMessage(result);
        }
      });
    }
  }

  Future<void> _unlockWithPassword() async {
    final password = _passwordController.text;
    if (password.trim().isEmpty) {
      setState(() {
        _error = 'Por favor ingresa tu contraseña maestra.';
      });
      return;
    }

    setState(() {
      _authenticating = true;
      _error = null;
    });

    final auth = context.read<AuthController>();
    final ok = await auth.unlockWithMasterPassword(password);

    if (mounted) {
      setState(() {
        _authenticating = false;
        if (!ok) {
          if (!auth.isAuthenticated) {
            _error =
                'Demasiados intentos fallidos. Sesión cerrada por seguridad.';
          } else {
            final remaining = auth.remainingUnlockAttempts;
            final penalty = auth.failedUnlockAttempts >= 3
                ? ' (demora de seguridad aplicada)'
                : '';
            _error =
                'Contraseña maestra incorrecta. Intentos restantes: $remaining$penalty.';
          }
        }
      });
    }
  }

  String _subtitleForState(bool isE2EE) {
    if (_canUseBiometric && !_showPasswordFallback) {
      return 'Autentícate con tu huella o Face ID para desbloquear tu bóveda.';
    }
    if (isE2EE) {
      return 'Ingresa tu contraseña maestra para desbloquear tu bóveda E2EE.';
    }
    if (!_hardwareBiometricAvailable) {
      return 'La biometría no está disponible en este dispositivo.\nIngresa tu contraseña maestra para continuar.';
    }
    return 'Ingresa tu contraseña maestra para desbloquear tu bóveda.';
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final colors = context.lockboxColors;
    final (username, isE2EE) = context.select<AuthController, (String?, bool)>(
      (a) => (a.username, a.isE2EE),
    );
    final isCompactHeight = MediaQuery.sizeOf(context).height < 640;

    return Scaffold(
      body: NordicAtmosphericBackdrop(
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, viewportConstraints) {
              final middleGap = isCompactHeight
                  ? AppSpacing.md
                  : math.max(
                      AppSpacing.xl,
                      (viewportConstraints.maxHeight - 540).clamp(0.0, 120.0),
                    );
              final topGap = isCompactHeight
                  ? AppSpacing.xs
                  : math.max(
                      AppSpacing.md,
                      (viewportConstraints.maxHeight - 580)
                              .clamp(0.0, 80.0) *
                          0.5,
                    );

              return SingleChildScrollView(
                padding: EdgeInsets.symmetric(
                  horizontal: AppSpacing.xl,
                  vertical: isCompactHeight ? AppSpacing.md : AppSpacing.xl,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      maxWidth: AppSizes.maxFormWidth,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(height: topGap),
                          // Zona de identidad centrada
                          Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              LockboxBrandMark(
                                size: isCompactHeight ? 58 : 76,
                              ),
                              SizedBox(
                                height: isCompactHeight
                                    ? AppSpacing.sm
                                    : AppSpacing.md,
                              ),
                              Text(
                                'Bóveda bloqueada',
                                textAlign: TextAlign.center,
                                style: textTheme.headlineMedium?.copyWith(
                                  fontSize: isCompactHeight ? 24 : 28,
                                ),
                              ),
                              const SizedBox(height: AppSpacing.xs),
                              Wrap(
                                alignment: WrapAlignment.center,
                                spacing: AppSpacing.xs,
                                runSpacing: AppSpacing.xs,
                                children: [
                                  SecurityStatusPill(
                                    label: 'Cifrado AES-256 · Local',
                                    color: colors.success,
                                  ),
                                  if (username != null && username.isNotEmpty)
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 4,
                                      ),
                                      decoration: BoxDecoration(
                                        color: colors.inputSurface,
                                        borderRadius: AppRadius.pillAll,
                                        border: Border.all(
                                          color: colors.inputBorder,
                                          width: 1.0,
                                        ),
                                      ),
                                      child: Text(
                                        username,
                                        style: textTheme.labelMedium?.copyWith(
                                          color: colors.textPrimary,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: AppSpacing.sm),
                              Text(
                                _subtitleForState(isE2EE),
                                textAlign: TextAlign.center,
                                style: textTheme.bodyMedium?.copyWith(
                                  color: colors.textSecondary,
                                ),
                              ),
                            ],
                          ),
                          SizedBox(height: middleGap),
                          // Zona inferior alcanzable con el pulgar
                          Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (_error != null) ...[
                                LockboxAlertBanner(message: _error!),
                                const SizedBox(height: AppSpacing.sm),
                              ],
                              if (_showPasswordFallback) ...[
                                LockboxSectionCard(
                                  padding: EdgeInsets.all(
                                    isCompactHeight
                                        ? AppSpacing.sm
                                        : AppSpacing.md,
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      TextField(
                                        controller: _passwordController,
                                        obscureText: _obscurePassword,
                                        enabled: !_authenticating,
                                        onSubmitted: (_) =>
                                            _unlockWithPassword(),
                                        decoration: InputDecoration(
                                          labelText: 'Contraseña maestra',
                                          prefixIcon: const Icon(
                                            Icons.key_outlined,
                                          ),
                                          suffixIcon: IconButton(
                                            tooltip: _obscurePassword
                                                ? 'Mostrar contraseña'
                                                : 'Ocultar contraseña',
                                            icon: Icon(
                                              _obscurePassword
                                                  ? Icons.visibility_outlined
                                                  : Icons
                                                      .visibility_off_outlined,
                                            ),
                                            onPressed: () {
                                              setState(() {
                                                _obscurePassword =
                                                    !_obscurePassword;
                                              });
                                            },
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: AppSpacing.sm),
                                      SizedBox(
                                        width: double.infinity,
                                        child: FilledButton.icon(
                                          onPressed: _authenticating
                                              ? null
                                              : _unlockWithPassword,
                                          icon: _authenticating
                                              ? SizedBox(
                                                  width: 18,
                                                  height: 18,
                                                  child:
                                                      CircularProgressIndicator(
                                                    strokeWidth: 2,
                                                    color: colors.onCtaPrimary,
                                                  ),
                                                )
                                              : const Icon(
                                                  Icons.lock_open_rounded,
                                                  size: 20,
                                                ),
                                          label: const Text(
                                            'Desbloquear bóveda',
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (_canUseBiometric) ...[
                                  const SizedBox(height: AppSpacing.sm),
                                  OutlinedButton.icon(
                                    onPressed: _authenticating
                                        ? null
                                        : () {
                                            setState(() {
                                              _showPasswordFallback = false;
                                              _error = null;
                                            });
                                          },
                                    icon: const Icon(
                                      Icons.fingerprint_rounded,
                                      size: 20,
                                    ),
                                    label: const Text(
                                      'Usar autenticación biométrica',
                                    ),
                                  ),
                                ],
                              ] else ...[
                                FilledButton.icon(
                                  onPressed: _authenticating
                                      ? null
                                      : _unlockBiometric,
                                  icon: _authenticating
                                      ? SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: colors.onCtaPrimary,
                                          ),
                                        )
                                      : const Icon(
                                          Icons.fingerprint_rounded,
                                          size: 20,
                                        ),
                                  label: const Text(
                                    'Desbloquear con biometría',
                                  ),
                                ),
                                if (_canUseBiometric) ...[
                                  const SizedBox(height: AppSpacing.sm),
                                  OutlinedButton.icon(
                                    onPressed: _authenticating
                                        ? null
                                        : () {
                                            setState(() {
                                              _showPasswordFallback = true;
                                              _error = null;
                                            });
                                          },
                                    icon: const Icon(
                                      Icons.key_outlined,
                                      size: 18,
                                    ),
                                    label: const Text(
                                      'Usar contraseña maestra',
                                    ),
                                  ),
                                ],
                              ],
                              const SizedBox(height: AppSpacing.xs),
                              Center(
                                child: TextButton(
                                  onPressed: _authenticating
                                      ? null
                                      : () => context
                                          .read<AuthController>()
                                          .logout(),
                                  child: Text(
                                    'Cerrar sesión',
                                    style: textTheme.bodySmall?.copyWith(
                                      color: colors.textSecondary,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                              Text(
                                'Lockbox · Zero-Knowledge Local',
                                textAlign: TextAlign.center,
                                style: textTheme.labelSmall?.copyWith(
                                  color: colors.textTertiary,
                                  letterSpacing: 0.4,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                );
            },
          ),
        ),
      ),
    );
  }
}
