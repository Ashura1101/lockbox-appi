"""
LOCKBOX DESKTOP — NÚCLEO CRIPTOGRÁFICO E2EE (PYTHON)
Compatible 1:1 bit a bit con Lockbox Android (Dart `crypto_e2ee.dart`).

Implementa:
- KDF: Argon2id (RFC 9106) — Perfil A (19456 KiB, 2 iter, p=1, 32 B)
- Subclave KDF: HKDF-SHA256 (RFC 5869)
- Firma asimétrica de autenticación: Ed25519 (RFC 8032)
- Cifrado autenticado: AES-256-GCM
- Serialización canónica JSON con prefijo de longitud y padding a múltiplos de 256 bytes
- Envoltura y desenvoltura de Vault Encryption Key (VEK)
- Cifrado autenticado de categorías personalizadas en `vault_meta`
"""

import json
import os
import struct
from typing import Dict, List, Optional, Tuple

import argon2.low_level as argon2_low
from cryptography.exceptions import InvalidSignature, InvalidTag
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ed25519
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat


class CryptoError(Exception):
    """Excepción base para errores criptográficos de Lockbox."""


class AuthenticationError(CryptoError):
    """Error de autenticación o integridad (GCM tag inválido, firma Ed25519 inválida, AAD alterado)."""


class PaddingError(CryptoError):
    """Error en la extracción o validación del padding o prefijo de longitud."""


class InvalidParameterError(CryptoError):
    """Parámetros no válidos (longitudes de clave, salt o formato)."""


# Perfiles de KDF (RFC 9106)
ARGON2_PROFILE_A = {
    "memory_cost": 19456,  # 19 MiB
    "time_cost": 2,
    "parallelism": 1,
    "hash_len": 32,
}

ARGON2_PROFILE_B = {
    "memory_cost": 32768,  # 32 MiB
    "time_cost": 3,
    "parallelism": 1,
    "hash_len": 32,
}

# Dominios canónicos para HKDF (RFC 5869)
HKDF_INFO_KEK = b"lockbox:v1:kek"
HKDF_INFO_AUTH_ED25519 = b"lockbox:v1:auth-ed25519"
HKDF_INFO_RECOVERY_KEK = b"lockbox:v1:recovery-kek"
HKDF_INFO_RECOVERY_AUTH = b"lockbox:v1:recovery-auth-ed25519"

# Campos canónicos obligatorios de un registro de bóveda
VAULT_RECORD_KEYS = ("categoria", "login_user", "notas", "password", "sitio_web")


# ============================================================================
# 1. DERIVACIÓN INICIAL (Argon2id RFC 9106)
# ============================================================================

def derive_master_secret(
    master_password: str,
    salt: bytes,
    profile: str = "A",
    memory_cost: Optional[int] = None,
    time_cost: Optional[int] = None,
    parallelism: Optional[int] = None,
) -> bytes:
    """
    Deriva el Master Secret (IKM de 32 bytes) a partir de la contraseña maestra y salt de 16 bytes.
    Codificación estricta UTF-8 sin stripping ni transformaciones implícitas.
    """
    if not isinstance(master_password, str):
        raise InvalidParameterError("master_password debe ser una cadena str")
    if not isinstance(salt, (bytes, bytearray)) or len(salt) != 16:
        raise InvalidParameterError("salt debe ser de exactamente 16 bytes")

    if memory_cost is not None and time_cost is not None and parallelism is not None:
        m = int(memory_cost)
        t = int(time_cost)
        p = int(parallelism)
    elif profile == "A":
        m = ARGON2_PROFILE_A["memory_cost"]
        t = ARGON2_PROFILE_A["time_cost"]
        p = ARGON2_PROFILE_A["parallelism"]
    elif profile == "B":
        m = ARGON2_PROFILE_B["memory_cost"]
        t = ARGON2_PROFILE_B["time_cost"]
        p = ARGON2_PROFILE_B["parallelism"]
    else:
        raise InvalidParameterError(f"Perfil de KDF desconocido: {profile}")

    ikm = argon2_low.hash_secret_raw(
        secret=master_password.encode("utf-8"),
        salt=bytes(salt),
        time_cost=t,
        memory_cost=m,
        parallelism=p,
        hash_len=32,
        type=argon2_low.Type.ID,
    )
    return bytes(ikm)


# ============================================================================
# 2. SEPARACIÓN DE SUBCLAVES (HKDF-SHA256 RFC 5869)
# ============================================================================

