"""
Pruebas completas de Lockbox Desktop (100% local-first + puente SQLite + respaldo USB .lockbox).
"""

import json
import os
import tempfile
import urllib.request
import uuid

import pytest
from cryptography.hazmat.primitives.asymmetric import ed25519
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

from lockbox_desktop import crypto_e2ee
from lockbox_desktop.desktop_service import DesktopService, DesktopServiceError
from lockbox_desktop.encrypted_backup import (
    MAGIC_HEADER,
    BackupAuthError,
    BackupFormatError,
    export_encrypted_backup,
    import_encrypted_backup,
    is_valid_backup_envelope,
)
from lockbox_desktop.local_vault import LocalVault
from lockbox_desktop.sync_bridge.auth_service import (
    DOMAIN_ACCOUNT_AUTH,
    DOMAIN_ACCOUNT_REGISTER,
    DOMAIN_DEVICE_POP_LOGIN,
)


VECTORS_DIR = os.path.join(os.path.dirname(__file__), "vectors")


def _http_json(url: str, method: str = "GET", body=None, token: str = None):
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    data = json.dumps(body).encode("utf-8") if body is not None else None
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=5) as resp:
        return resp.status, json.loads(resp.read().decode("utf-8"))


def test_cross_platform_sqlite_vectors():
    master_pwd = "CrossPlatformMasterPass#2026!"
    for fname in ("cross_vault_dart_to_py.db", "cross_vault_py_to_dart.db"):
        src = os.path.join(VECTORS_DIR, fname)
        assert os.path.exists(src), f"Falta vector {src}"
        vault = LocalVault.open_vault(src, master_pwd)
        try:
            items = vault.list_credentials()
            assert len(items) >= 1
        finally:
            vault.close()


def test_offline_pc_lifecycle_categories_forensics_and_recovery():
    with tempfile.TemporaryDirectory(prefix="lockbox_pc_offline_") as tmp:
        svc = DesktopService(data_dir=tmp, bridge_host="127.0.0.1", bridge_port=0, auto_start_bridge=False)
        try:
            user = "ana_local"
            pwd1 = "ClaveMaestraInicial#2026"
            rec_hex = svc.register_account(user, pwd1)
            assert len(rec_hex) == 64

            # Categoría personalizada y credencial con notas secretas
            cat_name = svc.add_custom_category("CryptoColdWallet")
            assert cat_name == "CryptoColdWallet"

            secret_pwd = "SuperBancoSecreto!9988"
            secret_note = "PIN_UNICO_774411_NO_TEXTO_PLANO"
            cred_id = svc.add_credential(
                sitio_web="BancoLocal.test",
                login_user="ana@banco.test",
                password=secret_pwd,
                categoria=cat_name,
                notas=secret_note,
            )

            # Verificar forense en bytes crudos de vault_<user>.db y sync_bridge.db
            for db_file in (svc.vault_db_path, svc.bridge_db_path):
                raw_bytes = open(db_file, "rb").read()
                for forbidden in (secret_pwd, secret_note, cat_name, "BancoLocal.test", "ana@banco.test"):
                    assert forbidden.encode("utf-8") not in raw_bytes, f"Fuga en {db_file}: {forbidden}"

            # Búsqueda en memoria incluyendo notas
            found = svc.search_credentials("774411")
            assert len(found) == 1
            assert found[0]["id"] == cred_id

            # Renombrar categoría propaga cambio cifrado a credencial
            svc.rename_custom_category("CryptoColdWallet", "InversionesVIP")
            assert svc.list_credentials()[0]["categoria"] == "InversionesVIP"
            assert "InversionesVIP" in svc.custom_categories

            # Bloqueo y desbloqueo (rechaza clave errónea)
            svc.lock()
            assert svc.is_locked
            ok, _ = svc.unlock_with_master_password("ClaveIncorrecta!!")
            assert not ok
            ok, _ = svc.unlock_with_master_password(pwd1)
            assert ok
            assert not svc.is_locked

            # Eliminar categoría reasigna a 'Otros'
            svc.delete_custom_category("InversionesVIP")
            assert svc.list_credentials()[0]["categoria"] == "Otros"

            # Cerrar y reabrir con contraseña incorrecta / correcta
            svc.logout()
            with pytest.raises(DesktopServiceError):
                svc.login(user, "WrongMasterPwd999")
            svc.login(user, pwd1)
            assert len(svc.list_credentials()) == 1

            # Recuperación local con Recovery Key preservando credenciales
            pwd2 = "NuevaClaveMaestra#2027"
            svc.recover_account(user, rec_hex, pwd2)
            assert svc.list_credentials()[0]["password"] == secret_pwd

            svc.logout()
            with pytest.raises(DesktopServiceError):
                svc.login(user, pwd1)
            svc.login(user, pwd2)
            assert svc.list_credentials()[0]["notas"] == secret_note
        finally:
            svc.shutdown()


