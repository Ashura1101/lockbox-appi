import 'package:flutter/material.dart';

/// Controlador visual en memoria para alternar entre tema Oscuro (principal),
/// Claro y Sistema sin modificar la lógica de negocio ni `AuthController`.
class ThemeController extends ValueNotifier<ThemeMode> {
  ThemeController([super.initialMode = ThemeMode.dark]);

  void setThemeMode(ThemeMode mode) {
    if (value == mode) return;
    value = mode;
  }

  /// Alterna directamente entre modo Oscuro y Claro (si estaba en Sistema,
  /// pasa al opuesto del brillo actual).
  void toggleLightDark(Brightness currentBrightness) {
    if (value == ThemeMode.dark ||
        (value == ThemeMode.system && currentBrightness == Brightness.dark)) {
      value = ThemeMode.light;
    } else {
      value = ThemeMode.dark;
    }
  }
}

/// Proveedor opcional del [ThemeController] accesible desde cualquier pantalla.
class LockboxThemeScope extends InheritedNotifier<ThemeController> {
  const LockboxThemeScope({
    super.key,
    required ThemeController controller,
    required super.child,
  }) : super(notifier: controller);

  static ThemeController? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<LockboxThemeScope>()
        ?.notifier;
  }
}
