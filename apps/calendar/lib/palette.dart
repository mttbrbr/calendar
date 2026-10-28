import 'package:calendar_domain/calendar_domain.dart';
import 'package:flutter/material.dart';

/// Solid calendar colours. Every swatch keeps white text at WCAG AA contrast,
/// so event blocks can be filled instead of tinted.
const _swatches = [
  Color(0xFF4C55C7),
  Color(0xFF1E7F67),
  Color(0xFFB5600F),
  Color(0xFFB4446E),
  Color(0xFF2468A8),
  Color(0xFF7350B0),
];
const calendarColors = {
  'personal': Color(0xFF4C55C7),
  'work': Color(0xFF1E7F67),
  'tasks': Color(0xFFB5600F),
};
const calendarNames = {
  'personal': 'Personale',
  'work': 'Lavoro',
  'tasks': 'Attività',
};
Color calendarColor(String id) =>
    calendarColors[id] ??
    _swatches[id.codeUnits.fold(0, (n, value) => (n * 31 + value) % 997) %
        _swatches.length];
Color itemColor(CalendarItem item) => calendarColor(item.calendarId);

/// Neutral, monochrome chrome: calendar colours are the only hue on screen.
abstract final class Ink {
  static const light = (
    surface: Color(0xFFFFFFFF),
    raised: Color(0xFFF4F4F5),
    line: Color(0xFFE6E6E8),
    ink: Color(0xFF111215),
    muted: Color(0xFF6B6E76),
    now: Color(0xFFD9473F),
  );
  static const dark = (
    surface: Color(0xFF0E0F11),
    raised: Color(0xFF1A1B1F),
    line: Color(0xFF26282D),
    ink: Color(0xFFEDEEF0),
    muted: Color(0xFF999CA4),
    now: Color(0xFFFF6B61),
  );
}

ThemeData calendarTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final c = dark ? Ink.dark : Ink.light;
  final scheme = ColorScheme(
    brightness: brightness,
    primary: c.ink,
    onPrimary: c.surface,
    primaryContainer: c.raised,
    onPrimaryContainer: c.ink,
    secondary: c.ink,
    onSecondary: c.surface,
    secondaryContainer: c.raised,
    onSecondaryContainer: c.ink,
    tertiary: c.now,
    onTertiary: Colors.white,
    error: dark ? const Color(0xFFFF8A80) : const Color(0xFFC62828),
    onError: Colors.white,
    surface: c.surface,
    onSurface: c.ink,
    onSurfaceVariant: c.muted,
    surfaceContainerLowest: c.surface,
    surfaceContainerLow: c.raised,
    surfaceContainer: c.raised,
    surfaceContainerHigh: c.raised,
    surfaceContainerHighest: c.raised,
    outline: c.muted,
    outlineVariant: c.line,
    inverseSurface: c.ink,
    onInverseSurface: c.surface,
    surfaceTint: Colors.transparent,
  );
  final base = ThemeData(brightness: brightness, useMaterial3: true);
  // Derive every component style from the text theme so it keeps the
  // platform font family instead of replacing it.
  final text = base.textTheme.apply(bodyColor: c.ink, displayColor: c.ink);
  const radius = BorderRadius.all(Radius.circular(12));
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: c.surface,
    canvasColor: c.surface,
    dividerColor: c.line,
    splashFactory: InkSparkle.splashFactory,
    visualDensity: VisualDensity.standard,
    textTheme: base.textTheme.apply(bodyColor: c.ink, displayColor: c.ink),
    appBarTheme: AppBarTheme(
      backgroundColor: c.surface,
      foregroundColor: c.ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: text.titleLarge!.copyWith(
        fontSize: 20,
        fontWeight: FontWeight.w600,
        letterSpacing: -.3,
        color: c.ink,
      ),
    ),
    dividerTheme: DividerThemeData(color: c.line, thickness: 1, space: 1),
    iconTheme: IconThemeData(color: c.ink, size: 22),
    listTileTheme: ListTileThemeData(
      iconColor: c.muted,
      subtitleTextStyle: text.bodyMedium!.copyWith(
        fontSize: 13,
        color: c.muted,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.raised,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      border: const OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide.none,
      ),
      enabledBorder: const OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide(color: c.ink, width: 1.5),
      ),
      floatingLabelStyle: text.bodyLarge!.copyWith(color: c.ink),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 52),
        shape: const RoundedRectangleBorder(borderRadius: radius),
        textStyle: text.labelLarge!.copyWith(
          fontSize: 15,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: c.ink,
        side: BorderSide(color: c.line),
        shape: const RoundedRectangleBorder(borderRadius: radius),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: c.ink,
        shape: const RoundedRectangleBorder(borderRadius: radius),
      ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: c.ink,
      foregroundColor: c.surface,
      elevation: 0,
      focusElevation: 0,
      hoverElevation: 0,
      highlightElevation: 0,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(18)),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: c.surface,
      indicatorColor: c.raised,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      height: 64,
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => text.labelMedium!.copyWith(
          fontSize: 12,
          fontWeight: states.contains(WidgetState.selected)
              ? FontWeight.w600
              : FontWeight.w500,
          color: states.contains(WidgetState.selected) ? c.ink : c.muted,
        ),
      ),
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          color: states.contains(WidgetState.selected) ? c.ink : c.muted,
        ),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.surface,
      modalBackgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      showDragHandle: false,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(20)),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: c.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 3,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: c.line),
      ),
    ),
    cardTheme: CardThemeData(
      color: c.raised,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: const RoundedRectangleBorder(borderRadius: radius),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: c.raised,
      side: BorderSide.none,
      shape: const StadiumBorder(),
      labelStyle: text.labelLarge!.copyWith(fontSize: 13, color: c.ink),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        visualDensity: VisualDensity.compact,
        side: WidgetStatePropertyAll(BorderSide(color: c.line)),
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? c.ink : c.surface,
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? c.surface : c.ink,
        ),
        textStyle: WidgetStatePropertyAll(
          text.labelLarge!.copyWith(fontWeight: FontWeight.w600),
        ),
      ),
    ),
    checkboxTheme: CheckboxThemeData(
      shape: const CircleBorder(),
      side: BorderSide(color: c.muted, width: 1.5),
    ),
    switchTheme: SwitchThemeData(
      trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: c.ink,
      linearTrackColor: c.raised,
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: c.ink,
      contentTextStyle: text.bodyMedium!.copyWith(color: c.surface),
      shape: const RoundedRectangleBorder(borderRadius: radius),
    ),
  );
}
