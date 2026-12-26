"""
LOCKBOX DESKTOP — SERVICIO JWT DEL PUENTE LOCAL
"""

from datetime import datetime, timedelta, timezone
from typing import Any, Dict, Optional, Union
import uuid

import jwt


class JwtError(Exception):
    pass


class TokenExpiredError(JwtError):
    pass


class InvalidTokenError(JwtError):
    pass


class JwtService:
    ALGORITHM = "HS256"
    DEFAULT_ACCESS_EXPIRES_DELTA = timedelta(hours=12)
    DEFAULT_REFRESH_EXPIRES_DELTA = timedelta(days=30)

    def __init__(self, secret_key: Union[str, bytes]):
        if not secret_key:
            raise RuntimeError("secret_key es obligatorio para JwtService del puente local.")
        self._secret_key = secret_key

    def create_access_token(
        self,
        usuario_id: str,
        device_id: str,
        expires_delta: Optional[timedelta] = None,
        auth_version: int = 1,
    ) -> str:
        now = datetime.now(timezone.utc)
        exp = now + (expires_delta or self.DEFAULT_ACCESS_EXPIRES_DELTA)
        payload = {
            "sub": str(usuario_id),
            "did": str(device_id),
            "jti": str(uuid.uuid4()),
            "token_type": "access",
            "auth_ver": int(auth_version),
            "iat": int(now.timestamp()),
            "exp": int(exp.timestamp()),
        }
        return jwt.encode(payload, self._secret_key, algorithm=self.ALGORITHM)

    def create_refresh_token(
        self,
        usuario_id: str,
        device_id: str,
        family_id: Optional[str] = None,
        expires_delta: Optional[timedelta] = None,
        auth_version: int = 1,
    ) -> Dict[str, Any]:
        now = datetime.now(timezone.utc)
        exp = now + (expires_delta or self.DEFAULT_REFRESH_EXPIRES_DELTA)
        token_jti = str(uuid.uuid4())
        fam_id = family_id or str(uuid.uuid4())
        payload = {
            "sub": str(usuario_id),
            "did": str(device_id),
            "jti": token_jti,
            "family_id": fam_id,
            "token_type": "refresh",
            "auth_ver": int(auth_version),
            "iat": int(now.timestamp()),
            "exp": int(exp.timestamp()),
        }
        token = jwt.encode(payload, self._secret_key, algorithm=self.ALGORITHM)
        return {
            "token": token,
            "jti": token_jti,
            "family_id": fam_id,
            "expires_at": exp,
        }

    def decode_and_validate(self, token: str, expected_type: Optional[str] = None) -> Dict[str, Any]:
        if not token or not isinstance(token, str):
            raise InvalidTokenError("Token ausente o en formato inválido")
        try:
            payload = jwt.decode(
                token,
                self._secret_key,
                algorithms=[self.ALGORITHM],
                options={"require": ["exp", "iat", "sub", "did", "jti", "token_type"]},
            )
        except jwt.ExpiredSignatureError as e:
            raise TokenExpiredError("El token ha expirado") from e
        except (jwt.InvalidSignatureError, jwt.DecodeError, jwt.PyJWTError) as e:
            raise InvalidTokenError(f"Token JWT inválido: {e}") from e

        if expected_type and payload.get("token_type") != expected_type:
            raise InvalidTokenError(
                f"Tipo de token incorrecto: esperado '{expected_type}', recibido '{payload.get('token_type')}'"
            )
        return payload
