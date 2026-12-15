import 'package:material_ui/material_ui.dart';

import '../models/pole_status.dart';

/// Design tokens. One place for spacing, radii, colours and type so every
/// screen reads as one system.
abstract final class Space {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;
}

abstract final class Radii {
  static const double card = 16;
  static const double chip = 999;
  static const double tile = 12;
}

/// Layout breakpoints (logical pixels).
abstract final class Breakpoints {
  static const double medium = 600; // tablets portrait → navigation rail
  static const double expanded = 1024; // tablets landscape / iPad → master-detail
}

/// Status colours. Always paired with an icon and a text label: colour is never
/// the only signal (accessibility, sunlight glare, colour-blind users).
@immutable
class StatusPalette extends ThemeExtension<StatusPalette> {
  const StatusPalette({
    required this.active,
    required this.activeContainer,
    required this.partial,
    required this.partialContainer,
    required this.offline,
    required this.offlineContainer,
    required this.onContainer,
  });

  final Color active, activeContainer, partial, partialContainer, offline, offlineContainer, onContainer;

  static const light = StatusPalette(
    active: Color(0xFF17803D),
    activeContainer: Color(0xFFE3F4E8),
    partial: Color(0xFFA85A00),
    partialContainer: Color(0xFFFFF1D6),
    offline: Color(0xFFC0262D),
    offlineContainer: Color(0xFFFDE7E8),
    onContainer: Color(0xFF15191E),
  );

  static const dark = StatusPalette(
    active: Color(0xFF5BD68A),
    activeContainer: Color(0xFF15301F),
    partial: Color(0xFFFFC04D),
    partialContainer: Color(0xFF3A2A0C),
    offline: Color(0xFFFF7A7F),
    offlineContainer: Color(0xFF3D1517),
    onContainer: Color(0xFFF1F4F7),
  );

  Color color(PoleStatus s) => switch (s) {
        PoleStatus.active => active,
        PoleStatus.partial => partial,
        PoleStatus.offline => offline,
      };

  Color container(PoleStatus s) => switch (s) {
        PoleStatus.active => activeContainer,
        PoleStatus.partial => partialContainer,
        PoleStatus.offline => offlineContainer,
      };

  @override
  StatusPalette copyWith() => this;

  @override
  StatusPalette lerp(ThemeExtension<StatusPalette>? other, double t) {
    if (other is! StatusPalette) return this;
    return StatusPalette(
      active: Color.lerp(active, other.active, t)!,
      activeContainer: Color.lerp(activeContainer, other.activeContainer, t)!,
      partial: Color.lerp(partial, other.partial, t)!,
      partialContainer: Color.lerp(partialContainer, other.partialContainer, t)!,
      offline: Color.lerp(offline, other.offline, t)!,
      offlineContainer: Color.lerp(offlineContainer, other.offlineContainer, t)!,
      onContainer: Color.lerp(onContainer, other.onContainer, t)!,
    );
  }
}

extension StatusPaletteX on BuildContext {
  StatusPalette get statusColors => Theme.of(this).extension<StatusPalette>() ?? StatusPalette.light;
}

/// Honors the platform "reduce motion" setting.
extension MotionX on BuildContext {
  bool get reduceMotion => MediaQuery.maybeDisableAnimationsOf(this) ?? false;
  Duration motion(Duration d) => reduceMotion ? Duration.zero : d;
}

const _brand = Color(0xFF0E6E6A); // deep teal: technical, calm, not generic blue

ThemeData buildTheme(Brightness brightness) {
  final isDark = brightness == Brightness.dark;
  final scheme = ColorScheme.fromSeed(
    seedColor: _brand,
    brightness: brightness,
    surface: isDark ? const Color(0xFF101518) : const Color(0xFFF5F7F8),
  ).copyWith(
    primary: isDark ? const Color(0xFF6FD3CB) : _brand,
    surfaceContainerLowest: isDark ? const Color(0xFF151B1F) : Colors.white,
  );

  final base = ThemeData(colorScheme: scheme, useMaterial3: true, brightness: brightness);
  final text = base.textTheme.apply(bodyColor: scheme.onSurface, displayColor: scheme.onSurface);

  return base.copyWith(
    scaffoldBackgroundColor: scheme.surface,
    extensions: [isDark ? StatusPalette.dark : StatusPalette.light],
    textTheme: text.copyWith(
      headlineSmall: text.headlineSmall?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.3),
      titleLarge: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
      titleMedium: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
      labelLarge: text.labelLarge?.copyWith(fontWeight: FontWeight.w600),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      elevation: 0,
      scrolledUnderElevation: 1,
      centerTitle: false,
      titleTextStyle: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
    ),
    cardTheme: CardThemeData(
      color: scheme.surfaceContainerLowest,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Radii.card),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: isDark ? 0.4 : 0.6)),
      ),
    ),
    chipTheme: base.chipTheme.copyWith(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.chip)),
      side: BorderSide(color: scheme.outlineVariant),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerLowest,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(Radii.tile)),
      contentPadding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.md + 2),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 48), // ≥48dp touch targets (gloves, field use)
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.tile)),
        textStyle: text.labelLarge,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(64, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.tile)),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: scheme.surfaceContainerLowest,
      indicatorColor: scheme.primaryContainer,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: scheme.surfaceContainerLowest,
      indicatorColor: scheme.primaryContainer,
    ),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant.withValues(alpha: 0.6), space: 1),
    bottomSheetTheme: const BottomSheetThemeData(showDragHandle: true),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}

/// Tabular figures keep changing numbers from jittering in live tiles.
const tabular = [FontFeature.tabularFigures()];
