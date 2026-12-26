"""
LOCKBOX DESKTOP — ADAPTADOR JWT DEL PUENTE LOCAL
"""

from dataclasses import dataclass
from typing import Any, Dict, Optional

from flask import Request
from sqlalchemy import and_, select
from sqlalchemy.orm import Session

from .jwt_service import InvalidTokenError, JwtError, JwtService, TokenExpiredError
from .models import Account, Device


class AuthError(Exception):
    pass


class UnauthorizedError(AuthError):
    pass


class DeviceRevokedError(AuthError):
    pass


class DeviceNotRegisteredError(AuthError):
    pass


@dataclass
class AuthContext:
    usuario_id: str
    device_id: str
    metadata: Optional[Dict[str, Any]] = None


class JwtAuthAdapter:
    def __init__(self, jwt_service: JwtService):
        self._jwt_service = jwt_service

    def authenticate_request(self, request: Request, session: Session) -> AuthContext:
        auth_header = request.headers.get("Authorization", "").strip()
        if not auth_header or not auth_header.startswith("Bearer "):
            raise UnauthorizedError("Cabecera Authorization Bearer ausente o inválida")

        token = auth_header[7:].strip()
        if not token:
            raise UnauthorizedError("Token vacío")

        try:
            payload = self._jwt_service.decode_and_validate(token, expected_type="access")
        except TokenExpiredError as e:
            raise UnauthorizedError("Token de acceso expirado") from e
        except (InvalidTokenError, JwtError) as e:
            raise UnauthorizedError(f"Token JWT inválido: {e}") from e

        usuario_id = payload.get("sub")
        device_id = payload.get("did")
        if not usuario_id or not device_id:
            raise UnauthorizedError("Claims 'sub' o 'did' ausentes")

        device = session.execute(
            select(Device).where(
                and_(Device.usuario_id == usuario_id, Device.device_id == device_id)
            )
        ).scalar_one_or_none()
        if device is None:
            raise DeviceNotRegisteredError(f"Dispositivo '{device_id}' no registrado")
        if not device.is_active:
            raise DeviceRevokedError(f"Dispositivo '{device_id}' revocado")

        token_auth_ver = int(payload.get("auth_ver", 1))
        account = session.execute(
            select(Account).where(Account.id == usuario_id)
        ).scalar_one_or_none()
        if account is not None and account.auth_version > token_auth_ver:
            raise UnauthorizedError("Sesión invalidada tras recuperación de cuenta")

        return AuthContext(
            usuario_id=str(usuario_id),
            device_id=str(device_id),
            metadata=payload,
        )