def test_encrypted_backup_usb_roundtrip_and_tamper():
    with tempfile.TemporaryDirectory(prefix="lockbox_backup_") as tmp:
        svc = DesktopService(data_dir=tmp, bridge_host="127.0.0.1", bridge_port=0, auto_start_bridge=False)
        try:
            svc.register_account("usb_user", "MasterPass#2026")
            svc.add_custom_category("Seguros")
            svc.add_credential("mi-seguro.test", "poliza1", "ClavePoliza!123", "Seguros", "nota confidencial")

            backup_path = os.path.join(tmp, "respaldo.lockbox")
            with pytest.raises(BackupFormatError):
                svc.export_backup_to_file(backup_path, "corta")

            count = svc.export_backup_to_file(backup_path, "BackupPass#2026")
            assert count == 1

            raw = open(backup_path, "r", encoding="utf-8").read()
            assert is_valid_backup_envelope(raw)
            assert MAGIC_HEADER in raw
            for forbidden in ("ClavePoliza!123", "nota confidencial", "Seguros", "mi-seguro.test"):
                assert forbidden not in raw

            # Contraseña incorrecta rechazada
            with pytest.raises(BackupAuthError):
                import_encrypted_backup(raw, "Incorrecta#2026")

            # Byte adulterado rechazado
            env = json.loads(raw)
            ct = bytearray(bytes.fromhex(env["ciphertext"]))
            ct[0] ^= 0xFF
            env["ciphertext"] = ct.hex()
            with pytest.raises(BackupAuthError):
                import_encrypted_backup(json.dumps(env), "BackupPass#2026")

            # Importación en bóveda limpia y deduplicación al re-importar
            svc.logout()
            svc.register_account("usb_restore", "RestorePass#2026")
            summary1 = svc.import_backup_from_file(backup_path, "BackupPass#2026")
            assert summary1.imported_credentials == 1
            assert summary1.imported_categories == 1
            assert summary1.skipped_duplicates == 0
            assert "Seguros" in svc.custom_categories

            summary2 = svc.import_backup_from_file(backup_path, "BackupPass#2026")
            assert summary2.imported_credentials == 0
            assert summary2.skipped_duplicates == 1
        finally:
            svc.shutdown()


