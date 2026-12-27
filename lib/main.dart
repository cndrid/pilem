import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';

import 'app_shell.dart';
import 'data/fake_catalog_service.dart';
import 'design/pilem_theme.dart';
import 'services/real_catalog_service.dart';
import 'utils/platform_info.dart';

/// Entry point Pilem (Windows saja).
///
/// `flutter build windows` TIDAK bisa jalan di Linux — build .exe disiapkan
/// lewat workflow GitHub Actions (seperti OmniX) bila Pak memintanya.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Pemutar internal (media_kit / libmpv).
  MediaKit.ensureInitialized();

  if (isDesktopPlatform) {
    // Jendela desktop: judul "Pilem", ukuran awal 1280x800, min 1024x640,
    // tanpa title bar bawaan OS (kontrol jendela menyatu dengan top header).
    await windowManager.ensureInitialized();
    const windowOptions = WindowOptions(
      size: Size(1280, 800),
      minimumSize: Size(1024, 640),
      center: true,
      title: 'Pilem',
      backgroundColor: PilemColors.bg,
      titleBarStyle: TitleBarStyle.hidden,
      windowButtonVisibility: false,
    );
    await windowManager.waitUntilReadyToShow(windowOptions, () async {
      await windowManager.show();
      await windowManager.focus();
    });
  } else if (isMobilePlatform) {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        systemNavigationBarColor: Color(0xFF0E1412),
        systemNavigationBarIconBrightness: Brightness.light,
      ),
    );
  }

  runApp(
    ProviderScope(
      overrides: [
        // Katalog nyata (MovieBox + HDPlay4u + failover + TMDB opsional).
        // Fake tetap dipakai tes lewat override `catalogServiceProvider`.
        //
        // CATATAN: kunci HMAC MovieBox dibaca dari variabel lingkungan
        // runtime `MOVIEBOX_HMAC_KEY_HEX` (lihat
        // `real_catalog_service.dart`) — TIDAK di-hardcode di sini maupun
        // di mana pun. Bila env kosong, MovieBox hampir pasti ditolak
        // server dan failover ke HDPlay4u yang bekerja.
        catalogServiceProvider.overrideWith(
          (ref) => ref.watch(realCatalogServiceProvider),
        ),
      ],
      child: const PilemApp(),
    ),
  );
}

/// Root widget aplikasi.
class PilemApp extends StatelessWidget {
  const PilemApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Pilem',
      theme: pilemTheme,
      debugShowCheckedModeBanner: false,
      home: const AppShell(showSplash: true),
    );
  }
}
