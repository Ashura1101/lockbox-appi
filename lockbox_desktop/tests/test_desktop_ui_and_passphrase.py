"""
Pruebas de tema Nordic Air, generador de frases temáticas y smoke UI de Lockbox PC.
"""

import random
import re
import tempfile

import pytest

from lockbox_desktop.desktop_service import DesktopService
from lockbox_desktop.passphrase_generator import (
    PassphraseCapitalization,
    PassphraseGenerator,
    PassphraseOptions,
    PassphraseSeparator,
    evaluate_entropy_level,
    generate_random_password,
)
from lockbox_desktop.ui import theme as T
from lockbox_desktop.ui.app import LockboxDesktopApp
from lockbox_desktop.ui.widgets import resolve_service_visual
from lockbox_desktop.wordlists import ALL_THEMES, BASE_THEMES, MIX_THEME, WordlistTheme


def _synthetic_theme(count: int, prefix: str = "word") -> WordlistTheme:
    return WordlistTheme(
        id=f"syn_{count}",
        label="Sintético",
        words=tuple(f"{prefix}{i:04d}" for i in range(count)),
    )


def test_nordic_air_wcag_aa_contrast():
    for idx, mode in enumerate(("light", "dark")):
        assert T.contrast_ratio(T.TEXT_PRIMARY[idx], T.BG[idx]) >= 4.5, mode
        assert T.contrast_ratio(T.TEXT_PRIMARY[idx], T.SURFACE_CARD[idx]) >= 4.5, mode
        assert T.contrast_ratio(T.TEXT_SECONDARY[idx], T.SURFACE_CARD[idx]) >= 4.5, mode
        assert T.contrast_ratio(T.ON_BRAND[idx], T.BRAND[idx]) >= 4.5, mode
        assert T.contrast_ratio(T.ON_BRAND_CONTAINER[idx], T.BRAND_CONTAINER[idx]) >= 4.5, mode
        assert T.contrast_ratio(T.ON_DANGER[idx], T.DANGER[idx]) >= 4.5, mode


def test_resolve_service_visual_local_and_deterministic():
    gh = resolve_service_visual("github.com", mode="dark")
    assert gh.glyph == "</>"
    assert not gh.is_monogram

    gm = resolve_service_visual("mail.gmail.com", mode="light")
    assert gm.glyph == "✉"

    m1 = resolve_service_visual("mi-portal.local", mode="dark")
    m2 = resolve_service_visual("mi-portal.local", mode="dark")
    assert m1.is_monogram
    assert m1.glyph == "MP"
    assert m1.accent_color == m2.accent_color
    assert m1.container_color == m2.container_color

    empty = resolve_service_visual("", mode="light")
    assert empty.glyph == "🌐"


def test_desktop_wordlists_integrity():
    pattern = re.compile(r"^[a-z]{3,12}$")
    assert len(BASE_THEMES) == 5
    expected_mix = set()
    for theme in BASE_THEMES:
        assert len(theme.words) >= 300, theme.id
        seen = set()
        for w in theme.words:
            assert pattern.match(w), f"Palabra inválida {w!r} en {theme.id}"
            assert w not in seen, f"Duplicado {w!r} en {theme.id}"
            seen.add(w)
            expected_mix.add(w)

    assert MIX_THEME.id == "mix"
    assert len(MIX_THEME.words) == len(expected_mix)
    assert set(MIX_THEME.words) == expected_mix
    assert ALL_THEMES[0] == MIX_THEME


