/// LOCKBOX E2EE API CLIENT (DART / FLUTTER)
/// Cliente HTTP alineado 1:1 con los contratos reales del backend Flask E2EE v2:
/// - POST /api/v2/auth/register/challenge
/// - POST /api/v2/auth/register
/// - POST /api/v2/auth/challenge
/// - POST /api/v2/auth/login
/// - POST /api/v2/auth/refresh
/// - POST /api/v2/auth/recover/challenge
/// - POST /api/v2/auth/recover
/// - GET  /api/v2/vault/metadata
/// - GET  /api/v2/devices
/// - POST /api/v2/devices/enroll
/// - POST /api/v2/devices/<device_id>/revoke
/// - GET  /api/v2/sync/pull?after_seq=X&limit=Y
/// - POST /api/v2/sync/push
/// - GET  /api/v2/migrate/status
/// - POST /api/v2/migrate/export
/// - POST /api/v2/migrate/initialize
/// - POST /api/v2/migrate/verify-and-activate
/// - POST /api/login (solo detección/migración legada)
library e2ee_api_service;

import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;

class E2EEApiException implements Exception {
  final int statusCode;
  final String message;
  final String? code;
  final dynamic details;

  E2EEApiException(this.statusCode, this.message, {this.code, this.details});

  @override
  String toString() => 'E2EEApiException($statusCode${code != null ? '/$code' : ''}): $message';
}

class E2EEApiService {
  static const Duration defaultTimeout = Duration(seconds: 8);

  /// Marcador seguro de sesión local offline (jamás se envía como header Authorization Bearer).
  static const String offlineSessionMarker = '__offline_e2ee_session__';

  static bool isOfflineMarker(String? token) => token == offlineSessionMarker;

