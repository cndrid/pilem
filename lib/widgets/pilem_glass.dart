import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart' hide Title;

import '../design/pilem_theme.dart';
import '../models/catalog.dart';
import 'poster_card.dart';

/// Kartu kaca buram ringan Pilem (`design (1).md`).
///
/// Secara default tanpa `BackdropFilter` agar tetap mulus 60fps di dalam list
/// yang digulir di HP; aktifkan [blur] hanya untuk elemen diam (hero, dialog,
/// kartu Tentang, kartu episode pilihan).
class PilemGlassCard extends StatelessWidget {
  const PilemGlassCard({
    super.key,
    required this.child,
    this.padding,
    this.borderRadius = 18,
    this.blur = false,
    this.sigma = 12,
    this.color,
    this.borderColor,
  });

  final Widget child;
  final EdgeInsetsGeometry? padding;
  final double borderRadius;
  final bool blur;
  final double sigma;
  final Color? color;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(borderRadius);
    final box = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? PilemColors.surface.withValues(alpha: 0.56),
        borderRadius: radius,
        border: Border.all(
          color: borderColor ?? Colors.white.withValues(alpha: 0.10),
        ),
      ),
      child: child,
    );

    if (!blur) {
      return ClipRRect(borderRadius: radius, child: box);
    }
    return ClipRRect(
      borderRadius: radius,
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        child: box,
      ),
    );
  }
}

