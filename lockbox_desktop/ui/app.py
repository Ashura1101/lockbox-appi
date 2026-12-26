"""
LOCKBOX DESKTOP — INTERFAZ GRÁFICA (CustomTkinter 6.0)
Diseño visual alineado con Lockbox Android:
- Fondo principal: #121218
- Tarjetas: #1E1B2E
- Bordes: #2A2640
- Acento primario: #6C5CE7
- Estado protegido: #00E676
100% privada, offline-first, sin nube ni servidores externos.
"""

import os
import secrets
import string
import threading
import time
from tkinter import filedialog, messagebox
from typing import Any, Callable, Dict, List, Optional

import customtkinter as ctk

from ..desktop_service import DesktopService, DesktopServiceError
from ..encrypted_backup import BackupAuthError, BackupFormatError, is_valid_backup_envelope
from ..sync_bridge.bridge_server import try_setup_usb_adb_reverse

# Paleta visual Lockbox
BG_DARK = "#121218"
BG_CARD = "#1E1B2E"
BG_CARD_ALT = "#252138"
BORDER = "#2A2640"
ACCENT = "#6C5CE7"
ACCENT_HOVER = "#5A4BD1"
SUCCESS = "#00E676"
DANGER = "#FF5252"
DANGER_HOVER = "#E04040"
WARNING = "#FFB74D"
TEXT_PRIMARY = "#F3F4F6"
TEXT_MUTED = "#9CA3AF"


def _generate_strong_password(
    length: int = 20,
    use_upper: bool = True,
    use_lower: bool = True,
    use_digits: bool = True,
    use_symbols: bool = True,
) -> str:
    alphabet = ""
    required: List[str] = []
    if use_lower:
        alphabet += string.ascii_lowercase
        required.append(secrets.choice(string.ascii_lowercase))
    if use_upper:
        alphabet += string.ascii_uppercase
        required.append(secrets.choice(string.ascii_uppercase))
    if use_digits:
        alphabet += string.digits
        required.append(secrets.choice(string.digits))
    if use_symbols:
        syms = "!@#$%^&*()-_=+[]{}:;,.?"
        alphabet += syms
        required.append(secrets.choice(syms))
    if not alphabet:
        alphabet = string.ascii_letters + string.digits
    remaining = max(0, length - len(required))
    chars = required + [secrets.choice(alphabet) for _ in range(remaining)]
    for i in range(len(chars) - 1, 0, -1):
        j = secrets.randbelow(i + 1)
        chars[i], chars[j] = chars[j], chars[i]
    return "".join(chars)