def test_phone_created_local_vault_bootstrap_and_bidirectional_sync():
    """
    Simula el escenario REAL del propietario:
    1. El usuario creó su cuenta y guardó contraseñas reales 100% local en Android.
    2. Abre Lockbox PC por primera vez (puente local SQLite en puerto efímero).
    3. Android hace bootstrap (`usuario_id` preservado) + PUSH de credenciales y categorías.
    4. Lockbox PC inicia sesión con el mismo usuario y contraseña maestra, ve todo descifrado,
       agrega una credencial nueva offline en PC.
    5. Android hace PULL y obtiene la nueva credencial sin duplicados.
    """
    with tempfile.TemporaryDirectory(prefix="lockbox_bridge_sync_") as tmp:
        pc_svc = DesktopService(data_dir=tmp, bridge_host="127.0.0.1", bridge_port=0, auto_start_bridge=True)
        try:
            assert pc_svc.bridge_server.is_running
            base = f"http://127.0.0.1:{pc_svc.bridge_server.actual_port}"

            # Health check
            st, h = _http_json(f"{base}/api/v2/health")
            assert st == 200 and h["status"] == "ok"

            # --- Simulación del teléfono Android (creado offline primero) ---
            uname = "propietario_real"
            master_pwd = "ClaveRealPropietario#2026"
            phone_uid = str(uuid.uuid4())
            phone_salt = os.urandom(16)
            ms = crypto_e2ee.derive_master_secret(master_pwd, phone_salt, profile="A")
            kek, auth_seed = crypto_e2ee.derive_keys_from_master_secret(ms)
            acc_priv, acc_pub = crypto_e2ee.derive_ed25519_keypair(auth_seed)
            rec_key = crypto_e2ee.generate_recovery_key()
            rkek = crypto_e2ee.derive_rkek_from_recovery_key(rec_key)
            _, rec_pub = crypto_e2ee.derive_recovery_auth_keypair(rec_key)
            vek = crypto_e2ee.generate_vek()
            wm_ct, wm_n = crypto_e2ee.wrap_vek_master(vek, kek, uname)
            wr_ct, wr_n = crypto_e2ee.wrap_vek_recovery(vek, rkek, uname)

            phone_dev_id = "and_poco_001"
            phone_dev_priv = ed25519.Ed25519PrivateKey.generate()
            phone_dev_pub = phone_dev_priv.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw).hex()

            # Bootstrap register conservando phone_uid
            _, ch = _http_json(f"{base}/api/v2/auth/register/challenge", "POST", {"username": uname})
            acc_msg = f"{DOMAIN_ACCOUNT_REGISTER}:{ch['challenge_id']}:{ch['challenge_nonce']}:{uname}:{acc_pub.hex()}:{phone_dev_id}:{phone_dev_pub}".encode()
            dev_msg = f"{DOMAIN_DEVICE_POP_LOGIN}:{ch['challenge_id']}:{ch['challenge_nonce']}:{phone_dev_id}".encode()
            st, reg = _http_json(
                f"{base}/api/v2/auth/register",
                "POST",
                {
                    "username": uname,
                    "usuario_id": phone_uid,
                    "challenge_id": ch["challenge_id"],
                    "salt": phone_salt.hex(),
                    "kdf_params": crypto_e2ee.ARGON2_PROFILE_A,
                    "account_pub_key": acc_pub.hex(),
                    "recovery_pub_key": rec_pub.hex(),
                    "wrapped_vek_master": json.dumps({"nonce": wm_n.hex(), "ciphertext": wm_ct.hex()}),
                    "wrapped_vek_recovery": json.dumps({"nonce": wr_n.hex(), "ciphertext": wr_ct.hex()}),
                    "device_id": phone_dev_id,
                    "device_name": "POCO 2312FPCA6G",
                    "platform": "android",
                    "device_pub_key": phone_dev_pub,
                    "account_signature": crypto_e2ee.sign_ed25519(acc_priv, acc_msg).hex(),
                    "device_signature": phone_dev_priv.sign(dev_msg).hex(),
                },
            )
            assert st == 201
            assert reg["usuario_id"] == phone_uid
            phone_token = reg["access_token"]

            # Android PUSH de credencial y categoría personalizada cifrada
            item_id = str(uuid.uuid4())
            ct, nonce = crypto_e2ee.encrypt_vault_record(
                {"sitio_web": "BancoTelefonico.test", "login_user": "yo@tel.test", "password": "PwdTelefono!1", "categoria": "BancosTel", "notas": "token sms"},
                vek,
                phone_uid,
                item_id,
                1,
            )
            st, push = _http_json(
                f"{base}/api/v2/sync/push",
                "POST",
                {
                    "mutations": [
                        {
                            "client_mutation_id": str(uuid.uuid4()),
                            "item_id": item_id,
                            "base_version": 0,
                            "nonce": nonce.hex(),
                            "ciphertext": ct.hex(),
                            "deleted_at": None,
                        }
                    ]
                },
                token=phone_token,
            )
            assert st == 200 and push["results"][0]["status"] == "APPLIED"

            cat_blob = json.loads(crypto_e2ee.encrypt_custom_categories(["BancosTel"], vek, phone_uid))
            st, _ = _http_json(f"{base}/api/v2/vault/custom-categories", "PUT", cat_blob, token=phone_token)
            assert st == 200

            # --- Ahora en la Laptop: Login por primera vez ---
            pc_svc.login(uname, master_pwd)
            assert pc_svc.usuario_id == phone_uid
            pc_creds = pc_svc.list_credentials()
            assert len(pc_creds) == 1
            assert pc_creds[0]["sitio_web"] == "BancoTelefonico.test"
            assert pc_creds[0]["password"] == "PwdTelefono!1"
            assert "BancosTel" in pc_svc.custom_categories

            # Laptop agrega una credencial nueva y una categoría nueva
            pc_svc.add_custom_category("OficinaPC")
            pc_svc.add_credential("github.test", "dev@pc.test", "PwdLaptop!2", "OficinaPC", "2fa en usb")

            # --- Android hace PULL y verifica la nueva credencial y categorías ---
            st, pull = _http_json(f"{base}/api/v2/sync/pull?after_seq=1&limit=100", "GET", token=phone_token)
            assert st == 200 and len(pull["changes"]) == 1
            ch_item = pull["changes"][0]
            dec = crypto_e2ee.decrypt_vault_record(
                bytes.fromhex(ch_item["ciphertext"]),
                bytes.fromhex(ch_item["nonce"]),
                vek,
                phone_uid,
                ch_item["item_id"],
                int(ch_item["version"]),
            )
            assert dec["sitio_web"] == "github.test"
            assert dec["password"] == "PwdLaptop!2"
            assert dec["categoria"] == "OficinaPC"

            st, cat_res = _http_json(f"{base}/api/v2/vault/custom-categories", "GET", token=phone_token)
            assert st == 200
            cats = crypto_e2ee.decrypt_custom_categories(
                json.dumps(cat_res["encrypted_custom_categories"]),
                vek,
                phone_uid,
            )
            assert "BancosTel" in cats and "OficinaPC" in cats

            # Verificar login Ed25519 normal de Android contra PC también funciona
            _, ch2 = _http_json(f"{base}/api/v2/auth/challenge", "POST", {"username": uname})
            acc_msg2 = f"{DOMAIN_ACCOUNT_AUTH}:{ch2['challenge_id']}:{ch2['challenge_nonce']}:{uname}:{phone_dev_id}:{phone_dev_pub}".encode()
            dev_msg2 = f"{DOMAIN_DEVICE_POP_LOGIN}:{ch2['challenge_id']}:{ch2['challenge_nonce']}:{phone_dev_id}".encode()
            st, lres = _http_json(
                f"{base}/api/v2/auth/login",
                "POST",
                {
                    "username": uname,
                    "challenge_id": ch2["challenge_id"],
                    "device_id": phone_dev_id,
                    "device_name": "POCO 2312FPCA6G",
                    "platform": "android",
                    "device_pub_key": phone_dev_pub,
                    "account_signature": crypto_e2ee.sign_ed25519(acc_priv, acc_msg2).hex(),
                    "device_signature": phone_dev_priv.sign(dev_msg2).hex(),
                },
            )
            assert st == 200 and lres["usuario_id"] == phone_uid
        finally:
            pc_svc.shutdown()