def hkdf_expand(ikm: bytes, info: bytes, length: int = 32, salt: Optional[bytes] = None) -> bytes:
    """Deriva subclaves mediante HKDF-SHA256 con separación estricta de dominios."""
    if len(ikm) < 16:
        raise InvalidParameterError("ikm debe tener al menos 16 bytes de entropía")
    hkdf = HKDF(
        algorithm=hashes.SHA256(),
        length=length,
        salt=salt,
        info=info,
    )
    return hkdf.derive(ikm)


def derive_keys_from_master_secret(master_secret: bytes) -> Tuple[bytes, bytes]:
    """Deriva KEK (32 bytes) y semilla Ed25519 (32 bytes) desde el Master Secret."""
    if len(master_secret) != 32:
        raise InvalidParameterError("master_secret debe tener 32 bytes")
    kek = hkdf_expand(master_secret, HKDF_INFO_KEK, length=32)
    auth_seed = hkdf_expand(master_secret, HKDF_INFO_AUTH_ED25519, length=32)
    return kek, auth_seed


def derive_rkek_from_recovery_key(recovery_key: bytes) -> bytes:
    """Deriva la RKEK (32 bytes) desde la Recovery Key (32 bytes)."""
    if len(recovery_key) != 32:
        raise InvalidParameterError("recovery_key debe tener exactamente 32 bytes")
    return hkdf_expand(recovery_key, HKDF_INFO_RECOVERY_KEK, length=32)


def derive_recovery_auth_keypair(recovery_key: bytes) -> Tuple[ed25519.Ed25519PrivateKey, bytes]:
    """Deriva el par Ed25519 de autenticación de recuperación desde la Recovery Key."""
    if len(recovery_key) != 32:
        raise InvalidParameterError("recovery_key debe tener exactamente 32 bytes")
    recovery_seed = hkdf_expand(recovery_key, HKDF_INFO_RECOVERY_AUTH, length=32)
    return derive_ed25519_keypair(recovery_seed)


# ============================================================================
# 3. CLAVES Y FIRMA Ed25519 (RFC 8032)
# ============================================================================

def derive_ed25519_keypair(auth_seed: bytes) -> Tuple[ed25519.Ed25519PrivateKey, bytes]:
    """Deriva determinísticamente el par Ed25519 desde auth_seed (32 bytes)."""
    if len(auth_seed) != 32:
        raise InvalidParameterError("auth_seed debe tener exactamente 32 bytes")
    priv_key = ed25519.Ed25519PrivateKey.from_private_bytes(auth_seed)
    pub_bytes = priv_key.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
    return priv_key, pub_bytes


def sign_ed25519(priv_key: ed25519.Ed25519PrivateKey, message: bytes) -> bytes:
    """Firma un mensaje mediante Ed25519 (64 bytes)."""
    return priv_key.sign(message)


def verify_ed25519(public_key_bytes: bytes, message: bytes, signature: bytes) -> bool:
    """Verifica una firma Ed25519 con la clave pública (32 bytes)."""
    if len(public_key_bytes) != 32 or len(signature) != 64:
        return False
    try:
        pub_key = ed25519.Ed25519PublicKey.from_public_bytes(public_key_bytes)
        pub_key.verify(signature, message)
        return True
    except (InvalidSignature, Exception):
        return False


# ============================================================================
# 4. VAULT ENCRYPTION KEY (VEK) Y ENVOLTURA (AES-256-GCM)
# ============================================================================

def generate_vek() -> bytes:
    """Genera una VEK aleatoria de 32 bytes mediante CSPRNG."""
    return os.urandom(32)


def generate_recovery_key() -> bytes:
    """Genera una Recovery Key aleatoria de 32 bytes mediante CSPRNG."""
    return os.urandom(32)


def _canonical_wrap_aad(scope: str, usuario_id: str) -> bytes:
    clean_uid = str(usuario_id).strip().lower()
    return f"lockbox:v1:wrapped-vek:{scope}:{clean_uid}".encode("utf-8")


def wrap_vek(
    vek: bytes,
    wrapping_key: bytes,
    scope: str,
    usuario_id: str,
    nonce: Optional[bytes] = None,
) -> Tuple[bytes, bytes]:
    if len(vek) != 32:
        raise InvalidParameterError("VEK debe tener exactamente 32 bytes")
    if len(wrapping_key) != 32:
        raise InvalidParameterError("wrapping_key debe tener exactamente 32 bytes")
    if nonce is None:
        nonce = os.urandom(12)
    elif len(nonce) != 12:
        raise InvalidParameterError("nonce debe tener exactamente 12 bytes")

    aad = _canonical_wrap_aad(scope, usuario_id)
    aesgcm = AESGCM(wrapping_key)
    ciphertext = aesgcm.encrypt(nonce, vek, aad)
    return ciphertext, nonce