class LockboxDesktopApp(ctk.CTk):
    """Ventana principal de Lockbox PC."""

    AUTO_LOCK_SECONDS = 300  # 5 minutos de inactividad
    CLIPBOARD_CLEAR_SECONDS = 30

    def __init__(self, service: Optional[DesktopService] = None):
        super().__init__()
        ctk.set_appearance_mode("dark")
        ctk.set_default_color_theme("blue")

        self.title("Lockbox — Bóveda Privada Local")
        self.geometry("1120x740")
        self.minsize(920, 620)
        self.configure(fg_color=BG_DARK)

        self.service = service or DesktopService(auto_start_bridge=True)
        self.service.set_remote_sync_callback(self._schedule_remote_refresh)

        self._last_activity = time.monotonic()
        self._clipboard_after_id: Optional[str] = None
        self._last_copied_value: Optional[str] = None
        self._status_after_id: Optional[str] = None

        self._selected_category: str = "Todas"
        self._search_var = ctk.StringVar(value="")
        self._credentials_cache: List[Dict[str, Any]] = []
        self._selected_cred_id: Optional[str] = None

        # Contenedor raíz y barra inferior persistente de puente local
        self._content_frame = ctk.CTkFrame(self, fg_color=BG_DARK, corner_radius=0)
        self._content_frame.pack(fill="both", expand=True)

        self._bridge_bar = ctk.CTkFrame(
            self,
            fg_color=BG_CARD,
            border_width=1,
            border_color=BORDER,
            corner_radius=0,
            height=42,
        )
        self._bridge_bar.pack(fill="x", side="bottom")
        self._build_bridge_bar()

        # Rastrear actividad del usuario para auto-lock
        for ev in ("<Key>", "<Button>", "<Motion>"):
            self.bind_all(ev, self._on_user_activity, add="+")

        self.protocol("WM_DELETE_WINDOW", self._on_close)
        self._show_login_view()
        self._start_auto_lock_loop()

    # ------------------------------------------------------------------
    # Barra inferior persistente de puente local
    # ------------------------------------------------------------------

    def _build_bridge_bar(self) -> None:
        for w in self._bridge_bar.winfo_children():
            w.destroy()

        urls = self.service.bridge_server.get_connection_urls()
        running = self.service.bridge_server.is_running
        dot_color = SUCCESS if running else DANGER
        lan_text = urls["lan_urls"][0] if urls["lan_urls"] else "Sin Wi-Fi detectado"
        info_text = (
            f"Puente local activo  |  Wi-Fi: {lan_text}  |  USB: {urls['usb_url']}"
            if running
            else f"Puente local detenido ({self.service.bridge_server.last_error or 'puerto ocupado'})"
        )

        ctk.CTkLabel(
            self._bridge_bar,
            text="●",
            text_color=dot_color,
            font=ctk.CTkFont(size=14, weight="bold"),
        ).pack(side="left", padx=(14, 6), pady=8)

        ctk.CTkLabel(
            self._bridge_bar,
            text=info_text,
            text_color=TEXT_MUTED,
            font=ctk.CTkFont(size=12),
        ).pack(side="left", padx=4, pady=8)

        self._toast_label = ctk.CTkLabel(
            self._bridge_bar,
            text="",
            text_color=SUCCESS,
            font=ctk.CTkFont(size=12, weight="bold"),
        )
        self._toast_label.pack(side="left", padx=16, pady=8)

        ctk.CTkButton(
            self._bridge_bar,
            text="Conectar Teléfono",
            width=140,
            height=28,
            fg_color=ACCENT,
            hover_color=ACCENT_HOVER,
            font=ctk.CTkFont(size=12, weight="bold"),
            command=self._open_connect_phone_dialog,
        ).pack(side="right", padx=14, pady=6)

    def _show_toast(self, message: str, color: str = SUCCESS, duration_ms: int = 4000) -> None:
        if not hasattr(self, "_toast_label") or not self._toast_label.winfo_exists():
            return
        self._toast_label.configure(text=message, text_color=color)
        if self._status_after_id:
            try:
                self.after_cancel(self._status_after_id)
            except Exception:
                pass
        self._status_after_id = self.after(
            duration_ms,
            lambda: self._toast_label.configure(text="") if self._toast_label.winfo_exists() else None,
        )

    def _secure_copy(self, value: str, label: str) -> None:
        self.clipboard_clear()
        self.clipboard_append(value)
        self.update()
        self._last_copied_value = value
        self._show_toast(f"{label} copiado (se limpiará en {self.CLIPBOARD_CLEAR_SECONDS}s)")
        if self._clipboard_after_id:
            try:
                self.after_cancel(self._clipboard_after_id)
            except Exception:
                pass
        self._clipboard_after_id = self.after(
            self.CLIPBOARD_CLEAR_SECONDS * 1000,
            self._clear_clipboard_if_unchanged,
        )

    def _clear_clipboard_if_unchanged(self) -> None:
        try:
            current = self.clipboard_get()
            if self._last_copied_value is not None and current == self._last_copied_value:
                self.clipboard_clear()
                self._show_toast("Portapapeles limpiado por seguridad", TEXT_MUTED, 2500)
        except Exception:
            pass
        self._last_copied_value = None
        self._clipboard_after_id = None

    def _on_user_activity(self, _event=None) -> None:
        self._last_activity = time.monotonic()

    def _start_auto_lock_loop(self) -> None:
        def _tick():
            if self.service.is_authenticated and not self.service.is_locked:
                if (time.monotonic() - self._last_activity) >= self.AUTO_LOCK_SECONDS:
                    self._lock_vault()
            self.after(5000, _tick)

        self.after(5000, _tick)

    def _schedule_remote_refresh(self) -> None:
        """Llamado desde el hilo HTTP del puente cuando el teléfono hace PUSH."""
        def _refresh():
            if self.service.is_authenticated and not self.service.is_locked:
                self._reload_vault_data()
                self._show_toast("Actualizado automáticamente desde tu teléfono")

        try:
            self.after(0, _refresh)
        except Exception:
            pass

    def _clear_content(self) -> None:
        for w in self._content_frame.winfo_children():
            w.destroy()

    def _run_async(
        self,
        fn: Callable[[], Any],
        on_success: Callable[[Any], None],
        on_error: Callable[[Exception], None],
    ) -> None:
        def _worker():
            try:
                res = fn()
            except Exception as e:
                self.after(0, lambda err=e: on_error(err))
                return
            self.after(0, lambda r=res: on_success(r))

        threading.Thread(target=_worker, daemon=True).start()

    # ------------------------------------------------------------------
    # Vista 1: Login
    # ------------------------------------------------------------------

    def _show_login_view(self) -> None:
        self._clear_content()
        wrapper = ctk.CTkFrame(self._content_frame, fg_color=BG_DARK)
        wrapper.place(relx=0.5, rely=0.48, anchor="center")

        card = ctk.CTkFrame(
            wrapper,
            fg_color=BG_CARD,
            border_width=1,
            border_color=BORDER,
            corner_radius=18,
            width=430,
        )
        card.pack(padx=20, pady=20)
        card.pack_propagate(False)

        inner = ctk.CTkFrame(card, fg_color="transparent")
        inner.pack(fill="both", expand=True, padx=32, pady=32)

        ctk.CTkLabel(
            inner,
            text="🔒  LOCKBOX",
            text_color=TEXT_PRIMARY,
            font=ctk.CTkFont(size=26, weight="bold"),
        ).pack(pady=(0, 4))

        ctk.CTkLabel(
            inner,
            text="Bóveda privada 100% local · Cero nube",
            text_color=SUCCESS,
            font=ctk.CTkFont(size=12, weight="bold"),
        ).pack(pady=(0, 22))

        ctk.CTkLabel(inner, text="Usuario", text_color=TEXT_MUTED, anchor="w").pack(fill="x")
        user_entry = ctk.CTkEntry(
            inner,
            height=40,
            fg_color=BG_DARK,
            border_color=BORDER,
            placeholder_text="Tu nombre de usuario",
        )
        user_entry.pack(fill="x", pady=(4, 14))

        ctk.CTkLabel(inner, text="Contraseña Maestra", text_color=TEXT_MUTED, anchor="w").pack(fill="x")
        pwd_row = ctk.CTkFrame(inner, fg_color="transparent")
        pwd_row.pack(fill="x", pady=(4, 8))
        pwd_entry = ctk.CTkEntry(
            pwd_row,
            height=40,
            fg_color=BG_DARK,
            border_color=BORDER,
            show="•",
            placeholder_text="Tu contraseña maestra",
        )
        pwd_entry.pack(side="left", fill="x", expand=True)

        show_state = {"visible": False}

        def _toggle_pwd():
            show_state["visible"] = not show_state["visible"]
            pwd_entry.configure(show="" if show_state["visible"] else "•")
            eye_btn.configure(text="Ocultar" if show_state["visible"] else "Ver")

        eye_btn = ctk.CTkButton(
            pwd_row,
            text="Ver",
            width=64,
            height=40,
            fg_color=BG_CARD_ALT,
            hover_color=BORDER,
            command=_toggle_pwd,
        )
        eye_btn.pack(side="right", padx=(8, 0))

        err_label = ctk.CTkLabel(inner, text="", text_color=DANGER, wraplength=350, font=ctk.CTkFont(size=12))
        err_label.pack(pady=(6, 10))

        def _do_login(_event=None):
            u = user_entry.get().strip()
            p = pwd_entry.get()
            if not u or not p:
                err_label.configure(text="Ingresa tu usuario y contraseña maestra.")
                return
            submit_btn.configure(state="disabled", text="Desbloqueando...")
            err_label.configure(text="")

            def _ok(_res):
                self._selected_category = "Todas"
                self._search_var.set("")
                self._show_vault_view()

            def _fail(e: Exception):
                if submit_btn.winfo_exists():
                    submit_btn.configure(state="normal", text="Desbloquear Bóveda")
                if err_label.winfo_exists():
                    err_label.configure(text=str(e))

            self._run_async(lambda: self.service.login(u, p), _ok, _fail)

        submit_btn = ctk.CTkButton(
            inner,
            text="Desbloquear Bóveda",
            height=44,
            fg_color=ACCENT,
            hover_color=ACCENT_HOVER,
            font=ctk.CTkFont(size=14, weight="bold"),
            command=_do_login,
        )
        submit_btn.pack(fill="x", pady=(4, 14))
        pwd_entry.bind("<Return>", _do_login)
        user_entry.bind("<Return>", lambda _e: pwd_entry.focus())

        ctk.CTkButton(
            inner,
            text="Crear nueva cuenta local",
            height=34,
            fg_color="transparent",
            hover_color=BG_CARD_ALT,
            text_color="#A78BFA",
            command=self._show_register_view,
        ).pack(fill="x", pady=2)

        ctk.CTkButton(
            inner,
            text="¿Olvidaste tu contraseña? Recuperar con Recovery Key",
            height=32,
            fg_color="transparent",
            hover_color=BG_CARD_ALT,
            text_color=TEXT_MUTED,
            font=ctk.CTkFont(size=12),
            command=self._show_recovery_view,
        ).pack(fill="x", pady=2)

        card.configure(height=500)
        user_entry.focus()

    # ------------------------------------------------------------------
    # Vista 2: Registro + Respaldo Obligatorio de Recovery Key
    # ------------------------------------------------------------------

    def _show_register_view(self) -> None:
        self._clear_content()
        card = ctk.CTkFrame(
            self._content_frame,
            fg_color=BG_CARD,
            border_width=1,
            border_color=BORDER,
            corner_radius=18,
            width=450,
            height=520,
        )
        card.place(relx=0.5, rely=0.48, anchor="center")
        card.pack_propagate(False)

        inner = ctk.CTkFrame(card, fg_color="transparent")
        inner.pack(fill="both", expand=True, padx=32, pady=28)

        ctk.CTkLabel(
            inner,
            text="Crear Cuenta Local",
            text_color=TEXT_PRIMARY,
            font=ctk.CTkFont(size=22, weight="bold"),
        ).pack(pady=(0, 4))
        ctk.CTkLabel(
            inner,
            text="Tus claves se generan y cifran solo en esta laptop.",
            text_color=TEXT_MUTED,
            font=ctk.CTkFont(size=12),
        ).pack(pady=(0, 18))

        ctk.CTkLabel(inner, text="Usuario", text_color=TEXT_MUTED, anchor="w").pack(fill="x")
        user_entry = ctk.CTkEntry(inner, height=38, fg_color=BG_DARK, border_color=BORDER)
        user_entry.pack(fill="x", pady=(4, 12))

        ctk.CTkLabel(inner, text="Contraseña Maestra (mín. 8 caracteres)", text_color=TEXT_MUTED, anchor="w").pack(fill="x")
        pwd1_entry = ctk.CTkEntry(inner, height=38, fg_color=BG_DARK, border_color=BORDER, show="•")
        pwd1_entry.pack(fill="x", pady=(4, 12))

        ctk.CTkLabel(inner, text="Confirmar Contraseña Maestra", text_color=TEXT_MUTED, anchor="w").pack(fill="x")
        pwd2_entry = ctk.CTkEntry(inner, height=38, fg_color=BG_DARK, border_color=BORDER, show="•")
        pwd2_entry.pack(fill="x", pady=(4, 8))

        err_label = ctk.CTkLabel(inner, text="", text_color=DANGER, wraplength=370, font=ctk.CTkFont(size=12))
        err_label.pack(pady=(4, 8))

        def _do_register():
            u = user_entry.get().strip()
            p1 = pwd1_entry.get()
            p2 = pwd2_entry.get()
            if len(u) < 3:
                err_label.configure(text="El usuario debe tener al menos 3 caracteres.")
                return
            if len(p1) < 8:
                err_label.configure(text="La contraseña maestra debe tener al menos 8 caracteres.")
                return
            if p1 != p2:
                err_label.configure(text="Las contraseñas no coinciden.")
                return
            btn.configure(state="disabled", text="Creando bóveda cifrada...")
            err_label.configure(text="")

            def _ok(recovery_hex: str):
                self._show_recovery_key_backup_view(recovery_hex)

            def _fail(e: Exception):
                if btn.winfo_exists():
                    btn.configure(state="normal", text="Crear Bóveda")
                if err_label.winfo_exists():
                    err_label.configure(text=str(e))

            self._run_async(lambda: self.service.register_account(u, p1), _ok, _fail)

        btn = ctk.CTkButton(
            inner,
            text="Crear Bóveda",
            height=42,
            fg_color=ACCENT,
            hover_color=ACCENT_HOVER,
            font=ctk.CTkFont(size=14, weight="bold"),
            command=_do_register,
        )
        btn.pack(fill="x", pady=(6, 10))

        ctk.CTkButton(
            inner,
            text="← Volver a Iniciar Sesión",
            height=34,
            fg_color="transparent",
            hover_color=BG_CARD_ALT,
            text_color=TEXT_MUTED,
            command=self._show_login_view,
        ).pack(fill="x")

    def _show_recovery_key_backup_view(self, recovery_key_hex: str) -> None:
        self._clear_content()
        card = ctk.CTkFrame(
            self._content_frame,
            fg_color=BG_CARD,
            border_width=1,
            border_color=WARNING,
            corner_radius=18,
            width=580,
            height=430,
        )
        card.place(relx=0.5, rely=0.48, anchor="center")
        card.pack_propagate(False)

        inner = ctk.CTkFrame(card, fg_color="transparent")
        inner.pack(fill="both", expand=True, padx=32, pady=28)

        ctk.CTkLabel(
            inner,
            text="Guarda tu Recovery Key",
            text_color=WARNING,
            font=ctk.CTkFont(size=22, weight="bold"),
        ).pack(pady=(0, 8))

        ctk.CTkLabel(
            inner,
            text=(
                "Es la ÚNICA forma de recuperar tus contraseñas si olvidas tu Contraseña Maestra.\n"
                "Anótala en papel o guárdala en un lugar físico seguro."
            ),
            text_color=TEXT_MUTED,
            justify="center",
        ).pack(pady=(0, 16))

        key_box = ctk.CTkTextbox(
            inner,
            height=78,
            fg_color=BG_DARK,
            border_width=1,
            border_color=BORDER,
            font=ctk.CTkFont(family="Consolas", size=14, weight="bold"),
            text_color=SUCCESS,
        )
        key_box.pack(fill="x", pady=(0, 12))
        key_box.insert("1.0", recovery_key_hex)
        key_box.configure(state="disabled")

        ctk.CTkButton(
            inner,
            text="Copiar Recovery Key",
            height=36,
            fg_color=BG_CARD_ALT,
            hover_color=BORDER,
            command=lambda: self._secure_copy(recovery_key_hex, "Recovery Key"),
        ).pack(pady=(0, 14))

        confirm_var = ctk.BooleanVar(value=False)

        def _toggle_continue():
            cont_btn.configure(state="normal" if confirm_var.get() else "disabled")

        ctk.CTkCheckBox(
            inner,
            text="He anotado mi Recovery Key en un lugar seguro.",
            variable=confirm_var,
            command=_toggle_continue,
            checkbox_width=20,
            checkbox_height=20,
        ).pack(pady=(0, 18))

        cont_btn = ctk.CTkButton(
            inner,
            text="Continuar a mi Bóveda",
            height=42,
            state="disabled",
            fg_color=ACCENT,
            hover_color=ACCENT_HOVER,
            font=ctk.CTkFont(size=14, weight="bold"),
            command=self._show_vault_view,
        )
        cont_btn.pack(fill="x")

    # ------------------------------------------------------------------
    # Vista 3: Recuperación con Recovery Key
    # ------------------------------------------------------------------

    def _show_recovery_view(self) -> None:
        self._clear_content()
        card = ctk.CTkFrame(
            self._content_frame,
            fg_color=BG_CARD,
            border_width=1,
            border_color=BORDER,
            corner_radius=18,
            width=500,
            height=520,
        )
        card.place(relx=0.5, rely=0.48, anchor="center")
        card.pack_propagate(False)

        inner = ctk.CTkFrame(card, fg_color="transparent")
        inner.pack(fill="both", expand=True, padx=32, pady=28)

        ctk.CTkLabel(
            inner,
            text="Recuperar Cuenta",
            text_color=TEXT_PRIMARY,
            font=ctk.CTkFont(size=22, weight="bold"),
        ).pack(pady=(0, 4))
        ctk.CTkLabel(
            inner,
            text="Ingresa tu Recovery Key de 64 caracteres para crear una nueva contraseña maestra.",
            text_color=TEXT_MUTED,
            wraplength=420,
            font=ctk.CTkFont(size=12),
        ).pack(pady=(0, 16))

        ctk.CTkLabel(inner, text="Usuario", text_color=TEXT_MUTED, anchor="w").pack(fill="x")
        user_entry = ctk.CTkEntry(inner, height=36, fg_color=BG_DARK, border_color=BORDER)
        user_entry.pack(fill="x", pady=(4, 10))

        ctk.CTkLabel(inner, text="Recovery Key (64 hex)", text_color=TEXT_MUTED, anchor="w").pack(fill="x")
        rk_entry = ctk.CTkEntry(
            inner,
            height=36,
            fg_color=BG_DARK,
            border_color=BORDER,
            font=ctk.CTkFont(family="Consolas", size=12),
        )
        rk_entry.pack(fill="x", pady=(4, 10))

        ctk.CTkLabel(inner, text="Nueva Contraseña Maestra", text_color=TEXT_MUTED, anchor="w").pack(fill="x")
        p1_entry = ctk.CTkEntry(inner, height=36, fg_color=BG_DARK, border_color=BORDER, show="•")
        p1_entry.pack(fill="x", pady=(4, 10))

        ctk.CTkLabel(inner, text="Confirmar Nueva Contraseña", text_color=TEXT_MUTED, anchor="w").pack(fill="x")
        p2_entry = ctk.CTkEntry(inner, height=36, fg_color=BG_DARK, border_color=BORDER, show="•")
        p2_entry.pack(fill="x", pady=(4, 8))

        err_label = ctk.CTkLabel(inner, text="", text_color=DANGER, wraplength=420, font=ctk.CTkFont(size=12))
        err_label.pack(pady=(2, 6))

        def _do_recover():
            u = user_entry.get().strip()
            rk = rk_entry.get().strip()
            p1 = p1_entry.get()
            p2 = p2_entry.get()
            if p1 != p2:
                err_label.configure(text="Las contraseñas no coinciden.")
                return
            btn.configure(state="disabled", text="Recuperando bóveda...")
            err_label.configure(text="")

            def _ok(_res):
                self._show_toast("Cuenta recuperada y contraseña actualizada")
                self._show_vault_view()

            def _fail(e: Exception):
                if btn.winfo_exists():
                    btn.configure(state="normal", text="Recuperar y Entrar")
                if err_label.winfo_exists():
                    err_label.configure(text=str(e))

            self._run_async(lambda: self.service.recover_account(u, rk, p1), _ok, _fail)

        btn = ctk.CTkButton(
            inner,
            text="Recuperar y Entrar",
            height=42,
            fg_color=ACCENT,
            hover_color=ACCENT_HOVER,
            font=ctk.CTkFont(size=14, weight="bold"),
            command=_do_recover,
        )
        btn.pack(fill="x", pady=(4, 8))

        ctk.CTkButton(
            inner,
            text="← Volver",
            height=32,
            fg_color="transparent",
            hover_color=BG_CARD_ALT,
            text_color=TEXT_MUTED,
            command=self._show_login_view,
        ).pack(fill="x")

    # ------------------------------------------------------------------
    # Vista 4: Bóveda bloqueada
    # ------------------------------------------------------------------

    def _lock_vault(self) -> None:
        self.service.lock()
        self._credentials_cache = []
        self._selected_cred_id = None
        self._show_lock_view()

    def _show_lock_view(self) -> None:
        self._clear_content()
        card = ctk.CTkFrame(
            self._content_frame,
            fg_color=BG_CARD,
            border_width=1,
            border_color=BORDER,
            corner_radius=18,
            width=420,
            height=360,
        )
        card.place(relx=0.5, rely=0.48, anchor="center")
        card.pack_propagate(False)

        inner = ctk.CTkFrame(card, fg_color="transparent")
        inner.pack(fill="both", expand=True, padx=32, pady=30)

        ctk.CTkLabel(
            inner,
            text="Bóveda Bloqueada",
            text_color=TEXT_PRIMARY,
            font=ctk.CTkFont(size=22, weight="bold"),
        ).pack(pady=(0, 6))
        ctk.CTkLabel(
            inner,
            text=f"Usuario: {self.service.username or ''}",
            text_color=TEXT_MUTED,
        ).pack(pady=(0, 18))

        pwd_entry = ctk.CTkEntry(
            inner,
            height=40,
            fg_color=BG_DARK,
            border_color=BORDER,
            show="•",
            placeholder_text="Contraseña Maestra",
        )
        pwd_entry.pack(fill="x", pady=(0, 10))
        err_label = ctk.CTkLabel(inner, text="", text_color=DANGER, wraplength=350, font=ctk.CTkFont(size=12))
        err_label.pack(pady=(0, 10))

        def _do_unlock(_event=None):
            pwd = pwd_entry.get()
            if not pwd:
                err_label.configure(text="Ingresa tu contraseña maestra.")
                return
            btn.configure(state="disabled", text="Verificando...")

            def _ok(result):
                ok, msg = result
                if ok:
                    self._show_vault_view()
                elif not self.service.is_authenticated:
                    self._show_login_view()
                else:
                    if btn.winfo_exists():
                        btn.configure(state="normal", text="Desbloquear")
                    if err_label.winfo_exists():
                        err_label.configure(text=msg)

            def _fail(e: Exception):
                if btn.winfo_exists():
                    btn.configure(state="normal", text="Desbloquear")
                if err_label.winfo_exists():
                    err_label.configure(text=str(e))

            self._run_async(lambda: self.service.unlock_with_master_password(pwd), _ok, _fail)

        btn = ctk.CTkButton(
            inner,
            text="Desbloquear",
            height=42,
            fg_color=ACCENT,
            hover_color=ACCENT_HOVER,
            font=ctk.CTkFont(size=14, weight="bold"),
            command=_do_unlock,
        )
        btn.pack(fill="x", pady=(0, 12))
        pwd_entry.bind("<Return>", _do_unlock)

        ctk.CTkButton(
            inner,
            text="Cerrar sesión",
            height=32,
            fg_color="transparent",
            hover_color=BG_CARD_ALT,
            text_color=TEXT_MUTED,
            command=self._do_logout,
        ).pack(fill="x")
        pwd_entry.focus()

    def _do_logout(self) -> None:
        self.service.logout()
        self._credentials_cache = []
        self._selected_cred_id = None
        self._show_login_view()

    # ------------------------------------------------------------------
    # Vista 5: Bóveda Principal
    # ------------------------------------------------------------------

    def _show_vault_view(self) -> None:
        self._clear_content()
        self._last_activity = time.monotonic()

        # Header superior
        header = ctk.CTkFrame(
            self._content_frame,
            fg_color=BG_CARD,
            border_width=1,
            border_color=BORDER,
            corner_radius=0,
            height=68,
        )
        header.pack(fill="x")
        header.pack_propagate(False)

        left_hdr = ctk.CTkFrame(header, fg_color="transparent")
        left_hdr.pack(side="left", padx=20, pady=10)
        ctk.CTkLabel(
            left_hdr,
            text="Mi Bóveda",
            text_color=TEXT_PRIMARY,
            font=ctk.CTkFont(size=20, weight="bold"),
        ).pack(anchor="w")
        ctk.CTkLabel(
            left_hdr,
            text=f"● Bóveda local protegida  ({self.service.username or ''})",
            text_color=SUCCESS,
            font=ctk.CTkFont(size=11, weight="bold"),
        ).pack(anchor="w")

        right_hdr = ctk.CTkFrame(header, fg_color="transparent")
        right_hdr.pack(side="right", padx=16, pady=12)

        ctk.CTkButton(
            right_hdr,
            text="+ Nueva",
            width=100,
            height=36,
            fg_color=ACCENT,
            hover_color=ACCENT_HOVER,
            font=ctk.CTkFont(size=13, weight="bold"),
            command=lambda: self._open_credential_modal(None),
        ).pack(side="left", padx=4)

        ctk.CTkButton(
            right_hdr,
            text="Categorías",
            width=102,
            height=36,
            fg_color=BG_CARD_ALT,
            hover_color=BORDER,
            command=self._open_categories_modal,
        ).pack(side="left", padx=4)

        ctk.CTkButton(
            right_hdr,
            text="Respaldo USB",
            width=116,
            height=36,
            fg_color=BG_CARD_ALT,
            hover_color=BORDER,
            command=self._open_backup_modal,
        ).pack(side="left", padx=4)

        ctk.CTkButton(
            right_hdr,
            text="Sincronizar",
            width=104,
            height=36,
            fg_color=BG_CARD_ALT,
            hover_color=BORDER,
            command=self._manual_sync,
        ).pack(side="left", padx=4)

        ctk.CTkButton(
            right_hdr,
            text="Bloquear",
            width=84,
            height=36,
            fg_color=BG_CARD_ALT,
            hover_color=BORDER,
            command=self._lock_vault,
        ).pack(side="left", padx=4)

        ctk.CTkButton(
            right_hdr,
            text="Salir",
            width=66,
            height=36,
            fg_color="transparent",
            hover_color="#3A1E24",
            text_color=DANGER,
            command=self._do_logout,
        ).pack(side="left", padx=4)

        # Barra de búsqueda y chips de categoría
        toolbar = ctk.CTkFrame(self._content_frame, fg_color=BG_DARK)
        toolbar.pack(fill="x", padx=20, pady=(14, 6))

        search_entry = ctk.CTkEntry(
            toolbar,
            height=38,
            fg_color=BG_CARD,
            border_color=BORDER,
            textvariable=self._search_var,
            placeholder_text="Buscar sitio, usuario, categoría o notas...",
        )
        search_entry.pack(fill="x")
        search_entry.bind("<KeyRelease>", lambda _e: self._render_credential_list())

        self._chips_frame = ctk.CTkScrollableFrame(
            self._content_frame,
            fg_color=BG_DARK,
            orientation="horizontal",
            height=42,
        )
        self._chips_frame.pack(fill="x", padx=16, pady=(2, 6))

        # Cuerpo dividido: lista (izquierda) + detalle (derecha)
        body = ctk.CTkFrame(self._content_frame, fg_color=BG_DARK)
        body.pack(fill="both", expand=True, padx=20, pady=(2, 12))
        body.grid_columnconfigure(0, weight=5)
        body.grid_columnconfigure(1, weight=6)
        body.grid_rowconfigure(0, weight=1)

        self._list_frame = ctk.CTkScrollableFrame(
            body,
            fg_color=BG_DARK,
            corner_radius=12,
        )
        self._list_frame.grid(row=0, column=0, sticky="nsew", padx=(0, 10))

        self._detail_frame = ctk.CTkFrame(
            body,
            fg_color=BG_CARD,
            border_width=1,
            border_color=BORDER,
            corner_radius=14,
        )
        self._detail_frame.grid(row=0, column=1, sticky="nsew", padx=(10, 0))

        self._reload_vault_data()

    def _reload_vault_data(self) -> None:
        if not self.service.is_authenticated or self.service.is_locked:
            return
        try:
            self._credentials_cache = self.service.list_credentials()
        except Exception as e:
            self._show_toast(f"Error leyendo bóveda: {e}", DANGER)
            return
        self._render_category_chips()
        self._render_credential_list()
        self._render_detail_panel()

    def _render_category_chips(self) -> None:
        if not hasattr(self, "_chips_frame") or not self._chips_frame.winfo_exists():
            return
        for w in self._chips_frame.winfo_children():
            w.destroy()

        cats = ["Todas"] + self.service.all_categories(self._credentials_cache)
        if not any(c.lower() == self._selected_category.lower() for c in cats):
            self._selected_category = "Todas"

        for cat in cats:
            is_sel = cat.lower() == self._selected_category.lower()
            ctk.CTkButton(
                self._chips_frame,
                text=cat,
                height=30,
                width=max(76, len(cat) * 8 + 24),
                corner_radius=15,
                fg_color=ACCENT if is_sel else BG_CARD,
                hover_color=ACCENT_HOVER if is_sel else BG_CARD_ALT,
                border_width=1,
                border_color=ACCENT if is_sel else BORDER,
                font=ctk.CTkFont(size=12, weight="bold" if is_sel else "normal"),
                command=lambda c=cat: self._select_category(c),
            ).pack(side="left", padx=4, pady=2)

    def _select_category(self, category: str) -> None:
        self._selected_category = category
        self._render_category_chips()
        self._render_credential_list()

    def _filtered_credentials(self) -> List[Dict[str, Any]]:
        q = self._search_var.get().strip().lower()
        cat_filter = self._selected_category.lower()
        result: List[Dict[str, Any]] = []
        for cred in self._credentials_cache:
            cat_val = str(cred.get("categoria") or "Otros").strip()
            if cat_filter != "todas" and cat_val.lower() != cat_filter:
                continue
            if q:
                hay = " ".join([
                    str(cred.get("sitio_web") or ""),
                    str(cred.get("login_user") or ""),
                    cat_val,
                    str(cred.get("notas") or ""),
                ]).lower()
                if q not in hay:
                    continue
            result.append(cred)
        return result

    def _render_credential_list(self) -> None:
        if not hasattr(self, "_list_frame") or not self._list_frame.winfo_exists():
            return
        for w in self._list_frame.winfo_children():
            w.destroy()

        items = self._filtered_credentials()
        if not items:
            ctk.CTkLabel(
                self._list_frame,
                text="No hay credenciales que coincidan.\nPulsa '+ Nueva' para agregar una.",
                text_color=TEXT_MUTED,
                justify="center",
            ).pack(pady=40)
            return

        for cred in items:
            cid = cred["id"]
            is_sel = cid == self._selected_cred_id
            card = ctk.CTkFrame(
                self._list_frame,
                fg_color=BG_CARD_ALT if is_sel else BG_CARD,
                border_width=1,
                border_color=ACCENT if is_sel else BORDER,
                corner_radius=12,
                cursor="hand2",
            )
            card.pack(fill="x", pady=5, padx=2)

            site = str(cred.get("sitio_web") or "Sin título")
            user = str(cred.get("login_user") or "")
            cat = str(cred.get("categoria") or "Otros")

            top_row = ctk.CTkFrame(card, fg_color="transparent")
            top_row.pack(fill="x", padx=14, pady=(10, 2))
            lbl_site = ctk.CTkLabel(
                top_row,
                text=site,
                text_color=TEXT_PRIMARY,
                font=ctk.CTkFont(size=14, weight="bold"),
                anchor="w",
            )
            lbl_site.pack(side="left", fill="x", expand=True)
            lbl_cat = ctk.CTkLabel(
                top_row,
                text=cat,
                text_color="#A78BFA",
                font=ctk.CTkFont(size=11),
            )
            lbl_cat.pack(side="right")

            lbl_user = ctk.CTkLabel(
                card,
                text=user,
                text_color=TEXT_MUTED,
                font=ctk.CTkFont(size=12),
                anchor="w",
            )
            lbl_user.pack(fill="x", padx=14, pady=(0, 10))

            def _select(_e=None, target_id=cid):
                self._selected_cred_id = target_id
                self._render_credential_list()
                self._render_detail_panel()

            for widget in (card, top_row, lbl_site, lbl_cat, lbl_user):
                widget.bind("<Button-1>", _select)

    def _render_detail_panel(self) -> None:
        if not hasattr(self, "_detail_frame") or not self._detail_frame.winfo_exists():
            return
        for w in self._detail_frame.winfo_children():
            w.destroy()

        cred = next(
            (c for c in self._credentials_cache if c["id"] == self._selected_cred_id),
            None,
        )
        if cred is None:
            ctk.CTkLabel(
                self._detail_frame,
                text="Selecciona una credencial para ver sus detalles\no pulsa '+ Nueva' para guardar una contraseña.",
                text_color=TEXT_MUTED,
                justify="center",
            ).place(relx=0.5, rely=0.5, anchor="center")
            return

        wrap = ctk.CTkFrame(self._detail_frame, fg_color="transparent")
        wrap.pack(fill="both", expand=True, padx=26, pady=24)

        ctk.CTkLabel(
            wrap,
            text=str(cred.get("sitio_web") or ""),
            text_color=TEXT_PRIMARY,
            font=ctk.CTkFont(size=22, weight="bold"),
            anchor="w",
        ).pack(fill="x", pady=(0, 4))

        ctk.CTkLabel(
            wrap,
            text=f"Categoría: {cred.get('categoria') or 'Otros'}",
            text_color="#A78BFA",
            font=ctk.CTkFont(size=12, weight="bold"),
            anchor="w",
        ).pack(fill="x", pady=(0, 20))

        # Usuario
        ctk.CTkLabel(wrap, text="Usuario / Correo", text_color=TEXT_MUTED, anchor="w").pack(fill="x")
        user_row = ctk.CTkFrame(wrap, fg_color=BG_DARK, border_width=1, border_color=BORDER, corner_radius=10)
        user_row.pack(fill="x", pady=(4, 14))
        ctk.CTkLabel(
            user_row,
            text=str(cred.get("login_user") or ""),
            text_color=TEXT_PRIMARY,
            anchor="w",
        ).pack(side="left", fill="x", expand=True, padx=12, pady=10)
        ctk.CTkButton(
            user_row,
            text="Copiar",
            width=74,
            height=30,
            fg_color=BG_CARD_ALT,
            hover_color=BORDER,
            command=lambda u=str(cred.get("login_user") or ""): self._secure_copy(u, "Usuario"),
        ).pack(side="right", padx=8, pady=6)

        # Contraseña
        ctk.CTkLabel(wrap, text="Contraseña", text_color=TEXT_MUTED, anchor="w").pack(fill="x")
        pwd_row = ctk.CTkFrame(wrap, fg_color=BG_DARK, border_width=1, border_color=BORDER, corner_radius=10)
        pwd_row.pack(fill="x", pady=(4, 14))
        real_pwd = str(cred.get("password") or "")
        shown_state = {"visible": False}
        pwd_lbl = ctk.CTkLabel(
            pwd_row,
            text="•" * min(max(len(real_pwd), 10), 22),
            text_color=TEXT_PRIMARY,
            font=ctk.CTkFont(family="Consolas", size=14),
            anchor="w",
        )
        pwd_lbl.pack(side="left", fill="x", expand=True, padx=12, pady=10)

        def _toggle():
            shown_state["visible"] = not shown_state["visible"]
            pwd_lbl.configure(
                text=real_pwd if shown_state["visible"] else "•" * min(max(len(real_pwd), 10), 22)
            )
            eye_btn.configure(text="Ocultar" if shown_state["visible"] else "Mostrar")

        ctk.CTkButton(
            pwd_row,
            text="Copiar",
            width=74,
            height=30,
            fg_color=ACCENT,
            hover_color=ACCENT_HOVER,
            command=lambda p=real_pwd: self._secure_copy(p, "Contraseña"),
        ).pack(side="right", padx=(4, 8), pady=6)
        eye_btn = ctk.CTkButton(
            pwd_row,
            text="Mostrar",
            width=78,
            height=30,
            fg_color=BG_CARD_ALT,
            hover_color=BORDER,
            command=_toggle,
        )
        eye_btn.pack(side="right", padx=4, pady=6)

        # Notas
        ctk.CTkLabel(wrap, text="Notas cifradas", text_color=TEXT_MUTED, anchor="w").pack(fill="x")
        notes_box = ctk.CTkTextbox(
            wrap,
            height=110,
            fg_color=BG_DARK,
            border_width=1,
            border_color=BORDER,
        )
        notes_box.pack(fill="x", pady=(4, 20))
        notes_box.insert("1.0", str(cred.get("notas") or ""))
        notes_box.configure(state="disabled")

        # Acciones
        btn_row = ctk.CTkFrame(wrap, fg_color="transparent")
        btn_row.pack(fill="x", side="bottom")
        ctk.CTkButton(
            btn_row,
            text="Editar",
            width=120,
            height=38,
            fg_color=ACCENT,
            hover_color=ACCENT_HOVER,
            font=ctk.CTkFont(weight="bold"),
            command=lambda c=cred: self._open_credential_modal(c),
        ).pack(side="left")

        ctk.CTkButton(
            btn_row,
            text="Eliminar",
            width=120,
            height=38,
            fg_color=DANGER,
            hover_color=DANGER_HOVER,
            font=ctk.CTkFont(weight="bold"),
            command=lambda c=cred: self._confirm_delete_credential(c),
        ).pack(side="right")

    def _confirm_delete_credential(self, cred: Dict[str, Any]) -> None:
        if messagebox.askyesno(
            "Eliminar credencial",
            f"¿Eliminar '{cred.get('sitio_web')}' de tu bóveda?\nEste cambio también se sincronizará con tu teléfono.",
        ):
            self.service.delete_credential(cred["id"])
            if self._selected_cred_id == cred["id"]:
                self._selected_cred_id = None
            self._reload_vault_data()
            self._show_toast("Credencial eliminada")

    def _manual_sync(self) -> None:
        stats = self.service.reconcile_with_local_bridge()
        self._reload_vault_data()
        self._show_toast(
            f"Bóveda lista ({stats['pulled']} recibidas, {stats['pushed']} publicadas para el teléfono)"
        )

    # ------------------------------------------------------------------
    # Modal: Agregar / Editar credencial + Generador de contraseñas
    # ------------------------------------------------------------------

    def _open_credential_modal(self, existing: Optional[Dict[str, Any]]) -> None:
        win = ctk.CTkToplevel(self)
        win.title("Editar credencial" if existing else "Nueva credencial")
        win.geometry("480x580")
        win.configure(fg_color=BG_DARK)
        win.transient(self)
        win.grab_set()

        frame = ctk.CTkFrame(win, fg_color=BG_CARD, border_width=1, border_color=BORDER, corner_radius=14)
        frame.pack(fill="both", expand=True, padx=18, pady=18)

        ctk.CTkLabel(
            frame,
            text="Editar Credencial" if existing else "Nueva Credencial",
            text_color=TEXT_PRIMARY,
            font=ctk.CTkFont(size=18, weight="bold"),
        ).pack(anchor="w", padx=20, pady=(18, 12))

        ctk.CTkLabel(frame, text="Sitio web / Servicio", text_color=TEXT_MUTED, anchor="w").pack(fill="x", padx=20)
        site_entry = ctk.CTkEntry(frame, height=36, fg_color=BG_DARK, border_color=BORDER)
        site_entry.pack(fill="x", padx=20, pady=(4, 10))

        ctk.CTkLabel(frame, text="Usuario / Correo", text_color=TEXT_MUTED, anchor="w").pack(fill="x", padx=20)
        user_entry = ctk.CTkEntry(frame, height=36, fg_color=BG_DARK, border_color=BORDER)
        user_entry.pack(fill="x", padx=20, pady=(4, 10))

        ctk.CTkLabel(frame, text="Contraseña", text_color=TEXT_MUTED, anchor="w").pack(fill="x", padx=20)
        pwd_row = ctk.CTkFrame(frame, fg_color="transparent")
        pwd_row.pack(fill="x", padx=20, pady=(4, 10))
        pwd_entry = ctk.CTkEntry(pwd_row, height=36, fg_color=BG_DARK, border_color=BORDER)
        pwd_entry.pack(side="left", fill="x", expand=True)
        ctk.CTkButton(
            pwd_row,
            text="Generar",
            width=84,
            height=36,
            fg_color=BG_CARD_ALT,
            hover_color=BORDER,
            command=lambda: (pwd_entry.delete(0, "end"), pwd_entry.insert(0, _generate_strong_password(20))),
        ).pack(side="right", padx=(8, 0))

        cats = self.service.all_categories(self._credentials_cache)
        new_cat_label = "+ Nueva categoría..."
        cat_var = ctk.StringVar(
            value=str(existing.get("categoria") or "Otros") if existing else "Otros"
        )
        if cat_var.get() not in cats:
            cats.append(cat_var.get())

        def _on_cat_change(choice: str):
            if choice == new_cat_label:
                dlg = ctk.CTkInputDialog(text="Nombre de la nueva categoría:", title="Nueva categoría")
                new_name = dlg.get_input()
                if new_name and new_name.strip():
                    try:
                        created = self.service.add_custom_category(new_name.strip())
                        updated_vals = self.service.all_categories(self._credentials_cache) + [new_cat_label]
                        cat_menu.configure(values=updated_vals)
                        cat_var.set(created)
                        return
                    except Exception as e:
                        messagebox.showerror("Categoría", str(e), parent=win)
                cat_var.set("Otros")

        ctk.CTkLabel(frame, text="Categoría", text_color=TEXT_MUTED, anchor="w").pack(fill="x", padx=20)
        cat_menu = ctk.CTkOptionMenu(
            frame,
            values=cats + [new_cat_label],
            variable=cat_var,
            command=_on_cat_change,
            fg_color=BG_DARK,
            button_color=BG_CARD_ALT,
            height=36,
        )
        cat_menu.pack(fill="x", padx=20, pady=(4, 10))

        ctk.CTkLabel(frame, text="Notas (opcional)", text_color=TEXT_MUTED, anchor="w").pack(fill="x", padx=20)
        notes_box = ctk.CTkTextbox(frame, height=100, fg_color=BG_DARK, border_width=1, border_color=BORDER)
        notes_box.pack(fill="x", padx=20, pady=(4, 12))

        if existing:
            site_entry.insert(0, str(existing.get("sitio_web") or ""))
            user_entry.insert(0, str(existing.get("login_user") or ""))
            pwd_entry.insert(0, str(existing.get("password") or ""))
            notes_box.insert("1.0", str(existing.get("notas") or ""))

        def _save():
            s = site_entry.get().strip()
            u = user_entry.get().strip()
            p = pwd_entry.get()
            c = cat_var.get()
            n = notes_box.get("1.0", "end-1c")
            if not s or not u or not p:
                messagebox.showwarning("Campos requeridos", "Completa sitio web, usuario y contraseña.", parent=win)
                return
            try:
                if existing:
                    self.service.update_credential(
                        item_id=existing["id"],
                        sitio_web=s,
                        login_user=u,
                        password=p,
                        categoria=c,
                        notas=n,
                    )
                    self._selected_cred_id = existing["id"]
                    self._show_toast("Credencial actualizada")
                else:
                    new_id = self.service.add_credential(
                        sitio_web=s,
                        login_user=u,
                        password=p,
                        categoria=c,
                        notas=n,
                    )
                    self._selected_cred_id = new_id
                    self._show_toast("Credencial guardada cifrada")
                win.destroy()
                self._reload_vault_data()
            except Exception as e:
                messagebox.showerror("Error", str(e), parent=win)

        ctk.CTkButton(
            frame,
            text="Guardar Cambios" if existing else "Guardar Credencial",
            height=42,
            fg_color=ACCENT,
            hover_color=ACCENT_HOVER,
            font=ctk.CTkFont(size=14, weight="bold"),
            command=_save,
        ).pack(fill="x", padx=20, pady=(4, 16))

    # ------------------------------------------------------------------
    # Modal: Administrar categorías personalizadas
    # ------------------------------------------------------------------

    def _open_categories_modal(self) -> None:
        win = ctk.CTkToplevel(self)
        win.title("Categorías personalizadas")
        win.geometry("460x480")
        win.configure(fg_color=BG_DARK)
        win.transient(self)
        win.grab_set()

        frame = ctk.CTkFrame(win, fg_color=BG_CARD, border_width=1, border_color=BORDER, corner_radius=14)
        frame.pack(fill="both", expand=True, padx=16, pady=16)

        ctk.CTkLabel(
            frame,
            text="Categorías Personalizadas",
            text_color=TEXT_PRIMARY,
            font=ctk.CTkFont(size=18, weight="bold"),
        ).pack(anchor="w", padx=18, pady=(16, 4))
        ctk.CTkLabel(
            frame,
            text="Se almacenan cifradas con tu clave maestra (AES-256-GCM).",
            text_color=TEXT_MUTED,
            font=ctk.CTkFont(size=11),
        ).pack(anchor="w", padx=18, pady=(0, 12))

        add_row = ctk.CTkFrame(frame, fg_color="transparent")
        add_row.pack(fill="x", padx=18, pady=(0, 12))
        add_entry = ctk.CTkEntry(add_row, height=36, fg_color=BG_DARK, border_color=BORDER, placeholder_text="Ej: Inversiones")
        add_entry.pack(side="left", fill="x", expand=True)

        list_box = ctk.CTkScrollableFrame(frame, fg_color=BG_DARK, corner_radius=10)
        list_box.pack(fill="both", expand=True, padx=18, pady=(0, 16))

        def _refresh_list():
            for w in list_box.winfo_children():
                w.destroy()
            cats = self.service.custom_categories
            if not cats:
                ctk.CTkLabel(list_box, text="Aún no tienes categorías personalizadas.", text_color=TEXT_MUTED).pack(pady=30)
                return
            for cat in cats:
                row = ctk.CTkFrame(list_box, fg_color=BG_CARD, corner_radius=8)
                row.pack(fill="x", pady=4, padx=4)
                ctk.CTkLabel(row, text=cat, text_color=TEXT_PRIMARY, anchor="w").pack(side="left", padx=12, pady=8, fill="x", expand=True)

                def _rename(c=cat):
                    dlg = ctk.CTkInputDialog(text=f'Nuevo nombre para "{c}":', title="Renombrar categoría")
                    val = dlg.get_input()
                    if val and val.strip():
                        try:
                            self.service.rename_custom_category(c, val.strip())
                            _refresh_list()
                            self._reload_vault_data()
                        except Exception as e:
                            messagebox.showerror("Error", str(e), parent=win)

                def _delete(c=cat):
                    if messagebox.askyesno(
                        "Eliminar categoría",
                        f'¿Eliminar "{c}"? Sus credenciales se moverán a "Otros".',
                        parent=win,
                    ):
                        self.service.delete_custom_category(c)
                        _refresh_list()
                        self._reload_vault_data()

                ctk.CTkButton(row, text="Renombrar", width=82, height=28, fg_color=BG_CARD_ALT, hover_color=BORDER, command=_rename).pack(side="right", padx=4, pady=6)
                ctk.CTkButton(row, text="Eliminar", width=70, height=28, fg_color=DANGER, hover_color=DANGER_HOVER, command=_delete).pack(side="right", padx=4, pady=6)

        def _create():
            name = add_entry.get().strip()
            if not name:
                return
            try:
                self.service.add_custom_category(name)
                add_entry.delete(0, "end")
                _refresh_list()
                self._reload_vault_data()
            except Exception as e:
                messagebox.showerror("Error", str(e), parent=win)

        ctk.CTkButton(add_row, text="Crear", width=80, height=36, fg_color=ACCENT, hover_color=ACCENT_HOVER, command=_create).pack(side="right", padx=(8, 0))
        _refresh_list()

    # ------------------------------------------------------------------
    # Modal: Respaldo cifrado USB `.lockbox`
    # ------------------------------------------------------------------

    def _open_backup_modal(self) -> None:
        win = ctk.CTkToplevel(self)
        win.title("Respaldo Cifrado USB (.lockbox)")
        win.geometry("480x360")
        win.configure(fg_color=BG_DARK)
        win.transient(self)
        win.grab_set()

        frame = ctk.CTkFrame(win, fg_color=BG_CARD, border_width=1, border_color=BORDER, corner_radius=14)
        frame.pack(fill="both", expand=True, padx=16, pady=16)

        ctk.CTkLabel(
            frame,
            text="Respaldo Cifrado USB (.lockbox)",
            text_color=TEXT_PRIMARY,
            font=ctk.CTkFont(size=18, weight="bold"),
        ).pack(anchor="w", padx=20, pady=(18, 6))
        ctk.CTkLabel(
            frame,
            text=(
                "Compatible 100% con Lockbox Android.\n"
                "El archivo se cifra con Argon2id + AES-256-GCM: nadie puede leer tus "
                "contraseñas sin la contraseña del respaldo."
            ),
            text_color=TEXT_MUTED,
            justify="left",
            wraplength=410,
        ).pack(anchor="w", padx=20, pady=(0, 18))

        def _export():
            dlg1 = ctk.CTkInputDialog(text="Crea una contraseña para el respaldo (mín. 8 caracteres):", title="Exportar respaldo")
            pwd1 = dlg1.get_input()
            if not pwd1:
                return
            if len(pwd1) < 8:
                messagebox.showwarning("Contraseña corta", "Debe tener al menos 8 caracteres.", parent=win)
                return
            dlg2 = ctk.CTkInputDialog(text="Confirma la contraseña del respaldo:", title="Confirmar contraseña")
            pwd2 = dlg2.get_input()
            if pwd1 != pwd2:
                messagebox.showwarning("No coincide", "Las contraseñas no coinciden.", parent=win)
                return
            target = filedialog.asksaveasfilename(
                parent=win,
                title="Guardar respaldo cifrado",
                defaultextension=".lockbox",
                initialfile="lockbox_respaldo.lockbox",
                filetypes=[("Respaldo Lockbox", "*.lockbox"), ("Todos los archivos", "*.*")],
            )
            if not target:
                return
            try:
                count = self.service.export_backup_to_file(target, pwd1)
                self._show_toast(f"Respaldo exportado ({count} credenciales)")
                messagebox.showinfo("Respaldo listo", f"Se exportaron {count} credenciales cifradas en:\n{target}", parent=win)
            except (BackupFormatError, Exception) as e:
                messagebox.showerror("Error exportando", str(e), parent=win)

        def _import():
            src = filedialog.askopenfilename(
                parent=win,
                title="Seleccionar archivo .lockbox",
                filetypes=[("Respaldo Lockbox", "*.lockbox"), ("Todos los archivos", "*.*")],
            )
            if not src:
                return
            try:
                with open(src, "r", encoding="utf-8") as f:
                    raw = f.read()
                if not is_valid_backup_envelope(raw):
                    messagebox.showerror("Archivo inválido", "No es un archivo .lockbox válido.", parent=win)
                    return
            except Exception as e:
                messagebox.showerror("Error leyendo", str(e), parent=win)
                return

            dlg = ctk.CTkInputDialog(text="Ingresa la contraseña del respaldo .lockbox:", title="Importar respaldo")
            pwd = dlg.get_input()
            if not pwd:
                return
            try:
                summary = self.service.import_backup_from_file(src, pwd)
                self._reload_vault_data()
                msg = (
                    f"Credenciales importadas: {summary.imported_credentials}\n"
                    f"Duplicados omitidos: {summary.skipped_duplicates}\n"
                    f"Categorías nuevas: {summary.imported_categories}"
                )
                self._show_toast(f"{summary.imported_credentials} credenciales importadas")
                messagebox.showinfo("Importación completada", msg, parent=win)
            except (BackupAuthError, BackupFormatError, Exception) as e:
                messagebox.showerror("Error importando", str(e), parent=win)

        ctk.CTkButton(
            frame,
            text="Exportar bóveda a archivo .lockbox",
            height=42,
            fg_color=ACCENT,
            hover_color=ACCENT_HOVER,
            font=ctk.CTkFont(size=13, weight="bold"),
            command=_export,
        ).pack(fill="x", padx=20, pady=(0, 12))

        ctk.CTkButton(
            frame,
            text="Importar archivo .lockbox",
            height=42,
            fg_color=BG_CARD_ALT,
            hover_color=BORDER,
            font=ctk.CTkFont(size=13, weight="bold"),
            command=_import,
        ).pack(fill="x", padx=20, pady=(0, 12))

    # ------------------------------------------------------------------
    # Modal: Conectar Teléfono (Wi-Fi Local / USB ADB)
    # ------------------------------------------------------------------

    def _open_connect_phone_dialog(self) -> None:
        win = ctk.CTkToplevel(self)
        win.title("Conectar Teléfono Android")
        win.geometry("540x430")
        win.configure(fg_color=BG_DARK)
        win.transient(self)
        win.grab_set()

        urls = self.service.bridge_server.get_connection_urls()
        frame = ctk.CTkFrame(win, fg_color=BG_CARD, border_width=1, border_color=BORDER, corner_radius=14)
        frame.pack(fill="both", expand=True, padx=16, pady=16)

        ctk.CTkLabel(
            frame,
            text="Conectar Lockbox Android ↔ Laptop",
            text_color=TEXT_PRIMARY,
            font=ctk.CTkFont(size=18, weight="bold"),
        ).pack(anchor="w", padx=20, pady=(18, 6))
        ctk.CTkLabel(
            frame,
            text="Sincronización directa y cifrada en tu red local. Cero nube, cero servidores externos.",
            text_color=SUCCESS,
            font=ctk.CTkFont(size=12, weight="bold"),
            wraplength=460,
            justify="left",
            anchor="w",
        ).pack(fill="x", padx=20, pady=(0, 14))

        lan_box = ctk.CTkFrame(frame, fg_color=BG_DARK, border_width=1, border_color=BORDER, corner_radius=10)
        lan_box.pack(fill="x", padx=20, pady=(0, 12))
        primary_lan = urls["lan_urls"][0] if urls["lan_urls"] else "No se detectó Wi-Fi"
        ctk.CTkLabel(
            lan_box,
            text=f"Opción 1 — Wi-Fi Local (misma red)\n{primary_lan}",
            text_color=TEXT_PRIMARY,
            justify="left",
        ).pack(side="left", padx=12, pady=10)
        if urls["lan_urls"]:
            ctk.CTkButton(
                lan_box,
                text="Copiar",
                width=72,
                height=30,
                fg_color=ACCENT,
                hover_color=ACCENT_HOVER,
                command=lambda u=primary_lan: self._secure_copy(u, "URL Wi-Fi"),
            ).pack(side="right", padx=10, pady=10)

        usb_box = ctk.CTkFrame(frame, fg_color=BG_DARK, border_width=1, border_color=BORDER, corner_radius=10)
        usb_box.pack(fill="x", padx=20, pady=(0, 12))
        ctk.CTkLabel(
            usb_box,
            text=f"Opción 2 — Cable USB (sin Wi-Fi)\n{urls['usb_url']}",
            text_color=TEXT_PRIMARY,
            justify="left",
        ).pack(side="left", padx=12, pady=10)

        usb_status = ctk.CTkLabel(frame, text="", text_color=TEXT_MUTED, wraplength=480, font=ctk.CTkFont(size=12))
        usb_status.pack(padx=20, pady=(0, 10))

        def _activate_usb():
            ok, msg = try_setup_usb_adb_reverse(port=urls["port"])
            usb_status.configure(text=msg, text_color=SUCCESS if ok else WARNING)

        ctk.CTkButton(
            usb_box,
            text="Activar USB",
            width=102,
            height=30,
            fg_color=BG_CARD_ALT,
            hover_color=BORDER,
            command=_activate_usb,
        ).pack(side="right", padx=10, pady=10)

        ctk.CTkLabel(
            frame,
            text=(
                "Pasos en tu teléfono Lockbox:\n"
                "1. Abre el menú ⋮ → 'Configurar conexión con PC'.\n"
                "2. Pega la dirección de arriba y pulsa 'Guardar'.\n"
                "3. Pulsa 'Sincronizar con PC' (la primera vez pedirá tu Contraseña Maestra)."
            ),
            text_color=TEXT_MUTED,
            justify="left",
            wraplength=480,
        ).pack(anchor="w", padx=20, pady=(6, 12))

    # ------------------------------------------------------------------
    # Cierre limpio
    # ------------------------------------------------------------------

    def _on_close(self) -> None:
        self.service.shutdown()
        self.destroy()