def test_desktop_passphrase_generator_security_custom_word_and_entropy():
    default_gen = PassphraseGenerator()
    assert default_gen.uses_secure_random
    seeded_gen = PassphraseGenerator(rng=random.Random(1234))
    assert not seeded_gen.uses_secure_random

    assert PassphraseGenerator.normalize_custom_word("Pokémon Rojo") == "pokemonrojo"
    assert PassphraseGenerator.normalize_custom_word("  Ñandú 123! ") == "nandu"

    for invalid in ("   ", "123!", "a", "a" * 21):
        assert PassphraseGenerator.validate_custom_word(invalid) is not None
        with pytest.raises(ValueError):
            seeded_gen.generate(PassphraseOptions(custom_word=invalid))

    syn400 = _synthetic_theme(400, prefix="tema")
    base_opts = PassphraseOptions(word_count=4, theme=syn400)
    with_custom = base_opts.copy_with(custom_word="Pokémon Rojo")
    assert PassphraseGenerator.calculate_entropy(with_custom) == PassphraseGenerator.calculate_entropy(base_opts)

    positions = set()
    for _ in range(80):
        res = seeded_gen.generate(with_custom)
        assert len(res.words) == 5
        assert res.words.count("Pokemonrojo") == 1
        positions.add(res.custom_word_index)
    assert positions == {0, 1, 2, 3, 4}

    t500 = _synthetic_theme(500)
    assert PassphraseGenerator.calculate_entropy(PassphraseOptions(word_count=5, theme=t500)) == pytest.approx(54.47, abs=0.01)
    assert PassphraseGenerator.calculate_entropy(PassphraseOptions(word_count=6, theme=t500)) == pytest.approx(63.43, abs=0.01)
    assert PassphraseGenerator.calculate_entropy(
        PassphraseOptions(
            word_count=7,
            theme=t500,
            capitalization=PassphraseCapitalization.NONE,
            include_number=False,
            include_symbol=False,
        )
    ) == pytest.approx(62.76, abs=0.01)
    assert PassphraseGenerator.calculate_entropy(
        PassphraseOptions(
            word_count=5,
            theme=t500,
            separator=PassphraseSeparator.RANDOM,
            capitalization=PassphraseCapitalization.RANDOM,
        )
    ) == pytest.approx(61.47, abs=0.01)
    assert PassphraseGenerator.calculate_entropy(
        PassphraseOptions(
            word_count=8,
            theme=t500,
            separator=PassphraseSeparator.RANDOM,
            capitalization=PassphraseCapitalization.RANDOM,
        )
    ) == pytest.approx(91.37, abs=0.01)

    assert evaluate_entropy_level(44.9)[0] == "Débil"
    assert evaluate_entropy_level(55.0)[0] == "Aceptable"
    assert evaluate_entropy_level(65.0)[0] == "Fuerte"
    assert evaluate_entropy_level(85.0)[0] == "Muy fuerte"

    pwd = generate_random_password(length=20)
    assert len(pwd) == 20


def test_desktop_app_ui_smoke_dark_light_vault_and_generator():
    with tempfile.TemporaryDirectory(prefix="lockbox_ui_smoke_") as tmp:
        svc = DesktopService(
            data_dir=tmp,
            bridge_host="127.0.0.1",
            bridge_port=0,
            auto_start_bridge=False,
        )
        svc.register_account("desktop_ui_user", "DesktopPass#2026!")
        cid = svc.add_credential(
            sitio_web="github.com",
            login_user="dev@nordic.local",
            password="SecretValue#2026!",
            categoria="Trabajo",
            notas="Token de despliegue",
        )

        app = LockboxDesktopApp(service=svc)
        app.withdraw()
        try:
            app.update()
            assert app.appearance_mode == "dark"

            # Cambiar tema en vivo a claro y volver a oscuro
            app.toggle_theme()
            app.update()
            assert app.appearance_mode == "light"
            app.toggle_theme()
            app.update()
            assert app.appearance_mode == "dark"

            # Cargar bóveda y seleccionar credencial en panel derecho
            app._selected_cred_id = cid
            app._show_vault_view()
            app.update()
            assert len(app._credentials_cache) == 1

            # Abrir generador, alternar a frase temática y cerrar
            gen_modal = app._open_password_generator(None)
            gen_modal.withdraw()
            gen_modal._mode_seg.set("Frase temática")
            gen_modal._on_mode_change("Frase temática")
            app.update()
            assert "-" in gen_modal.current_output() or "_" in gen_modal.current_output() or "." in gen_modal.current_output() or " " in gen_modal.current_output()
            gen_modal.destroy()
            app.update()
        finally:
            app._on_close()
