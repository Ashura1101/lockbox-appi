import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Observa el ciclo de vida de la app y dispara un auto-lock de la bóveda
/// cuando el usuario regresa después de haber estado en background más de
/// [lockThreshold].
///
/// En móvil usa [mobileLockThreshold] (30 s) y en escritorio usa
/// [desktopLockThreshold] (10 min).
///
/// Esto evita falsos positivos de bloqueo cuando `local_auth` u otro plugin
/// nativo (pickers, share) abren una Activity por encima de Flutter durante
/// unos pocos segundos (estado `inactive`/`paused` breve).
class LockboxLifecycleObserver extends WidgetsBindingObserver {
  /// Callback que se ejecuta para bloquear la bóveda.
  final VoidCallback onLock;

  /// Tiempo mínimo en background para disparar el auto-lock.
  final Duration lockThreshold;

  final DateTime Function() _nowProvider;

  /// Instante en que la app pasó a segundo plano.
  DateTime? _pausedAt;

  /// Umbral de auto-lock en móvil (Android / iOS).
  static const Duration mobileLockThreshold = Duration(seconds: 30);

  /// Umbral de auto-lock en escritorio (Windows / Linux / macOS).
  static const Duration desktopLockThreshold = Duration(minutes: 10);

  /// Devuelve el umbral de auto-lock por defecto según [platform].
  static Duration defaultLockThresholdForPlatform(TargetPlatform platform) {
    switch (platform) {
      case TargetPlatform.windows:
      case TargetPlatform.linux:
      case TargetPlatform.macOS:
        return desktopLockThreshold;
      case TargetPlatform.android:
      case TargetPlatform.iOS:
      case TargetPlatform.fuchsia:
        return mobileLockThreshold;
    }
  }

  LockboxLifecycleObserver({
    required this.onLock,
    Duration? lockThreshold,
    DateTime Function()? nowProvider,
  })  : lockThreshold =
            lockThreshold ?? defaultLockThresholdForPlatform(defaultTargetPlatform),
        _nowProvider = nowProvider ?? DateTime.now;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.inactive:
        // `inactive` se dispara también al abrir prompts nativos (biometría,
        // pickers). Se registra el instante pero NO se bloquea de inmediato
        // para no interrumpir esos flujos.
        _pausedAt ??= _nowProvider();
        break;

      case AppLifecycleState.resumed:
        if (_pausedAt != null &&
            _nowProvider().difference(_pausedAt!) > lockThreshold) {
          onLock(); // Vuelve a pedir PIN/huella.
        }
        _pausedAt = null;
        break;

      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
        // `hidden` (Android 13+) y `detached` no requieren acción aquí.
        break;
    }
  }
}
