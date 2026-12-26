import 'package:flutter/material.dart';

import 'app_colors.dart';
import 'app_tokens.dart';

/// Transición fluida Fade + ligero desplazamiento vertical para rutas Material 3.
class _LockboxPageTransitionsBuilder extends PageTransitionsBuilder {
  const _LockboxPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final curved = CurvedAnimation(
      parent: animation,
      curve: AppMotion.curveOut,
      reverseCurve: AppMotion.curveInOut,
    );
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.025),
          end: Offset.zero,
        ).animate(curved),
        child: child,
      ),
    );
  }
}

/// Sistema de temas Material 3 centralizado para Lockbox ("Nordic Air").
abstract final class LockboxTheme {
  static ThemeData dark() => _build(
        brightness: Brightness.dark,
        colors: LockboxColors.dark,
      );

  static ThemeData light() => _build(
        brightness: Brightness.light,
        colors: LockboxColors.light,
      );

  static ThemeData _build({
    required Brightness brightness,
    required LockboxColors colors,
  }) {
    final isDark = brightness == Brightness.dark;

    final colorScheme = ColorScheme(
      brightness: brightness,
      primary: colors.brandPrimary,
      onPrimary: colors.onBrandPrimary,
      primaryContainer: colors.brandContainer,
      onPrimaryContainer: colors.onBrandContainer,
      secondary: colors.accentSecondary,
      onSecondary: isDark ? colors.background : Colors.white,
      secondaryContainer: colors.successContainer,
      onSecondaryContainer: colors.textPrimary,
      tertiary: colors.warning,
      onTertiary: isDark ? colors.background : Colors.white,
      tertiaryContainer: colors.warningContainer,
      onTertiaryContainer: colors.textPrimary,
      error: colors.danger,
      onError: colors.onDanger,
      errorContainer: colors.dangerContainer,
      onErrorContainer: colors.textPrimary,
      surface: colors.surfaceCard,
      onSurface: colors.textPrimary,
      onSurfaceVariant: colors.textSecondary,
      outline: colors.borderSubtle,
      outlineVariant: colors.borderSubtle.withValues(alpha: 0.55),
      surfaceContainerLowest: colors.background,
      surfaceContainerLow: colors.surfaceSubtle,
      surfaceContainer: colors.surfaceCard,
      surfaceContainerHigh: colors.surfaceElevated,
      surfaceContainerHighest: colors.surfaceElevated,
    );

    final baseText = (isDark ? ThemeData.dark() : ThemeData.light())
        .textTheme
        .apply(
          fontFamily: AppTypography.sansFamily,
          bodyColor: colors.textPrimary,
          displayColor: colors.textPrimary,
        );

    final textTheme = baseText.copyWith(
      headlineMedium: baseText.headlineMedium?.copyWith(
        fontFamily: AppTypography.sansFamily,
        color: colors.textPrimary,
        fontSize: 28,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.6,
        height: 1.18,
      ),
      headlineSmall: baseText.headlineSmall?.copyWith(
        fontFamily: AppTypography.sansFamily,
        color: colors.textPrimary,
        fontSize: 22,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.35,
        height: 1.24,
      ),
      titleLarge: baseText.titleLarge?.copyWith(
        fontFamily: AppTypography.sansFamily,
        color: colors.textPrimary,
        fontSize: 20,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.25,
        height: 1.25,
      ),
      titleMedium: baseText.titleMedium?.copyWith(
        fontFamily: AppTypography.sansFamily,
        color: colors.textPrimary,
        fontSize: 16,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.1,
        height: 1.3,
      ),
      titleSmall: baseText.titleSmall?.copyWith(
        fontFamily: AppTypography.sansFamily,
        color: colors.textSecondary,
        fontSize: 14,
        fontWeight: FontWeight.w600,
        height: 1.3,
      ),
      bodyLarge: baseText.bodyLarge?.copyWith(
        fontFamily: AppTypography.sansFamily,
        color: colors.textPrimary,
        fontSize: 15.5,
        height: 1.45,
      ),
      bodyMedium: baseText.bodyMedium?.copyWith(
        fontFamily: AppTypography.sansFamily,
        color: colors.textPrimary,
        fontSize: 14,
        height: 1.45,
      ),
      bodySmall: baseText.bodySmall?.copyWith(
        fontFamily: AppTypography.sansFamily,
        color: colors.textSecondary,
        fontSize: 12.5,
        height: 1.4,
      ),
      labelLarge: baseText.labelLarge?.copyWith(
        fontFamily: AppTypography.sansFamily,
        fontSize: 14,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.1,
      ),
      labelMedium: baseText.labelMedium?.copyWith(
        fontFamily: AppTypography.sansFamily,
        color: colors.textSecondary,
        fontSize: 12,
        fontWeight: FontWeight.w600,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
      labelSmall: baseText.labelSmall?.copyWith(
        fontFamily: AppTypography.sansFamily,
        color: colors.textTertiary,
        fontSize: 11,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.9,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );

    OutlineInputBorder inputBorder(Color color, {double width = 1}) {
      return OutlineInputBorder(
        borderRadius: AppRadius.mdAll,
        borderSide: BorderSide(color: color, width: width),
      );
    }

    final restingBorderColor =
        colors.borderSubtle.withValues(alpha: isDark ? 0.55 : 0.78);

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      fontFamily: AppTypography.sansFamily,
      colorScheme: colorScheme,
      textTheme: textTheme,
      scaffoldBackgroundColor: colors.background,
      materialTapTargetSize: MaterialTapTargetSize.padded,
      visualDensity: VisualDensity.standard,
      extensions: [colors],
      dividerTheme: DividerThemeData(
        color: colors.borderSubtle.withValues(alpha: 0.6),
        thickness: 0.8,
        space: 1,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: colors.background,
        foregroundColor: colors.textPrimary,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: textTheme.titleLarge,
        iconTheme: IconThemeData(color: colors.textPrimary),
      ),
      cardTheme: CardThemeData(
        color: colors.surfaceCard,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.lgAll,
          side: BorderSide(color: restingBorderColor, width: 0.9),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colors.surfaceElevated,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: 15,
        ),
        labelStyle: TextStyle(color: colors.textSecondary),
        floatingLabelStyle: TextStyle(
          color: colors.brandPrimary,
          fontWeight: FontWeight.w600,
        ),
        hintStyle: TextStyle(color: colors.textTertiary),
        prefixIconColor: colors.textSecondary,
        suffixIconColor: colors.textSecondary,
        border: inputBorder(restingBorderColor),
        enabledBorder: inputBorder(restingBorderColor),
        focusedBorder: inputBorder(colors.borderFocused, width: 1.6),
        errorBorder: inputBorder(colors.danger),
        focusedErrorBorder: inputBorder(colors.danger, width: 1.6),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(
            AppSizes.minTouchTarget,
            AppSizes.buttonHeight,
          ),
          backgroundColor: colors.brandPrimary,
          foregroundColor: colors.onBrandPrimary,
          disabledBackgroundColor: colors.surfaceElevated,
          disabledForegroundColor: colors.textTertiary,
          shape: const RoundedRectangleBorder(borderRadius: AppRadius.mdAll),
          textStyle: const TextStyle(
            fontFamily: AppTypography.sansFamily,
            fontSize: 15,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.1,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(
            AppSizes.minTouchTarget,
            AppSizes.minTouchTarget,
          ),
          foregroundColor: colors.textPrimary,
          side: BorderSide(color: colors.borderSubtle),
          shape: const RoundedRectangleBorder(borderRadius: AppRadius.mdAll),
          textStyle: const TextStyle(
            fontFamily: AppTypography.sansFamily,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: const Size(
            AppSizes.minTouchTarget,
            AppSizes.minTouchTarget,
          ),
          foregroundColor: colors.brandPrimary,
          shape: const RoundedRectangleBorder(borderRadius: AppRadius.smAll),
          textStyle: const TextStyle(
            fontFamily: AppTypography.sansFamily,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: const Size(
            AppSizes.minTouchTarget,
            AppSizes.minTouchTarget,
          ),
          foregroundColor: colors.textSecondary,
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: colors.brandPrimary,
        foregroundColor: colors.onBrandPrimary,
        elevation: isDark ? 2 : 3,
        shape: const RoundedRectangleBorder(
          borderRadius: AppRadius.lgAll,
        ),
      ),
      checkboxTheme: CheckboxThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        side: BorderSide(color: colors.textTertiary, width: 1.5),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return colors.onBrandPrimary;
          }
          return colors.textSecondary;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return colors.brandPrimary;
          }
          return colors.surfaceElevated;
        }),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: colors.surfaceCard,
        selectedColor: colors.brandContainer,
        secondarySelectedColor: colors.brandContainer,
        checkmarkColor: colors.brandPrimary,
        side: BorderSide(color: restingBorderColor),
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.pillAll),
        labelStyle: TextStyle(
          fontFamily: AppTypography.sansFamily,
          color: colors.textSecondary,
          fontSize: 13,
          fontWeight: FontWeight.w500,
        ),
        secondaryLabelStyle: TextStyle(
          fontFamily: AppTypography.sansFamily,
          color: colors.onBrandContainer,
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: colors.surfaceCard,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        dragHandleColor: colors.borderSubtle,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(AppRadius.xxl),
          ),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: colors.surfaceCard,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: textTheme.titleLarge,
        contentTextStyle: textTheme.bodyMedium?.copyWith(
          color: colors.textSecondary,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.xlAll,
          side: BorderSide(color: restingBorderColor),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: colors.surfaceCard,
        surfaceTintColor: Colors.transparent,
        elevation: isDark ? 6 : 8,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.mdAll,
          side: BorderSide(color: restingBorderColor),
        ),
        textStyle: textTheme.bodyMedium,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: colors.surfaceElevated,
        contentTextStyle: textTheme.bodyMedium?.copyWith(fontSize: 13.5),
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.mdAll,
          side: BorderSide(color: restingBorderColor),
        ),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: colors.brandPrimary,
        linearTrackColor: colors.surfaceElevated,
      ),
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: _LockboxPageTransitionsBuilder(),
          TargetPlatform.iOS: _LockboxPageTransitionsBuilder(),
          TargetPlatform.windows: _LockboxPageTransitionsBuilder(),
          TargetPlatform.linux: _LockboxPageTransitionsBuilder(),
          TargetPlatform.macOS: _LockboxPageTransitionsBuilder(),
        },
      ),
    );
  }
}
