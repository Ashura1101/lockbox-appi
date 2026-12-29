import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../controllers/auth_controller.dart';
import '../core/error_messages.dart';
import '../models/credential.dart';
import '../services/secure_clipboard_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_tokens.dart';
import '../widgets/animated_copy_button.dart';
import '../widgets/colored_secret_text.dart';
import '../widgets/lockbox_section_card.dart';
import '../widgets/password_strength.dart';
import '../widgets/service_avatar.dart';
import 'add_credential_screen.dart';

/// Muestra los detalles completos de una credencial en el sistema "Nordic Air":
/// tarjeta de cabecera con avatar compartido (`Hero`), bloque único de acceso
/// sin redundancias, contraseña coloreada por tipo de carácter, fortaleza,
/// notas cifradas, copiado seguro (30 s), edición en vivo y eliminación.
class CredentialDetailScreen extends StatefulWidget {
  final Credential credential;

  const CredentialDetailScreen({super.key, required this.credential});

  @override
  State<CredentialDetailScreen> createState() => _CredentialDetailScreenState();
}

class _CredentialDetailScreenState extends State<CredentialDetailScreen> {
  final _clipboard = SecureClipboardService();
  bool _obscure = true;
  bool _isDeleting = false;

  @override
  void dispose() {
    _clipboard.dispose();
    super.dispose();
  }

