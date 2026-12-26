"""
LOCKBOX DESKTOP — RESPALDO PORTABLE CIFRADO `.lockbox`
Compatible 1:1 bit a bit con `lockbox_mobile/lib/services/encrypted_backup_service.dart`.

Permite exportar la bóveda desde Android o Windows a una memoria USB y restaurarla
en cualquiera de las dos plataformas sin exponer contraseñas en texto claro.
"""

from dataclasses import dataclass
from datetime import datetime, timezone
import json
import os
from typing import Any, Dict, List

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

from .crypto_e2ee import ARGON2_PROFILE_A, derive_master_secret, hkdf_expand


MAGIC_HEADER = "LOCKBOX_ENCRYPTED_BACKUP_V1"
FORMAT_VERSION = 1
PAYLOAD_SCHEMA = "lockbox_vault_payload_v1"
HKDF_INFO_BACKUP = b"lockbox:v1:encrypted-backup-aes256gcm"


class BackupFormatError(Exception):
    """El archivo de respaldo tiene formato o metadatos inválidos."""


class BackupAuthError(Exception):
    """La contraseña de respaldo es incorrecta o el archivo fue modificado."""


@dataclass
class DecryptedBackupPayload:
    exported_at: str
    custom_categories: List[str]
    credentials: List[Dict[str, str]]


@dataclass
class BackupImportSummary:
    imported_credentials: int
    skipped_duplicates: int
    imported_categories: int


def _build_backup_aad(salt_hex: str, exported_at: str) -> bytes:
    return f"lockbox:backup:v1:{salt_hex.lower()}:{exported_at}".encode("utf-8")


def _derive_backup_key(
    backup_password: str,
    salt: bytes,
    memory_cost: int,
    time_cost: int,
    parallelism: int,
) -> bytes:
    master_secret = derive_master_secret(
        master_password=backup_password,
        salt=salt,
        memory_cost=memory_cost,
        time_cost=time_cost,
        parallelism=parallelism,
    )
    return hkdf_expand(master_secret, HKDF_INFO_BACKUP, length=32)


def is_valid_backup_envelope(raw_content: str) -> bool:
    """Comprueba rápidamente si el texto corresponde a un sobre `.lockbox` válido."""
    try:
        decoded = json.loads(raw_content)
        if not isinstance(decoded, dict):
            return False
        if decoded.get("magic") != MAGIC_HEADER:
            return False
        if decoded.get("version") != FORMAT_VERSION:
            return False
        if decoded.get("cipher") != "aes-256-gcm":
            return False
        if not isinstance(decoded.get("kdf"), dict):
            return False
        if not isinstance(decoded.get("nonce"), str) or not isinstance(decoded.get("ciphertext"), str):
            return False
        if not isinstance(decoded.get("exported_at"), str):
            return False
        return True
    except Exception:
        return False


def export_encrypted_backup(
    credentials: List[Dict[str, Any]],
    custom_categories: List[str],
    backup_password: str,
) -> str:
    """
    Cifra credenciales y categorías personalizadas en un JSON `.lockbox` Zero-Knowledge
    con Argon2id + HKDF-SHA256 + AES-256-GCM y AAD vinculado a `salt` y `exported_at`.
    """
    if not isinstance(backup_password, str) or len(backup_password) < 8:
        raise BackupFormatError("La contraseña del respaldo debe tener al menos 8 caracteres.")

    salt = os.urandom(16)
    salt_hex = salt.hex()
    nonce = os.urandom(12)
    exported_at = datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")

    backup_key = _derive_backup_key(
        backup_password=backup_password,
        salt=salt,
        memory_cost=ARGON2_PROFILE_A["memory_cost"],
        time_cost=ARGON2_PROFILE_A["time_cost"],
        parallelism=ARGON2_PROFILE_A["parallelism"],
    )

    payload = {
        "schema": PAYLOAD_SCHEMA,
        "exported_at": exported_at,
        "custom_categories": [
            str(c).strip() for c in custom_categories if str(c).strip()
        ],
        "credentials": [
            {
                "id": str(c.get("id", "")),
                "sitio_web": str(c.get("sitio_web", "")),
                "login_user": str(c.get("login_user", "")),
                "password": str(c.get("password", "")),
                "categoria": str(c.get("categoria") or "Otros"),
                "notas": str(c.get("notas") or ""),
            }
            for c in credentials
        ],
    }

    aad = _build_backup_aad(salt_hex, exported_at)
    combined = AESGCM(backup_key).encrypt(
        nonce,
        json.dumps(payload, ensure_ascii=False).encode("utf-8"),
        aad,
    )

    envelope = {
        "magic": MAGIC_HEADER,
        "version": FORMAT_VERSION,
        "exported_at": exported_at,
        "kdf": {
            "algorithm": "argon2id",
            "salt": salt_hex,
            "memory_cost": ARGON2_PROFILE_A["memory_cost"],
            "time_cost": ARGON2_PROFILE_A["time_cost"],
            "parallelism": ARGON2_PROFILE_A["parallelism"],
            "hash_len": 32,
        },
        "cipher": "aes-256-gcm",
        "nonce": nonce.hex(),
        "ciphertext": combined.hex(),
    }
    return json.dumps(envelope, ensure_ascii=False)


