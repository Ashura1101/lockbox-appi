"""
LOCKBOX DESKTOP — SERVIDOR HTTP EMBEBIDO DEL PUENTE LOCAL (Werkzeug threaded)
Permite sincronizar directamente Teléfono ↔ Laptop por Wi-Fi local o cable USB (ADB reverse).
"""

import ipaddress
import os
import socket
import subprocess
import threading
from typing import Callable, List, Optional, Tuple

from werkzeug.serving import make_server

from .bridge_app import create_bridge_app


DEFAULT_ADB_PATH = r"C:\Users\yefer\AppData\Local\Android\Sdk\platform-tools\adb.exe"


def detect_local_lan_ips() -> List[str]:
    """Detecta las direcciones IPv4 privadas activas de la laptop (excluye loopback y link-local)."""
    ips: List[str] = []

    def _add(ip_str: str) -> None:
        try:
            addr = ipaddress.ip_address(ip_str)
            if (
                addr.version == 4
                and not addr.is_loopback
                and not addr.is_link_local
                and addr.is_private
                and ip_str not in ips
            ):
                ips.append(ip_str)
        except ValueError:
            pass

    # 1. Ruta preferida mediante socket UDP (no envía paquetes por la red)
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("192.168.1.1", 80))
            _add(s.getsockname()[0])
    except Exception:
        pass

    # 2. Interfaces resueltas por hostname local
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            _add(info[4][0])
    except Exception:
        pass

    # Priorizar 192.168.x.x y 10.x.x.x sobre adaptadores virtuales 172.x
    ips.sort(key=lambda ip: (0 if ip.startswith("192.168.") else (1 if ip.startswith("10.") else 2), ip))
    return ips


def try_setup_usb_adb_reverse(port: int = 5000, adb_path: str = DEFAULT_ADB_PATH) -> Tuple[bool, str]:
    """Configura `adb reverse tcp:<port> tcp:<port>` si hay un teléfono Android conectado por USB."""
    exe = adb_path if os.path.exists(adb_path) else "adb"
    try:
        devices_proc = subprocess.run(
            [exe, "devices"],
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
        lines = [
            ln.strip()
            for ln in (devices_proc.stdout or "").splitlines()[1:]
            if ln.strip()
        ]
        authorized = [ln.split()[0] for ln in lines if "\tdevice" in ln or ln.endswith(" device")]
        if not authorized:
            return False, "No se detectó ningún teléfono Android autorizado por USB."

        serial = authorized[0]
        rev_proc = subprocess.run(
            [exe, "-s", serial, "reverse", f"tcp:{port}", f"tcp:{port}"],
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
        if rev_proc.returncode == 0:
            return True, f"Puente USB activado en el teléfono ({serial}) → http://127.0.0.1:{port}"
        err = (rev_proc.stderr or rev_proc.stdout or "").strip()
        return False, f"No se pudo activar ADB reverse: {err}"
    except FileNotFoundError:
        return False, "ADB no está disponible en esta laptop. Puedes usar Wi-Fi Local."
    except Exception as e:
        return False, f"Error configurando puente USB: {e}"


class LocalSyncBridgeServer:
    """Servidor HTTP Werkzeug en segundo plano para el puente local SQLite."""

    def __init__(
        self,
        db_path: str,
        jwt_secret: bytes,
        host: str = "0.0.0.0",
        port: int = 5000,
        on_vault_updated: Optional[Callable[[str], None]] = None,
        engine_and_factory=None,
    ):
        self.db_path = db_path
        self.host = host
        self.requested_port = port
        self.actual_port: int = port
        self.app = create_bridge_app(
            db_path=db_path,
            jwt_secret=jwt_secret,
            on_vault_updated=on_vault_updated,
            engine_and_factory=engine_and_factory,
        )
        self._server = None
        self._thread: Optional[threading.Thread] = None
        self._last_error: Optional[str] = None

    @property
    def is_running(self) -> bool:
        return self._server is not None and self._thread is not None and self._thread.is_alive()

    @property
    def last_error(self) -> Optional[str]:
        return self._last_error

    def start(self) -> bool:
        if self.is_running:
            return True
        try:
            self._server = make_server(self.host, self.requested_port, self.app, threaded=True)
            self.actual_port = int(self._server.server_port)
            self._thread = threading.Thread(
                target=self._server.serve_forever,
                name="LockboxLocalSyncBridge",
                daemon=True,
            )
            self._thread.start()
            self._last_error = None
            return True
        except Exception as e:
            self._server = None
            self._thread = None
            self._last_error = str(e)
            return False

    def stop(self) -> None:
        server = self._server
        thread = self._thread
        self._server = None
        self._thread = None
        if server is not None:
            try:
                server.shutdown()
            except Exception:
                pass
            try:
                server.server_close()
            except Exception:
                pass
        if thread is not None:
            thread.join(timeout=3.0)

    def get_connection_urls(self) -> dict:
        port = self.actual_port
        lan_ips = detect_local_lan_ips()
        return {
            "usb_url": f"http://127.0.0.1:{port}",
            "lan_ips": lan_ips,
            "lan_urls": [f"http://{ip}:{port}" for ip in lan_ips],
            "port": port,
        }
