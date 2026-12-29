import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_colors.dart';
import '../theme/app_tokens.dart';
import 'lockbox_section_card.dart';

/// Vista compartida de respaldo obligatorio de Recovery Key (registro y migración).
class RecoveryKeyBackupView extends StatelessWidget {
  final String title;
  final String? subtitle;
  final String keyCaption;
  final String warningText;
  final String recoveryKey;
  final bool confirmed;
  final String checkboxLabel;
  final String continueLabel;
  final ValueChanged<bool> onConfirmedChanged;
  final VoidCallback onContinue;

  const RecoveryKeyBackupView({
    super.key,
    required this.title,
    this.subtitle,
    this.keyCaption = 'Tu Clave de Recuperación es:',
    this.warningText =
        'Guárdala en un lugar seguro. No podrás volver a verla y es la única forma de recuperar tu bóveda si olvidas tu contraseña maestra.',
    required this.recoveryKey,
    required this.confirmed,
    required this.checkboxLabel,
    this.continueLabel = 'Ir a mi bóveda E2EE',
    required this.onConfirmedChanged,
    required this.onContinue,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        LockboxBrandMark(
          icon: Icons.verified_user_rounded,
          accentColor: colors.success,
          containerColor: colors.successContainer,
          size: 76,
        ),
        const SizedBox(height: AppSpacing.lg),
        Text(
          title,
          textAlign: TextAlign.center,
          style: textTheme.headlineSmall,
        ),
        if (subtitle != null && subtitle!.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            subtitle!,
            textAlign: TextAlign.center,
            style: textTheme.bodyMedium?.copyWith(color: colors.textSecondary),
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        LockboxSectionCard(
          title: keyCaption,
          child: Column(
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(AppSpacing.md),
                decoration: BoxDecoration(
                  color: colors.monoSurface,
                  borderRadius: AppRadius.mdAll,
                  border: Border.all(
                    color: colors.borderSubtle,
                    width: 1.0,
                  ),
                ),
                child: SelectableText(
                  recoveryKey,
                  textAlign: TextAlign.center,
                  style: context.monoTextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.8,
                    height: 1.5,
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              TextButton.icon(
                onPressed: () {
                  HapticFeedback.selectionClick();
                  Clipboard.setData(ClipboardData(text: recoveryKey));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Recovery Key copiada al portapapeles'),
                    ),
                  );
                },
                icon: const Icon(Icons.copy_rounded, size: 18),
                label: const Text('Copiar Recovery Key'),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        LockboxAlertBanner(
          message: warningText,
          tone: LockboxAlertTone.warning,
        ),
        const SizedBox(height: AppSpacing.md),
        LockboxSectionCard(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.xs,
            vertical: AppSpacing.xxs,
          ),
          child: CheckboxListTile(
            value: confirmed,
            onChanged: (v) => onConfirmedChanged(v ?? false),
            title: Text(
              checkboxLabel,
              style: textTheme.bodyMedium?.copyWith(
                fontSize: 13.5,
                height: 1.35,
              ),
            ),
            controlAffinity: ListTileControlAffinity.leading,
            contentPadding: const EdgeInsets.symmetric(horizontal: 6),
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        SizedBox(
          width: double.infinity,
          child: FilledButton(
            onPressed: confirmed ? onContinue : null,
            child: Text(continueLabel),
          ),
        ),
      ],
    );
  }
}