/// Tombol ikon bundar kaca buram untuk overlay di atas backdrop (Kembali,
/// Bagikan, Simpan).
class PilemGlassIconButton extends StatelessWidget {
  const PilemGlassIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onTap,
    this.active = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: ClipOval(
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 10, sigmaY: 10),
          child: Material(
            color: active
                ? PilemColors.accent.withValues(
                    alpha: PilemColors.buttonBackgroundOpacity,
                  )
                : const Color(0x33141C19),
            shape: CircleBorder(
              side: BorderSide(
                color: active
                    ? PilemColors.accent.withValues(alpha: 0.7)
                    : Colors.white.withValues(alpha: 0.15),
              ),
            ),
            child: InkWell(
              onTap: onTap,
              customBorder: const CircleBorder(),
              child: SizedBox(
                width: 40,
                height: 40,
                child: Icon(
                  icon,
                  size: 20,
                  color: active ? PilemColors.accent : PilemColors.text,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Kartu poster 2:3 dengan judul, tahun/genre, dan lencana rating menimpa
/// gradasi gelap di dalam gambar (dipakai di hasil Pencarian & Watchlist).
class PilemOverlayPosterCard extends StatelessWidget {
  const PilemOverlayPosterCard({
    super.key,
    required this.title,
    required this.onTap,
    this.trailingAction,
  });

  final Title title;
  final VoidCallback onTap;
  final Widget? trailingAction;

  @override
  Widget build(BuildContext context) {
    final meta = <String>[
      if (title.releaseYear != null) '${title.releaseYear}',
      if (title.genres.isNotEmpty)
        title.genres.first
      else
        title.mediaType.label,
    ].join(' · ');

    return Material(
      color: PilemColors.surface,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: AspectRatio(
          aspectRatio: 2 / 3,
          child: Stack(
            fit: StackFit.expand,
            children: [
              PilemNetworkImage(
                url: title.posterUrl,
                title: title.title,
                provider: title.provider,
              ),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: [0.46, 0.78, 1.0],
                    colors: [
                      Colors.transparent,
                      Color(0x99040A07),
                      Color(0xF0040A07),
                    ],
                  ),
                ),
              ),
              if (title.imdbRating != null && title.imdbRating! > 0)
                Positioned(
                  top: 8,
                  left: 8,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xB3060C09),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.12),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.star_rounded,
                          size: 12,
                          color: PilemColors.warning,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          title.imdbRating!.toStringAsFixed(1),
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            color: PilemColors.warning,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if (trailingAction != null)
                Positioned(top: 6, right: 6, child: trailingAction!),
              Positioned(
                left: 9,
                right: 9,
                bottom: 9,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        height: 1.2,
                        fontWeight: FontWeight.w800,
                        color: PilemColors.text,
                      ),
                    ),
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFFB9CEC2),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Tampilan keadaan kosong ramah: logo Pilem redup dalam kartu kaca, judul,
/// pesan singkat, dan tombol aksi hijau zamrud opsional.
class PilemEmptyState extends StatelessWidget {
  const PilemEmptyState({
    super.key,
    required this.title,
    required this.subtitle,
    this.actionLabel,
    this.onAction,
  });

  final String title;
  final String subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 44),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              PilemGlassCard(
                borderRadius: 22,
                padding: const EdgeInsets.all(16),
                child: const Opacity(
                  opacity: 0.72,
                  child: PilemBrandLogo(size: 44),
                ),
              ),
              const SizedBox(height: 18),
              Text(
                title,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: PilemColors.text,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 13.5,
                  height: 1.55,
                  color: PilemColors.textMuted,
                ),
              ),
              if (actionLabel != null && onAction != null) ...[
                const SizedBox(height: 22),
                ElevatedButton(
                  onPressed: onAction,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: PilemColors.accent,
                    foregroundColor: PilemColors.onAccent,
                    minimumSize: const Size(200, 48),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    textStyle: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  child: Text(actionLabel!),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Ekstrak warna dominan lembut dari [ImageProvider] yang sudah dimuat di
/// cache Flutter tanpa mengunduh gambar tambahan.
///
/// Mengembalikan warna bernuansa gelap/jenuh lembut untuk semburat gradasi
/// latar Detail & Beranda, atau `null` bila gambar belum/gagal didekode.
Future<Color?> extractDominantTint(ImageProvider provider) async {
  final completer = Completer<ui.Image?>();
  final stream = provider.resolve(const ImageConfiguration());
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (info, _) {
      if (!completer.isCompleted) {
        completer.complete(info.image.clone());
      }
      stream.removeListener(listener);
    },
    onError: (_, _) {
      if (!completer.isCompleted) completer.complete(null);
      stream.removeListener(listener);
    },
  );
  stream.addListener(listener);

  ui.Image? image;
  try {
    image = await completer.future.timeout(
      const Duration(seconds: 4),
      onTimeout: () {
        stream.removeListener(listener);
        return null;
      },
    );
    if (image == null) return null;
    final byteData = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (byteData == null) return null;

    final bytes = byteData.buffer.asUint8List();
    final totalPixels = image.width * image.height;
    if (totalPixels == 0) return null;

    // Sampling ringan (~400 piksel merata) agar instan di HP.
    final step = math.max(1, totalPixels ~/ 400);
    double rSum = 0;
    double gSum = 0;
    double bSum = 0;
    double weightSum = 0;

    for (var p = 0; p < totalPixels; p += step) {
      final offset = p * 4;
      if (offset + 3 >= bytes.length) break;
      final a = bytes[offset + 3];
      if (a < 160) continue;
      final r = bytes[offset];
      final g = bytes[offset + 1];
      final b = bytes[offset + 2];
      final maxC = math.max(r, math.max(g, b));
      final minC = math.min(r, math.min(g, b));
      // Abaikan piksel terlalu hitam atau terlalu putih.
      if (maxC < 30 || minC > 225) continue;
      final sat = maxC == 0 ? 0.0 : (maxC - minC) / maxC;
      final weight = 0.25 + sat * 2.5;
      rSum += r * weight;
      gSum += g * weight;
      bSum += b * weight;
      weightSum += weight;
    }

    if (weightSum <= 0) return null;
    final avg = Color.fromARGB(
      255,
      (rSum / weightSum).round().clamp(0, 255),
      (gSum / weightSum).round().clamp(0, 255),
      (bSum / weightSum).round().clamp(0, 255),
    );
    final hsl = HSLColor.fromColor(avg);
    return hsl
        .withSaturation(hsl.saturation.clamp(0.32, 0.72))
        .withLightness(hsl.lightness.clamp(0.28, 0.44))
        .toColor();
  } catch (_) {
    return null;
  } finally {
    image?.dispose();
  }
}

/// Splash pembuka Pilem (`design (1).md` §1):
/// - Latar gradasi hijau zamrud sangat gelap memudar ke `#0A0F0D`.
/// - Animasi stroke-draw logo Pilem (bingkai → huruf P strip film → lubang film
///   → segitiga play) lalu kata "Pilem" & tagline naik halus, total ~2 detik.
/// - Tidak pernah memblokir pemuatan data; selesai otomatis dengan fade-out.
class PilemSplashOverlay extends StatefulWidget {
  const PilemSplashOverlay({
    super.key,
    required this.onFinished,
    this.duration = const Duration(milliseconds: 2100),
  });

  final VoidCallback onFinished;
  final Duration duration;

  @override
  State<PilemSplashOverlay> createState() => _PilemSplashOverlayState();
}

class _PilemSplashOverlayState extends State<PilemSplashOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: widget.duration)
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          widget.onFinished();
        }
      })
      ..forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = _controller.value;
        // Fade-out lembut di 15% terakhir.
        final overlayOpacity = t < 0.85
            ? 1.0
            : (1.0 - ((t - 0.85) / 0.15)).clamp(0.0, 1.0);
        final wordProgress = Curves.easeOut.transform(
          ((t - 0.56) / 0.24).clamp(0.0, 1.0),
        );
        final tagProgress = Curves.easeOut.transform(
          ((t - 0.66) / 0.22).clamp(0.0, 1.0),
        );

