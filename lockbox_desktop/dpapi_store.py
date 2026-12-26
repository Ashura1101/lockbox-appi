"""
LOCKBOX DESKTOP — ALMACENAMIENTO SEGURO CON WINDOWS DPAPI
Protege la clave privada Ed25519 del dispositivo y el secreto JWT del puente local
vinculándolos al perfil de usuario de Windows mediante CryptProtectData / CryptUnprotectData.
"""

import base64
import json
import os
import secrets
import sys
from typing import Optional

from cryptography.hazmat.primitives.asymmetric import ed25519
from cryptography.hazmat.primitives.serialization import (
    Encoding,
    NoEncryption,
    PrivateFormat,
    PublicFormat,
)


class DeviceIdentityError(Exception):
    """Error irrecuperable cargando o guardando la identidad del dispositivo Windows."""


def dpapi_protect(data: bytes, description: str = "Lockbox Secret") -> bytes:
    """Protege un blob binario usando Windows Data Protection API (DPAPI)."""
    if sys.platform != "win32":
        return data
    try:
        import win32crypt

        return win32crypt.CryptProtectData(data, description, None, None, None, 0)
    except ImportError:
        import ctypes
        from ctypes import wintypes

        class DATA_BLOB(ctypes.Structure):
            _fields_ = [
                ("cbData", wintypes.DWORD),
                ("pbData", ctypes.POINTER(ctypes.c_byte)),
            ]

        crypt32 = ctypes.windll.crypt32
        data_in = DATA_BLOB(
            len(data),
            ctypes.cast(
                ctypes.create_string_buffer(data, len(data)),
                ctypes.POINTER(ctypes.c_byte),
            ),
        )
        data_out = DATA_BLOB()
        if not crypt32.CryptProtectData(
            ctypes.byref(data_in),
            description,
            None,
            None,
            None,
            0,
            ctypes.byref(data_out),
        ):
            raise OSError("CryptProtectData falló al cifrar datos con DPAPI")
        result = ctypes.string_at(data_out.pbData, data_out.cbData)
        ctypes.windll.kernel32.LocalFree(data_out.pbData)
        return result


def dpapi_unprotect(data: bytes) -> bytes:
    """Descifra un blob protegido con Windows Data Protection API (DPAPI)."""
    if sys.platform != "win32":
        return data
    try:
        import win32crypt

        _, unenc = win32crypt.CryptUnprotectData(data, None, None, None, 0)
        return unenc
    except ImportError:
        import ctypes
        from ctypes import wintypes

        class DATA_BLOB(ctypes.Structure):
            _fields_ = [
                ("cbData", wintypes.DWORD),
                ("pbData", ctypes.POINTER(ctypes.c_byte)),
            ]

        crypt32 = ctypes.windll.crypt32
        data_in = DATA_BLOB(
            len(data),
            ctypes.cast(
                ctypes.create_string_buffer(data, len(data)),
                ctypes.POINTER(ctypes.c_byte),
            ),
        )
        data_out = DATA_BLOB()
        if not crypt32.CryptUnprotectData(
            ctypes.byref(data_in),
            None,
            None,
            None,
            None,
            0,
            ctypes.byref(data_out),
        ):
            raise OSError(
                "CryptUnprotectData falló al descifrar con DPAPI "
                "(posible cambio de cuenta de Windows o datos corruptos)"
            )
        result = ctypes.string_at(data_out.pbData, data_out.cbData)
        ctypes.windll.kernel32.LocalFree(data_out.pbData)
        return result


def load_or_create_dpapi_secret(file_path: str, num_bytes: int = 32) -> bytes:
    """Carga o crea un secreto CSPRNG persistido en disco con protección Windows DPAPI."""
    os.makedirs(os.path.dirname(os.path.abspath(file_path)), exist_ok=True)
    if os.path.exists(file_path):
        with open(file_path, "rb") as f:
            protected = f.read()
        secret = dpapi_unprotect(protected)
        if len(secret) >= 16:
            return secret
    secret = secrets.token_bytes(num_bytes)
    protected = dpapi_protect(secret, description="Lockbox Local Bridge JWT Secret")
    with open(file_path, "wb") as f:
        f.write(protected)
    return secret


class DesktopDeviceIdentity:
    """Gestiona la identidad Ed25519 persistente de esta laptop protegida por DPAPI."""

    def __init__(self, vault_dir: str, device_name: Optional[str] = None):
        self.vault_dir = os.path.abspath(vault_dir)
        os.makedirs(self.vault_dir, exist_ok=True)
        self.ident_file = os.path.join(self.vault_dir, "device_identity.json")
        self.device_name = device_name or os.environ.get("COMPUTERNAME") or "Windows Laptop"
        self.device_id: str = ""
        self.device_pub_key_hex: str = ""
        self._priv_key: Optional[ed25519.Ed25519PrivateKey] = None
        self._load_or_create()

    def _load_or_create(self) -> None:
        if os.path.exists(self.ident_file):
            try:
                with open(self.ident_file, "r", encoding="utf-8") as f:
                    data = json.load(f)
            except Exception as e:
                raise DeviceIdentityError(f"No se pudo leer {self.ident_file}: {e}")

            device_id = data.get("device_id")
            pub_hex = data.get("device_pub_key_hex")
            enc_b64 = data.get("device_priv_key_enc_b64")
            if not device_id or not pub_hex or not enc_b64:
                raise DeviceIdentityError("device_identity.json incompleto o corrupto.")

            try:
                priv_bytes = dpapi_unprotect(base64.b64decode(enc_b64))
                if len(priv_bytes) != 32:
                    raise DeviceIdentityError(f"Longitud de clave inválida: {len(priv_bytes)}")
                self._priv_key = ed25519.Ed25519PrivateKey.from_private_bytes(priv_bytes)
            except DeviceIdentityError:
                raise
            except Exception as e:
                raise DeviceIdentityError(
                    f"No se pudo descifrar la identidad del dispositivo con DPAPI: {e}"
                )

            self.device_id = str(device_id)
            self.device_pub_key_hex = str(pub_hex).lower()
            if data.get("device_name"):
                self.device_name = str(data["device_name"])
            return

        self.device_id = f"win_{secrets.token_hex(6)}"
        self._priv_key = ed25519.Ed25519PrivateKey.generate()
        self.device_pub_key_hex = (
            self._priv_key.public_key()
            .public_bytes(Encoding.Raw, PublicFormat.Raw)
            .hex()
            .lower()
        )
        priv_bytes = self._priv_key.private_bytes(
            encoding=Encoding.Raw,
            format=PrivateFormat.Raw,
            encryption_algorithm=NoEncryption(),
        )
        self._save(priv_bytes)

    def _save(self, priv_bytes: bytes) -> None:
        enc_blob = dpapi_protect(priv_bytes, description="Lockbox Device Key")
        payload = {
            "device_id": self.device_id,
            "device_name": self.device_name,
            "device_pub_key_hex": self.device_pub_key_hex,
            "device_priv_key_enc_b64": base64.b64encode(enc_blob).decode("ascii"),
        }
        tmp_path = self.ident_file + ".tmp"
        with open(tmp_path, "w", encoding="utf-8") as f:
            json.dump(payload, f, indent=2)
        os.replace(tmp_path, self.ident_file)

    def sign_utf8(self, message: str) -> str:
        """Firma un mensaje UTF-8 con Ed25519 y retorna la firma en hexadecimal."""
        if self._priv_key is None:
            raise DeviceIdentityError("Identidad de dispositivo no inicializada.")
        return self._priv_key.sign(message.encode("utf-8")).hex()
