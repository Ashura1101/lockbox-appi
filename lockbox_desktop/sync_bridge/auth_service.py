"""
LOCKBOX DESKTOP — SERVICIO DE AUTENTICACIÓN DEL PUENTE LOCAL (Ed25519)
Sin dependencias de `app_db.py` ni PostgreSQL.
Soporta `client_usuario_id` en `register_account` para conservar el UUID exacto
de una bóveda creada previamente offline en Android (preservando sus AAD).
"""

from datetime import timedelta
import hashlib
import hmac
import json
import secrets
from typing import Any, Dict, List, Optional
import uuid

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric import ed25519
from sqlalchemy import and_, select, update
from sqlalchemy.orm import Session

from .jwt_service import JwtService, TokenExpiredError
from .models import Account, AuthChallenge, Device, RefreshToken, VaultState, ensure_utc, utc_now


DOMAIN_ACCOUNT_AUTH = "LOCKBOX_ACCOUNT_AUTH_V2"
DOMAIN_ACCOUNT_REGISTER = "LOCKBOX_ACCOUNT_REGISTER_V2"
DOMAIN_ACCOUNT_ENROLL = "LOCKBOX_ACCOUNT_ENROLL_V2"
DOMAIN_ACCOUNT_RECOVER = "LOCKBOX_ACCOUNT_RECOVER_V2"
DOMAIN_DEVICE_POP_LOGIN = "LOCKBOX_DEVICE_POP_V2"
DOMAIN_DEVICE_POP_REFRESH = "LOCKBOX_DEVICE_REFRESH_V2"


class AuthServiceError(Exception):
    pass


class AccountAlreadyExistsError(AuthServiceError):
    pass


class ChallengeError(AuthServiceError):
    pass


class ChallengeExpiredError(ChallengeError):
    pass


class ChallengeReplayError(ChallengeError):
    pass


class SignatureVerificationError(AuthServiceError):
    pass


class DeviceRevokedError(AuthServiceError):
    pass


class DeviceNotRegisteredError(AuthServiceError):
    pass


class TokenReuseError(AuthServiceError):
    pass


