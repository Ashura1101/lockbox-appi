"""
LOCKBOX DESKTOP — MODELOS DEL PUENTE LOCAL (SQLite + SQLAlchemy 2.0)
Zero-Knowledge: ninguna columna almacena contraseñas, sitios, usuarios, notas ni categorías en claro.
"""

from datetime import datetime, timezone
from typing import Optional
import uuid

from sqlalchemy import BigInteger, DateTime, Index, Integer, String, Text, UniqueConstraint
from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column


def utc_now() -> datetime:
    return datetime.now(timezone.utc)


def ensure_utc(dt: Optional[datetime]) -> Optional[datetime]:
    if dt is None:
        return None
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


class Base(DeclarativeBase):
    pass


class VaultState(Base):
    __tablename__ = "e2ee_vault_state"

    usuario_id: Mapped[str] = mapped_column(String(64), primary_key=True)
    current_seq: Mapped[int] = mapped_column(BigInteger, default=0, nullable=False)
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), default=utc_now, onupdate=utc_now, nullable=False
    )


class VaultItem(Base):
    __tablename__ = "e2ee_vault_items"

    id: Mapped[str] = mapped_column(String(64), primary_key=True)
    usuario_id: Mapped[str] = mapped_column(String(64), primary_key=True, index=True)
    schema_version: Mapped[int] = mapped_column(Integer, default=1, nullable=False)
    version: Mapped[int] = mapped_column(Integer, default=1, nullable=False)
    nonce: Mapped[str] = mapped_column(String(32), nullable=False)
    ciphertext: Mapped[str] = mapped_column(Text, nullable=False)
    device_id: Mapped[str] = mapped_column(String(64), nullable=False)
    server_seq: Mapped[int] = mapped_column(BigInteger, nullable=False, index=True)
    deleted_at: Mapped[Optional[datetime]] = mapped_column(DateTime(timezone=True), nullable=True)
    server_updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), default=utc_now, onupdate=utc_now, nullable=False
    )

    __table_args__ = (Index("idx_vault_items_user_seq", "usuario_id", "server_seq"),)


class VaultChange(Base):
    __tablename__ = "e2ee_vault_changes"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    usuario_id: Mapped[str] = mapped_column(String(64), nullable=False, index=True)
    server_seq: Mapped[int] = mapped_column(BigInteger, nullable=False)
    item_id: Mapped[str] = mapped_column(String(64), nullable=False, index=True)
    version: Mapped[int] = mapped_column(Integer, nullable=False)
    nonce: Mapped[str] = mapped_column(String(32), nullable=False)
    ciphertext: Mapped[str] = mapped_column(Text, nullable=False)
    deleted_at: Mapped[Optional[datetime]] = mapped_column(DateTime(timezone=True), nullable=True)
    device_id: Mapped[str] = mapped_column(String(64), nullable=False)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utc_now, nullable=False)

    __table_args__ = (
        UniqueConstraint("usuario_id", "server_seq", name="uq_change_user_seq"),
        Index("idx_change_user_seq", "usuario_id", "server_seq"),
    )


class SyncMutation(Base):
    __tablename__ = "e2ee_sync_mutations"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    mutation_id: Mapped[str] = mapped_column(String(64), nullable=False)
    usuario_id: Mapped[str] = mapped_column(String(64), nullable=False, index=True)
    device_id: Mapped[str] = mapped_column(String(64), nullable=False)
    item_id: Mapped[str] = mapped_column(String(64), nullable=False)
    resulting_version: Mapped[int] = mapped_column(Integer, nullable=False)
    resulting_seq: Mapped[int] = mapped_column(BigInteger, nullable=False)
    status: Mapped[str] = mapped_column(String(20), default="APPLIED", nullable=False)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utc_now, nullable=False)

    __table_args__ = (
        UniqueConstraint("usuario_id", "mutation_id", name="uq_user_mutation"),
        Index("idx_mutation_user_id", "usuario_id", "mutation_id"),
    )


