import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_tokens.dart';

/// Niveles de fortaleza evaluados por entropía real en bits.
enum EntropyLevel {
  weak('Débil', 1),
  acceptable('Aceptable', 2),
  strong('Fuerte', 3),
  veryStrong('Muy fuerte', 4);

  final String label;
  final int activeSegments;

  const EntropyLevel(this.label, this.activeSegments);
}

/// Evalúa el nivel de fortaleza de una frase según sus bits de entropía reales.
EntropyLevel evaluateEntropyLevel(double bits) {
  if (bits < 45) return EntropyLevel.weak;
  if (bits < 60) return EntropyLevel.acceptable;
  if (bits < 80) return EntropyLevel.strong;
  return EntropyLevel.veryStrong;
}

/// Indicador segmentado de 4 bloques basado en entropía real en bits, con
/// advertencia visual y acción rápida cuando baja de 60 bits.
class EntropyStrengthIndicator extends StatelessWidget {
  static const double recommendedMinBits = 60;

  final double entropyBits;
  final VoidCallback? onAddWord;
  final bool canAddWord;

  const EntropyStrengthIndicator({
    super.key,
    required this.entropyBits,
    this.onAddWord,
    this.canAddWord = true,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;
    final level = evaluateEntropyLevel(entropyBits);
    final isBelowThreshold = entropyBits < recommendedMinBits;

    final (semanticColor, containerColor, icon) = switch (level) {
      EntropyLevel.weak => (
          colors.danger,
          colors.dangerContainer,
          Icons.gpp_bad_outlined,
        ),
      EntropyLevel.acceptable => (
          colors.warning,
          colors.warningContainer,
          Icons.shield_outlined,
        ),
      EntropyLevel.strong => (
          colors.success,
          colors.successContainer,
          Icons.gpp_good_rounded,
        ),
      EntropyLevel.veryStrong => (
          colors.success,
          colors.successContainer,
          Icons.verified_user_rounded,
        ),
    };

    return Semantics(
      label:
          'Fortaleza por entropía: ${level.label}, ${entropyBits.toStringAsFixed(1)} bits',
      child: Padding(
        padding: const EdgeInsets.only(top: AppSpacing.xs + 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: List.generate(4, (index) {
                final isFilled = index < level.activeSegments;
                return Expanded(
                  child: AnimatedContainer(
                    duration: AppMotion.normal,
                    curve: AppMotion.curveOut,
                    height: 6,
                    margin: EdgeInsets.only(right: index < 3 ? 6 : 0),
                    decoration: BoxDecoration(
                      color: isFilled ? semanticColor : colors.surfaceElevated,
                      borderRadius: AppRadius.pillAll,
                      border: isFilled
                          ? null
                          : Border.all(
                              color: colors.borderSubtle.withValues(alpha: 0.65),
                              width: 0.6,
                            ),
                    ),
                  ),
                );
              }),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Icon(icon, size: 15, color: semanticColor),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    level.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.labelMedium?.copyWith(
                      color: semanticColor,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  '${entropyBits.toStringAsFixed(1)} bits',
                  style: textTheme.labelMedium?.copyWith(
                    color: colors.textSecondary,
                    fontSize: 11.5,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            if (isBelowThreshold) ...[
              const SizedBox(height: AppSpacing.xs),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: AppSpacing.xs,
                ),
                decoration: BoxDecoration(
                  color: containerColor,
                  borderRadius: AppRadius.mdAll,
                  border: Border.all(
                    color: semanticColor.withValues(alpha: 0.35),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: Icon(
                            Icons.warning_amber_rounded,
                            size: 16,
                            color: semanticColor,
                          ),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        Expanded(
                          child: Text(
                            'Entropía menor a 60 bits. Añade más palabras aleatorias para mayor protección.',
                            style: textTheme.bodySmall?.copyWith(
                              color: colors.textPrimary,
                              fontSize: 12,
                              height: 1.35,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (onAddWord != null && canAddWord) ...[
                      const SizedBox(height: AppSpacing.xxs),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          onPressed: onAddWord,
                          style: TextButton.styleFrom(
                            foregroundColor: semanticColor,
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.xs,
                              vertical: 4,
                            ),
                            minimumSize: const Size(0, 34),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          icon: const Icon(Icons.add_rounded, size: 16),
                          label: const Text('Añadir palabra'),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
