"""
LOCKBOX DESKTOP — MOTOR TRANSACCIONAL DE SINCRONIZACIÓN (CAS + DELTA LOG)
"""

from datetime import datetime
from typing import Any, Dict, List, Optional

from sqlalchemy import and_, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from .models import SyncMutation, VaultChange, VaultItem, VaultState, utc_now


class SyncEngine:
    @staticmethod
    def _parse_datetime(dt_str: Optional[str]) -> Optional[datetime]:
        if not dt_str:
            return None
        if isinstance(dt_str, datetime):
            return dt_str
        try:
            return datetime.fromisoformat(str(dt_str).replace("Z", "+00:00"))
        except Exception:
            return utc_now()

    @classmethod
    def get_or_create_state(cls, session: Session, usuario_id: str) -> VaultState:
        while True:
            state = session.execute(
                select(VaultState).where(VaultState.usuario_id == usuario_id)
            ).scalar_one_or_none()
            if state is not None:
                return state
            try:
                with session.begin_nested():
                    new_state = VaultState(usuario_id=usuario_id, current_seq=0, updated_at=utc_now())
                    session.add(new_state)
                    session.flush()
                return new_state
            except IntegrityError:
                continue

    @classmethod
    def push_mutations(
        cls,
        session: Session,
        usuario_id: str,
        device_id: str,
        mutations: List[Dict[str, Any]],
    ) -> List[Dict[str, Any]]:
        results: List[Dict[str, Any]] = []
        if not mutations:
            return results

        state = cls.get_or_create_state(session, usuario_id)

        for mut in mutations:
            client_mutation_id = str(mut.get("client_mutation_id", "")).strip()
            item_id = str(mut.get("item_id", "")).strip()
            base_version = mut.get("base_version")
            client_version = mut.get("version")
            nonce = str(mut.get("nonce", "")).strip()
            ciphertext = str(mut.get("ciphertext", "")).strip()
            deleted_at_raw = mut.get("deleted_at")
            schema_version = int(mut.get("schema_version", 1))

            if not client_mutation_id:
                results.append({"status": "INVALID", "item_id": item_id or None, "error": "client_mutation_id requerido"})
                continue
            if not item_id or not nonce or not ciphertext or base_version is None:
                results.append({"status": "INVALID", "client_mutation_id": client_mutation_id, "item_id": item_id or None, "error": "Campos obligatorios faltantes"})
                continue
            if not isinstance(base_version, int) or base_version < 0:
                results.append({"status": "INVALID", "client_mutation_id": client_mutation_id, "item_id": item_id, "error": "base_version inválido"})
                continue

            existing_mut = session.execute(
                select(SyncMutation).where(
                    and_(
                        SyncMutation.usuario_id == usuario_id,
                        SyncMutation.mutation_id == client_mutation_id,
                    )
                )
            ).scalar_one_or_none()
            if existing_mut is not None:
                results.append({
                    "status": existing_mut.status,
                    "client_mutation_id": client_mutation_id,
                    "item_id": existing_mut.item_id,
                    "version": existing_mut.resulting_version,
                    "server_seq": existing_mut.resulting_seq,
                    "is_idempotent_replay": True,
                })
                continue

            existing_item = session.execute(
                select(VaultItem).where(
                    and_(VaultItem.usuario_id == usuario_id, VaultItem.id == item_id)
                )
            ).scalar_one_or_none()
            deleted_at_dt = cls._parse_datetime(deleted_at_raw)

            if existing_item is None:
                if base_version != 0:
                    results.append({
                        "status": "CONFLICT",
                        "client_mutation_id": client_mutation_id,
                        "item_id": item_id,
                        "error": "Registro inexistente pero base_version > 0",
                        "server_item": None,
                    })
                    continue
                if client_version is not None:
                    if not isinstance(client_version, int) or isinstance(client_version, bool) or client_version < 1:
                        results.append({
                            "status": "INVALID",
                            "client_mutation_id": client_mutation_id,
                            "item_id": item_id,
                            "error": "version debe ser un entero >= 1",
                        })
                        continue
                    new_version = client_version
                else:
                    new_version = 1
            else:
                if base_version != existing_item.version:
                    results.append({
                        "status": "CONFLICT",
                        "client_mutation_id": client_mutation_id,
                        "item_id": item_id,
                        "error": f"Conflicto de versión: base={base_version} != server={existing_item.version}",
                        "server_item": {
                            "id": existing_item.id,
                            "version": existing_item.version,
                            "nonce": existing_item.nonce,
                            "ciphertext": existing_item.ciphertext,
                            "deleted_at": existing_item.deleted_at.isoformat() if existing_item.deleted_at else None,
                            "server_seq": existing_item.server_seq,
                        },
                    })
                    continue
                if client_version is not None:
                    if (
                        not isinstance(client_version, int)
                        or isinstance(client_version, bool)
                        or client_version <= existing_item.version
                    ):
                        results.append({
                            "status": "INVALID",
                            "client_mutation_id": client_mutation_id,
                            "item_id": item_id,
                            "error": f"version debe ser > server_version ({existing_item.version})",
                        })
                        continue
                    new_version = client_version
                else:
                    new_version = existing_item.version + 1

            state.current_seq += 1
            new_seq = state.current_seq
            now = utc_now()

            if existing_item is None:
                session.add(
                    VaultItem(
                        id=item_id,
                        usuario_id=usuario_id,
                        schema_version=schema_version,
                        version=new_version,
                        nonce=nonce,
                        ciphertext=ciphertext,
                        device_id=device_id,
                        server_seq=new_seq,
                        deleted_at=deleted_at_dt,
                        server_updated_at=now,
                    )
                )
            else:
                existing_item.schema_version = schema_version
                existing_item.version = new_version
                existing_item.nonce = nonce
                existing_item.ciphertext = ciphertext
                existing_item.device_id = device_id
                existing_item.server_seq = new_seq
                existing_item.deleted_at = deleted_at_dt
                existing_item.server_updated_at = now

            session.add(
                VaultChange(
                    usuario_id=usuario_id,
                    server_seq=new_seq,
                    item_id=item_id,
                    version=new_version,
                    nonce=nonce,
                    ciphertext=ciphertext,
                    deleted_at=deleted_at_dt,
                    device_id=device_id,
                    created_at=now,
                )
            )
            session.add(
                SyncMutation(
                    mutation_id=client_mutation_id,
                    usuario_id=usuario_id,
                    device_id=device_id,
                    item_id=item_id,
                    resulting_version=new_version,
                    resulting_seq=new_seq,
                    status="APPLIED",
                    created_at=now,
                )
            )
            results.append({
                "status": "APPLIED",
                "client_mutation_id": client_mutation_id,
                "item_id": item_id,
                "version": new_version,
                "server_seq": new_seq,
            })
            session.flush()

        return results

    @classmethod
    def pull_changes(
        cls,
        session: Session,
        usuario_id: str,
        after_seq: int = 0,
        limit: int = 100,
    ) -> Dict[str, Any]:
        limit = max(1, min(int(limit), 500))
        after_seq = max(0, int(after_seq))
        state = cls.get_or_create_state(session, usuario_id)
        current_seq = state.current_seq

        changes = (
            session.execute(
                select(VaultChange)
                .where(
                    and_(
                        VaultChange.usuario_id == usuario_id,
                        VaultChange.server_seq > after_seq,
                    )
                )
                .order_by(VaultChange.server_seq.asc())
                .limit(limit)
            )
            .scalars()
            .all()
        )
        change_list = [
            {
                "server_seq": ch.server_seq,
                "item_id": ch.item_id,
                "version": ch.version,
                "nonce": ch.nonce,
                "ciphertext": ch.ciphertext,
                "deleted_at": ch.deleted_at.isoformat() if ch.deleted_at else None,
                "device_id": ch.device_id,
                "created_at": ch.created_at.isoformat(),
            }
            for ch in changes
        ]
        next_seq = changes[-1].server_seq if changes else after_seq
        has_more = (next_seq < current_seq) and (len(changes) == limit)
        return {
            "changes": change_list,
            "after_seq": after_seq,
            "next_seq": next_seq,
            "current_server_seq": current_seq,
            "has_more": has_more,
            "count": len(change_list),
        }
