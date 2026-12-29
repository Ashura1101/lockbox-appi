import 'package:flutter/material.dart';

import 'app_tokens.dart';

/// Paleta semántica centralizada de Lockbox ("Kinetic Vault" — Revolut × Linear Mobile).
/// Implementada como [ThemeExtension] para soportar tema oscuro y claro
/// sin colores incrustados en las pantallas.
@immutable
class LockboxColors extends ThemeExtension<LockboxColors> {
  final Color background;
  final Color surfaceCard;
  final Color surfaceElevated;
  final Color surfaceSubtle;
  final Color inputSurface;
  final Color borderSubtle;
  final Color inputBorder;
  final Color borderFocused;
  final Color brandPrimary;
  final Color onBrandPrimary;
  final Color brandContainer;
  final Color onBrandContainer;
  final Color ctaPrimary;
  final Color onCtaPrimary;
  final Color dockBackground;
  final Color dockBorder;
  final Color accentSecondary;
  final Color textPrimary;
  final Color textSecondary;
  final Color textTertiary;
  final Color success;
  final Color successContainer;
  final Color warning;
  final Color warningContainer;
  final Color danger;
  final Color dangerContainer;
  final Color onDanger;
  final Color monoSurface;
  final Color syntaxLetter;
  final Color syntaxDigit;
  final Color syntaxSymbol;
  final Color atmosphereGlow;

  const LockboxColors({
    required this.background,
    required this.surfaceCard,
    required this.surfaceElevated,
    required this.surfaceSubtle,
    required this.inputSurface,
    required this.borderSubtle,
    required this.inputBorder,
    required this.borderFocused,
    required this.brandPrimary,
    required this.onBrandPrimary,
    required this.brandContainer,
    required this.onBrandContainer,
    required this.ctaPrimary,
    required this.onCtaPrimary,
    required this.dockBackground,
    required this.dockBorder,
    required this.accentSecondary,
    required this.textPrimary,
    required this.textSecondary,
    required this.textTertiary,
    required this.success,
    required this.successContainer,
    required this.warning,
    required this.warningContainer,
    required this.danger,
    required this.dangerContainer,
    required this.onDanger,
    required this.monoSurface,
    required this.syntaxLetter,
    required this.syntaxDigit,
    required this.syntaxSymbol,
    required this.atmosphereGlow,
  });

  /// Paleta oscura principal ("Kinetic Vault Dark"): obsidiana mate `#08090A`,
  /// tarjetas `#111316` con borde hairline `1px` `#23262E`, CTA blanco de alto
  /// contraste `#FFFFFF` y acento índigo sobrio `#6E7BF2`.
  static const LockboxColors dark = LockboxColors(
    background: Color(0xFF08090A),
    surfaceCard: Color(0xFF111316),
    surfaceElevated: Color(0xFF181B20),
    surfaceSubtle: Color(0xFF0D0F12),
    inputSurface: Color(0xFF181B20),
    borderSubtle: Color(0xFF23262E),
    inputBorder: Color(0xFF2A2E37),
    borderFocused: Color(0xFF6E7BF2),
    brandPrimary: Color(0xFF6E7BF2),
    onBrandPrimary: Color(0xFF08090A),
    brandContainer: Color(0xFF1A1E33),
    onBrandContainer: Color(0xFFC7CEFF),
    ctaPrimary: Color(0xFFFFFFFF),
    onCtaPrimary: Color(0xFF08090A),
    dockBackground: Color(0xD116181D),
    dockBorder: Color(0x1AFFFFFF),
    accentSecondary: Color(0xFF34D399),
    textPrimary: Color(0xFFF7F8F8),
    textSecondary: Color(0xFF8A8F98),
    textTertiary: Color(0xFF676D77),
    success: Color(0xFF22C55E),
    successContainer: Color(0xFF102418),
    warning: Color(0xFFF59E0B),
    warningContainer: Color(0xFF291F0D),
    danger: Color(0xFFEF4444),
    dangerContainer: Color(0xFF2D1417),
    onDanger: Color(0xFF08090A),
    monoSurface: Color(0xFF0D0F12),
    syntaxLetter: Color(0xFFF7F8F8),
    syntaxDigit: Color(0xFF818CF8),
    syntaxSymbol: Color(0xFF34D399),
    atmosphereGlow: Color(0xFF252D6B),
  );

