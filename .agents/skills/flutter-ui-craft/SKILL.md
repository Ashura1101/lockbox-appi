---
name: flutter-ui-craft
description: >-
  Guía de diseño UI/UX y artesanía visual para aplicaciones Flutter Material 3
  de alta calidad. Úsalo al diseñar, auditar o refinar temas, tipografía,
  jerarquía visual, componentes reutilizables, layouts responsivos y
  microinteracciones en Flutter.
---

# Flutter UI Craft — Principios de diseño de alto nivel

## 1. Dirección estética con intención
- Define una identidad clara (paleta, atmósfera, radios, peso tipográfico y densidad) antes de escribir widgets.
- Evita clichés genéricos: fondos azul-negro estándar con acento violeta plano o tarjetas idénticas saturadas de bordes gruesos.
- En modo oscuro usa **profundidad tonal** (superficies escalonadas con bordes de `0.8–1.0px` sutiles) y evita sombras pesadas; en modo claro usa **superficies limpias y elevación atmosférica suave**.

## 2. Sistema de diseño centralizado (cero estilos inline)
- Todos los colores deben vivir en `ColorScheme` y un `ThemeExtension` semántico (nunca `Colors.red`, `Colors.white` o `Color(0xFF...)` dispersos en pantallas).
- Toda la jerarquía tipográfica debe resolverse desde `Theme.of(context).textTheme` y helpers centralizados del tema (nunca repetir `TextStyle(fontSize: 13.5)` a mano).
- Centraliza radios, espaciados, duraciones de animación y breakpoints en tokens (`AppSpacing`, `AppRadius`, `AppMotion`, `AppBreakpoints`).

## 3. Tipografía offline-first y legibilidad técnica
- En apps de seguridad o uso offline, empaqueta archivos `.ttf` estáticos en `assets/fonts/` (cero descargas en runtime).
- Usa una fuente sans geométrica limpia para interfaz (`Manrope`) y una monoespaciada nítida (`JetBrainsMono`) con `FontFeature.tabularFigures()` para contraseñas, claves hexadecimales, contadores y bits de entropía.
- En secretos visibles, aplica resaltado cromático por tipo de carácter (letras, dígitos y símbolos) para distinguir `0/O` y `1/l/I` al escribir a mano.

## 4. Jerarquía, densidad y layouts adaptativos
- Elimina duplicaciones de información y botones repetidos en la misma vista.
- Protege las acciones destructivas (como eliminar credenciales) fuera de las filas principales mediante menús contextuales o vistas de detalle.
- Agrupa acciones secundarias heterogéneas en hojas modales (`ModalBottomSheet`) organizadas por secciones en lugar de menús desplegables largos.
- Adapta las pantallas a `LayoutBuilder`: lista vertical en móvil (`< 600px`), rejilla equilibrada con ancho máximo contenido en tablet/escritorio (`>= 600px`).

## 5. Accesibilidad, microinteracciones y verificación
- Mantén contraste WCAG AA (`>= 4.5:1`), objetivos táctiles mínimos de `48x48 dp` y etiquetas `Semantics` claras.
- Añade transiciones con propósito (`Hero` compartido en avatares, `AnimatedSwitcher` suave, feedback háptico discreto al copiar).
- Verifica siempre bajo estrés compacto (`320x568`, teclado visible, `TextScaler 1.3`) y en pantallas amplias (`1024x768`) en ambos temas (oscuro y claro).
