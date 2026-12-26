import 'dart:math';

import 'wordlists/wordlist_registry.dart';
import 'wordlists/wordlist_theme.dart';

/// Separadores disponibles para unir palabras en una frase de contraseña.
/// No incluye separador vacío para evitar ambigüedades al analizar o recordar
/// los límites entre palabras.
enum PassphraseSeparator {
  hyphen('-', 'Guion (-)'),
  underscore('_', 'Guion bajo (_)'),
  dot('.', 'Punto (.)'),
  space(' ', 'Espacio'),
  random(null, 'Aleatorio');

  final String? fixedValue;
  final String label;

  const PassphraseSeparator(this.fixedValue, this.label);

  /// Conjunto fijo de separadores visibles entre los que se sortea cuando se
  /// selecciona [PassphraseSeparator.random].
  static const List<String> fixedValues = ['-', '_', '.', ' '];
}

/// Regla excluyente de mayúsculas aplicada a las palabras de la frase.
enum PassphraseCapitalization {
  none('minúsculas'),
  firstLetter('Inicial'),
  random('Al azar');

  final String label;

  const PassphraseCapitalization(this.label);
}

/// Configuración para generar una frase temática de contraseña.
class PassphraseOptions {
  final int wordCount;
  final WordlistTheme theme;
  final PassphraseSeparator separator;
  final PassphraseCapitalization capitalization;
  final bool includeNumber;
  final bool includeSymbol;
  final String? customWord;

  const PassphraseOptions({
    this.wordCount = PassphraseGenerator.defaultWordCount,
    required this.theme,
    this.separator = PassphraseSeparator.hyphen,
    this.capitalization = PassphraseCapitalization.firstLetter,
    this.includeNumber = true,
    this.includeSymbol = true,
    this.customWord,
  });

  /// Valores por defecto recomendados (> 60 bits sin aviso).
  factory PassphraseOptions.defaults() => PassphraseOptions(
        wordCount: PassphraseGenerator.defaultWordCount,
        theme: WordlistRegistry.mixTheme,
        separator: PassphraseSeparator.hyphen,
        capitalization: PassphraseCapitalization.firstLetter,
        includeNumber: true,
        includeSymbol: true,
      );

  PassphraseOptions copyWith({
    int? wordCount,
    WordlistTheme? theme,
    PassphraseSeparator? separator,
    PassphraseCapitalization? capitalization,
    bool? includeNumber,
    bool? includeSymbol,
    String? customWord,
    bool clearCustomWord = false,
  }) {
    return PassphraseOptions(
      wordCount: wordCount ?? this.wordCount,
      theme: theme ?? this.theme,
      separator: separator ?? this.separator,
      capitalization: capitalization ?? this.capitalization,
      includeNumber: includeNumber ?? this.includeNumber,
      includeSymbol: includeSymbol ?? this.includeSymbol,
      customWord: clearCustomWord ? null : (customWord ?? this.customWord),
    );
  }
}

/// Resultado de una generación de frase de contraseña junto a su entropía real.
class PassphraseResult {
  final String passphrase;
  final double entropyBits;
  final int wordListSize;
  final int randomWordCount;
  final String separatorUsed;
  final List<String> words;
  final String? normalizedCustomWord;
  final int? customWordIndex;
  final String? numberSuffix;
  final String? symbolSuffix;

  const PassphraseResult({
    required this.passphrase,
    required this.entropyBits,
    required this.wordListSize,
    required this.randomWordCount,
    required this.separatorUsed,
    required this.words,
    this.normalizedCustomWord,
    this.customWordIndex,
    this.numberSuffix,
    this.symbolSuffix,
  });
}

/// Servicio puro en Dart para generar frases de contraseña temáticas tipo
/// Diceware usando [Random.secure] por defecto.
class PassphraseGenerator {
  static const int minWordCount = 3;
  static const int maxWordCount = 8;
  static const int defaultWordCount = 6;
  static const int minCustomWordLength = 2;
  static const int maxCustomWordLength = 20;
  static const String symbols = '!@#\$%^&*';
  static const int numberRange = 100;

  static final RegExp _nonAsciiLowerPattern = RegExp(r'[^a-z]');

  static const Map<String, String> _diacriticMap = {
    'á': 'a',
    'à': 'a',
    'â': 'a',
    'ä': 'a',
    'ã': 'a',
    'å': 'a',
    'é': 'e',
    'è': 'e',
    'ê': 'e',
    'ë': 'e',
    'í': 'i',
    'ì': 'i',
    'î': 'i',
    'ï': 'i',
    'ó': 'o',
    'ò': 'o',
    'ô': 'o',
    'ö': 'o',
    'õ': 'o',
    'ú': 'u',
    'ù': 'u',
    'û': 'u',
    'ü': 'u',
    'ñ': 'n',
    'ç': 'c',
    'ý': 'y',
    'ÿ': 'y',
  };

  final Random _random;
  final bool _usesSecureRandom;

  /// Crea el generador usando [Random.secure] por defecto.
  /// El parámetro [random] solo debe usarse en tests unitarios deterministas.
  PassphraseGenerator({Random? random})
      : _random = random ?? Random.secure(),
        _usesSecureRandom = random == null ||
            random.runtimeType == Random.secure().runtimeType;

  /// Indica si la instancia actual utiliza [Random.secure].
  bool get usesSecureRandom => _usesSecureRandom;

  /// Normaliza una palabra propia del usuario: recorta espacios, convierte a
  /// minúsculas, quita tildes/diacríticos y elimina todo carácter fuera de
  /// `[a-z]`.
  static String normalizeCustomWord(String raw) {
    final lower = raw.trim().toLowerCase();
    if (lower.isEmpty) return '';
    final buffer = StringBuffer();
    for (var i = 0; i < lower.length; i++) {
      final ch = lower[i];
      buffer.write(_diacriticMap[ch] ?? ch);
    }
    return buffer.toString().replaceAll(_nonAsciiLowerPattern, '');
  }

