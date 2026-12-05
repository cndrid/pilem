import 'package:material_ui/material_ui.dart';

/// Tema tunggal `pilem` — satu-satunya sumber warna aplikasi.
///
/// Nilai diambil dari `replica/design/tokens.json` (palet resmi yang
/// diputuskan Pak, 5 Des 2026). JANGAN pakai raw hex di komponen lain:
/// semua warna lewat [PilemColors] atau [pilemTheme].
abstract final class PilemColors {
  static const Color bg = Color(0xFF0A0F0D);
  static const Color surface = Color(0xFF1E2629);
  static const Color surfaceRaised = Color(0xFF283237);
  static const Color border = Color(0xFF333F45);
  static const Color borderInput = Color(0xFF7A8B91);
  static const Color text = Color(0xFFECFDF5);
  static const Color textMuted = Color(0xFF9AA5A8);
  static const Color accent = Color(0xFF19C57D);
  static const Color accentHover = Color(0xFF2BD98F);
  static const Color accentDark = Color(0xFF0E9E63);
  static const Color onAccent = Color(0xFF0A0F0D);
  static const Color danger = Color(0xFFF97316); // Oranye, BUKAN merah.
  static const Color success = Color(0xFF34D399);
  static const Color warning = Color(0xFFF5C518); // Emas (bintang rating).

  /// Radius dari tokens.json: sm 4, md 8, lg 12.
  static const double radiusSm = 4;
  static const double radiusMd = 8;
  static const double radiusLg = 12;
}

/// Lebar sidebar navigasi (tokens.json `layout.sidebar-width`).
const double pilemSidebarWidth = 240;

/// Tinggi header (tokens.json `layout.header-height`).
const double pilemHeaderHeight = 56;

