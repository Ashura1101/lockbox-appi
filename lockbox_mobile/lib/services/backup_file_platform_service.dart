import 'package:flutter/services.dart';

/// Envoltorio del selector nativo Android Storage Access Framework (SAF)
/// para guardar y abrir archivos `.lockbox` en Descargas o memorias USB OTG
/// sin requerir permisos amplios de almacenamiento ni paquetes externos.
class BackupFilePlatformService {
  static const MethodChannel _channel = MethodChannel(
    'com.lockbox.personal/backup_saf',
  );

  final Future<bool> Function(String fileName, String content)? _saveOverride;
  final Future<String?> Function()? _openOverride;

  const BackupFilePlatformService({
    Future<bool> Function(String fileName, String content)? saveOverride,
    Future<String?> Function()? openOverride,
  })  : _saveOverride = saveOverride,
        _openOverride = openOverride;

  /// Abre el selector nativo para guardar [content] con el nombre sugerido [fileName].
  /// Retorna `true` si se guardó correctamente o `false` si el usuario canceló.
  Future<bool> saveBackupFile({
    required String fileName,
    required String content,
  }) async {
    if (_saveOverride != null) {
      return await _saveOverride(fileName, content);
    }
    final saved = await _channel.invokeMethod<bool>('saveBackupFile', {
      'fileName': fileName,
      'content': content,
    });
    return saved == true;
  }

  /// Abre el selector nativo para leer un archivo `.lockbox` existente.
  /// Retorna el texto UTF-8 del archivo o `null` si el usuario canceló.
  Future<String?> openBackupFile() async {
    if (_openOverride != null) {
      return await _openOverride();
    }
    return await _channel.invokeMethod<String>('openBackupFile');
  }
}
