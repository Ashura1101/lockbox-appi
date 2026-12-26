import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';

/// Resultado tipado de autenticación biométrica para diagnósticos precisos en Android / HyperOS.
enum BiometricAuthResult {
  authenticated,
  notEnrolled,
  passcodeNotSet,
  notAvailable,
  lockedOut,
  canceledOrFailed,
}

/// Convierte un [BiometricAuthResult] en un mensaje claro en español para el usuario.
String biometricResultMessage(BiometricAuthResult result) {
  switch (result) {
    case BiometricAuthResult.authenticated:
      return 'Autenticación biométrica exitosa.';
    case BiometricAuthResult.notEnrolled:
      return 'No tienes ninguna huella registrada en los Ajustes de Android de tu teléfono. Regístrala en Ajustes → Huellas dactilares y vuelve a activarla.';
    case BiometricAuthResult.passcodeNotSet:
      return 'Configura un PIN, patrón o contraseña de bloqueo en Android antes de usar biometría.';
    case BiometricAuthResult.notAvailable:
      return 'La autenticación biométrica no está disponible en este dispositivo.';
    case BiometricAuthResult.lockedOut:
      return 'El sensor biométrico está bloqueado temporalmente por demasiados intentos. Usa tu contraseña maestra o inténtalo más tarde.';
    case BiometricAuthResult.canceledOrFailed:
      return 'Autenticación biométrica cancelada o no reconocida.';
  }
}

/// Gestiona la autenticación biométrica (huella dactilar / Face ID) con diagnóstico explícito.
class BiometricService {
  final LocalAuthentication _auth = LocalAuthentication();

  /// Indica si el dispositivo soporta hardware biométrico.
  Future<bool> isBiometricAvailable() async {
    if (kIsWeb) return false;
    try {
      final canCheck = await _auth.canCheckBiometrics;
      final isSupported = await _auth.isDeviceSupported();
      return canCheck && isSupported;
    } catch (_) {
      return false;
    }
  }

  /// Retorna los tipos de biometría enrolados en el sistema operativo.
  Future<List<BiometricType>> getAvailableBiometrics() async {
    if (kIsWeb) return const [];
    try {
      return await _auth.getAvailableBiometrics();
    } catch (_) {
      return const [];
    }
  }

  /// Verifica si el hardware soporta biometría Y el usuario tiene al menos una
  /// huella o biometría enrolada en los Ajustes del teléfono.
  Future<bool> hasEnrolledBiometrics() async {
    if (!await isBiometricAvailable()) return false;
    final enrolled = await getAvailableBiometrics();
    return enrolled.isNotEmpty;
  }

  /// Solicita autenticación biométrica retornando el motivo exacto ante cualquier fallo
  /// (incluyendo códigos `PlatformException` de `local_auth` en Android 16 / HyperOS).
  Future<BiometricAuthResult> authenticateWithResult({
    String reason = 'Desbloquea Lockbox con tu huella o rostro',
  }) async {
    if (kIsWeb) return BiometricAuthResult.notAvailable;
    try {
      final supported = await _auth.isDeviceSupported();
      final canCheck = await _auth.canCheckBiometrics;
      if (!supported || !canCheck) {
        return BiometricAuthResult.notAvailable;
      }
      final enrolled = await _auth.getAvailableBiometrics();
      if (enrolled.isEmpty) {
        return BiometricAuthResult.notEnrolled;
      }

      final authenticated = await _auth.authenticate(
        localizedReason: reason,
        options: const AuthenticationOptions(
          biometricOnly: true,
          stickyAuth: true,
        ),
      );
      return authenticated
          ? BiometricAuthResult.authenticated
          : BiometricAuthResult.canceledOrFailed;
    } on PlatformException catch (e) {
      return mapPlatformExceptionCode(e.code);
    } catch (_) {
      return BiometricAuthResult.canceledOrFailed;
    }
  }

  /// Mapea códigos `PlatformException.code` de `local_auth` a [BiometricAuthResult].
  static BiometricAuthResult mapPlatformExceptionCode(String code) {
    final normalized = code.trim().toLowerCase().replaceAll('_', '');
    switch (normalized) {
      case 'notenrolled':
        return BiometricAuthResult.notEnrolled;
      case 'passcodenotset':
        return BiometricAuthResult.passcodeNotSet;
      case 'notavailable':
      case 'otheroperatingsystem':
        return BiometricAuthResult.notAvailable;
      case 'lockedout':
      case 'permanentlylockedout':
        return BiometricAuthResult.lockedOut;
      default:
        return BiometricAuthResult.canceledOrFailed;
    }
  }

  /// Compatibilidad booleana: retorna `true` solo si la biometría fue autenticada.
  Future<bool> authenticate({
    String reason = 'Desbloquea Lockbox con tu huella o rostro',
  }) async {
    final result = await authenticateWithResult(reason: reason);
    return result == BiometricAuthResult.authenticated;
  }
}