class AuthService:
    CHALLENGE_TTL = timedelta(minutes=3)
    DUMMY_SALT_PEPPER = b"lockbox_synthetic_salt_constant_pepper_v2"

    @classmethod
    def _verify_ed25519(cls, pub_key_hex: str, message: bytes, signature_hex: str) -> bool:
        try:
            pub_bytes = bytes.fromhex(pub_key_hex.strip())
            sig_bytes = bytes.fromhex(signature_hex.strip())
            if len(pub_bytes) != 32 or len(sig_bytes) != 64:
                return False
            ed25519.Ed25519PublicKey.from_public_bytes(pub_bytes).verify(sig_bytes, message)
            return True
        except (ValueError, InvalidSignature, Exception):
            return False

    @classmethod
    def _issue_tokens(
        cls,
        session: Session,
        jwt_service: JwtService,
        account: Account,
        device_id: str,
        family_id: Optional[str] = None,
    ) -> Dict[str, Any]:
        access_token = jwt_service.create_access_token(
            usuario_id=account.id,
            device_id=device_id,
            auth_version=account.auth_version,
        )
        refresh_data = jwt_service.create_refresh_token(
            usuario_id=account.id,
            device_id=device_id,
            family_id=family_id,
            auth_version=account.auth_version,
        )
        next_refresh_challenge = secrets.token_hex(32)
        token_hash = hashlib.sha256(refresh_data["token"].encode("utf-8")).hexdigest()
        session.add(
            RefreshToken(
                token_jti=refresh_data["jti"],
                token_hash=token_hash,
                usuario_id=account.id,
                device_id=device_id,
                family_id=refresh_data["family_id"],
                challenge_nonce=next_refresh_challenge,
                consumed_at=None,
                revoked_at=None,
                expires_at=refresh_data["expires_at"],
                created_at=utc_now(),
            )
        )
        session.flush()
        return {
            "access_token": access_token,
            "refresh_token": refresh_data["token"],
            "refresh_challenge": next_refresh_challenge,
            "token_type": "Bearer",
            "expires_in": int(jwt_service.DEFAULT_ACCESS_EXPIRES_DELTA.total_seconds()),
        }

    @classmethod
    def _consume_challenge(cls, session: Session, challenge_id: str, username: str) -> AuthChallenge:
        challenge = session.execute(
            select(AuthChallenge).where(AuthChallenge.challenge_id == challenge_id.strip())
        ).scalar_one_or_none()
        if challenge is None:
            raise ChallengeError("Desafío no encontrado")
        if challenge.is_consumed:
            raise ChallengeReplayError("El desafío ya fue utilizado")
        if challenge.is_expired():
            raise ChallengeExpiredError("El desafío ha expirado")
        if challenge.username != username:
            raise ChallengeError("El usuario no corresponde al desafío")

        now = utc_now()
        cas = session.execute(
            update(AuthChallenge)
            .where(
                and_(
                    AuthChallenge.challenge_id == challenge.challenge_id,
                    AuthChallenge.consumed_at.is_(None),
                )
            )
            .values(consumed_at=now)
        )
        if cas.rowcount == 0:
            raise ChallengeReplayError("El desafío ya fue utilizado")
        challenge.consumed_at = now
        session.flush()
        return challenge

    @classmethod
    def create_challenge(cls, session: Session, username: str) -> Dict[str, Any]:
        uname_clean = username.strip().lower()
        if not uname_clean:
            raise ChallengeError("El nombre de usuario es obligatorio")

        account = session.execute(
            select(Account).where(Account.username == uname_clean)
        ).scalar_one_or_none()
        if account is not None:
            salt_hex = account.salt_derivacion
            kdf_params = {
                "algorithm": account.kdf_algorithm,
                "memory_cost": account.kdf_memory_cost,
                "time_cost": account.kdf_time_cost,
                "parallelism": account.kdf_parallelism,
                "hash_len": 32,
            }
        else:
            h = hmac.new(cls.DUMMY_SALT_PEPPER, uname_clean.encode("utf-8"), hashlib.sha256)
            salt_hex = h.hexdigest()[:32]
            kdf_params = {
                "algorithm": "argon2id",
                "memory_cost": 19456,
                "time_cost": 2,
                "parallelism": 1,
                "hash_len": 32,
            }

        challenge_id = str(uuid.uuid4())
        nonce_hex = secrets.token_hex(32)
        now = utc_now()
        expires_at = now + cls.CHALLENGE_TTL
        session.add(
            AuthChallenge(
                challenge_id=challenge_id,
                username=uname_clean,
                challenge_nonce=nonce_hex,
                created_at=now,
                expires_at=expires_at,
                consumed_at=None,
            )
        )
        session.flush()
        return {
            "challenge_id": challenge_id,
            "challenge_nonce": nonce_hex,
            "expires_at": expires_at.isoformat(),
            "salt": salt_hex,
            "kdf_params": kdf_params,
        }

    @classmethod
    def create_register_challenge(cls, session: Session, username: str) -> Dict[str, Any]:
        uname_clean = username.strip().lower()
        if not uname_clean:
            raise ChallengeError("El nombre de usuario es obligatorio")

        existing = session.execute(
            select(Account).where(Account.username == uname_clean)
        ).scalar_one_or_none()
        if existing is not None:
            raise AccountAlreadyExistsError(f"El usuario '{uname_clean}' ya está registrado")

        challenge_id = str(uuid.uuid4())
        nonce_hex = secrets.token_hex(32)
        now = utc_now()
        expires_at = now + cls.CHALLENGE_TTL
        session.add(
            AuthChallenge(
                challenge_id=challenge_id,
                username=uname_clean,
                challenge_nonce=nonce_hex,
                created_at=now,
                expires_at=expires_at,
                consumed_at=None,
            )
        )
        session.flush()
        return {
            "challenge_id": challenge_id,
            "challenge_nonce": nonce_hex,
            "expires_at": expires_at.isoformat(),
        }

    @classmethod
    def register_account(
        cls,
        session: Session,
        jwt_service: JwtService,
        username: str,
        challenge_id: str,
        salt: str,
        kdf_params: Dict[str, Any],
        account_pub_key: str,
        wrapped_vek_master: str,
        wrapped_vek_recovery: str,
        device_id: str,
        device_name: str,
        platform: str,
        device_pub_key: str,
        account_signature: str,
        device_signature: str,
        recovery_pub_key: Optional[str] = None,
        client_usuario_id: Optional[str] = None,
    ) -> Dict[str, Any]:
        uname_clean = username.strip().lower()
        dev_id_clean = device_id.strip()

        required = [
            uname_clean,
            challenge_id,
            salt,
            account_pub_key,
            wrapped_vek_master,
            wrapped_vek_recovery,
            dev_id_clean,
            device_pub_key,
            account_signature,
            device_signature,
        ]
        if not all(required):
            raise AuthServiceError("Faltan campos obligatorios para el registro")

        challenge = cls._consume_challenge(session, challenge_id, uname_clean)

        existing = session.execute(
            select(Account).where(Account.username == uname_clean)
        ).scalar_one_or_none()
        if existing is not None:
            raise AccountAlreadyExistsError(f"El usuario '{uname_clean}' ya existe")

        canonical_acc_msg = (
            f"{DOMAIN_ACCOUNT_REGISTER}:{challenge.challenge_id}:{challenge.challenge_nonce}:"
            f"{uname_clean}:{account_pub_key.strip().lower()}:{dev_id_clean}:{device_pub_key.strip().lower()}"
        ).encode("utf-8")
        if not cls._verify_ed25519(account_pub_key, canonical_acc_msg, account_signature):
            raise SignatureVerificationError("Firma de cuenta inválida")

        canonical_dev_msg = (
            f"{DOMAIN_DEVICE_POP_LOGIN}:{challenge.challenge_id}:{challenge.challenge_nonce}:{dev_id_clean}"
        ).encode("utf-8")
        if not cls._verify_ed25519(device_pub_key, canonical_dev_msg, device_signature):
            raise SignatureVerificationError("Firma de dispositivo inválida")

        new_account_id: str
        if client_usuario_id and str(client_usuario_id).strip():
            try:
                parsed_uid = str(uuid.UUID(str(client_usuario_id).strip())).lower()
            except ValueError:
                raise AuthServiceError("usuario_id proporcionado no es un UUID válido")
            collision = session.execute(
                select(Account).where(Account.id == parsed_uid)
            ).scalar_one_or_none()
            if collision is not None:
                raise AccountAlreadyExistsError("El usuario_id ya existe en el puente local")
            new_account_id = parsed_uid
        else:
            new_account_id = str(uuid.uuid4())

        account = Account(
            id=new_account_id,
            username=uname_clean,
            salt_derivacion=salt.strip(),
            account_pub_key=account_pub_key.strip().lower(),
            recovery_pub_key=recovery_pub_key.strip().lower() if recovery_pub_key else None,
            kdf_algorithm=str(kdf_params.get("algorithm", "argon2id")),
            kdf_memory_cost=int(kdf_params.get("memory_cost", 19456)),
            kdf_time_cost=int(kdf_params.get("time_cost", 2)),
            kdf_parallelism=int(kdf_params.get("parallelism", 1)),
            wrapped_vek_master=wrapped_vek_master.strip(),
            wrapped_vek_recovery=wrapped_vek_recovery.strip(),
            vault_version=1,
            auth_version=1,
            created_at=utc_now(),
        )
        session.add(account)

        session.add(
            Device(
                device_id=dev_id_clean,
                usuario_id=new_account_id,
                device_name=device_name.strip() or "Dispositivo Principal",
                platform=platform.strip() or "android",
                device_pub_key=device_pub_key.strip().lower(),
                created_at=utc_now(),
                revoked_at=None,
            )
        )
        session.add(VaultState(usuario_id=new_account_id, current_seq=0, updated_at=utc_now()))
        session.flush()

        tokens = cls._issue_tokens(session, jwt_service, account, dev_id_clean)
        return {
            "status": "REGISTERED",
            "usuario_id": new_account_id,
            "username": uname_clean,
            "device_id": dev_id_clean,
            **tokens,
        }

    @classmethod
    def verify_login(
        cls,
        session: Session,
        jwt_service: JwtService,
        username: str,
        challenge_id: str,
        device_id: str,
        device_name: str,
        platform: str,
        device_pub_key: str,
        account_signature: str,
        device_signature: str,
    ) -> Dict[str, Any]:
        uname_clean = username.strip().lower()
        dev_id_clean = device_id.strip()
        if not uname_clean or not challenge_id or not dev_id_clean or not device_pub_key:
            raise AuthServiceError("Faltan campos obligatorios")

        challenge = cls._consume_challenge(session, challenge_id, uname_clean)
        account = session.execute(
            select(Account).where(Account.username == uname_clean)
        ).scalar_one_or_none()
        if account is None:
            raise AuthServiceError("Credenciales inválidas")

        canonical_acc_msg = (
            f"{DOMAIN_ACCOUNT_AUTH}:{challenge.challenge_id}:{challenge.challenge_nonce}:"
            f"{uname_clean}:{dev_id_clean}:{device_pub_key.strip().lower()}"
        ).encode("utf-8")
        if not cls._verify_ed25519(account.account_pub_key, canonical_acc_msg, account_signature):
            raise SignatureVerificationError("Firma de cuenta inválida")

        canonical_dev_msg = (
            f"{DOMAIN_DEVICE_POP_LOGIN}:{challenge.challenge_id}:{challenge.challenge_nonce}:{dev_id_clean}"
        ).encode("utf-8")
        if not cls._verify_ed25519(device_pub_key, canonical_dev_msg, device_signature):
            raise SignatureVerificationError("Firma de dispositivo inválida")

        device = session.execute(
            select(Device).where(
                and_(Device.usuario_id == account.id, Device.device_id == dev_id_clean)
            )
        ).scalar_one_or_none()
        if device is not None:
            if not device.is_active:
                raise DeviceRevokedError(f"El dispositivo '{dev_id_clean}' está revocado")
            if device.device_pub_key.lower() != device_pub_key.strip().lower():
                raise AuthServiceError("La clave pública no coincide con el dispositivo registrado")
        else:
            session.add(
                Device(
                    device_id=dev_id_clean,
                    usuario_id=account.id,
                    device_name=device_name.strip() or "Dispositivo Vinculado",
                    platform=platform.strip() or "general",
                    device_pub_key=device_pub_key.strip().lower(),
                    created_at=utc_now(),
                    revoked_at=None,
                )
            )
            session.flush()

        tokens = cls._issue_tokens(session, jwt_service, account, dev_id_clean)
        return {
            "usuario_id": account.id,
            "device_id": dev_id_clean,
            **tokens,
        }

    @classmethod
    def enroll_device(
        cls,
        session: Session,
        jwt_service: JwtService,
        username: str,
        challenge_id: str,
        device_id: str,
        device_name: str,
        platform: str,
        device_pub_key: str,
        account_signature: str,
        device_signature: str,
    ) -> Dict[str, Any]:
        uname_clean = username.strip().lower()
        dev_id_clean = device_id.strip()
        challenge = cls._consume_challenge(session, challenge_id, uname_clean)

        account = session.execute(
            select(Account).where(Account.username == uname_clean)
        ).scalar_one_or_none()
        if account is None:
            raise AuthServiceError("Cuenta no encontrada")

        canonical_enroll_msg = (
            f"{DOMAIN_ACCOUNT_ENROLL}:{challenge.challenge_id}:{challenge.challenge_nonce}:"
            f"{uname_clean}:{dev_id_clean}:{device_pub_key.strip().lower()}"
        ).encode("utf-8")
        if not cls._verify_ed25519(account.account_pub_key, canonical_enroll_msg, account_signature):
            raise SignatureVerificationError("Firma de cuenta inválida")

        canonical_dev_msg = (
            f"{DOMAIN_DEVICE_POP_LOGIN}:{challenge.challenge_id}:{challenge.challenge_nonce}:{dev_id_clean}"
        ).encode("utf-8")
        if not cls._verify_ed25519(device_pub_key, canonical_dev_msg, device_signature):
            raise SignatureVerificationError("Firma de dispositivo inválida")

        device = session.execute(
            select(Device).where(
                and_(Device.usuario_id == account.id, Device.device_id == dev_id_clean)
            )
        ).scalar_one_or_none()
        if device is not None:
            if not device.is_active:
                raise DeviceRevokedError(f"El dispositivo '{dev_id_clean}' está revocado")
            if device.device_pub_key.lower() != device_pub_key.strip().lower():
                raise AuthServiceError("Clave pública de dispositivo inconsistente")
            device.device_name = device_name.strip() or device.device_name
            device.platform = platform.strip() or device.platform
        else:
            session.add(
                Device(
                    device_id=dev_id_clean,
                    usuario_id=account.id,
                    device_name=device_name.strip() or "Dispositivo Adicional",
                    platform=platform.strip() or "general",
                    device_pub_key=device_pub_key.strip().lower(),
                    created_at=utc_now(),
                    revoked_at=None,
                )
            )
        session.flush()

        tokens = cls._issue_tokens(session, jwt_service, account, dev_id_clean)
        return {
            "status": "ENROLLED",
            "usuario_id": account.id,
            "device_id": dev_id_clean,
            **tokens,
            "vault_metadata": cls.get_vault_metadata(session, account.id),
        }

    @classmethod
    def refresh_session(
        cls,
        session: Session,
        jwt_service: JwtService,
        refresh_token_str: str,
        device_signature: str,
    ) -> Dict[str, Any]:
        payload = jwt_service.decode_and_validate(refresh_token_str, expected_type="refresh")
        token_jti = payload["jti"]
        usuario_id = payload["sub"]
        device_id = payload["did"]
        family_id = payload["family_id"]

        record = session.execute(
            select(RefreshToken).where(RefreshToken.token_jti == token_jti)
        ).scalar_one_or_none()
        if record is None:
            raise AuthServiceError("Refresh token no registrado")
        if record.consumed_at is not None:
            session.execute(
                update(RefreshToken)
                .where(RefreshToken.family_id == family_id)
                .values(revoked_at=utc_now())
            )
            session.commit()
            raise TokenReuseError("Reuso de refresh token detectado; sesión revocada.")
        if record.revoked_at is not None:
            raise AuthServiceError("Refresh token revocado")
        if record.expires_at and utc_now() > ensure_utc(record.expires_at):
            raise TokenExpiredError("Refresh token expirado")

        device = session.execute(
            select(Device).where(
                and_(Device.usuario_id == usuario_id, Device.device_id == device_id)
            )
        ).scalar_one_or_none()
        if device is None or not device.is_active:
            raise DeviceRevokedError(f"Dispositivo '{device_id}' revocado")

        canonical_msg = (
            f"{DOMAIN_DEVICE_POP_REFRESH}:{record.token_jti}:{record.challenge_nonce}:{record.device_id}"
        ).encode("utf-8")
        if not cls._verify_ed25519(device.device_pub_key, canonical_msg, device_signature):
            raise SignatureVerificationError("Firma PoP de refresh inválida")

        cas = session.execute(
            update(RefreshToken)
            .where(and_(RefreshToken.token_jti == token_jti, RefreshToken.consumed_at.is_(None)))
            .values(consumed_at=utc_now())
        )
        if cas.rowcount == 0:
            raise TokenReuseError("Reuso concurrente de refresh token detectado")

        account = session.execute(
            select(Account).where(Account.id == usuario_id)
        ).scalar_one_or_none()
        if account is None:
            raise AuthServiceError("Cuenta no encontrada")
        if account.auth_version > int(payload.get("auth_ver", 1)):
            raise TokenExpiredError("Sesión invalidada tras recuperación")

        return cls._issue_tokens(session, jwt_service, account, device_id, family_id=family_id)

    @classmethod
    def get_vault_metadata(cls, session: Session, usuario_id: str) -> Dict[str, Any]:
        account = session.execute(
            select(Account).where(Account.id == usuario_id)
        ).scalar_one_or_none()
        if account is None:
            raise AuthServiceError("Cuenta no encontrada")
        return {
            "usuario_id": account.id,
            "username": account.username,
            "salt": account.salt_derivacion,
            "account_pub_key": account.account_pub_key,
            "recovery_pub_key": account.recovery_pub_key,
            "kdf_params": {
                "algorithm": account.kdf_algorithm,
                "memory_cost": account.kdf_memory_cost,
                "time_cost": account.kdf_time_cost,
                "parallelism": account.kdf_parallelism,
            },
            "wrapped_vek_master": account.wrapped_vek_master,
            "wrapped_vek_recovery": account.wrapped_vek_recovery,
            "encrypted_custom_categories": account.encrypted_custom_categories,
            "vault_version": account.vault_version,
        }

    @classmethod
    def list_devices(cls, session: Session, usuario_id: str) -> List[Dict[str, Any]]:
        devices = (
            session.execute(
                select(Device)
                .where(Device.usuario_id == usuario_id)
                .order_by(Device.created_at.desc())
            )
            .scalars()
            .all()
        )
        return [
            {
                "device_id": d.device_id,
                "device_name": d.device_name,
                "platform": d.platform,
                "device_pub_key": d.device_pub_key,
                "created_at": d.created_at.isoformat() if d.created_at else None,
                "revoked_at": d.revoked_at.isoformat() if d.revoked_at else None,
                "is_active": d.is_active,
            }
            for d in devices
        ]

    @classmethod
    def revoke_device(cls, session: Session, usuario_id: str, device_id: str) -> Dict[str, Any]:
        device = session.execute(
            select(Device).where(
                and_(Device.usuario_id == usuario_id, Device.device_id == device_id.strip())
            )
        ).scalar_one_or_none()
        if device is None:
            raise DeviceNotRegisteredError(f"Dispositivo '{device_id}' no encontrado")

        now = utc_now()
        if device.revoked_at is None:
            device.revoked_at = now
        session.execute(
            update(RefreshToken)
            .where(
                and_(
                    RefreshToken.usuario_id == usuario_id,
                    RefreshToken.device_id == device_id.strip(),
                )
            )
            .values(revoked_at=now)
        )
        session.flush()
        return {
            "status": "REVOKED",
            "device_id": device.device_id,
            "revoked_at": device.revoked_at.isoformat(),
        }

    @classmethod
    def create_recover_challenge(cls, session: Session, username: str) -> Dict[str, Any]:
        uname_clean = username.strip().lower()
        if not uname_clean:
            raise ChallengeError("El nombre de usuario es obligatorio")

        account = session.execute(
            select(Account).where(Account.username == uname_clean)
        ).scalar_one_or_none()
        challenge_id = str(uuid.uuid4())
        nonce_hex = secrets.token_hex(32)
        now = utc_now()
        expires_at = now + cls.CHALLENGE_TTL
        session.add(
            AuthChallenge(
                challenge_id=challenge_id,
                username=uname_clean,
                challenge_nonce=nonce_hex,
                created_at=now,
                expires_at=expires_at,
                consumed_at=None,
            )
        )
        session.flush()

        if account is not None:
            wrapped_recovery = account.wrapped_vek_recovery
        else:
            h = hmac.new(cls.DUMMY_SALT_PEPPER, uname_clean.encode("utf-8"), hashlib.sha256).hexdigest()
            wrapped_recovery = json.dumps({"nonce": h[:24], "ciphertext": h[24:] + "dummy"})

        return {
            "challenge_id": challenge_id,
            "challenge_nonce": nonce_hex,
            "expires_at": expires_at.isoformat(),
            "username": uname_clean,
            "wrapped_vek_recovery": wrapped_recovery,
        }

    @classmethod
    def recover_account(
        cls,
        session: Session,
        username: str,
        challenge_id: str,
        new_account_pub_key: str,
        new_salt: str,
        new_kdf_params: Dict[str, Any],
        new_wrapped_vek_master: str,
        recovery_signature: str,
    ) -> Dict[str, Any]:
        uname_clean = username.strip().lower()
        challenge = cls._consume_challenge(session, challenge_id, uname_clean)

        account = session.execute(
            select(Account).where(Account.username == uname_clean)
        ).scalar_one_or_none()
        if account is None:
            raise AuthServiceError("Cuenta no encontrada")
        if not account.recovery_pub_key:
            raise AuthServiceError("La cuenta no tiene clave de recuperación configurada")

        canonical_msg = (
            f"{DOMAIN_ACCOUNT_RECOVER}:{challenge.challenge_id}:{challenge.challenge_nonce}:"
            f"{uname_clean}:{new_account_pub_key.strip().lower()}:{new_salt.strip()}:"
            f"{new_wrapped_vek_master.strip()}"
        ).encode("utf-8")
        if not cls._verify_ed25519(account.recovery_pub_key, canonical_msg, recovery_signature):
            raise SignatureVerificationError("Firma de recuperación inválida")

        now = utc_now()
        account.account_pub_key = new_account_pub_key.strip().lower()
        account.salt_derivacion = new_salt.strip()
        account.kdf_algorithm = str(new_kdf_params.get("algorithm", "argon2id"))
        account.kdf_memory_cost = int(new_kdf_params.get("memory_cost", 19456))
        account.kdf_time_cost = int(new_kdf_params.get("time_cost", 2))
        account.kdf_parallelism = int(new_kdf_params.get("parallelism", 1))
        account.wrapped_vek_master = new_wrapped_vek_master.strip()
        account.auth_version += 1

        session.execute(
            update(RefreshToken)
            .where(RefreshToken.usuario_id == account.id)
            .values(revoked_at=now)
        )
        session.flush()
        return {
            "status": "RECOVERED",
            "usuario_id": account.id,
            "username": account.username,
            "auth_version": account.auth_version,
            "message": "Bóveda recuperada con éxito.",
        }
