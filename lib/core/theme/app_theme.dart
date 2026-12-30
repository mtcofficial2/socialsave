import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:social_save/core/theme/app_colors.dart';
import 'package:social_save/core/theme/app_tokens.dart';
import 'package:social_save/shared/widgets/liquid_glass.dart';

class AppTheme {
  const AppTheme._();

  static ThemeData light({String fontFamily = 'Inter', ColorScheme? colorScheme, bool liquidGlass = true}) =>
      _theme(colorScheme ?? AppColors.lightScheme(), fontFamily, liquidGlass);

  static ThemeData dark({String fontFamily = 'Inter', ColorScheme? colorScheme, bool liquidGlass = true}) => _theme(
    colorScheme ??
        (liquidGlass
            ? AppColors.darkScheme().copyWith(
                surface: const Color(0xff0c1730),
                onSurface: const Color(0xfff6faff),
                onSurfaceVariant: const Color(0xffbdcce6),
                surfaceContainer: const Color(0xff1a2c4c),
                surfaceContainerLow: const Color(0xff142441),
                surfaceContainerHigh: const Color(0xff203456),
                surfaceContainerHighest: const Color(0xff2b4267),
              )
            : AppColors.darkScheme()),
    fontFamily,
    liquidGlass,
  );

  static ThemeData _theme(ColorScheme scheme, String fontFamily, bool liquidGlass) {
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      brightness: scheme.brightness,
      scaffoldBackgroundColor: Colors.transparent,
    );
    final sourced = _textTheme(base.textTheme, fontFamily);
    final text = sourced
        .apply(bodyColor: scheme.onSurface, displayColor: scheme.onSurface)
        .copyWith(
          headlineMedium: sourced.headlineMedium?.copyWith(
            fontWeight: FontWeight.w800,
            letterSpacing: -0.8,
            height: 1.08,
          ),
          titleLarge: sourced.titleLarge?.copyWith(fontWeight: FontWeight.w800, letterSpacing: -0.45),
          bodySmall: sourced.bodySmall?.copyWith(fontSize: 13, height: 1.4, color: scheme.onSurfaceVariant),
          labelSmall: sourced.labelSmall?.copyWith(
            fontSize: 12,
            height: 1.3,
            letterSpacing: 0.1,
            color: scheme.onSurfaceVariant,
          ),
        );

