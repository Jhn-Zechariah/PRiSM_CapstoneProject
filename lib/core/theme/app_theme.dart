import 'package:material_ui/material_ui.dart';

/// Semantic tones used by [StatusPill], status banners, metric cards and
/// empty states. Every tone has a foreground and a soft container colour
/// that meet WCAG AA contrast in both light and dark mode.
enum StatusTone { success, warning, danger, info, neutral }

/// PRiSM design tokens.
///
/// Use `context.prism` to read the palette that matches the current
/// brightness instead of hard-coding colours in individual screens.
@immutable
class PrismColors {
  const PrismColors({
    required this.pageBackground,
    required this.surface,
    required this.surfaceAlt,
    required this.border,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.brandNavy,
    required this.brandGold,
    required this.primary,
    required this.success,
    required this.successContainer,
    required this.warning,
    required this.warningContainer,
    required this.danger,
    required this.dangerContainer,
    required this.info,
    required this.infoContainer,
    required this.neutral,
    required this.neutralContainer,
    required this.pigTemp,
    required this.humidity,
    required this.airTemp,
    required this.water,
    required this.pump,
  });

  final Color pageBackground;
  final Color surface;
  final Color surfaceAlt;
  final Color border;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;

  /// Brand navy used for selected filters/tabs. Works as a fill with
  /// white text in both themes.
  final Color brandNavy;
  final Color brandGold;
  final Color primary;

  final Color success;
  final Color successContainer;
  final Color warning;
  final Color warningContainer;
  final Color danger;
  final Color dangerContainer;
  final Color info;
  final Color infoContainer;
  final Color neutral;
  final Color neutralContainer;

  /// Metric identity colours. Use these consistently on every screen:
  /// pig temperature, humidity, air temperature, water and pump.
  final Color pigTemp;
  final Color humidity;
  final Color airTemp;
  final Color water;
  final Color pump;

  static const PrismColors light = PrismColors(
    pageBackground: Color(0xFFF4F7FB),
    surface: Color(0xFFFFFFFF),
    surfaceAlt: Color(0xFFEEF3F8),
    border: Color(0xFFDCE5EE),
    textPrimary: Color(0xFF142433),
    textSecondary: Color(0xFF43566A),
    textMuted: Color(0xFF5E7183),
    brandNavy: Color(0xFF17304A),
    brandGold: Color(0xFFF5CF5B),
    primary: Color(0xFF1D6FB8),
    success: Color(0xFF15803D),
    successContainer: Color(0xFFDCFCE7),
    warning: Color(0xFFB45309),
    warningContainer: Color(0xFFFEF3C7),
    danger: Color(0xFFB91C1C),
    dangerContainer: Color(0xFFFEE2E2),
    info: Color(0xFF1D4ED8),
    infoContainer: Color(0xFFDBEAFE),
    neutral: Color(0xFF475569),
    neutralContainer: Color(0xFFE8EDF2),
    pigTemp: Color(0xFFC2410C),
    humidity: Color(0xFF1D6FB8),
    airTemp: Color(0xFFA16207),
    water: Color(0xFF0F766E),
    pump: Color(0xFF0F766E),
  );

  static const PrismColors dark = PrismColors(
    pageBackground: Color(0xFF12151A),
    surface: Color(0xFF1A2029),
    surfaceAlt: Color(0xFF242D38),
    border: Color(0xFF33404E),
    textPrimary: Color(0xFFF2F6FA),
    textSecondary: Color(0xFFC2CEDB),
    textMuted: Color(0xFF98A7B7),
    brandNavy: Color(0xFF17304A),
    brandGold: Color(0xFFF5CF5B),
    primary: Color(0xFF7DB3FF),
    success: Color(0xFF4ADE80),
    successContainer: Color(0xFF123420),
    warning: Color(0xFFFBBF24),
    warningContainer: Color(0xFF3A2C0B),
    danger: Color(0xFFF87171),
    dangerContainer: Color(0xFF3B1515),
    info: Color(0xFF7DB3FF),
    infoContainer: Color(0xFF132845),
    neutral: Color(0xFFB6C2CF),
    neutralContainer: Color(0xFF2A333E),
    pigTemp: Color(0xFFFF9B6A),
    humidity: Color(0xFF7CC0F8),
    airTemp: Color(0xFFF2C14E),
    water: Color(0xFF5ED1C6),
    pump: Color(0xFF5ED1C6),
  );