  /// Valida una palabra propia opcional.
  /// Devuelve `null` si es válida o si está completamente vacía (`null` o `''`),
  /// o un mensaje descriptivo si contiene entrada inválida tras normalizar.
  static String? validateCustomWord(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final normalized = normalizeCustomWord(raw);
    if (normalized.isEmpty) {
      return 'Escribe al menos $minCustomWordLength letras (a-z).';
    }
    if (normalized.length < minCustomWordLength) {
      return 'Mínimo $minCustomWordLength letras tras quitar tildes y espacios.';
    }
    if (normalized.length > maxCustomWordLength) {
      return 'Máximo $maxCustomWordLength letras tras normalizar.';
    }
    return null;
  }

  /// Calcula la entropía real en bits de [options] asumiendo un atacante que
  /// conoce el tema, la lista de palabras y la configuración.
  /// La palabra propia y su posición aportan exactamente 0 bits.
  static double calculateEntropy(PassphraseOptions options) {
    return calculateEntropyFor(
      wordListSize: options.theme.words.length,
      wordCount: options.wordCount,
      capitalization: options.capitalization,
      separator: options.separator,
      includeNumber: options.includeNumber,
      includeSymbol: options.includeSymbol,
    );
  }

  /// Calcula la entropía real en bits a partir de parámetros explícitos.
  static double calculateEntropyFor({
    required int wordListSize,
    required int wordCount,
    required PassphraseCapitalization capitalization,
    required PassphraseSeparator separator,
    required bool includeNumber,
    required bool includeSymbol,
  }) {
    if (wordCount < minWordCount || wordCount > maxWordCount) {
      throw RangeError.range(
        wordCount,
        minWordCount,
        maxWordCount,
        'wordCount',
      );
    }
    if (wordListSize < 2) {
      throw ArgumentError.value(
        wordListSize,
        'wordListSize',
        'La lista de palabras debe contener al menos 2 elementos',
      );
    }

    var bits = wordCount * (log(wordListSize) / ln2);
    if (capitalization == PassphraseCapitalization.random) {
      bits += wordCount;
    }
    if (separator == PassphraseSeparator.random) {
      bits += log(PassphraseSeparator.fixedValues.length) / ln2;
    }
    if (includeNumber) {
      bits += log(numberRange) / ln2;
    }
    if (includeSymbol) {
      bits += log(symbols.length) / ln2;
    }
    return bits;
  }

  /// Genera una nueva frase de contraseña según [options].
  PassphraseResult generate(PassphraseOptions options) {
    if (options.wordCount < minWordCount || options.wordCount > maxWordCount) {
      throw RangeError.range(
        options.wordCount,
        minWordCount,
        maxWordCount,
        'wordCount',
      );
    }
    final wordList = options.theme.words;
    if (wordList.length < 2) {
      throw ArgumentError.value(
        wordList.length,
        'options.theme.words',
        'La lista del tema debe contener al menos 2 palabras',
      );
    }

    String? normalizedCustom;
    if (options.customWord != null && options.customWord!.isNotEmpty) {
      final error = validateCustomWord(options.customWord);
      if (error != null) {
        throw FormatException(error);
      }
      normalizedCustom = normalizeCustomWord(options.customWord!);
    }

    final formattedWords = <String>[];
    for (var i = 0; i < options.wordCount; i++) {
      final picked = wordList[_random.nextInt(wordList.length)];
      formattedWords.add(_applyCapitalization(picked, options.capitalization));
    }

    int? customIndex;
    if (normalizedCustom != null) {
      final formattedCustom =
          _applyCapitalization(normalizedCustom, options.capitalization);
      customIndex = _random.nextInt(formattedWords.length + 1);
      formattedWords.insert(customIndex, formattedCustom);
    }

    final separatorUsed = options.separator.fixedValue ??
        PassphraseSeparator.fixedValues[
            _random.nextInt(PassphraseSeparator.fixedValues.length)];

    final numberSuffix = options.includeNumber
        ? _random.nextInt(numberRange).toString().padLeft(2, '0')
        : null;
    final symbolSuffix = options.includeSymbol
        ? symbols[_random.nextInt(symbols.length)]
        : null;

    final body = formattedWords.join(separatorUsed);
    final trailingExtra = '${numberSuffix ?? ''}${symbolSuffix ?? ''}';
    final passphrase =
        trailingExtra.isEmpty ? body : '$body$separatorUsed$trailingExtra';

    return PassphraseResult(
      passphrase: passphrase,
      entropyBits: calculateEntropy(options),
      wordListSize: wordList.length,
      randomWordCount: options.wordCount,
      separatorUsed: separatorUsed,
      words: List<String>.unmodifiable(formattedWords),
      normalizedCustomWord: normalizedCustom,
      customWordIndex: customIndex,
      numberSuffix: numberSuffix,
      symbolSuffix: symbolSuffix,
    );
  }

  String _applyCapitalization(
    String word,
    PassphraseCapitalization capitalization,
  ) {
    final lower = word.toLowerCase();
    return switch (capitalization) {
      PassphraseCapitalization.none => lower,
      PassphraseCapitalization.firstLetter => _capitalizeFirst(lower),
      PassphraseCapitalization.random =>
        _random.nextBool() ? _capitalizeFirst(lower) : lower,
    };
  }

  static String _capitalizeFirst(String word) {
    if (word.isEmpty) return word;
    return '${word[0].toUpperCase()}${word.substring(1)}';
  }
}
