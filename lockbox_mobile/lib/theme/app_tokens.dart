import 'package:flutter/material.dart';

/// Familias tipográficas locales (empaquetadas en `assets/fonts/`).
abstract final class AppTypography {
  static const String sansFamily = 'Manrope';
  static const String monoFamily = 'JetBrainsMono';
}

/// Breakpoints adaptativos basados en el ancho disponible de ventana.
abstract final class AppBreakpoints {
  static const double compact = 600;
  static const double expanded = 900;
  static const double vaultMaxWidth = 960;
  static const double detailMaxWidth = 640;
}

/// Tokens de espaciado de Lockbox ("Kinetic Vault").
abstract final class AppSpacing {
  static const double xxs = 4;
  static const double xs = 8;
  static const double sm = 12;
  static const double md = 16;
  static const double lg = 20;
  static const double xl = 24;
  static const double xxl = 32;
  static const double xxxl = 40;
}

/// Tokens de radios de Kinetic Vault:
/// tarjetas `18px`, botones CTA e inputs `14px`, acciones rápidas y dock `999px`.
abstract final class AppRadius {
  static const double sm = 10;
  static const double md = 14;
  static const double lg = 18;
  static const double xl = 22;
  static const double xxl = 28;
  static const double pill = 999;

  static const BorderRadius smAll = BorderRadius.all(Radius.circular(sm));
  static const BorderRadius mdAll = BorderRadius.all(Radius.circular(md));
  static const BorderRadius lgAll = BorderRadius.all(Radius.circular(lg));
  static const BorderRadius xlAll = BorderRadius.all(Radius.circular(xl));
  static const BorderRadius xxlAll = BorderRadius.all(Radius.circular(xxl));
  static const BorderRadius pillAll = BorderRadius.all(Radius.circular(pill));
}

/// Duraciones y curvas compartidas para microanimaciones discretas.
abstract final class AppMotion {
  static const Duration fast = Duration(milliseconds: 160);
  static const Duration normal = Duration(milliseconds: 240);
  static const Duration gentle = Duration(milliseconds: 340);

  static const Curve curveOut = Curves.easeOutCubic;
  static const Curve curveInOut = Curves.easeInOutCubic;
  static const Curve spring = Curves.easeOutBack;
}

/// Dimensiones mínimas y proporciones de accesibilidad (WCAG / Material 3).
abstract final class AppSizes {
  static const double minTouchTarget = 48;
  static const double buttonHeight = 52;
  static const double maxFormWidth = 440;
  static const double avatarMd = 44;
  static const double avatarLg = 54;
  static const double quickActionButton = 50;
}

/// Sombras muy sutiles (aplicadas solo en modo claro; en modo oscuro la
/// elevación se expresa por profundidad tonal y borde hairline de 1px).
abstract final class AppShadows {
  static const List<BoxShadow> lightCard = [
    BoxShadow(
      color: Color(0x080B0D12),
      blurRadius: 8,
      offset: Offset(0, 2),
    ),
  ];

  static const List<BoxShadow> none = [];
}