  static PrismColors of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? dark : light;

  Color toneFg(StatusTone tone) => switch (tone) {
    StatusTone.success => success,
    StatusTone.warning => warning,
    StatusTone.danger => danger,
    StatusTone.info => info,
    StatusTone.neutral => neutral,
  };

  Color toneBg(StatusTone tone) => switch (tone) {
    StatusTone.success => successContainer,
    StatusTone.warning => warningContainer,
    StatusTone.danger => dangerContainer,
    StatusTone.info => infoContainer,
    StatusTone.neutral => neutralContainer,
  };
}

extension PrismThemeX on BuildContext {
  PrismColors get prism => PrismColors.of(this);
}

/// Shared spacing and layout tokens used across every screen.
abstract final class PrismSpacing {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;

  /// Shared maximum content width so every screen aligns on tablets.
  static const double maxContentWidth = 720;

  /// Shared page padding used by all screen bodies.
  static const EdgeInsets pagePadding = EdgeInsets.fromLTRB(16, 12, 16, 32);
}

/// Shared typography scale. Always pair a style with a token colour from
/// [PrismColors] so light and dark mode stay consistent.
///
/// Sizes are deliberately large enough to read comfortably on small phones.
abstract final class PrismText {
  static const pageTitle = TextStyle(
    fontSize: 26,
    fontWeight: FontWeight.w800,
    height: 1.2,
  );
  static const sectionTitle = TextStyle(
    fontSize: 18,
    fontWeight: FontWeight.w700,
    height: 1.25,
  );
  static const cardTitle = TextStyle(
    fontSize: 16,
    fontWeight: FontWeight.w700,
    height: 1.3,
  );
  static const metricValue = TextStyle(
    fontSize: 34,
    fontWeight: FontWeight.w800,
    height: 1.1,
    fontFeatures: [FontFeature.tabularFigures()],
  );
  static const metricValueSmall = TextStyle(
    fontSize: 23,
    fontWeight: FontWeight.w700,
    height: 1.15,
    fontFeatures: [FontFeature.tabularFigures()],
  );
  static const body = TextStyle(fontSize: 14, height: 1.4);
  static const bodySmall = TextStyle(fontSize: 13, height: 1.4);
  static const label = TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w600,
    height: 1.25,
  );
  static const caption = TextStyle(fontSize: 12.5, height: 1.35);
}

class AppTheme {
  static final ThemeData lightTheme = _build(
    Brightness.light,
    PrismColors.light,
  );
  static final ThemeData darkTheme = _build(Brightness.dark, PrismColors.dark);

  static ThemeData _build(Brightness brightness, PrismColors c) {
    final scheme =
        ColorScheme.fromSeed(
          seedColor: const Color(0xFF1D6FB8),
          brightness: brightness,
        ).copyWith(
          surface: c.surface,
          onSurface: c.textPrimary,
          onSurfaceVariant: c.textSecondary,
          outlineVariant: c.border,
          error: c.danger,
        );
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      scaffoldBackgroundColor: c.pageBackground,
      colorScheme: scheme,
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        indicatorColor: c.infoContainer,
        elevation: 0,
        height: 72,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(
            size: 24,
            color: states.contains(WidgetState.selected)
                ? c.primary
                : c.textMuted,
          ),
        ),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => TextStyle(
            fontSize: 12,
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w700
                : FontWeight.w500,
            color: states.contains(WidgetState.selected)
                ? c.primary
                : c.textSecondary,
          ),
        ),
      ),
    );
  }
}
