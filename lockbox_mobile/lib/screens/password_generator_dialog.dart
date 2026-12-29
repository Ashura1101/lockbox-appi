import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/passphrase_generator.dart';
import '../services/wordlists/wordlist_registry.dart';
import '../services/wordlists/wordlist_theme.dart';
import '../theme/app_colors.dart';
import '../theme/app_tokens.dart';
import '../widgets/colored_secret_text.dart';
import '../widgets/entropy_strength_indicator.dart';
import '../widgets/password_strength.dart';

/// Muestra un diálogo del generador avanzado de contraseñas y retorna la
/// clave elegida por el usuario, o `null` si cancela.
Future<String?> showPasswordGeneratorDialog(BuildContext context) {
  return showDialog<String>(
    context: context,
    builder: (_) => const PasswordGeneratorDialog(),
  );
}

enum _GeneratorMode { random, passphrase }

/// Diálogo interactivo para generar contraseñas aleatorias o frases temáticas
/// seguras de forma configurable.
class PasswordGeneratorDialog extends StatefulWidget {
  const PasswordGeneratorDialog({super.key});

  @override
  State<PasswordGeneratorDialog> createState() =>
      _PasswordGeneratorDialogState();
}

class _PasswordGeneratorDialogState extends State<PasswordGeneratorDialog> {
  static const String _upper = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
  static const String _lower = 'abcdefghijklmnopqrstuvwxyz';
  static const String _digits = '0123456789';
  static const String _symbols = '!@#\$%^&*';

  final _random = Random.secure();
  _GeneratorMode _mode = _GeneratorMode.random;

  // Estado del modo Aleatoria (conservado sin cambios funcionales).
  double _length = 16;
  bool _useUpper = true;
  bool _useLower = true;
  bool _useDigits = true;
  bool _useSymbols = true;
  late String _password;

  // Estado del modo Frase temática.
  final PassphraseGenerator _passphraseGenerator = PassphraseGenerator();
  final TextEditingController _customWordController = TextEditingController();
  PassphraseOptions _passphraseOptions = PassphraseOptions.defaults();
  late PassphraseResult _passphraseResult;
  String? _customWordError;

  @override
  void initState() {
    super.initState();
    _password = _generate();
    _passphraseResult = _passphraseGenerator.generate(_passphraseOptions);
  }

  @override
  void dispose() {
    _customWordController.dispose();
    super.dispose();
  }

  String get _charset {
    final buffer = StringBuffer();
    if (_useLower) buffer.write(_lower);
    if (_useUpper) buffer.write(_upper);
    if (_useDigits) buffer.write(_digits);
    if (_useSymbols) buffer.write(_symbols);
    return buffer.toString();
  }

  String _generate() {
    final chars = _charset;
    if (chars.isEmpty) return '';
    final buffer = StringBuffer();
    for (var i = 0; i < _length.round(); i++) {
      buffer.write(chars[_random.nextInt(chars.length)]);
    }
    return buffer.toString();
  }

  void _refresh() {
    HapticFeedback.selectionClick();
    setState(() => _password = _generate());
  }

  void _updatePassphraseOptions(
    PassphraseOptions nextOptions, {
    bool haptic = true,
  }) {
    if (haptic) {
      HapticFeedback.selectionClick();
    }
    setState(() {
      _passphraseOptions = nextOptions;
      _passphraseResult = _passphraseGenerator.generate(nextOptions);
    });
  }

  void _refreshPassphrase() {
    if (_customWordError != null) return;
    HapticFeedback.selectionClick();
    setState(() {
      _passphraseResult = _passphraseGenerator.generate(_passphraseOptions);
    });
  }

  void _addWordToPassphrase() {
    if (_passphraseOptions.wordCount >= PassphraseGenerator.maxWordCount) {
      return;
    }
    final nextCount = _passphraseOptions.wordCount + 1;
    _updatePassphraseOptions(
      _passphraseOptions.copyWith(wordCount: nextCount),
    );
  }

  void _onCustomWordChanged(String value) {
    final error = PassphraseGenerator.validateCustomWord(value);
    if (error != null) {
      setState(() => _customWordError = error);
      return;
    }
    final nextOptions = value.isEmpty
        ? _passphraseOptions.copyWith(clearCustomWord: true)
        : _passphraseOptions.copyWith(customWord: value);
    setState(() {
      _customWordError = null;
      _passphraseOptions = nextOptions;
      _passphraseResult = _passphraseGenerator.generate(nextOptions);
    });
  }

