/// Layar Nonton Bareng tahap 1: pintu masuk (buat/gabung ruangan),
/// lobby host (kode 6 digit, salin/bagikan, peserta, Mulai Nonton),
/// gabung dengan kode + nama tampilan, dan keadaan menunggu host.
///
/// Keputusan pemilik tahap 1: host saja yang mengendalikan pemutar,
/// maksimal 4 peserta, chat panel geser + lencana belum dibaca.
/// Film diputar tiap perangkat dari providernya sendiri; yang
/// disinkronkan hanya play/pause/posisi lewat server ruangan.
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' hide Title;

import '../app_shell.dart';
import '../data/fake_catalog_service.dart';
import '../data/repositories.dart';
import '../design/pilem_theme.dart';
import '../models/catalog.dart';
import '../services/playback_service.dart';
import '../services/remote_config.dart';
import '../services/watch_party.dart';
import '../services/watch_party_resolver.dart';
import '../widgets/poster_card.dart';
import '../widgets/watch_party_widgets.dart';
import 'player_screen.dart';

const String watchPartyNicknameSettingKey = 'watch_party_nickname';

enum _WatchPartyMode { entry, join, lobby }

class WatchPartyScreen extends ConsumerStatefulWidget {
  const WatchPartyScreen({
    super.key,
    required this.media,
    required this.resolveHostSource,
  });

  /// Film dari halaman Detail (untuk membuat ruangan sebagai host).
  final WatchPartyMedia media;

  /// Resolve sumber putar host dari Detail (sumber terbaik judul ini),
  /// mulai dari posisi 0. Null bila gagal (pesan sudah ditampilkan).
  final Future<PlaybackSource?> Function() resolveHostSource;

  @override
  ConsumerState<WatchPartyScreen> createState() => _WatchPartyScreenState();
}

class _WatchPartyScreenState extends ConsumerState<WatchPartyScreen> {
  _WatchPartyMode _mode = _WatchPartyMode.entry;
  final _nicknameController = TextEditingController();
  final _codeController = TextEditingController();
  WatchPartyController? _controller;
  bool _busy = false;
  bool _playerOpen = false;
  bool _chatOpen = false;

  /// Sumber putar perangkat ini (host: dari Detail; peserta: hasil
  /// pencarian film ruangan di provider sendiri), disiapkan di lobby
  /// supaya saat host menekan Mulai tidak menunggu muat.
  PlaybackSource? _preparedSource;
  bool _preparingSource = false;
  String? _prepareError;
  String? _preparedForMediaKey;

  @override
  void initState() {
    super.initState();
    unawaited(_loadNickname());
  }

  @override
  void dispose() {
    _controller?.removeListener(_onControllerChanged);
    _controller?.dispose();
    _nicknameController.dispose();
    _codeController.dispose();
    super.dispose();
  }

  Future<void> _loadNickname() async {
    try {
      final saved = await ref
          .read(settingsRepositoryProvider)
          .getString(watchPartyNicknameSettingKey);
      if (mounted && saved != null && saved.trim().isNotEmpty) {
        _nicknameController.text = saved.trim();
        setState(() {});
      }
    } catch (_) {}
  }

  Future<String> _serverBaseUrl() async {
    try {
      final settings = ref.read(settingsRepositoryProvider);
      final config = await RemoteConfigService(
        readSetting: settings.getString,
        writeSetting: settings.setString,
      ).load();
      return config.watchPartyUrl ?? defaultWatchPartyUrl;
    } catch (_) {
      return defaultWatchPartyUrl;
    }
  }

  String get _nickname => _nicknameController.text.trim();

  Future<void> _saveNickname() async {
    try {
      await ref
          .read(settingsRepositoryProvider)
          .setString(watchPartyNicknameSettingKey, _nickname);
    } catch (_) {}
  }

  WatchPartyController _ensureController() {
    final existing = _controller;
    if (existing != null &&
        existing.phase != WatchPartyPhase.error &&
        existing.phase != WatchPartyPhase.idle) {
      return existing;
    }
    existing?.removeListener(_onControllerChanged);
    existing?.dispose();
    final controller = WatchPartyController();
    controller.addListener(_onControllerChanged);
    _controller = controller;
    _preparedSource = null;
    _preparedForMediaKey = null;
    _prepareError = null;
    return controller;
  }

