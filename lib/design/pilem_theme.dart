import 'package:material_ui/material_ui.dart';

/// Tema tunggal `pilem` — satu-satunya sumber warna aplikasi.
///
/// Palet terkunci Pilem (`design.md`): latar `#0A0F0D`, teks `#ECFDF5`,
/// panel `#1E2629` & `#151D1F`, aksen hijau zamrud `#19C57D`, bahaya oranye
/// `#F97316`, dan bintang emas `#F5C518`.
abstract final class PilemColors {
  static const Color bg = Color(0xFF0A0F0D);
  static const Color surface = Color(0xFF1E2629);
  static const Color surfaceAlt = Color(0xFF151D1F);
  static const Color surfaceRaised = Color(0xFF283237);
  static const Color glass = Color(0xDB1E2629);
  static const Color border = Color(0x17ECFDF5);
  static const Color borderStrong = Color(0x24ECFDF5);
  static const Color borderInput = Color(0x21ECFDF5);
  static const Color text = Color(0xFFECFDF5);
  static const Color textMuted = Color(0xFF9DB4AA);
  static const Color textMuted2 = Color(0xFF6E857B);
  static const Color accent = Color(0xFF19C57D);
  static const Color accentHover = Color(0xFF22D68A);
  static const Color accentDark = Color(0xFF0E9B62);
  static const Color accentSoft = Color(0x2919C57D);
  static const Color onAccent = Color(0xFF04241A);
  static const Color danger = Color(0xFFF97316);
  static const Color success = Color(0xFF19C57D);
  static const Color warning = Color(0xFFF5C518);

  /// Opasitas latar semua tombol (varian A): latar 20%, ikon/teks penuh
  /// agar tetap terbaca di atas backdrop terang maupun gelap.
  static const double buttonBackgroundOpacity = 0.20;

  /// Radius editorial: sm 8, md 14, lg 18.
  static const double radiusSm = 8;
  static const double radiusMd = 14;
  static const double radiusLg = 18;
}

/// Lebar maksimum konten utama (`double.infinity` agar konten mengisi penuh
/// lebar jendela saat aplikasi dimaksimalkan ke layar penuh).
const double pilemMaxContentWidth = double.infinity;

/// Lebar sidebar lama (dipertahankan untuk kompatibilitas konstanta publik).
const double pilemSidebarWidth = 240;

/// Tinggi sticky top header.
const double pilemHeaderHeight = 64;

/// ThemeData gelap Pilem, selaras dengan preview desain resmi.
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
      fontWeight: FontWeight.w900,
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
      fontSize: 22,
      fontWeight: FontWeight.w700,
      height: 28 / 22,
      color: PilemColors.text,
    ),
    bodyLarge: TextStyle(
      fontSize: 16,
      fontWeight: FontWeight.w400,
      height: 24 / 16,
      color: PilemColors.text,
    ),
    bodyMedium: TextStyle(
      fontSize: 15,
      fontWeight: FontWeight.w400,
      height: 22 / 15,
      color: PilemColors.text,
    ),
    bodySmall: TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w500,
      height: 16 / 12,
      color: PilemColors.textMuted,
    ),
    labelLarge: TextStyle(
      fontSize: 15,
      fontWeight: FontWeight.w600,
      height: 20 / 15,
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
    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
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
      minimumSize: const WidgetStatePropertyAll(Size(0, 44)),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 16),
      ),
      backgroundColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) {
          return PilemColors.surface.withValues(
            alpha: PilemColors.buttonBackgroundOpacity,
          );
        }
        if (states.contains(WidgetState.hovered)) {
          return PilemColors.accentHover.withValues(
            alpha: PilemColors.buttonBackgroundOpacity,
          );
        }
        return PilemColors.accent.withValues(
          alpha: PilemColors.buttonBackgroundOpacity,
        );
      }),
      foregroundColor: const WidgetStatePropertyAll(PilemColors.text),
      side: const WidgetStatePropertyAll(
        BorderSide(color: PilemColors.accent),
      ),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(PilemColors.radiusMd),
        ),
      ),
      textStyle: const WidgetStatePropertyAll(
        TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
    ),
  ),
  outlinedButtonTheme: OutlinedButtonThemeData(
    style: ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(0, 44)),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 16),
      ),
      backgroundColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.hovered)) {
          return PilemColors.surface.withValues(
            alpha: PilemColors.buttonBackgroundOpacity,
          );
        }
        return PilemColors.surfaceRaised.withValues(
          alpha: PilemColors.buttonBackgroundOpacity,
        );
      }),
      foregroundColor: const WidgetStatePropertyAll(PilemColors.text),
      side: const WidgetStatePropertyAll(BorderSide(color: PilemColors.border)),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(PilemColors.radiusMd),
        ),
      ),
      textStyle: const WidgetStatePropertyAll(
        TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
    ),
  ),
  textButtonTheme: TextButtonThemeData(
    style: ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(0, 44)),
      foregroundColor: const WidgetStatePropertyAll(PilemColors.text),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(PilemColors.radiusMd),
        ),
      ),
      textStyle: const WidgetStatePropertyAll(
        TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
    ),
  ),
  dialogTheme: const DialogThemeData(
    backgroundColor: Color(0xEB1A2326),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(20)),
      side: BorderSide(color: Color(0x1FFFFFFF)),
    ),
    titleTextStyle: TextStyle(
      fontSize: 19,
      fontWeight: FontWeight.w800,
      color: PilemColors.text,
    ),
    contentTextStyle: TextStyle(fontSize: 14, color: PilemColors.textMuted),
  ),
  snackBarTheme: const SnackBarThemeData(
    backgroundColor: PilemColors.surface,
    contentTextStyle: TextStyle(color: PilemColors.text),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(PilemColors.radiusMd)),
      side: BorderSide(color: PilemColors.border),
    ),
  ),
  progressIndicatorTheme: const ProgressIndicatorThemeData(
    color: PilemColors.accent,
    linearTrackColor: PilemColors.surfaceRaised,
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
