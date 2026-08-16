import 'package:flutter/material.dart';

/// The window's visual language.
///
/// Kept in one place so a spacing or a colour is changed once rather than
/// hunted through the widgets. The palette is deliberately quiet: this is a
/// tool looked at for an hour at a time, and the only things that should
/// catch the eye are the state of a video and the button that acts on it.
abstract final class Ui {
  /// One spacing scale, so gaps relate to each other instead of being picked
  /// per widget.
  static const gapXs = 4.0;
  static const gapS = 8.0;
  static const gapM = 14.0;
  static const gapL = 22.0;
  static const gapXl = 32.0;

  static const radius = 10.0;

  /// Below this the window stops being two columns.
  static const narrowWindow = 900.0;

  /// Below this the stage buttons lose their labels.
  static const tightBar = 720.0;

  static ThemeData dark() {
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF5B78F0),
      brightness: Brightness.dark,
      surface: const Color(0xFF14161C),
    );

    return _base(scheme);
  }

  static ThemeData light() {
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF3B5BDB),
      brightness: Brightness.light,
    );

    return _base(scheme);
  }

  static ThemeData _base(ColorScheme scheme) {
    final text = _textTheme(scheme);

    return ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      fontFamily: 'Inter',
      textTheme: text,
      scaffoldBackgroundColor: scheme.surface,
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant.withValues(alpha: 0.5),
        space: 1,
        thickness: 1,
      ),
      chipTheme: ChipThemeData(
        side: BorderSide(color: scheme.outlineVariant),
        labelStyle: text.labelSmall,
        padding: const EdgeInsets.symmetric(horizontal: gapS),
      ),
      inputDecorationTheme: InputDecorationTheme(
        isDense: true,
        filled: true,
        fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radius),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radius),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: gapM, vertical: gapM),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radius),
          ),
          textStyle: text.labelLarge,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: gapM, vertical: gapM),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radius),
          ),
          textStyle: text.labelLarge,
        ),
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 400),
        textStyle: text.bodySmall?.copyWith(color: scheme.onInverseSurface),
      ),
    );
  }

  /// A type scale rather than sizes chosen per widget.
  ///
  /// Line heights are generous: the panel holds narration and descriptions
  /// that are read, not scanned.
  static TextTheme _textTheme(ColorScheme scheme) => TextTheme(
        headlineSmall: const TextStyle(
          fontSize: 22,
          height: 1.25,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.3,
        ),
        titleLarge: const TextStyle(
          fontSize: 18,
          height: 1.3,
          fontWeight: FontWeight.w600,
        ),
        titleSmall: const TextStyle(
          fontSize: 13,
          height: 1.3,
          fontWeight: FontWeight.w600,
        ),
        bodyMedium: const TextStyle(fontSize: 13.5, height: 1.5),
        bodySmall: TextStyle(
          fontSize: 12,
          height: 1.45,
          color: scheme.onSurfaceVariant,
        ),
        labelLarge: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w500,
        ),
        labelMedium: const TextStyle(fontSize: 12),
        labelSmall: TextStyle(
          fontSize: 11,
          letterSpacing: 0.4,
          color: scheme.onSurfaceVariant,
        ),
      );

  /// For log output and anything the user copies verbatim.
  static const mono = TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5);
}
