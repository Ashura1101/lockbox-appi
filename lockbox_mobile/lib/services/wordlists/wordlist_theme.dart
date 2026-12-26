/// Modelo inmutable que representa un tema de palabras para el generador de
/// frases de contraseña.
class WordlistTheme {
  final String id;
  final String label;
  final String icon;
  final List<String> words;

  const WordlistTheme({
    required this.id,
    required this.label,
    required this.icon,
    required this.words,
  });
}
