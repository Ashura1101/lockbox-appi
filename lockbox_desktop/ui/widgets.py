"""
Componentes reutilizables "Nordic Air" para Lockbox PC (CustomTkinter + Tk).
Incluye avatares deterministas 100% locales, emblema vectorial de marca,
píldoras de estado, barras de fortaleza/entropía y caja de secretos con
resaltado cromático de sintaxis.
"""

import math
import re
import tkinter as tk
from dataclasses import dataclass
from typing import Any, Callable, Optional, Tuple

import customtkinter as ctk

from ..passphrase_generator import (
    PassphraseGenerator,
    evaluate_entropy_level,
    evaluate_password_strength,
)
from . import theme as T


def center_modal(win: ctk.CTkToplevel, parent: ctk.CTk, width: int, height: int) -> None:
    """Centra un diálogo `CTkToplevel` respecto a su ventana padre sin salirse de pantalla."""
    win.update_idletasks()
    px = parent.winfo_rootx()
    py = parent.winfo_rooty()
    pw = max(parent.winfo_width(), width)
    ph = max(parent.winfo_height(), height)
    x = max(0, px + (pw - width) // 2)
    y = max(0, py + (ph - height) // 2)
    win.geometry(f"{width}x{height}+{x}+{y}")


@dataclass(frozen=True)
class ServiceVisual:
    glyph: str
    is_monogram: bool
    accent_color: str
    container_color: str
    accent_pair: Tuple[str, str]
    container_pair: Tuple[str, str]


def resolve_service_visual(
    sitio_web: str,
    categoria: Optional[str] = None,
    mode: str = "dark",
) -> ServiceVisual:
    """
    Resuelve localmente el icono/monograma y los colores Nordic Air de un servicio
    o categoría (cero peticiones de red, cero fugas de privacidad).
    """
    site = (sitio_web or "").strip().lower()
    cat = (categoria or "").strip().lower()
    is_dark = mode.lower() == "dark"

    def _match(
        glyph: str,
        dark_fg: str,
        light_fg: str,
        dark_bg: str,
        light_bg: str,
    ) -> ServiceVisual:
        return ServiceVisual(
            glyph=glyph,
            is_monogram=False,
            accent_color=dark_fg if is_dark else light_fg,
            container_color=dark_bg if is_dark else light_bg,
            accent_pair=(light_fg, dark_fg),
            container_pair=(light_bg, dark_bg),
        )

    if any(k in site for k in ("gmail", "google", "youtube")):
        return _match("✉", "#FDA4AF", "#BE123C", "#2D1821", "#FFE4E6")
    if any(k in site for k in ("github", "gitlab", "bitbucket")):
        return _match("</>", "#E2E8F0", "#1E293B", "#1D2836", "#E2E8F0")
    if any(k in site for k in ("outlook", "hotmail", "microsoft", "office", "live.com")):
        return _match("✉", "#38BDF8", "#026AA2", "#122B3F", "#E0F2FE")
    if any(k in site for k in ("apple", "icloud")):
        return _match("⌘", "#CBD5E1", "#334155", "#1B2633", "#EEF2F6")
    if any(k in site for k in ("amazon", "aws")):
        return _match("🛒", "#FBBF24", "#B45309", "#2F2413", "#FEF3C7")
    if any(k in site for k in ("netflix", "disney", "hbo", "prime", "max.com")):
        return _match("▶", "#FB7185", "#BE123C", "#311822", "#FFE4E6")
    if any(k in site for k in ("spotify", "music")):
        return _match("♫", "#2DD4BF", "#0F766E", "#102D2D", "#CCFBF1")
    if any(k in site for k in ("instagram", "facebook", "whatsapp", "meta", "tiktok")):
        return _match("✦", "#F472B6", "#BE185D", "#2E182B", "#FCE7F3")
    if (
        "twitter" in site
        or site == "x.com"
        or site.endswith(".x.com")
        or any(k in site for k in ("discord", "slack", "telegram"))
    ):
        return _match("💬", "#7DD3FC", "#0369A1", "#142A3D", "#E0F2FE")
    if any(k in site for k in ("paypal", "stripe", "binance", "coinbase", "wise", "zelle")):
        return _match("◈", "#38BDF8", "#0284C7", "#122C40", "#E0F2FE")
    if any(
        k in site
        for k in (
            "banco",
            "bank",
            "bbva",
            "santander",
            "bancolombia",
            "mercantil",
            "bdv",
            "banesco",
            "provincial",
        )
    ):
        return _match("🏛", "#2DD4BF", "#0F766E", "#102E2C", "#CCFBF1")
    if any(k in site for k in ("steam", "playstation", "xbox", "epic", "riot", "nintendo")):
        return _match("🎮", "#818CF8", "#4338CA", "#1C2342", "#E0E7FF")
    if any(k in site for k in ("proxmox", "cloudflare", "digitalocean", "ssh", "nas", "server", "router")):
        return _match("⛨", "#2DD4BF", "#0F766E", "#102D2E", "#CCFBF1")

    if any(k in cat for k in ("banco", "finanza", "pago")):
        return _match("🏛", "#2DD4BF", "#0F766E", "#102E2C", "#CCFBF1")
    if any(k in cat for k in ("correo", "email", "mail")):
        return _match("@", "#38BDF8", "#026AA2", "#122B3F", "#E0F2FE")
    if any(k in cat for k in ("social", "red")):
        return _match("✦", "#F472B6", "#BE185D", "#2E182B", "#FCE7F3")
    if any(k in cat for k in ("trabajo", "oficina", "servidor")):
        return _match("⚒", "#2DD4BF", "#0F766E", "#102D2E", "#CCFBF1")
    if any(k in cat for k in ("juego", "entreten")):
        return _match("🎮", "#818CF8", "#4338CA", "#1C2342", "#E0E7FF")
    if any(k in cat for k in ("compra", "tienda")):
        return _match("🛒", "#FBBF24", "#B45309", "#2F2413", "#FEF3C7")

    cleaned = re.sub(r"^https?://", "", site)
    cleaned = re.sub(r"^www\.", "", cleaned).strip()
    if not cleaned:
        return ServiceVisual(
            glyph="🌐",
            is_monogram=False,
            accent_color=T.resolve_color(T.BRAND, mode),
            container_color=T.resolve_color(T.BRAND_CONTAINER, mode),
            accent_pair=T.BRAND,
            container_pair=T.BRAND_CONTAINER,
        )

    parts = [w for w in re.split(r"[\s.\-_/]+", cleaned) if w]
    if len(parts) >= 2 and parts[0] and parts[1]:
        monogram = f"{parts[0][0]}{parts[1][0]}".upper()
    else:
        monogram = cleaned[:2].upper() if len(cleaned) >= 2 else cleaned[0].upper()

    dark_palette = (
        ("#38BDF8", "#122B3F"),
        ("#2DD4BF", "#102D2E"),
        ("#7DD3FC", "#15293B"),
        ("#FBBF24", "#2F2413"),
        ("#F472B6", "#2E182B"),
        ("#818CF8", "#1C2342"),
        ("#FB923C", "#332016"),
        ("#34D399", "#102E24"),
    )
    light_palette = (
        ("#026AA2", "#E0F2FE"),
        ("#0F766E", "#CCFBF1"),
        ("#0369A1", "#E0F2FE"),
        ("#B45309", "#FEF3C7"),
        ("#BE185D", "#FCE7F3"),
        ("#4338CA", "#E0E7FF"),
        ("#C2410C", "#FFEDD5"),
        ("#047857", "#D1FAE5"),
    )

    h = 0
    for ch in cleaned.encode("utf-8"):
        h = (h * 31 + ch) & 0x7FFFFFFF
    idx = h % len(dark_palette)
    d_fg, d_bg = dark_palette[idx]
    l_fg, l_bg = light_palette[idx]
    return ServiceVisual(
        glyph=monogram,
        is_monogram=True,
        accent_color=d_fg if is_dark else l_fg,
        container_color=d_bg if is_dark else l_bg,
        accent_pair=(l_fg, d_fg),
        container_pair=(l_bg, d_bg),
    )


class ServiceAvatar(ctk.CTkFrame):
    """Avatar visual redondeado 100% local para servicios y categorías."""

    def __init__(
        self,
        master: Any,
        sitio_web: str = "",
        categoria: Optional[str] = None,
        size: int = 44,
    ) -> None:
        radius = max(10, int(round(size * 0.34)))
        super().__init__(
            master,
            width=size,
            height=size,
            corner_radius=radius,
            border_width=1,
            fg_color=T.BRAND_CONTAINER,
            border_color=T.BORDER,
        )
        self._size = size
        self.pack_propagate(False)
        self._label = ctk.CTkLabel(
            self,
            text="",
            font=T.font_sans(max(13, int(round(size * 0.36))), "bold"),
        )
        self._label.place(relx=0.5, rely=0.5, anchor="center")
        self.set_service(sitio_web, categoria)

    @property
    def label_widget(self) -> ctk.CTkLabel:
        return self._label

    def set_service(self, sitio_web: str, categoria: Optional[str] = None) -> None:
        mode = ctk.get_appearance_mode().lower()
        vis = resolve_service_visual(sitio_web, categoria, mode=mode)
        self.configure(
            fg_color=vis.container_pair,
            border_color=vis.accent_pair,
        )
        font_sz = (
            max(12, int(round(self._size * 0.34)))
            if vis.is_monogram or len(vis.glyph) > 1
            else max(15, int(round(self._size * 0.44)))
        )
        self._label.configure(
            text=vis.glyph,
            text_color=vis.accent_pair,
            font=T.font_sans(font_sz, "bold"),
        )


class NordicBrandMark(tk.Canvas):
    """Emblema vectorial de Lockbox dibujado en `tk.Canvas` con escudo Nordic Air."""

    def __init__(
        self,
        master: Any,
        size: int = 76,
        parent_bg: T.ColorToken = T.BG,
        symbol: str = "🛡",
        accent_token: T.ColorToken = T.BRAND,
        container_token: T.ColorToken = T.BRAND_CONTAINER,
    ) -> None:
        mode = ctk.get_appearance_mode().lower()
        super().__init__(
            master,
            width=size,
            height=size,
            bg=T.resolve_color(parent_bg, mode),
            highlightthickness=0,
            bd=0,
        )
        self._size = size
        self._parent_bg = parent_bg
        self._symbol = symbol
        self._accent_token = accent_token
        self._container_token = container_token
        self.apply_theme(mode)

    def apply_theme(self, mode: str) -> None:
        self.delete("all")
        bg = T.resolve_color(self._parent_bg, mode)
        accent = T.resolve_color(self._accent_token, mode)
        container = T.resolve_color(self._container_token, mode)
        self.configure(bg=bg)

        s = float(self._size)
        pad = 2.0
        # Anillo exterior sutil
        self.create_oval(
            pad,
            pad,
            s - pad,
            s - pad,
            fill=container,
            outline=accent,
            width=1.3,
        )

        # Escudo geométrico interior
        cx = s / 2.0
        top = s * 0.17
        bot = s * 0.85
        left = s * 0.21
        right = s * 0.79
        mid_y = s * 0.54
        pts = [
            cx, top,
            right, top + s * 0.08,
            right - s * 0.02, mid_y,
            cx, bot,
            left + s * 0.02, mid_y,
            left, top + s * 0.08,
        ]
        self.create_polygon(
            pts,
            smooth=True,
            splinesteps=18,
            fill=bg,
            outline=accent,
            width=1.4,
        )

        self.create_text(
            cx,
            s * 0.49,
            text=self._symbol,
            fill=accent,
            font=(T.get_sans_family(), max(13, int(round(s * 0.28))), "bold"),
        )


class SecurityStatusPill(ctk.CTkFrame):
    """Píldora compacta de estado de seguridad con punto indicador."""

    def __init__(
        self,
        master: Any,
        text: str,
        tone: str = "success",
        **kwargs: Any,
    ) -> None:
        color_pair, bg_pair = self._palette_for_tone(tone)
        super().__init__(
            master,
            fg_color=bg_pair,
            border_width=1,
            border_color=color_pair,
            corner_radius=999,
            **kwargs,
        )
        self._dot = ctk.CTkLabel(
            self,
            text="●",
            text_color=color_pair,
            font=T.font_sans(10, "bold"),
        )
        self._dot.pack(side="left", padx=(10, 5), pady=3)
        self._label = ctk.CTkLabel(
            self,
            text=text,
            text_color=color_pair,
            font=T.font_sans(11, "bold"),
        )
        self._label.pack(side="left", padx=(0, 10), pady=3)

    @staticmethod
    def _palette_for_tone(tone: str) -> Tuple[Tuple[str, str], Tuple[str, str]]:
        if tone == "warning":
            return T.WARNING, T.WARNING_CONTAINER
        if tone == "danger":
            return T.DANGER, T.DANGER_CONTAINER
        if tone == "brand":
            return T.BRAND, T.BRAND_CONTAINER
        return T.SUCCESS, T.SUCCESS_CONTAINER

    def set_status(self, text: str, tone: str = "success") -> None:
        color_pair, bg_pair = self._palette_for_tone(tone)
        self.configure(fg_color=bg_pair, border_color=color_pair)
        self._dot.configure(text_color=color_pair)
        self._label.configure(text=text, text_color=color_pair)


class PasswordStrengthBar(ctk.CTkFrame):
    """Barra segmentada de 4 bloques para contraseñas."""

    def __init__(self, master: Any, **kwargs: Any) -> None:
        super().__init__(master, fg_color="transparent", **kwargs)
        bars = ctk.CTkFrame(self, fg_color="transparent")
        bars.pack(fill="x", pady=(4, 4))
        self._segments = []
        for idx in range(4):
            bars.grid_columnconfigure(idx, weight=1)
            seg = ctk.CTkFrame(
                bars,
                height=6,
                corner_radius=4,
                fg_color=T.SURFACE_ELEVATED,
            )
            seg.grid(row=0, column=idx, sticky="ew", padx=(0 if idx == 0 else 4, 0))
            self._segments.append(seg)

        info = ctk.CTkFrame(self, fg_color="transparent")
        info.pack(fill="x")
        self._label = ctk.CTkLabel(
            info,
            text="Sin contraseña",
            text_color=T.TEXT_TERTIARY,
            font=T.font_sans(11, "bold"),
        )
        self._label.pack(side="left")
        self._count = ctk.CTkLabel(
            info,
            text="",
            text_color=T.TEXT_TERTIARY,
            font=T.font_mono(11),
        )
        self._count.pack(side="right")

    def update_password(self, password: str) -> None:
        label, active = evaluate_password_strength(password)
        if label == "Débil":
            color = T.DANGER
        elif label == "Media":
            color = T.WARNING
        elif label == "Fuerte":
            color = T.SUCCESS
        else:
            color = T.TEXT_TERTIARY

        for idx, seg in enumerate(self._segments):
            seg.configure(fg_color=color if idx < active else T.SURFACE_ELEVATED)

        self._label.configure(text=label, text_color=color)
        self._count.configure(
            text=f"{len(password)} caract." if password else ""
        )


class EntropyStrengthBar(ctk.CTkFrame):
    """Barra segmentada de 4 bloques basada en bits reales de entropía + aviso <60 bits."""

    def __init__(
        self,
        master: Any,
        on_add_word: Optional[Callable[[], None]] = None,
        **kwargs: Any,
    ) -> None:
        super().__init__(master, fg_color="transparent", **kwargs)
        self._on_add_word = on_add_word

        bars = ctk.CTkFrame(self, fg_color="transparent")
        bars.pack(fill="x", pady=(4, 4))
        self._segments = []
        for idx in range(4):
            bars.grid_columnconfigure(idx, weight=1)
            seg = ctk.CTkFrame(
                bars,
                height=6,
                corner_radius=4,
                fg_color=T.SURFACE_ELEVATED,
            )
            seg.grid(row=0, column=idx, sticky="ew", padx=(0 if idx == 0 else 4, 0))
            self._segments.append(seg)

        info = ctk.CTkFrame(self, fg_color="transparent")
        info.pack(fill="x")
        self._label = ctk.CTkLabel(
            info,
            text="Fuerte",
            text_color=T.SUCCESS,
            font=T.font_sans(11, "bold"),
        )
        self._label.pack(side="left")
        self._bits_label = ctk.CTkLabel(
            info,
            text="0.0 bits",
            text_color=T.TEXT_SECONDARY,
            font=T.font_mono(11, "bold"),
        )
        self._bits_label.pack(side="right")

        self._warning_box = ctk.CTkFrame(
            self,
            fg_color=T.WARNING_CONTAINER,
            border_width=1,
            border_color=T.WARNING,
            corner_radius=12,
        )
        self._warning_text = ctk.CTkLabel(
            self._warning_box,
            text="Entropía menor a 60 bits. Añade más palabras aleatorias.",
            text_color=T.TEXT_PRIMARY,
            font=T.font_sans(11),
            anchor="w",
            justify="left",
            wraplength=290,
        )
        self._warning_text.pack(side="left", fill="x", expand=True, padx=(10, 6), pady=8)

        self._add_btn = ctk.CTkButton(
            self._warning_box,
            text="+ Añadir palabra",
            height=28,
            width=118,
            corner_radius=8,
            fg_color=T.SURFACE_CARD,
            hover_color=T.SURFACE_HOVER,
            text_color=T.WARNING,
            font=T.font_sans(11, "bold"),
            command=self._handle_add,
        )
        self._add_btn.pack(side="right", padx=(0, 8), pady=6)

    def _handle_add(self) -> None:
        if self._on_add_word is not None:
            self._on_add_word()

    def update_entropy(self, bits: float, can_add_word: bool = True) -> None:
        label, active = evaluate_entropy_level(bits)
        if bits < 45:
            color = T.DANGER
            box_bg = T.DANGER_CONTAINER
        elif bits < PassphraseGenerator.RECOMMENDED_MIN_BITS:
            color = T.WARNING
            box_bg = T.WARNING_CONTAINER
        else:
            color = T.SUCCESS
            box_bg = T.SUCCESS_CONTAINER

        for idx, seg in enumerate(self._segments):
            seg.configure(fg_color=color if idx < active else T.SURFACE_ELEVATED)

        self._label.configure(text=label, text_color=color)
        self._bits_label.configure(text=f"{bits:.1f} bits")

        if bits < PassphraseGenerator.RECOMMENDED_MIN_BITS:
            self._warning_box.configure(fg_color=box_bg, border_color=color)
            self._add_btn.configure(
                text_color=color,
                state="normal" if (can_add_word and self._on_add_word) else "disabled",
            )
            self._warning_box.pack(fill="x", pady=(6, 0))
        else:
            self._warning_box.pack_forget()


class ColoredSecretBox(ctk.CTkFrame):
    """
    Caja de secreto con tipografía monoespaciada (`JetBrains Mono`) que resalta
    letras, dígitos y símbolos al mostrarse, y soporta modo enmascarado.
    """

    def __init__(
        self,
        master: Any,
        font_size: int = 15,
        height_lines: int = 1,
        **kwargs: Any,
    ) -> None:
        super().__init__(
            master,
            fg_color=T.MONO_SURFACE,
            border_width=1,
            border_color=T.BORDER,
            corner_radius=14,
            **kwargs,
        )
        self._font_size = font_size
        self._base_lines = height_lines
        self._secret = ""
        self._masked = False

        mode = ctk.get_appearance_mode().lower()
        self._text = tk.Text(
            self,
            height=height_lines,
            wrap="word",
            borderwidth=0,
            highlightthickness=0,
            relief="flat",
            exportselection=True,
            bg=T.resolve_color(T.MONO_SURFACE, mode),
            fg=T.resolve_color(T.SYNTAX_LETTER, mode),
            insertbackground=T.resolve_color(T.BRAND, mode),
            font=(T.get_mono_family(), font_size, "bold"),
            padx=8,
            pady=7,
            cursor="xterm",
        )
        self._text.pack(fill="both", expand=True, padx=4, pady=3)
        self._text.configure(state="disabled")
        self.apply_theme(mode)

    def apply_theme(self, mode: str) -> None:
        bg = T.resolve_color(T.MONO_SURFACE, mode)
        self._text.configure(
            bg=bg,
            fg=T.resolve_color(T.SYNTAX_LETTER, mode),
            selectbackground=T.resolve_color(T.BRAND_CONTAINER, mode),
            selectforeground=T.resolve_color(T.ON_BRAND_CONTAINER, mode),
            font=(T.get_mono_family(), self._font_size, "bold"),
        )
        self._text.tag_configure("letter", foreground=T.resolve_color(T.SYNTAX_LETTER, mode))
        self._text.tag_configure("digit", foreground=T.resolve_color(T.SYNTAX_DIGIT, mode))
        self._text.tag_configure("symbol", foreground=T.resolve_color(T.SYNTAX_SYMBOL, mode))
        self._text.tag_configure("muted", foreground=T.resolve_color(T.TEXT_TERTIARY, mode))

    def set_secret(
        self,
        text: str,
        masked: bool = False,
        muted: bool = False,
    ) -> None:
        self._secret = text
        self._masked = masked

        lines_needed = self._base_lines
        if not masked and len(text) > 34:
            lines_needed = min(3, max(self._base_lines, math.ceil(len(text) / 36)))
        self._text.configure(height=lines_needed, state="normal")
        self._text.delete("1.0", "end")

        if masked:
            bullets = "•" * min(max(len(text), 10), 20)
            self._text.insert("1.0", bullets, "letter")
        elif muted:
            self._text.insert("1.0", text, "muted")
        else:
            for ch in text:
                if ch.isdigit():
                    tag = "digit"
                elif ch.isalpha():
                    tag = "letter"
                else:
                    tag = "symbol"
                self._text.insert("end", ch, tag)

        self._text.configure(state="disabled")
