import 'package:flutter/material.dart';

import 'app_tokens.dart';

/// Paleta semántica centralizada de Lockbox ("Nordic Air").
/// Implementada como [ThemeExtension] para soportar tema oscuro y claro
/// sin colores incrustados en las pantallas.
@immutable
class LockboxColors extends ThemeExtension<LockboxColors> {
  final Color background;
  final Color surfaceCard;
  final Color surfaceElevated;
  final Color surfaceSubtle;
  final Color borderSubtle;
  final Color borderFocused;
  final Color brandPrimary;
  final Color onBrandPrimary;
  final Color brandContainer;
  final Color onBrandContainer;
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
    required this.borderSubtle,
    required this.borderFocused,
    required this.brandPrimary,
    required this.onBrandPrimary,
    required this.brandContainer,
    required this.onBrandContainer,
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

  /// Paleta oscura principal ("Nordic Air Dark"): pizarra azulada profunda,
  /// acento cerúleo luminoso y turquesa de seguridad.
  static const LockboxColors dark = LockboxColors(
    background: Color(0xFF0B1118),
    surfaceCard: Color(0xFF131D28),
    surfaceElevated: Color(0xFF1B2838),
    surfaceSubtle: Color(0xFF101822),
    borderSubtle: Color(0xFF233447),
    borderFocused: Color(0xFF38BDF8),
    brandPrimary: Color(0xFF38BDF8),
    onBrandPrimary: Color(0xFF06131D),
    brandContainer: Color(0xFF122D42),
    onBrandContainer: Color(0xFFBAE6FD),
    accentSecondary: Color(0xFF2DD4BF),
    textPrimary: Color(0xFFF0F6FC),
    textSecondary: Color(0xFF98AEBF),
    textTertiary: Color(0xFF6D8498),
    success: Color(0xFF2DD4BF),
    successContainer: Color(0xFF0F2F2E),
    warning: Color(0xFFFBBF24),
    warningContainer: Color(0xFF322611),
    danger: Color(0xFFFB7185),
    dangerContainer: Color(0xFF361822),
    onDanger: Color(0xFF0B1118),
    monoSurface: Color(0xFF0D151F),
    syntaxLetter: Color(0xFFF0F6FC),
    syntaxDigit: Color(0xFF38BDF8),
    syntaxSymbol: Color(0xFF2DD4BF),
    atmosphereGlow: Color(0xFF16324A),
  );

  /// Paleta clara complementaria ("Nordic Air Light"): blanco hielo luminoso,
  /// zafiro de alto contraste y elevación atmosférica suave.
  static const LockboxColors light = LockboxColors(
    background: Color(0xFFF3F7FB),
    surfaceCard: Color(0xFFFFFFFF),
    surfaceElevated: Color(0xFFEDF3F9),
    surfaceSubtle: Color(0xFFEBF1F7),
    borderSubtle: Color(0xFFD8E3EE),
    borderFocused: Color(0xFF026AA2),
    brandPrimary: Color(0xFF026AA2),
    onBrandPrimary: Color(0xFFFFFFFF),
    brandContainer: Color(0xFFE0F2FE),
    onBrandContainer: Color(0xFF0B3A5B),
    accentSecondary: Color(0xFF0D9488),
    textPrimary: Color(0xFF0F1B26),
    textSecondary: Color(0xFF475A6B),
    textTertiary: Color(0xFF677B8D),
    success: Color(0xFF0F766E),
    successContainer: Color(0xFFCCFBF1),
    warning: Color(0xFFB45309),
    warningContainer: Color(0xFFFEF3C7),
    danger: Color(0xFFBE123C),
    dangerContainer: Color(0xFFFFE4E6),
    onDanger: Color(0xFFFFFFFF),
    monoSurface: Color(0xFFEEF4FA),
    syntaxLetter: Color(0xFF0F1B26),
    syntaxDigit: Color(0xFF026AA2),
    syntaxSymbol: Color(0xFF0F766E),
    atmosphereGlow: Color(0xFFD8EEFD),
  );

  @override
  LockboxColors copyWith({
    Color? background,
    Color? surfaceCard,
    Color? surfaceElevated,
    Color? surfaceSubtle,
    Color? borderSubtle,
    Color? borderFocused,
    Color? brandPrimary,
    Color? onBrandPrimary,
    Color? brandContainer,
    Color? onBrandContainer,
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
      borderSubtle: borderSubtle ?? this.borderSubtle,
      borderFocused: borderFocused ?? this.borderFocused,
      brandPrimary: brandPrimary ?? this.brandPrimary,
      onBrandPrimary: onBrandPrimary ?? this.onBrandPrimary,
      brandContainer: brandContainer ?? this.brandContainer,
      onBrandContainer: onBrandContainer ?? this.onBrandContainer,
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
      borderSubtle: Color.lerp(borderSubtle, other.borderSubtle, t)!,
      borderFocused: Color.lerp(borderFocused, other.borderFocused, t)!,
      brandPrimary: Color.lerp(brandPrimary, other.brandPrimary, t)!,
      onBrandPrimary: Color.lerp(onBrandPrimary, other.onBrandPrimary, t)!,
      brandContainer: Color.lerp(brandContainer, other.brandContainer, t)!,
      onBrandContainer: Color.lerp(onBrandContainer, other.onBrandContainer, t)!,
      accentSecondary: Color.lerp(accentSecondary, other.accentSecondary, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textTertiary: Color.lerp(textTertiary, other.textTertiary, t)!,
      success: Color.lerp(success, other.success, t)!,
      successContainer: Color.lerp(successContainer, other.successContainer, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      warningContainer: Color.lerp(warningContainer, other.warningContainer, t)!,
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