  /// Paleta clara coherente ("Kinetic Vault Light"): fondo `#F4F5F7`, tarjetas
  /// blancas con borde hairline `#E4E7EC`, CTA `#0B0D12` y acento `#4F5BD5`.
  static const LockboxColors light = LockboxColors(
    background: Color(0xFFF4F5F7),
    surfaceCard: Color(0xFFFFFFFF),
    surfaceElevated: Color(0xFFECEEF2),
    surfaceSubtle: Color(0xFFF0F2F5),
    inputSurface: Color(0xFFECEEF2),
    borderSubtle: Color(0xFFE4E7EC),
    inputBorder: Color(0xFFDCE0E7),
    borderFocused: Color(0xFF4F5BD5),
    brandPrimary: Color(0xFF4F5BD5),
    onBrandPrimary: Color(0xFFFFFFFF),
    brandContainer: Color(0xFFEEF0FD),
    onBrandContainer: Color(0xFF2D368F),
    ctaPrimary: Color(0xFF0B0D12),
    onCtaPrimary: Color(0xFFFFFFFF),
    dockBackground: Color(0xD1FFFFFF),
    dockBorder: Color(0xFFE4E7EC),
    accentSecondary: Color(0xFF059669),
    textPrimary: Color(0xFF0B0D12),
    textSecondary: Color(0xFF5F6672),
    textTertiary: Color(0xFF7B8290),
    success: Color(0xFF16A34A),
    successContainer: Color(0xFFDCFCE7),
    warning: Color(0xFFD97706),
    warningContainer: Color(0xFFFEF3C7),
    danger: Color(0xFFDC2626),
    dangerContainer: Color(0xFFFEE2E2),
    onDanger: Color(0xFFFFFFFF),
    monoSurface: Color(0xFFF0F2F5),
    syntaxLetter: Color(0xFF0B0D12),
    syntaxDigit: Color(0xFF4F5BD5),
    syntaxSymbol: Color(0xFF059669),
    atmosphereGlow: Color(0xFFD8DFFF),
  );

  @override
  LockboxColors copyWith({
    Color? background,
    Color? surfaceCard,
    Color? surfaceElevated,
    Color? surfaceSubtle,
    Color? inputSurface,
    Color? borderSubtle,
    Color? inputBorder,
    Color? borderFocused,
    Color? brandPrimary,
    Color? onBrandPrimary,
    Color? brandContainer,
    Color? onBrandContainer,
    Color? ctaPrimary,
    Color? onCtaPrimary,
    Color? dockBackground,
    Color? dockBorder,
    Color? accentSecondary,
    Color? textPrimary,
    Color? textSecondary,
    Color? textTertiary,
    Color? success,
    Color? successContainer,
    Color? warning,
    Color? warningContainer,
    Color? danger,
    Color? dangerContainer,
    Color? onDanger,
    Color? monoSurface,
    Color? syntaxLetter,
    Color? syntaxDigit,
    Color? syntaxSymbol,
    Color? atmosphereGlow,
  }) {
    return LockboxColors(
      background: background ?? this.background,
      surfaceCard: surfaceCard ?? this.surfaceCard,
      surfaceElevated: surfaceElevated ?? this.surfaceElevated,
      surfaceSubtle: surfaceSubtle ?? this.surfaceSubtle,
      inputSurface: inputSurface ?? this.inputSurface,
      borderSubtle: borderSubtle ?? this.borderSubtle,
      inputBorder: inputBorder ?? this.inputBorder,
      borderFocused: borderFocused ?? this.borderFocused,
      brandPrimary: brandPrimary ?? this.brandPrimary,
      onBrandPrimary: onBrandPrimary ?? this.onBrandPrimary,
      brandContainer: brandContainer ?? this.brandContainer,
      onBrandContainer: onBrandContainer ?? this.onBrandContainer,
      ctaPrimary: ctaPrimary ?? this.ctaPrimary,
      onCtaPrimary: onCtaPrimary ?? this.onCtaPrimary,
      dockBackground: dockBackground ?? this.dockBackground,
      dockBorder: dockBorder ?? this.dockBorder,
      accentSecondary: accentSecondary ?? this.accentSecondary,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textTertiary: textTertiary ?? this.textTertiary,
      success: success ?? this.success,
      successContainer: successContainer ?? this.successContainer,
      warning: warning ?? this.warning,
      warningContainer: warningContainer ?? this.warningContainer,
      danger: danger ?? this.danger,
      dangerContainer: dangerContainer ?? this.dangerContainer,
      onDanger: onDanger ?? this.onDanger,
      monoSurface: monoSurface ?? this.monoSurface,
      syntaxLetter: syntaxLetter ?? this.syntaxLetter,
      syntaxDigit: syntaxDigit ?? this.syntaxDigit,
      syntaxSymbol: syntaxSymbol ?? this.syntaxSymbol,
      atmosphereGlow: atmosphereGlow ?? this.atmosphereGlow,
    );
  }

