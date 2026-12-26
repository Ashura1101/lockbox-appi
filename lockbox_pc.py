"""
LOCKBOX PC — Punto de entrada principal (100% local y privado).

Uso:
    python lockbox_pc.py          # Abre la aplicación gráfica Lockbox PC
    python lockbox_pc.py --check  # Verifica dependencias, DPAPI, SQLite y puente local
"""

import sys
import tempfile
import urllib.request


def _run_self_check() -> int:
    import tkinter as tk
    import customtkinter  # noqa: F401
    from lockbox_desktop.desktop_service import DesktopService

    # Verificar que Tcl/Tk funciona sin abrir ventana visible
    root = tk.Tk()
    root.withdraw()
    root.destroy()

    with tempfile.TemporaryDirectory(prefix="lockbox_check_") as tmp:
        svc = DesktopService(data_dir=tmp, bridge_host="127.0.0.1", bridge_port=0, auto_start_bridge=True)
        try:
            if not svc.bridge_server.is_running:
                print(f"ERROR: puente local no inició: {svc.bridge_server.last_error}")
                return 1
            port = svc.bridge_server.actual_port
            with urllib.request.urlopen(f"http://127.0.0.1:{port}/api/v2/health", timeout=5) as resp:
                body = resp.read().decode("utf-8")
                if resp.status != 200 or "lockbox_desktop_v2" not in body:
                    print(f"ERROR: health inesperado ({resp.status}): {body}")
                    return 1
            print(f"LOCKBOX_PC_CHECK=OK port={port} device_id={svc.identity.device_id}")
            return 0
        finally:
            svc.shutdown()


def main() -> int:
    if "--check" in sys.argv:
        return _run_self_check()

    from lockbox_desktop.ui.app import LockboxDesktopApp

    app = LockboxDesktopApp()
    app.mainloop()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
