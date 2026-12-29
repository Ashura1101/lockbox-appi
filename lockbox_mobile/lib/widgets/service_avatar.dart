import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_tokens.dart';

/// Metadatos visuales resueltos 100% localmente para un servicio o categoría
/// (nunca realiza peticiones de red ni descarga favicons externos).
@immutable
class ServiceVisualStyle {
  final IconData? icon;
  final String? monogram;
  final Color accentColor;
  final Color containerColor;

  const ServiceVisualStyle({
    this.icon,
    this.monogram,
    required this.accentColor,
    required this.containerColor,
  });
}

/// Resuelve localmente el icono y color apropiado a partir de [sitioWeb] y
/// [categoria], armonizado con la paleta Nordic Air.
ServiceVisualStyle resolveServiceVisualStyle({
  required String sitioWeb,
  String? categoria,
  required bool isDark,
}) {
  final site = sitioWeb.trim().toLowerCase();
  final cat = (categoria ?? '').trim().toLowerCase();

  Color tint(Color darkColor, Color lightColor) =>
      isDark ? darkColor : lightColor;
  Color bg(Color darkBg, Color lightBg) => isDark ? darkBg : lightBg;

  ServiceVisualStyle match(
    IconData icon,
    Color darkFg,
    Color lightFg,
    Color darkBg,
    Color lightBg,
  ) {
    return ServiceVisualStyle(
      icon: icon,
      accentColor: tint(darkFg, lightFg),
      containerColor: bg(darkBg, lightBg),
    );
  }

  // 1. Servicios populares detectados localmente (cero fugas de privacidad).
  if (site.contains('gmail') ||
      site.contains('google') ||
      site.contains('youtube')) {
    return match(
      Icons.mail_rounded,
      const Color(0xFFFDA4AF),
      const Color(0xFFBE123C),
      const Color(0xFF2D1821),
      const Color(0xFFFFE4E6),
    );
  }
  if (site.contains('github') ||
      site.contains('gitlab') ||
      site.contains('bitbucket')) {
    return match(
      Icons.code_rounded,
      const Color(0xFFE2E8F0),
      const Color(0xFF1E293B),
      const Color(0xFF1D2836),
      const Color(0xFFE2E8F0),
    );
  }
  if (site.contains('outlook') ||
      site.contains('hotmail') ||
      site.contains('microsoft') ||
      site.contains('office') ||
      site.contains('live.com')) {
    return match(
      Icons.mark_email_read_rounded,
      const Color(0xFF38BDF8),
      const Color(0xFF026AA2),
      const Color(0xFF122B3F),
      const Color(0xFFE0F2FE),
    );
  }
  if (site.contains('apple') || site.contains('icloud')) {
    return match(
      Icons.phone_iphone_rounded,
      const Color(0xFFCBD5E1),
      const Color(0xFF334155),
      const Color(0xFF1B2633),
      const Color(0xFFEEF2F6),
    );
  }
  if (site.contains('amazon') || site.contains('aws')) {
    return match(
      Icons.shopping_cart_rounded,
      const Color(0xFFFBBF24),
      const Color(0xFFB45309),
      const Color(0xFF2F2413),
      const Color(0xFFFEF3C7),
    );
  }
  if (site.contains('netflix') ||
      site.contains('disney') ||
      site.contains('hbo') ||
      site.contains('prime') ||
      site.contains('max.com')) {
    return match(
      Icons.movie_rounded,
      const Color(0xFFFB7185),
      const Color(0xFFBE123C),
      const Color(0xFF311822),
      const Color(0xFFFFE4E6),
    );
  }
  if (site.contains('spotify') || site.contains('music')) {
    return match(
      Icons.music_note_rounded,
      const Color(0xFF2DD4BF),
      const Color(0xFF0F766E),
      const Color(0xFF102D2D),
      const Color(0xFFCCFBF1),
    );
  }
  if (site.contains('instagram') ||
      site.contains('facebook') ||
      site.contains('whatsapp') ||
      site.contains('meta') ||
      site.contains('tiktok')) {
    return match(
      Icons.forum_rounded,
      const Color(0xFFF472B6),
      const Color(0xFFBE185D),
      const Color(0xFF2E182B),
      const Color(0xFFFCE7F3),
    );
  }
  if (site.contains('twitter') ||
      site == 'x.com' ||
      site.endsWith('.x.com') ||
      site.contains('discord') ||
      site.contains('slack') ||
      site.contains('telegram')) {
    return match(
      Icons.chat_bubble_outline_rounded,
      const Color(0xFF7DD3FC),
      const Color(0xFF0369A1),
      const Color(0xFF142A3D),
      const Color(0xFFE0F2FE),
    );
  }
  if (site.contains('paypal') ||
      site.contains('stripe') ||
      site.contains('binance') ||
      site.contains('coinbase') ||
      site.contains('wise') ||
      site.contains('zelle')) {
    return match(
      Icons.account_balance_wallet_rounded,
      const Color(0xFF38BDF8),
      const Color(0xFF0284C7),
      const Color(0xFF122C40),
      const Color(0xFFE0F2FE),
    );
  }
  if (site.contains('banco') ||
      site.contains('bank') ||
      site.contains('bbva') ||
      site.contains('santander') ||
      site.contains('bancolombia') ||
      site.contains('mercantil') ||
      site.contains('bdv') ||
      site.contains('banesco') ||
      site.contains('provincial')) {
    return match(
      Icons.account_balance_rounded,
      const Color(0xFF2DD4BF),
      const Color(0xFF0F766E),
      const Color(0xFF102E2C),
      const Color(0xFFCCFBF1),
    );
  }
  if (site.contains('steam') ||
      site.contains('playstation') ||
      site.contains('xbox') ||
      site.contains('epic') ||
      site.contains('riot') ||
      site.contains('nintendo')) {
    return match(
      Icons.sports_esports_rounded,
      const Color(0xFF818CF8),
      const Color(0xFF4338CA),
      const Color(0xFF1C2342),
      const Color(0xFFE0E7FF),
    );
  }
  if (site.contains('proxmox') ||
      site.contains('cloudflare') ||
      site.contains('digitalocean') ||
      site.contains('ssh') ||
      site.contains('nas') ||
      site.contains('server') ||
      site.contains('router')) {
    return match(
      Icons.dns_rounded,
      const Color(0xFF2DD4BF),
      const Color(0xFF0F766E),
      const Color(0xFF102D2E),
      const Color(0xFFCCFBF1),
    );
  }

  // 2. Fallback por categoría conocida.
  if (cat.contains('banco') ||
      cat.contains('finanza') ||
      cat.contains('pago')) {
    return match(
      Icons.account_balance_rounded,
      const Color(0xFF2DD4BF),
      const Color(0xFF0F766E),
      const Color(0xFF102E2C),
      const Color(0xFFCCFBF1),
    );
  }
  if (cat.contains('correo') ||
      cat.contains('email') ||
      cat.contains('mail')) {
    return match(
      Icons.alternate_email_rounded,
      const Color(0xFF38BDF8),
      const Color(0xFF026AA2),
      const Color(0xFF122B3F),
      const Color(0xFFE0F2FE),
    );
  }
  if (cat.contains('social') || cat.contains('red')) {
    return match(
      Icons.public_rounded,
      const Color(0xFFF472B6),
      const Color(0xFFBE185D),
      const Color(0xFF2E182B),
      const Color(0xFFFCE7F3),
    );
  }
  if (cat.contains('trabajo') ||
      cat.contains('oficina') ||
      cat.contains('servidor')) {
    return match(
      Icons.work_outline_rounded,
      const Color(0xFF2DD4BF),
      const Color(0xFF0F766E),
      const Color(0xFF102D2E),
      const Color(0xFFCCFBF1),
    );
  }
  if (cat.contains('juego') || cat.contains('entreten')) {
    return match(
      Icons.sports_esports_rounded,
      const Color(0xFF818CF8),
      const Color(0xFF4338CA),
      const Color(0xFF1C2342),
      const Color(0xFFE0E7FF),
    );
  }
  if (cat.contains('compra') || cat.contains('tienda')) {
    return match(
      Icons.shopping_bag_outlined,
      const Color(0xFFFBBF24),
      const Color(0xFFB45309),
      const Color(0xFF2F2413),
      const Color(0xFFFEF3C7),
    );
  }

  // 3. Monograma determinista para servicios personalizados.
  final cleaned = site
      .replaceAll(RegExp(r'^https?://'), '')
      .replaceAll(RegExp(r'^www\.'), '')
      .trim();
  if (cleaned.isEmpty) {
    return ServiceVisualStyle(
      icon: Icons.language_rounded,
      accentColor: isDark
          ? LockboxColors.dark.brandPrimary
          : LockboxColors.light.brandPrimary,
      containerColor: isDark
          ? LockboxColors.dark.brandContainer
          : LockboxColors.light.brandContainer,
    );
  }

  final words =
      cleaned.split(RegExp(r'[\s.\-_/]+')).where((w) => w.isNotEmpty).toList();
  final monogram =
      words.length >= 2 && words[0].isNotEmpty && words[1].isNotEmpty
          ? '${words[0][0]}${words[1][0]}'.toUpperCase()
          : cleaned.substring(0, cleaned.length >= 2 ? 2 : 1).toUpperCase();

  final palette = isDark
      ? const [
          (Color(0xFF38BDF8), Color(0xFF122B3F)),
          (Color(0xFF2DD4BF), Color(0xFF102D2E)),
          (Color(0xFF7DD3FC), Color(0xFF15293B)),
          (Color(0xFFFBBF24), Color(0xFF2F2413)),
          (Color(0xFFF472B6), Color(0xFF2E182B)),
          (Color(0xFF818CF8), Color(0xFF1C2342)),
          (Color(0xFFFB923C), Color(0xFF332016)),
          (Color(0xFF34D399), Color(0xFF102E24)),
        ]
      : const [
          (Color(0xFF026AA2), Color(0xFFE0F2FE)),
          (Color(0xFF0F766E), Color(0xFFCCFBF1)),
          (Color(0xFF0369A1), Color(0xFFE0F2FE)),
          (Color(0xFFB45309), Color(0xFFFEF3C7)),
          (Color(0xFFBE185D), Color(0xFFFCE7F3)),
          (Color(0xFF4338CA), Color(0xFFE0E7FF)),
          (Color(0xFFC2410C), Color(0xFFFFEDD5)),
          (Color(0xFF047857), Color(0xFFD1FAE5)),
        ];

  var hash = 0;
  for (final code in cleaned.codeUnits) {
    hash = (hash * 31 + code) & 0x7FFFFFFF;
  }
  final chosen = palette[hash % palette.length];
  return ServiceVisualStyle(
    monogram: monogram,
    accentColor: chosen.$1,
    containerColor: chosen.$2,
  );
}

