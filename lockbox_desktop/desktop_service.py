"""
LOCKBOX DESKTOP — COORDINADOR DE SERVICIOS LOCAL-FIRST
Gestiona la bóveda SQLite cifrada del usuario en Windows, su identidad DPAPI,
categorías personalizadas cifradas, respaldos USB `.lockbox` y la reconciliación
en proceso con el puente local `sync_bridge.db` (compartido con el teléfono Android).
"""

import json
import os
import re
import threading
import time
import uuid
from typing import Any, Callable, Dict, List, Optional, Tuple

from sqlalchemy import and_, select

from . import crypto_e2ee
from .dpapi_store import DesktopDeviceIdentity, load_or_create_dpapi_secret
from .encrypted_backup import (
    BackupImportSummary,
    export_encrypted_backup,
    import_encrypted_backup,
)
from .local_vault import (
    AuthenticationFailedError,
    LocalVault,
    VaultError,
    VaultLockedError,
)
from .sync_bridge.auth_service import AuthService
from .sync_bridge.bridge_app import create_bridge_engine_and_session
from .sync_bridge.bridge_server import LocalSyncBridgeServer
from .sync_bridge.models import Account, Device, RefreshToken, VaultChange, VaultItem, VaultState, utc_now
from .sync_bridge.sync_engine import SyncEngine


DEFAULT_CATEGORIES: List[str] = [
    "Bancos",
    "Redes Sociales",
    "Correo",
    "Trabajo",
    "Compras",
    "Entretenimiento",
    "Otros",
]


def default_lockbox_data_dir() -> str:
    base = os.environ.get("LOCALAPPDATA") or os.environ.get("APPDATA") or os.path.expanduser("~")
    path = os.path.join(base, "Lockbox")
    os.makedirs(path, exist_ok=True)
    return path


def sanitize_username_for_file(username: str) -> str:
    return re.sub(r"[^a-zA-Z0-9_]", "_", username.strip().lower())


class DesktopServiceError(Exception):
    """Error controlado para mostrar directamente al usuario en la interfaz PC."""