def import_encrypted_backup(
    raw_content: str,
    backup_password: str,
) -> DecryptedBackupPayload:
    """Descifra y verifica íntegramente un archivo `.lockbox`."""
    if not backup_password:
        raise BackupAuthError("Ingresa la contraseña del respaldo.")

    try:
        envelope = json.loads(raw_content)
        if not isinstance(envelope, dict):
            raise BackupFormatError("El archivo no tiene el formato de respaldo Lockbox.")
    except BackupFormatError:
        raise
    except Exception:
        raise BackupFormatError("El archivo seleccionado no es un respaldo Lockbox válido.")

    if (
        envelope.get("magic") != MAGIC_HEADER
        or envelope.get("version") != FORMAT_VERSION
        or envelope.get("cipher") != "aes-256-gcm"
    ):
        raise BackupFormatError("Formato o versión de respaldo no compatible.")

    exported_at = envelope.get("exported_at")
    kdf = envelope.get("kdf")
    nonce_hex = envelope.get("nonce")
    ciphertext_hex = envelope.get("ciphertext")
    if (
        not isinstance(exported_at, str)
        or not isinstance(kdf, dict)
        or not isinstance(nonce_hex, str)
        or not isinstance(ciphertext_hex, str)
    ):
        raise BackupFormatError("Metadatos de respaldo incompletos.")

    salt_hex = kdf.get("salt")
    try:
        memory_cost = int(kdf["memory_cost"])
        time_cost = int(kdf["time_cost"])
        parallelism = int(kdf["parallelism"])
    except Exception:
        raise BackupFormatError("Parámetros KDF del respaldo inválidos.")

    if (
        kdf.get("algorithm") != "argon2id"
        or not isinstance(salt_hex, str)
        or memory_cost < 8192
        or time_cost < 1
        or parallelism < 1
    ):
        raise BackupFormatError("Parámetros KDF del respaldo inválidos.")

    try:
        salt = bytes.fromhex(salt_hex.strip())
        nonce = bytes.fromhex(nonce_hex.strip())
        combined = bytes.fromhex(ciphertext_hex.strip())
    except Exception:
        raise BackupFormatError("Codificación hexadecimal corrupta en el respaldo.")

    if len(salt) != 16 or len(nonce) != 12 or len(combined) < 16:
        raise BackupFormatError("Longitudes criptográficas inválidas en el respaldo.")

    backup_key = _derive_backup_key(
        backup_password=backup_password,
        salt=salt,
        memory_cost=memory_cost,
        time_cost=time_cost,
        parallelism=parallelism,
    )

    aad = _build_backup_aad(salt_hex, exported_at)
    try:
        plaintext = AESGCM(backup_key).decrypt(nonce, combined, aad)
    except InvalidTag:
        raise BackupAuthError("Contraseña de respaldo incorrecta o archivo modificado.")

    try:
        payload = json.loads(plaintext.decode("utf-8"))
        if not isinstance(payload, dict) or payload.get("schema") != PAYLOAD_SCHEMA:
            raise BackupFormatError("Estructura interna del respaldo inválida.")
    except BackupFormatError:
        raise
    except Exception:
        raise BackupFormatError("Contenido interno del respaldo corrupto.")

    categories = [
        str(x).strip()
        for x in (payload.get("custom_categories") or [])
        if str(x).strip()
    ]
    credentials: List[Dict[str, str]] = []
    for item in payload.get("credentials") or []:
        if not isinstance(item, dict):
            continue
        credentials.append({
            "id": str(item.get("id", "")),
            "sitio_web": str(item.get("sitio_web", "")),
            "login_user": str(item.get("login_user", "")),
            "password": str(item.get("password", "")),
            "categoria": str(item.get("categoria") or "Otros"),
            "notas": str(item.get("notas") or ""),
        })

    return DecryptedBackupPayload(
        exported_at=str(payload.get("exported_at") or exported_at),
        custom_categories=categories,
        credentials=credentials,
    )