    return base.copyWith(
      textTheme: text,
      extensions: <ThemeExtension<dynamic>>[AppTokens.from(text, scheme)],
      visualDensity: VisualDensity.standard,
      // Material 3 "fade forwards" for pushed pages (Preview, player,
      // playlist, settings pages). Pages here have see-through backgrounds,
      // so a cross-fade reads cleaner than the zoom default.
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.macOS: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        },
      ),
      appBarTheme: AppBarTheme(
        centerTitle: false,
        scrolledUnderElevation: 0,
        elevation: 0,
        backgroundColor: Colors.transparent,
        foregroundColor: scheme.onSurface,
        titleTextStyle: text.titleLarge?.copyWith(
          fontWeight: FontWeight.w800,
          fontSize: 20,
          letterSpacing: -0.45,
          color: scheme.onSurface,
        ),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: liquidGlass ? scheme.surfaceContainerLow.withValues(alpha: .76) : scheme.surfaceContainerLow,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: scheme.outline.withValues(alpha: 0.55)),
        ),
        shadowColor: const Color(0x140F172A),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: liquidGlass ? scheme.surfaceContainer.withValues(alpha: .62) : scheme.surfaceContainer,
        hintStyle: text.bodyLarge?.copyWith(color: scheme.onSurfaceVariant),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: scheme.outline.withValues(alpha: 0.35)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: scheme.outline.withValues(alpha: 0.35)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: scheme.primary, width: 1.6),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: scheme.error),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        constraints: const BoxConstraints(minHeight: 48),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: liquidGlass
            ? FilledButton.styleFrom(
                minimumSize: const Size(64, 48),
                backgroundColor: Colors.transparent,
                foregroundColor: scheme.onSurface,
                disabledForegroundColor: scheme.onSurface.withValues(alpha: 0.38),
                elevation: 0,
                shadowColor: Colors.transparent,
                surfaceTintColor: Colors.transparent,
                shape: const StadiumBorder(),
                textStyle: text.titleMedium?.copyWith(fontWeight: FontWeight.w600, fontSize: 15),
              ).copyWith(
                backgroundBuilder: liquidGlassButtonLayer,
                iconColor: WidgetStateProperty.resolveWith((states) {
                  if (states.contains(WidgetState.disabled)) {
                    return scheme.onSurface.withValues(alpha: 0.38);
                  }
                  return scheme.primary;
                }),
                overlayColor: WidgetStateProperty.resolveWith((states) {
                  if (states.contains(WidgetState.pressed)) {
                    return Colors.white.withValues(alpha: scheme.brightness == Brightness.dark ? 0.14 : 0.28);
                  }
                  if (states.contains(WidgetState.hovered) || states.contains(WidgetState.focused)) {
                    return Colors.white.withValues(alpha: 0.10);
                  }
                  return null;
                }),
              )
            : FilledButton.styleFrom(
                minimumSize: const Size(64, 48),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                textStyle: text.titleMedium?.copyWith(fontWeight: FontWeight.w600, fontSize: 15),
              ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(48, 48),
          foregroundColor: scheme.onSurface,
          side: BorderSide(color: scheme.outlineVariant),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: text.titleMedium?.copyWith(fontWeight: FontWeight.w600, fontSize: 15),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: scheme.primary,
          textStyle: text.labelLarge?.copyWith(fontWeight: FontWeight.w600),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: scheme.surfaceContainer,
        selectedColor: scheme.secondaryContainer,
        side: BorderSide(color: scheme.outline),
        shape: const StadiumBorder(),
        labelStyle: text.labelLarge?.copyWith(fontWeight: FontWeight.w600, fontSize: 13),
        labelPadding: const EdgeInsets.symmetric(horizontal: 6),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      ),
      dividerColor: scheme.outline,
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        // 1.0.49: dark snackbars are smoky glass, not a white slab.
        backgroundColor: scheme.brightness == Brightness.dark ? const Color(0xF22C2C2E) : scheme.inverseSurface,
        actionTextColor: scheme.brightness == Brightness.dark ? scheme.primary : scheme.inversePrimary,
        contentTextStyle: text.bodyMedium?.copyWith(
          color: scheme.brightness == Brightness.dark ? Colors.white.withValues(alpha: 0.92) : scheme.onInverseSurface,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      // 1.0.49: dialogs, sheets and menus are thick glass: a high-alpha
      // neutral tint, a bright hairline rim and smooth corners. No backdrop
      // blur, because the modal barrier already dims what is behind.
      dialogTheme: DialogThemeData(
        backgroundColor: liquidGlass ? _thickGlass(scheme) : scheme.surfaceContainerHigh,
        surfaceTintColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        shape: liquidGlass
            ? RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(30), side: _rim(scheme))
            : RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        titleTextStyle: text.titleLarge?.copyWith(fontWeight: FontWeight.w700, fontSize: 19),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: liquidGlass ? Colors.transparent : scheme.surfaceContainerLowest,
        indicatorColor: scheme.secondaryContainer,
        selectedIconTheme: IconThemeData(color: scheme.onSecondaryContainer),
        unselectedIconTheme: IconThemeData(color: scheme.onSurfaceVariant),
        selectedLabelTextStyle: text.labelMedium?.copyWith(fontWeight: FontWeight.w700, color: scheme.onSurface),
        unselectedLabelTextStyle: text.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          selectedBackgroundColor: scheme.secondaryContainer,
          selectedForegroundColor: scheme.onSecondaryContainer,
          side: BorderSide(color: scheme.outlineVariant),
          textStyle: text.labelLarge?.copyWith(fontWeight: FontWeight.w600),
        ),
      ),
      listTileTheme: ListTileThemeData(
        iconColor: scheme.onSurfaceVariant,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 400),
        decoration: BoxDecoration(color: scheme.inverseSurface, borderRadius: BorderRadius.circular(8)),
        textStyle: text.bodySmall?.copyWith(color: scheme.onInverseSurface),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: liquidGlass ? _thickGlass(scheme) : scheme.surfaceContainerHigh,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        constraints: const BoxConstraints(maxWidth: 640),
        shape: liquidGlass
            ? RoundedSuperellipseBorder(
                borderRadius: const BorderRadius.vertical(top: Radius.circular(34)),
                side: _rim(scheme),
              )
            : const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: liquidGlass ? _thickGlass(scheme) : scheme.surfaceContainer,
        surfaceTintColor: Colors.transparent,
        elevation: liquidGlass ? 10 : 3,
        shadowColor: Colors.black.withValues(alpha: 0.35),
        shape: liquidGlass
            ? RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(18), side: _rim(scheme))
            : RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      menuTheme: MenuThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(liquidGlass ? _thickGlass(scheme) : scheme.surfaceContainer),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          shape: WidgetStatePropertyAll(
            liquidGlass
                ? RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(18), side: _rim(scheme))
                : RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return scheme.onPrimary;
          return scheme.brightness == Brightness.dark ? scheme.outlineVariant : Colors.white;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return scheme.primary;
          return scheme.surfaceContainerHighest;
        }),
        trackOutlineColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return Colors.transparent;
          return scheme.outlineVariant;
        }),
      ),
    );
  }

  /// Near-opaque neutral glass for dialogs, sheets and menus.
  static Color _thickGlass(ColorScheme scheme) =>
      scheme.brightness == Brightness.dark ? const Color(0xF01C1C1E) : const Color(0xF2FFFFFF);

  static BorderSide _rim(ColorScheme scheme) => BorderSide(
    width: 1,
    color: scheme.brightness == Brightness.dark
        ? Colors.white.withValues(alpha: 0.10)
        : Colors.white.withValues(alpha: 0.9),
  );

  static TextTheme _textTheme(TextTheme base, String fontFamily) {
    try {
      return GoogleFonts.getTextTheme(fontFamily, base);
    } catch (_) {
      return GoogleFonts.interTextTheme(base);
    }
  }
}