  void _clearCustomWord() {
    _customWordController.clear();
    _onCustomWordChanged('');
  }

  IconData _themeIcon(WordlistTheme theme) {
    return switch (theme.icon) {
      'mix' => Icons.shuffle_rounded,
      'anime' => Icons.auto_awesome_rounded,
      'food' => Icons.restaurant_rounded,
      'animals' => Icons.pets_rounded,
      'videogames' => Icons.sports_esports_rounded,
      'countries' => Icons.public_rounded,
      _ => Icons.label_outline_rounded,
    };
  }

  String _separatorChipLabel(PassphraseSeparator separator) {
    return switch (separator) {
      PassphraseSeparator.hyphen => '-',
      PassphraseSeparator.underscore => '_',
      PassphraseSeparator.dot => '.',
      PassphraseSeparator.space => 'Espacio',
      PassphraseSeparator.random => 'Aleatorio',
    };
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isWide = screenWidth >= 600;
    final hasRandomSelection = _charset.isNotEmpty;
    final canUseResult = _mode == _GeneratorMode.random
        ? hasRandomSelection
        : _customWordError == null;

    return AlertDialog(
      scrollable: true,
      insetPadding: isWide
          ? const EdgeInsets.symmetric(horizontal: 40, vertical: 24)
          : const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      actionsOverflowAlignment: OverflowBarAlignment.end,
      actionsOverflowButtonSpacing: AppSpacing.xs,
      title: Row(
        children: [
          Icon(Icons.auto_awesome_rounded, color: colors.brandPrimary, size: 22),
          const SizedBox(width: AppSpacing.xs),
          const Expanded(child: Text('Generador de contraseñas')),
        ],
      ),
      content: SizedBox(
        width: isWide ? 480 : double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<_GeneratorMode>(
                showSelectedIcon: false,
                style: const ButtonStyle(
                  padding: WidgetStatePropertyAll(
                    EdgeInsets.symmetric(horizontal: AppSpacing.xs),
                  ),
                  minimumSize: WidgetStatePropertyAll(Size(0, 36)),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                  shape: WidgetStatePropertyAll(
                    RoundedRectangleBorder(borderRadius: AppRadius.mdAll),
                  ),
                ),
                segments: const [
                  ButtonSegment<_GeneratorMode>(
                    value: _GeneratorMode.random,
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text('Aleatoria'),
                    ),
                  ),
                  ButtonSegment<_GeneratorMode>(
                    value: _GeneratorMode.passphrase,
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text('Frase temática'),
                    ),
                  ),
                ],
                selected: {_mode},
                onSelectionChanged: (selection) {
                  HapticFeedback.selectionClick();
                  setState(() => _mode = selection.first);
                },
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            if (_mode == _GeneratorMode.random)
              _buildRandomModeContent(colors, hasRandomSelection)
            else
              _buildPassphraseModeContent(colors),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: canUseResult
              ? () => Navigator.pop(
                    context,
                    _mode == _GeneratorMode.random
                        ? _password
                        : _passphraseResult.passphrase,
                  )
              : null,
          child: const Text('Usar esta contraseña'),
        ),
      ],
    );
  }

  Widget _buildRandomModeContent(
    LockboxColors colors,
    bool hasSelection,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.sm + 2,
            AppSpacing.sm,
            AppSpacing.xxs,
            AppSpacing.sm,
          ),
          decoration: BoxDecoration(
            color: colors.monoSurface,
            borderRadius: AppRadius.mdAll,
            border: Border.all(
              color: hasSelection
                  ? colors.brandPrimary.withValues(alpha: 0.35)
                  : colors.borderSubtle,
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: hasSelection
                    ? ColoredSecretText(
                        _password,
                        fontSize: 15.5,
                        letterSpacing: 0.6,
                      )
                    : SelectableText(
                        'Selecciona al menos un grupo',
                        style: context.monoTextStyle(
                          fontSize: 14.5,
                          letterSpacing: 0.2,
                          color: colors.textTertiary,
                        ),
                      ),
              ),
              IconButton(
                tooltip: 'Regenerar',
                icon: Icon(
                  Icons.refresh_rounded,
                  color:
                      hasSelection ? colors.brandPrimary : colors.textTertiary,
                ),
                onPressed: hasSelection ? _refresh : null,
              ),
            ],
          ),
        ),
        PasswordStrengthIndicator(password: _password),
        const SizedBox(height: AppSpacing.xs),
        _buildSliderField(
          colors: colors,
          label: 'Longitud:',
          value: _length,
          min: 8,
          max: 64,
          divisions: 56,
          displayValue: _length.round().toString(),
          onChanged: (value) {
            setState(() {
              _length = value;
              _password = _generate();
            });
          },
        ),
        const SizedBox(height: AppSpacing.xs),
        Material(
          color: colors.surfaceSubtle,
          shape: RoundedRectangleBorder(
            borderRadius: AppRadius.mdAll,
            side: BorderSide(color: colors.borderSubtle),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              SwitchListTile(
                dense: true,
                visualDensity: VisualDensity.compact,
                title: const Text('Mayúsculas (A-Z)'),
                value: _useUpper,
                onChanged: (value) {
                  setState(() => _useUpper = value);
                  _refresh();
                },
              ),
              const Divider(height: 1),
              SwitchListTile(
                dense: true,
                visualDensity: VisualDensity.compact,
                title: const Text('Minúsculas (a-z)'),
                value: _useLower,
                onChanged: (value) {
                  setState(() => _useLower = value);
                  _refresh();
                },
              ),
              const Divider(height: 1),
              SwitchListTile(
                dense: true,
                visualDensity: VisualDensity.compact,
                title: const Text('Números (0-9)'),
                value: _useDigits,
                onChanged: (value) {
                  setState(() => _useDigits = value);
                  _refresh();
                },
              ),
              const Divider(height: 1),
              SwitchListTile(
                dense: true,
                visualDensity: VisualDensity.compact,
                title: const Text('Símbolos (!@#\$%^&*)'),
                value: _useSymbols,
                onChanged: (value) {
                  setState(() => _useSymbols = value);
                  _refresh();
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildPassphraseModeContent(LockboxColors colors) {
    final textTheme = Theme.of(context).textTheme;
    final canRefresh = _customWordError == null;
    final canAddWord =
        _passphraseOptions.wordCount < PassphraseGenerator.maxWordCount;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.sm + 2,
            AppSpacing.sm,
            AppSpacing.xxs,
            AppSpacing.sm,
          ),
          decoration: BoxDecoration(
            color: colors.monoSurface,
            borderRadius: AppRadius.mdAll,
            border: Border.all(
              color: canRefresh
                  ? colors.brandPrimary.withValues(alpha: 0.35)
                  : colors.danger.withValues(alpha: 0.5),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: ColoredSecretText(
                  _passphraseResult.passphrase,
                  fontSize: 15,
                  letterSpacing: 0.35,
                ),
              ),
              IconButton(
                tooltip: 'Regenerar frase',
                icon: Icon(
                  Icons.refresh_rounded,
                  color: canRefresh ? colors.brandPrimary : colors.textTertiary,
                ),
                onPressed: canRefresh ? _refreshPassphrase : null,
              ),
            ],
          ),
        ),
        EntropyStrengthIndicator(
          entropyBits: _passphraseResult.entropyBits,
          canAddWord: canAddWord,
          onAddWord: _addWordToPassphrase,
        ),
        const SizedBox(height: AppSpacing.md),
        Text('Tema', style: textTheme.labelMedium),
        const SizedBox(height: AppSpacing.xs),
        Wrap(
          spacing: AppSpacing.xs,
          runSpacing: AppSpacing.xs,
          children: WordlistRegistry.allThemes.map((theme) {
            final isSelected = theme.id == _passphraseOptions.theme.id;
            return ChoiceChip(
              avatar: Icon(
                _themeIcon(theme),
                size: 16,
                color:
                    isSelected ? colors.onBrandContainer : colors.textSecondary,
              ),
              label: Text(theme.label),
              selected: isSelected,
              showCheckmark: false,
              onSelected: (_) {
                if (_customWordError != null) return;
                _updatePassphraseOptions(
                  _passphraseOptions.copyWith(theme: theme),
                );
              },
            );
          }).toList(),
        ),
        const SizedBox(height: 6),
        Text(
          '${_passphraseOptions.theme.words.length} palabras en la lista',
          style: textTheme.bodySmall?.copyWith(
            color: colors.textTertiary,
            fontSize: 11.5,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        _buildSliderField(
          colors: colors,
          label: 'Palabras:',
          value: _passphraseOptions.wordCount.toDouble(),
          min: PassphraseGenerator.minWordCount.toDouble(),
          max: PassphraseGenerator.maxWordCount.toDouble(),
          divisions: PassphraseGenerator.maxWordCount -
              PassphraseGenerator.minWordCount,
          displayValue: _passphraseOptions.wordCount.toString(),
          onChanged: _customWordError != null
              ? null
              : (value) {
                  _updatePassphraseOptions(
                    _passphraseOptions.copyWith(wordCount: value.round()),
                    haptic: false,
                  );
                },
        ),
        const SizedBox(height: AppSpacing.xs),
        Text('Separador', style: textTheme.labelMedium),
        const SizedBox(height: AppSpacing.xs),
        Wrap(
          spacing: AppSpacing.xs,
          runSpacing: AppSpacing.xs,
          children: PassphraseSeparator.values.map((sep) {
            final isSelected = sep == _passphraseOptions.separator;
            return ChoiceChip(
              label: Text(_separatorChipLabel(sep)),
              selected: isSelected,
              showCheckmark: false,
              onSelected: (_) {
                if (_customWordError != null) return;
                _updatePassphraseOptions(
                  _passphraseOptions.copyWith(separator: sep),
                );
              },
            );
          }).toList(),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text('Mayúsculas', style: textTheme.labelMedium),
        const SizedBox(height: AppSpacing.xs),
        Wrap(
          spacing: AppSpacing.xs,
          runSpacing: AppSpacing.xs,
          children: PassphraseCapitalization.values.map((cap) {
            final isSelected = cap == _passphraseOptions.capitalization;
            return ChoiceChip(
              label: Text(cap.label),
              selected: isSelected,
              showCheckmark: false,
              onSelected: (_) {
                if (_customWordError != null) return;
                _updatePassphraseOptions(
                  _passphraseOptions.copyWith(capitalization: cap),
                );
              },
            );
          }).toList(),
        ),
        const SizedBox(height: AppSpacing.sm),
        Material(
          color: colors.surfaceSubtle,
          shape: RoundedRectangleBorder(
            borderRadius: AppRadius.mdAll,
            side: BorderSide(color: colors.borderSubtle),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              SwitchListTile(
                dense: true,
                visualDensity: VisualDensity.compact,
                title: const Text('Añadir número (00-99)'),
                value: _passphraseOptions.includeNumber,
                onChanged: _customWordError != null
                    ? null
                    : (value) {
                        _updatePassphraseOptions(
                          _passphraseOptions.copyWith(includeNumber: value),
                        );
                      },
              ),
              const Divider(height: 1),
              SwitchListTile(
                dense: true,
                visualDensity: VisualDensity.compact,
                title: const Text('Añadir símbolo (!@#\$%^&*)'),
                value: _passphraseOptions.includeSymbol,
                onChanged: _customWordError != null
                    ? null
                    : (value) {
                        _updatePassphraseOptions(
                          _passphraseOptions.copyWith(includeSymbol: value),
                        );
                      },
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        TextField(
          controller: _customWordController,
          textInputAction: TextInputAction.done,
          onChanged: _onCustomWordChanged,
          decoration: InputDecoration(
            labelText: 'Palabra propia (opcional)',
            hintText: 'Ej. naruto o tu mascota',
            helperText:
                'Tu palabra te ayuda a recordarla, la seguridad la aportan las palabras aleatorias',
            helperMaxLines: 3,
            errorText: _customWordError,
            suffixIcon: _customWordController.text.isNotEmpty
                ? IconButton(
                    tooltip: 'Limpiar palabra propia',
                    icon: const Icon(Icons.close_rounded),
                    onPressed: _clearCustomWord,
                  )
                : null,
          ),
        ),
      ],
    );
  }

  Widget _buildSliderField({
    required LockboxColors colors,
    required String label,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required String displayValue,
    required ValueChanged<double>? onChanged,
  }) {
    final textTheme = Theme.of(context).textTheme;
    final labelWidget = Text(
      label,
      style: textTheme.labelMedium?.copyWith(fontSize: 13.5),
    );
    final badge = Container(
      width: 40,
      padding: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: colors.brandContainer,
        borderRadius: AppRadius.smAll,
      ),
      child: Text(
        displayValue,
        textAlign: TextAlign.center,
        style: textTheme.labelLarge?.copyWith(
          color: colors.onBrandContainer,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
    final slider = Slider(
      value: value,
      min: min,
      max: max,
      divisions: divisions,
      label: displayValue,
      onChanged: onChanged,
    );

    final isCompactWidth = MediaQuery.sizeOf(context).width < 380;
    if (isCompactWidth) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(child: labelWidget),
              const SizedBox(width: AppSpacing.xs),
              badge,
            ],
          ),
          slider,
        ],
      );
    }
    return Row(
      children: [
        labelWidget,
        const SizedBox(width: AppSpacing.xs),
        Expanded(child: slider),
        badge,
      ],
    );
  }
}