def unwrap_vek(
    wrapped_vek: bytes,
    nonce: bytes,
    wrapping_key: bytes,
    scope: str,
    usuario_id: str,
) -> bytes:
    if len(wrapping_key) != 32:
        raise InvalidParameterError("wrapping_key debe tener exactamente 32 bytes")
    if len(nonce) != 12:
        raise InvalidParameterError("nonce debe tener exactamente 12 bytes")

    aad = _canonical_wrap_aad(scope, usuario_id)
    aesgcm = AESGCM(wrapping_key)
    try:
        vek = aesgcm.decrypt(nonce, wrapped_vek, aad)
    except InvalidTag:
        raise AuthenticationError(f"Fallo de autenticación al desenvolver VEK (scope={scope})")
    if len(vek) != 32:
        raise CryptoError("La VEK desenvuelta no tiene 32 bytes")
    return vek


def wrap_vek_master(vek: bytes, kek: bytes, usuario_id: str, nonce: Optional[bytes] = None) -> Tuple[bytes, bytes]:
    return wrap_vek(vek, kek, "master", usuario_id, nonce)


def unwrap_vek_master(wrapped_vek: bytes, nonce: bytes, kek: bytes, usuario_id: str) -> bytes:
    return unwrap_vek(wrapped_vek, nonce, kek, "master", usuario_id)


def wrap_vek_recovery(vek: bytes, rkek: bytes, usuario_id: str, nonce: Optional[bytes] = None) -> Tuple[bytes, bytes]:
    return wrap_vek(vek, rkek, "recovery", usuario_id, nonce)


def unwrap_vek_recovery(wrapped_vek: bytes, nonce: bytes, rkek: bytes, usuario_id: str) -> bytes:
    return unwrap_vek(wrapped_vek, nonce, rkek, "recovery", usuario_id)


# ============================================================================
# 5. SERIALIZACIÓN CANÓNICA, PADDING Y CIFRADO DE REGISTROS (AES-256-GCM)
# ============================================================================

