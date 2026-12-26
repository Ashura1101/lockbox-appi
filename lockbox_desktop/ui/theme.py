"""
Sistema centralizado de diseño "Nordic Air" para Lockbox PC (CustomTkinter).
Alineado con la paleta, tipografía offline (Manrope + JetBrains Mono) y
tokens de Lockbox Android. Todas las tuplas siguen el formato `(light, dark)`
con hexadecimales de 6 dígitos `#RRGGBB`.
"""

import ctypes
import os
import sys
from tkinter import font as tkfont
from typing import Tuple, Union

import customtkinter as ctk

ColorToken = Union[str, Tuple[str, str]]

FONTS_DIR = os.path.join(os.path.dirname(__file__), "fonts")

# Paleta Nordic Air — (Modo Claro, Modo Oscuro)
BG: Tuple[str, str] = ("#F3F7FB", "#0B1118")
SURFACE_SUBTLE: Tuple[str, str] = ("#EBF1F7", "#101822")
SURFACE_CARD: Tuple[str, str] = ("#FFFFFF", "#131D28")
SURFACE_ELEVATED: Tuple[str, str] = ("#EDF3F9", "#1B2838")
SURFACE_HOVER: Tuple[str, str] = ("#E2ECF6", "#203042")
MONO_SURFACE: Tuple[str, str] = ("#EEF4FA", "#0D151F")
BORDER: Tuple[str, str] = ("#D8E3EE", "#233447")

BRAND: Tuple[str, str] = ("#026AA2", "#38BDF8")
BRAND_HOVER: Tuple[str, str] = ("#025785", "#0EA5E9")
ON_BRAND: Tuple[str, str] = ("#FFFFFF", "#06131D")
BRAND_CONTAINER: Tuple[str, str] = ("#E0F2FE", "#122D42")
ON_BRAND_CONTAINER: Tuple[str, str] = ("#0B3A5B", "#BAE6FD")
ACCENT_SECONDARY: Tuple[str, str] = ("#0D9488", "#2DD4BF")

TEXT_PRIMARY: Tuple[str, str] = ("#0F1B26", "#F0F6FC")
TEXT_SECONDARY: Tuple[str, str] = ("#475A6B", "#98AEBF")
TEXT_TERTIARY: Tuple[str, str] = ("#677B8D", "#6D8498")

SUCCESS: Tuple[str, str] = ("#0F766E", "#2DD4BF")
SUCCESS_CONTAINER: Tuple[str, str] = ("#CCFBF1", "#0F2F2E")
WARNING: Tuple[str, str] = ("#B45309", "#FBBF24")
WARNING_CONTAINER: Tuple[str, str] = ("#FEF3C7", "#322611")
DANGER: Tuple[str, str] = ("#BE123C", "#FB7185")
DANGER_HOVER: Tuple[str, str] = ("#9F1239", "#F43F5E")
DANGER_CONTAINER: Tuple[str, str] = ("#FFE4E6", "#361822")
ON_DANGER: Tuple[str, str] = ("#FFFFFF", "#0B1118")

SYNTAX_LETTER: Tuple[str, str] = ("#0F1B26", "#F0F6FC")
SYNTAX_DIGIT: Tuple[str, str] = ("#026AA2", "#38BDF8")
SYNTAX_SYMBOL: Tuple[str, str] = ("#0F766E", "#2DD4BF")

_FONTS_REGISTERED = False
_SANS_FAMILY: str = "Segoe UI"
_MONO_FAMILY: str = "Consolas"


def resolve_color(token: ColorToken, mode: str) -> str:
    """Resuelve un token `(light, dark)` para widgets Tk nativos (`Canvas`, `Text`)."""
    if isinstance(token, str):
        return token
    return token[1] if mode.lower() == "dark" else token[0]


def register_private_fonts(root=None) -> Tuple[str, str]:
    """
    Registra de forma privada los `.ttf` de Manrope y JetBrains Mono en Windows
    (sin instalarlos en el sistema ni hacer peticiones de red). Si alguna familia
    no está disponible en Tk, usa fallback seguro (`Segoe UI` / `Consolas`).
    """
    global _FONTS_REGISTERED, _SANS_FAMILY, _MONO_FAMILY

    if not _FONTS_REGISTERED and sys.platform == "win32" and os.path.isdir(FONTS_DIR):
        try:
            gdi32 = ctypes.windll.gdi32
            fr_private = 0x10
            for fname in os.listdir(FONTS_DIR):
                if fname.lower().endswith(".ttf"):
                    fpath = os.path.abspath(os.path.join(FONTS_DIR, fname))
                    gdi32.AddFontResourceExW(fpath, fr_private, 0)
        except Exception:
            pass
        _FONTS_REGISTERED = True

    try:
        available = set(tkfont.families(root))
        if "Manrope" in available:
            _SANS_FAMILY = "Manrope"
        elif "Segoe UI" in available:
            _SANS_FAMILY = "Segoe UI"
        else:
            _SANS_FAMILY = "TkDefaultFont"

        if "JetBrains Mono" in available:
            _MONO_FAMILY = "JetBrains Mono"
        elif "JetBrainsMono" in available:
            _MONO_FAMILY = "JetBrainsMono"
        elif "Consolas" in available:
            _MONO_FAMILY = "Consolas"
        else:
            _MONO_FAMILY = "TkFixedFont"
    except Exception:
        pass

    return _SANS_FAMILY, _MONO_FAMILY


def get_sans_family() -> str:
    return _SANS_FAMILY


def get_mono_family() -> str:
    return _MONO_FAMILY


def font_sans(size: int = 13, weight: str = "normal") -> ctk.CTkFont:
    return ctk.CTkFont(family=_SANS_FAMILY, size=size, weight=weight)


def font_mono(size: int = 14, weight: str = "normal") -> ctk.CTkFont:
    return ctk.CTkFont(family=_MONO_FAMILY, size=size, weight=weight)


def _relative_luminance(hex_color: str) -> float:
    cleaned = hex_color.lstrip("#")
    r = int(cleaned[0:2], 16) / 255.0
    g = int(cleaned[2:4], 16) / 255.0
    b = int(cleaned[4:6], 16) / 255.0

    def _chan(c: float) -> float:
        return c / 12.92 if c <= 0.03928 else ((c + 0.055) / 1.055) ** 2.4

    return 0.2126 * _chan(r) + 0.7152 * _chan(g) + 0.0722 * _chan(b)


def contrast_ratio(hex_a: str, hex_b: str) -> float:
    """Calcula la relación de contraste WCAG 2.1 entre dos colores `#RRGGBB`."""
    l1 = _relative_luminance(hex_a)
    l2 = _relative_luminance(hex_b)
    lighter = max(l1, l2)
    darker = min(l1, l2)
    return (lighter + 0.05) / (darker + 0.05)