  Future<void> _copy(String text, {String label = 'Valor'}) async {
    await _clipboard.copyWithAutoClear(
      text,
      onCleared: () {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Portapapeles limpiado por seguridad')),
        );
      },
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('$label copiado. Se limpiará en 30 segundos.')),
    );
  }

  Future<void> _edit(Credential cred) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => AddCredentialScreen(credential: cred),
      ),
    );
  }

  Future<void> _delete(Credential cred) async {
    final colors = context.lockboxColors;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Eliminar credencial'),
        content: Text(
          '¿Seguro que deseas eliminar la credencial de "${cred.sitioWeb}"?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: colors.danger,
              foregroundColor: colors.onDanger,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );

    if (confirm != true || !mounted) return;

    final auth = context.read<AuthController>();
    setState(() => _isDeleting = true);
    try {
      await auth.deleteCredential(cred.id);
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(mensajeDeError(e, accion: 'eliminar la credencial')),
        ),
      );
    } finally {
      if (mounted) setState(() => _isDeleting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;
    final cred = context.select<AuthController, Credential>(
      (a) => a.credentials.firstWhere(
        (c) => c.id == widget.credential.id,
        orElse: () => widget.credential,
      ),
    );
    final hasCategory =
        cred.categoria != null && cred.categoria!.trim().isNotEmpty;
    final hasNotes = cred.notas != null && cred.notas!.trim().isNotEmpty;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Detalle de credencial'),
        actions: [
          IconButton(
            tooltip: 'Editar credencial',
            icon: Icon(Icons.edit_outlined, color: colors.brandPrimary),
            onPressed: _isDeleting ? null : () => _edit(cred),
          ),
          IconButton(
            tooltip: 'Eliminar credencial',
            icon: Icon(Icons.delete_outline_rounded, color: colors.danger),
            onPressed: _isDeleting ? null : () => _delete(cred),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: AppBreakpoints.detailMaxWidth,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Hero Header Card
                    LockboxSectionCard(
                      padding: const EdgeInsets.all(AppSpacing.lg),
                      child: Row(
                        children: [
                          ServiceAvatar(
                            sitioWeb: cred.sitioWeb,
                            categoria: cred.categoria,
                            size: AppSizes.avatarLg,
                            heroTag: 'service_avatar_${cred.id}',
                          ),
                          const SizedBox(width: AppSpacing.md),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  cred.sitioWeb,
                                  style: textTheme.titleLarge,
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  cred.loginUser,
                                  overflow: TextOverflow.ellipsis,
                                  style: textTheme.bodyMedium?.copyWith(
                                    color: colors.textSecondary,
                                  ),
                                ),
                                if (hasCategory) ...[
                                  const SizedBox(height: AppSpacing.xs),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: colors.brandContainer,
                                      borderRadius: AppRadius.pillAll,
                                    ),
                                    child: Text(
                                      cred.categoria!,
                                      style: textTheme.labelMedium?.copyWith(
                                        color: colors.onBrandContainer,
                                        fontSize: 11.5,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    // Bloque único de acceso sin redundancias
                    LockboxSectionCard(
                      title: 'Acceso',
                      padding: EdgeInsets.zero,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _DetailRow(
                            label: 'Usuario / correo',
                            value: cred.loginUser,
                            icon: Icons.person_outline_rounded,
                            onCopy: () =>
                                _copy(cred.loginUser, label: 'Usuario'),
                          ),
                          const Divider(height: 1),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(
                              AppSpacing.md,
                              AppSpacing.sm + 2,
                              AppSpacing.xs,
                              AppSpacing.md,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      Icons.key_rounded,
                                      size: 15,
                                      color: colors.brandPrimary,
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        'Contraseña',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: textTheme.labelMedium,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: AppSpacing.xs),
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.only(
                                    left: AppSpacing.sm + 2,
                                    right: AppSpacing.xxs,
                                    top: AppSpacing.xxs,
                                    bottom: AppSpacing.xxs,
                                  ),
                                  decoration: BoxDecoration(
                                    color: colors.monoSurface,
                                    borderRadius: AppRadius.mdAll,
                                    border: Border.all(
                                      color: colors.borderSubtle
                                          .withValues(alpha: 0.7),
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: AnimatedSwitcher(
                                          duration: AppMotion.fast,
                                          child: _obscure
                                              ? SelectableText(
                                                  '••••••••••••',
                                                  key: const ValueKey(true),
                                                  style: context.monoTextStyle(
                                                    fontSize: 16,
                                                    letterSpacing: 2.0,
                                                  ),
                                                )
                                              : ColoredSecretText(
                                                  cred.password,
                                                  key: const ValueKey(false),
                                                  fontSize: 16,
                                                  letterSpacing: 0.6,
                                                ),
                                        ),
                                      ),
                                      AnimatedCopyIconButton(
                                        tooltip: 'Copiar Contraseña',
                                        iconSize: 19,
                                        onCopy: () => _copy(
                                          cred.password,
                                          label: 'Contraseña',
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.only(
                                    right: AppSpacing.xs,
                                  ),
                                  child: PasswordStrengthIndicator(
                                    password: cred.password,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (hasNotes) ...[
                      const SizedBox(height: AppSpacing.lg),
                      LockboxSectionCard(
                        title: 'Notas cifradas',
                        padding: EdgeInsets.zero,
                        child: _DetailRow(
                          label: 'Notas',
                          value: cred.notas!.trim(),
                          icon: Icons.notes_rounded,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Container(
          decoration: BoxDecoration(
            color: colors.background,
            border: Border(
              top: BorderSide(
                color: colors.borderSubtle.withValues(alpha: 0.45),
                width: 0.8,
              ),
            ),
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.lg,
            vertical: AppSpacing.sm,
          ),
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: AppBreakpoints.detailMaxWidth,
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final showButton = OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      side: BorderSide(color: colors.brandPrimary),
                      foregroundColor: colors.textPrimary,
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.sm,
                      ),
                      minimumSize: const Size(
                        AppSizes.minTouchTarget,
                        AppSizes.buttonHeight,
                      ),
                    ),
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(_obscure ? 'Mostrar' : 'Ocultar'),
                    ),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  );

                  final copyButton = FilledButton.icon(
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.sm,
                      ),
                    ),
                    icon: const Icon(Icons.copy_rounded),
                    label: const FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text('Copiar clave'),
                    ),
                    onPressed: () =>
                        _copy(cred.password, label: 'Contraseña'),
                  );

                  if (constraints.maxWidth >= 280) {
                    return Row(
                      children: [
                        Expanded(child: showButton),
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(child: copyButton),
                      ],
                    );
                  }

                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      showButton,
                      const SizedBox(height: AppSpacing.sm),
                      copyButton,
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  final VoidCallback? onCopy;

  const _DetailRow({
    required this.label,
    required this.value,
    required this.icon,
    this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm + 2,
        onCopy != null ? AppSpacing.xxs : AppSpacing.md,
        AppSpacing.sm + 2,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 15, color: colors.brandPrimary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelMedium,
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Row(
            children: [
              Expanded(
                child: SelectableText(
                  value,
                  style: textTheme.bodyLarge,
                ),
              ),
              if (onCopy != null)
                AnimatedCopyIconButton(
                  tooltip: 'Copiar $label',
                  iconSize: 19,
                  onCopy: onCopy!,
                ),
            ],
          ),
        ],
      ),
    );
  }
}
