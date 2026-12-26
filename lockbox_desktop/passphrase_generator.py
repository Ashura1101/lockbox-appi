"""
Generador de contraseñas aleatorias y frases temáticas tipo Diceware para Lockbox PC.
Usa `secrets.SystemRandom()` por defecto (CSPRNG del sistema operativo) y mantiene
paridad exacta de entropía y normalización con Lockbox Android.
"""

import math
import re
import secrets
import string
from dataclasses import dataclass, replace
from enum import Enum
from typing import Any, Optional, Tuple

from .wordlists import MIX_THEME, WordlistTheme


class PassphraseSeparator(Enum):
    HYPHEN = ("-", "Guion (-)")
    UNDERSCORE = ("_", "Guion bajo (_)")
    DOT = (".", "Punto (.)")
    SPACE = (" ", "Espacio")
    RANDOM = (None, "Aleatorio")

    def __init__(self, fixed_value: Optional[str], label: str) -> None:
        self.fixed_value = fixed_value
        self.label = label


FIXED_SEPARATORS: Tuple[str, ...] = ("-", "_", ".", " ")


class PassphraseCapitalization(Enum):
    NONE = "minúsculas"
    FIRST_LETTER = "Inicial"
    RANDOM = "Al azar"


@dataclass(frozen=True)
class PassphraseOptions:
    word_count: int = 6
    theme: WordlistTheme = MIX_THEME
    separator: PassphraseSeparator = PassphraseSeparator.HYPHEN
    capitalization: PassphraseCapitalization = PassphraseCapitalization.FIRST_LETTER
    include_number: bool = True
    include_symbol: bool = True
    custom_word: Optional[str] = None

    def copy_with(self, **kwargs: Any) -> "PassphraseOptions":
        return replace(self, **kwargs)


@dataclass(frozen=True)
class PassphraseResult:
    passphrase: str
    entropy_bits: float
    word_list_size: int
    random_word_count: int
    separator_used: str
    words: Tuple[str, ...]
    normalized_custom_word: Optional[str] = None
    custom_word_index: Optional[int] = None
    number_suffix: Optional[str] = None
    symbol_suffix: Optional[str] = None


def evaluate_entropy_level(bits: float) -> Tuple[str, int]:
    """Devuelve `(etiqueta, segmentos_activos_de_4)` según la entropía en bits."""
    if bits < 45:
        return ("Débil", 1)
    if bits < 60:
        return ("Aceptable", 2)
    if bits < 80:
        return ("Fuerte", 3)
    return ("Muy fuerte", 4)


def evaluate_password_strength(password: str) -> Tuple[str, int]:
    """Evaluación heurística equivalente a `evaluatePasswordStrength` de Android."""
    if not password:
        return ("Sin contraseña", 0)
    score = 0
    if len(password) >= 8:
        score += 1
    if len(password) >= 12:
        score += 1
    if re.search(r"[A-Z]", password):
        score += 1
    if re.search(r"[a-z]", password):
        score += 1
    if re.search(r"[0-9]", password):
        score += 1
    if re.search(r"[^A-Za-z0-9]", password):
        score += 1

    if score <= 2:
        return ("Débil", 1)
    if score <= 4:
        return ("Media", 2)
    return ("Fuerte", 4)


def generate_random_password(
    length: int = 16,
    use_upper: bool = True,
    use_lower: bool = True,
    use_digits: bool = True,
    use_symbols: bool = True,
) -> str:
    """Genera una contraseña aleatoria usando `secrets.randbelow` (CSPRNG)."""
    charset = ""
    if use_lower:
        charset += string.ascii_lowercase
    if use_upper:
        charset += string.ascii_uppercase
    if use_digits:
        charset += string.digits
    if use_symbols:
        charset += PassphraseGenerator.SYMBOLS
    if not charset:
        return ""
    return "".join(charset[secrets.randbelow(len(charset))] for _ in range(length))


