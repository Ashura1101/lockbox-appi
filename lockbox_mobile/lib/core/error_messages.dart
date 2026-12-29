import 'dart:async';
import 'dart:io';
import 'package:http/http.dart' as http;
import '../services/android_device_identity_service.dart';
import '../services/api_service.dart';
import '../services/e2ee_api_service.dart';
import '../services/e2ee_client_service.dart';
import '../services/e2ee_local_vault_service.dart';
import '../services/legacy_migration_service.dart';

String mensajeDeError(Object e, {String accion = 'completar la operación'}) {
  if (e is ApiException) return e.message;
  if (e is E2EEApiException) {
    if (e.code == 'DEVICE_REVOKED' || e.statusCode == 403) {
      return 'Este dispositivo fue revocado o no tiene permiso para acceder a la bóveda.';
    }
    if (e.code == 'USERNAME_ALREADY_EXISTS' || e.statusCode == 409) {
      return 'El nombre de usuario ya está registrado.';
    }
    if (e.statusCode == 401) {
      return 'Usuario, contraseña maestra o firma criptográfica incorrectos.';
    }
    return e.message;
  }
  if (e is E2EEClientException) return e.message;
  if (e is MigrationException) return e.message;
  if (e is AuthenticationFailedException) {
    return 'Contraseña maestra incorrecta. No se pudo desbloquear la bóveda.';
  }
  if (e is VaultLockedException) {
    return 'La bóveda está bloqueada. Desbloquéala con tu contraseña maestra.';
  }
  if (e is VaultException) {
    return 'No se pudo acceder a la bóveda local de forma segura.';
  }
  if (e is DeviceIdentityException) {
    return 'Error al acceder a la identidad segura del dispositivo.';
  }
  if (e is SocketException || e is http.ClientException) {
    return 'No se pudo conectar con el puente local de sincronización al intentar $accion. Lockbox funciona sin internet con tu bóveda local.';
  }
  if (e is TimeoutException) {
    return 'El servidor tardó demasiado en responder al intentar $accion. Inténtalo de nuevo.';
  }
  if (e is FormatException) {
    return 'El servidor respondió de forma inesperada al intentar $accion. Inténtalo de nuevo en unos segundos.';
  }
  return 'Ocurrió un error inesperado al intentar $accion. Inténtalo de nuevo.';
}
