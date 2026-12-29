import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_tokens.dart';

/// Fondo atmosférico Kinetic Vault con resplandor radial índigo muy sutil
/// en la zona superior, sobre fondo obsidiana mate (`#08090A`).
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
                    center: const Alignment(0, -0.88),
                    radius: 0.95,
                    colors: [
                      colors.atmosphereGlow
                          .withValues(alpha: isDark ? 0.28 : 0.42),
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

/// Emblema vectorial propio de Kinetic Vault dibujado con [CustomPainter]:
/// escudo geométrico hexagonal de líneas limpias (`#F7F8F8` en oscuro, `#0B0D12`
/// en claro) que encierra un cubo isométrico con una faceta rellena en `#6E7BF2`.
class LockboxBrandMark extends StatelessWidget {
  final IconData icon;
  final double size;
  final Color? accentColor;
  final Color? containerColor;
  final bool showCenterIcon;

  const LockboxBrandMark({
    super.key,
    this.icon = Icons.shield_outlined,
    this.size = 76,
    this.accentColor,
    this.containerColor,
    this.showCenterIcon = false,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final fg = accentColor ?? colors.brandPrimary;
    final stroke = colors.textPrimary;

    return Semantics(
      excludeSemantics: true,
      child: RepaintBoundary(
        child: SizedBox(
          width: size,
          height: size,
          child: CustomPaint(
            painter: _KineticShieldCubePainter(
              lineColor: stroke,
              accent: fg,
              isDark: context.isDarkTheme,
            ),
            child: showCenterIcon
                ? Center(
                    child: Icon(
                      icon,
                      size: size * 0.34,
                      color: stroke,
                    ),
                  )
                : null,
          ),
        ),
      ),
    );
  }
}

class _KineticShieldCubePainter extends CustomPainter {
  final Color lineColor;
  final Color accent;
  final bool isDark;

  const _KineticShieldCubePainter({
    required this.lineColor,
    required this.accent,
    required this.isDark,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final side = math.min(size.width, size.height);
    final ox = (size.width - side) / 2;
    final oy = (size.height - side) / 2;
    final cx = ox + side / 2;

    final strokeWidth = (side * 0.028).clamp(1.3, 2.5);

    // 1. Escudo geométrico hexagonal exterior
    final shieldPath = Path()
      ..moveTo(cx, oy + side * 0.05)
      ..lineTo(ox + side * 0.87, oy + side * 0.19)
      ..lineTo(ox + side * 0.87, oy + side * 0.56)
      ..lineTo(cx, oy + side * 0.94)
      ..lineTo(ox + side * 0.13, oy + side * 0.56)
      ..lineTo(ox + side * 0.13, oy + side * 0.19)
      ..close();

    final shieldFill = Paint()
      ..color = accent.withValues(alpha: isDark ? 0.05 : 0.04)
      ..style = PaintingStyle.fill;
    canvas.drawPath(shieldPath, shieldFill);

    final shieldStroke = Paint()
      ..color = lineColor.withValues(alpha: 0.94)
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(shieldPath, shieldStroke);

    // 2. Cubo isométrico interior centrado dentro del escudo
    final cy = oy + side * 0.48;
    final r = side * 0.255;
    final dx = r * 0.8660254; // cos(30°)
    final dy = r * 0.5; // sin(30°)

    final center = Offset(cx, cy);
    final top = Offset(cx, cy - r);
    final topRight = Offset(cx + dx, cy - dy);
    final bottomRight = Offset(cx + dx, cy + dy);
    final bottom = Offset(cx, cy + r);
    final bottomLeft = Offset(cx - dx, cy + dy);
    final topLeft = Offset(cx - dx, cy - dy);

    // Faceta derecha rellena suavemente con el acento índigo
    final rightFacet = Path()
      ..moveTo(center.dx, center.dy)
      ..lineTo(topRight.dx, topRight.dy)
      ..lineTo(bottomRight.dx, bottomRight.dy)
      ..lineTo(bottom.dx, bottom.dy)
      ..close();

    final facetPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          accent.withValues(alpha: isDark ? 0.62 : 0.45),
          accent.withValues(alpha: isDark ? 0.34 : 0.26),
        ],
      ).createShader(rightFacet.getBounds());
    canvas.drawPath(rightFacet, facetPaint);

    // Sutil brillo en la faceta superior para profundidad isométrica
    final topFacet = Path()
      ..moveTo(top.dx, top.dy)
      ..lineTo(topRight.dx, topRight.dy)
      ..lineTo(center.dx, center.dy)
      ..lineTo(topLeft.dx, topLeft.dy)
      ..close();
    canvas.drawPath(
      topFacet,
      Paint()
        ..color = lineColor.withValues(alpha: isDark ? 0.06 : 0.05)
        ..style = PaintingStyle.fill,
    );

    // Contorno hexagonal y aristas internas del cubo
    final cubeOutline = Path()
      ..moveTo(top.dx, top.dy)
      ..lineTo(topRight.dx, topRight.dy)
      ..lineTo(bottomRight.dx, bottomRight.dy)
      ..lineTo(bottom.dx, bottom.dy)
      ..lineTo(bottomLeft.dx, bottomLeft.dy)
      ..lineTo(topLeft.dx, topLeft.dy)
      ..close();

    final cubeStroke = Paint()
      ..color = lineColor.withValues(alpha: 0.94)
      ..style = PaintingStyle.stroke
      ..strokeWidth = (strokeWidth * 0.88).clamp(1.2, 2.2)
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;

    canvas.drawPath(cubeOutline, cubeStroke);
    canvas.drawLine(center, topLeft, cubeStroke);
    canvas.drawLine(center, topRight, cubeStroke);
    canvas.drawLine(center, bottom, cubeStroke);
  }

  @override
  bool shouldRepaint(covariant _KineticShieldCubePainter oldDelegate) {
    return oldDelegate.lineColor != lineColor ||
        oldDelegate.accent != accent ||
        oldDelegate.isDark != isDark;
  }
}

/// Tarjeta de sección reutilizable con estilo Kinetic Vault:
/// superficie `#111316` (`#FFFFFF` en claro), radios `18px` y borde hairline `1px`.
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
            color: colors.borderSubtle,
            width: 1.0,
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
          border: Border.all(color: fg.withValues(alpha: 0.35), width: 1.0),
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

/// Píldora compacta estilo Linear con indicador luminoso para estado local/E2EE.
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
    final colors = context.lockboxColors;
    final textTheme = Theme.of(context).textTheme;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: colors.inputSurface,
        borderRadius: AppRadius.pillAll,
        border: Border.all(
          color: colors.inputBorder,
          width: 1.0,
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
                color: colors.textSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