  Future<void> _createRoom() async {
    if (_busy || _nickname.isEmpty) return;
    setState(() => _busy = true);
    await _saveNickname();
    final controller = _ensureController();
    await controller.createRoom(
      baseUrl: await _serverBaseUrl(),
      nickname: _nickname,
      media: widget.media,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (controller.inRoom) {
      setState(() => _mode = _WatchPartyMode.lobby);
      unawaited(_prepareSource());
    }
  }

  Future<void> _joinRoom() async {
    if (_busy || _nickname.isEmpty || !isValidRoomCode(_codeController.text)) {
      return;
    }
    setState(() => _busy = true);
    await _saveNickname();
    final controller = _ensureController();
    await controller.joinRoom(
      baseUrl: await _serverBaseUrl(),
      code: _codeController.text.trim(),
      nickname: _nickname,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (controller.inRoom) {
      setState(() => _mode = _WatchPartyMode.lobby);
      unawaited(_prepareSource());
      _maybeOpenPlayerForStartedRoom();
    }
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final controller = _controller;
    if (controller == null) return;
    if (_mode == _WatchPartyMode.lobby && controller.media != null) {
      final key = _mediaKey(controller.media!);
      if (key != _preparedForMediaKey && !_preparingSource) {
        unawaited(_prepareSource());
      }
    }
    _maybeOpenPlayerForStartedRoom();
    setState(() {});
  }

  String _mediaKey(WatchPartyMedia media) =>
      '${media.title}|${media.year}|${media.season}|${media.episode}';

  /// Peserta yang filmnya sudah dimulai host (atau gabung terlambat)
  /// langsung masuk pemutar dan mengejar posisi ruangan.
  void _maybeOpenPlayerForStartedRoom() {
    final controller = _controller;
    if (controller == null || _playerOpen || _mode != _WatchPartyMode.lobby) {
      return;
    }
    if (!controller.inRoom || !controller.started || controller.isHost) {
      return;
    }
    if (_preparedSource == null) return; // tunggu sumber siap
    unawaited(_openPlayer());
  }

  Future<void> _prepareSource() async {
    final controller = _controller;
    if (controller == null || _preparingSource) return;
    final media = controller.media ?? widget.media;
    final key = _mediaKey(media);
    if (_preparedForMediaKey == key && _preparedSource != null) return;
    setState(() {
      _preparingSource = true;
      _prepareError = null;
    });
    PlaybackSource? source;
    try {
      source = controller.isHost
          ? await widget.resolveHostSource()
          : await _resolveParticipantSource(media);
    } catch (_) {
      source = null;
    }
    if (!mounted) return;
    setState(() {
      _preparingSource = false;
      _preparedSource = source;
      _preparedForMediaKey = key;
      _prepareError = source == null
          ? 'Film belum bisa dimuat di perangkat ini. '
                'Kamu tetap di ruangan; coba lagi sebentar lagi.'
          : null;
    });
    _maybeOpenPlayerForStartedRoom();
  }

  Future<PlaybackSource?> _resolveParticipantSource(WatchPartyMedia media) =>
      resolveWatchPartySource(ref.read(catalogServiceProvider), media);

  PlaybackSource _sourceAtRoomPosition(
    PlaybackSource source,
    WatchPartyController controller,
  ) {
    final expected = controller.expectedPositionSec();
    final resume = expected > 1
        ? Duration(milliseconds: (expected * 1000).round())
        : Duration.zero;
    return PlaybackSource(
      url: source.url,
      headers: source.headers,
      subtitles: source.subtitles,
      selectedSubtitle: source.selectedSubtitle,
      maxHeight: source.maxHeight,
      isDash: source.isDash,
      title: source.title,
      seasonNumber: source.seasonNumber,
      episodeNumber: source.episodeNumber,
      resumePosition: resume,
      availableReleases: source.availableReleases,
      activeRelease: source.activeRelease,
    );
  }

  Future<void> _openPlayer() async {
    final controller = _controller;
    final prepared = _preparedSource;
    if (controller == null || prepared == null || _playerOpen) return;
    _playerOpen = true;
    final source = _sourceAtRoomPosition(prepared, controller);
    try {
      await ref
          .read(playbackServiceProvider.notifier)
          .play(source: source, startPaused: true);
    } catch (_) {
      // Error tampil di panel pemutar; peserta tetap di ruangan.
    }
    if (!mounted) {
      _playerOpen = false;
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerScreen(
          source: source,
          autoPlay: false,
          watchParty: controller,
        ),
      ),
    );
    _playerOpen = false;
    if (mounted) setState(() {});
  }

  Future<void> _startAsHost() async {
    final controller = _controller;
    if (controller == null || !controller.isHost || _busy) return;
    if (_preparedSource == null) {
      await _prepareSource();
      if (!mounted || _preparedSource == null) return;
    }
    // Countdown disiarkan server (mulai +3 detik); host langsung masuk
    // pemutar dalam keadaan jeda di posisi 0, pemutar yang menjalankan
    // hitung mundur lalu play bersamaan dengan peserta.
    controller.sendStartCountdown(positionSec: 0);
    await _openPlayer();
  }

  Future<void> _leaveRoom({bool popScreen = true}) async {
    final controller = _controller;
    if (controller != null) await controller.leave();
    if (!mounted) return;
    setState(() {
      _mode = _WatchPartyMode.entry;
      _chatOpen = false;
      _preparedSource = null;
      _preparedForMediaKey = null;
    });
    if (popScreen) Navigator.of(context).maybePop();
  }

  void _setChatOpen(bool open) {
    setState(() => _chatOpen = open);
    _controller?.setChatPanelOpen(open);
  }

  Future<void> _copyCode() async {
    final code = _controller?.code;
    if (code == null) return;
    await Clipboard.setData(ClipboardData(text: code));
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showSuccess('Kode disalin', 'Kode ruangan ${formatRoomCode(code)}');
  }

  Future<void> _shareCode() async {
    final controller = _controller;
    final code = controller?.code;
    if (code == null) return;
    final mediaLabel = (controller?.media ?? widget.media).label;
    final text =
        'Nonton bareng yuk di Pilem: $mediaLabel. '
        'Kode ruangan: $code';
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showInfo(
          'Siap dibagikan',
          'Teks undangan disalin, tempel ke WhatsApp temanmu.',
        );
  }

  // -- Build ------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return Scaffold(
      backgroundColor: PilemColors.bg,
      body: Stack(
        children: [
          SafeArea(
            child: switch (_mode) {
              _WatchPartyMode.entry => _buildEntry(),
              _WatchPartyMode.join => _buildJoin(),
              _WatchPartyMode.lobby => _buildLobby(),
            },
          ),
          if (_mode == _WatchPartyMode.lobby && controller != null) ...[
            Positioned(
              top: 64,
              left: 0,
              right: 0,
              child: Center(
                child: WatchPartyNoticePill(controller: controller),
              ),
            ),
            Positioned.fill(
              child: WatchPartyReactionOverlay(controller: controller),
            ),
            // Panel chat geser dari kanan.
            AnimatedPositioned(
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
              top: 0,
              bottom: 0,
              right: _chatOpen ? 0 : -360,
              width: 340,
              child: _chatOpen
                  ? WatchPartyChatPanel(
                      controller: controller,
                      onClose: () => _setChatOpen(false),
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _header(String title, String subtitle, {VoidCallback? onBack}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 20, 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IconButton(
            tooltip: 'Kembali',
            onPressed: onBack ?? () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.arrow_back_rounded, color: PilemColors.text),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 6),
                Text(
                  title,
                  style: const TextStyle(
                    color: PilemColors.text,
                    fontSize: 24,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.4,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: const TextStyle(
                    color: PilemColors.textMuted,
                    fontSize: 13.5,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _nicknameField() {
    return TextField(
      key: const ValueKey('watch-party-nickname'),
      controller: _nicknameController,
      maxLength: 24,
      onChanged: (_) => setState(() {}),
      style: const TextStyle(color: PilemColors.text, fontSize: 15),
      decoration: _inputDecoration(
        label: 'Nama tampilan',
        hint: 'Mis. Mirza',
        icon: Icons.badge_outlined,
      ),
    );
  }

  InputDecoration _inputDecoration({
    required String label,
    required String hint,
    required IconData icon,
  }) {
    OutlineInputBorder border(Color color) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: color),
    );
    return InputDecoration(
      labelText: label,
      hintText: hint,
      counterText: '',
      prefixIcon: Icon(icon, color: PilemColors.accent, size: 20),
      labelStyle: const TextStyle(color: PilemColors.textMuted),
      hintStyle: const TextStyle(color: PilemColors.textMuted2),
      filled: true,
      fillColor: PilemColors.surfaceAlt,
      border: border(PilemColors.borderInput),
      enabledBorder: border(PilemColors.borderInput),
      focusedBorder: border(PilemColors.accent),
    );
  }

  Widget _errorBox(String message) {
    return Container(
      key: const ValueKey('watch-party-error'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: PilemColors.surfaceAlt,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: PilemColors.danger.withValues(alpha: 0.55)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.error_outline_rounded,
            size: 19,
            color: PilemColors.danger,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                color: PilemColors.text,
                fontSize: 13.5,
                height: 1.45,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEntry() {
    final controller = _controller;
    final showError =
        controller != null &&
        controller.phase == WatchPartyPhase.error &&
        controller.errorMessage != null;
    return ListView(
      padding: const EdgeInsets.only(bottom: 28),
      children: [
        _header(
          'Nonton Bareng',
          'Tanpa akun, cukup nama panggilan. Film diputar di HP '
              'masing-masing, yang disinkronkan hanya play, pause, '
              'dan posisinya.',
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _filmCard(widget.media, status: 'Film yang akan ditonton'),
              const SizedBox(height: 18),
              _nicknameField(),
              if (showError) ...[
                const SizedBox(height: 14),
                _errorBox(controller.errorMessage!),
              ],
              const SizedBox(height: 18),
              _entryCard(
                icon: Icons.add_circle_outline_rounded,
                title: 'Buat Ruangan',
                subtitle:
                    'Dapat kode 6 digit, bagikan ke teman, kamu jadi host',
                enabled: !_busy && _nickname.isNotEmpty,
                busy: _busy,
                onTap: _createRoom,
              ),
              const SizedBox(height: 12),
              _entryCard(
                icon: Icons.meeting_room_outlined,
                title: 'Gabung Ruangan',
                subtitle: 'Masukkan kode dari teman untuk ikut menonton',
                enabled: !_busy,
                busy: false,
                onTap: () => setState(() => _mode = _WatchPartyMode.join),
              ),
              const SizedBox(height: 16),
              const Text(
                'Maksimal 4 orang per ruangan. Hanya host yang bisa '
                'play, pause, dan geser waktu; peserta tetap bisa atur '
                'volume, kecerahan, kualitas, dan subtitle sendiri.',
                style: TextStyle(
                  color: PilemColors.textMuted,
                  fontSize: 12.5,
                  height: 1.5,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _entryCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool enabled,
    required bool busy,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: enabled ? onTap : null,
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: PilemColors.accent.withValues(
            alpha: PilemColors.buttonBackgroundOpacity,
          ),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: enabled ? PilemColors.accent : PilemColors.borderStrong,
          ),
        ),
        child: Row(
          children: [
            Icon(icon, color: PilemColors.accent, size: 28),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      color: PilemColors.text,
                      fontSize: 16.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      color: PilemColors.textMuted,
                      fontSize: 13,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            ),
            if (busy)
              const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  color: PilemColors.accent,
                ),
              )
            else
              const Icon(
                Icons.chevron_right_rounded,
                color: PilemColors.textMuted,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildJoin() {
    final controller = _controller;
    final showError =
        controller != null &&
        controller.phase == WatchPartyPhase.error &&
        controller.errorMessage != null;
    final canJoin =
        !_busy && _nickname.isNotEmpty && isValidRoomCode(_codeController.text);
    return ListView(
      padding: const EdgeInsets.only(bottom: 28),
      children: [
        _header(
          'Gabung Ruangan',
          'Masukkan kode dari temanmu',
          onBack: () => setState(() => _mode = _WatchPartyMode.entry),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const ValueKey('watch-party-code'),
                controller: _codeController,
                keyboardType: TextInputType.number,
                maxLength: 6,
                textAlign: TextAlign.center,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                onChanged: (_) => setState(() {}),
                style: const TextStyle(
                  color: PilemColors.text,
                  fontSize: 30,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 10,
                ),
                decoration: _inputDecoration(
                  label: 'Kode ruangan · 6 digit',
                  hint: '483920',
                  icon: Icons.pin_outlined,
                ),
              ),
              const SizedBox(height: 14),
              _nicknameField(),
              if (showError) ...[
                const SizedBox(height: 14),
                _errorBox(
                  controller.errorKind == WatchPartyErrorKind.roomNotFound
                      ? 'Ruangan tidak ditemukan. Cek lagi kodenya ya, '
                            'atau minta kode baru ke host. Ruangan yang '
                            'sudah kosong kodenya tidak berlaku lagi.'
                      : controller.errorMessage!,
                ),
              ],
              const SizedBox(height: 18),
              SizedBox(
                height: 52,
                child: ElevatedButton.icon(
                  onPressed: canJoin ? _joinRoom : null,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: PilemColors.accent.withValues(
                      alpha: PilemColors.buttonBackgroundOpacity,
                    ),
                    foregroundColor: PilemColors.text,
                    side: const BorderSide(color: PilemColors.accent),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                    textStyle: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  icon: _busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: PilemColors.text,
                          ),
                        )
                      : const Icon(Icons.login_rounded),
                  label: Text(_busy ? 'Menyambung…' : 'Gabung Sekarang'),
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'Tidak perlu akun. Namamu hanya tampil di ruangan ini.',
                textAlign: TextAlign.center,
                style: TextStyle(color: PilemColors.textMuted, fontSize: 12.5),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _filmCard(WatchPartyMedia media, {required String status}) {
    final metaParts = <String>[
      if (media.year != null) '${media.year}',
      media.isSeries ? 'Serial' : 'Film',
      if (media.durationSec != null && media.durationSec! > 0)
        formatDuration(media.durationSec),
    ];
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: PilemColors.surfaceAlt,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: PilemColors.border),
      ),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              width: 52,
              height: 76,
              child: media.posterUrl != null && media.posterUrl!.isNotEmpty
                  ? Image.network(
                      media.posterUrl!,
                      fit: BoxFit.cover,
                      headers: pilemImageHeaders(
                        media.posterUrl,
                        provider: media.providerHint,
                      ),
                      errorBuilder: (_, _, _) => const ColoredBox(
                        color: PilemColors.surface,
                        child: Icon(
                          Icons.movie_outlined,
                          color: PilemColors.textMuted,
                        ),
                      ),
                    )
                  : const ColoredBox(
                      color: PilemColors.surface,
                      child: Icon(
                        Icons.movie_outlined,
                        color: PilemColors.textMuted,
                      ),
                    ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  media.label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: PilemColors.text,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  metaParts.join(' · '),
                  style: const TextStyle(
                    color: PilemColors.textMuted,
                    fontSize: 12.5,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  status,
                  style: const TextStyle(
                    color: PilemColors.accent,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLobby() {
    final controller = _controller!;
    final media = controller.media ?? widget.media;
    final code = controller.code ?? '';
    final sourceStatus = _preparingSource
        ? 'Menyiapkan film di perangkat ini…'
        : _preparedSource != null
        ? 'Film siap diputar di perangkat ini'
        : 'Film belum siap di perangkat ini';
    return ListView(
      padding: const EdgeInsets.only(bottom: 28),
      children: [
        _header(
          controller.isHost ? 'Ruangan Kamu' : 'Ruang Tunggu',
          controller.isHost
              ? 'Kamu host-nya, kendali film di tanganmu'
              : 'Film mulai saat host menekan Mulai',
          onBack: () => unawaited(_leaveRoom()),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (controller.reconnecting) ...[
                _errorBox(
                  'Koneksi ke ruangan terputus, menyambung lagi… '
                  'Kamu tetap peserta yang sama.',
                ),
                const SizedBox(height: 14),
              ],
              if (controller.hostDisconnected && !controller.isHost) ...[
                _errorBox(
                  'Host terputus. Film tetap jalan; kalau host tidak '
                  'kembali, kendali pindah ke peserta terlama.',
                ),
                const SizedBox(height: 14),
              ],
              _filmCard(media, status: sourceStatus),
              if (_prepareError != null) ...[
                const SizedBox(height: 12),
                _errorBox(_prepareError!),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _preparingSource
                      ? null
                      : () => unawaited(_prepareSource()),
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Coba Muat Lagi'),
                ),
              ],
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: PilemColors.surfaceAlt,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: PilemColors.border),
                ),
                child: Column(
                  children: [
                    const Text(
                      'Kode ruangan',
                      style: TextStyle(
                        color: PilemColors.textMuted,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'Bagikan kode ini ke temanmu',
                      style: TextStyle(
                        color: PilemColors.textMuted2,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      formatRoomCode(code),
                      key: const ValueKey('watch-party-room-code'),
                      style: const TextStyle(
                        color: PilemColors.text,
                        fontSize: 44,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 6,
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Kode berlaku selama ruangan ini hidup',
                      style: TextStyle(
                        color: PilemColors.textMuted2,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _copyCode,
                            icon: const Icon(Icons.copy_rounded, size: 17),
                            label: const Text('Salin Kode'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _shareCode,
                            icon: const Icon(Icons.share_outlined, size: 17),
                            label: const Text('Bagikan'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              Text(
                'Peserta · ${controller.participants.length} dari '
                '$watchPartyMaxParticipants',
                style: const TextStyle(
                  color: PilemColors.text,
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 6),
              for (final participant in controller.participants)
                WatchPartyParticipantTile(
                  participant: participant,
                  isMe: participant.id == controller.myId,
                  statusLabel: participant.buffering
                      ? 'Buffering…'
                      : controller.started
                      ? 'Sinkron'
                      : participant.isHost
                      ? 'Siap memulai'
                      : 'Menunggu host',
                ),
              const SizedBox(height: 14),
              Row(
                children: [
                  WatchPartyChatButton(
                    controller: controller,
                    onTap: () => _setChatOpen(!_chatOpen),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      controller.isHost
                          ? 'Hanya kamu yang bisa play, pause, dan '
                                'geser waktu.'
                          : 'Chat sambil menunggu — pesan tidak disimpan.',
                      style: const TextStyle(
                        color: PilemColors.textMuted,
                        fontSize: 12.5,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              if (controller.isHost) ...[
                SizedBox(
                  height: 54,
                  child: ElevatedButton.icon(
                    key: const ValueKey('watch-party-start-btn'),
                    onPressed: _busy || _preparingSource
                        ? null
                        : () => unawaited(_startAsHost()),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: PilemColors.accent.withValues(
                        alpha: PilemColors.buttonBackgroundOpacity,
                      ),
                      foregroundColor: PilemColors.text,
                      side: const BorderSide(color: PilemColors.accent),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                      textStyle: const TextStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    icon: _preparingSource
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: PilemColors.text,
                            ),
                          )
                        : const Icon(Icons.play_arrow_rounded, size: 24),
                    label: Text(
                      controller.started ? 'Kembali ke Film' : 'Mulai Nonton',
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                const Text(
                  'Semua perangkat mulai bersamaan setelah hitung '
                  'mundur 3 detik.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: PilemColors.textMuted,
                    fontSize: 12.5,
                  ),
                ),
              ] else ...[
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: PilemColors.surfaceAlt,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: PilemColors.border),
                  ),
                  child: Row(
                    children: [
                      const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.2,
                          color: PilemColors.accent,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              controller.started
                                  ? 'Film sudah dimulai'
                                  : 'Menunggu host memulai…',
                              style: const TextStyle(
                                color: PilemColors.text,
                                fontSize: 14.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              controller.started
                                  ? 'Menyiapkan film lalu masuk pemutar '
                                        'mengejar posisi ruangan.'
                                  : '${controller.hostNickname} sedang '
                                        'menyiapkan film. Perangkatmu '
                                        'memuatnya di latar belakang.',
                              style: const TextStyle(
                                color: PilemColors.textMuted,
                                fontSize: 12.5,
                                height: 1.4,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                if (controller.started && _preparedSource != null) ...[
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 50,
                    child: ElevatedButton.icon(
                      onPressed: () => unawaited(_openPlayer()),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: PilemColors.accent.withValues(
                          alpha: PilemColors.buttonBackgroundOpacity,
                        ),
                        foregroundColor: PilemColors.text,
                        side: const BorderSide(color: PilemColors.accent),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: const Text('Masuk Pemutar'),
                    ),
                  ),
                ],
              ],
              const SizedBox(height: 18),
              TextButton.icon(
                onPressed: () => unawaited(_leaveRoom()),
                icon: const Icon(
                  Icons.logout_rounded,
                  color: PilemColors.danger,
                  size: 18,
                ),
                label: const Text(
                  'Keluar Ruangan',
                  style: TextStyle(
                    color: PilemColors.danger,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
