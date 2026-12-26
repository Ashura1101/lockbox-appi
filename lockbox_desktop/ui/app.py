"""
LOCKBOX DESKTOP — INTERFAZ GRÁFICA "NORDIC AIR" (CustomTkinter)
Alineada visualmente con Lockbox Android (oscuro + claro, Manrope +
JetBrains Mono, avatares locales, resaltado cromático de contraseñas,
layout de 3 paneles y generador de contraseñas con frases temáticas).
100% privada, offline-first, sin nube ni servidores externos.
"""

import threading
import time
from tkinter import filedialog, messagebox
from typing import Any, Callable, Dict, List, Optional

import customtkinter as ctk

from ..desktop_service import DesktopService
from ..encrypted_backup import (
    BackupAuthError,
    BackupFormatError,
    is_valid_backup_envelope,
)
from ..sync_bridge.bridge_server import try_setup_usb_adb_reverse
from . import theme as T
from .password_generator_modal import PasswordGeneratorModal
from .widgets import (
    ColoredSecretBox,
    NordicBrandMark,
    PasswordStrengthBar,
    SecurityStatusPill,
    ServiceAvatar,
    center_modal,
)


class LockboxDesktopApp(ctk.CTk):
    """Ventana principal de Lockbox PC ("Nordic Air")."""

    AUTO_LOCK_SECONDS = 300  # 5 minutos de inactividad
    CLIPBOARD_CLEAR_SECONDS = 30

    def __init__(self, service: Optional[DesktopService] = None):
        super().__init__()
        self._appearance_mode = "dark"
        ctk.set_appearance_mode(self._appearance_mode)
        ctk.set_default_color_theme("blue")
        T.register_private_fonts(self)

        self.title("Lockbox — Bóveda Privada Local")
        self.geometry("1160x760")
        self.minsize(920, 620)
        self.configure(fg_color=T.BG)

        self.service = service or DesktopService(auto_start_bridge=True)
        self.service.set_remote_sync_callback(self._schedule_remote_refresh)

        self._last_activity = time.monotonic()
        self._clipboard_after_id: Optional[str] = None
        self._last_copied_value: Optional[str] = None
        self._status_after_id: Optional[str] = None
        self._auto_lock_after_id: Optional[str] = None
        self._is_closing = False

        self._selected_category: str = "Todas"
        self._search_var = ctk.StringVar(value="")
        self._credentials_cache: List[Dict[str, Any]] = []
        self._selected_cred_id: Optional[str] = None
        self._theme_callbacks: List[Callable[[str], None]] = []

        # Contenedor raíz y barra inferior persistente de puente local
        self._content_frame = ctk.CTkFrame(self, fg_color=T.BG, corner_radius=0)
        self._content_frame.pack(fill="both", expand=True)

        self._bridge_bar = ctk.CTkFrame(
            self,
            fg_color=T.SURFACE_SUBTLE,
            border_width=1,
            border_color=T.BORDER,
            corner_radius=0,
            height=44,
        )
        self._bridge_bar.pack(fill="x", side="bottom")
        self._build_bridge_bar()

        for ev in ("<Key>", "<Button>", "<Motion>"):
            self.bind_all(ev, self._on_user_activity, add="+")

        self.protocol("WM_DELETE_WINDOW", self._on_close)
        self._show_login_view()
        self._start_auto_lock_loop()

    # ------------------------------------------------------------------
    # Tema en vivo (Oscuro <-> Claro)
    # ------------------------------------------------------------------

    @property
    def appearance_mode(self) -> str:
        return self._appearance_mode

    def toggle_theme(self) -> None:
        self._appearance_mode = "light" if self._appearance_mode == "dark" else "dark"
        ctk.set_appearance_mode(self._appearance_mode)
        for cb in list(self._theme_callbacks):
            try:
                cb(self._appearance_mode)
            except Exception:
                pass
        if hasattr(self, "_theme_toggle_btn") and self._theme_toggle_btn.winfo_exists():
            self._theme_toggle_btn.configure(
                text="☀  Modo claro" if self._appearance_mode == "dark" else "☾  Modo oscuro"
            )
        if hasattr(self, "_auth_theme_btn") and self._auth_theme_btn.winfo_exists():
            self._auth_theme_btn.configure(
                text="☀ Claro" if self._appearance_mode == "dark" else "☾ Oscuro"
            )

    def _register_theme_callback(self, cb: Callable[[str], None]) -> None:
        self._theme_callbacks.append(cb)

    def _clear_content(self) -> None:
        self._theme_callbacks.clear()
        for w in self._content_frame.winfo_children():
            w.destroy()

    # ------------------------------------------------------------------
    # Barra inferior persistente de puente local
    # ------------------------------------------------------------------

    def _build_bridge_bar(self) -> None:
        for w in self._bridge_bar.winfo_children():
            w.destroy()

        urls = self.service.bridge_server.get_connection_urls()
        running = self.service.bridge_server.is_running
        dot_color = T.SUCCESS if running else T.DANGER
        lan_text = urls["lan_urls"][0] if urls["lan_urls"] else "Sin Wi-Fi detectado"
        info_text = (
            f"Puente local activo  ·  Wi-Fi: {lan_text}  ·  USB: {urls['usb_url']}"
            if running
            else f"Puente local detenido ({self.service.bridge_server.last_error or 'puerto ocupado'})"
        )

        ctk.CTkLabel(
            self._bridge_bar,
            text="●",
            text_color=dot_color,
            font=T.font_sans(13, "bold"),
        ).pack(side="left", padx=(16, 6), pady=8)

        ctk.CTkLabel(
            self._bridge_bar,
            text=info_text,
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12),
        ).pack(side="left", padx=4, pady=8)

        self._toast_label = ctk.CTkLabel(
            self._bridge_bar,
            text="",
            text_color=T.SUCCESS,
            font=T.font_sans(12, "bold"),
        )
        self._toast_label.pack(side="left", padx=16, pady=8)

        ctk.CTkButton(
            self._bridge_bar,
            text="Conectar Teléfono",
            width=144,
            height=30,
            corner_radius=10,
            fg_color=T.BRAND_CONTAINER,
            hover_color=T.SURFACE_HOVER,
            text_color=T.ON_BRAND_CONTAINER,
            border_width=1,
            border_color=T.BRAND,
            font=T.font_sans(12, "bold"),
            command=self._open_connect_phone_dialog,
        ).pack(side="right", padx=16, pady=6)

    def _show_toast(
        self,
        message: str,
        color: T.ColorToken = T.SUCCESS,
        duration_ms: int = 4000,
    ) -> None:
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
            lambda: self._toast_label.configure(text="")
            if self._toast_label.winfo_exists()
            else None,
        )

    def _secure_copy(self, value: str, label: str) -> None:
        self.clipboard_clear()
        self.clipboard_append(value)
        self.update()
        self._last_copied_value = value
        self._show_toast(
            f"{label} copiado (se limpiará en {self.CLIPBOARD_CLEAR_SECONDS}s)"
        )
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
                self._show_toast(
                    "Portapapeles limpiado por seguridad", T.TEXT_SECONDARY, 2500
                )
        except Exception:
            pass
        self._last_copied_value = None
        self._clipboard_after_id = None

    def _on_user_activity(self, _event=None) -> None:
        self._last_activity = time.monotonic()

    def _start_auto_lock_loop(self) -> None:
        def _tick():
            if self._is_closing:
                return
            if self.service.is_authenticated and not self.service.is_locked:
                if (time.monotonic() - self._last_activity) >= self.AUTO_LOCK_SECONDS:
                    self._lock_vault()
            self._auto_lock_after_id = self.after(5000, _tick)

        self._auto_lock_after_id = self.after(5000, _tick)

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

    def _add_auth_theme_button(self) -> None:
        self._auth_theme_btn = ctk.CTkButton(
            self._content_frame,
            text="☀ Claro" if self._appearance_mode == "dark" else "☾ Oscuro",
            width=92,
            height=32,
            corner_radius=12,
            fg_color=T.SURFACE_CARD,
            hover_color=T.SURFACE_HOVER,
            border_width=1,
            border_color=T.BORDER,
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
            command=self.toggle_theme,
        )
        self._auth_theme_btn.place(relx=0.98, rely=0.03, anchor="ne")

    # ------------------------------------------------------------------
    # Vista 1: Login
    # ------------------------------------------------------------------

    def _show_login_view(self) -> None:
        self._clear_content()
        self._add_auth_theme_button()

        wrapper = ctk.CTkFrame(self._content_frame, fg_color=T.BG)
        wrapper.place(relx=0.5, rely=0.49, anchor="center")

        brand_mark = NordicBrandMark(
            wrapper,
            size=78,
            parent_bg=T.BG,
            symbol="🛡",
        )
        brand_mark.pack(pady=(0, 8))
        self._register_theme_callback(brand_mark.apply_theme)

        ctk.CTkLabel(
            wrapper,
            text="LOCKBOX",
            text_color=T.TEXT_PRIMARY,
            font=T.font_sans(26, "bold"),
        ).pack(pady=(0, 4))

        SecurityStatusPill(
            wrapper,
            text="Cifrado Zero-Knowledge · 100% Local",
            tone="success",
        ).pack(pady=(0, 18))

        card = ctk.CTkFrame(
            wrapper,
            fg_color=T.SURFACE_CARD,
            border_width=1,
            border_color=T.BORDER,
            corner_radius=22,
            width=440,
        )
        card.pack(padx=20, pady=4)

        inner = ctk.CTkFrame(card, fg_color="transparent")
        inner.pack(fill="both", expand=True, padx=30, pady=26)

        ctk.CTkLabel(
            inner,
            text="Nombre de usuario",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
            anchor="w",
        ).pack(fill="x")
        user_entry = ctk.CTkEntry(
            inner,
            height=42,
            width=380,
            corner_radius=12,
            fg_color=T.SURFACE_ELEVATED,
            border_color=T.BORDER,
            placeholder_text="Tu nombre de usuario",
            font=T.font_sans(13),
        )
        user_entry.pack(fill="x", pady=(4, 14))

        ctk.CTkLabel(
            inner,
            text="Contraseña maestra",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
            anchor="w",
        ).pack(fill="x")
        pwd_row = ctk.CTkFrame(inner, fg_color="transparent")
        pwd_row.pack(fill="x", pady=(4, 6))
        pwd_entry = ctk.CTkEntry(
            pwd_row,
            height=42,
            corner_radius=12,
            fg_color=T.SURFACE_ELEVATED,
            border_color=T.BORDER,
            show="•",
            placeholder_text="Tu contraseña maestra",
            font=T.font_sans(13),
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
            width=68,
            height=42,
            corner_radius=12,
            fg_color=T.SURFACE_ELEVATED,
            hover_color=T.SURFACE_HOVER,
            border_width=1,
            border_color=T.BORDER,
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
            command=_toggle_pwd,
        )
        eye_btn.pack(side="right", padx=(8, 0))

        err_label = ctk.CTkLabel(
            inner,
            text="",
            text_color=T.DANGER,
            wraplength=360,
            font=T.font_sans(12),
        )
        err_label.pack(pady=(6, 8))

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
                    submit_btn.configure(state="normal", text="Iniciar sesión")
                if err_label.winfo_exists():
                    err_label.configure(text=str(e))

            self._run_async(lambda: self.service.login(u, p), _ok, _fail)

        submit_btn = ctk.CTkButton(
            inner,
            text="Iniciar sesión",
            height=44,
            corner_radius=14,
            fg_color=T.BRAND,
            hover_color=T.BRAND_HOVER,
            text_color=T.ON_BRAND,
            font=T.font_sans(14, "bold"),
            command=_do_login,
        )
        submit_btn.pack(fill="x", pady=(2, 12))
        pwd_entry.bind("<Return>", _do_login)
        user_entry.bind("<Return>", lambda _e: pwd_entry.focus())

        ctk.CTkButton(
            inner,
            text="¿No tienes cuenta? Crear cuenta local",
            height=38,
            corner_radius=12,
            fg_color="transparent",
            hover_color=T.SURFACE_ELEVATED,
            border_width=1,
            border_color=T.BORDER,
            text_color=T.BRAND,
            font=T.font_sans(13, "bold"),
            command=self._show_register_view,
        ).pack(fill="x", pady=(0, 8))

        ctk.CTkButton(
            inner,
            text="Recuperar cuenta con Recovery Key",
            height=30,
            fg_color="transparent",
            hover_color=T.SURFACE_ELEVATED,
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
            command=self._show_recovery_view,
        ).pack(fill="x")

        user_entry.focus()

    # ------------------------------------------------------------------
    # Vista 2: Registro + Respaldo Obligatorio de Recovery Key
    # ------------------------------------------------------------------

    def _show_register_view(self) -> None:
        self._clear_content()
        self._add_auth_theme_button()

        wrapper = ctk.CTkFrame(self._content_frame, fg_color=T.BG)
        wrapper.place(relx=0.5, rely=0.49, anchor="center")

        brand_mark = NordicBrandMark(wrapper, size=68, parent_bg=T.BG, symbol="✚")
        brand_mark.pack(pady=(0, 8))
        self._register_theme_callback(brand_mark.apply_theme)

        ctk.CTkLabel(
            wrapper,
            text="Crear cuenta local (E2EE)",
            text_color=T.TEXT_PRIMARY,
            font=T.font_sans(22, "bold"),
        ).pack(pady=(0, 4))
        ctk.CTkLabel(
            wrapper,
            text="Tus claves se generan y cifran únicamente en este equipo.",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12),
        ).pack(pady=(0, 14))

        card = ctk.CTkFrame(
            wrapper,
            fg_color=T.SURFACE_CARD,
            border_width=1,
            border_color=T.BORDER,
            corner_radius=22,
            width=450,
        )
        card.pack()

        inner = ctk.CTkFrame(card, fg_color="transparent")
        inner.pack(fill="both", expand=True, padx=30, pady=24)

        ctk.CTkLabel(
            inner,
            text="Usuario",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
            anchor="w",
        ).pack(fill="x")
        user_entry = ctk.CTkEntry(
            inner,
            height=40,
            width=390,
            corner_radius=12,
            fg_color=T.SURFACE_ELEVATED,
            border_color=T.BORDER,
            font=T.font_sans(13),
        )
        user_entry.pack(fill="x", pady=(4, 12))

        ctk.CTkLabel(
            inner,
            text="Contraseña maestra (mín. 8 caracteres)",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
            anchor="w",
        ).pack(fill="x")
        pwd1_entry = ctk.CTkEntry(
            inner,
            height=40,
            corner_radius=12,
            fg_color=T.SURFACE_ELEVATED,
            border_color=T.BORDER,
            show="•",
            font=T.font_sans(13),
        )
        pwd1_entry.pack(fill="x", pady=(4, 2))

        strength_bar = PasswordStrengthBar(inner)
        strength_bar.pack(fill="x", pady=(0, 10))
        pwd1_entry.bind("<KeyRelease>", lambda _e: strength_bar.update_password(pwd1_entry.get()))

        ctk.CTkLabel(
            inner,
            text="Confirmar contraseña maestra",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
            anchor="w",
        ).pack(fill="x")
        pwd2_entry = ctk.CTkEntry(
            inner,
            height=40,
            corner_radius=12,
            fg_color=T.SURFACE_ELEVATED,
            border_color=T.BORDER,
            show="•",
            font=T.font_sans(13),
        )
        pwd2_entry.pack(fill="x", pady=(4, 8))

        err_label = ctk.CTkLabel(
            inner,
            text="",
            text_color=T.DANGER,
            wraplength=370,
            font=T.font_sans(12),
        )
        err_label.pack(pady=(2, 8))

        def _do_register():
            u = user_entry.get().strip()
            p1 = pwd1_entry.get()
            p2 = pwd2_entry.get()
            if len(u) < 3:
                err_label.configure(text="El usuario debe tener al menos 3 caracteres.")
                return
            if len(p1) < 8:
                err_label.configure(
                    text="La contraseña maestra debe tener al menos 8 caracteres."
                )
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
                    btn.configure(state="normal", text="Crear cuenta E2EE")
                if err_label.winfo_exists():
                    err_label.configure(text=str(e))

            self._run_async(lambda: self.service.register_account(u, p1), _ok, _fail)

        btn = ctk.CTkButton(
            inner,
            text="Crear cuenta E2EE",
            height=44,
            corner_radius=14,
            fg_color=T.BRAND,
            hover_color=T.BRAND_HOVER,
            text_color=T.ON_BRAND,
            font=T.font_sans(14, "bold"),
            command=_do_register,
        )
        btn.pack(fill="x", pady=(4, 10))

        ctk.CTkButton(
            inner,
            text="← Volver a Iniciar sesión",
            height=34,
            fg_color="transparent",
            hover_color=T.SURFACE_ELEVATED,
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
            command=self._show_login_view,
        ).pack(fill="x")

    def _show_recovery_key_backup_view(self, recovery_key_hex: str) -> None:
        self._clear_content()
        wrapper = ctk.CTkFrame(self._content_frame, fg_color=T.BG)
        wrapper.place(relx=0.5, rely=0.49, anchor="center")

        brand_mark = NordicBrandMark(
            wrapper,
            size=70,
            parent_bg=T.BG,
            symbol="✓",
            accent_token=T.SUCCESS,
            container_token=T.SUCCESS_CONTAINER,
        )
        brand_mark.pack(pady=(0, 8))
        self._register_theme_callback(brand_mark.apply_theme)

        ctk.CTkLabel(
            wrapper,
            text="¡Cuenta E2EE creada!",
            text_color=T.TEXT_PRIMARY,
            font=T.font_sans(22, "bold"),
        ).pack(pady=(0, 12))

        card = ctk.CTkFrame(
            wrapper,
            fg_color=T.SURFACE_CARD,
            border_width=1,
            border_color=T.WARNING,
            corner_radius=22,
            width=580,
        )
        card.pack()

        inner = ctk.CTkFrame(card, fg_color="transparent")
        inner.pack(fill="both", expand=True, padx=30, pady=24)

        ctk.CTkLabel(
            inner,
            text="TU CLAVE DE RECUPERACIÓN (RECOVERY KEY)",
            text_color=T.TEXT_TERTIARY,
            font=T.font_sans(11, "bold"),
            anchor="w",
        ).pack(fill="x", pady=(0, 6))

        key_box = ColoredSecretBox(inner, font_size=14, height_lines=2)
        key_box.pack(fill="x", pady=(0, 10))
        key_box.set_secret(recovery_key_hex, masked=False)
        self._register_theme_callback(key_box.apply_theme)

        ctk.CTkButton(
            inner,
            text="Copiar Recovery Key",
            height=36,
            corner_radius=12,
            fg_color=T.SURFACE_ELEVATED,
            hover_color=T.SURFACE_HOVER,
            text_color=T.BRAND,
            font=T.font_sans(12, "bold"),
            command=lambda: self._secure_copy(recovery_key_hex, "Recovery Key"),
        ).pack(pady=(0, 14))

        warn = ctk.CTkFrame(
            inner,
            fg_color=T.WARNING_CONTAINER,
            border_width=1,
            border_color=T.WARNING,
            corner_radius=12,
        )
        warn.pack(fill="x", pady=(0, 14))
        ctk.CTkLabel(
            warn,
            text=(
                "Guárdala en un lugar físico seguro. Es la ÚNICA forma de recuperar tus "
                "contraseñas si olvidas tu Contraseña Maestra."
            ),
            text_color=T.TEXT_PRIMARY,
            font=T.font_sans(12),
            justify="left",
            wraplength=490,
        ).pack(padx=14, pady=10)

        confirm_var = ctk.BooleanVar(value=False)

        def _toggle_continue():
            cont_btn.configure(state="normal" if confirm_var.get() else "disabled")

        ctk.CTkCheckBox(
            inner,
            text="Confirmo que guardé mi Recovery Key en un lugar seguro.",
            variable=confirm_var,
            command=_toggle_continue,
            font=T.font_sans(13),
            checkbox_width=20,
            checkbox_height=20,
        ).pack(pady=(0, 16))

        cont_btn = ctk.CTkButton(
            inner,
            text="Ir a mi bóveda E2EE",
            height=44,
            corner_radius=14,
            state="disabled",
            fg_color=T.BRAND,
            hover_color=T.BRAND_HOVER,
            text_color=T.ON_BRAND,
            font=T.font_sans(14, "bold"),
            command=self._show_vault_view,
        )
        cont_btn.pack(fill="x")

    # ------------------------------------------------------------------
    # Vista 3: Recuperación con Recovery Key
    # ------------------------------------------------------------------

    def _show_recovery_view(self) -> None:
        self._clear_content()
        self._add_auth_theme_button()

        wrapper = ctk.CTkFrame(self._content_frame, fg_color=T.BG)
        wrapper.place(relx=0.5, rely=0.49, anchor="center")

        brand_mark = NordicBrandMark(wrapper, size=66, parent_bg=T.BG, symbol="🔑")
        brand_mark.pack(pady=(0, 8))
        self._register_theme_callback(brand_mark.apply_theme)

        ctk.CTkLabel(
            wrapper,
            text="Recuperar bóveda E2EE",
            text_color=T.TEXT_PRIMARY,
            font=T.font_sans(22, "bold"),
        ).pack(pady=(0, 4))
        ctk.CTkLabel(
            wrapper,
            text="Introduce tu Recovery Key de 64 caracteres para definir una nueva contraseña maestra.",
            text_color=T.TEXT_SECONDARY,
            wraplength=460,
            font=T.font_sans(12),
        ).pack(pady=(0, 14))

        card = ctk.CTkFrame(
            wrapper,
            fg_color=T.SURFACE_CARD,
            border_width=1,
            border_color=T.BORDER,
            corner_radius=22,
            width=500,
        )
        card.pack()

        inner = ctk.CTkFrame(card, fg_color="transparent")
        inner.pack(fill="both", expand=True, padx=30, pady=24)

        ctk.CTkLabel(
            inner,
            text="Usuario",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
            anchor="w",
        ).pack(fill="x")
        user_entry = ctk.CTkEntry(
            inner,
            height=38,
            width=440,
            corner_radius=12,
            fg_color=T.SURFACE_ELEVATED,
            border_color=T.BORDER,
            font=T.font_sans(13),
        )
        user_entry.pack(fill="x", pady=(4, 10))

        ctk.CTkLabel(
            inner,
            text="Recovery Key (64 hex)",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
            anchor="w",
        ).pack(fill="x")
        rk_entry = ctk.CTkEntry(
            inner,
            height=38,
            corner_radius=12,
            fg_color=T.SURFACE_ELEVATED,
            border_color=T.BORDER,
            font=T.font_mono(12),
        )
        rk_entry.pack(fill="x", pady=(4, 10))

        ctk.CTkLabel(
            inner,
            text="Nueva contraseña maestra",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
            anchor="w",
        ).pack(fill="x")
        p1_entry = ctk.CTkEntry(
            inner,
            height=38,
            corner_radius=12,
            fg_color=T.SURFACE_ELEVATED,
            border_color=T.BORDER,
            show="•",
            font=T.font_sans(13),
        )
        p1_entry.pack(fill="x", pady=(4, 2))

        strength_bar = PasswordStrengthBar(inner)
        strength_bar.pack(fill="x", pady=(0, 8))
        p1_entry.bind("<KeyRelease>", lambda _e: strength_bar.update_password(p1_entry.get()))

        ctk.CTkLabel(
            inner,
            text="Confirmar nueva contraseña",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
            anchor="w",
        ).pack(fill="x")
        p2_entry = ctk.CTkEntry(
            inner,
            height=38,
            corner_radius=12,
            fg_color=T.SURFACE_ELEVATED,
            border_color=T.BORDER,
            show="•",
            font=T.font_sans(13),
        )
        p2_entry.pack(fill="x", pady=(4, 6))

        err_label = ctk.CTkLabel(
            inner,
            text="",
            text_color=T.DANGER,
            wraplength=420,
            font=T.font_sans(12),
        )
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
                    btn.configure(state="normal", text="Recuperar bóveda")
                if err_label.winfo_exists():
                    err_label.configure(text=str(e))

            self._run_async(lambda: self.service.recover_account(u, rk, p1), _ok, _fail)

        btn = ctk.CTkButton(
            inner,
            text="Recuperar bóveda",
            height=42,
            corner_radius=14,
            fg_color=T.BRAND,
            hover_color=T.BRAND_HOVER,
            text_color=T.ON_BRAND,
            font=T.font_sans(14, "bold"),
            command=_do_recover,
        )
        btn.pack(fill="x", pady=(4, 8))

        ctk.CTkButton(
            inner,
            text="← Volver",
            height=32,
            fg_color="transparent",
            hover_color=T.SURFACE_ELEVATED,
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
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
        self._add_auth_theme_button()

        wrapper = ctk.CTkFrame(self._content_frame, fg_color=T.BG)
        wrapper.place(relx=0.5, rely=0.49, anchor="center")

        brand_mark = NordicBrandMark(wrapper, size=82, parent_bg=T.BG, symbol="🔒")
        brand_mark.pack(pady=(0, 10))
        self._register_theme_callback(brand_mark.apply_theme)

        ctk.CTkLabel(
            wrapper,
            text="Bóveda bloqueada",
            text_color=T.TEXT_PRIMARY,
            font=T.font_sans(22, "bold"),
        ).pack(pady=(0, 6))

        if self.service.username:
            SecurityStatusPill(
                wrapper,
                text=self.service.username,
                tone="brand",
            ).pack(pady=(0, 16))

        card = ctk.CTkFrame(
            wrapper,
            fg_color=T.SURFACE_CARD,
            border_width=1,
            border_color=T.BORDER,
            corner_radius=22,
            width=420,
        )
        card.pack()

        inner = ctk.CTkFrame(card, fg_color="transparent")
        inner.pack(fill="both", expand=True, padx=30, pady=24)

        pwd_entry = ctk.CTkEntry(
            inner,
            height=42,
            width=360,
            corner_radius=12,
            fg_color=T.SURFACE_ELEVATED,
            border_color=T.BORDER,
            show="•",
            placeholder_text="Contraseña maestra",
            font=T.font_sans(13),
        )
        pwd_entry.pack(fill="x", pady=(0, 8))

        err_label = ctk.CTkLabel(
            inner,
            text="",
            text_color=T.DANGER,
            wraplength=350,
            font=T.font_sans(12),
        )
        err_label.pack(pady=(0, 8))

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
                        btn.configure(state="normal", text="Desbloquear bóveda")
                    if err_label.winfo_exists():
                        err_label.configure(text=msg)

            def _fail(e: Exception):
                if btn.winfo_exists():
                    btn.configure(state="normal", text="Desbloquear bóveda")
                if err_label.winfo_exists():
                    err_label.configure(text=str(e))

            self._run_async(
                lambda: self.service.unlock_with_master_password(pwd), _ok, _fail
            )

        btn = ctk.CTkButton(
            inner,
            text="Desbloquear bóveda",
            height=44,
            corner_radius=14,
            fg_color=T.BRAND,
            hover_color=T.BRAND_HOVER,
            text_color=T.ON_BRAND,
            font=T.font_sans(14, "bold"),
            command=_do_unlock,
        )
        btn.pack(fill="x", pady=(0, 10))
        pwd_entry.bind("<Return>", _do_unlock)

        ctk.CTkButton(
            inner,
            text="Cerrar sesión",
            height=32,
            fg_color="transparent",
            hover_color=T.SURFACE_ELEVATED,
            text_color=T.TEXT_TERTIARY,
            font=T.font_sans(12, "bold"),
            command=self._do_logout,
        ).pack(fill="x")
        pwd_entry.focus()

    def _do_logout(self) -> None:
        self.service.logout()
        self._credentials_cache = []
        self._selected_cred_id = None
        self._show_login_view()

    # ------------------------------------------------------------------
    # Vista 5: Bóveda Principal (Layout de 3 paneles Nordic Air)
    # ------------------------------------------------------------------

    def _show_vault_view(self) -> None:
        self._clear_content()
        self._last_activity = time.monotonic()

        shell = ctk.CTkFrame(self._content_frame, fg_color=T.BG, corner_radius=0)
        shell.pack(fill="both", expand=True)
        shell.grid_columnconfigure(0, weight=0, minsize=244)
        shell.grid_columnconfigure(1, weight=4, minsize=310)
        shell.grid_columnconfigure(2, weight=6, minsize=400)
        shell.grid_rowconfigure(0, weight=1)

        # ---- Panel 1: Sidebar izquierda ----
        sidebar = ctk.CTkFrame(
            shell,
            fg_color=T.SURFACE_SUBTLE,
            border_width=1,
            border_color=T.BORDER,
            corner_radius=0,
            width=244,
        )
        sidebar.grid(row=0, column=0, sticky="nsew")
        sidebar.grid_propagate(False)

        sb_hdr = ctk.CTkFrame(sidebar, fg_color="transparent")
        sb_hdr.pack(fill="x", padx=16, pady=(18, 12))

        brand_row = ctk.CTkFrame(sb_hdr, fg_color="transparent")
        brand_row.pack(fill="x")
        mini_mark = NordicBrandMark(
            brand_row,
            size=38,
            parent_bg=T.SURFACE_SUBTLE,
            symbol="🛡",
        )
        mini_mark.pack(side="left", padx=(0, 10))
        self._register_theme_callback(mini_mark.apply_theme)

        title_col = ctk.CTkFrame(brand_row, fg_color="transparent")
        title_col.pack(side="left", fill="x", expand=True)
        ctk.CTkLabel(
            title_col,
            text="Mi Bóveda",
            text_color=T.TEXT_PRIMARY,
            font=T.font_sans(17, "bold"),
            anchor="w",
        ).pack(fill="x")
        ctk.CTkLabel(
            title_col,
            text=self.service.username or "Local",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(11),
            anchor="w",
        ).pack(fill="x")

        SecurityStatusPill(
            sb_hdr,
            text="Bóveda protegida E2EE",
            tone="success",
        ).pack(anchor="w", pady=(10, 0))

        ctk.CTkButton(
            sidebar,
            text="+  Nueva credencial",
            height=42,
            corner_radius=14,
            fg_color=T.BRAND,
            hover_color=T.BRAND_HOVER,
            text_color=T.ON_BRAND,
            font=T.font_sans(13, "bold"),
            command=lambda: self._open_credential_modal(None),
        ).pack(fill="x", padx=16, pady=(4, 14))

        ctk.CTkLabel(
            sidebar,
            text="CATEGORÍAS",
            text_color=T.TEXT_TERTIARY,
            font=T.font_sans(10, "bold"),
            anchor="w",
        ).pack(fill="x", padx=18, pady=(0, 4))

        self._sidebar_cats_frame = ctk.CTkScrollableFrame(
            sidebar,
            fg_color="transparent",
            corner_radius=0,
        )
        self._sidebar_cats_frame.pack(fill="both", expand=True, padx=10, pady=(0, 8))

        # Sección inferior de herramientas
        tools = ctk.CTkFrame(sidebar, fg_color="transparent")
        tools.pack(fill="x", side="bottom", padx=12, pady=(4, 14))

        ctk.CTkFrame(tools, height=1, fg_color=T.BORDER).pack(fill="x", pady=(0, 10))

        ctk.CTkLabel(
            tools,
            text="HERRAMIENTAS",
            text_color=T.TEXT_TERTIARY,
            font=T.font_sans(10, "bold"),
            anchor="w",
        ).pack(fill="x", padx=6, pady=(0, 6))

        tool_items = [
            ("✦  Generador de claves", lambda: self._open_password_generator(None)),
            ("⚙  Administrar categorías", self._open_categories_modal),
            ("💾  Respaldo USB (.lockbox)", self._open_backup_modal),
            ("↻  Sincronizar", self._manual_sync),
        ]
        for label, cmd in tool_items:
            ctk.CTkButton(
                tools,
                text=label,
                height=34,
                corner_radius=10,
                anchor="w",
                fg_color="transparent",
                hover_color=T.SURFACE_HOVER,
                text_color=T.TEXT_SECONDARY,
                font=T.font_sans(12, "bold"),
                command=cmd,
            ).pack(fill="x", pady=1)

        self._theme_toggle_btn = ctk.CTkButton(
            tools,
            text="☀  Modo claro" if self._appearance_mode == "dark" else "☾  Modo oscuro",
            height=34,
            corner_radius=10,
            anchor="w",
            fg_color="transparent",
            hover_color=T.SURFACE_HOVER,
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
            command=self.toggle_theme,
        )
        self._theme_toggle_btn.pack(fill="x", pady=(1, 8))

        bottom_actions = ctk.CTkFrame(tools, fg_color="transparent")
        bottom_actions.pack(fill="x")
        bottom_actions.grid_columnconfigure(0, weight=1)
        bottom_actions.grid_columnconfigure(1, weight=1)

        ctk.CTkButton(
            bottom_actions,
            text="🔒 Bloquear",
            height=34,
            corner_radius=10,
            fg_color=T.SURFACE_CARD,
            hover_color=T.SURFACE_HOVER,
            border_width=1,
            border_color=T.BORDER,
            text_color=T.TEXT_PRIMARY,
            font=T.font_sans(12, "bold"),
            command=self._lock_vault,
        ).grid(row=0, column=0, sticky="ew", padx=(0, 4))

        ctk.CTkButton(
            bottom_actions,
            text="Salir",
            height=34,
            corner_radius=10,
            fg_color=T.DANGER_CONTAINER,
            hover_color=T.SURFACE_HOVER,
            text_color=T.DANGER,
            font=T.font_sans(12, "bold"),
            command=self._do_logout,
        ).grid(row=0, column=1, sticky="ew", padx=(4, 0))

        # ---- Panel 2: Lista central de credenciales ----
        center_col = ctk.CTkFrame(shell, fg_color=T.BG, corner_radius=0)
        center_col.grid(row=0, column=1, sticky="nsew", padx=(16, 8), pady=16)

        search_row = ctk.CTkFrame(
            center_col,
            fg_color=T.SURFACE_CARD,
            border_width=1,
            border_color=T.BORDER,
            corner_radius=18,
            height=42,
        )
        search_row.pack(fill="x", pady=(0, 10))
        search_row.pack_propagate(False)

        ctk.CTkLabel(
            search_row,
            text="🔍",
            text_color=T.BRAND,
            font=T.font_sans(13),
        ).pack(side="left", padx=(14, 6))

        search_entry = ctk.CTkEntry(
            search_row,
            height=36,
            border_width=0,
            fg_color=T.SURFACE_CARD,
            textvariable=self._search_var,
            placeholder_text="Buscar credenciales...",
            font=T.font_sans(13),
        )
        search_entry.pack(side="left", fill="both", expand=True)
        search_entry.bind("<KeyRelease>", lambda _e: self._on_search_change())

        self._clear_search_btn = ctk.CTkButton(
            search_row,
            text="×",
            width=30,
            height=30,
            corner_radius=10,
            fg_color="transparent",
            hover_color=T.SURFACE_ELEVATED,
            text_color=T.TEXT_TERTIARY,
            font=T.font_sans(15, "bold"),
            command=self._clear_search,
        )

        self._count_label = ctk.CTkLabel(
            center_col,
            text="0 CREDENCIALES",
            text_color=T.TEXT_TERTIARY,
            font=T.font_mono(11, "bold"),
            anchor="w",
        )
        self._count_label.pack(fill="x", padx=6, pady=(0, 6))

        self._list_frame = ctk.CTkScrollableFrame(
            center_col,
            fg_color="transparent",
            corner_radius=0,
        )
        self._list_frame.pack(fill="both", expand=True)

        # ---- Panel 3: Detalle derecho ----
        self._detail_frame = ctk.CTkFrame(
            shell,
            fg_color=T.SURFACE_CARD,
            border_width=1,
            border_color=T.BORDER,
            corner_radius=20,
        )
        self._detail_frame.grid(row=0, column=2, sticky="nsew", padx=(8, 16), pady=16)

        self._reload_vault_data()

    def _on_search_change(self) -> None:
        if hasattr(self, "_clear_search_btn") and self._clear_search_btn.winfo_exists():
            if self._search_var.get().strip():
                self._clear_search_btn.pack(side="right", padx=(0, 6))
            else:
                self._clear_search_btn.pack_forget()
        self._render_credential_list()

    def _clear_search(self) -> None:
        self._search_var.set("")
        self._on_search_change()

    def _reload_vault_data(self) -> None:
        if not self.service.is_authenticated or self.service.is_locked:
            return
        try:
            self._credentials_cache = self.service.list_credentials()
        except Exception as e:
            self._show_toast(f"Error leyendo bóveda: {e}", T.DANGER)
            return
        self._render_sidebar_categories()
        self._render_credential_list()
        self._render_detail_panel()

    def _render_sidebar_categories(self) -> None:
        if (
            not hasattr(self, "_sidebar_cats_frame")
            or not self._sidebar_cats_frame.winfo_exists()
        ):
            return
        for w in self._sidebar_cats_frame.winfo_children():
            w.destroy()

        counts: Dict[str, int] = {}
        for c in self._credentials_cache:
            key = str(c.get("categoria") or "Otros").strip().lower()
            counts[key] = counts.get(key, 0) + 1

        cats = ["Todas"] + self.service.all_categories(self._credentials_cache)
        if not any(c.lower() == self._selected_category.lower() for c in cats):
            self._selected_category = "Todas"

        for cat in cats:
            is_sel = cat.lower() == self._selected_category.lower()
            count = (
                len(self._credentials_cache)
                if cat == "Todas"
                else counts.get(cat.lower(), 0)
            )
            row = ctk.CTkFrame(
                self._sidebar_cats_frame,
                fg_color=T.BRAND_CONTAINER if is_sel else "transparent",
                corner_radius=12,
                cursor="hand2",
            )
            row.pack(fill="x", pady=2, padx=2)

            lbl = ctk.CTkLabel(
                row,
                text=cat,
                text_color=T.ON_BRAND_CONTAINER if is_sel else T.TEXT_SECONDARY,
                font=T.font_sans(13, "bold" if is_sel else "normal"),
                anchor="w",
            )
            lbl.pack(side="left", fill="x", expand=True, padx=(10, 4), pady=7)

            badge = ctk.CTkLabel(
                row,
                text=str(count),
                text_color=T.ON_BRAND_CONTAINER if is_sel else T.TEXT_TERTIARY,
                font=T.font_mono(11, "bold"),
            )
            badge.pack(side="right", padx=(0, 10))

            for w in (row, lbl, badge):
                w.bind("<Button-1>", lambda _e, c=cat: self._select_category(c))

    def _select_category(self, category: str) -> None:
        self._selected_category = category
        self._render_sidebar_categories()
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
                hay = " ".join(
                    [
                        str(cred.get("sitio_web") or ""),
                        str(cred.get("login_user") or ""),
                        cat_val,
                        str(cred.get("notas") or ""),
                    ]
                ).lower()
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
        if hasattr(self, "_count_label") and self._count_label.winfo_exists():
            suffix = "CREDENCIAL" if len(items) == 1 else "CREDENCIALES"
            self._count_label.configure(text=f"{len(items)} {suffix}")

        if not items:
            empty = ctk.CTkFrame(self._list_frame, fg_color="transparent")
            empty.pack(fill="x", pady=48, padx=16)
            mark = NordicBrandMark(
                empty,
                size=64,
                parent_bg=T.BG,
                symbol="🔍" if self._search_var.get().strip() else "🔒",
            )
            mark.pack(pady=(0, 12))
            self._register_theme_callback(mark.apply_theme)

            msg = (
                "Sin resultados para tu búsqueda."
                if self._search_var.get().strip() or self._selected_category != "Todas"
                else "No tienes credenciales guardadas."
            )
            ctk.CTkLabel(
                empty,
                text=msg,
                text_color=T.TEXT_PRIMARY,
                font=T.font_sans(14, "bold"),
            ).pack(pady=(0, 4))
            ctk.CTkLabel(
                empty,
                text=(
                    "Prueba con otro término o selecciona «Todas»."
                    if self._search_var.get().strip() or self._selected_category != "Todas"
                    else "Pulsa «+ Nueva credencial» para cifrar tu primera contraseña."
                ),
                text_color=T.TEXT_SECONDARY,
                font=T.font_sans(12),
                wraplength=260,
                justify="center",
            ).pack()
            return

        for cred in items:
            cid = cred["id"]
            is_sel = cid == self._selected_cred_id
            card = ctk.CTkFrame(
                self._list_frame,
                fg_color=T.SURFACE_ELEVATED if is_sel else T.SURFACE_CARD,
                border_width=1,
                border_color=T.BRAND if is_sel else T.BORDER,
                corner_radius=16,
                cursor="hand2",
            )
            card.pack(fill="x", pady=4, padx=2)

            site = str(cred.get("sitio_web") or "Sin título")
            user = str(cred.get("login_user") or "")
            cat = str(cred.get("categoria") or "Otros")
            has_notes = bool(str(cred.get("notas") or "").strip())

            row = ctk.CTkFrame(card, fg_color="transparent")
            row.pack(fill="x", padx=12, pady=10)

            avatar = ServiceAvatar(row, sitio_web=site, categoria=cat, size=42)
            avatar.pack(side="left", padx=(0, 12))

            text_col = ctk.CTkFrame(row, fg_color="transparent")
            text_col.pack(side="left", fill="x", expand=True)

            title_line = ctk.CTkFrame(text_col, fg_color="transparent")
            title_line.pack(fill="x")
            lbl_site = ctk.CTkLabel(
                title_line,
                text=site,
                text_color=T.TEXT_PRIMARY,
                font=T.font_sans(14, "bold"),
                anchor="w",
            )
            lbl_site.pack(side="left", fill="x", expand=True)

            if has_notes:
                ctk.CTkLabel(
                    title_line,
                    text="📝",
                    text_color=T.TEXT_TERTIARY,
                    font=T.font_sans(11),
                ).pack(side="right", padx=(4, 0))

            lbl_user = ctk.CTkLabel(
                text_col,
                text=user,
                text_color=T.TEXT_SECONDARY,
                font=T.font_sans(12),
                anchor="w",
            )
            lbl_user.pack(fill="x")

            copy_btn = ctk.CTkButton(
                row,
                text="Copiar",
                width=64,
                height=30,
                corner_radius=10,
                fg_color=T.BRAND_CONTAINER if is_sel else T.SURFACE_ELEVATED,
                hover_color=T.SURFACE_HOVER,
                text_color=T.ON_BRAND_CONTAINER if is_sel else T.TEXT_SECONDARY,
                font=T.font_sans(11, "bold"),
                command=lambda p=str(cred.get("password") or ""): self._secure_copy(
                    p, "Contraseña"
                ),
            )
            copy_btn.pack(side="right", padx=(8, 0))

            def _select(_e=None, target_id=cid):
                self._selected_cred_id = target_id
                self._render_credential_list()
                self._render_detail_panel()

            for widget in (card, row, avatar, avatar.label_widget, text_col, title_line, lbl_site, lbl_user):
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
            empty = ctk.CTkFrame(self._detail_frame, fg_color="transparent")
            empty.place(relx=0.5, rely=0.5, anchor="center")

            mark = NordicBrandMark(
                empty,
                size=76,
                parent_bg=T.SURFACE_CARD,
                symbol="🛡",
            )
            mark.pack(pady=(0, 14))
            self._register_theme_callback(mark.apply_theme)

            ctk.CTkLabel(
                empty,
                text="Selecciona una credencial",
                text_color=T.TEXT_PRIMARY,
                font=T.font_sans(17, "bold"),
            ).pack(pady=(0, 4))
            ctk.CTkLabel(
                empty,
                text="Elige una entrada de la lista para ver sus detalles,\no crea una nueva contraseña segura.",
                text_color=T.TEXT_SECONDARY,
                font=T.font_sans(12),
                justify="center",
            ).pack(pady=(0, 18))

            actions = ctk.CTkFrame(empty, fg_color="transparent")
            actions.pack()
            ctk.CTkButton(
                actions,
                text="+ Nueva credencial",
                height=38,
                corner_radius=12,
                fg_color=T.BRAND,
                hover_color=T.BRAND_HOVER,
                text_color=T.ON_BRAND,
                font=T.font_sans(13, "bold"),
                command=lambda: self._open_credential_modal(None),
            ).pack(side="left", padx=6)
            ctk.CTkButton(
                actions,
                text="✦ Generador",
                height=38,
                corner_radius=12,
                fg_color=T.SURFACE_ELEVATED,
                hover_color=T.SURFACE_HOVER,
                text_color=T.TEXT_PRIMARY,
                font=T.font_sans(13, "bold"),
                command=lambda: self._open_password_generator(None),
            ).pack(side="left", padx=6)
            return

        scroll = ctk.CTkScrollableFrame(
            self._detail_frame,
            fg_color="transparent",
            corner_radius=0,
        )
        scroll.pack(fill="both", expand=True, padx=18, pady=18)

        site = str(cred.get("sitio_web") or "")
        user = str(cred.get("login_user") or "")
        cat = str(cred.get("categoria") or "Otros")
        real_pwd = str(cred.get("password") or "")
        notes = str(cred.get("notas") or "").strip()

        # Hero Header
        hero = ctk.CTkFrame(scroll, fg_color="transparent")
        hero.pack(fill="x", padx=6, pady=(4, 18))

        hero_avatar = ServiceAvatar(hero, sitio_web=site, categoria=cat, size=56)
        hero_avatar.pack(side="left", padx=(0, 14))

        hero_meta = ctk.CTkFrame(hero, fg_color="transparent")
        hero_meta.pack(side="left", fill="x", expand=True)

        ctk.CTkLabel(
            hero_meta,
            text=site,
            text_color=T.TEXT_PRIMARY,
            font=T.font_sans(21, "bold"),
            anchor="w",
        ).pack(fill="x")
        ctk.CTkLabel(
            hero_meta,
            text=user,
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(13),
            anchor="w",
        ).pack(fill="x", pady=(1, 6))

        cat_pill = ctk.CTkLabel(
            hero_meta,
            text=cat,
            fg_color=T.BRAND_CONTAINER,
            text_color=T.ON_BRAND_CONTAINER,
            corner_radius=999,
            font=T.font_sans(11, "bold"),
            padx=10,
            pady=2,
        )
        cat_pill.pack(anchor="w")

        hero_btns = ctk.CTkFrame(hero, fg_color="transparent")
        hero_btns.pack(side="right", anchor="n")

        ctk.CTkButton(
            hero_btns,
            text="Editar",
            width=76,
            height=34,
            corner_radius=10,
            fg_color=T.BRAND_CONTAINER,
            hover_color=T.SURFACE_HOVER,
            text_color=T.ON_BRAND_CONTAINER,
            font=T.font_sans(12, "bold"),
            command=lambda c=cred: self._open_credential_modal(c),
        ).pack(side="left", padx=(0, 6))

        ctk.CTkButton(
            hero_btns,
            text="Eliminar",
            width=82,
            height=34,
            corner_radius=10,
            fg_color=T.DANGER_CONTAINER,
            hover_color=T.SURFACE_HOVER,
            text_color=T.DANGER,
            font=T.font_sans(12, "bold"),
            command=lambda c=cred: self._confirm_delete_credential(c),
        ).pack(side="left")

        # Bloque único de acceso (sin redundancias)
        ctk.CTkLabel(
            scroll,
            text="ACCESO",
            text_color=T.TEXT_TERTIARY,
            font=T.font_sans(10, "bold"),
            anchor="w",
        ).pack(fill="x", padx=8, pady=(0, 6))

        access_card = ctk.CTkFrame(
            scroll,
            fg_color=T.SURFACE_SUBTLE,
            border_width=1,
            border_color=T.BORDER,
            corner_radius=18,
        )
        access_card.pack(fill="x", padx=6, pady=(0, 16))

        # Fila Usuario
        user_pad = ctk.CTkFrame(access_card, fg_color="transparent")
        user_pad.pack(fill="x", padx=16, pady=(14, 12))
        ctk.CTkLabel(
            user_pad,
            text="Usuario / correo",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(11, "bold"),
            anchor="w",
        ).pack(fill="x")

        u_row = ctk.CTkFrame(user_pad, fg_color="transparent")
        u_row.pack(fill="x", pady=(4, 0))
        ctk.CTkLabel(
            u_row,
            text=user,
            text_color=T.TEXT_PRIMARY,
            font=T.font_sans(14, "bold"),
            anchor="w",
        ).pack(side="left", fill="x", expand=True)
        ctk.CTkButton(
            u_row,
            text="Copiar",
            width=72,
            height=30,
            corner_radius=10,
            fg_color=T.SURFACE_CARD,
            hover_color=T.SURFACE_HOVER,
            border_width=1,
            border_color=T.BORDER,
            text_color=T.TEXT_PRIMARY,
            font=T.font_sans(11, "bold"),
            command=lambda u=user: self._secure_copy(u, "Usuario"),
        ).pack(side="right")

        ctk.CTkFrame(access_card, height=1, fg_color=T.BORDER).pack(fill="x")

        # Fila Contraseña con resaltado cromático al revelar
        pwd_pad = ctk.CTkFrame(access_card, fg_color="transparent")
        pwd_pad.pack(fill="x", padx=16, pady=(12, 16))
        ctk.CTkLabel(
            pwd_pad,
            text="Contraseña",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(11, "bold"),
            anchor="w",
        ).pack(fill="x", pady=(0, 6))

        secret_box = ColoredSecretBox(pwd_pad, font_size=15, height_lines=1)
        secret_box.pack(fill="x")
        secret_box.set_secret(real_pwd, masked=True)
        self._register_theme_callback(secret_box.apply_theme)

        strength_bar = PasswordStrengthBar(pwd_pad)
        strength_bar.pack(fill="x", pady=(4, 12))
        strength_bar.update_password(real_pwd)

        shown_state = {"visible": False}

        def _toggle_secret():
            shown_state["visible"] = not shown_state["visible"]
            secret_box.set_secret(real_pwd, masked=not shown_state["visible"])
            reveal_btn.configure(
                text="Ocultar" if shown_state["visible"] else "Mostrar"
            )

        action_row = ctk.CTkFrame(pwd_pad, fg_color="transparent")
        action_row.pack(fill="x")
        action_row.grid_columnconfigure(0, weight=1)
        action_row.grid_columnconfigure(1, weight=1)

        reveal_btn = ctk.CTkButton(
            action_row,
            text="Mostrar",
            height=38,
            corner_radius=12,
            fg_color=T.SURFACE_CARD,
            hover_color=T.SURFACE_HOVER,
            border_width=1,
            border_color=T.BRAND,
            text_color=T.TEXT_PRIMARY,
            font=T.font_sans(13, "bold"),
            command=_toggle_secret,
        )
        reveal_btn.grid(row=0, column=0, sticky="ew", padx=(0, 6))

        ctk.CTkButton(
            action_row,
            text="Copiar clave",
            height=38,
            corner_radius=12,
            fg_color=T.BRAND,
            hover_color=T.BRAND_HOVER,
            text_color=T.ON_BRAND,
            font=T.font_sans(13, "bold"),
            command=lambda p=real_pwd: self._secure_copy(p, "Contraseña"),
        ).grid(row=0, column=1, sticky="ew", padx=(6, 0))

        # Notas cifradas (solo si existen)
        if notes:
            ctk.CTkLabel(
                scroll,
                text="NOTAS CIFRADAS",
                text_color=T.TEXT_TERTIARY,
                font=T.font_sans(10, "bold"),
                anchor="w",
            ).pack(fill="x", padx=8, pady=(0, 6))

            notes_card = ctk.CTkFrame(
                scroll,
                fg_color=T.SURFACE_SUBTLE,
                border_width=1,
                border_color=T.BORDER,
                corner_radius=18,
            )
            notes_card.pack(fill="x", padx=6)

            notes_box = ctk.CTkTextbox(
                notes_card,
                height=100,
                fg_color=T.SURFACE_SUBTLE,
                border_width=0,
                text_color=T.TEXT_PRIMARY,
                font=T.font_sans(13),
            )
            notes_box.pack(fill="x", padx=12, pady=10)
            notes_box.insert("1.0", notes)
            notes_box.configure(state="disabled")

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
    # Modal: Generador de contraseñas
    # ------------------------------------------------------------------

    def _open_password_generator(
        self,
        on_use: Optional[Callable[[str], None]] = None,
    ) -> PasswordGeneratorModal:
        return PasswordGeneratorModal(
            self,
            on_use_password=on_use,
            on_copy_password=self._secure_copy,
        )

    # ------------------------------------------------------------------
    # Modal: Agregar / Editar credencial
    # ------------------------------------------------------------------

    def _open_credential_modal(self, existing: Optional[Dict[str, Any]]) -> None:
        win = ctk.CTkToplevel(self)
        win.title("Editar credencial" if existing else "Nueva credencial")
        win.configure(fg_color=T.BG)
        win.transient(self)
        win.grab_set()
        center_modal(win, self, 500, 640)

        frame = ctk.CTkFrame(
            win,
            fg_color=T.SURFACE_CARD,
            border_width=1,
            border_color=T.BORDER,
            corner_radius=20,
        )
        frame.pack(fill="both", expand=True, padx=16, pady=16)

        hdr = ctk.CTkFrame(frame, fg_color="transparent")
        hdr.pack(fill="x", padx=22, pady=(20, 12))

        preview_avatar = ServiceAvatar(
            hdr,
            sitio_web=str(existing.get("sitio_web") or "") if existing else "",
            categoria=str(existing.get("categoria") or "Otros") if existing else "Otros",
            size=48,
        )
        preview_avatar.pack(side="left", padx=(0, 12))

        ctk.CTkLabel(
            hdr,
            text="Editar Credencial" if existing else "Nueva credencial",
            text_color=T.TEXT_PRIMARY,
            font=T.font_sans(19, "bold"),
        ).pack(side="left")

        ctk.CTkLabel(
            frame,
            text="Sitio web / aplicación",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
            anchor="w",
        ).pack(fill="x", padx=22)
        site_entry = ctk.CTkEntry(
            frame,
            height=38,
            corner_radius=12,
            fg_color=T.SURFACE_ELEVATED,
            border_color=T.BORDER,
            placeholder_text="ej. github.com",
            font=T.font_sans(13),
        )
        site_entry.pack(fill="x", padx=22, pady=(4, 10))

        ctk.CTkLabel(
            frame,
            text="Usuario / correo",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
            anchor="w",
        ).pack(fill="x", padx=22)
        user_entry = ctk.CTkEntry(
            frame,
            height=38,
            corner_radius=12,
            fg_color=T.SURFACE_ELEVATED,
            border_color=T.BORDER,
            font=T.font_sans(13),
        )
        user_entry.pack(fill="x", padx=22, pady=(4, 10))

        ctk.CTkLabel(
            frame,
            text="Contraseña",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
            anchor="w",
        ).pack(fill="x", padx=22)
        pwd_row = ctk.CTkFrame(frame, fg_color="transparent")
        pwd_row.pack(fill="x", padx=22, pady=(4, 2))
        pwd_entry = ctk.CTkEntry(
            pwd_row,
            height=38,
            corner_radius=12,
            fg_color=T.SURFACE_ELEVATED,
            border_color=T.BORDER,
            font=T.font_mono(13),
        )
        pwd_entry.pack(side="left", fill="x", expand=True)

        strength_bar = PasswordStrengthBar(frame)
        strength_bar.pack(fill="x", padx=22, pady=(0, 8))

        def _apply_generated(pwd: str) -> None:
            pwd_entry.delete(0, "end")
            pwd_entry.insert(0, pwd)
            strength_bar.update_password(pwd)

        ctk.CTkButton(
            pwd_row,
            text="✦ Generar",
            width=98,
            height=38,
            corner_radius=12,
            fg_color=T.BRAND_CONTAINER,
            hover_color=T.SURFACE_HOVER,
            text_color=T.ON_BRAND_CONTAINER,
            font=T.font_sans(12, "bold"),
            command=lambda: self._open_password_generator(_apply_generated),
        ).pack(side="right", padx=(8, 0))

        cats = self.service.all_categories(self._credentials_cache)
        new_cat_label = "+ Nueva categoría..."
        cat_var = ctk.StringVar(
            value=str(existing.get("categoria") or "Otros") if existing else "Otros"
        )
        if cat_var.get() not in cats:
            cats.append(cat_var.get())

        def _update_avatar(_e=None):
            preview_avatar.set_service(site_entry.get(), cat_var.get())

        site_entry.bind("<KeyRelease>", _update_avatar)
        pwd_entry.bind(
            "<KeyRelease>", lambda _e: strength_bar.update_password(pwd_entry.get())
        )

        def _on_cat_change(choice: str):
            if choice == new_cat_label:
                dlg = ctk.CTkInputDialog(
                    text="Nombre de la nueva categoría:", title="Nueva categoría"
                )
                new_name = dlg.get_input()
                if new_name and new_name.strip():
                    try:
                        created = self.service.add_custom_category(new_name.strip())
                        updated_vals = self.service.all_categories(
                            self._credentials_cache
                        ) + [new_cat_label]
                        cat_menu.configure(values=updated_vals)
                        cat_var.set(created)
                        _update_avatar()
                        return
                    except Exception as e:
                        messagebox.showerror("Categoría", str(e), parent=win)
                cat_var.set("Otros")
            _update_avatar()

        ctk.CTkLabel(
            frame,
            text="Categoría",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
            anchor="w",
        ).pack(fill="x", padx=22)
        cat_menu = ctk.CTkOptionMenu(
            frame,
            values=cats + [new_cat_label],
            variable=cat_var,
            command=_on_cat_change,
            fg_color=T.SURFACE_ELEVATED,
            button_color=T.SURFACE_HOVER,
            text_color=T.TEXT_PRIMARY,
            corner_radius=12,
            height=38,
            font=T.font_sans(13),
        )
        cat_menu.pack(fill="x", padx=22, pady=(4, 10))

        ctk.CTkLabel(
            frame,
            text="Notas (opcional)",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
            anchor="w",
        ).pack(fill="x", padx=22)
        notes_box = ctk.CTkTextbox(
            frame,
            height=96,
            corner_radius=12,
            fg_color=T.SURFACE_ELEVATED,
            border_width=1,
            border_color=T.BORDER,
            font=T.font_sans(13),
        )
        notes_box.pack(fill="x", padx=22, pady=(4, 14))

        if existing:
            site_entry.insert(0, str(existing.get("sitio_web") or ""))
            user_entry.insert(0, str(existing.get("login_user") or ""))
            pwd_entry.insert(0, str(existing.get("password") or ""))
            notes_box.insert("1.0", str(existing.get("notas") or ""))
            strength_bar.update_password(pwd_entry.get())
            _update_avatar()

        def _save():
            s = site_entry.get().strip()
            u = user_entry.get().strip()
            p = pwd_entry.get()
            c = cat_var.get()
            n = notes_box.get("1.0", "end-1c")
            if not s or not u or not p:
                messagebox.showwarning(
                    "Campos requeridos",
                    "Completa sitio web, usuario y contraseña.",
                    parent=win,
                )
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
            text="Guardar Cambios" if existing else "Guardar credencial",
            height=44,
            corner_radius=14,
            fg_color=T.BRAND,
            hover_color=T.BRAND_HOVER,
            text_color=T.ON_BRAND,
            font=T.font_sans(14, "bold"),
            command=_save,
        ).pack(fill="x", padx=22, pady=(2, 18))

    # ------------------------------------------------------------------
    # Modal: Administrar categorías personalizadas
    # ------------------------------------------------------------------

    def _open_categories_modal(self) -> None:
        win = ctk.CTkToplevel(self)
        win.title("Categorías personalizadas")
        win.configure(fg_color=T.BG)
        win.transient(self)
        win.grab_set()
        center_modal(win, self, 460, 490)

        frame = ctk.CTkFrame(
            win,
            fg_color=T.SURFACE_CARD,
            border_width=1,
            border_color=T.BORDER,
            corner_radius=20,
        )
        frame.pack(fill="both", expand=True, padx=16, pady=16)

        ctk.CTkLabel(
            frame,
            text="Categorías personalizadas",
            text_color=T.TEXT_PRIMARY,
            font=T.font_sans(18, "bold"),
        ).pack(anchor="w", padx=20, pady=(18, 2))
        ctk.CTkLabel(
            frame,
            text="Se cifran con tu clave de bóveda (AES-256-GCM).",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12),
        ).pack(anchor="w", padx=20, pady=(0, 14))

        add_row = ctk.CTkFrame(frame, fg_color="transparent")
        add_row.pack(fill="x", padx=20, pady=(0, 12))
        add_entry = ctk.CTkEntry(
            add_row,
            height=38,
            corner_radius=12,
            fg_color=T.SURFACE_ELEVATED,
            border_color=T.BORDER,
            placeholder_text="Ej: Inversiones",
            font=T.font_sans(13),
        )
        add_entry.pack(side="left", fill="x", expand=True)

        list_box = ctk.CTkScrollableFrame(
            frame,
            fg_color=T.SURFACE_SUBTLE,
            corner_radius=14,
        )
        list_box.pack(fill="both", expand=True, padx=20, pady=(0, 18))

        def _refresh_list():
            for w in list_box.winfo_children():
                w.destroy()
            cats = self.service.custom_categories
            if not cats:
                ctk.CTkLabel(
                    list_box,
                    text="Aún no tienes categorías personalizadas.",
                    text_color=T.TEXT_SECONDARY,
                    font=T.font_sans(12),
                ).pack(pady=32)
                return
            for cat in cats:
                row = ctk.CTkFrame(
                    list_box,
                    fg_color=T.SURFACE_CARD,
                    border_width=1,
                    border_color=T.BORDER,
                    corner_radius=12,
                )
                row.pack(fill="x", pady=4, padx=4)
                ctk.CTkLabel(
                    row,
                    text=cat,
                    text_color=T.TEXT_PRIMARY,
                    font=T.font_sans(13, "bold"),
                    anchor="w",
                ).pack(side="left", padx=12, pady=9, fill="x", expand=True)

                def _rename(c=cat):
                    dlg = ctk.CTkInputDialog(
                        text=f'Nuevo nombre para "{c}":', title="Renombrar categoría"
                    )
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

                ctk.CTkButton(
                    row,
                    text="Renombrar",
                    width=84,
                    height=28,
                    corner_radius=8,
                    fg_color=T.SURFACE_ELEVATED,
                    hover_color=T.SURFACE_HOVER,
                    text_color=T.TEXT_PRIMARY,
                    font=T.font_sans(11, "bold"),
                    command=_rename,
                ).pack(side="right", padx=4, pady=6)
                ctk.CTkButton(
                    row,
                    text="Eliminar",
                    width=72,
                    height=28,
                    corner_radius=8,
                    fg_color=T.DANGER_CONTAINER,
                    hover_color=T.SURFACE_HOVER,
                    text_color=T.DANGER,
                    font=T.font_sans(11, "bold"),
                    command=_delete,
                ).pack(side="right", padx=4, pady=6)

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

        ctk.CTkButton(
            add_row,
            text="Crear",
            width=82,
            height=38,
            corner_radius=12,
            fg_color=T.BRAND,
            hover_color=T.BRAND_HOVER,
            text_color=T.ON_BRAND,
            font=T.font_sans(13, "bold"),
            command=_create,
        ).pack(side="right", padx=(8, 0))
        _refresh_list()

    # ------------------------------------------------------------------
    # Modal: Respaldo cifrado USB `.lockbox`
    # ------------------------------------------------------------------

    def _open_backup_modal(self) -> None:
        win = ctk.CTkToplevel(self)
        win.title("Respaldo Cifrado USB (.lockbox)")
        win.configure(fg_color=T.BG)
        win.transient(self)
        win.grab_set()
        center_modal(win, self, 480, 350)

        frame = ctk.CTkFrame(
            win,
            fg_color=T.SURFACE_CARD,
            border_width=1,
            border_color=T.BORDER,
            corner_radius=20,
        )
        frame.pack(fill="both", expand=True, padx=16, pady=16)

        ctk.CTkLabel(
            frame,
            text="Respaldo cifrado (.lockbox)",
            text_color=T.TEXT_PRIMARY,
            font=T.font_sans(18, "bold"),
        ).pack(anchor="w", padx=22, pady=(20, 6))
        ctk.CTkLabel(
            frame,
            text=(
                "Compatible 100% con Lockbox Android.\n"
                "El archivo se cifra con Argon2id + AES-256-GCM: nadie puede leer tus "
                "contraseñas sin la contraseña del respaldo."
            ),
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12),
            justify="left",
            wraplength=410,
        ).pack(anchor="w", padx=22, pady=(0, 20))

        def _export():
            dlg1 = ctk.CTkInputDialog(
                text="Crea una contraseña para el respaldo (mín. 8 caracteres):",
                title="Exportar respaldo",
            )
            pwd1 = dlg1.get_input()
            if not pwd1:
                return
            if len(pwd1) < 8:
                messagebox.showwarning(
                    "Contraseña corta", "Debe tener al menos 8 caracteres.", parent=win
                )
                return
            dlg2 = ctk.CTkInputDialog(
                text="Confirma la contraseña del respaldo:", title="Confirmar contraseña"
            )
            pwd2 = dlg2.get_input()
            if pwd1 != pwd2:
                messagebox.showwarning(
                    "No coincide", "Las contraseñas no coinciden.", parent=win
                )
                return
            target = filedialog.asksaveasfilename(
                parent=win,
                title="Guardar respaldo cifrado",
                defaultextension=".lockbox",
                initialfile="lockbox_respaldo.lockbox",
                filetypes=[
                    ("Respaldo Lockbox", "*.lockbox"),
                    ("Todos los archivos", "*.*"),
                ],
            )
            if not target:
                return
            try:
                count = self.service.export_backup_to_file(target, pwd1)
                self._show_toast(f"Respaldo exportado ({count} credenciales)")
                messagebox.showinfo(
                    "Respaldo listo",
                    f"Se exportaron {count} credenciales cifradas en:\n{target}",
                    parent=win,
                )
            except (BackupFormatError, Exception) as e:
                messagebox.showerror("Error exportando", str(e), parent=win)

        def _import():
            src = filedialog.askopenfilename(
                parent=win,
                title="Seleccionar archivo .lockbox",
                filetypes=[
                    ("Respaldo Lockbox", "*.lockbox"),
                    ("Todos los archivos", "*.*"),
                ],
            )
            if not src:
                return
            try:
                with open(src, "r", encoding="utf-8") as f:
                    raw = f.read()
                if not is_valid_backup_envelope(raw):
                    messagebox.showerror(
                        "Archivo inválido",
                        "No es un archivo .lockbox válido.",
                        parent=win,
                    )
                    return
            except Exception as e:
                messagebox.showerror("Error leyendo", str(e), parent=win)
                return

            dlg = ctk.CTkInputDialog(
                text="Ingresa la contraseña del respaldo .lockbox:",
                title="Importar respaldo",
            )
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
            height=44,
            corner_radius=14,
            fg_color=T.BRAND,
            hover_color=T.BRAND_HOVER,
            text_color=T.ON_BRAND,
            font=T.font_sans(13, "bold"),
            command=_export,
        ).pack(fill="x", padx=22, pady=(0, 12))

        ctk.CTkButton(
            frame,
            text="Importar archivo .lockbox",
            height=44,
            corner_radius=14,
            fg_color=T.SURFACE_ELEVATED,
            hover_color=T.SURFACE_HOVER,
            border_width=1,
            border_color=T.BORDER,
            text_color=T.TEXT_PRIMARY,
            font=T.font_sans(13, "bold"),
            command=_import,
        ).pack(fill="x", padx=22, pady=(0, 14))

    # ------------------------------------------------------------------
    # Modal: Conectar Teléfono (Wi-Fi Local / USB ADB)
    # ------------------------------------------------------------------

    def _open_connect_phone_dialog(self) -> None:
        win = ctk.CTkToplevel(self)
        win.title("Conectar Teléfono Android")
        win.configure(fg_color=T.BG)
        win.transient(self)
        win.grab_set()
        center_modal(win, self, 540, 440)

        urls = self.service.bridge_server.get_connection_urls()
        frame = ctk.CTkFrame(
            win,
            fg_color=T.SURFACE_CARD,
            border_width=1,
            border_color=T.BORDER,
            corner_radius=20,
        )
        frame.pack(fill="both", expand=True, padx=16, pady=16)

        ctk.CTkLabel(
            frame,
            text="Conectar Lockbox Android ↔ Laptop",
            text_color=T.TEXT_PRIMARY,
            font=T.font_sans(18, "bold"),
        ).pack(anchor="w", padx=22, pady=(20, 4))
        ctk.CTkLabel(
            frame,
            text="Sincronización directa y cifrada en tu red local. Cero nube, cero servidores externos.",
            text_color=T.SUCCESS,
            font=T.font_sans(12, "bold"),
            wraplength=460,
            justify="left",
            anchor="w",
        ).pack(fill="x", padx=22, pady=(0, 16))

        lan_box = ctk.CTkFrame(
            frame,
            fg_color=T.SURFACE_SUBTLE,
            border_width=1,
            border_color=T.BORDER,
            corner_radius=14,
        )
        lan_box.pack(fill="x", padx=22, pady=(0, 12))
        primary_lan = urls["lan_urls"][0] if urls["lan_urls"] else "No se detectó Wi-Fi"
        ctk.CTkLabel(
            lan_box,
            text=f"Opción 1 — Wi-Fi Local (misma red)\n{primary_lan}",
            text_color=T.TEXT_PRIMARY,
            font=T.font_sans(12),
            justify="left",
        ).pack(side="left", padx=14, pady=10)
        if urls["lan_urls"]:
            ctk.CTkButton(
                lan_box,
                text="Copiar",
                width=74,
                height=32,
                corner_radius=10,
                fg_color=T.BRAND,
                hover_color=T.BRAND_HOVER,
                text_color=T.ON_BRAND,
                font=T.font_sans(12, "bold"),
                command=lambda u=primary_lan: self._secure_copy(u, "URL Wi-Fi"),
            ).pack(side="right", padx=12, pady=10)

        usb_box = ctk.CTkFrame(
            frame,
            fg_color=T.SURFACE_SUBTLE,
            border_width=1,
            border_color=T.BORDER,
            corner_radius=14,
        )
        usb_box.pack(fill="x", padx=22, pady=(0, 12))
        ctk.CTkLabel(
            usb_box,
            text=f"Opción 2 — Cable USB (sin Wi-Fi)\n{urls['usb_url']}",
            text_color=T.TEXT_PRIMARY,
            font=T.font_sans(12),
            justify="left",
        ).pack(side="left", padx=14, pady=10)

        usb_status = ctk.CTkLabel(
            frame,
            text="",
            text_color=T.TEXT_SECONDARY,
            wraplength=480,
            font=T.font_sans(12),
        )
        usb_status.pack(padx=22, pady=(0, 8))

        def _activate_usb():
            ok, msg = try_setup_usb_adb_reverse(port=urls["port"])
            usb_status.configure(text=msg, text_color=T.SUCCESS if ok else T.WARNING)

        ctk.CTkButton(
            usb_box,
            text="Activar USB",
            width=104,
            height=32,
            corner_radius=10,
            fg_color=T.SURFACE_CARD,
            hover_color=T.SURFACE_HOVER,
            border_width=1,
            border_color=T.BORDER,
            text_color=T.TEXT_PRIMARY,
            font=T.font_sans(12, "bold"),
            command=_activate_usb,
        ).pack(side="right", padx=12, pady=10)

        ctk.CTkLabel(
            frame,
            text=(
                "Pasos en tu teléfono Lockbox:\n"
                "1. Abre 'Opciones de bóveda' → 'Configurar conexión con PC'.\n"
                "2. Pega la dirección de arriba y pulsa 'Guardar'.\n"
                "3. Pulsa 'Sincronizar con PC' (la primera vez pedirá tu Contraseña Maestra)."
            ),
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12),
            justify="left",
            wraplength=480,
        ).pack(anchor="w", padx=22, pady=(4, 14))

    # ------------------------------------------------------------------
    # Cierre limpio
    # ------------------------------------------------------------------

    def _on_close(self) -> None:
        self._is_closing = True
        for after_id in (
            self._clipboard_after_id,
            self._status_after_id,
            self._auto_lock_after_id,
        ):
            if after_id:
                try:
                    self.after_cancel(after_id)
                except Exception:
                    pass
        self.service.shutdown()
        self.destroy()
