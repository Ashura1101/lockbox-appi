"""
LOCKBOX DESKTOP — BÓVEDA LOCAL CIFRADA SQLITE (PYTHON)
Paridad 1:1 con `lockbox_mobile/lib/services/e2ee_local_vault_service.dart`.

Garantías:
- 0 campos sensibles en texto claro en SQLite (sitio_web, usuario, password, notas,
  categoría y lista de categorías personalizadas van cifrados con AES-256-GCM + VEK).
- AAD canónico por registro: `lockbox:item:v1:{usuario_id}:{item_id}:{version}`.
- AAD canónico de categorías: `lockbox:meta:v1:{usuario_id}:custom_categories`.
- Recuperación 100% local con Recovery Key (64 hex) sin requerir ningún servidor.
- Borrado best-effort de la VEK en memoria RAM al bloquear (`bytearray`).
"""

from datetime import datetime, timezone
import json
import os
import re
import sqlite3
import uuid
from typing import Any, Dict, List, Optional, Tuple

from . import crypto_e2ee


META_CUSTOM_CATEGORIES_KEY = "encrypted_custom_categories"


class VaultError(Exception):
    """Excepción base para errores de la bóveda local."""


class VaultLockedError(VaultError):
    """Operación denegada porque la bóveda está bloqueada."""


class AuthenticationFailedError(VaultError):
    """Contraseña maestra o Recovery Key incorrecta."""


class ItemNotFoundError(VaultError):
    """El registro solicitado no existe en la bóveda."""


class IntegrityError(VaultError):
    """Fallo de integridad o datos corruptos/alterados."""


def _utc_now_iso() -> str:
    return datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")


