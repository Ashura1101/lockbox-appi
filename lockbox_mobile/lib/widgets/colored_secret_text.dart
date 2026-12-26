import 'package:flutter/material.dart';

import '../theme/app_colors.dart';

/// Renderiza una contraseña o secreto seleccionable diferenciando visualmente
/// letras, dígitos y símbolos con tipografía monoespaciada tabular para
/// distinguir fácilmente caracteres similares (`0/O`, `1/l/I`).
class ColoredSecretText extends StatelessWidget {
  final String text;
  final double fontSize;
  final double letterSpacing;
  final double? height;
  final TextAlign? textAlign;

  const ColoredSecretText(
    this.text, {
    super.key,
    this.fontSize = 15.5,
    this.letterSpacing = 0.5,
    this.height,
    this.textAlign,
  });

  static final RegExp _digitRegExp = RegExp(r'[0-9]');
  static final RegExp _letterRegExp = RegExp(r'[A-Za-zÁÉÍÓÚÜÑáéíóúüñ]');

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final baseStyle = context.monoTextStyle(
      fontSize: fontSize,
      letterSpacing: letterSpacing,
      height: height,
      color: colors.syntaxLetter,
    );

    if (text.isEmpty) {
      return SelectableText('', style: baseStyle, textAlign: textAlign);
    }

    final spans = <TextSpan>[];
    final buffer = StringBuffer();
    Color? currentColor;

    Color colorForChar(String ch) {
      if (_digitRegExp.hasMatch(ch)) return colors.syntaxDigit;
      if (_letterRegExp.hasMatch(ch)) return colors.syntaxLetter;
      return colors.syntaxSymbol;
    }

    void flush() {
      if (buffer.isEmpty) return;
      spans.add(
        TextSpan(
          text: buffer.toString(),
          style: TextStyle(color: currentColor),
        ),
      );
      buffer.clear();
    }

    for (final rune in text.runes) {
      final ch = String.fromCharCode(rune);
      final nextColor = colorForChar(ch);
      if (currentColor != null && nextColor != currentColor) {
        flush();
      }
      currentColor = nextColor;
      buffer.write(ch);
    }
    flush();

    return SelectableText.rich(
      TextSpan(style: baseStyle, children: spans),
      textAlign: textAlign,
    );
  }
}