/// Avatar visual 100% local para identificar rápidamente servicios y categorías,
/// con soporte opcional de transición [Hero].
class ServiceAvatar extends StatelessWidget {
  final String sitioWeb;
  final String? categoria;
  final double size;
  final String? heroTag;
  final bool animate;

  const ServiceAvatar({
    super.key,
    required this.sitioWeb,
    this.categoria,
    this.size = 44,
    this.heroTag,
    this.animate = false,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.lockboxColors;
    final style = resolveServiceVisualStyle(
      sitioWeb: sitioWeb,
      categoria: categoria,
      isDark: context.isDarkTheme,
    );
    final isEmpty = sitioWeb.trim().isEmpty;
    final fg = isEmpty ? colors.brandPrimary : style.accentColor;
    final bg = isEmpty ? colors.brandContainer : style.containerColor;
    final radius = BorderRadius.circular(size * 0.34);

    final decoration = BoxDecoration(
      color: bg,
      borderRadius: radius,
      border: Border.all(
        color: fg.withValues(alpha: context.isDarkTheme ? 0.22 : 0.16),
      ),
    );

    final innerContent = style.icon != null
        ? Icon(
            style.icon,
            color: fg,
            size: size * 0.48,
          )
        : Text(
            style.monogram ?? '?',
            style: TextStyle(
              fontFamily: AppTypography.sansFamily,
              color: fg,
              fontSize: size * 0.35,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
            ),
          );

    final avatar = Semantics(
      label: isEmpty ? 'Icono de servicio' : 'Icono de $sitioWeb',
      excludeSemantics: true,
      child: animate
          ? AnimatedContainer(
              duration: AppMotion.fast,
              width: size,
              height: size,
              decoration: decoration,
              alignment: Alignment.center,
              child: innerContent,
            )
          : Container(
              width: size,
              height: size,
              decoration: decoration,
              alignment: Alignment.center,
              child: innerContent,
            ),
    );

    if (heroTag == null || heroTag!.isEmpty) {
      return avatar;
    }
    return Hero(tag: heroTag!, child: avatar);
  }
}