class PassphraseGenerator:
    MIN_WORD_COUNT = 3
    MAX_WORD_COUNT = 8
    DEFAULT_WORD_COUNT = 6
    MIN_CUSTOM_WORD_LENGTH = 2
    MAX_CUSTOM_WORD_LENGTH = 20
    SYMBOLS = "!@#$%^&*"
    NUMBER_RANGE = 100
    RECOMMENDED_MIN_BITS = 60.0

    _NON_ASCII_LOWER = re.compile(r"[^a-z]")
    _DIACRITIC_MAP = str.maketrans(
        {
            "á": "a", "à": "a", "â": "a", "ä": "a", "ã": "a", "å": "a",
            "é": "e", "è": "e", "ê": "e", "ë": "e",
            "í": "i", "ì": "i", "î": "i", "ï": "i",
            "ó": "o", "ò": "o", "ô": "o", "ö": "o", "õ": "o",
            "ú": "u", "ù": "u", "û": "u", "ü": "u",
            "ñ": "n", "ç": "c", "ý": "y", "ÿ": "y",
        }
    )

    def __init__(self, rng: Optional[Any] = None) -> None:
        self._rng = rng if rng is not None else secrets.SystemRandom()
        self._uses_secure_random = rng is None or isinstance(
            self._rng, secrets.SystemRandom
        )

    @property
    def uses_secure_random(self) -> bool:
        return self._uses_secure_random

    @classmethod
    def normalize_custom_word(cls, raw: str) -> str:
        cleaned = raw.strip().lower().translate(cls._DIACRITIC_MAP)
        return cls._NON_ASCII_LOWER.sub("", cleaned)

    @classmethod
    def validate_custom_word(cls, raw: Optional[str]) -> Optional[str]:
        if raw is None or raw == "":
            return None
        normalized = cls.normalize_custom_word(raw)
        if not normalized:
            return f"Escribe al menos {cls.MIN_CUSTOM_WORD_LENGTH} letras (a-z)."
        if len(normalized) < cls.MIN_CUSTOM_WORD_LENGTH:
            return f"Mínimo {cls.MIN_CUSTOM_WORD_LENGTH} letras tras quitar tildes y espacios."
        if len(normalized) > cls.MAX_CUSTOM_WORD_LENGTH:
            return f"Máximo {cls.MAX_CUSTOM_WORD_LENGTH} letras tras normalizar."
        return None

    @classmethod
    def calculate_entropy(cls, options: PassphraseOptions) -> float:
        return cls.calculate_entropy_for(
            word_list_size=len(options.theme.words),
            word_count=options.word_count,
            capitalization=options.capitalization,
            separator=options.separator,
            include_number=options.include_number,
            include_symbol=options.include_symbol,
        )

    @classmethod
    def calculate_entropy_for(
        cls,
        *,
        word_list_size: int,
        word_count: int,
        capitalization: PassphraseCapitalization,
        separator: PassphraseSeparator,
        include_number: bool,
        include_symbol: bool,
    ) -> float:
        if word_count < cls.MIN_WORD_COUNT or word_count > cls.MAX_WORD_COUNT:
            raise ValueError(
                f"word_count debe estar entre {cls.MIN_WORD_COUNT} y {cls.MAX_WORD_COUNT}"
            )
        if word_list_size < 2:
            raise ValueError("La lista de palabras debe contener al menos 2 elementos")

        bits = word_count * math.log2(word_list_size)
        if capitalization == PassphraseCapitalization.RANDOM:
            bits += word_count
        if separator == PassphraseSeparator.RANDOM:
            bits += math.log2(len(FIXED_SEPARATORS))
        if include_number:
            bits += math.log2(cls.NUMBER_RANGE)
        if include_symbol:
            bits += math.log2(len(cls.SYMBOLS))
        return bits

    def _next_int(self, n: int) -> int:
        return self._rng.randrange(n)

    def _next_bool(self) -> bool:
        return bool(self._rng.randrange(2))

    def _apply_capitalization(
        self, word: str, capitalization: PassphraseCapitalization
    ) -> str:
        lower = word.lower()
        if capitalization == PassphraseCapitalization.NONE:
            return lower
        if capitalization == PassphraseCapitalization.FIRST_LETTER:
            return lower[0].upper() + lower[1:] if lower else lower
        return (lower[0].upper() + lower[1:]) if (lower and self._next_bool()) else lower

    def generate(self, options: PassphraseOptions) -> PassphraseResult:
        if (
            options.word_count < self.MIN_WORD_COUNT
            or options.word_count > self.MAX_WORD_COUNT
        ):
            raise ValueError(
                f"word_count debe estar entre {self.MIN_WORD_COUNT} y {self.MAX_WORD_COUNT}"
            )
        word_list = options.theme.words
        if len(word_list) < 2:
            raise ValueError("La lista del tema debe contener al menos 2 palabras")

        normalized_custom: Optional[str] = None
        if options.custom_word is not None and options.custom_word != "":
            err = self.validate_custom_word(options.custom_word)
            if err is not None:
                raise ValueError(err)
            normalized_custom = self.normalize_custom_word(options.custom_word)

        formatted_words = [
            self._apply_capitalization(
                word_list[self._next_int(len(word_list))],
                options.capitalization,
            )
            for _ in range(options.word_count)
        ]

        custom_index: Optional[int] = None
        if normalized_custom is not None:
            formatted_custom = self._apply_capitalization(
                normalized_custom, options.capitalization
            )
            custom_index = self._next_int(len(formatted_words) + 1)
            formatted_words.insert(custom_index, formatted_custom)

        sep_used = (
            options.separator.fixed_value
            if options.separator.fixed_value is not None
            else FIXED_SEPARATORS[self._next_int(len(FIXED_SEPARATORS))]
        )

        number_suffix = (
            f"{self._next_int(self.NUMBER_RANGE):02d}"
            if options.include_number
            else None
        )
        symbol_suffix = (
            self.SYMBOLS[self._next_int(len(self.SYMBOLS))]
            if options.include_symbol
            else None
        )

        body = sep_used.join(formatted_words)
        trailing = f"{number_suffix or ''}{symbol_suffix or ''}"
        passphrase = f"{body}{sep_used}{trailing}" if trailing else body

        return PassphraseResult(
            passphrase=passphrase,
            entropy_bits=self.calculate_entropy(options),
            word_list_size=len(word_list),
            random_word_count=options.word_count,
            separator_used=sep_used,
            words=tuple(formatted_words),
            normalized_custom_word=normalized_custom,
            custom_word_index=custom_index,
            number_suffix=number_suffix,
            symbol_suffix=symbol_suffix,
        )
