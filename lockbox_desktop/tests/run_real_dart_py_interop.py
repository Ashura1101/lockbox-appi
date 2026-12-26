"""
Orquestador de interoperabilidad REAL Dart (Flutter) <-> Python (`lockbox_desktop`).
1. Crea un respaldo `.lockbox` real desde Python (`from_python.lockbox`).
2. Levanta un `LocalSyncBridgeServer` real en puerto efímero.
3. Ejecuta `flutter test test/real_pc_bridge_interop_test.dart` contra ese puente vivo.
4. Abre `DesktopService.login(...)` en Python y comprueba que:
   - El `usuario_id` coincide bit a bit con el creado offline en Dart.
   - La credencial y la categoría cifrada creadas en Dart se descifran 1:1 en Python.
   - El respaldo `.lockbox` exportado por Dart se descifra 1:1 en Python.
"""

import os
import subprocess
import sys
import tempfile

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
if ROOT not in sys.path:
    sys.path.insert(0, ROOT)

from lockbox_desktop.desktop_service import DesktopService
from lockbox_desktop.encrypted_backup import export_encrypted_backup, import_encrypted_backup


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="lockbox_dart_py_interop_") as tmp:
        backup_pwd = "InteropUsbBackup#2026!"

        # 1. Exportar .lockbox desde Python para que Dart lo descifre
        py_backup = export_encrypted_backup(
            credentials=[
                {
                    "id": "py-item-1",
                    "sitio_web": "banco-pc.test",
                    "login_user": "user@pc.test",
                    "password": "PcBancoSecret!88",
                    "categoria": "FinanzasPC",
                    "notas": "desde python",
                }
            ],
            custom_categories=["FinanzasPC"],
            backup_password=backup_pwd,
        )
        with open(os.path.join(tmp, "from_python.lockbox"), "w", encoding="utf-8") as f:
            f.write(py_backup)

        # 2. Levantar puente local real de Lockbox Desktop
        svc = DesktopService(
            data_dir=os.path.join(tmp, "pc_data"),
            bridge_host="127.0.0.1",
            bridge_port=0,
            auto_start_bridge=True,
        )
        try:
            assert svc.bridge_server.is_running, svc.bridge_server.last_error
            url = f"http://127.0.0.1:{svc.bridge_server.actual_port}"

            # 3. Ejecutar Flutter test real contra el puente
            env = os.environ.copy()
            env["LOCKBOX_PC_BRIDGE_URL"] = url
            env["LOCKBOX_INTEROP_DIR"] = tmp
            proc = subprocess.run(
                ["flutter.bat", "test", "test/real_pc_bridge_interop_test.dart"],
                cwd=os.path.join(ROOT, "lockbox_mobile"),
                env=env,
                capture_output=True,
                text=True,
                check=False,
            )
            print(proc.stdout)
            if proc.returncode != 0:
                print(proc.stderr)
                print(f"INTEROP_FLUTTER_EXIT={proc.returncode}")
                return proc.returncode

            # 4. Iniciar sesión en DesktopService y validar lectura 1:1
            dart_uid = open(os.path.join(tmp, "dart_uid.txt"), "r", encoding="utf-8").read().strip()
            svc.login("interop_owner", "InteropMaster#2026!")
            assert svc.usuario_id == dart_uid, f"UID mismatch: {svc.usuario_id} != {dart_uid}"
            creds = svc.list_credentials()
            assert len(creds) == 1
            assert creds[0]["sitio_web"] == "aerolinea.test"
            assert creds[0]["password"] == "TicketSecret!77"
            assert creds[0]["categoria"] == "ViajesTel"
            assert "ViajesTel" in svc.custom_categories

            # 5. Descifrar .lockbox generado por Dart desde Python
            dart_backup_raw = open(os.path.join(tmp, "from_dart.lockbox"), "r", encoding="utf-8").read()
            decoded = import_encrypted_backup(dart_backup_raw, backup_pwd)
            assert len(decoded.credentials) == 1
            assert decoded.credentials[0]["sitio_web"] == "aerolinea.test"
            assert decoded.credentials[0]["password"] == "TicketSecret!77"
            assert "ViajesTel" in decoded.custom_categories

            print("REAL_DART_PY_INTEROP=PASS")
            return 0
        finally:
            svc.shutdown()


if __name__ == "__main__":
    raise SystemExit(main())
