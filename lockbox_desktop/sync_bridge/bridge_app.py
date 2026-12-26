"""
LOCKBOX DESKTOP — APLICACIÓN FLASK DEL PUENTE LOCAL (SQLite + WAL)
Expone únicamente endpoints E2EE v2 para sincronización directa Teléfono ↔ Laptop.
"""

import json
import os
from typing import Callable, Optional

from flask import Flask, jsonify, request
from sqlalchemy import create_engine, event, text
from sqlalchemy.orm import sessionmaker

from .auth_adapter import (
    DeviceNotRegisteredError as AdapterDeviceNotRegisteredError,
    DeviceRevokedError as AdapterDeviceRevokedError,
    JwtAuthAdapter,
    UnauthorizedError,
)
from .auth_service import (
    AccountAlreadyExistsError,
    AuthService,
    AuthServiceError,
    ChallengeError,
    ChallengeExpiredError,
    ChallengeReplayError,
    DeviceNotRegisteredError as ServiceDeviceNotRegisteredError,
    DeviceRevokedError as ServiceDeviceRevokedError,
    SignatureVerificationError,
    TokenReuseError,
)
from .jwt_service import InvalidTokenError, JwtService, TokenExpiredError
from .models import Account, Base
from .sync_engine import SyncEngine


def create_bridge_engine_and_session(db_path: str):
    """Crea el engine SQLite en modo WAL con timeout de concurrencia y migra columnas nuevas."""
    os.makedirs(os.path.dirname(os.path.abspath(db_path)), exist_ok=True)
    db_uri = f"sqlite:///{os.path.abspath(db_path).replace(os.sep, '/')}"
    engine = create_engine(
        db_uri,
        connect_args={"check_same_thread": False, "timeout": 15},
        echo=False,
    )

    @event.listens_for(engine, "connect")
    def _set_sqlite_pragmas(dbapi_connection, _connection_record):
        cursor = dbapi_connection.cursor()
        cursor.execute("PRAGMA journal_mode=WAL;")
        cursor.execute("PRAGMA busy_timeout=5000;")
        cursor.execute("PRAGMA synchronous=NORMAL;")
        cursor.close()

    Base.metadata.create_all(engine)

    # Migración ligera si la tabla existía sin encrypted_custom_categories
    with engine.begin() as conn:
        cols = {
            row[1]
            for row in conn.execute(text("PRAGMA table_info(e2ee_accounts)")).fetchall()
        }
        if "encrypted_custom_categories" not in cols:
            conn.execute(
                text("ALTER TABLE e2ee_accounts ADD COLUMN encrypted_custom_categories TEXT")
            )

    session_factory = sessionmaker(bind=engine, autoflush=False, autocommit=False)
    return engine, session_factory