class LocalVault:
    """Gestor de bóveda local cifrada respaldada por SQLite."""

    def __init__(self, db_path: str, connection: sqlite3.Connection):
        self._db_path = db_path
        self._conn = connection
        self._conn.row_factory = sqlite3.Row
        self._is_unlocked: bool = False
        self._is_closed: bool = False
        self._vek: Optional[bytearray] = None
        self._usuario_id: Optional[str] = None
        self._username: Optional[str] = None
        self._device_id: Optional[str] = None
        self._kdf_params: Optional[Dict[str, Any]] = None

    @property
    def is_unlocked(self) -> bool:
        return self._is_unlocked and self._vek is not None

    @property
    def usuario_id(self) -> Optional[str]:
        return self._usuario_id

    @property
    def username(self) -> Optional[str]:
        return self._username

    @property
    def device_id(self) -> Optional[str]:
        return self._device_id

    @property
    def db_path(self) -> str:
        return self._db_path

    @property
    def vek_bytes(self) -> Optional[bytes]:
        return bytes(self._vek) if self._vek is not None else None

    # ========================================================================
    # ESQUEMA SQLITE (1:1 con E2EELocalVaultService de Android)
    # ========================================================================

    @staticmethod
    def _create_schema(conn: sqlite3.Connection) -> None:
        with conn:
            conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS local_user_context (
                    usuario_id TEXT PRIMARY KEY,
                    kdf_type TEXT NOT NULL,
                    kdf_salt TEXT NOT NULL,
                    kdf_memory_kb INTEGER NOT NULL,
                    kdf_iterations INTEGER NOT NULL,
                    kdf_parallelism INTEGER NOT NULL,
                    wrapped_vek_master TEXT NOT NULL,
                    wrapped_vek_recovery TEXT,
                    last_server_seq INTEGER DEFAULT 0,
                    device_id TEXT NOT NULL,
                    username TEXT,
                    recovery_pub_key TEXT
                );

                CREATE TABLE IF NOT EXISTS local_vault_items (
                    id TEXT PRIMARY KEY,
                    usuario_id TEXT NOT NULL,
                    schema_version INTEGER DEFAULT 1,
                    version INTEGER DEFAULT 1,
                    base_version INTEGER DEFAULT 0,
                    nonce TEXT NOT NULL,
                    ciphertext TEXT NOT NULL,
                    deleted_at TEXT,
                    sync_status TEXT NOT NULL,
                    last_mutation_id TEXT NOT NULL,
                    server_seq INTEGER DEFAULT 0,
                    updated_at TEXT NOT NULL
                );

                CREATE INDEX IF NOT EXISTS idx_vault_items_user ON local_vault_items(usuario_id);
                CREATE INDEX IF NOT EXISTS idx_vault_items_sync ON local_vault_items(sync_status);

                CREATE TABLE IF NOT EXISTS vault_meta (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );
                """
            )
            cols = {r[1] for r in conn.execute("PRAGMA table_info(local_user_context)").fetchall()}
            if "username" not in cols:
                conn.execute("ALTER TABLE local_user_context ADD COLUMN username TEXT")
            if "recovery_pub_key" not in cols:
                conn.execute("ALTER TABLE local_user_context ADD COLUMN recovery_pub_key TEXT")

    @staticmethod
    def _candidate_wrap_ids(
        username: Optional[str],
        stored_username: Optional[str],
        usuario_id: str,
    ) -> List[str]:
        candidates: List[str] = []
        for raw in (username, stored_username, usuario_id):
            clean = str(raw or "").strip().lower()
            if clean and clean not in candidates:
                candidates.append(clean)
        return candidates

    # ========================================================================
    # INICIALIZACIÓN, APERTURA Y RECUPERACIÓN LOCAL
    # ========================================================================

    @classmethod
    def initialize_new_vault(
        cls,
        db_path: str,
        usuario_id: str,
        master_password: str,
        device_id: str,
        username: Optional[str] = None,
        kdf_profile: str = "A",
        recovery_key: Optional[bytes] = None,
    ) -> Tuple["LocalVault", bytes, Dict[str, Any]]:
        """
        Inicializa una bóveda SQLite nueva y devuelve `(vault, recovery_key, auth_metadata)`.
        Si `username` está definido, envuelve la VEK con AAD = username (idéntico a Android).
        """
        clean_uid = str(usuario_id).strip().lower()
        uname_clean = str(username).strip().lower() if username else None
        if not clean_uid:
            raise VaultError("usuario_id no puede estar vacío")
        if not master_password:
            raise VaultError("La contraseña maestra no puede estar vacía")
        if not device_id:
            raise VaultError("device_id no puede estar vacío")

        if kdf_profile == "A":
            params = crypto_e2ee.ARGON2_PROFILE_A
        elif kdf_profile == "B":
            params = crypto_e2ee.ARGON2_PROFILE_B
        else:
            raise VaultError(f"Perfil KDF desconocido: {kdf_profile}")

        wrap_aad_id = uname_clean or clean_uid
        salt = os.urandom(16)
        master_secret = crypto_e2ee.derive_master_secret(
            master_password=master_password,
            salt=salt,
            profile=kdf_profile,
        )
        kek, auth_seed = crypto_e2ee.derive_keys_from_master_secret(master_secret)
        _, acc_pub_bytes = crypto_e2ee.derive_ed25519_keypair(auth_seed)

        vek = crypto_e2ee.generate_vek()
        wrapped_master_ct, master_nonce = crypto_e2ee.wrap_vek_master(vek, kek, wrap_aad_id)
        wrapped_master_json = json.dumps({
            "nonce": master_nonce.hex(),
            "ciphertext": wrapped_master_ct.hex(),
        })

        if recovery_key is None:
            recovery_key = crypto_e2ee.generate_recovery_key()
        rkek = crypto_e2ee.derive_rkek_from_recovery_key(recovery_key)
        _, rec_pub_bytes = crypto_e2ee.derive_recovery_auth_keypair(recovery_key)
        wrapped_rec_ct, rec_nonce = crypto_e2ee.wrap_vek_recovery(vek, rkek, wrap_aad_id)
        wrapped_rec_json = json.dumps({
            "nonce": rec_nonce.hex(),
            "ciphertext": wrapped_rec_ct.hex(),
        })

        dir_name = os.path.dirname(os.path.abspath(db_path))
        if dir_name:
            os.makedirs(dir_name, exist_ok=True)
        conn = sqlite3.connect(db_path, check_same_thread=False)
        cls._create_schema(conn)

        with conn:
            conn.execute(
                """
                INSERT OR REPLACE INTO local_user_context (
                    usuario_id, kdf_type, kdf_salt, kdf_memory_kb,
                    kdf_iterations, kdf_parallelism, wrapped_vek_master,
                    wrapped_vek_recovery, last_server_seq, device_id,
                    username, recovery_pub_key
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?)
                """,
                (
                    clean_uid,
                    "Argon2id",
                    salt.hex(),
                    params["memory_cost"],
                    params["time_cost"],
                    params["parallelism"],
                    wrapped_master_json,
                    wrapped_rec_json,
                    device_id,
                    uname_clean,
                    rec_pub_bytes.hex(),
                ),
            )

        vault = cls(db_path, conn)
        vault._is_unlocked = True
        vault._vek = bytearray(vek)
        vault._usuario_id = clean_uid
        vault._username = uname_clean
        vault._device_id = device_id
        vault._kdf_params = {
            "algorithm": "argon2id",
            "salt": salt.hex(),
            "memory_cost": params["memory_cost"],
            "time_cost": params["time_cost"],
            "parallelism": params["parallelism"],
            "hash_len": 32,
        }

        auth_meta = {
            "usuario_id": clean_uid,
            "username": uname_clean or clean_uid,
            "salt": salt.hex(),
            "kdf_params": dict(vault._kdf_params),
            "account_pub_key": acc_pub_bytes.hex(),
            "recovery_pub_key": rec_pub_bytes.hex(),
            "wrapped_vek_master": wrapped_master_json,
            "wrapped_vek_recovery": wrapped_rec_json,
        }
        return vault, recovery_key, auth_meta

    @classmethod
    def initialize_from_metadata(
        cls,
        db_path: str,
        usuario_id: str,
        device_id: str,
        salt_hex: str,
        kdf_params: Dict[str, Any],
        wrapped_vek_master_json: str,
        wrapped_vek_recovery_json: Optional[str],
        master_password: str,
        username: Optional[str] = None,
        recovery_pub_key: Optional[str] = None,
    ) -> "LocalVault":
        """Inicializa una bóveda SQLite local desde metadatos existentes (ej. puente local)."""
        clean_uid = str(usuario_id).strip().lower()
        uname_clean = str(username).strip().lower() if username else None
        salt = bytes.fromhex(salt_hex)
        mem_cost = int(kdf_params.get("memory_cost", 19456))
        time_cost = int(kdf_params.get("time_cost", 2))
        parallelism = int(kdf_params.get("parallelism", 1))

        try:
            wrapped_data = json.loads(wrapped_vek_master_json)
            master_nonce = bytes.fromhex(wrapped_data["nonce"])
            wrapped_master_ct = bytes.fromhex(wrapped_data["ciphertext"])
        except Exception as e:
            raise IntegrityError(f"Formato inválido de wrapped_vek_master: {e}")

        master_secret = crypto_e2ee.derive_master_secret(
            master_password=master_password,
            salt=salt,
            memory_cost=mem_cost,
            time_cost=time_cost,
            parallelism=parallelism,
        )
        kek, _ = crypto_e2ee.derive_keys_from_master_secret(master_secret)

        vek = None
        last_exc = None
        for cid in cls._candidate_wrap_ids(uname_clean, None, clean_uid):
            try:
                vek = crypto_e2ee.unwrap_vek_master(
                    wrapped_vek=wrapped_master_ct,
                    nonce=master_nonce,
                    kek=kek,
                    usuario_id=cid,
                )
                break
            except Exception as e:
                last_exc = e

        if vek is None:
            raise AuthenticationFailedError(
                f"Contraseña maestra incorrecta para estos metadatos E2EE ({last_exc})"
            )

        dir_name = os.path.dirname(os.path.abspath(db_path))
        if dir_name:
            os.makedirs(dir_name, exist_ok=True)
        conn = sqlite3.connect(db_path, check_same_thread=False)
        cls._create_schema(conn)

        with conn:
            conn.execute(
                """
                INSERT OR REPLACE INTO local_user_context (
                    usuario_id, kdf_type, kdf_salt, kdf_memory_kb,
                    kdf_iterations, kdf_parallelism, wrapped_vek_master,
                    wrapped_vek_recovery, last_server_seq, device_id,
                    username, recovery_pub_key
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?)
                """,
                (
                    clean_uid,
                    "Argon2id",
                    salt_hex,
                    mem_cost,
                    time_cost,
                    parallelism,
                    wrapped_vek_master_json,
                    wrapped_vek_recovery_json or "",
                    device_id,
                    uname_clean,
                    recovery_pub_key,
                ),
            )

        vault = cls(db_path, conn)
        vault._is_unlocked = True
        vault._vek = bytearray(vek)
        vault._usuario_id = clean_uid
        vault._username = uname_clean
        vault._device_id = device_id
        vault._kdf_params = {
            "algorithm": "argon2id",
            "salt": salt_hex,
            "memory_cost": mem_cost,
            "time_cost": time_cost,
            "parallelism": parallelism,
            "hash_len": 32,
        }
        return vault

    @classmethod
    def open_vault(
        cls,
        db_path: str,
        master_password: str,
        username: Optional[str] = None,
    ) -> "LocalVault":
        """Abre y desbloquea una bóveda SQLite existente derivando la KEK y desenvolviendo la VEK."""
        if not os.path.exists(db_path):
            raise VaultError(f"Archivo de base de datos no encontrado: {db_path}")

        conn = sqlite3.connect(db_path, check_same_thread=False)
        conn.row_factory = sqlite3.Row
        cls._create_schema(conn)
        try:
            row = conn.execute("SELECT * FROM local_user_context LIMIT 1").fetchone()
        except sqlite3.OperationalError as e:
            conn.close()
            raise VaultError(f"Estructura de bóveda local inválida: {e}")

        if not row:
            conn.close()
            raise VaultError("No se encontró contexto de usuario en la bóveda local")

        usuario_id = str(row["usuario_id"])
        stored_username = row["username"] if "username" in row.keys() else None
        salt_hex = str(row["kdf_salt"])
        salt = bytes.fromhex(salt_hex)
        mem_cost = int(row["kdf_memory_kb"])
        time_cost = int(row["kdf_iterations"])
        parallelism = int(row["kdf_parallelism"])
        wrapped_master_json = str(row["wrapped_vek_master"])
        device_id = str(row["device_id"])

        try:
            wrapped_data = json.loads(wrapped_master_json)
            master_nonce = bytes.fromhex(wrapped_data["nonce"])
            wrapped_master_ct = bytes.fromhex(wrapped_data["ciphertext"])
        except Exception as e:
            conn.close()
            raise IntegrityError(f"Formato inválido de wrapped_vek_master: {e}")

        try:
            master_secret = crypto_e2ee.derive_master_secret(
                master_password=master_password,
                salt=salt,
                memory_cost=mem_cost,
                time_cost=time_cost,
                parallelism=parallelism,
            )
            kek, _ = crypto_e2ee.derive_keys_from_master_secret(master_secret)
        except Exception as e:
            conn.close()
            raise VaultError(f"Error en derivación KDF: {e}")

        vek = None
        last_exc = None
        for cid in cls._candidate_wrap_ids(username, stored_username, usuario_id):
            try:
                vek = crypto_e2ee.unwrap_vek_master(
                    wrapped_vek=wrapped_master_ct,
                    nonce=master_nonce,
                    kek=kek,
                    usuario_id=cid,
                )
                break
            except Exception as e:
                last_exc = e

        if vek is None:
            conn.close()
            if isinstance(last_exc, crypto_e2ee.AuthenticationError):
                raise AuthenticationFailedError("Contraseña maestra incorrecta.")
            raise AuthenticationFailedError(f"Fallo de autenticación de bóveda: {last_exc}")

        uname_clean = str(stored_username or username).strip().lower() if (stored_username or username) else None
        vault = cls(db_path, conn)
        vault._is_unlocked = True
        vault._vek = bytearray(vek)
        vault._usuario_id = usuario_id
        vault._username = uname_clean
        vault._device_id = device_id
        vault._kdf_params = {
            "algorithm": "argon2id",
            "salt": salt_hex,
            "memory_cost": mem_cost,
            "time_cost": time_cost,
            "parallelism": parallelism,
            "hash_len": 32,
        }
        return vault

    @classmethod
    def recover_vault_locally(
        cls,
        db_path: str,
        username: str,
        recovery_key_hex: str,
        new_master_password: str,
    ) -> Tuple["LocalVault", Dict[str, Any]]:
        """
        Recupera una bóveda local SQLite usando la Recovery Key (64 hex) sin ningún servidor.
        Re-envuelve la MISMA VEK bajo una nueva KEK derivada de `new_master_password`
        preservando todas las credenciales y categorías personalizadas cifradas.
        """
        if not os.path.exists(db_path):
            raise VaultError("No se encontró una bóveda local para este usuario en esta laptop.")

        rec_clean = re.sub(r"[\s\-]", "", recovery_key_hex or "")
        if len(rec_clean) != 64 or not re.fullmatch(r"[0-9a-fA-F]{64}", rec_clean):
            raise VaultError("La Recovery Key debe tener 64 caracteres hexadecimales (32 bytes).")

        if not new_master_password or len(new_master_password) < 8:
            raise VaultError("La nueva contraseña maestra debe tener al menos 8 caracteres.")

        recovery_key_bytes = bytes.fromhex(rec_clean)
        uname_clean = username.strip().lower()

        conn = sqlite3.connect(db_path, check_same_thread=False)
        conn.row_factory = sqlite3.Row
        cls._create_schema(conn)
        row = conn.execute("SELECT * FROM local_user_context LIMIT 1").fetchone()
        if not row:
            conn.close()
            raise VaultError("No se encontró contexto de usuario en la bóveda local.")

        usuario_id = str(row["usuario_id"])
        device_id = str(row["device_id"])
        stored_username = row["username"] if "username" in row.keys() else None
        wrapped_rec_json = row["wrapped_vek_recovery"]
        if not wrapped_rec_json or not str(wrapped_rec_json).strip():
            conn.close()
            raise VaultError("Esta bóveda no tiene un respaldo de recuperación configurado.")

        try:
            wrapped_data = json.loads(wrapped_rec_json)
            rec_nonce = bytes.fromhex(wrapped_data["nonce"])
            rec_ct = bytes.fromhex(wrapped_data["ciphertext"])
        except Exception as e:
            conn.close()
            raise IntegrityError(f"Formato inválido de wrapped_vek_recovery: {e}")

        rkek = crypto_e2ee.derive_rkek_from_recovery_key(recovery_key_bytes)
        _, rec_pub_bytes = crypto_e2ee.derive_recovery_auth_keypair(recovery_key_bytes)

        vek = None
        for cid in cls._candidate_wrap_ids(uname_clean, stored_username, usuario_id):
            try:
                vek = crypto_e2ee.unwrap_vek_recovery(rec_ct, rec_nonce, rkek, cid)
                break
            except Exception:
                continue

        if vek is None:
            conn.close()
            raise AuthenticationFailedError("Recovery Key incorrecta para esta bóveda.")

        new_salt = os.urandom(16)
        params = crypto_e2ee.ARGON2_PROFILE_A
        new_master_secret = crypto_e2ee.derive_master_secret(
            master_password=new_master_password,
            salt=new_salt,
            profile="A",
        )
        new_kek, new_auth_seed = crypto_e2ee.derive_keys_from_master_secret(new_master_secret)
        _, new_acc_pub_bytes = crypto_e2ee.derive_ed25519_keypair(new_auth_seed)

        new_w_ct, new_w_nonce = crypto_e2ee.wrap_vek_master(vek, new_kek, uname_clean)
        new_wrapped_master_json = json.dumps({
            "nonce": new_w_nonce.hex(),
            "ciphertext": new_w_ct.hex(),
        })

        with conn:
            conn.execute(
                """
                UPDATE local_user_context
                SET kdf_salt = ?,
                    kdf_memory_kb = ?,
                    kdf_iterations = ?,
                    kdf_parallelism = ?,
                    wrapped_vek_master = ?,
                    username = ?,
                    recovery_pub_key = ?
                WHERE usuario_id = ?
                """,
                (
                    new_salt.hex(),
                    params["memory_cost"],
                    params["time_cost"],
                    params["parallelism"],
                    new_wrapped_master_json,
                    uname_clean,
                    rec_pub_bytes.hex(),
                    usuario_id,
                ),
            )

        vault = cls(db_path, conn)
        vault._is_unlocked = True
        vault._vek = bytearray(vek)
        vault._usuario_id = usuario_id
        vault._username = uname_clean
        vault._device_id = device_id
        vault._kdf_params = {
            "algorithm": "argon2id",
            "salt": new_salt.hex(),
            "memory_cost": params["memory_cost"],
            "time_cost": params["time_cost"],
            "parallelism": params["parallelism"],
            "hash_len": 32,
        }

        new_auth_meta = {
            "usuario_id": usuario_id,
            "username": uname_clean,
            "salt": new_salt.hex(),
            "kdf_params": dict(vault._kdf_params),
            "account_pub_key": new_acc_pub_bytes.hex(),
            "recovery_pub_key": rec_pub_bytes.hex(),
            "wrapped_vek_master": new_wrapped_master_json,
            "wrapped_vek_recovery": str(wrapped_rec_json),
        }
        return vault, new_auth_meta

    # ========================================================================
    # METADATOS Y CATEGORÍAS PERSONALIZADAS CIFRADAS
    # ========================================================================

    def get_auth_bootstrap_context(self) -> Dict[str, Any]:
        row = self._conn.execute("SELECT * FROM local_user_context LIMIT 1").fetchone()
        if not row:
            raise VaultError("Contexto local no encontrado")
        return dict(row)

    def set_meta_flag(self, key: str, value: str) -> None:
        with self._conn:
            self._conn.execute(
                "INSERT OR REPLACE INTO vault_meta (key, value) VALUES (?, ?)",
                (str(key), str(value)),
            )

    def get_meta_flag(self, key: str) -> Optional[str]:
        row = self._conn.execute(
            "SELECT value FROM vault_meta WHERE key = ?",
            (str(key),),
        ).fetchone()
        return str(row["value"]) if row else None

    def save_custom_categories(self, categories: List[str]) -> str:
        """Cifra y persiste las categorías personalizadas bajo la VEK. Retorna el blob JSON."""
        vek = self._ensure_unlocked()
        blob = crypto_e2ee.encrypt_custom_categories(categories, vek, self._usuario_id)
        self.set_meta_flag(META_CUSTOM_CATEGORIES_KEY, blob)
        return blob

    def get_custom_categories(self) -> List[str]:
        """Lee y descifra en memoria las categorías personalizadas."""
        vek = self._ensure_unlocked()
        blob = self.get_meta_flag(META_CUSTOM_CATEGORIES_KEY)
        if not blob:
            return []
        return crypto_e2ee.decrypt_custom_categories(blob, vek, self._usuario_id)

    def get_raw_custom_categories_blob(self) -> Optional[str]:
        return self.get_meta_flag(META_CUSTOM_CATEGORIES_KEY)

    def set_raw_custom_categories_blob(self, blob_json: str) -> None:
        """Valida que el blob se descifre con nuestra VEK y lo guarda localmente."""
        vek = self._ensure_unlocked()
        # Verificar integridad antes de persistir
        crypto_e2ee.decrypt_custom_categories(blob_json, vek, self._usuario_id)
        self.set_meta_flag(META_CUSTOM_CATEGORIES_KEY, blob_json)

    # ========================================================================
    # CICLO DE VIDA Y DESCIFRADO
    # ========================================================================

    def _decrypt_item(
        self,
        ciphertext: bytes,
        nonce: bytes,
        vek: bytes,
        item_id: str,
        version: int,
    ) -> Dict[str, str]:
        candidates = [self._usuario_id]
        if self._username and self._username != self._usuario_id:
            candidates.append(self._username)

        last_err = None
        for uid in candidates:
            try:
                return crypto_e2ee.decrypt_vault_record(
                    ciphertext=ciphertext,
                    nonce=nonce,
                    vek=vek,
                    usuario_id=uid,
                    item_id=item_id,
                    version=version,
                )
            except crypto_e2ee.AuthenticationError as e:
                last_err = e

        # Auto-reparación AEAD: si un registro fue editado offline antes de sincronizar
        # y quedó etiquetado con una `version` degradada (ej. 1 en lugar de 2..64),
        # el tag AES-256-GCM de 128 bits identifica de forma autenticada la versión real.
        for v_cand in range(1, 65):
            if v_cand == version:
                continue
            for uid in candidates:
                try:
                    decrypted = crypto_e2ee.decrypt_vault_record(
                        ciphertext=ciphertext,
                        nonce=nonce,
                        vek=vek,
                        usuario_id=uid,
                        item_id=item_id,
                        version=v_cand,
                    )
                    with self._conn:
                        self._conn.execute(
                            """
                            UPDATE local_vault_items
                            SET version = ?,
                                base_version = CASE WHEN sync_status = 'SYNCED' THEN ? ELSE base_version END
                            WHERE id = ? AND usuario_id = ?
                            """,
                            (v_cand, v_cand, item_id, self._usuario_id),
                        )
                    return decrypted
                except crypto_e2ee.AuthenticationError:
                    continue

        raise last_err or crypto_e2ee.AuthenticationError("Fallo de autenticación AES-GCM")

    def lock(self) -> None:
        """Bloquea la bóveda y limpia best-effort la VEK en RAM."""
        if self._vek is not None:
            for i in range(len(self._vek)):
                self._vek[i] = 0
        self._is_unlocked = False
        self._vek = None

    def close(self) -> None:
        """Cierre idempotente de la bóveda."""
        self.lock()
        if self._is_closed:
            return
        self._is_closed = True
        try:
            self._conn.close()
        except Exception:
            pass

    def _ensure_unlocked(self) -> bytes:
        if not self._is_unlocked or self._vek is None:
            raise VaultLockedError("La bóveda está bloqueada. Desbloquéala con tu contraseña maestra.")
        return bytes(self._vek)

    # ========================================================================
    # CRUD LOCAL OFFLINE
    # ========================================================================

    def add_credential(
        self,
        sitio_web: str,
        login_user: str,
        password: str,
        categoria: str = "",
        notas: str = "",
        item_id: Optional[str] = None,
    ) -> str:
        vek = self._ensure_unlocked()
        item_id = str(uuid.uuid4()) if item_id is None else str(item_id)
        mutation_id = str(uuid.uuid4())
        version = 1
        base_version = 0
        now_iso = _utc_now_iso()

        payload = {
            "sitio_web": sitio_web,
            "login_user": login_user,
            "password": password,
            "categoria": categoria,
            "notas": notas,
        }
        ct_bytes, nonce_bytes = crypto_e2ee.encrypt_vault_record(
            record=payload,
            vek=vek,
            usuario_id=self._usuario_id,
            item_id=item_id,
            version=version,
        )

        with self._conn:
            self._conn.execute(
                """
                INSERT INTO local_vault_items (
                    id, usuario_id, schema_version, version, base_version,
                    nonce, ciphertext, deleted_at, sync_status,
                    last_mutation_id, server_seq, updated_at
                ) VALUES (?, ?, 1, ?, ?, ?, ?, NULL, 'DIRTY_CREATE', ?, 0, ?)
                """,
                (
                    item_id,
                    self._usuario_id,
                    version,
                    base_version,
                    nonce_bytes.hex(),
                    ct_bytes.hex(),
                    mutation_id,
                    now_iso,
                ),
            )
        return item_id

    def get_credential(self, item_id: str, include_deleted: bool = False) -> Dict[str, Any]:
        vek = self._ensure_unlocked()
        row = self._conn.execute(
            "SELECT * FROM local_vault_items WHERE id = ? AND usuario_id = ?",
            (item_id, self._usuario_id),
        ).fetchone()
        if not row:
            raise ItemNotFoundError(f"Registro no encontrado: {item_id}")
        if row["deleted_at"] is not None and not include_deleted:
            raise ItemNotFoundError(f"Registro eliminado: {item_id}")

        try:
            decrypted = self._decrypt_item(
                ciphertext=bytes.fromhex(row["ciphertext"]),
                nonce=bytes.fromhex(row["nonce"]),
                vek=vek,
                item_id=item_id,
                version=int(row["version"]),
            )
        except crypto_e2ee.AuthenticationError as e:
            raise IntegrityError(f"Datos o AAD alterados en {item_id}: {e}")

        return {
            "id": row["id"],
            "usuario_id": row["usuario_id"],
            "version": int(row["version"]),
            "base_version": int(row["base_version"]),
            "sync_status": row["sync_status"],
            "last_mutation_id": row["last_mutation_id"],
            "server_seq": int(row["server_seq"]),
            "updated_at": row["updated_at"],
            "deleted_at": row["deleted_at"],
            **decrypted,
        }

    def update_credential(
        self,
        item_id: str,
        sitio_web: Optional[str] = None,
        login_user: Optional[str] = None,
        password: Optional[str] = None,
        categoria: Optional[str] = None,
        notas: Optional[str] = None,
    ) -> Dict[str, Any]:
        vek = self._ensure_unlocked()
        current = self.get_credential(item_id, include_deleted=False)

        new_version = current["version"] + 1
        base_version = current["base_version"]
        mutation_id = str(uuid.uuid4())
        now_iso = _utc_now_iso()
        new_sync = "DIRTY_CREATE" if current["sync_status"] == "DIRTY_CREATE" else "DIRTY_UPDATE"

        payload = {
            "sitio_web": current["sitio_web"] if sitio_web is None else sitio_web,
            "login_user": current["login_user"] if login_user is None else login_user,
            "password": current["password"] if password is None else password,
            "categoria": current["categoria"] if categoria is None else categoria,
            "notas": current["notas"] if notas is None else notas,
        }
        ct_bytes, nonce_bytes = crypto_e2ee.encrypt_vault_record(
            record=payload,
            vek=vek,
            usuario_id=self._usuario_id,
            item_id=item_id,
            version=new_version,
        )

        with self._conn:
            self._conn.execute(
                """
                UPDATE local_vault_items
                SET version = ?, base_version = ?, nonce = ?, ciphertext = ?,
                    sync_status = ?, last_mutation_id = ?, updated_at = ?
                WHERE id = ? AND usuario_id = ?
                """,
                (
                    new_version,
                    base_version,
                    nonce_bytes.hex(),
                    ct_bytes.hex(),
                    new_sync,
                    mutation_id,
                    now_iso,
                    item_id,
                    self._usuario_id,
                ),
            )
        return self.get_credential(item_id)

    def delete_credential(self, item_id: str) -> None:
        vek = self._ensure_unlocked()
        current = self.get_credential(item_id, include_deleted=False)

        new_version = current["version"] + 1
        base_version = current["base_version"]
        mutation_id = str(uuid.uuid4())
        now_iso = _utc_now_iso()

        payload = {
            "sitio_web": current["sitio_web"],
            "login_user": current["login_user"],
            "password": current["password"],
            "categoria": current["categoria"],
            "notas": current["notas"],
        }
        ct_bytes, nonce_bytes = crypto_e2ee.encrypt_vault_record(
            record=payload,
            vek=vek,
            usuario_id=self._usuario_id,
            item_id=item_id,
            version=new_version,
        )

        with self._conn:
            self._conn.execute(
                """
                UPDATE local_vault_items
                SET version = ?, base_version = ?, nonce = ?, ciphertext = ?,
                    deleted_at = ?, sync_status = 'DIRTY_DELETE',
                    last_mutation_id = ?, updated_at = ?
                WHERE id = ? AND usuario_id = ?
                """,
                (
                    new_version,
                    base_version,
                    nonce_bytes.hex(),
                    ct_bytes.hex(),
                    now_iso,
                    mutation_id,
                    now_iso,
                    item_id,
                    self._usuario_id,
                ),
            )

    def list_credentials(self, include_deleted: bool = False) -> List[Dict[str, Any]]:
        vek = self._ensure_unlocked()
        query = "SELECT * FROM local_vault_items WHERE usuario_id = ?"
        if not include_deleted:
            query += " AND deleted_at IS NULL"
        query += " ORDER BY updated_at DESC"

        rows = self._conn.execute(query, (self._usuario_id,)).fetchall()
        items: List[Dict[str, Any]] = []
        for row in rows:
            item_id = str(row["id"])
            try:
                decrypted = self._decrypt_item(
                    ciphertext=bytes.fromhex(row["ciphertext"]),
                    nonce=bytes.fromhex(row["nonce"]),
                    vek=vek,
                    item_id=item_id,
                    version=int(row["version"]),
                )
            except crypto_e2ee.AuthenticationError as e:
                raise IntegrityError(f"Corrupción detectada en registro {item_id}: {e}")

            items.append({
                "id": item_id,
                "usuario_id": row["usuario_id"],
                "version": int(row["version"]),
                "base_version": int(row["base_version"]),
                "sync_status": row["sync_status"],
                "last_mutation_id": row["last_mutation_id"],
                "server_seq": int(row["server_seq"]),
                "updated_at": row["updated_at"],
                "deleted_at": row["deleted_at"],
                **decrypted,
            })
        return items

    def search_credentials(self, query: str, include_deleted: bool = False) -> List[Dict[str, Any]]:
        q = (query or "").strip().lower()
        all_items = self.list_credentials(include_deleted=include_deleted)
        if not q:
            return all_items
        return [
            item
            for item in all_items
            if q in item.get("sitio_web", "").lower()
            or q in item.get("login_user", "").lower()
            or q in item.get("categoria", "").lower()
            or q in item.get("notas", "").lower()
        ]

    # ========================================================================
    # SINCRONIZACIÓN CON EL PUENTE LOCAL
    # ========================================================================

    def get_pending_mutations(self) -> List[Dict[str, Any]]:
        rows = self._conn.execute(
            """
            SELECT * FROM local_vault_items
            WHERE usuario_id = ? AND sync_status != 'SYNCED'
            ORDER BY updated_at ASC
            """,
            (self._usuario_id,),
        ).fetchall()
        return [dict(r) for r in rows]

    def mark_synced(self, item_id: str, server_seq: int, resulting_version: int) -> None:
        with self._conn:
            self._conn.execute(
                """
                UPDATE local_vault_items
                SET sync_status = 'SYNCED', server_seq = ?, version = ?, base_version = ?
                WHERE id = ? AND usuario_id = ?
                """,
                (server_seq, resulting_version, resulting_version, item_id, self._usuario_id),
            )

    def get_last_server_seq(self) -> int:
        row = self._conn.execute(
            "SELECT last_server_seq FROM local_user_context WHERE usuario_id = ?",
            (self._usuario_id,),
        ).fetchone()
        return int(row[0]) if row and row[0] is not None else 0

    def set_last_server_seq(self, seq: int) -> None:
        with self._conn:
            self._conn.execute(
                "UPDATE local_user_context SET last_server_seq = ? WHERE usuario_id = ?",
                (int(seq), self._usuario_id),
            )

    def apply_remote_item(
        self,
        item_id: str,
        version: int,
        nonce: str,
        ciphertext: str,
        deleted_at: Optional[str],
        server_seq: int,
        updated_at: Optional[str] = None,
    ) -> bool:
        row = self._conn.execute(
            "SELECT version, sync_status, nonce, ciphertext FROM local_vault_items WHERE id = ? AND usuario_id = ?",
            (item_id, self._usuario_id),
        ).fetchone()
        now_iso = updated_at or _utc_now_iso()

        if row is not None:
            local_version = int(row["version"])
            local_sync = str(row["sync_status"])
            if local_sync != "SYNCED" and version <= local_version:
                return False

            effective_version = version
            if (
                local_sync == "SYNCED"
                and str(row["nonce"]) == nonce
                and str(row["ciphertext"]) == ciphertext
                and version < local_version
            ):
                effective_version = local_version

            with self._conn:
                self._conn.execute(
                    """
                    UPDATE local_vault_items
                    SET version = ?, base_version = ?, nonce = ?, ciphertext = ?,
                        deleted_at = ?, sync_status = 'SYNCED', server_seq = ?, updated_at = ?
                    WHERE id = ? AND usuario_id = ?
                    """,
                    (
                        effective_version,
                        effective_version,
                        nonce,
                        ciphertext,
                        deleted_at,
                        server_seq,
                        now_iso,
                        item_id,
                        self._usuario_id,
                    ),
                )
        else:
            mutation_id = str(uuid.uuid4())
            with self._conn:
                self._conn.execute(
                    """
                    INSERT INTO local_vault_items (
                        id, usuario_id, schema_version, version, base_version,
                        nonce, ciphertext, deleted_at, sync_status,
                        last_mutation_id, server_seq, updated_at
                    ) VALUES (?, ?, 1, ?, ?, ?, ?, ?, 'SYNCED', ?, ?, ?)
                    """,
                    (
                        item_id,
                        self._usuario_id,
                        version,
                        version,
                        nonce,
                        ciphertext,
                        deleted_at,
                        mutation_id,
                        server_seq,
                        now_iso,
                    ),
                )
        return True
