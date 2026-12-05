import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../design/pilem_theme.dart';
import '../models/catalog.dart';
import '../services/playback_service.dart';

/// Kecepatan putar yang ditawarkan (PRD §5.3).
const List<double> _playbackRates = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

/// Layar pemutar internal: video diputar DI DALAM jendela Pilem
/// (media_kit_video `Video`), bukan jendela terpisah.
///
/// [source] adalah sumber putar final dari `resolvePlaybackSource`.
/// Bila [autoPlay] true (default), layar langsung memutar sumber ini saat
/// dibuka; bila pemutar sudah memutar sumber yang sama (mis. dibuka dari
/// layar detail yang sudah memanggil `play`), pemutaran dilanjutkan.
///
/// Kontrol (play/pause, seek, volume, kecepatan, subtitle, tutup)
/// tampil saat mouse bergerak dan sembunyi otomatis setelah 3 detik diam
/// selama video berjalan; kontrol selalu tampil saat pause/error/loading.
/// State kosong/error tidak pernah layar blank: selalu ada pesan ramah +
/// tombol "Coba lagi" / "Kembali".
class PlayerScreen extends ConsumerStatefulWidget {
  const PlayerScreen({super.key, required this.source, this.autoPlay = true});

  final PlaybackSource source;
  final bool autoPlay;

