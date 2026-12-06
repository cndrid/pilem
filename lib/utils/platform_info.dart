import 'dart:io';

import 'package:material_ui/material_ui.dart';

/// Platform helper lintas desktop (Windows/Linux/macOS) dan mobile (Android/iOS).
bool get isDesktopPlatform =>
    Platform.isWindows || Platform.isLinux || Platform.isMacOS;

bool get isMobilePlatform => Platform.isAndroid || Platform.isIOS;

/// Ambang lebar layar untuk beralih antara layout mobile ringkas dan desktop.
const double pilemMobileBreakpoint = 720;

/// True saat viewport memakai layout mobile/layar sempit.
bool isCompactLayout(BuildContext context) =>
    MediaQuery.sizeOf(context).width < pilemMobileBreakpoint;
