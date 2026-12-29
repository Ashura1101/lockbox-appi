import 'dart:ui';

import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_tokens.dart';

/// Tarjeta bento compacta superior de la bóveda (estilo Revolut × Linear):
/// muestra el porcentaje real de salud de las contraseñas y el conteo real
/// de claves guardadas, sin inventar métricas externas.
class KineticVaultHealthBento extends StatelessWidget {
  final int healthPercent;
  final int totalCredentials;
  final int strongCount;
  final bool isFilterActive;
  final VoidCallback? onTap;

  const KineticVaultHealthBento({
    super.key,
    required this.healthPercent,
    required this.totalCredentials,
    required this.strongCount,
    this.isFilterActive = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;
    final isDark = context.isDarkTheme;

    final Color barColor;
    if (totalCredentials == 0 || healthPercent >= 75) {
      barColor = colors.success;
    } else if (healthPercent >= 45) {
      barColor = colors.warning;
    } else {
      barColor = colors.danger;
    }

    final toImproveCount = (totalCredentials - strongCount).clamp(0, totalCredentials);
    final displayMetric = totalCredentials == 0 ? '—' : '$healthPercent%';
    final subtitle = totalCredentials == 0
        ? 'Bóveda vacía · Sin claves aún'
        : 'Salud de bóveda · $totalCredentials '
            '${totalCredentials == 1 ? 'clave' : 'claves'}';

    final content = Padding(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      displayMetric,
                      style: context.monoTextStyle(
                        fontSize: 30,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.9,
                        height: 1.05,
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall?.copyWith(
                        color: colors.textSecondary,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
              if (totalCredentials > 0) ...[
                const SizedBox(width: AppSpacing.xs),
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
                    '$strongCount/$totalCredentials fuertes',
                    style: textTheme.labelMedium?.copyWith(
                      color: barColor,
                      fontSize: 11.5,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          ClipRRect(
            borderRadius: AppRadius.pillAll,
            child: SizedBox(
              height: 4,
              width: double.infinity,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: ColoredBox(color: colors.inputSurface),
                  ),
                  FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: totalCredentials == 0
                        ? 0.0
                        : (healthPercent / 100).clamp(0.04, 1.0),
                    child: AnimatedContainer(
                      duration: AppMotion.normal,
                      curve: AppMotion.curveOut,
                      decoration: BoxDecoration(
                        color: barColor,
                        borderRadius: AppRadius.pillAll,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (isFilterActive || (onTap != null && toImproveCount > 0)) ...[
            const SizedBox(height: AppSpacing.xs),
            Row(
              children: [
                Icon(
                  isFilterActive
                      ? Icons.filter_alt_rounded
                      : Icons.tune_rounded,
                  size: 13,
                  color: isFilterActive
                      ? colors.brandPrimary
                      : colors.textTertiary,
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    isFilterActive
                        ? 'Mostrando débiles y medias · Toca para ver todas'
                        : 'Toca para ver las $toImproveCount por mejorar',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodySmall?.copyWith(
                      fontSize: 11.5,
                      color: isFilterActive
                          ? colors.brandPrimary
                          : colors.textTertiary,
                      fontWeight:
                          isFilterActive ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );

    return Semantics(
      button: onTap != null,
      label: '$subtitle. $displayMetric',
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: AppRadius.lgAll,
          boxShadow: isDark ? AppShadows.none : AppShadows.lightCard,
        ),
        child: Material(
          color: colors.surfaceCard,
          shape: RoundedRectangleBorder(
            borderRadius: AppRadius.lgAll,
            side: BorderSide(
              color: isFilterActive ? colors.brandPrimary : colors.borderSubtle,
              width: isFilterActive ? 1.4 : 1.0,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: onTap != null
              ? InkWell(onTap: onTap, child: content)
              : content,
        ),
      ),
    );
  }
}

/// Botón circular de acción rápida estilo Revolut (`999px` radio, `#181B20` con
/// borde `1px` `#2A2E37` en oscuro) con área táctil garantizada `>= 48x48 dp`.
class KineticQuickActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final bool isHighlighted;

  const KineticQuickActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.isHighlighted = false,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;

    return Semantics(
      button: true,
      label: label,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Material(
            color: isHighlighted ? colors.brandContainer : colors.inputSurface,
            shape: CircleBorder(
              side: BorderSide(
                color: isHighlighted
                    ? colors.brandPrimary.withValues(alpha: 0.6)
                    : colors.inputBorder,
                width: 1.0,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onPressed,
              child: SizedBox(
                width: AppSizes.quickActionButton,
                height: AppSizes.quickActionButton,
                child: Icon(
                  icon,
                  size: 20,
                  color:
                      isHighlighted ? colors.brandPrimary : colors.textPrimary,
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: textTheme.bodySmall?.copyWith(
              color: colors.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

/// Elemento del dock flotante *Liquid Glass*.
class KineticDockItem {
  final IconData icon;
  final IconData activeIcon;
  final String label;

  const KineticDockItem({
    required this.icon,
    required this.activeIcon,
    required this.label,
  });
}

/// Barra de navegación flotante inferior *Liquid Glass* (Linear Mobile):
/// único widget con [BackdropFilter] (`blur 16px`), borde hairline `1px` y
/// cápsula `999px`.
class KineticLiquidDock extends StatelessWidget {
  final int activeIndex;
  final List<KineticDockItem> items;
  final ValueChanged<int> onTap;

  const KineticLiquidDock({
    super.key,
    required this.activeIndex,
    required this.items,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 360),
      child: ClipRRect(
        borderRadius: AppRadius.pillAll,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.xs,
              vertical: 6,
            ),
            decoration: BoxDecoration(
              color: colors.dockBackground,
              borderRadius: AppRadius.pillAll,
              border: Border.all(
                color: colors.dockBorder,
                width: 1.0,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: List.generate(items.length, (index) {
                final item = items[index];
                final isActive = index == activeIndex;
                final fg = isActive ? colors.brandPrimary : colors.textSecondary;

                return Expanded(
                  child: Semantics(
                    button: true,
                    selected: isActive,
                    label: item.label,
                    child: Material(
                      color: isActive
                          ? colors.brandPrimary.withValues(alpha: 0.14)
                          : Colors.transparent,
                      borderRadius: AppRadius.pillAll,
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        borderRadius: AppRadius.pillAll,
                        onTap: () => onTap(index),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minHeight: AppSizes.minTouchTarget,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.xs,
                              vertical: 6,
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  isActive ? item.activeIcon : item.icon,
                                  size: 20,
                                  color: fg,
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  item.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: textTheme.labelMedium?.copyWith(
                                    fontSize: 11,
                                    color: fg,
                                    fontWeight: isActive
                                        ? FontWeight.w700
                                        : FontWeight.w500,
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
              }),
            ),
          ),
        ),
      ),
    );
  }
}

/// Tarjeta bento compacta para filas métricas de 2 columnas en detalle.
class KineticBentoMetricTile extends StatelessWidget {
  final String label;
  final String value;
  final bool isMonoValue;
  final Widget? badge;

  const KineticBentoMetricTile({
    super.key,
    required this.label,
    required this.value,
    this.isMonoValue = true,
    this.badge,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;
    final isDark = context.isDarkTheme;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceCard,
        borderRadius: AppRadius.lgAll,
        border: Border.all(color: colors.borderSubtle, width: 1.0),
        boxShadow: isDark ? AppShadows.none : AppShadows.lightCard,
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.bodySmall?.copyWith(
                color: colors.textSecondary,
                fontSize: 12.5,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: isMonoValue
                  ? context.monoTextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.4,
                      color: colors.textPrimary,
                    )
                  : textTheme.titleMedium?.copyWith(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: colors.textPrimary,
                    ),
            ),
            if (badge != null) ...[
              const SizedBox(height: AppSpacing.xs),
              badge!,
            ],
          ],
        ),
      ),
    );
  }
}