def test_offline_multi_edit_before_first_sync_and_aead_version_self_healing():
    """
    Regresión exacta del fallo real reportado por el usuario:
    1. Si una credencial se crea y edita varias veces offline (`version=3, base_version=0`),
       `SyncEngine.push_mutations` respeta `version=3` y PC/Teléfono descifran sin error.
    2. Si un registro ya quedó estampado con `version=1` teniendo ciphertext cifrado con
       AAD `version=3` (estado exacto de `vault_yeferpan.db`), `DesktopService.login()`
       auto-repara `version=3` tanto en `vault_<user>.db` como en `sync_bridge.db`.
    """
    import sqlite3
    from lockbox_desktop.sync_bridge.models import VaultChange, VaultItem

    with tempfile.TemporaryDirectory(prefix="lockbox_heal_") as tmp:
        pc_svc = DesktopService(data_dir=tmp, bridge_host="127.0.0.1", bridge_port=0, auto_start_bridge=True)
        try:
            base = f"http://127.0.0.1:{pc_svc.bridge_server.actual_port}"
            uname = "heal_user"
            pwd = "HealMasterPassword#2026"
            pc_svc.register_account(uname, pwd)
            uid = pc_svc.usuario_id
            vek = pc_svc._vault.vek_bytes

            # --- Caso 1: PUSH con version=3, base_version=0 (creada y editada 2 veces offline) ---
            item1_id = str(uuid.uuid4())
            ct1, nonce1 = crypto_e2ee.encrypt_vault_record(
                {"sitio_web": "editada-offline.test", "login_user": "u1", "password": "P1!", "categoria": "Bancos", "notas": "v3"},
                vek,
                uid,
                item1_id,
                3,
            )
            session = pc_svc._session_factory()
            try:
                from lockbox_desktop.sync_bridge.sync_engine import SyncEngine
                res = SyncEngine.push_mutations(
                    session,
                    uid,
                    "android_test",
                    [
                        {
                            "client_mutation_id": str(uuid.uuid4()),
                            "item_id": item1_id,
                            "base_version": 0,
                            "version": 3,
                            "nonce": nonce1.hex(),
                            "ciphertext": ct1.hex(),
                            "deleted_at": None,
                        }
                    ],
                )
                session.commit()
                assert res[0]["status"] == "APPLIED"
                assert res[0]["version"] == 3
            finally:
                session.close()

            pc_svc.reconcile_with_local_bridge()
            items_after_push = pc_svc.list_credentials()
            assert any(i["id"] == item1_id and i["version"] == 3 and i["notas"] == "v3" for i in items_after_push)

            # --- Caso 2: Simular registro heredado degradado a version=1 con ciphertext de version=3 ---
            item2_id = str(uuid.uuid4())
            ct2, nonce2 = crypto_e2ee.encrypt_vault_record(
                {"sitio_web": "reparada-aead.test", "login_user": "u2", "password": "P2!", "categoria": "Correo", "notas": "reparado"},
                vek,
                uid,
                item2_id,
                3,
            )
            session = pc_svc._session_factory()
            try:
                from lockbox_desktop.sync_bridge.sync_engine import SyncEngine
                from lockbox_desktop.sync_bridge.models import utc_now
                state = SyncEngine.get_or_create_state(session, uid)
                state.current_seq += 1
                seq2 = int(state.current_seq)
                session.add(
                    VaultItem(
                        id=item2_id,
                        usuario_id=uid,
                        schema_version=1,
                        version=1,  # degradado intencionalmente
                        nonce=nonce2.hex(),
                        ciphertext=ct2.hex(),
                        device_id="android_test",
                        server_seq=seq2,
                        deleted_at=None,
                        server_updated_at=utc_now(),
                    )
                )
                session.add(
                    VaultChange(
                        usuario_id=uid,
                        server_seq=seq2,
                        item_id=item2_id,
                        version=1,  # degradado intencionalmente
                        nonce=nonce2.hex(),
                        ciphertext=ct2.hex(),
                        deleted_at=None,
                        device_id="android_test",
                        created_at=utc_now(),
                    )
                )
                session.commit()
            finally:
                session.close()

            # Cerrar y volver a iniciar sesión en PC: debe auto-reparar item2 tanto en vault como en bridge
            pc_svc.logout()
            pc_svc.login(uname, pwd)
            all_items = pc_svc.list_credentials()
            healed = next((i for i in all_items if i["id"] == item2_id), None)
            assert healed is not None
            assert healed["sitio_web"] == "reparada-aead.test"
            assert healed["password"] == "P2!"
            assert healed["version"] == 3

            # Confirmar persistencia reparada en SQLite local y en sync_bridge.db
            vconn = sqlite3.connect(pc_svc.vault_db_path)
            v_ver = vconn.execute("SELECT version, base_version FROM local_vault_items WHERE id = ?", (item2_id,)).fetchone()
            vconn.close()
            assert v_ver == (3, 3)

            session = pc_svc._session_factory()
            try:
                b_item = session.query(VaultItem).filter(VaultItem.id == item2_id, VaultItem.usuario_id == uid).first()
                assert b_item is not None and int(b_item.version) == 3
            finally:
                session.close()

            # Asegurar que base url responde (puente saludable)
            st, h = _http_json(f"{base}/api/v2/health")
            assert st == 200 and h["status"] == "ok"
        finally:
            pc_svc.shutdown()
