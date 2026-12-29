import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_tokens.dart';

/// Fondo atmosférico Nordic Air con halo radial sutil en la zona superior,
/// pensado para pantallas de autenticación, desbloqueo y recuperación.
class NordicAtmosphericBackdrop extends StatelessWidget {
  final Widget child;

  const NordicAtmosphericBackdrop({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final isDark = context.isDarkTheme;

    return Stack(
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(0, -0.78),
                    radius: 1.05,
                    colors: [
                      colors.atmosphereGlow
                          .withValues(alpha: isDark ? 0.55 : 0.72),
                      colors.background.withValues(alpha: 0.0),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

/// Emblema vectorial propio de Lockbox dibujado con [CustomPainter] sobre un
/// escudo geométrico suave de estilo Nordic Air.
class LockboxBrandMark extends StatelessWidget {
  final IconData icon;
  final double size;
  final Color? accentColor;
  final Color? containerColor;

  const LockboxBrandMark({
    super.key,
    this.icon = Icons.shield_outlined,
    this.size = 76,
    this.accentColor,
    this.containerColor,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final fg = accentColor ?? colors.brandPrimary;
    final bg = containerColor ?? colors.brandContainer;

    return Semantics(
      excludeSemantics: true,
      child: RepaintBoundary(
        child: SizedBox(
          width: size,
          height: size,
          child: CustomPaint(
            painter: _NordicVaultEmblemPainter(
              accent: fg,
              container: bg,
              isDark: context.isDarkTheme,
            ),
            child: Center(
              child: Icon(
                icon,
                size: size * 0.36,
                color: fg,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NordicVaultEmblemPainter extends CustomPainter {
  final Color accent;
  final Color container;
  final bool isDark;

  const _NordicVaultEmblemPainter({
    required this.accent,
    required this.container,
    required this.isDark,
  });

  Path _shieldPath(Size size, double inset) {
    final w = size.width - inset * 2;
    final h = size.height - inset * 2;
    final left = inset;
    final top = inset;
    final cx = left + w / 2;

    return Path()
      ..moveTo(cx, top)
      ..cubicTo(
        left + w * 0.78,
        top,
        left + w * 0.96,
        top + h * 0.08,
        left + w * 0.96,
        top + h * 0.34,
      )
      ..cubicTo(
        left + w * 0.96,
        top + h * 0.66,
        left + w * 0.72,
        top + h * 0.87,
        cx,
        top + h,
      )
      ..cubicTo(
        left + w * 0.28,
        top + h * 0.87,
        left + w * 0.04,
        top + h * 0.66,
        left + w * 0.04,
        top + h * 0.34,
      )
      ..cubicTo(
        left + w * 0.04,
        top + h * 0.08,
        left + w * 0.22,
        top,
        cx,
        top,
      )
      ..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final outerRadius = math.min(size.width, size.height) / 2;
    final center = Offset(size.width / 2, size.height / 2);

    // Anillo exterior sutil
    final haloPaint = Paint()
      ..color = container.withValues(alpha: isDark ? 0.35 : 0.65)
      ..style = PaintingStyle.fill;
    canvas.drawCircle(center, outerRadius, haloPaint);

    final haloBorder = Paint()
      ..color = accent.withValues(alpha: isDark ? 0.18 : 0.2)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    canvas.drawCircle(center, outerRadius - 0.5, haloBorder);

    // Escudo interior con degradado tonal
    final shieldPath = _shieldPath(size, size.width * 0.14);
    final shieldRect = Offset.zero & size;
    final fillPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          container,
          Color.lerp(container, accent, isDark ? 0.16 : 0.1)!,
        ],
      ).createShader(shieldRect);
    canvas.drawPath(shieldPath, fillPaint);

    final strokePaint = Paint()
      ..color = accent.withValues(alpha: isDark ? 0.42 : 0.32)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    canvas.drawPath(shieldPath, strokePaint);
  }

  @override
  bool shouldRepaint(covariant _NordicVaultEmblemPainter oldDelegate) {
    return oldDelegate.accent != accent ||
        oldDelegate.container != container ||
        oldDelegate.isDark != isDark;
  }
}

/// Tarjeta de sección reutilizable con estilo Nordic Air (esquinas amplias,
/// borde sutil y sombra atmosférica solo en modo claro).
class LockboxSectionCard extends StatelessWidget {
  final String? title;
  final Widget child;
  final EdgeInsetsGeometry padding;

  const LockboxSectionCard({
    super.key,
    this.title,
    required this.child,
    this.padding = const EdgeInsets.all(AppSpacing.md),
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final isDark = context.isDarkTheme;
    final textTheme = Theme.of(context).textTheme;

    final card = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: AppRadius.lgAll,
        boxShadow: isDark ? AppShadows.none : AppShadows.lightCard,
      ),
      child: Material(
        color: colors.surfaceCard,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.lgAll,
          side: BorderSide(
            color: colors.borderSubtle.withValues(alpha: isDark ? 0.65 : 0.85),
            width: 0.9,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: double.infinity,
          child: Padding(
            padding: padding,
            child: child,
          ),
        ),
      ),
    );

    if (title == null || title!.trim().isEmpty) {
      return card;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.only(
            left: AppSpacing.xxs,
            bottom: AppSpacing.xs,
          ),
          child: Text(
            title!.toUpperCase(),
            style: textTheme.labelSmall,
          ),
        ),
        card,
      ],
    );
  }
}

enum LockboxAlertTone { error, warning, success, info }

/// Banner semántico de alto contraste para errores, advertencias o avisos.
class LockboxAlertBanner extends StatelessWidget {
  final String message;
  final LockboxAlertTone tone;
  final IconData? icon;

  const LockboxAlertBanner({
    super.key,
    required this.message,
    this.tone = LockboxAlertTone.error,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;
    final (fg, bg, defaultIcon) = switch (tone) {
      LockboxAlertTone.error => (
          colors.danger,
          colors.dangerContainer,
          Icons.error_outline_rounded,
        ),
      LockboxAlertTone.warning => (
          colors.warning,
          colors.warningContainer,
          Icons.warning_amber_rounded,
        ),
      LockboxAlertTone.success => (
          colors.success,
          colors.successContainer,
          Icons.check_circle_outline_rounded,
        ),
      LockboxAlertTone.info => (
          colors.brandPrimary,
          colors.brandContainer,
          Icons.info_outline_rounded,
        ),
    };

    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm + 2,
          vertical: AppSpacing.sm,
        ),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: AppRadius.mdAll,
          border: Border.all(color: fg.withValues(alpha: 0.35)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon ?? defaultIcon, color: fg, size: 20),
            const SizedBox(width: AppSpacing.xs + 2),
            Expanded(
              child: Text(
                message,
                style: textTheme.bodySmall?.copyWith(
                  color: context.isDarkTheme ? colors.textPrimary : fg,
                  fontSize: 13,
                  height: 1.38,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Píldora compacta con indicador luminoso para el estado de seguridad E2EE.
class SecurityStatusPill extends StatelessWidget {
  final String label;
  final Color color;

  const SecurityStatusPill({
    super.key,
    required this.label,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: context.isDarkTheme ? 0.14 : 0.11),
        borderRadius: AppRadius.pillAll,
        border: Border.all(
          color: color.withValues(alpha: context.isDarkTheme ? 0.28 : 0.22),
          width: 0.8,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedContainer(
            duration: AppMotion.normal,
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              maxLines: 1,
              style: textTheme.labelMedium?.copyWith(
                color: color,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
