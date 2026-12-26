"""
Modal interactivo del generador de contraseñas "Nordic Air" para Lockbox PC.
Incluye modo «Aleatoria» y modo «Frase temática» (Diceware con entropía real
en bits y palabra propia opcional).
"""

from typing import Callable, Optional

import customtkinter as ctk

from ..passphrase_generator import (
    PassphraseCapitalization,
    PassphraseGenerator,
    PassphraseOptions,
    PassphraseSeparator,
    generate_random_password,
)
from ..wordlists import ALL_THEMES, WordlistTheme
from . import theme as T
from .widgets import (
    ColoredSecretBox,
    EntropyStrengthBar,
    PasswordStrengthBar,
    center_modal,
)


class PasswordGeneratorModal(ctk.CTkToplevel):
    """Diálogo avanzado de generación de contraseñas y frases temáticas."""

    def __init__(
        self,
        parent: ctk.CTk,
        on_use_password: Optional[Callable[[str], None]] = None,
        on_copy_password: Optional[Callable[[str, str], None]] = None,
    ) -> None:
        super().__init__(parent)
        self._parent_app = parent
        self._on_use_password = on_use_password
        self._on_copy_password = on_copy_password

        self.title("Generador de contraseñas")
        self.configure(fg_color=T.BG)
        self.transient(parent)
        self.grab_set()
        self.resizable(False, False)
        center_modal(self, parent, 560, 680)

        self._mode = "Aleatoria"
        self._random_length = 16
        self._use_upper = ctk.BooleanVar(value=True)
        self._use_lower = ctk.BooleanVar(value=True)
        self._use_digits = ctk.BooleanVar(value=True)
        self._use_symbols = ctk.BooleanVar(value=True)
        self._current_random = generate_random_password(length=self._random_length)

        self._pass_gen = PassphraseGenerator()
        self._pass_options = PassphraseOptions()
        self._pass_result = self._pass_gen.generate(self._pass_options)
        self._custom_word_error: Optional[str] = None

        self._inc_num_var = ctk.BooleanVar(value=self._pass_options.include_number)
        self._inc_sym_var = ctk.BooleanVar(value=self._pass_options.include_symbol)
        self._custom_word_var = ctk.StringVar(value="")

        self._build_ui()
        self._refresh_view()

    def _build_ui(self) -> None:
        shell = ctk.CTkFrame(
            self,
            fg_color=T.SURFACE_CARD,
            border_width=1,
            border_color=T.BORDER,
            corner_radius=20,
        )
        shell.pack(fill="both", expand=True, padx=16, pady=16)

        # Cabecera fija
        header = ctk.CTkFrame(shell, fg_color="transparent")
        header.pack(fill="x", padx=20, pady=(18, 10))
        ctk.CTkLabel(
            header,
            text="✦  Generador de contraseñas",
            text_color=T.TEXT_PRIMARY,
            font=T.font_sans(18, "bold"),
        ).pack(anchor="w")

        self._mode_seg = ctk.CTkSegmentedButton(
            shell,
            values=["Aleatoria", "Frase temática"],
            height=36,
            corner_radius=12,
            fg_color=T.SURFACE_ELEVATED,
            selected_color=T.BRAND,
            selected_hover_color=T.BRAND_HOVER,
            unselected_color=T.SURFACE_ELEVATED,
            unselected_hover_color=T.SURFACE_HOVER,
            text_color=T.TEXT_PRIMARY,
            font=T.font_sans(13, "bold"),
            command=self._on_mode_change,
        )
        self._mode_seg.set(self._mode)
        self._mode_seg.pack(fill="x", padx=20, pady=(0, 10))

        # Cuerpo scrollable
        self._body = ctk.CTkScrollableFrame(
            shell,
            fg_color="transparent",
            corner_radius=0,
        )
        self._body.pack(fill="both", expand=True, padx=14, pady=(0, 8))

        # Footer fijo de acciones
        footer = ctk.CTkFrame(shell, fg_color="transparent")
        footer.pack(fill="x", padx=20, pady=(6, 16))

        ctk.CTkButton(
            footer,
            text="Cancelar",
            width=100,
            height=38,
            corner_radius=12,
            fg_color="transparent",
            hover_color=T.SURFACE_ELEVATED,
            border_width=1,
            border_color=T.BORDER,
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(13, "bold"),
            command=self.destroy,
        ).pack(side="left")

        if self._on_use_password is not None:
            self._use_btn = ctk.CTkButton(
                footer,
                text="Usar esta contraseña",
                height=38,
                corner_radius=12,
                fg_color=T.BRAND,
                hover_color=T.BRAND_HOVER,
                text_color=T.ON_BRAND,
                font=T.font_sans(13, "bold"),
                command=self._use_and_close,
            )
            self._use_btn.pack(side="right")

            self._copy_btn = ctk.CTkButton(
                footer,
                text="Copiar",
                width=90,
                height=38,
                corner_radius=12,
                fg_color=T.SURFACE_ELEVATED,
                hover_color=T.SURFACE_HOVER,
                text_color=T.TEXT_PRIMARY,
                font=T.font_sans(13, "bold"),
                command=self._copy_current,
            )
            self._copy_btn.pack(side="right", padx=(0, 8))
        else:
            self._use_btn = None
            self._copy_btn = ctk.CTkButton(
                footer,
                text="Copiar contraseña",
                height=38,
                corner_radius=12,
                fg_color=T.BRAND,
                hover_color=T.BRAND_HOVER,
                text_color=T.ON_BRAND,
                font=T.font_sans(13, "bold"),
                command=self._copy_current,
            )
            self._copy_btn.pack(side="right")

        self._build_random_panel()
        self._build_passphrase_panel()

    def _build_random_panel(self) -> None:
        self._random_panel = ctk.CTkFrame(self._body, fg_color="transparent")

        preview_row = ctk.CTkFrame(self._random_panel, fg_color="transparent")
        preview_row.pack(fill="x", padx=6, pady=(4, 2))

        self._rand_secret_box = ColoredSecretBox(preview_row, font_size=15)
        self._rand_secret_box.pack(side="left", fill="x", expand=True)

        self._rand_regen_btn = ctk.CTkButton(
            preview_row,
            text="↻",
            width=44,
            height=44,
            corner_radius=12,
            fg_color=T.BRAND_CONTAINER,
            hover_color=T.SURFACE_HOVER,
            text_color=T.ON_BRAND_CONTAINER,
            font=T.font_sans(18, "bold"),
            command=self._regenerate_random,
        )
        self._rand_regen_btn.pack(side="right", padx=(8, 0))

        self._rand_strength = PasswordStrengthBar(self._random_panel)
        self._rand_strength.pack(fill="x", padx=6, pady=(4, 12))

        # Slider longitud
        len_row = ctk.CTkFrame(self._random_panel, fg_color="transparent")
        len_row.pack(fill="x", padx=6, pady=(0, 10))
        ctk.CTkLabel(
            len_row,
            text="Longitud",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
        ).pack(side="left")

        self._len_badge = ctk.CTkLabel(
            len_row,
            text=str(self._random_length),
            width=38,
            corner_radius=8,
            fg_color=T.BRAND_CONTAINER,
            text_color=T.ON_BRAND_CONTAINER,
            font=T.font_mono(12, "bold"),
        )
        self._len_badge.pack(side="right")

        self._len_slider = ctk.CTkSlider(
            len_row,
            from_=8,
            to=64,
            number_of_steps=56,
            progress_color=T.BRAND,
            button_color=T.BRAND,
            button_hover_color=T.BRAND_HOVER,
            command=self._on_length_slide,
        )
        self._len_slider.set(self._random_length)
        self._len_slider.pack(side="left", fill="x", expand=True, padx=10)

        # Switches en tarjeta agrupada
        opts_card = ctk.CTkFrame(
            self._random_panel,
            fg_color=T.SURFACE_SUBTLE,
            border_width=1,
            border_color=T.BORDER,
            corner_radius=14,
        )
        opts_card.pack(fill="x", padx=6, pady=4)

        switches = [
            ("Mayúsculas (A-Z)", self._use_upper),
            ("Minúsculas (a-z)", self._use_lower),
            ("Números (0-9)", self._use_digits),
            ("Símbolos (!@#$%^&*)", self._use_symbols),
        ]
        for idx, (label, var) in enumerate(switches):
            row = ctk.CTkFrame(opts_card, fg_color="transparent")
            row.pack(fill="x", padx=14, pady=8)
            ctk.CTkLabel(
                row,
                text=label,
                text_color=T.TEXT_PRIMARY,
                font=T.font_sans(13),
            ).pack(side="left")
            ctk.CTkSwitch(
                row,
                text="",
                width=44,
                variable=var,
                progress_color=T.BRAND,
                command=self._regenerate_random,
            ).pack(side="right")
            if idx < len(switches) - 1:
                ctk.CTkFrame(opts_card, height=1, fg_color=T.BORDER).pack(fill="x")

    def _build_passphrase_panel(self) -> None:
        self._pass_panel = ctk.CTkFrame(self._body, fg_color="transparent")

        preview_row = ctk.CTkFrame(self._pass_panel, fg_color="transparent")
        preview_row.pack(fill="x", padx=6, pady=(4, 2))

        self._pass_secret_box = ColoredSecretBox(preview_row, font_size=14, height_lines=2)
        self._pass_secret_box.pack(side="left", fill="x", expand=True)

        self._pass_regen_btn = ctk.CTkButton(
            preview_row,
            text="↻",
            width=44,
            height=44,
            corner_radius=12,
            fg_color=T.BRAND_CONTAINER,
            hover_color=T.SURFACE_HOVER,
            text_color=T.ON_BRAND_CONTAINER,
            font=T.font_sans(18, "bold"),
            command=self._regenerate_passphrase,
        )
        self._pass_regen_btn.pack(side="right", padx=(8, 0))

        self._entropy_bar = EntropyStrengthBar(
            self._pass_panel,
            on_add_word=self._add_word,
        )
        self._entropy_bar.pack(fill="x", padx=6, pady=(4, 10))

        # Temas en rejilla limpia de 3 columnas
        ctk.CTkLabel(
            self._pass_panel,
            text="Tema",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
            anchor="w",
        ).pack(fill="x", padx=6, pady=(4, 4))

        themes_grid = ctk.CTkFrame(self._pass_panel, fg_color="transparent")
        themes_grid.pack(fill="x", padx=6)
        self._theme_buttons: dict[str, ctk.CTkButton] = {}
        for idx, theme in enumerate(ALL_THEMES):
            r, c = divmod(idx, 3)
            themes_grid.grid_columnconfigure(c, weight=1)
            btn = ctk.CTkButton(
                themes_grid,
                text=theme.label,
                height=32,
                corner_radius=10,
                border_width=1,
                font=T.font_sans(12, "bold"),
                command=lambda t=theme: self._select_theme(t),
            )
            btn.grid(row=r, column=c, sticky="ew", padx=3, pady=3)
            self._theme_buttons[theme.id] = btn

        self._theme_count_lbl = ctk.CTkLabel(
            self._pass_panel,
            text="",
            text_color=T.TEXT_TERTIARY,
            font=T.font_mono(11),
            anchor="w",
        )
        self._theme_count_lbl.pack(fill="x", padx=6, pady=(2, 8))

        # Slider palabras (3-8)
        wrow = ctk.CTkFrame(self._pass_panel, fg_color="transparent")
        wrow.pack(fill="x", padx=6, pady=(0, 8))
        ctk.CTkLabel(
            wrow,
            text="Palabras",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
        ).pack(side="left")

        self._word_count_badge = ctk.CTkLabel(
            wrow,
            text=str(self._pass_options.word_count),
            width=38,
            corner_radius=8,
            fg_color=T.BRAND_CONTAINER,
            text_color=T.ON_BRAND_CONTAINER,
            font=T.font_mono(12, "bold"),
        )
        self._word_count_badge.pack(side="right")

        self._word_slider = ctk.CTkSlider(
            wrow,
            from_=PassphraseGenerator.MIN_WORD_COUNT,
            to=PassphraseGenerator.MAX_WORD_COUNT,
            number_of_steps=PassphraseGenerator.MAX_WORD_COUNT - PassphraseGenerator.MIN_WORD_COUNT,
            progress_color=T.BRAND,
            button_color=T.BRAND,
            button_hover_color=T.BRAND_HOVER,
            command=self._on_word_count_slide,
        )
        self._word_slider.set(self._pass_options.word_count)
        self._word_slider.pack(side="left", fill="x", expand=True, padx=10)

        # Separador
        ctk.CTkLabel(
            self._pass_panel,
            text="Separador",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
            anchor="w",
        ).pack(fill="x", padx=6, pady=(2, 4))

        self._sep_labels = {
            "-": PassphraseSeparator.HYPHEN,
            "_": PassphraseSeparator.UNDERSCORE,
            ".": PassphraseSeparator.DOT,
            "Espacio": PassphraseSeparator.SPACE,
            "Aleatorio": PassphraseSeparator.RANDOM,
        }
        self._sep_seg = ctk.CTkSegmentedButton(
            self._pass_panel,
            values=list(self._sep_labels.keys()),
            height=32,
            corner_radius=10,
            fg_color=T.SURFACE_ELEVATED,
            selected_color=T.BRAND,
            selected_hover_color=T.BRAND_HOVER,
            unselected_color=T.SURFACE_ELEVATED,
            unselected_hover_color=T.SURFACE_HOVER,
            font=T.font_sans(12, "bold"),
            command=self._on_sep_change,
        )
        self._sep_seg.set("-")
        self._sep_seg.pack(fill="x", padx=6, pady=(0, 8))

        # Mayúsculas
        ctk.CTkLabel(
            self._pass_panel,
            text="Mayúsculas",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
            anchor="w",
        ).pack(fill="x", padx=6, pady=(2, 4))

        self._cap_labels = {cap.value: cap for cap in PassphraseCapitalization}
        self._cap_seg = ctk.CTkSegmentedButton(
            self._pass_panel,
            values=list(self._cap_labels.keys()),
            height=32,
            corner_radius=10,
            fg_color=T.SURFACE_ELEVATED,
            selected_color=T.BRAND,
            selected_hover_color=T.BRAND_HOVER,
            unselected_color=T.SURFACE_ELEVATED,
            unselected_hover_color=T.SURFACE_HOVER,
            font=T.font_sans(12, "bold"),
            command=self._on_cap_change,
        )
        self._cap_seg.set(self._pass_options.capitalization.value)
        self._cap_seg.pack(fill="x", padx=6, pady=(0, 10))

        # Extras (número + símbolo)
        extras_card = ctk.CTkFrame(
            self._pass_panel,
            fg_color=T.SURFACE_SUBTLE,
            border_width=1,
            border_color=T.BORDER,
            corner_radius=14,
        )
        extras_card.pack(fill="x", padx=6, pady=(0, 10))

        for idx, (label, var) in enumerate(
            [
                ("Añadir número (00-99)", self._inc_num_var),
                ("Añadir símbolo (!@#$%^&*)", self._inc_sym_var),
            ]
        ):
            row = ctk.CTkFrame(extras_card, fg_color="transparent")
            row.pack(fill="x", padx=14, pady=7)
            ctk.CTkLabel(
                row,
                text=label,
                text_color=T.TEXT_PRIMARY,
                font=T.font_sans(12),
            ).pack(side="left")
            ctk.CTkSwitch(
                row,
                text="",
                width=44,
                variable=var,
                progress_color=T.BRAND,
                command=self._on_extras_toggle,
            ).pack(side="right")
            if idx == 0:
                ctk.CTkFrame(extras_card, height=1, fg_color=T.BORDER).pack(fill="x")

        # Palabra propia opcional
        ctk.CTkLabel(
            self._pass_panel,
            text="Palabra propia (opcional)",
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(12, "bold"),
            anchor="w",
        ).pack(fill="x", padx=6, pady=(0, 4))

        cw_row = ctk.CTkFrame(self._pass_panel, fg_color="transparent")
        cw_row.pack(fill="x", padx=6)
        self._custom_entry = ctk.CTkEntry(
            cw_row,
            height=36,
            corner_radius=12,
            fg_color=T.SURFACE_ELEVATED,
            border_color=T.BORDER,
            textvariable=self._custom_word_var,
            placeholder_text="Ej. naruto o tu mascota",
            font=T.font_sans(13),
        )
        self._custom_entry.pack(side="left", fill="x", expand=True)
        self._custom_entry.bind("<KeyRelease>", self._on_custom_word_change)

        ctk.CTkButton(
            cw_row,
            text="×",
            width=36,
            height=36,
            corner_radius=10,
            fg_color=T.SURFACE_ELEVATED,
            hover_color=T.SURFACE_HOVER,
            text_color=T.TEXT_SECONDARY,
            font=T.font_sans(15, "bold"),
            command=self._clear_custom_word,
        ).pack(side="right", padx=(6, 0))

        self._custom_helper = ctk.CTkLabel(
            self._pass_panel,
            text="Tu palabra te ayuda a recordarla, la seguridad la aportan las palabras aleatorias.",
            text_color=T.TEXT_TERTIARY,
            font=T.font_sans(11),
            anchor="w",
            justify="left",
            wraplength=460,
        )
        self._custom_helper.pack(fill="x", padx=6, pady=(4, 6))

    # ------------------------------------------------------------------
    # Eventos y actualización de estado
    # ------------------------------------------------------------------

    def _on_mode_change(self, value: str) -> None:
        self._mode = value
        self._refresh_view()

    def _on_length_slide(self, value: float) -> None:
        self._random_length = int(round(value))
        self._len_badge.configure(text=str(self._random_length))
        self._regenerate_random()

    def _regenerate_random(self) -> None:
        self._current_random = generate_random_password(
            length=self._random_length,
            use_upper=self._use_upper.get(),
            use_lower=self._use_lower.get(),
            use_digits=self._use_digits.get(),
            use_symbols=self._use_symbols.get(),
        )
        self._refresh_view()

    def _select_theme(self, theme: WordlistTheme) -> None:
        if self._custom_word_error is not None:
            return
        self._pass_options = self._pass_options.copy_with(theme=theme)
        self._pass_result = self._pass_gen.generate(self._pass_options)
        self._refresh_view()

    def _on_word_count_slide(self, value: float) -> None:
        if self._custom_word_error is not None:
            return
        count = int(round(value))
        self._pass_options = self._pass_options.copy_with(word_count=count)
        self._pass_result = self._pass_gen.generate(self._pass_options)
        self._refresh_view()

    def _add_word(self) -> None:
        if self._pass_options.word_count >= PassphraseGenerator.MAX_WORD_COUNT:
            return
        next_count = self._pass_options.word_count + 1
        self._word_slider.set(next_count)
        self._pass_options = self._pass_options.copy_with(word_count=next_count)
        self._pass_result = self._pass_gen.generate(self._pass_options)
        self._refresh_view()

    def _on_sep_change(self, label: str) -> None:
        if self._custom_word_error is not None:
            return
        sep = self._sep_labels[label]
        self._pass_options = self._pass_options.copy_with(separator=sep)
        self._pass_result = self._pass_gen.generate(self._pass_options)
        self._refresh_view()

    def _on_cap_change(self, label: str) -> None:
        if self._custom_word_error is not None:
            return
        cap = self._cap_labels[label]
        self._pass_options = self._pass_options.copy_with(capitalization=cap)
        self._pass_result = self._pass_gen.generate(self._pass_options)
        self._refresh_view()

    def _on_extras_toggle(self) -> None:
        if self._custom_word_error is not None:
            return
        self._pass_options = self._pass_options.copy_with(
            include_number=self._inc_num_var.get(),
            include_symbol=self._inc_sym_var.get(),
        )
        self._pass_result = self._pass_gen.generate(self._pass_options)
        self._refresh_view()

    def _on_custom_word_change(self, _event=None) -> None:
        raw = self._custom_word_var.get()
        err = PassphraseGenerator.validate_custom_word(raw)
        if err is not None:
            self._custom_word_error = err
            self._custom_helper.configure(text=err, text_color=T.DANGER)
            self._custom_entry.configure(border_color=T.DANGER)
            self._refresh_buttons()
            return

        self._custom_word_error = None
        self._custom_helper.configure(
            text="Tu palabra te ayuda a recordarla, la seguridad la aportan las palabras aleatorias.",
            text_color=T.TEXT_TERTIARY,
        )
        self._custom_entry.configure(border_color=T.BORDER)
        self._pass_options = self._pass_options.copy_with(
            custom_word=raw if raw else None
        )
        self._pass_result = self._pass_gen.generate(self._pass_options)
        self._refresh_view()

    def _clear_custom_word(self) -> None:
        self._custom_word_var.set("")
        self._on_custom_word_change()

    def _regenerate_passphrase(self) -> None:
        if self._custom_word_error is not None:
            return
        self._pass_result = self._pass_gen.generate(self._pass_options)
        self._refresh_view()

    def _refresh_view(self) -> None:
        if self._mode == "Aleatoria":
            self._pass_panel.pack_forget()
            self._random_panel.pack(fill="x", expand=True)
            has_sel = bool(self._current_random)
            if has_sel:
                self._rand_secret_box.set_secret(self._current_random, masked=False)
            else:
                self._rand_secret_box.set_secret(
                    "Selecciona al menos un grupo",
                    masked=False,
                    muted=True,
                )
            self._rand_strength.update_password(self._current_random)
            self._rand_regen_btn.configure(state="normal" if has_sel else "disabled")
        else:
            self._random_panel.pack_forget()
            self._pass_panel.pack(fill="x", expand=True)
            self._pass_secret_box.set_secret(self._pass_result.passphrase, masked=False)
            self._entropy_bar.update_entropy(
                self._pass_result.entropy_bits,
                can_add_word=self._pass_options.word_count
                < PassphraseGenerator.MAX_WORD_COUNT,
            )
            self._word_count_badge.configure(text=str(self._pass_options.word_count))
            self._theme_count_lbl.configure(
                text=f"{len(self._pass_options.theme.words)} palabras en la lista"
            )
            for tid, btn in self._theme_buttons.items():
                is_sel = tid == self._pass_options.theme.id
                btn.configure(
                    fg_color=T.BRAND_CONTAINER if is_sel else T.SURFACE_ELEVATED,
                    hover_color=T.SURFACE_HOVER,
                    border_color=T.BRAND if is_sel else T.BORDER,
                    text_color=T.ON_BRAND_CONTAINER if is_sel else T.TEXT_SECONDARY,
                )

        self._refresh_buttons()

    def _refresh_buttons(self) -> None:
        valid = (
            bool(self._current_random)
            if self._mode == "Aleatoria"
            else self._custom_word_error is None
        )
        state = "normal" if valid else "disabled"
        self._copy_btn.configure(state=state)
        if self._use_btn is not None:
            self._use_btn.configure(state=state)

    def current_output(self) -> str:
        return (
            self._current_random
            if self._mode == "Aleatoria"
            else self._pass_result.passphrase
        )

    def _copy_current(self) -> None:
        pwd = self.current_output()
        if not pwd:
            return
        if self._on_copy_password is not None:
            self._on_copy_password(pwd, "Contraseña generada")
        else:
            self._parent_app.clipboard_clear()
            self._parent_app.clipboard_append(pwd)
            self._parent_app.update()

    def _use_and_close(self) -> None:
        pwd = self.current_output()
        if not pwd or self._on_use_password is None:
            return
        self._on_use_password(pwd)
        self.destroy()