        return IgnorePointer(
          ignoring: overlayOpacity < 0.05,
          child: Opacity(
            opacity: overlayOpacity,
            child: DecoratedBox(
              decoration: const BoxDecoration(
                gradient: RadialGradient(
                  center: Alignment(0, -1.0),
                  radius: 1.35,
                  stops: [0.0, 0.52, 1.0],
                  colors: [
                    Color(0xFF0E3A28),
                    Color(0xFF081410),
                    PilemColors.bg,
                  ],
                ),
              ),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 124,
                      height: 124,
                      child: CustomPaint(
                        painter: _PilemLogoDrawPainter(progress: t),
                      ),
                    ),
                    const SizedBox(height: 24),
                    Opacity(
                      opacity: wordProgress,
                      child: Transform.translate(
                        offset: Offset(0, 14 * (1 - wordProgress)),
                        child: const Text(
                          'Pilem',
                          style: TextStyle(
                            fontSize: 40,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.6,
                            color: PilemColors.text,
                            decoration: TextDecoration.none,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Opacity(
                      opacity: tagProgress,
                      child: Transform.translate(
                        offset: Offset(0, 10 * (1 - tagProgress)),
                        child: const Text(
                          'Nonton film & serial favoritmu',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            color: PilemColors.textMuted,
                            decoration: TextDecoration.none,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PilemLogoDrawPainter extends CustomPainter {
  const _PilemLogoDrawPainter({required this.progress});

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / 120.0;
    final sy = size.height / 120.0;
    canvas.save();
    canvas.scale(sx, sy);

    // 1. Bingkai kotak membulat (0.00 -> 0.42).
    final frameT = Curves.easeInOut.transform((progress / 0.42).clamp(0.0, 1.0));
    final framePath = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(10, 10, 100, 100),
          const Radius.circular(26),
        ),
      );
    _drawPartialPath(
      canvas,
      framePath,
      frameT,
      Paint()
        ..color = const Color(0xFF23453A)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6,
    );

    // 2. Huruf P strip film hijau zamrud (0.10 -> 0.62).
    final pT = Curves.easeOut.transform(
      ((progress - 0.10) / 0.52).clamp(0.0, 1.0),
    );
    final pPath = Path()
      ..moveTo(44, 96)
      ..lineTo(44, 26)
      ..lineTo(68, 26)
      ..arcToPoint(
        const Offset(68, 68),
        radius: const Radius.circular(21),
        clockwise: true,
      )
      ..lineTo(44, 68);
    _drawPartialPath(
      canvas,
      pPath,
      pT,
      Paint()
        ..color = PilemColors.accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 10
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );

    // 3. Lubang strip film di batang P (0.34 -> 0.58).
    const holesY = [38.0, 56.0, 74.0, 90.0];
    for (var i = 0; i < holesY.length; i++) {
      final start = 0.34 + i * 0.05;
      final alpha = ((progress - start) / 0.14).clamp(0.0, 1.0);
      if (alpha > 0) {
        canvas.drawCircle(
          Offset(44, holesY[i]),
          2.6,
          Paint()..color = PilemColors.text.withValues(alpha: alpha),
        );
      }
    }

    // 4. Segitiga play muncul di mangkuk P (0.52 -> 0.72).
    final triT = Curves.easeOutBack.transform(
      ((progress - 0.52) / 0.20).clamp(0.0, 1.0),
    );
    if (triT > 0.01) {
      canvas.save();
      canvas.translate(64, 47);
      canvas.scale(0.4 + 0.6 * triT);
      canvas.translate(-64, -47);
      final triPath = Path()
        ..moveTo(58, 38.5)
        ..lineTo(58, 55.5)
        ..lineTo(72.5, 47)
        ..close();
      canvas.drawPath(
        triPath,
        Paint()..color = PilemColors.text.withValues(alpha: triT.clamp(0.0, 1.0)),
      );
      canvas.restore();
    }

    canvas.restore();
  }

  void _drawPartialPath(Canvas canvas, Path path, double t, Paint paint) {
    if (t <= 0) return;
    if (t >= 1) {
      canvas.drawPath(path, paint);
      return;
    }
    for (final metric in path.computeMetrics()) {
      canvas.drawPath(metric.extractPath(0, metric.length * t), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _PilemLogoDrawPainter oldDelegate) =>
      oldDelegate.progress != progress;
}
