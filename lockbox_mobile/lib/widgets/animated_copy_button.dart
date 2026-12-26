import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_colors.dart';
import '../theme/app_tokens.dart';

/// Botón de copiado con feedback háptico y transición animada `copy → check`.
class AnimatedCopyIconButton extends StatefulWidget {
  final VoidCallback onCopy;
  final String tooltip;
  final Color? color;
  final double iconSize;

  const AnimatedCopyIconButton({
    super.key,
    required this.onCopy,
    this.tooltip = 'Copiar',
    this.color,
    this.iconSize = 20,
  });

  @override
  State<AnimatedCopyIconButton> createState() => _AnimatedCopyIconButtonState();
}

class _AnimatedCopyIconButtonState extends State<AnimatedCopyIconButton> {
  bool _copied = false;
  Timer? _resetTimer;

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  void _handlePressed() {
    HapticFeedback.selectionClick();
    widget.onCopy();
    _resetTimer?.cancel();
    setState(() => _copied = true);
    _resetTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final activeColor =
        _copied ? colors.success : (widget.color ?? colors.textSecondary);

    return IconButton(
      tooltip: widget.tooltip,
      onPressed: _handlePressed,
      style: IconButton.styleFrom(
        backgroundColor: _copied
            ? colors.successContainer.withValues(alpha: 0.7)
            : Colors.transparent,
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.smAll),
      ),
      constraints: const BoxConstraints(
        minWidth: AppSizes.minTouchTarget,
        minHeight: AppSizes.minTouchTarget,
      ),
      icon: AnimatedSwitcher(
        duration: AppMotion.fast,
        switchInCurve: AppMotion.spring,
        transitionBuilder: (child, anim) => ScaleTransition(
          scale: anim,
          child: FadeTransition(opacity: anim, child: child),
        ),
        child: Icon(
          _copied ? Icons.check_rounded : Icons.copy_rounded,
          key: ValueKey(_copied),
          size: widget.iconSize,
          color: activeColor,
        ),
      ),
    );
  }
}