class Device(Base):
    __tablename__ = "e2ee_devices"

    device_id: Mapped[str] = mapped_column(String(64), primary_key=True)
    usuario_id: Mapped[str] = mapped_column(String(64), primary_key=True, index=True)
    device_name: Mapped[str] = mapped_column(String(150), nullable=False)
    platform: Mapped[str] = mapped_column(String(50), nullable=False)
    device_pub_key: Mapped[str] = mapped_column(String(128), nullable=False)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utc_now, nullable=False)
    revoked_at: Mapped[Optional[datetime]] = mapped_column(DateTime(timezone=True), nullable=True)

    __table_args__ = (Index("idx_devices_user", "usuario_id"),)

    @property
    def is_active(self) -> bool:
        return self.revoked_at is None


class AuthChallenge(Base):
    __tablename__ = "e2ee_auth_challenges"

    challenge_id: Mapped[str] = mapped_column(
        String(64), primary_key=True, default=lambda: str(uuid.uuid4())
    )
    username: Mapped[str] = mapped_column(String(150), nullable=False, index=True)
    challenge_nonce: Mapped[str] = mapped_column(String(64), nullable=False)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utc_now, nullable=False)
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), nullable=False)
    consumed_at: Mapped[Optional[datetime]] = mapped_column(DateTime(timezone=True), nullable=True)

    def is_expired(self) -> bool:
        exp = ensure_utc(self.expires_at)
        return exp is not None and utc_now() > exp

    @property
    def is_consumed(self) -> bool:
        return self.consumed_at is not None


class Account(Base):
    __tablename__ = "e2ee_accounts"

    id: Mapped[str] = mapped_column(String(64), primary_key=True, default=lambda: str(uuid.uuid4()))
    username: Mapped[str] = mapped_column(String(150), unique=True, nullable=False, index=True)
    salt_derivacion: Mapped[str] = mapped_column(String(64), nullable=False)
    account_pub_key: Mapped[str] = mapped_column(String(64), nullable=False)
    recovery_pub_key: Mapped[Optional[str]] = mapped_column(String(64), nullable=True)
    auth_version: Mapped[int] = mapped_column(Integer, default=1, nullable=False)
    kdf_algorithm: Mapped[str] = mapped_column(String(30), default="argon2id", nullable=False)
    kdf_memory_cost: Mapped[int] = mapped_column(Integer, default=19456, nullable=False)
    kdf_time_cost: Mapped[int] = mapped_column(Integer, default=2, nullable=False)
    kdf_parallelism: Mapped[int] = mapped_column(Integer, default=1, nullable=False)
    wrapped_vek_master: Mapped[Optional[str]] = mapped_column(Text, nullable=True)
    wrapped_vek_recovery: Mapped[Optional[str]] = mapped_column(Text, nullable=True)
    encrypted_custom_categories: Mapped[Optional[str]] = mapped_column(Text, nullable=True)
    vault_version: Mapped[int] = mapped_column(Integer, default=1, nullable=False)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utc_now, nullable=False)


class RefreshToken(Base):
    __tablename__ = "e2ee_refresh_tokens"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    token_jti: Mapped[str] = mapped_column(String(64), unique=True, nullable=False, index=True)
    token_hash: Mapped[str] = mapped_column(String(64), nullable=False, index=True)
    usuario_id: Mapped[str] = mapped_column(String(64), nullable=False, index=True)
    device_id: Mapped[str] = mapped_column(String(64), nullable=False, index=True)
    family_id: Mapped[str] = mapped_column(String(64), nullable=False, index=True)
    challenge_nonce: Mapped[str] = mapped_column(String(64), nullable=False)
    consumed_at: Mapped[Optional[datetime]] = mapped_column(DateTime(timezone=True), nullable=True)
    revoked_at: Mapped[Optional[datetime]] = mapped_column(DateTime(timezone=True), nullable=True)
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), nullable=False)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utc_now, nullable=False)

    @property
    def is_active(self) -> bool:
        if self.consumed_at is not None or self.revoked_at is not None:
            return False
        exp = ensure_utc(self.expires_at)
        return exp is not None and utc_now() <= exp
