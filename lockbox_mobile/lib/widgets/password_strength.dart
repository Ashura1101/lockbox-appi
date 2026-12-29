import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_tokens.dart';

/// Resultado del análisis de fortaleza de una contraseña.
class PasswordStrength {
  final double value;
  final String label;
  final Color color;

  const PasswordStrength(this.value, this.label, this.color);
}

/// Evalúa la fortaleza de [password] por longitud, mayúsculas, minúsculas,
/// números y símbolos, devolviendo un valor 0..1 junto a etiqueta y color.
PasswordStrength evaluatePasswordStrength(String password) {
  if (password.isEmpty) {
    return const PasswordStrength(0, 'Sin contraseña', Colors.grey);
  }

  var score = 0;
  if (password.length >= 8) score++;
  if (password.length >= 12) score++;
  if (RegExp(r'[A-Z]').hasMatch(password)) score++;
  if (RegExp(r'[a-z]').hasMatch(password)) score++;
  if (RegExp(r'[0-9]').hasMatch(password)) score++;
  if (RegExp(r'[^A-Za-z0-9]').hasMatch(password)) score++;

  if (score <= 2) return const PasswordStrength(0.33, 'Débil', Colors.red);
  if (score <= 4) return const PasswordStrength(0.66, 'Media', Colors.amber);
  return const PasswordStrength(1.0, 'Fuerte', Colors.green);
}

/// Estima la entropía real en bits de [password] a partir de su longitud y del
/// tamaño efectivo del alfabeto detectado (minúsculas, mayúsculas, dígitos,
/// símbolos). Función pura sin efectos secundarios.
double estimatePasswordEntropyBits(String password) {
  if (password.isEmpty) return 0;
  var poolSize = 0;
  if (RegExp(r'[a-z]').hasMatch(password)) poolSize += 26;
  if (RegExp(r'[A-Z]').hasMatch(password)) poolSize += 26;
  if (RegExp(r'[0-9]').hasMatch(password)) poolSize += 10;
  if (RegExp(r'[^A-Za-z0-9]').hasMatch(password)) poolSize += 32;
  if (poolSize == 0) poolSize = 26;
  return password.length * (math.log(poolSize) / math.ln2);
}

/// Calcula el porcentaje real de salud de la bóveda (`0..100`) exclusivamente
/// a partir de las contraseñas existentes en la sesión actual.
int computeVaultHealthPercent(List<String> passwords) {
  if (passwords.isEmpty) return 100;
  var totalScore = 0.0;
  for (final pwd in passwords) {
    final strength = evaluatePasswordStrength(pwd);
    if (strength.label == 'Fuerte') {
      totalScore += 1.0;
    } else if (strength.label == 'Media') {
      totalScore += 0.6;
    } else if (pwd.isNotEmpty) {
      totalScore += 0.25;
    }
  }
  return ((totalScore / passwords.length) * 100).round().clamp(0, 100);
}

/// Indicador segmentado de 4 bloques con microanimación suave y alto contraste
/// adaptado al sistema de diseño Kinetic Vault.
class PasswordStrengthIndicator extends StatelessWidget {
  final String password;

  const PasswordStrengthIndicator({super.key, required this.password});

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;
    final strength = evaluatePasswordStrength(password);

    final (activeSegments, semanticColor, icon) = switch (strength.label) {
      'Débil' => (1, colors.danger, Icons.gpp_bad_outlined),
      'Media' => (2, colors.warning, Icons.shield_outlined),
      'Fuerte' => (4, colors.success, Icons.gpp_good_outlined),
      _ => (0, colors.textTertiary, Icons.shield_outlined),
    };

    return Semantics(
      label: 'Fortaleza de contraseña: ${strength.label}',
      child: Padding(
        padding: const EdgeInsets.only(top: AppSpacing.xs + 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: List.generate(4, (index) {
                final isFilled = index < activeSegments;
                return Expanded(
                  child: AnimatedContainer(
                    duration: AppMotion.normal,
                    curve: AppMotion.curveOut,
                    height: 5,
                    margin: EdgeInsets.only(right: index < 3 ? 6 : 0),
                    decoration: BoxDecoration(
                      color: isFilled ? semanticColor : colors.inputSurface,
                      borderRadius: AppRadius.pillAll,
                      border: isFilled
                          ? null
                          : Border.all(
                              color: colors.borderSubtle,
                              width: 1.0,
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
                    strength.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.labelMedium?.copyWith(
                      color: semanticColor,
                    ),
                  ),
                ),
                if (password.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Text(
                    '${password.length} caract.',
                    style: textTheme.bodySmall?.copyWith(
                      color: colors.textTertiary,
                      fontSize: 11.5,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