  /// Normaliza y valida estrictamente que la URL del puente PC apunte SOLO a una
  /// red local privada o loopback (`localhost`, `127.x.x.x`, `10.x.x.x`, `192.168.x.x`,
  /// `172.16.x.x`-`172.31.x.x`). Bloquea cualquier dominio o IP pública en Internet.
  static String normalizeAndValidateLocalBridgeUrl(String rawInput) {
    var trimmed = rawInput.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Ingresa la dirección IP o URL de tu PC.');
    }
    if (!trimmed.contains('://')) {
      trimmed = 'http://$trimmed';
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) {
      throw const FormatException('Dirección no válida. Ejemplo: 192.168.1.45:5000');
    }
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      throw const FormatException('Solo se permite HTTP/HTTPS en tu red local.');
    }

    final host = uri.host.trim().toLowerCase();
    if (!_isPrivateOrLoopbackHost(host)) {
      throw const FormatException(
        'Por seguridad, Lockbox solo permite conectarse a tu PC en red local '
        '(127.0.0.1, 192.168.x.x, 10.x.x.x o 172.16-31.x.x).',
      );
    }

    final port = uri.hasPort ? uri.port : 5000;
    if (port < 1 || port > 65535) {
      throw const FormatException('Puerto inválido (debe estar entre 1 y 65535).');
    }
    return '${uri.scheme}://$host:$port';
  }

  static bool _isPrivateOrLoopbackHost(String host) {
    if (host == 'localhost' || host == '127.0.0.1') return true;
    final parts = host.split('.');
    if (parts.length != 4) return false;
    final octets = <int>[];
    for (final p in parts) {
      final v = int.tryParse(p);
      if (v == null || v < 0 || v > 255) return false;
      octets.add(v);
    }
    if (octets[0] == 127) return true;
    if (octets[0] == 10) return true;
    if (octets[0] == 192 && octets[1] == 168) return true;
    if (octets[0] == 172 && octets[1] >= 16 && octets[1] <= 31) return true;
    return false;
  }

  /// Comprueba rápidamente si el puente local de Lockbox PC está escuchando.
  Future<bool> checkBridgeHealth({
    String? overrideBaseUrl,
    Duration timeout = const Duration(seconds: 3),
  }) async {
    try {
      final base = (overrideBaseUrl ?? _baseUrl).replaceAll(RegExp(r'/+$'), '');
      final uri = Uri.parse('$base/api/v2/health');
      final res = await _client.get(uri).timeout(timeout);
      if (res.statusCode != 200) return false;
      final data = _parseJson(res);
      return data['status'] == 'ok';
    } catch (_) {
      return false;
    }
  }

  String _baseUrl;
  final http.Client _client;
  final Duration _timeout;
  String? _accessToken;
  String? _refreshToken;
  String? _refreshChallenge;

  final Future<void> Function()? onSessionExpired;
  final Future<void> Function(
    String newAccess,
    String newRefresh,
    String? newRefreshChallenge,
  )? onTokensRefreshed;

  /// Callback criptográfico que firma el mensaje canónico de refresh PoP:
  /// `LOCKBOX_DEVICE_REFRESH_V2:{token_jti}:{refresh_challenge}:{device_id}`
  Future<String> Function(String refreshToken, String refreshChallenge)? signRefreshCallback;

  E2EEApiService({
    String? baseUrl,
    http.Client? client,
    Duration? timeout,
    this.onSessionExpired,
    this.onTokensRefreshed,
    this.signRefreshCallback,
  })  : _baseUrl = (baseUrl ?? 'http://127.0.0.1:5000').replaceAll(RegExp(r'/+$'), ''),
        _client = client ?? http.Client(),
        _timeout = timeout ?? defaultTimeout;

  String get baseUrl => _baseUrl;
  void setBaseUrl(String url) {
    _baseUrl = url.replaceAll(RegExp(r'/+$'), '');
  }

  void setTokens({
    String? accessToken,
    String? refreshToken,
    String? refreshChallenge,
  }) {
    if (accessToken != null) {
      _accessToken = isOfflineMarker(accessToken) ? null : accessToken;
    }
    if (refreshToken != null) _refreshToken = refreshToken;
    if (refreshChallenge != null) _refreshChallenge = refreshChallenge;
  }

  void clearTokens() {
    _accessToken = null;
    _refreshToken = null;
    _refreshChallenge = null;
  }

  String? get accessToken => _accessToken;
  String? get refreshToken => _refreshToken;
  String? get refreshChallenge => _refreshChallenge;

  Map<String, String> _headers({String? token}) {
    final effective = token ?? _accessToken;
    final hasValidToken =
        effective != null && effective.isNotEmpty && !isOfflineMarker(effective);
    return {
      'Content-Type': 'application/json',
      if (hasValidToken) 'Authorization': 'Bearer $effective',
    };
  }

  Future<Map<String, dynamic>> _post(
    String path, {
    Map<String, dynamic>? body,
    String? token,
    bool retryAuth = true,
  }) async {
    final uri = Uri.parse('$_baseUrl$path');
    final res = await _client
        .post(
          uri,
          headers: _headers(token: token),
          body: json.encode(body ?? {}),
        )
        .timeout(_timeout);

    if (res.statusCode == 401 &&
        retryAuth &&
        _refreshToken != null &&
        _refreshChallenge != null &&
        signRefreshCallback != null &&
        token == null) {
      final renewed = await tryRefreshSession();
      if (renewed) {
        return _post(path, body: body, retryAuth: false);
      } else {
        if (onSessionExpired != null) await onSessionExpired!();
      }
    }

    final data = _parseJson(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw E2EEApiException(
        res.statusCode,
        data['error']?.toString() ?? 'Error en petición HTTP ${res.statusCode}',
        code: data['code']?.toString(),
        details: data,
      );
    }
    return data;
  }

  Future<Map<String, dynamic>> _get(
    String path, {
    Map<String, String>? queryParams,
    String? token,
    bool retryAuth = true,
  }) async {
    final baseUri = Uri.parse('$_baseUrl$path');
    final uri = queryParams != null ? baseUri.replace(queryParameters: queryParams) : baseUri;
    final res = await _client
        .get(
          uri,
          headers: _headers(token: token),
        )
        .timeout(_timeout);

    if (res.statusCode == 401 &&
        retryAuth &&
        _refreshToken != null &&
        _refreshChallenge != null &&
        signRefreshCallback != null &&
        token == null) {
      final renewed = await tryRefreshSession();
      if (renewed) {
        return _get(path, queryParams: queryParams, retryAuth: false);
      } else {
        if (onSessionExpired != null) await onSessionExpired!();
      }
    }

    final data = _parseJson(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw E2EEApiException(
        res.statusCode,
        data['error']?.toString() ?? 'Error en petición HTTP ${res.statusCode}',
        code: data['code']?.toString(),
        details: data,
      );
    }
    return data;
  }

  /// Renueva la sesión usando el Refresh Token rotativo + prueba de posesión Ed25519 del dispositivo.
  Future<bool> tryRefreshSession() async {
    if (_refreshToken == null || _refreshChallenge == null || signRefreshCallback == null) {
      return false;
    }
    try {
      final deviceSignature = await signRefreshCallback!(_refreshToken!, _refreshChallenge!);
      final uri = Uri.parse('$_baseUrl/api/v2/auth/refresh');
      final res = await _client
          .post(
            uri,
            headers: {'Content-Type': 'application/json'},
            body: json.encode({
              'refresh_token': _refreshToken,
              'device_signature': deviceSignature,
            }),
          )
          .timeout(_timeout);
      if (res.statusCode == 200) {
        final data = json.decode(res.body) as Map<String, dynamic>;
        final newAcc = data['access_token'] as String;
        final newRef = data['refresh_token'] as String;
        final newCh = data['refresh_challenge'] as String?;
        setTokens(accessToken: newAcc, refreshToken: newRef, refreshChallenge: newCh);
        if (onTokensRefreshed != null) {
          await onTokensRefreshed!(newAcc, newRef, newCh);
        }
        return true;
      }
    } catch (_) {}
    return false;
  }

  Map<String, dynamic> _parseJson(http.Response res) {
    if (res.body.isEmpty) return {};
    try {
      final decoded = json.decode(res.body);
      if (decoded is Map<String, dynamic>) return decoded;
      return {'data': decoded};
    } catch (_) {
      return {'raw': res.body};
    }
  }

  // ========================================================================
  // 1. REGISTRO E2EE
  // ========================================================================

  Future<Map<String, dynamic>> requestRegisterChallenge(String username) async {
    return await _post(
      '/api/v2/auth/register/challenge',
      body: {'username': username.trim().toLowerCase()},
      retryAuth: false,
    );
  }

  Future<Map<String, dynamic>> register({
    required String username,
    required String challengeId,
    required String saltHex,
    required Map<String, dynamic> kdfParams,
    required String accountPubKeyHex,
    required String wrappedVekMasterJson,
    required String wrappedVekRecoveryJson,
    String? recoveryPubKeyHex,
    String? usuarioId,
    required String deviceId,
    required String deviceName,
    required String platform,
    required String devicePubKeyHex,
    required String accountSignatureHex,
    required String deviceSignatureHex,
  }) async {
    final body = <String, dynamic>{
      'username': username.trim().toLowerCase(),
      'challenge_id': challengeId,
      'salt': saltHex,
      'kdf_params': kdfParams,
      'account_pub_key': accountPubKeyHex,
      'wrapped_vek_master': wrappedVekMasterJson,
      'wrapped_vek_recovery': wrappedVekRecoveryJson,
      'device_id': deviceId,
      'device_name': deviceName,
      'platform': platform,
      'device_pub_key': devicePubKeyHex,
      'account_signature': accountSignatureHex,
      'device_signature': deviceSignatureHex,
    };
    if (recoveryPubKeyHex != null && recoveryPubKeyHex.isNotEmpty) {
      body['recovery_pub_key'] = recoveryPubKeyHex;
    }
    if (usuarioId != null && usuarioId.isNotEmpty) {
      body['usuario_id'] = usuarioId;
    }
    final res = await _post(
      '/api/v2/auth/register',
      body: body,
      retryAuth: false,
    );

    if (res.containsKey('access_token')) {
      setTokens(
        accessToken: res['access_token'] as String,
        refreshToken: res['refresh_token'] as String?,
        refreshChallenge: res['refresh_challenge'] as String?,
      );
    }
    return res;
  }

  // ========================================================================
  // 2. LOGIN E2EE (CHALLENGE-RESPONSE ED25519)
  // ========================================================================

  Future<Map<String, dynamic>> requestAuthChallenge(String username) async {
    return await _post(
      '/api/v2/auth/challenge',
      body: {'username': username.trim().toLowerCase()},
      retryAuth: false,
    );
  }

  Future<Map<String, dynamic>> login({
    required String username,
    required String challengeId,
    required String deviceId,
    required String deviceName,
    required String platform,
    required String devicePubKeyHex,
    required String accountSignatureHex,
    required String deviceSignatureHex,
  }) async {
    final res = await _post(
      '/api/v2/auth/login',
      body: {
        'username': username.trim().toLowerCase(),
        'challenge_id': challengeId,
        'device_id': deviceId,
        'device_name': deviceName,
        'platform': platform,
        'device_pub_key': devicePubKeyHex,
        'account_signature': accountSignatureHex,
        'device_signature': deviceSignatureHex,
      },
      retryAuth: false,
    );

    if (res.containsKey('access_token')) {
      setTokens(
        accessToken: res['access_token'] as String,
        refreshToken: res['refresh_token'] as String?,
        refreshChallenge: res['refresh_challenge'] as String?,
      );
    }
    return res;
  }

  // ========================================================================
  // 3. METADATOS DE BÓVEDA
  // ========================================================================

  Future<Map<String, dynamic>> getVaultMetadata({String? token}) async {
    return await _get('/api/v2/vault/metadata', token: token);
  }

  Future<Map<String, dynamic>?> getEncryptedCustomCategories() async {
    final res = await _get('/api/v2/vault/custom-categories');
    final raw = res['encrypted_custom_categories'];
    if (raw is Map<String, dynamic>) return raw;
    return null;
  }

  Future<void> putEncryptedCustomCategories({
    required String nonce,
    required String ciphertext,
  }) async {
    await _client
        .put(
          Uri.parse('$_baseUrl/api/v2/vault/custom-categories'),
          headers: _headers(),
          body: json.encode({'nonce': nonce, 'ciphertext': ciphertext}),
        )
        .timeout(_timeout)
        .then((res) {
          if (res.statusCode < 200 || res.statusCode >= 300) {
            final data = _parseJson(res);
            throw E2EEApiException(
              res.statusCode,
              data['error']?.toString() ?? 'Error guardando categorías cifradas',
              code: data['code']?.toString(),
              details: data,
            );
          }
        });
  }

  // ========================================================================
  // 4. RECUPERACIÓN DE CUENTA E2EE
  // ========================================================================

  Future<Map<String, dynamic>> requestRecoverChallenge(String username) async {
    return await _post(
      '/api/v2/auth/recover/challenge',
      body: {'username': username.trim().toLowerCase()},
      retryAuth: false,
    );
  }

  Future<Map<String, dynamic>> recoverAccount({
    required String username,
    required String challengeId,
    required String newAccountPubKeyHex,
    required String newSaltHex,
    required Map<String, dynamic> newKdfParams,
    required String newWrappedVekMasterJson,
    required String recoverySignatureHex,
  }) async {
    return await _post(
      '/api/v2/auth/recover',
      body: {
        'username': username.trim().toLowerCase(),
        'challenge_id': challengeId,
        'new_account_pub_key': newAccountPubKeyHex,
        'new_salt': newSaltHex,
        'new_kdf_params': newKdfParams,
        'new_wrapped_vek_master': newWrappedVekMasterJson,
        'recovery_signature': recoverySignatureHex,
      },
      retryAuth: false,
    );
  }

  // ========================================================================
  // 5. DISPOSITIVOS (LISTA, ENROLAMIENTO, REVOCACIÓN)
  // ========================================================================

  Future<Map<String, dynamic>> listDevices() async {
    return await _get('/api/v2/devices');
  }

  Future<Map<String, dynamic>> enrollDevice({
    required String username,
    required String challengeId,
    required String deviceId,
    required String deviceName,
    required String platform,
    required String devicePubKeyHex,
    required String accountSignatureHex,
    required String deviceSignatureHex,
  }) async {
    final res = await _post(
      '/api/v2/devices/enroll',
      body: {
        'username': username.trim().toLowerCase(),
        'challenge_id': challengeId,
        'device_id': deviceId,
        'device_name': deviceName,
        'platform': platform,
        'device_pub_key': devicePubKeyHex,
        'account_signature': accountSignatureHex,
        'device_signature': deviceSignatureHex,
      },
      retryAuth: false,
    );

    if (res.containsKey('access_token')) {
      setTokens(
        accessToken: res['access_token'] as String,
        refreshToken: res['refresh_token'] as String?,
        refreshChallenge: res['refresh_challenge'] as String?,
      );
    }
    return res;
  }

  Future<Map<String, dynamic>> revokeDevice(String deviceId) async {
    return await _post('/api/v2/devices/$deviceId/revoke');
  }

  // ========================================================================
  // 6. SINCRONIZACIÓN TRANSACCIONAL PUSH / PULL
  // ========================================================================

  Future<Map<String, dynamic>> syncPull({int afterSeq = 0, int limit = 100}) async {
    return await _get(
      '/api/v2/sync/pull',
      queryParams: {
        'after_seq': afterSeq.toString(),
        'limit': limit.toString(),
      },
    );
  }

  Future<Map<String, dynamic>> syncPush(List<Map<String, dynamic>> mutations) async {
    return await _post(
      '/api/v2/sync/push',
      body: {'mutations': mutations},
    );
  }

  // ========================================================================
  // 7. MIGRACIÓN DE CUENTAS LEGADAS
  // ========================================================================

  Future<Map<String, dynamic>> loginLegacy({
    required String username,
    required String masterPassword,
  }) async {
    return await _post(
      '/api/login',
      body: {
        'username': username.trim().toLowerCase(),
        'master_password': masterPassword,
      },
      retryAuth: false,
    );
  }

  Future<Map<String, dynamic>> getMigrationStatus(String token) async {
    return await _get(
      '/api/v2/migrate/status',
      token: token,
      retryAuth: false,
    );
  }

  Future<Map<String, dynamic>> exportLegacy(String legacyToken) async {
    return await _post(
      '/api/v2/migrate/export',
      token: legacyToken,
      retryAuth: false,
    );
  }

  Future<Map<String, dynamic>> initializeMigration({
    required String legacyToken,
    required Map<String, dynamic> initPayload,
  }) async {
    final res = await _post(
      '/api/v2/migrate/initialize',
      body: initPayload,
      token: legacyToken,
      retryAuth: false,
    );
    if (res.containsKey('access_token')) {
      setTokens(
        accessToken: res['access_token'] as String,
        refreshToken: res['refresh_token'] as String?,
        refreshChallenge: res['refresh_challenge'] as String?,
      );
    }
    return res;
  }

  Future<Map<String, dynamic>> verifyAndActivateMigration({
    required String e2eeToken,
    required int expectedCount,
    required String manifestHash,
  }) async {
    return await _post(
      '/api/v2/migrate/verify-and-activate',
      body: {
        'expected_count': expectedCount,
        'manifest_hash': manifestHash,
      },
      token: e2eeToken,
      retryAuth: false,
    );
  }

  void dispose() {
    _client.close();
  }
}