/// ThemeData gelap Pilem, diturunkan dari tokens.json.
final ThemeData pilemTheme = ThemeData(
  brightness: Brightness.dark,
  scaffoldBackgroundColor: PilemColors.bg,
  colorScheme: const ColorScheme.dark(
    primary: PilemColors.accent,
    onPrimary: PilemColors.onAccent,
    secondary: PilemColors.accentHover,
    surface: PilemColors.surface,
    onSurface: PilemColors.text,
    error: PilemColors.danger,
    onError: PilemColors.onAccent,
  ),
  primaryColor: PilemColors.accent,
  focusColor: PilemColors.accent,
  fontFamily: 'Inter',
  textTheme: const TextTheme(
    displayLarge: TextStyle(
      fontSize: 40,
      fontWeight: FontWeight.w700,
      height: 44 / 40,
      color: PilemColors.text,
    ),
    headlineLarge: TextStyle(
      fontSize: 28,
      fontWeight: FontWeight.w700,
      height: 34 / 28,
      color: PilemColors.text,
    ),
    titleLarge: TextStyle(
      fontSize: 20,
      fontWeight: FontWeight.w600,
      height: 28 / 20,
      color: PilemColors.text,
    ),
    bodyLarge: TextStyle(
      fontSize: 16,
      fontWeight: FontWeight.w400,
      height: 24 / 16,
      color: PilemColors.text,
    ),
    bodyMedium: TextStyle(
      fontSize: 14,
      fontWeight: FontWeight.w400,
      height: 20 / 14,
      color: PilemColors.text,
    ),
    bodySmall: TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w500,
      height: 16 / 12,
      color: PilemColors.textMuted,
    ),
    labelLarge: TextStyle(
      fontSize: 14,
      fontWeight: FontWeight.w600,
      height: 20 / 14,
      color: PilemColors.text,
    ),
  ),
  appBarTheme: const AppBarTheme(
    backgroundColor: PilemColors.bg,
    foregroundColor: PilemColors.text,
    elevation: 0,
    scrolledUnderElevation: 0,
  ),
  cardTheme: CardThemeData(
    color: PilemColors.surface,
    elevation: 0,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(PilemColors.radiusMd),
      side: const BorderSide(color: PilemColors.border),
    ),
  ),
  dividerTheme: const DividerThemeData(
    color: PilemColors.border,
    thickness: 1,
    space: 1,
  ),
  inputDecorationTheme: InputDecorationTheme(
    filled: true,
    fillColor: PilemColors.surface,
    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(PilemColors.radiusMd),
      borderSide: const BorderSide(color: PilemColors.borderInput),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(PilemColors.radiusMd),
      borderSide: const BorderSide(color: PilemColors.borderInput),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(PilemColors.radiusMd),
      borderSide: const BorderSide(color: PilemColors.accent, width: 2),
    ),
    errorBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(PilemColors.radiusMd),
      borderSide: const BorderSide(color: PilemColors.danger),
    ),
    hintStyle: const TextStyle(color: PilemColors.textMuted),
    labelStyle: const TextStyle(color: PilemColors.textMuted),
  ),
  elevatedButtonTheme: ElevatedButtonThemeData(
    style: ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(0, 40)),
      backgroundColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) {
          return PilemColors.surface;
        }
        if (states.contains(WidgetState.hovered)) {
          return PilemColors.accentHover;
        }
        return PilemColors.accent;
      }),
      foregroundColor: const WidgetStatePropertyAll(PilemColors.onAccent),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(PilemColors.radiusMd),
        ),
      ),
      textStyle: const WidgetStatePropertyAll(
        TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      ),
    ),
  ),
  outlinedButtonTheme: OutlinedButtonThemeData(
    style: ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(0, 40)),
      backgroundColor: const WidgetStatePropertyAll(PilemColors.surfaceRaised),
      foregroundColor: const WidgetStatePropertyAll(PilemColors.text),
      side: const WidgetStatePropertyAll(BorderSide(color: PilemColors.border)),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(PilemColors.radiusMd),
        ),
      ),
      textStyle: const WidgetStatePropertyAll(
        TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      ),
    ),
  ),
  textButtonTheme: TextButtonThemeData(
    style: ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(0, 40)),
      foregroundColor: const WidgetStatePropertyAll(PilemColors.text),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(PilemColors.radiusMd),
        ),
      ),
      textStyle: const WidgetStatePropertyAll(
        TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      ),
    ),
  ),
  dialogTheme: const DialogThemeData(
    backgroundColor: PilemColors.surfaceRaised,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(PilemColors.radiusLg)),
      side: BorderSide(color: PilemColors.border),
    ),
    titleTextStyle: TextStyle(
      fontSize: 20,
      fontWeight: FontWeight.w600,
      color: PilemColors.text,
    ),
    contentTextStyle: TextStyle(fontSize: 14, color: PilemColors.text),
  ),
  snackBarTheme: const SnackBarThemeData(
    backgroundColor: PilemColors.surfaceRaised,
    contentTextStyle: TextStyle(color: PilemColors.text),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(PilemColors.radiusMd)),
      side: BorderSide(color: PilemColors.border),
    ),
  ),
  progressIndicatorTheme: const ProgressIndicatorThemeData(
    color: PilemColors.accent,
    linearTrackColor: PilemColors.border,
    circularTrackColor: PilemColors.border,
  ),
  tabBarTheme: const TabBarThemeData(
    labelColor: PilemColors.text,
    unselectedLabelColor: PilemColors.textMuted,
    indicatorColor: PilemColors.accent,
    indicatorSize: TabBarIndicatorSize.label,
    labelStyle: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
    unselectedLabelStyle: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
  ),
  listTileTheme: const ListTileThemeData(
    tileColor: PilemColors.bg,
    textColor: PilemColors.text,
    iconColor: PilemColors.text,
  ),
  switchTheme: SwitchThemeData(
    thumbColor: const WidgetStatePropertyAll(PilemColors.onAccent),
    trackColor: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.selected)) {
        return PilemColors.accent;
      }
      return PilemColors.borderInput;
    }),
  ),
  checkboxTheme: CheckboxThemeData(
    fillColor: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.selected)) {
        return PilemColors.accent;
      }
      return null;
    }),
    checkColor: const WidgetStatePropertyAll(PilemColors.onAccent),
    side: const BorderSide(color: PilemColors.borderInput),
  ),
  scrollbarTheme: ScrollbarThemeData(
    thumbColor: const WidgetStatePropertyAll(PilemColors.border),
    trackColor: const WidgetStatePropertyAll(PilemColors.bg),
    radius: const Radius.circular(PilemColors.radiusSm),
    thickness: const WidgetStatePropertyAll(8),
  ),
  tooltipTheme: const TooltipThemeData(
    decoration: BoxDecoration(
      color: PilemColors.surfaceRaised,
      borderRadius: BorderRadius.all(Radius.circular(PilemColors.radiusSm)),
    ),
    textStyle: TextStyle(color: PilemColors.text, fontSize: 12),
  ),
  useMaterial3: true,
);