class DesktopService:
    """Servicio principal de Lockbox PC 100% Local-First."""

    MAX_FAILED_UNLOCK_ATTEMPTS = 5

    def __init__(
        self,
        data_dir: Optional[str] = None,
        bridge_host: str = "0.0.0.0",
        bridge_port: int = 5000,
        auto_start_bridge: bool = True,
        on_remote_sync_callback: Optional[Callable[[], None]] = None,
    ):
        self.data_dir = os.path.abspath(data_dir or default_lockbox_data_dir())
        os.makedirs(self.data_dir, exist_ok=True)

        self.identity = DesktopDeviceIdentity(self.data_dir)
        self.bridge_db_path = os.path.join(self.data_dir, "sync_bridge.db")
        jwt_secret_path = os.path.join(self.data_dir, "bridge_jwt_secret.bin")
        self._jwt_secret = load_or_create_dpapi_secret(jwt_secret_path, num_bytes=32)

        self._bridge_engine, self._session_factory = create_bridge_engine_and_session(
            self.bridge_db_path
        )
        self._lock = threading.RLock()
        self._on_remote_sync_callback = on_remote_sync_callback

        self.bridge_server = LocalSyncBridgeServer(
            db_path=self.bridge_db_path,
            jwt_secret=self._jwt_secret,
            host=bridge_host,
            port=bridge_port,
            on_vault_updated=self._handle_bridge_remote_update,
            engine_and_factory=(self._bridge_engine, self._session_factory),
        )
        if auto_start_bridge:
            self.bridge_server.start()

        self._vault: Optional[LocalVault] = None
        self._username: Optional[str] = None
        self._is_locked: bool = False
        self._failed_unlock_attempts: int = 0
        self._custom_categories: List[str] = []

    # ------------------------------------------------------------------
    # Propiedades de estado
    # ------------------------------------------------------------------

    @property
    def is_authenticated(self) -> bool:
        return self._username is not None and self._vault is not None

    @property
    def is_locked(self) -> bool:
        return self._is_locked or (self._vault is not None and not self._vault.is_unlocked)

    @property
    def username(self) -> Optional[str]:
        return self._username

    @property
    def usuario_id(self) -> Optional[str]:
        return self._vault.usuario_id if self._vault is not None else None

    @property
    def vault_db_path(self) -> Optional[str]:
        return self._vault.db_path if self._vault is not None else None

    @property
    def custom_categories(self) -> List[str]:
        return list(self._custom_categories)

    @property
    def failed_unlock_attempts(self) -> int:
        return self._failed_unlock_attempts

    def resolve_vault_path(self, username: str) -> str:
        clean = sanitize_username_for_file(username)
        return os.path.join(self.data_dir, f"vault_{clean}.db")

    def is_default_category(self, name: str) -> bool:
        low = name.strip().lower()
        return any(c.lower() == low for c in DEFAULT_CATEGORIES)

    def all_categories(self, credentials: Optional[List[Dict[str, Any]]] = None) -> List[str]:
        result = list(DEFAULT_CATEGORIES)
        seen = {c.lower() for c in result}
        for c in self._custom_categories:
            clean = c.strip()
            if clean and clean.lower() not in seen:
                result.append(clean)
                seen.add(clean.lower())
        if credentials:
            for item in credentials:
                cat = str(item.get("categoria") or "").strip()
                if cat and cat.lower() not in seen:
                    result.append(cat)
                    seen.add(cat.lower())
        return result

    def set_remote_sync_callback(self, callback: Optional[Callable[[], None]]) -> None:
        self._on_remote_sync_callback = callback

    def _handle_bridge_remote_update(self, usuario_id: str) -> None:
        should_notify = False
        with self._lock:
            if (
                self._vault is not None
                and self._vault.is_unlocked
                and self._vault.usuario_id == usuario_id
            ):
                self.reconcile_with_local_bridge()
                should_notify = True
        if should_notify and self._on_remote_sync_callback is not None:
            try:
                self._on_remote_sync_callback()
            except Exception:
                pass

    # ------------------------------------------------------------------
    # Cierre limpio
    # ------------------------------------------------------------------

    def shutdown(self) -> None:
        with self._lock:
            if self._vault is not None:
                self._vault.close()
                self._vault = None
            self._username = None
            self._is_locked = False
            self._custom_categories = []
        self.bridge_server.stop()
        try:
            self._bridge_engine.dispose()
        except Exception:
            pass

    # ------------------------------------------------------------------
    # Registro, Login, Bloqueo, Logout y Recuperación
    # ------------------------------------------------------------------

    def register_account(self, username: str, master_password: str) -> str:
        """
        Registra una nueva cuenta 100% local y la espeja atómicamente en `sync_bridge.db`.
        Retorna la Recovery Key de 64 caracteres hex para respaldo obligatorio.
        """
        uname_clean = username.strip().lower()
        if not uname_clean or len(uname_clean) < 3:
            raise DesktopServiceError("El usuario debe tener al menos 3 caracteres.")
        if not master_password or len(master_password) < 8:
            raise DesktopServiceError("La contraseña maestra debe tener al menos 8 caracteres.")

        db_path = self.resolve_vault_path(uname_clean)
        with self._lock:
            if os.path.exists(db_path):
                raise DesktopServiceError("Ya existe una bóveda local con ese usuario en esta laptop.")

            session = self._session_factory()
            try:
                existing = session.execute(
                    select(Account).where(Account.username == uname_clean)
                ).scalar_one_or_none()
                if existing is not None:
                    raise DesktopServiceError(
                        "Ya existe una cuenta con ese usuario vinculada al puente local."
                    )
            finally:
                session.close()

            new_uid = str(uuid.uuid4())
            vault, recovery_key, auth_meta = LocalVault.initialize_new_vault(
                db_path=db_path,
                usuario_id=new_uid,
                master_password=master_password,
                device_id=self.identity.device_id,
                username=uname_clean,
                kdf_profile="A",
            )

            # Espejar cuenta + dispositivo Windows en sync_bridge.db (en proceso, 0 red)
            session = self._session_factory()
            try:
                kdf = auth_meta["kdf_params"]
                account = Account(
                    id=auth_meta["usuario_id"],
                    username=uname_clean,
                    salt_derivacion=auth_meta["salt"],
                    account_pub_key=auth_meta["account_pub_key"],
                    recovery_pub_key=auth_meta["recovery_pub_key"],
                    kdf_algorithm=kdf["algorithm"],
                    kdf_memory_cost=int(kdf["memory_cost"]),
                    kdf_time_cost=int(kdf["time_cost"]),
                    kdf_parallelism=int(kdf["parallelism"]),
                    wrapped_vek_master=auth_meta["wrapped_vek_master"],
                    wrapped_vek_recovery=auth_meta["wrapped_vek_recovery"],
                    vault_version=1,
                    auth_version=1,
                    created_at=utc_now(),
                )
                session.add(account)
                session.add(
                    Device(
                        device_id=self.identity.device_id,
                        usuario_id=auth_meta["usuario_id"],
                        device_name=self.identity.device_name,
                        platform="windows",
                        device_pub_key=self.identity.device_pub_key_hex,
                        created_at=utc_now(),
                        revoked_at=None,
                    )
                )
                session.add(
                    VaultState(
                        usuario_id=auth_meta["usuario_id"],
                        current_seq=0,
                        updated_at=utc_now(),
                    )
                )
                session.commit()
            except Exception as e:
                session.rollback()
                vault.close()
                try:
                    os.remove(db_path)
                except OSError:
                    pass
                raise DesktopServiceError(f"Error creando la bóveda local: {e}")
            finally:
                session.close()

            if self._vault is not None:
                self._vault.close()
            self._vault = vault
            self._username = uname_clean
            self._is_locked = False
            self._failed_unlock_attempts = 0
            self._custom_categories = []
            return recovery_key.hex()

    def login(self, username: str, master_password: str) -> None:
        """
        Desbloquea una bóveda local existente (Caso A) o inicializa la bóveda de la laptop
        a partir de una cuenta recién sincronizada desde el teléfono al puente local (Caso B).
        """
        uname_clean = username.strip().lower()
        if not uname_clean or not master_password:
            raise DesktopServiceError("Ingresa tu usuario y contraseña maestra.")

        db_path = self.resolve_vault_path(uname_clean)
        with self._lock:
            # Caso A: bóveda local ya existe
            if os.path.exists(db_path):
                try:
                    vault = LocalVault.open_vault(
                        db_path=db_path,
                        master_password=master_password,
                        username=uname_clean,
                    )
                except AuthenticationFailedError:
                    raise DesktopServiceError("Contraseña maestra incorrecta.")
                except VaultError as e:
                    raise DesktopServiceError(str(e))

                if self._vault is not None:
                    self._vault.close()
                self._vault = vault
                self._username = uname_clean
                self._is_locked = False
                self._failed_unlock_attempts = 0
                self._ensure_bridge_account_mirrors_local(master_password)
                self.reconcile_with_local_bridge()
                self._load_custom_categories_cache()
                return

            # Caso B: cuenta sincronizada desde el teléfono en sync_bridge.db
            session = self._session_factory()
            try:
                account = session.execute(
                    select(Account).where(Account.username == uname_clean)
                ).scalar_one_or_none()
                if account is None:
                    raise DesktopServiceError(
                        "No existe una bóveda para este usuario en esta laptop. "
                        "Créala aquí o pulsa 'Sincronizar con PC' desde tu teléfono."
                    )
                meta = AuthService.get_vault_metadata(session, account.id)
                # Registrar dispositivo Windows en sync_bridge si no existía
                dev = session.execute(
                    select(Device).where(
                        and_(
                            Device.usuario_id == account.id,
                            Device.device_id == self.identity.device_id,
                        )
                    )
                ).scalar_one_or_none()
                if dev is None:
                    session.add(
                        Device(
                            device_id=self.identity.device_id,
                            usuario_id=account.id,
                            device_name=self.identity.device_name,
                            platform="windows",
                            device_pub_key=self.identity.device_pub_key_hex,
                            created_at=utc_now(),
                            revoked_at=None,
                        )
                    )
                    session.commit()
            finally:
                session.close()

            try:
                vault = LocalVault.initialize_from_metadata(
                    db_path=db_path,
                    usuario_id=meta["usuario_id"],
                    device_id=self.identity.device_id,
                    salt_hex=meta["salt"],
                    kdf_params=meta["kdf_params"],
                    wrapped_vek_master_json=meta["wrapped_vek_master"],
                    wrapped_vek_recovery_json=meta.get("wrapped_vek_recovery"),
                    master_password=master_password,
                    username=uname_clean,
                    recovery_pub_key=meta.get("recovery_pub_key"),
                )
            except AuthenticationFailedError:
                raise DesktopServiceError("Contraseña maestra incorrecta.")
            except VaultError as e:
                raise DesktopServiceError(str(e))

            if self._vault is not None:
                self._vault.close()
            self._vault = vault
            self._username = uname_clean
            self._is_locked = False
            self._failed_unlock_attempts = 0
            self.reconcile_with_local_bridge()
            self._load_custom_categories_cache()

    def _ensure_bridge_account_mirrors_local(self, master_password: str) -> None:
        """
        Si una bóveda local se abrió offline sin estar aún en `sync_bridge.db`, la espeja
        automáticamente conservando su `usuario_id` exacto y registra este dispositivo Windows.
        """
        if self._vault is None or not self._username:
            return
        ctx = self._vault.get_auth_bootstrap_context()
        uid = str(ctx["usuario_id"])

        session = self._session_factory()
        try:
            account = session.execute(select(Account).where(Account.id == uid)).scalar_one_or_none()
            if account is None:
                salt = bytes.fromhex(str(ctx["kdf_salt"]))
                master_secret = crypto_e2ee.derive_master_secret(
                    master_password=master_password,
                    salt=salt,
                    memory_cost=int(ctx["kdf_memory_kb"]),
                    time_cost=int(ctx["kdf_iterations"]),
                    parallelism=int(ctx["kdf_parallelism"]),
                )
                _, auth_seed = crypto_e2ee.derive_keys_from_master_secret(master_secret)
                _, acc_pub_bytes = crypto_e2ee.derive_ed25519_keypair(auth_seed)
                session.add(
                    Account(
                        id=uid,
                        username=self._username,
                        salt_derivacion=str(ctx["kdf_salt"]),
                        account_pub_key=acc_pub_bytes.hex(),
                        recovery_pub_key=ctx.get("recovery_pub_key"),
                        kdf_algorithm="argon2id",
                        kdf_memory_cost=int(ctx["kdf_memory_kb"]),
                        kdf_time_cost=int(ctx["kdf_iterations"]),
                        kdf_parallelism=int(ctx["kdf_parallelism"]),
                        wrapped_vek_master=str(ctx["wrapped_vek_master"]),
                        wrapped_vek_recovery=str(ctx.get("wrapped_vek_recovery") or ""),
                        vault_version=1,
                        auth_version=1,
                        created_at=utc_now(),
                    )
                )
                session.add(VaultState(usuario_id=uid, current_seq=0, updated_at=utc_now()))
            dev = session.execute(
                select(Device).where(
                    and_(Device.usuario_id == uid, Device.device_id == self.identity.device_id)
                )
            ).scalar_one_or_none()
            if dev is None:
                session.add(
                    Device(
                        device_id=self.identity.device_id,
                        usuario_id=uid,
                        device_name=self.identity.device_name,
                        platform="windows",
                        device_pub_key=self.identity.device_pub_key_hex,
                        created_at=utc_now(),
                        revoked_at=None,
                    )
                )
            session.commit()
        finally:
            session.close()

    def lock(self) -> None:
        with self._lock:
            if self._vault is not None:
                self._vault.lock()
            self._is_locked = True

    def unlock_with_master_password(self, master_password: str) -> Tuple[bool, str]:
        with self._lock:
            if self._username is None:
                return False, "No hay una sesión activa."
            if self._failed_unlock_attempts >= self.MAX_FAILED_UNLOCK_ATTEMPTS:
                self.logout()
                return False, "Demasiados intentos fallidos. Se cerró la sesión."
            if self._failed_unlock_attempts >= 3:
                delay = (self._failed_unlock_attempts - 2) * 1.5
                time.sleep(delay)

            db_path = self.resolve_vault_path(self._username)
            try:
                new_vault = LocalVault.open_vault(
                    db_path=db_path,
                    master_password=master_password,
                    username=self._username,
                )
            except AuthenticationFailedError:
                self._failed_unlock_attempts += 1
                if self._failed_unlock_attempts >= self.MAX_FAILED_UNLOCK_ATTEMPTS:
                    self.logout()
                    return False, "Demasiados intentos fallidos. Se cerró la sesión."
                remaining = self.MAX_FAILED_UNLOCK_ATTEMPTS - self._failed_unlock_attempts
                return False, f"Contraseña incorrecta. Te quedan {remaining} intento(s)."
            except VaultError as e:
                return False, str(e)

            if self._vault is not None:
                self._vault.close()
            self._vault = new_vault
            self._is_locked = False
            self._failed_unlock_attempts = 0
            self.reconcile_with_local_bridge()
            self._load_custom_categories_cache()
            return True, ""

    def logout(self) -> None:
        with self._lock:
            if self._vault is not None:
                self._vault.close()
                self._vault = None
            self._username = None
            self._is_locked = False
            self._failed_unlock_attempts = 0
            self._custom_categories = []

    def recover_account(
        self,
        username: str,
        recovery_key_hex: str,
        new_master_password: str,
    ) -> None:
        """
        Recupera una cuenta usando la Recovery Key (64 hex) sin ningún servidor externo,
        rota claves en la bóveda local y actualiza `sync_bridge.db` (`auth_version += 1`).
        """
        uname_clean = username.strip().lower()
        if not uname_clean:
            raise DesktopServiceError("Ingresa tu usuario.")
        if not new_master_password or len(new_master_password) < 8:
            raise DesktopServiceError("La nueva contraseña maestra debe tener al menos 8 caracteres.")

        db_path = self.resolve_vault_path(uname_clean)
        with self._lock:
            if not os.path.exists(db_path):
                # Si solo estaba en el puente (enviada desde el teléfono), traer metadatos primero
                session = self._session_factory()
                try:
                    account = session.execute(
                        select(Account).where(Account.username == uname_clean)
                    ).scalar_one_or_none()
                    if account is None:
                        raise DesktopServiceError("No existe una bóveda para ese usuario en esta laptop.")
                    meta = AuthService.get_vault_metadata(session, account.id)
                finally:
                    session.close()
                temp_rec_clean = re.sub(r"[\s\-]", "", recovery_key_hex or "")
                if len(temp_rec_clean) != 64 or not re.fullmatch(r"[0-9a-fA-F]{64}", temp_rec_clean):
                    raise DesktopServiceError("La Recovery Key debe tener 64 caracteres hexadecimales.")
                rec_bytes = bytes.fromhex(temp_rec_clean)
                rkek = crypto_e2ee.derive_rkek_from_recovery_key(rec_bytes)
                wrapped_rec = json.loads(meta["wrapped_vek_recovery"])
                vek = None
                for cid in (uname_clean, meta["usuario_id"]):
                    try:
                        vek = crypto_e2ee.unwrap_vek_recovery(
                            bytes.fromhex(wrapped_rec["ciphertext"]),
                            bytes.fromhex(wrapped_rec["nonce"]),
                            rkek,
                            cid,
                        )
                        break
                    except Exception:
                        continue
                if vek is None:
                    raise DesktopServiceError("Recovery Key incorrecta para esta bóveda.")
                # Crear placeholder SQLite con el wrapped_vek_recovery para ejecutar recover_vault_locally
                import sqlite3

                os.makedirs(os.path.dirname(os.path.abspath(db_path)), exist_ok=True)
                conn = sqlite3.connect(db_path)
                LocalVault._create_schema(conn)
                kdf = meta["kdf_params"]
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
                            meta["usuario_id"],
                            "Argon2id",
                            meta["salt"],
                            int(kdf["memory_cost"]),
                            int(kdf["time_cost"]),
                            int(kdf["parallelism"]),
                            meta["wrapped_vek_master"],
                            meta["wrapped_vek_recovery"],
                            self.identity.device_id,
                            uname_clean,
                            meta.get("recovery_pub_key"),
                        ),
                    )
                conn.close()

            if self._vault is not None:
                self._vault.close()
                self._vault = None

            try:
                vault, new_meta = LocalVault.recover_vault_locally(
                    db_path=db_path,
                    username=uname_clean,
                    recovery_key_hex=recovery_key_hex,
                    new_master_password=new_master_password,
                )
            except (AuthenticationFailedError, VaultError) as e:
                raise DesktopServiceError(str(e))

            # Reflejar rotación en sync_bridge.db
            session = self._session_factory()
            try:
                account = session.execute(
                    select(Account).where(Account.id == new_meta["usuario_id"])
                ).scalar_one_or_none()
                if account is not None:
                    kdf = new_meta["kdf_params"]
                    account.account_pub_key = new_meta["account_pub_key"]
                    account.salt_derivacion = new_meta["salt"]
                    account.kdf_algorithm = kdf["algorithm"]
                    account.kdf_memory_cost = int(kdf["memory_cost"])
                    account.kdf_time_cost = int(kdf["time_cost"])
                    account.kdf_parallelism = int(kdf["parallelism"])
                    account.wrapped_vek_master = new_meta["wrapped_vek_master"]
                    account.recovery_pub_key = new_meta["recovery_pub_key"]
                    account.auth_version += 1
                    session.query(RefreshToken).filter(
                        RefreshToken.usuario_id == account.id
                    ).update({"revoked_at": utc_now()})
                    session.commit()
            finally:
                session.close()

            self._vault = vault
            self._username = uname_clean
            self._is_locked = False
            self._failed_unlock_attempts = 0
            self.reconcile_with_local_bridge()
            self._load_custom_categories_cache()

    # ------------------------------------------------------------------
    # Reconciliación en proceso con sync_bridge.db
    # ------------------------------------------------------------------

    def reconcile_with_local_bridge(self) -> Dict[str, int]:
        """
        Ejecuta PULL + PUSH + unión cifrada de categorías personalizadas directamente
        en proceso contra `sync_bridge.db` (0 red necesaria).
        """
        with self._lock:
            v = self._vault
            if v is None or not v.is_unlocked or v.usuario_id is None:
                return {"pulled": 0, "pushed": 0, "conflicts": 0}

            pulled = 0
            pushed = 0
            conflicts = 0
            uid = v.usuario_id

            session = self._session_factory()
            try:
                # 1. PULL
                has_more = True
                while has_more:
                    after_seq = v.get_last_server_seq()
                    res = SyncEngine.pull_changes(session, uid, after_seq=after_seq, limit=100)
                    changes = res["changes"]
                    for ch in changes:
                        v.apply_remote_item(
                            item_id=ch["item_id"],
                            version=int(ch["version"]),
                            nonce=ch["nonce"],
                            ciphertext=ch["ciphertext"],
                            deleted_at=ch["deleted_at"],
                            server_seq=int(ch["server_seq"]),
                            updated_at=ch["created_at"],
                        )
                        pulled += 1
                    v.set_last_server_seq(int(res["next_seq"]))
                    has_more = bool(res["has_more"]) and len(changes) > 0

                # 2. PUSH
                pending = v.get_pending_mutations()
                if pending:
                    mutations = [
                        {
                            "client_mutation_id": p["last_mutation_id"],
                            "item_id": p["id"],
                            "base_version": int(p["base_version"]),
                            "version": int(p["version"]),
                            "nonce": p["nonce"],
                            "ciphertext": p["ciphertext"],
                            "deleted_at": p["deleted_at"],
                            "schema_version": int(p.get("schema_version") or 1),
                        }
                        for p in pending
                    ]
                    push_results = SyncEngine.push_mutations(
                        session, uid, self.identity.device_id, mutations
                    )
                    session.commit()
                    for r in push_results:
                        status = r.get("status")
                        item_id = r.get("item_id")
                        if status == "APPLIED" and item_id:
                            v.mark_synced(item_id, int(r["server_seq"]), int(r["version"]))
                            pushed += 1
                        elif status == "CONFLICT":
                            conflicts += 1

                # 2.5 Auto-curación AEAD: repara cualquier registro cuya `version`
                # haya sido degradada (ej. edición offline antes del primer sync)
                # tanto en vault_<user>.db como en sync_bridge.db.
                try:
                    v.list_credentials(include_deleted=True)
                    local_rows = v._conn.execute(
                        "SELECT id, version, nonce, ciphertext, deleted_at FROM local_vault_items WHERE usuario_id = ?",
                        (uid,),
                    ).fetchall()
                    for lr in local_rows:
                        row_id = str(lr["id"])
                        local_ver = int(lr["version"])
                        local_nonce = str(lr["nonce"])
                        local_ct = str(lr["ciphertext"])
                        bridge_item = session.execute(
                            select(VaultItem).where(
                                and_(VaultItem.usuario_id == uid, VaultItem.id == row_id)
                            )
                        ).scalar_one_or_none()
                        if (
                            bridge_item is not None
                            and bridge_item.nonce == local_nonce
                            and bridge_item.ciphertext == local_ct
                            and int(bridge_item.version) < local_ver
                        ):
                            bridge_item.version = local_ver
                            state = SyncEngine.get_or_create_state(session, uid)
                            state.current_seq += 1
                            new_seq = int(state.current_seq)
                            session.add(
                                VaultChange(
                                    usuario_id=uid,
                                    server_seq=new_seq,
                                    item_id=row_id,
                                    version=local_ver,
                                    nonce=local_nonce,
                                    ciphertext=local_ct,
                                    deleted_at=bridge_item.deleted_at,
                                    device_id=self.identity.device_id,
                                    created_at=utc_now(),
                                )
                            )
                            session.commit()
                            v.mark_synced(row_id, new_seq, local_ver)
                            v.set_last_server_seq(new_seq)
                except Exception:
                    pass

                # 3. Unión cifrada de categorías personalizadas
                account = session.execute(
                    select(Account).where(Account.id == uid)
                ).scalar_one_or_none()
                if account is not None and v.vek_bytes is not None:
                    local_cats = self._safe_get_local_categories(v)
                    remote_cats: List[str] = []
                    if account.encrypted_custom_categories:
                        try:
                            remote_cats = crypto_e2ee.decrypt_custom_categories(
                                account.encrypted_custom_categories,
                                v.vek_bytes,
                                uid,
                            )
                        except Exception:
                            remote_cats = []

                    merged: List[str] = []
                    seen = set()
                    for c in local_cats + remote_cats:
                        clean = str(c).strip()
                        if clean and not self.is_default_category(clean) and clean.lower() not in seen:
                            seen.add(clean.lower())
                            merged.append(clean)

                    local_set = {c.lower() for c in local_cats}
                    remote_set = {c.lower() for c in remote_cats}
                    merged_set = {c.lower() for c in merged}

                    if merged_set != local_set:
                        blob = v.save_custom_categories(merged)
                    else:
                        blob = v.get_raw_custom_categories_blob()

                    if merged_set != remote_set and blob:
                        account.encrypted_custom_categories = blob
                        session.commit()
                    elif not account.encrypted_custom_categories and blob:
                        account.encrypted_custom_categories = blob
                        session.commit()

                    self._custom_categories = merged
            finally:
                session.close()

            return {"pulled": pulled, "pushed": pushed, "conflicts": conflicts}

    def _safe_get_local_categories(self, vault: LocalVault) -> List[str]:
        try:
            raw = vault.get_custom_categories()
            return [c.strip() for c in raw if c.strip() and not self.is_default_category(c)]
        except Exception:
            return []

    def _load_custom_categories_cache(self) -> None:
        if self._vault is not None and self._vault.is_unlocked:
            self._custom_categories = self._safe_get_local_categories(self._vault)

    # ------------------------------------------------------------------
    # CRUD y Categorías Personalizadas
    # ------------------------------------------------------------------

    def _require_unlocked_vault(self) -> LocalVault:
        if self._vault is None or not self._vault.is_unlocked or self._is_locked:
            raise VaultLockedError("La bóveda está bloqueada.")
        return self._vault

    def list_credentials(self) -> List[Dict[str, Any]]:
        with self._lock:
            return self._require_unlocked_vault().list_credentials(include_deleted=False)

    def search_credentials(self, query: str) -> List[Dict[str, Any]]:
        with self._lock:
            return self._require_unlocked_vault().search_credentials(query, include_deleted=False)

    def add_credential(
        self,
        sitio_web: str,
        login_user: str,
        password: str,
        categoria: str = "Otros",
        notas: str = "",
    ) -> str:
        with self._lock:
            v = self._require_unlocked_vault()
            item_id = v.add_credential(
                sitio_web=sitio_web.strip(),
                login_user=login_user.strip(),
                password=password,
                categoria=(categoria or "Otros").strip(),
                notas=notas or "",
            )
            self.reconcile_with_local_bridge()
            return item_id

    def update_credential(
        self,
        item_id: str,
        sitio_web: str,
        login_user: str,
        password: Optional[str] = None,
        categoria: Optional[str] = None,
        notas: Optional[str] = None,
    ) -> Dict[str, Any]:
        with self._lock:
            v = self._require_unlocked_vault()
            res = v.update_credential(
                item_id=item_id,
                sitio_web=sitio_web.strip(),
                login_user=login_user.strip(),
                password=password,
                categoria=categoria.strip() if categoria is not None else None,
                notas=notas,
            )
            self.reconcile_with_local_bridge()
            return res

    def delete_credential(self, item_id: str) -> None:
        with self._lock:
            v = self._require_unlocked_vault()
            v.delete_credential(item_id)
            self.reconcile_with_local_bridge()

    def add_custom_category(self, name: str) -> str:
        clean = name.strip()
        if not clean:
            raise DesktopServiceError("El nombre de la categoría no puede estar vacío.")
        if self.is_default_category(clean):
            return next(c for c in DEFAULT_CATEGORIES if c.lower() == clean.lower())
        with self._lock:
            for existing in self._custom_categories:
                if existing.lower() == clean.lower():
                    return existing
            self._custom_categories.append(clean)
            v = self._require_unlocked_vault()
            blob = v.save_custom_categories(self._custom_categories)
            self._push_custom_categories_blob(blob)
            return clean

    def rename_custom_category(self, old_name: str, new_name: str) -> None:
        clean_old = old_name.strip()
        clean_new = new_name.strip()
        if not clean_old or not clean_new:
            raise DesktopServiceError("El nombre de la categoría no puede estar vacío.")
        if self.is_default_category(clean_old):
            raise DesktopServiceError("No se pueden renombrar las categorías predeterminadas.")
        with self._lock:
            old_low = clean_old.lower()
            new_low = clean_new.lower()
            if old_low != new_low and any(c.lower() == new_low for c in self.all_categories()):
                raise DesktopServiceError(f'Ya existe una categoría llamada "{clean_new}".')

            updated: List[str] = []
            replaced = False
            for cat in self._custom_categories:
                if cat.lower() == old_low:
                    if not self.is_default_category(clean_new):
                        updated.append(clean_new)
                    replaced = True
                else:
                    updated.append(cat)
            if not replaced and not self.is_default_category(clean_new):
                updated.append(clean_new)
            self._custom_categories = updated

            v = self._require_unlocked_vault()
            blob = v.save_custom_categories(self._custom_categories)
            for cred in v.list_credentials(include_deleted=False):
                if str(cred.get("categoria") or "").strip().lower() == old_low:
                    v.update_credential(cred["id"], categoria=clean_new)
            self._push_custom_categories_blob(blob)
            self.reconcile_with_local_bridge()

    def delete_custom_category(self, name: str, fallback_category: str = "Otros") -> None:
        clean = name.strip()
        if not clean:
            return
        if self.is_default_category(clean):
            raise DesktopServiceError("No se pueden eliminar las categorías predeterminadas.")
        with self._lock:
            low = clean.lower()
            self._custom_categories = [c for c in self._custom_categories if c.lower() != low]
            v = self._require_unlocked_vault()
            blob = v.save_custom_categories(self._custom_categories)
            for cred in v.list_credentials(include_deleted=False):
                if str(cred.get("categoria") or "").strip().lower() == low:
                    v.update_credential(cred["id"], categoria=fallback_category)
            self._push_custom_categories_blob(blob)
            self.reconcile_with_local_bridge()

    def _push_custom_categories_blob(self, blob_json: str) -> None:
        uid = self.usuario_id
        if not uid:
            return
        session = self._session_factory()
        try:
            account = session.execute(select(Account).where(Account.id == uid)).scalar_one_or_none()
            if account is not None:
                account.encrypted_custom_categories = blob_json
                session.commit()
        finally:
            session.close()

    # ------------------------------------------------------------------
    # Respaldo cifrado portable `.lockbox` (USB Teléfono ↔ Laptop)
    # ------------------------------------------------------------------

    def export_backup_to_file(self, file_path: str, backup_password: str) -> int:
        with self._lock:
            creds = self.list_credentials()
            content = export_encrypted_backup(
                credentials=creds,
                custom_categories=self._custom_categories,
                backup_password=backup_password,
            )
            with open(file_path, "w", encoding="utf-8") as f:
                f.write(content)
            return len(creds)

    def import_backup_from_file(self, file_path: str, backup_password: str) -> BackupImportSummary:
        with open(file_path, "r", encoding="utf-8") as f:
            raw_content = f.read()

        payload = import_encrypted_backup(raw_content, backup_password)
        with self._lock:
            v = self._require_unlocked_vault()
            imported_cats = 0
            existing_cat_low = {c.lower() for c in self.all_categories()}
            for raw_cat in payload.custom_categories:
                clean = raw_cat.strip()
                if clean and clean.lower() not in existing_cat_low:
                    self._custom_categories.append(clean)
                    existing_cat_low.add(clean.lower())
                    imported_cats += 1
            if imported_cats > 0:
                blob = v.save_custom_categories(self._custom_categories)
                self._push_custom_categories_blob(blob)

            existing_keys = {
                (
                    str(c.get("sitio_web") or "").strip().lower(),
                    str(c.get("login_user") or "").strip().lower(),
                    str(c.get("password") or ""),
                )
                for c in v.list_credentials(include_deleted=False)
            }
            imported_creds = 0
            skipped_dupes = 0
            for item in payload.credentials:
                key = (
                    item["sitio_web"].strip().lower(),
                    item["login_user"].strip().lower(),
                    item["password"],
                )
                if key in existing_keys:
                    skipped_dupes += 1
                    continue
                v.add_credential(
                    sitio_web=item["sitio_web"],
                    login_user=item["login_user"],
                    password=item["password"],
                    categoria=item.get("categoria") or "Otros",
                    notas=item.get("notas") or "",
                )
                existing_keys.add(key)
                imported_creds += 1

            self.reconcile_with_local_bridge()
            return BackupImportSummary(
                imported_credentials=imported_creds,
                skipped_duplicates=skipped_dupes,
                imported_categories=imported_cats,
            )

    # ------------------------------------------------------------------
    # Dispositivos vinculados
    # ------------------------------------------------------------------

    def list_linked_devices(self) -> List[Dict[str, Any]]:
        uid = self.usuario_id
        if not uid:
            return []
        session = self._session_factory()
        try:
            return AuthService.list_devices(session, uid)
        finally:
            session.close()

    def revoke_linked_device(self, device_id: str) -> None:
        uid = self.usuario_id
        if not uid:
            raise DesktopServiceError("No hay sesión activa.")
        if device_id == self.identity.device_id:
            raise DesktopServiceError("No puedes revocar esta misma laptop desde aquí.")
        session = self._session_factory()
        try:
            AuthService.revoke_device(session, uid, device_id)
            session.commit()
        finally:
            session.close()