  @override
  LockboxColors lerp(ThemeExtension<LockboxColors>? other, double t) {
    if (other is! LockboxColors) return this;
    return LockboxColors(
      background: Color.lerp(background, other.background, t)!,
      surfaceCard: Color.lerp(surfaceCard, other.surfaceCard, t)!,
      surfaceElevated: Color.lerp(surfaceElevated, other.surfaceElevated, t)!,
      surfaceSubtle: Color.lerp(surfaceSubtle, other.surfaceSubtle, t)!,
      inputSurface: Color.lerp(inputSurface, other.inputSurface, t)!,
      borderSubtle: Color.lerp(borderSubtle, other.borderSubtle, t)!,
      inputBorder: Color.lerp(inputBorder, other.inputBorder, t)!,
      borderFocused: Color.lerp(borderFocused, other.borderFocused, t)!,
      brandPrimary: Color.lerp(brandPrimary, other.brandPrimary, t)!,
      onBrandPrimary: Color.lerp(onBrandPrimary, other.onBrandPrimary, t)!,
      brandContainer: Color.lerp(brandContainer, other.brandContainer, t)!,
      onBrandContainer:
          Color.lerp(onBrandContainer, other.onBrandContainer, t)!,
      ctaPrimary: Color.lerp(ctaPrimary, other.ctaPrimary, t)!,
      onCtaPrimary: Color.lerp(onCtaPrimary, other.onCtaPrimary, t)!,
      dockBackground: Color.lerp(dockBackground, other.dockBackground, t)!,
      dockBorder: Color.lerp(dockBorder, other.dockBorder, t)!,
      accentSecondary: Color.lerp(accentSecondary, other.accentSecondary, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textTertiary: Color.lerp(textTertiary, other.textTertiary, t)!,
      success: Color.lerp(success, other.success, t)!,
      successContainer:
          Color.lerp(successContainer, other.successContainer, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      warningContainer:
          Color.lerp(warningContainer, other.warningContainer, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      dangerContainer: Color.lerp(dangerContainer, other.dangerContainer, t)!,
      onDanger: Color.lerp(onDanger, other.onDanger, t)!,
      monoSurface: Color.lerp(monoSurface, other.monoSurface, t)!,
      syntaxLetter: Color.lerp(syntaxLetter, other.syntaxLetter, t)!,
      syntaxDigit: Color.lerp(syntaxDigit, other.syntaxDigit, t)!,
      syntaxSymbol: Color.lerp(syntaxSymbol, other.syntaxSymbol, t)!,
      atmosphereGlow: Color.lerp(atmosphereGlow, other.atmosphereGlow, t)!,
    );
  }
}

/// Acceso seguro a la paleta semántica y tipografía monoespaciada tabular.
extension LockboxThemeX on BuildContext {
  LockboxColors get lockboxColors =>
      Theme.of(this).extension<LockboxColors>() ??
      (Theme.of(this).brightness == Brightness.dark
          ? LockboxColors.dark
          : LockboxColors.light);

  bool get isDarkTheme => Theme.of(this).brightness == Brightness.dark;

  TextStyle monoTextStyle({
    double fontSize = 15.5,
    FontWeight fontWeight = FontWeight.w600,
    double letterSpacing = 0.4,
    Color? color,
    double? height,
  }) {
    return TextStyle(
      fontFamily: AppTypography.monoFamily,
      fontSize: fontSize,
      fontWeight: fontWeight,
      letterSpacing: letterSpacing,
      color: color ?? lockboxColors.textPrimary,
      height: height,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
  }
}
