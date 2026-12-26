import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lockbox_mobile/screens/password_generator_dialog.dart';
import 'package:lockbox_mobile/services/passphrase_generator.dart';
import 'package:lockbox_mobile/services/wordlists/wordlist_registry.dart';
import 'package:lockbox_mobile/services/wordlists/wordlist_theme.dart';
import 'package:lockbox_mobile/theme/app_theme.dart';
import 'package:lockbox_mobile/widgets/entropy_strength_indicator.dart';

class _SpyRandom implements Random {
  final List<int> nextIntMaxCalls = [];
  int _counter = 0;

  @override
  int nextInt(int max) {
    nextIntMaxCalls.add(max);
    final value = _counter % max;
    _counter++;
    return value;
  }

  @override
  bool nextBool() => (_counter++).isEven;

  @override
  double nextDouble() => 0.5;
}

WordlistTheme _syntheticTheme(int count, {String prefix = 'word'}) {
  final words = List<String>.generate(
    count,
    (index) => '$prefix${index.toString().padLeft(4, '0')}',
  );
  return WordlistTheme(
    id: 'synthetic_$count',
    label: 'Sintético',
    icon: 'mix',
    words: words,
  );
}

void main() {
  group('WordlistRegistry & listas temáticas', () {
    final validWordPattern = RegExp(r'^[a-z]{3,12}$');

    test('cada tema base tiene >= 300 palabras válidas y sin duplicados', () {
      expect(WordlistRegistry.baseThemes.length, equals(5));
      for (final theme in WordlistRegistry.baseThemes) {
        expect(
          theme.words.length,
          greaterThanOrEqualTo(300),
          reason: 'El tema ${theme.id} debe tener al menos 300 palabras',
        );
        final seen = <String>{};
        for (final word in theme.words) {
          expect(
            validWordPattern.hasMatch(word),
            isTrue,
            reason: 'Palabra inválida "$word" en tema ${theme.id}',
          );
          expect(
            seen.add(word.toLowerCase()),
            isTrue,
            reason: 'Palabra duplicada "$word" en tema ${theme.id}',
          );
        }
      }
    });

    test('Mezcla es la unión deduplicada de todos los temas base', () {
      final expectedUnion = <String>{};
      for (final theme in WordlistRegistry.baseThemes) {
        expectedUnion.addAll(theme.words.map((w) => w.toLowerCase()));
      }

      final mix = WordlistRegistry.mixTheme;
      expect(mix.id, equals(WordlistRegistry.mixThemeId));
      expect(mix.words.length, equals(expectedUnion.length));
      expect(mix.words.toSet(), equals(expectedUnion));

      for (final word in mix.words) {
        expect(validWordPattern.hasMatch(word), isTrue);
      }
    });
  });

  group('Seguridad y Random.secure()', () {
    test('el constructor por defecto usa Random.secure()', () {
      final defaultGen = PassphraseGenerator();
      final seededGen = PassphraseGenerator(random: Random(1));

      expect(defaultGen.usesSecureRandom, isTrue);
      expect(seededGen.usesSecureRandom, isFalse);
      expect(Random.secure().runtimeType, isNot(equals(Random().runtimeType)));
    });

    test('passphrase_generator.dart nunca invoca Random() sin .secure', () {
      final file = File('lib/services/passphrase_generator.dart');
      expect(file.existsSync(), isTrue);
      final source = file.readAsStringSync();

      expect(source.contains('Random.secure()'), isTrue);
      expect(RegExp(r'\bRandom\s*\(').hasMatch(source), isFalse);
    });

    test('doble de Random recibe nextInt(N) con el tamaño exacto de la lista',
        () {
      final spy = _SpyRandom();
      final gen = PassphraseGenerator(random: spy);
      final theme = _syntheticTheme(373);

      final result = gen.generate(
        PassphraseOptions(
          wordCount: 6,
          theme: theme,
          separator: PassphraseSeparator.hyphen,
          capitalization: PassphraseCapitalization.firstLetter,
          includeNumber: false,
          includeSymbol: false,
        ),
      );

      expect(result.words.length, equals(6));
      expect(spy.nextIntMaxCalls, equals(List.filled(6, 373)));
    });

    test('distribución uniforme por chi-cuadrado con Random(seed) inyectado',
        () {
      const k = 10;
      const phrases = 1000;
      const wordsPerPhrase = 5;
      const totalDraws = phrases * wordsPerPhrase; // 5000
      const expected = totalDraws / k; // 500.0

      const theme = WordlistTheme(
        id: 'chi_test',
        label: 'Chi',
        icon: 'mix',
        words: [
          'alfa',
          'bravo',
          'charlie',
          'delta',
          'echo',
          'foxtrot',
          'golf',
          'hotel',
          'india',
          'juliet',
        ],
      );
      final gen = PassphraseGenerator(random: Random(12345));
      final counts = <String, int>{for (final w in theme.words) w: 0};

      for (var i = 0; i < phrases; i++) {
        final result = gen.generate(
          const PassphraseOptions(
            wordCount: wordsPerPhrase,
            theme: theme,
            separator: PassphraseSeparator.hyphen,
            capitalization: PassphraseCapitalization.none,
            includeNumber: false,
            includeSymbol: false,
          ),
        );
        for (final w in result.words) {
          counts[w] = (counts[w] ?? 0) + 1;
        }
      }

      var chiSquared = 0.0;
      for (final w in theme.words) {
        final observed = counts[w]!;
        expect(observed, greaterThan(0));
        final diff = observed - expected;
        chiSquared += (diff * diff) / expected;
      }

      // df = 9, alpha = 0.001 -> valor crítico = 27.877
      expect(chiSquared, lessThan(27.88));
    });
  });

  group('Estructura y opciones de PassphraseGenerator', () {
    test('genera entre 3 y 8 palabras pertenecientes al tema', () {
      final gen = PassphraseGenerator(random: Random(42));
      final theme = WordlistRegistry.byId('food');
      final themeSet = theme.words.toSet();

      for (var count = 3; count <= 8; count++) {
        final result = gen.generate(
          PassphraseOptions(
            wordCount: count,
            theme: theme,
            separator: PassphraseSeparator.hyphen,
            capitalization: PassphraseCapitalization.none,
            includeNumber: false,
            includeSymbol: false,
          ),
        );
        expect(result.randomWordCount, equals(count));
        expect(result.words.length, equals(count));
        expect(result.passphrase.split('-').length, equals(count));
        for (final w in result.words) {
          expect(themeSet.contains(w), isTrue);
        }
      }
    });

    test('respeta separadores fijos y aleatorio sin separador vacío', () {
      final gen = PassphraseGenerator(random: Random(7));
      final theme = WordlistRegistry.byId('anime');

      for (final sep in [
        PassphraseSeparator.hyphen,
        PassphraseSeparator.underscore,
        PassphraseSeparator.dot,
        PassphraseSeparator.space,
      ]) {
        final result = gen.generate(
          PassphraseOptions(
            wordCount: 4,
            theme: theme,
            separator: sep,
            includeNumber: false,
            includeSymbol: false,
          ),
        );
        expect(result.separatorUsed, equals(sep.fixedValue));
        expect(result.passphrase, equals(result.words.join(sep.fixedValue!)));
      }

      final seenRandomSeps = <String>{};
      for (var i = 0; i < 40; i++) {
        final result = gen.generate(
          PassphraseOptions(
            wordCount: 4,
            theme: theme,
            separator: PassphraseSeparator.random,
            includeNumber: false,
            includeSymbol: false,
          ),
        );
        expect(
          PassphraseSeparator.fixedValues.contains(result.separatorUsed),
          isTrue,
        );
        expect(result.separatorUsed.isNotEmpty, isTrue);
        expect(
          result.passphrase,
          equals(result.words.join(result.separatorUsed)),
        );
        seenRandomSeps.add(result.separatorUsed);
      }
      expect(
        seenRandomSeps,
        equals(PassphraseSeparator.fixedValues.toSet()),
      );
    });

    test('aplica reglas de mayúsculas none, firstLetter y random', () {
      final gen = PassphraseGenerator(random: Random(99));
      final theme = WordlistRegistry.byId('animals');

      final lowerResult = gen.generate(
        PassphraseOptions(
          wordCount: 5,
          theme: theme,
          capitalization: PassphraseCapitalization.none,
          includeNumber: false,
          includeSymbol: false,
        ),
      );
      for (final w in lowerResult.words) {
        expect(w, equals(w.toLowerCase()));
      }

      final titleResult = gen.generate(
        PassphraseOptions(
          wordCount: 5,
          theme: theme,
          capitalization: PassphraseCapitalization.firstLetter,
          includeNumber: false,
          includeSymbol: false,
        ),
      );
      for (final w in titleResult.words) {
        expect(w[0], equals(w[0].toUpperCase()));
        expect(w.substring(1), equals(w.substring(1).toLowerCase()));
      }

      var sawUpper = false;
      var sawLower = false;
      for (var i = 0; i < 20; i++) {
        final randomCapResult = gen.generate(
          PassphraseOptions(
            wordCount: 6,
            theme: theme,
            capitalization: PassphraseCapitalization.random,
            includeNumber: false,
            includeSymbol: false,
          ),
        );
        for (final w in randomCapResult.words) {
          if (w[0] == w[0].toUpperCase()) {
            sawUpper = true;
          } else {
            sawLower = true;
          }
        }
      }
      expect(sawUpper && sawLower, isTrue);
    });

    test('añade número y/o símbolo al final correctamente', () {
      final gen = PassphraseGenerator(random: Random(2026));
      final theme = WordlistRegistry.byId('countries');

      final onlyNum = gen.generate(
        PassphraseOptions(
          wordCount: 4,
          theme: theme,
          includeNumber: true,
          includeSymbol: false,
        ),
      );
      expect(RegExp(r'^\d{2}$').hasMatch(onlyNum.numberSuffix!), isTrue);
      expect(onlyNum.symbolSuffix, isNull);
      expect(
        onlyNum.passphrase.endsWith('-${onlyNum.numberSuffix}'),
        isTrue,
      );

      final onlySym = gen.generate(
        PassphraseOptions(
          wordCount: 4,
          theme: theme,
          includeNumber: false,
          includeSymbol: true,
        ),
      );
      expect(onlySym.numberSuffix, isNull);
      expect(
        PassphraseGenerator.symbols.contains(onlySym.symbolSuffix!),
        isTrue,
      );
      expect(
        onlySym.passphrase.endsWith('-${onlySym.symbolSuffix}'),
        isTrue,
      );

      final both = gen.generate(
        PassphraseOptions(
          wordCount: 4,
          theme: theme,
          includeNumber: true,
          includeSymbol: true,
        ),
      );
      final tail = both.passphrase.split('-').last;
      expect(RegExp(r'^\d{2}[!@#$%^&*]$').hasMatch(tail), isTrue);
    });

    test('valores por defecto superan 60 bits sin aviso', () {
      final defaults = PassphraseOptions.defaults();
      expect(defaults.wordCount, equals(6));
      expect(defaults.theme.id, equals(WordlistRegistry.mixThemeId));
      expect(defaults.separator, equals(PassphraseSeparator.hyphen));
      expect(
        defaults.capitalization,
        equals(PassphraseCapitalization.firstLetter),
      );
      expect(defaults.includeNumber, isTrue);
      expect(defaults.includeSymbol, isTrue);
      expect(defaults.customWord, isNull);

      final bits = PassphraseGenerator.calculateEntropy(defaults);
      expect(bits, greaterThan(60));
    });
  });

  group('Palabra propia (customWord) y normalización', () {
    test('normaliza acentos, ñ, espacios y símbolos', () {
      expect(
        PassphraseGenerator.normalizeCustomWord('Pokémon Rojo'),
        equals('pokemonrojo'),
      );
      expect(
        PassphraseGenerator.normalizeCustomWord('  Ñandú 123! '),
        equals('nandu'),
      );
      expect(
        PassphraseGenerator.normalizeCustomWord('Árbol-Azul_99'),
        equals('arbolazul'),
      );
    });

    test('rechaza entradas inválidas tras normalizar', () {
      final gen = PassphraseGenerator(random: Random(5));
      final base = PassphraseOptions.defaults();

      expect(PassphraseGenerator.validateCustomWord(null), isNull);
      expect(PassphraseGenerator.validateCustomWord(''), isNull);

      for (final invalid in [
        '   ',
        '123!',
        'a',
        'a1!',
        'abcdefghijklmnopqrstu', // 21 letras
      ]) {
        expect(
          PassphraseGenerator.validateCustomWord(invalid),
          isNotNull,
          reason: '"$invalid" debería ser inválido',
        );
        expect(
          () => gen.generate(base.copyWith(customWord: invalid)),
          throwsFormatException,
        );
      }
    });

    test(
        'inserta la palabra propia exactamente una vez, cubre todas las posiciones y no cambia la entropía',
        () {
      final theme = _syntheticTheme(400, prefix: 'tema');
      final gen = PassphraseGenerator(random: Random(31415));
      final baseOptions = PassphraseOptions(
        wordCount: 4,
        theme: theme,
        separator: PassphraseSeparator.hyphen,
        capitalization: PassphraseCapitalization.firstLetter,
        includeNumber: true,
        includeSymbol: true,
      );
      final withCustom = baseOptions.copyWith(customWord: 'Pokémon Rojo');

      expect(
        PassphraseGenerator.calculateEntropy(withCustom),
        equals(PassphraseGenerator.calculateEntropy(baseOptions)),
      );

      final seenPositions = <int>{};
      for (var i = 0; i < 80; i++) {
        final result = gen.generate(withCustom);
        expect(result.normalizedCustomWord, equals('pokemonrojo'));
        expect(result.words.length, equals(5)); // 4 aleatorias + 1 propia
        expect(
          result.words.where((w) => w == 'Pokemonrojo').length,
          equals(1),
        );
        expect(result.customWordIndex, inInclusiveRange(0, 4));
        seenPositions.add(result.customWordIndex!);
        expect(
          result.entropyBits,
          equals(PassphraseGenerator.calculateEntropy(baseOptions)),
        );
      }

      // Debe cubrir las wordCount + 1 posiciones posibles (0..4)
      expect(seenPositions, equals({0, 1, 2, 3, 4}));
    });
  });

  group('Cálculo de entropía exacto (±0.01) y umbrales', () {
    test('coincide con los valores de referencia para tema de 500 palabras', () {
      final theme500 = _syntheticTheme(500);

      expect(
        PassphraseGenerator.calculateEntropy(
          PassphraseOptions(
            wordCount: 5,
            theme: theme500,
            separator: PassphraseSeparator.hyphen,
            capitalization: PassphraseCapitalization.firstLetter,
            includeNumber: true,
            includeSymbol: true,
          ),
        ),
        closeTo(54.47, 0.01),
      );

      expect(
        PassphraseGenerator.calculateEntropy(
          PassphraseOptions(
            wordCount: 6,
            theme: theme500,
            separator: PassphraseSeparator.hyphen,
            capitalization: PassphraseCapitalization.firstLetter,
            includeNumber: true,
            includeSymbol: true,
          ),
        ),
        closeTo(63.43, 0.01),
      );

      expect(
        PassphraseGenerator.calculateEntropy(
          PassphraseOptions(
            wordCount: 7,
            theme: theme500,
            separator: PassphraseSeparator.hyphen,
            capitalization: PassphraseCapitalization.none,
            includeNumber: false,
            includeSymbol: false,
          ),
        ),
        closeTo(62.76, 0.01),
      );

      expect(
        PassphraseGenerator.calculateEntropy(
          PassphraseOptions(
            wordCount: 5,
            theme: theme500,
            separator: PassphraseSeparator.random,
            capitalization: PassphraseCapitalization.random,
            includeNumber: true,
            includeSymbol: true,
          ),
        ),
        closeTo(61.47, 0.01),
      );

      expect(
        PassphraseGenerator.calculateEntropy(
          PassphraseOptions(
            wordCount: 8,
            theme: theme500,
            separator: PassphraseSeparator.random,
            capitalization: PassphraseCapitalization.random,
            includeNumber: true,
            includeSymbol: true,
          ),
        ),
        closeTo(91.37, 0.01),
      );
    });

    test('evalúa correctamente los umbrales de EntropyLevel', () {
      expect(evaluateEntropyLevel(30), equals(EntropyLevel.weak));
      expect(evaluateEntropyLevel(44.9), equals(EntropyLevel.weak));
      expect(evaluateEntropyLevel(45.0), equals(EntropyLevel.acceptable));
      expect(evaluateEntropyLevel(59.9), equals(EntropyLevel.acceptable));
      expect(evaluateEntropyLevel(60.0), equals(EntropyLevel.strong));
      expect(evaluateEntropyLevel(79.9), equals(EntropyLevel.strong));
      expect(evaluateEntropyLevel(80.0), equals(EntropyLevel.veryStrong));
    });
  });

  group('PasswordGeneratorDialog (widget tests)', () {
    testWidgets(
        'conserva modo Aleatoria, cambia a Frase temática, muestra aviso <60 bits y valida palabra propia',
        (tester) async {
      String? chosenResult;

      await tester.pumpWidget(
        MaterialApp(
          theme: LockboxTheme.dark(),
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  chosenResult = await showPasswordGeneratorDialog(context);
                },
                child: const Text('Abrir'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir'));
      await tester.pumpAndSettle();

      // Modo Aleatoria por defecto intacto
      expect(find.text('Longitud:'), findsOneWidget);
      expect(find.text('Mayúsculas (A-Z)'), findsOneWidget);

      // Cambiar a Frase temática
      await tester.tap(find.text('Frase temática'));
      await tester.pumpAndSettle();

      // Con los valores por defecto (> 60 bits), no hay advertencia
      expect(find.textContaining('Entropía menor a 60 bits'), findsNothing);
      expect(find.text('Añadir palabra'), findsNothing);

      // Seleccionar un tema individual y quitar extras para bajar de 60 bits
      await tester.ensureVisible(find.text('Anime'));
      await tester.tap(find.text('Anime'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Añadir número (00-99)'));
      await tester.tap(find.text('Añadir número (00-99)'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Añadir símbolo (!@#\$%^&*)'));
      await tester.tap(find.text('Añadir símbolo (!@#\$%^&*)'));
      await tester.pumpAndSettle();

      // 6 palabras de ~500 palabras sin extras = ~54 bits < 60 -> debe avisar
      expect(find.textContaining('Entropía menor a 60 bits'), findsOneWidget);
      expect(find.text('Añadir palabra'), findsOneWidget);

      await tester.ensureVisible(find.text('Añadir palabra'));
      await tester.tap(find.text('Añadir palabra'));
      await tester.pumpAndSettle();
      expect(find.text('7'), findsOneWidget);

      // Palabra propia inválida -> muestra error y deshabilita confirmar
      final customField = find.byType(TextField);
      await tester.ensureVisible(customField);
      await tester.enterText(customField, '123!');
      await tester.pumpAndSettle();
      expect(find.textContaining('Escribe al menos 2 letras'), findsOneWidget);

      final confirmFinder = find.widgetWithText(
        FilledButton,
        'Usar esta contraseña',
      );
      expect(tester.widget<FilledButton>(confirmFinder).onPressed, isNull);

      // Palabra propia válida -> normaliza y habilita confirmar
      await tester.enterText(customField, 'Pokémon Rojo');
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(confirmFinder).onPressed, isNotNull);

      await tester.ensureVisible(confirmFinder);
      await tester.tap(confirmFinder);
      await tester.pumpAndSettle();

      expect(chosenResult, isNotNull);
      expect(chosenResult!.contains('Pokemonrojo'), isTrue);
    });

    testWidgets(
        'no presenta overflow en pantalla compacta 320x568 con TextScaler 1.3 en oscuro y claro',
        (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const compactMq = MediaQueryData(
        size: Size(320, 568),
        devicePixelRatio: 1.0,
        textScaler: TextScaler.linear(1.3),
      );

      for (final theme in [LockboxTheme.dark(), LockboxTheme.light()]) {
        await tester.pumpWidget(
          MediaQuery(
            data: compactMq,
            child: MaterialApp(
              theme: theme,
              home: const Scaffold(body: PasswordGeneratorDialog()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Frase temática'));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
      }
    });
  });
}
