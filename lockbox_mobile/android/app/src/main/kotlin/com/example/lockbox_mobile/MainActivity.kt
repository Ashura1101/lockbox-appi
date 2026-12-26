package com.example.lockbox_mobile

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.nio.charset.StandardCharsets

class MainActivity : FlutterFragmentActivity() {
    companion object {
        private const val CHANNEL_NAME = "com.lockbox.personal/backup_saf"
        private const val REQUEST_CODE_CREATE_BACKUP = 4101
        private const val REQUEST_CODE_OPEN_BACKUP = 4102
        private const val MAX_BACKUP_BYTES = 25 * 1024 * 1024 // 25 MB
    }

    private var pendingSaveResult: MethodChannel.Result? = null
    private var pendingSaveContent: String? = null
    private var pendingOpenResult: MethodChannel.Result? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Bloquea capturas de pantalla y grabación de la app (FLAG_SECURE).
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NAME)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "saveBackupFile" -> {
                        if (pendingSaveResult != null || pendingOpenResult != null) {
                            result.error("PICKER_BUSY", "Ya hay un selector de archivos abierto.", null)
                            return@setMethodCallHandler
                        }
                        val fileName = call.argument<String>("fileName") ?: "lockbox_respaldo.lockbox"
                        val content = call.argument<String>("content")
                        if (content == null) {
                            result.error("INVALID_ARGS", "Contenido de respaldo vacío.", null)
                            return@setMethodCallHandler
                        }
                        pendingSaveResult = result
                        pendingSaveContent = content
                        try {
                            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = "application/octet-stream"
                                putExtra(Intent.EXTRA_TITLE, fileName)
                            }
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, REQUEST_CODE_CREATE_BACKUP)
                        } catch (e: Exception) {
                            pendingSaveResult = null
                            pendingSaveContent = null
                            result.error("SAF_ERROR", "No se pudo abrir el selector para guardar: ${e.message}", null)
                        }
                    }

                    "openBackupFile" -> {
                        if (pendingSaveResult != null || pendingOpenResult != null) {
                            result.error("PICKER_BUSY", "Ya hay un selector de archivos abierto.", null)
                            return@setMethodCallHandler
                        }
                        pendingOpenResult = result
                        try {
                            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = "*/*"
                            }
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, REQUEST_CODE_OPEN_BACKUP)
                        } catch (e: Exception) {
                            pendingOpenResult = null
                            result.error("SAF_ERROR", "No se pudo abrir el selector de archivos: ${e.message}", null)
                        }
                    }

                    else -> result.notImplemented()
                }
            }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        when (requestCode) {
            REQUEST_CODE_CREATE_BACKUP -> {
                val result = pendingSaveResult
                val content = pendingSaveContent
                pendingSaveResult = null
                pendingSaveContent = null
                if (result == null) return

                val uri: Uri? = data?.data
                if (resultCode != Activity.RESULT_OK || uri == null || content == null) {
                    result.success(false)
                    return
                }

                try {
                    val outStream = contentResolver.openOutputStream(uri, "wt")
                        ?: throw IllegalStateException("No se pudo abrir el destino seleccionado.")
                    outStream.use { stream ->
                        stream.write(content.toByteArray(StandardCharsets.UTF_8))
                        stream.flush()
                    }
                    result.success(true)
                } catch (e: Exception) {
                    result.error("WRITE_ERROR", "Error al guardar el respaldo: ${e.message}", null)
                }
            }

            REQUEST_CODE_OPEN_BACKUP -> {
                val result = pendingOpenResult
                pendingOpenResult = null
                if (result == null) return

                val uri: Uri? = data?.data
                if (resultCode != Activity.RESULT_OK || uri == null) {
                    result.success(null)
                    return
                }

                try {
                    val inStream = contentResolver.openInputStream(uri)
                        ?: throw IllegalStateException("No se pudo leer el archivo seleccionado.")
                    val text = inStream.use { stream ->
                        val buffer = ByteArrayOutputStream()
                        val chunk = ByteArray(8192)
                        var total = 0
                        while (true) {
                            val read = stream.read(chunk)
                            if (read <= 0) break
                            total += read
                            if (total > MAX_BACKUP_BYTES) {
                                throw IllegalArgumentException("El archivo supera el límite máximo permitido de 25 MB.")
                            }
                            buffer.write(chunk, 0, read)
                        }
                        buffer.toString(StandardCharsets.UTF_8.name())
                    }
                    result.success(text)
                } catch (e: Exception) {
                    result.error("READ_ERROR", "Error al leer el respaldo: ${e.message}", null)
                }
            }
        }
    }
}