  @override
  ConsumerState<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends ConsumerState<PlayerScreen> {
  VideoController? _videoController;
  Timer? _hideTimer;
  bool _controlsVisible = true;

  /// True sejak tombol tutup ditekan — supaya [PopScope] tidak memanggil
  /// `stop()` kedua kalinya saat route benar-benar ter-pop.
  bool _isClosing = false;

  @override
  void initState() {
    super.initState();
    final service = ref.read(playbackServiceProvider.notifier);
    final player = service.player;
    if (player != null) {
      _videoController = VideoController(player);
    }
    if (widget.autoPlay) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _startPlayback();
      });
    }
    _scheduleHideControls();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    // VideoController tidak punya dispose() di media_kit_video 1.3 —
    // siklus hidupnya mengikuti Player milik PlaybackService.
    _videoController = null;
    super.dispose();
  }

  Future<void> _startPlayback() async {
    if (!mounted) return;
    final service = ref.read(playbackServiceProvider.notifier);
    final current = ref.read(playbackServiceProvider);
    if (current.source != null &&
        current.source!.url == widget.source.url) {
      // Sudah memutar sumber ini — lanjutkan bila sedang jeda.
      if (!current.isPlaying) {
        await service.resume();
      }
      return;
    }
    try {
      await service.play(source: widget.source);
    } on ProviderException {
      // Error sudah masuk state + toast lewat service; panel error
      // di build() yang menampilkannya.
    } catch (_) {
      // Sama: service sudah mencatat error ramah di state.
    }
  }

  Future<void> _close() async {
    if (_isClosing) return;
    _isClosing = true;
    await ref.read(playbackServiceProvider.notifier).stop();
    if (mounted) Navigator.of(context).pop();
  }

  void _showControls() {
    if (!mounted) return;
    _hideTimer?.cancel();
    if (!_controlsVisible) {
      setState(() => _controlsVisible = true);
    }
    _scheduleHideControls();
  }

  void _scheduleHideControls() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      final playing = ref.read(playbackServiceProvider).isPlaying;
      if (playing && _controlsVisible) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _togglePlayPause() {
    final playback = ref.read(playbackServiceProvider);
    final service = ref.read(playbackServiceProvider.notifier);
    if (playback.isPlaying) {
      unawaited(service.pause());
    } else {
      unawaited(service.resume());
    }
    _showControls();
  }

  @override
  Widget build(BuildContext context) {
    final playback = ref.watch(playbackServiceProvider);
    final service = ref.read(playbackServiceProvider.notifier);
    final source = playback.source ?? widget.source;

    // Saat dijeda, kontrol harus muncul kembali.
    ref.listen<PlaybackState>(playbackServiceProvider, (previous, next) {
      if (previous?.isPlaying == true && next.isPlaying == false) {
        _showControls();
      }
    });

    return Scaffold(
      backgroundColor: Colors.black,
      body: PopScope(
        canPop: true,
        onPopInvokedWithResult: (didPop, _) {
          // Simpan posisi terakhir (tombol kembali sistem / gesture).
          // Dilewati bila pop berasal dari tombol tutup (_close sudah stop).
          if (didPop && !_isClosing) {
            unawaited(service.stop());
          }
        },
        child: MouseRegion(
          onHover: (_) => _showControls(),
          child: Stack(
            children: [
              Positioned.fill(child: _buildVideoArea()),
              if (_controlsVisible)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: _buildHeader(source),
                ),
              if (_controlsVisible)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: _buildControls(playback, service),
                ),
              if (playback.isLoading && !playback.hasError)
                const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(color: PilemColors.accent),
                      SizedBox(height: 16),
                      Text(
                        'Memuat video…',
                        style: TextStyle(color: PilemColors.text),
                      ),
                    ],
                  ),
                ),
              if (playback.hasError)
                Center(child: _buildErrorPanel(playback, service)),
              if (!playback.hasSource &&
                  !playback.isLoading &&
                  !playback.hasError)
                Center(child: _buildEmptyPanel()),
            ],
          ),
        ),
      ),
    );
  }

  /// Area video: widget `Video` media_kit bila ada Player nyata,
  /// placeholder gelap bila tidak ada (mis. di tes widget).
  Widget _buildVideoArea() {
    final controller = _videoController;
    if (controller != null) {
      return Video(controller: controller);
    }
    return Container(
      color: Colors.black,
      alignment: Alignment.center,
      child: const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.movie_outlined, size: 64, color: PilemColors.textMuted),
          SizedBox(height: 12),
          Text(
            'Video',
            style: TextStyle(color: PilemColors.textMuted, fontSize: 14),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(PlaybackSource source) {
    final infoParts = <String>[source.title.mediaType.label];
    if (source.seasonNumber != null && source.episodeNumber != null) {
      infoParts.add(
        'Season ${source.seasonNumber} • Episode ${source.episodeNumber}',
      );
    }
    if (source.title.releaseYear != null) {
      infoParts.add('${source.title.releaseYear}');
    }
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.black87, Colors.transparent],
        ),
      ),
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 32),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IconButton(
            tooltip: 'Tutup',
            onPressed: _close,
            icon: const Icon(Icons.close, color: PilemColors.text),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  source.title.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: PilemColors.text,
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  infoParts.join('  •  '),
                  style: const TextStyle(
                    color: PilemColors.textMuted,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildControls(PlaybackState playback, PlaybackService service) {
    final durationSeconds = playback.duration.inSeconds;
    final max = durationSeconds > 0 ? durationSeconds.toDouble() : 1.0;
    final value = playback.position.inSeconds.toDouble().clamp(0.0, max);
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Colors.black87, Colors.transparent],
        ),
      ),
      padding: const EdgeInsets.fromLTRB(16, 32, 16, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Text(
                playback.positionLabel,
                style: const TextStyle(
                  color: PilemColors.text,
                  fontSize: 13,
                ),
              ),
              Expanded(
                child: Slider(
                  value: value,
                  min: 0,
                  max: max,
                  activeColor: PilemColors.accent,
                  inactiveColor: PilemColors.border,
                  onChanged: (next) {
                    unawaited(
                      service.seek(Duration(seconds: next.round())),
                    );
                  },
                ),
              ),
              Text(
                playback.durationLabel,
                style: const TextStyle(
                  color: PilemColors.textMuted,
                  fontSize: 13,
                ),
              ),
            ],
          ),
          Row(
            children: [
              IconButton(
                tooltip: playback.isPlaying ? 'Jeda' : 'Putar',
                onPressed: _togglePlayPause,
                icon: Icon(
                  playback.isPlaying
                      ? Icons.pause_circle_filled
                      : Icons.play_circle_filled,
                  color: PilemColors.text,
                  size: 32,
                ),
              ),
              const SizedBox(width: 4),
              const Icon(
                Icons.volume_up_outlined,
                color: PilemColors.text,
                size: 20,
              ),
              SizedBox(
                width: 120,
                child: Slider(
                  value: playback.volume,
                  min: 0,
                  max: 1,
                  activeColor: PilemColors.accent,
                  inactiveColor: PilemColors.border,
                  onChanged: (next) {
                    unawaited(service.setVolume(next));
                  },
                ),
              ),
              const SizedBox(width: 8),
              _RateMenu(rate: playback.rate, onSelected: service.setRate),
              const SizedBox(width: 8),
              _SubtitleMenu(
                source: playback.source ?? widget.source,
                selected: playback.selectedSubtitle,
                enabled: playback.subtitlesEnabled,
                onSelected: service.selectSubtitle,
              ),
              const Spacer(),
              TextButton(
                onPressed: _close,
                child: const Text(
                  'Tutup',
                  style: TextStyle(color: PilemColors.text),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildErrorPanel(PlaybackState playback, PlaybackService service) {
    return Container(
      constraints: const BoxConstraints(maxWidth: 480),
      margin: const EdgeInsets.all(24),
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: PilemColors.surface,
        borderRadius: BorderRadius.circular(PilemColors.radiusLg),
        border: Border.all(color: PilemColors.border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.error_outline,
            size: 48,
            color: PilemColors.danger,
          ),
          const SizedBox(height: 16),
          const Text(
            'Video gagal diputar',
            style: TextStyle(
              color: PilemColors.text,
              fontSize: 20,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            playback.error ?? 'Terjadi kesalahan saat memutar video.',
            textAlign: TextAlign.center,
            style: const TextStyle(color: PilemColors.textMuted, fontSize: 14),
          ),
          const SizedBox(height: 24),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              ElevatedButton(
                onPressed: () {
                  unawaited(service.retry());
                },
                child: const Text('Coba lagi'),
              ),
              const SizedBox(width: 12),
              OutlinedButton(
                onPressed: _close,
                child: const Text('Kembali'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyPanel() {
    return Container(
      constraints: const BoxConstraints(maxWidth: 480),
      margin: const EdgeInsets.all(24),
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: PilemColors.surface,
        borderRadius: BorderRadius.circular(PilemColors.radiusLg),
        border: Border.all(color: PilemColors.border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.play_circle_outline,
            size: 48,
            color: PilemColors.textMuted,
          ),
          const SizedBox(height: 16),
          Text(
            widget.source.title.title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: PilemColors.text,
              fontSize: 18,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Video belum dimulai.',
            textAlign: TextAlign.center,
            style: TextStyle(color: PilemColors.textMuted, fontSize: 14),
          ),
          const SizedBox(height: 24),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              ElevatedButton(
                onPressed: _startPlayback,
                child: const Text('Mulai memutar'),
              ),
              const SizedBox(width: 12),
              OutlinedButton(
                onPressed: _close,
                child: const Text('Kembali'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Menu pemilih kecepatan putar (0.5x–2x).
class _RateMenu extends StatelessWidget {
  const _RateMenu({required this.rate, required this.onSelected});

  final double rate;
  final ValueChanged<double> onSelected;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<double>(
      tooltip: 'Kecepatan',
      initialValue: rate,
      onSelected: onSelected,
      itemBuilder: (context) {
        return _playbackRates.map((option) {
          final label = '${option}x';
          return PopupMenuItem<double>(
            value: option,
            child: Row(
              children: [
                if (option == rate)
                  const Icon(
                    Icons.check,
                    size: 18,
                    color: PilemColors.accent,
                  )
                else
                  const SizedBox(width: 18),
                const SizedBox(width: 8),
                Text(label),
              ],
            ),
          );
        }).toList();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: PilemColors.surfaceRaised,
          borderRadius: BorderRadius.circular(PilemColors.radiusSm),
          border: Border.all(color: PilemColors.border),
        ),
        child: Text(
          '${rate}x',
          style: const TextStyle(color: PilemColors.text, fontSize: 13),
        ),
      ),
    );
  }
}

/// Menu pemilih subtitle: 'Mati' + tiap trek dari sumber putar.
class _SubtitleMenu extends StatelessWidget {
  const _SubtitleMenu({
    required this.source,
    required this.selected,
    required this.enabled,
    required this.onSelected,
  });

  final PlaybackSource source;
  final SubtitleTrack? selected;
  final bool enabled;
  final ValueChanged<SubtitleTrack?> onSelected;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<SubtitleTrack?>(
      tooltip: 'Subtitle',
      onSelected: onSelected,
      itemBuilder: (context) {
        final items = <PopupMenuEntry<SubtitleTrack?>>[
          PopupMenuItem<SubtitleTrack?>(
            value: null,
            child: Row(
              children: [
                if (!enabled)
                  const Icon(
                    Icons.check,
                    size: 18,
                    color: PilemColors.accent,
                  )
                else
                  const SizedBox(width: 18),
                const SizedBox(width: 8),
                const Text('Mati'),
              ],
            ),
          ),
        ];
        for (final track in source.subtitles) {
          final active = enabled && selected?.url == track.url;
          items.add(
            PopupMenuItem<SubtitleTrack?>(
              value: track,
              child: Row(
                children: [
                  if (active)
                    const Icon(
                      Icons.check,
                      size: 18,
                      color: PilemColors.accent,
                    )
                  else
                    const SizedBox(width: 18),
                  const SizedBox(width: 8),
                  Flexible(child: Text(track.name)),
                ],
              ),
            ),
          );
        }
        return items;
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: PilemColors.surfaceRaised,
          borderRadius: BorderRadius.circular(PilemColors.radiusSm),
          border: Border.all(color: PilemColors.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.subtitles_outlined,
              size: 18,
              color: enabled ? PilemColors.accent : PilemColors.text,
            ),
            const SizedBox(width: 6),
            Text(
              enabled && selected != null ? selected!.name : 'Subtitle',
              style: const TextStyle(color: PilemColors.text, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }
}
