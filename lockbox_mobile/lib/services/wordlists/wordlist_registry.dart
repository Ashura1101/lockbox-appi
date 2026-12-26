import 'animal_words.dart';
import 'anime_words.dart';
import 'country_words.dart';
import 'food_words.dart';
import 'videogame_words.dart';
import 'wordlist_theme.dart';

/// Registro centralizado de temas de palabras para el generador de frases.
/// Para añadir un tema nuevo, crea su lista en `wordlists/` y agrégala a
/// [baseThemes]; [mixTheme] lo incorporará automáticamente.
abstract final class WordlistRegistry {
  static const String mixThemeId = 'mix';

  static const List<WordlistTheme> baseThemes = [
    WordlistTheme(
      id: 'anime',
      label: 'Anime',
      icon: 'anime',
      words: animeWords,
    ),
    WordlistTheme(
      id: 'food',
      label: 'Comida',
      icon: 'food',
      words: foodWords,
    ),
    WordlistTheme(
      id: 'animals',
      label: 'Animales',
      icon: 'animals',
      words: animalWords,
    ),
    WordlistTheme(
      id: 'videogames',
      label: 'Videojuegos',
      icon: 'videogames',
      words: videogameWords,
    ),
    WordlistTheme(
      id: 'countries',
      label: 'Países y ciudades',
      icon: 'countries',
      words: countryWords,
    ),
  ];

  static final WordlistTheme mixTheme = WordlistTheme(
    id: mixThemeId,
    label: 'Mezcla',
    icon: 'mix',
    words: List<String>.unmodifiable(_buildMixWords()),
  );

  static List<WordlistTheme> get allThemes => [mixTheme, ...baseThemes];

  static WordlistTheme byId(String id) {
    for (final theme in allThemes) {
      if (theme.id == id) return theme;
    }
    throw ArgumentError.value(id, 'id', 'Tema de palabras desconocido');
  }

  static List<String> _buildMixWords() {
    final unique = <String>{};
    for (final theme in baseThemes) {
      for (final word in theme.words) {
        unique.add(word.toLowerCase());
      }
    }
    return unique.toList(growable: false);
  }
}