def canonical_record_json(record: Dict[str, str]) -> bytes:
    canonical_dict = {
        "categoria": str(record.get("categoria", "") or ""),
        "login_user": str(record.get("login_user", "") or ""),
        "notas": str(record.get("notas", "") or ""),
        "password": str(record.get("password", "") or ""),
        "sitio_web": str(record.get("sitio_web", "") or ""),
    }
    return json.dumps(canonical_dict, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


def pad_payload(payload_bytes: bytes, fixed_pad_bytes: Optional[bytes] = None) -> bytes:
    n = len(payload_bytes)
    prefix = struct.pack(">I", n)
    current_len = 4 + n
    remainder = current_len % 256
    pad_len = 256 if remainder == 0 else (256 - remainder)

    if fixed_pad_bytes is not None:
        if len(fixed_pad_bytes) != pad_len:
            raise InvalidParameterError(f"fixed_pad_bytes debe tener longitud {pad_len}")
        pad = fixed_pad_bytes
    else:
        pad = os.urandom(pad_len)

    return prefix + payload_bytes + pad


def unpad_payload(padded_data: bytes) -> bytes:
    if len(padded_data) < 256 or len(padded_data) % 256 != 0:
        raise PaddingError(f"Longitud inválida del bloque con padding: {len(padded_data)}")
    n = struct.unpack(">I", padded_data[:4])[0]
    if n > len(padded_data) - 4:
        raise PaddingError(f"Longitud declarada en prefijo ({n}) excede el tamaño disponible")
    return padded_data[4 : 4 + n]


def canonical_item_aad(usuario_id: str, item_id: str, version: int) -> bytes:
    clean_uid = str(usuario_id).strip().lower()
    clean_iid = str(item_id).strip().lower()
    ver_int = int(version)
    return f"lockbox:item:v1:{clean_uid}:{clean_iid}:{ver_int}".encode("utf-8")


def encrypt_vault_record(
    record: Dict[str, str],
    vek: bytes,
    usuario_id: str,
    item_id: str,
    version: int,
    nonce: Optional[bytes] = None,
    fixed_pad_bytes: Optional[bytes] = None,
) -> Tuple[bytes, bytes]:
    if len(vek) != 32:
        raise InvalidParameterError("VEK debe tener exactamente 32 bytes")
    if nonce is None:
        nonce = os.urandom(12)
    elif len(nonce) != 12:
        raise InvalidParameterError("nonce debe tener exactamente 12 bytes")

    json_bytes = canonical_record_json(record)
    padded_plaintext = pad_payload(json_bytes, fixed_pad_bytes=fixed_pad_bytes)
    aad = canonical_item_aad(usuario_id, item_id, version)

    aesgcm = AESGCM(vek)
    ciphertext = aesgcm.encrypt(nonce, padded_plaintext, aad)
    return ciphertext, nonce


def decrypt_vault_record(
    ciphertext: bytes,
    nonce: bytes,
    vek: bytes,
    usuario_id: str,
    item_id: str,
    version: int,
) -> Dict[str, str]:
    if len(vek) != 32:
        raise InvalidParameterError("VEK debe tener exactamente 32 bytes")
    if len(nonce) != 12:
        raise InvalidParameterError("nonce debe tener exactamente 12 bytes")

    aad = canonical_item_aad(usuario_id, item_id, version)
    aesgcm = AESGCM(vek)
    try:
        padded_plaintext = aesgcm.decrypt(nonce, ciphertext, aad)
    except InvalidTag:
        raise AuthenticationError("Fallo de autenticación AES-GCM (ciphertext, tag o AAD corruptos)")

    json_bytes = unpad_payload(padded_plaintext)
    try:
        record_dict = json.loads(json_bytes.decode("utf-8"))
    except Exception as e:
        raise CryptoError(f"Error al decodificar JSON descifrado: {e}")

    return {
        "categoria": str(record_dict.get("categoria", "") or ""),
        "login_user": str(record_dict.get("login_user", "") or ""),
        "notas": str(record_dict.get("notas", "") or ""),
        "password": str(record_dict.get("password", "") or ""),
        "sitio_web": str(record_dict.get("sitio_web", "") or ""),
    }


# ============================================================================
# 6. CATEGORÍAS PERSONALIZADAS CIFRADAS (COMPATIBLE 1:1 CON DART)
# ============================================================================

def canonical_custom_categories_aad(usuario_id: str) -> bytes:
    clean_uid = str(usuario_id).strip().lower()
    return f"lockbox:meta:v1:{clean_uid}:custom_categories".encode("utf-8")


def encrypt_custom_categories(categories: List[str], vek: bytes, usuario_id: str) -> str:
    """
    Cifra la lista de categorías personalizadas con AES-256-GCM bajo la VEK.
    Formato JSON idéntico al de `E2EELocalVaultService.saveCustomCategories` en Dart.
    """
    if len(vek) != 32:
        raise InvalidParameterError("VEK debe tener exactamente 32 bytes")

    cleaned: List[str] = []
    seen_lower = set()
    for raw in categories:
        trimmed = str(raw or "").strip()
        if not trimmed:
            continue
        lower = trimmed.lower()
        if lower not in seen_lower:
            seen_lower.add(lower)
            cleaned.append(trimmed)

    plaintext = json.dumps({"categories": cleaned}, ensure_ascii=False).encode("utf-8")
    nonce = os.urandom(12)
    aad = canonical_custom_categories_aad(usuario_id)
    ct_with_tag = AESGCM(vek).encrypt(nonce, plaintext, aad)
    return json.dumps({
        "nonce": nonce.hex(),
        "ciphertext": ct_with_tag.hex(),
    })


def decrypt_custom_categories(blob_json: str, vek: bytes, usuario_id: str) -> List[str]:
    """
    Descifra y valida la lista de categorías personalizadas desde JSON `{nonce, ciphertext}`.
    """
    if len(vek) != 32:
        raise InvalidParameterError("VEK debe tener exactamente 32 bytes")

    try:
        blob = json.loads(blob_json)
        nonce = bytes.fromhex(blob["nonce"])
        combined = bytes.fromhex(blob["ciphertext"])
    except Exception as e:
        raise CryptoError(f"Formato inválido de categorías personalizadas cifradas: {e}")

    if len(nonce) != 12 or len(combined) < 16:
        raise CryptoError("Longitudes inválidas en categorías personalizadas cifradas")

    aad = canonical_custom_categories_aad(usuario_id)
    try:
        plaintext = AESGCM(vek).decrypt(nonce, combined, aad)
    except InvalidTag:
        raise AuthenticationError("Fallo de autenticación AES-GCM en categorías personalizadas")

    try:
        data = json.loads(plaintext.decode("utf-8"))
        raw_list = data.get("categories") or []
        return [str(x).strip() for x in raw_list if str(x).strip()]
    except Exception as e:
        raise CryptoError(f"Error decodificando categorías personalizadas descifradas: {e}")