def create_bridge_app(
    db_path: str,
    jwt_secret: bytes,
    on_vault_updated: Optional[Callable[[str], None]] = None,
    engine_and_factory=None,
) -> Flask:
    app = Flask("lockbox_local_bridge")
    if engine_and_factory is None:
        engine, session_factory = create_bridge_engine_and_session(db_path)
    else:
        engine, session_factory = engine_and_factory

    jwt_service = JwtService(secret_key=jwt_secret)
    auth_adapter = JwtAuthAdapter(jwt_service=jwt_service)

    app.config["DB_ENGINE"] = engine
    app.config["DB_SESSION_FACTORY"] = session_factory
    app.config["JWT_SERVICE"] = jwt_service
    app.config["AUTH_ADAPTER"] = auth_adapter

    def _notify(usuario_id: str) -> None:
        if on_vault_updated is not None:
            try:
                on_vault_updated(usuario_id)
            except Exception:
                pass

    def _authenticate(session):
        try:
            return auth_adapter.authenticate_request(request, session), None
        except UnauthorizedError as e:
            return None, (jsonify({"error": str(e), "code": "UNAUTHORIZED"}), 401)
        except AdapterDeviceRevokedError as e:
            return None, (jsonify({"error": str(e), "code": "DEVICE_REVOKED"}), 403)
        except AdapterDeviceNotRegisteredError as e:
            return None, (jsonify({"error": str(e), "code": "DEVICE_NOT_REGISTERED"}), 403)
        except Exception as e:
            return None, (jsonify({"error": f"Fallo de autenticación: {e}", "code": "AUTH_ERROR"}), 401)

    @app.route("/api/v2/health", methods=["GET"])
    def health():
        return jsonify({"status": "ok", "bridge": "lockbox_desktop_v2"}), 200

    # --- REGISTRO ---
    @app.route("/api/v2/auth/register/challenge", methods=["POST"])
    def register_challenge():
        data = request.get_json(silent=True) or {}
        username = data.get("username", "")
        if not username:
            return jsonify({"error": "username obligatorio", "code": "INVALID_REQUEST"}), 400
        session = session_factory()
        try:
            res = AuthService.create_register_challenge(session, username)
            session.commit()
            return jsonify(res), 200
        except AccountAlreadyExistsError as e:
            session.rollback()
            return jsonify({"error": str(e), "code": "USERNAME_ALREADY_EXISTS"}), 409
        except ChallengeError as e:
            session.rollback()
            return jsonify({"error": str(e), "code": "CHALLENGE_ERROR"}), 400
        except Exception as e:
            session.rollback()
            return jsonify({"error": f"Error interno: {e}", "code": "INTERNAL_ERROR"}), 500
        finally:
            session.close()

    @app.route("/api/v2/auth/register", methods=["POST"])
    def register():
        data = request.get_json(silent=True) or {}
        required = [
            "username",
            "challenge_id",
            "salt",
            "account_pub_key",
            "wrapped_vek_master",
            "wrapped_vek_recovery",
            "device_id",
            "device_name",
            "platform",
            "device_pub_key",
            "account_signature",
            "device_signature",
        ]
        for field in required:
            if not data.get(field):
                return jsonify({"error": f"Campo '{field}' obligatorio", "code": "MISSING_FIELD"}), 400
        session = session_factory()
        try:
            res = AuthService.register_account(
                session=session,
                jwt_service=jwt_service,
                username=data["username"],
                challenge_id=data["challenge_id"],
                salt=data["salt"],
                kdf_params=data.get("kdf_params", {}),
                account_pub_key=data["account_pub_key"],
                wrapped_vek_master=data["wrapped_vek_master"],
                wrapped_vek_recovery=data["wrapped_vek_recovery"],
                device_id=data["device_id"],
                device_name=data["device_name"],
                platform=data["platform"],
                device_pub_key=data["device_pub_key"],
                account_signature=data["account_signature"],
                device_signature=data["device_signature"],
                recovery_pub_key=data.get("recovery_pub_key"),
                client_usuario_id=data.get("usuario_id"),
            )
            session.commit()
            _notify(res["usuario_id"])
            return jsonify(res), 201
        except AccountAlreadyExistsError as e:
            session.rollback()
            return jsonify({"error": str(e), "code": "USERNAME_ALREADY_EXISTS"}), 409
        except ChallengeExpiredError as e:
            session.rollback()
            return jsonify({"error": str(e), "code": "CHALLENGE_EXPIRED"}), 401
        except ChallengeReplayError as e:
            session.rollback()
            return jsonify({"error": str(e), "code": "CHALLENGE_REPLAY"}), 401
        except (SignatureVerificationError, ChallengeError, AuthServiceError) as e:
            session.rollback()
            return jsonify({"error": str(e), "code": "UNAUTHORIZED"}), 401
        except Exception as e:
            session.rollback()
            return jsonify({"error": f"Error interno: {e}", "code": "INTERNAL_ERROR"}), 500
        finally:
            session.close()

    # --- LOGIN ---
    @app.route("/api/v2/auth/challenge", methods=["POST"])
    def auth_challenge():
        data = request.get_json(silent=True) or {}
        username = data.get("username", "")
        if not username:
            return jsonify({"error": "username obligatorio", "code": "INVALID_REQUEST"}), 400
        session = session_factory()
        try:
            res = AuthService.create_challenge(session, username)
            session.commit()
            return jsonify(res), 200
        except ChallengeError as e:
            session.rollback()
            return jsonify({"error": str(e), "code": "CHALLENGE_ERROR"}), 400
        except Exception as e:
            session.rollback()
            return jsonify({"error": f"Error interno: {e}", "code": "INTERNAL_ERROR"}), 500
        finally:
            session.close()

    @app.route("/api/v2/auth/login", methods=["POST"])
    def login():
        data = request.get_json(silent=True) or {}
        required = [
            "username",
            "challenge_id",
            "device_id",
            "device_name",
            "platform",
            "device_pub_key",
            "account_signature",
            "device_signature",
        ]
        for field in required:
            if not data.get(field):
                return jsonify({"error": f"Campo '{field}' obligatorio", "code": "MISSING_FIELD"}), 400
        session = session_factory()
        try:
            res = AuthService.verify_login(
                session=session,
                jwt_service=jwt_service,
                username=data["username"],
                challenge_id=data["challenge_id"],
                device_id=data["device_id"],
                device_name=data["device_name"],
                platform=data["platform"],
                device_pub_key=data["device_pub_key"],
                account_signature=data["account_signature"],
                device_signature=data["device_signature"],
            )
            session.commit()
            return jsonify(res), 200
        except ChallengeExpiredError as e:
            session.rollback()
            return jsonify({"error": str(e), "code": "CHALLENGE_EXPIRED"}), 401
        except ChallengeReplayError as e:
            session.rollback()
            return jsonify({"error": str(e), "code": "CHALLENGE_REPLAY"}), 401
        except ServiceDeviceRevokedError as e:
            session.rollback()
            return jsonify({"error": str(e), "code": "DEVICE_REVOKED"}), 403
        except (SignatureVerificationError, ChallengeError, AuthServiceError) as e:
            session.rollback()
            return jsonify({"error": str(e), "code": "UNAUTHORIZED"}), 401
        except Exception as e:
            session.rollback()
            return jsonify({"error": f"Error interno: {e}", "code": "INTERNAL_ERROR"}), 500
        finally:
            session.close()

    # --- REFRESH ---
    @app.route("/api/v2/auth/refresh", methods=["POST"])
    def refresh():
        data = request.get_json(silent=True) or {}
        rt = data.get("refresh_token")
        sig = data.get("device_signature")
        if not rt or not sig:
            return jsonify({"error": "refresh_token y device_signature obligatorios", "code": "MISSING_FIELD"}), 400
        session = session_factory()
        try:
            res = AuthService.refresh_session(session, jwt_service, rt, sig)
            session.commit()
            return jsonify(res), 200
        except TokenReuseError as e:
            return jsonify({"error": str(e), "code": "TOKEN_REUSE_DETECTED"}), 401
        except ServiceDeviceRevokedError as e:
            session.rollback()
            return jsonify({"error": str(e), "code": "DEVICE_REVOKED"}), 403
        except TokenExpiredError as e:
            session.rollback()
            return jsonify({"error": str(e), "code": "TOKEN_EXPIRED"}), 401
        except (SignatureVerificationError, InvalidTokenError, AuthServiceError) as e:
            session.rollback()
            return jsonify({"error": str(e), "code": "UNAUTHORIZED"}), 401
        except Exception as e:
            session.rollback()
            return jsonify({"error": f"Error interno: {e}", "code": "INTERNAL_ERROR"}), 500
        finally:
            session.close()

    # --- RECUPERACIÓN ---
    @app.route("/api/v2/auth/recover/challenge", methods=["POST"])
    def recover_challenge():
        data = request.get_json(silent=True) or {}
        username = data.get("username", "")
        if not username:
            return jsonify({"error": "username obligatorio", "code": "INVALID_REQUEST"}), 400
        session = session_factory()
        try:
            res = AuthService.create_recover_challenge(session, username)
            session.commit()
            return jsonify(res), 200
        except ChallengeError as e:
            session.rollback()
            return jsonify({"error": str(e), "code": "CHALLENGE_ERROR"}), 400
        except Exception as e:
            session.rollback()
            return jsonify({"error": f"Error interno: {e}", "code": "INTERNAL_ERROR"}), 500
        finally:
            session.close()

    @app.route("/api/v2/auth/recover", methods=["POST"])
    def recover():
        data = request.get_json(silent=True) or {}
        required = [
            "username",
            "challenge_id",
            "new_account_pub_key",
            "new_salt",
            "new_wrapped_vek_master",
            "recovery_signature",
        ]
        for field in required:
            if not data.get(field):
                return jsonify({"error": f"Campo '{field}' obligatorio", "code": "MISSING_FIELD"}), 400
        session = session_factory()
        try:
            res = AuthService.recover_account(
                session=session,
                username=data["username"],
                challenge_id=data["challenge_id"],
                new_account_pub_key=data["new_account_pub_key"],
                new_salt=data["new_salt"],
                new_kdf_params=data.get("new_kdf_params", {}),
                new_wrapped_vek_master=data["new_wrapped_vek_master"],
                recovery_signature=data["recovery_signature"],
            )
            session.commit()
            _notify(res["usuario_id"])
            return jsonify(res), 200
        except ChallengeExpiredError as e:
            session.rollback()
            return jsonify({"error": str(e), "code": "CHALLENGE_EXPIRED"}), 401
        except ChallengeReplayError as e:
            session.rollback()
            return jsonify({"error": str(e), "code": "CHALLENGE_REPLAY"}), 401
        except (SignatureVerificationError, ChallengeError, AuthServiceError) as e:
            session.rollback()
            return jsonify({"error": str(e), "code": "UNAUTHORIZED"}), 401
        except Exception as e:
            session.rollback()
            return jsonify({"error": f"Error interno: {e}", "code": "INTERNAL_ERROR"}), 500
        finally:
            session.close()

    # --- DISPOSITIVOS ---
    @app.route("/api/v2/devices", methods=["GET"])
    def list_devices():
        session = session_factory()
        try:
            ctx, err = _authenticate(session)
            if err:
                return err
            return jsonify({"devices": AuthService.list_devices(session, ctx.usuario_id)}), 200
        finally:
            session.close()

    @app.route("/api/v2/devices/enroll", methods=["POST"])
    def enroll_device():
        data = request.get_json(silent=True) or {}
        required = [
            "username",
            "challenge_id",
            "device_id",
            "device_name",
            "platform",
            "device_pub_key",
            "account_signature",
            "device_signature",
        ]
        for field in required:
            if not data.get(field):
                return jsonify({"error": f"Campo '{field}' obligatorio", "code": "MISSING_FIELD"}), 400
        session = session_factory()
        try:
            res = AuthService.enroll_device(
                session=session,
                jwt_service=jwt_service,
                username=data["username"],
                challenge_id=data["challenge_id"],
                device_id=data["device_id"],
                device_name=data["device_name"],
                platform=data["platform"],
                device_pub_key=data["device_pub_key"],
                account_signature=data["account_signature"],
                device_signature=data["device_signature"],
            )
            session.commit()
            return jsonify(res), 201
        except ServiceDeviceRevokedError as e:
            session.rollback()
            return jsonify({"error": str(e), "code": "DEVICE_REVOKED"}), 403
        except ChallengeExpiredError as e:
            session.rollback()
            return jsonify({"error": str(e), "code": "CHALLENGE_EXPIRED"}), 401
        except ChallengeReplayError as e:
            session.rollback()
            return jsonify({"error": str(e), "code": "CHALLENGE_REPLAY"}), 401
        except (SignatureVerificationError, ChallengeError, AuthServiceError) as e:
            session.rollback()
            return jsonify({"error": str(e), "code": "UNAUTHORIZED"}), 401
        except Exception as e:
            session.rollback()
            return jsonify({"error": f"Error interno: {e}", "code": "INTERNAL_ERROR"}), 500
        finally:
            session.close()

    @app.route("/api/v2/devices/<device_id>/revoke", methods=["POST"])
    def revoke_device(device_id: str):
        session = session_factory()
        try:
            ctx, err = _authenticate(session)
            if err:
                return err
            res = AuthService.revoke_device(session, ctx.usuario_id, device_id)
            session.commit()
            return jsonify(res), 200
        except ServiceDeviceNotRegisteredError as e:
            session.rollback()
            return jsonify({"error": str(e), "code": "DEVICE_NOT_FOUND"}), 404
        except Exception as e:
            session.rollback()
            return jsonify({"error": f"Error interno: {e}", "code": "INTERNAL_ERROR"}), 500
        finally:
            session.close()

    # --- METADATOS Y CATEGORÍAS PERSONALIZADAS CIFRADAS ---
    @app.route("/api/v2/vault/metadata", methods=["GET"])
    def vault_metadata():
        session = session_factory()
        try:
            ctx, err = _authenticate(session)
            if err:
                return err
            return jsonify(AuthService.get_vault_metadata(session, ctx.usuario_id)), 200
        except Exception as e:
            return jsonify({"error": f"Error interno: {e}", "code": "INTERNAL_ERROR"}), 500
        finally:
            session.close()

    @app.route("/api/v2/vault/custom-categories", methods=["GET"])
    def get_custom_categories():
        session = session_factory()
        try:
            ctx, err = _authenticate(session)
            if err:
                return err
            account = session.query(Account).filter(Account.id == ctx.usuario_id).first()
            if account is None:
                return jsonify({"error": "Cuenta no encontrada", "code": "NOT_FOUND"}), 404
            raw_blob = account.encrypted_custom_categories
            if not raw_blob:
                return jsonify({"encrypted_custom_categories": None}), 200
            return jsonify({"encrypted_custom_categories": json.loads(raw_blob)}), 200
        except Exception as e:
            return jsonify({"error": f"Error interno: {e}", "code": "INTERNAL_ERROR"}), 500
        finally:
            session.close()

    @app.route("/api/v2/vault/custom-categories", methods=["PUT"])
    def put_custom_categories():
        session = session_factory()
        try:
            ctx, err = _authenticate(session)
            if err:
                return err
            data = request.get_json(silent=True) or {}
            nonce = str(data.get("nonce", "")).strip()
            ciphertext = str(data.get("ciphertext", "")).strip()
            if not nonce or not ciphertext:
                return jsonify({"error": "nonce y ciphertext obligatorios", "code": "MISSING_FIELD"}), 400
            account = session.query(Account).filter(Account.id == ctx.usuario_id).first()
            if account is None:
                return jsonify({"error": "Cuenta no encontrada", "code": "NOT_FOUND"}), 404
            account.encrypted_custom_categories = json.dumps({
                "nonce": nonce,
                "ciphertext": ciphertext,
            })
            session.commit()
            _notify(ctx.usuario_id)
            return jsonify({"status": "UPDATED"}), 200
        except Exception as e:
            session.rollback()
            return jsonify({"error": f"Error interno: {e}", "code": "INTERNAL_ERROR"}), 500
        finally:
            session.close()

    # --- SINCRONIZACIÓN PULL / PUSH ---
    @app.route("/api/v2/sync/pull", methods=["GET", "POST"])
    def sync_pull():
        session = session_factory()
        try:
            ctx, err = _authenticate(session)
            if err:
                return err
            if request.method == "POST" and request.is_json:
                data = request.get_json(silent=True) or {}
                after_seq = int(data.get("after_seq", 0))
                limit = int(data.get("limit", 100))
            else:
                after_seq = int(request.args.get("after_seq", 0))
                limit = int(request.args.get("limit", 100))
            return jsonify(SyncEngine.pull_changes(session, ctx.usuario_id, after_seq, limit)), 200
        except ValueError:
            return jsonify({"error": "after_seq y limit inválidos", "code": "BAD_REQUEST"}), 400
        except Exception as e:
            return jsonify({"error": f"Error interno: {e}", "code": "INTERNAL_ERROR"}), 500
        finally:
            session.close()

    @app.route("/api/v2/sync/push", methods=["POST"])
    def sync_push():
        session = session_factory()
        try:
            ctx, err = _authenticate(session)
            if err:
                return err
            body = request.get_json(silent=True) or {}
            mutations = body.get("mutations", [])
            if not isinstance(mutations, list):
                return jsonify({"error": "'mutations' debe ser una lista", "code": "BAD_REQUEST"}), 400
            results = SyncEngine.push_mutations(session, ctx.usuario_id, ctx.device_id, mutations)
            session.commit()
            if any(r.get("status") == "APPLIED" for r in results):
                _notify(ctx.usuario_id)
            return jsonify({
                "results": results,
                "processed_count": len(results),
                "has_conflicts": any(r.get("status") == "CONFLICT" for r in results),
                "has_invalid": any(r.get("status") == "INVALID" for r in results),
            }), 200
        except Exception as e:
            session.rollback()
            return jsonify({"error": f"Error interno: {e}", "code": "TRANSACTION_FAILED"}), 500
        finally:
            session.close()

    return app
