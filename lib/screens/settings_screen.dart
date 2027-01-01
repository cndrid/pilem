import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide Column;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_shell.dart';
import '../data/app_database.dart';
import '../data/repositories.dart';
import '../design/pilem_theme.dart';
import '../services/pusatfilm_client.dart';
import '../services/samehadaku_client.dart';
import '../services/subsource_client.dart';
import '../utils/platform_info.dart';
import '../widgets/pilem_glass.dart';
import '../widgets/poster_card.dart';

/// Versi aplikasi saat ini (sama dengan `version` di pubspec.yaml).
const String pilemCurrentVersion = '1.0.13';

/// Repo rilis GitHub Pilem (cek pembaruan manual, tanpa self-update).
const String _releasesApiUrl =
    'https://api.github.com/repos/cndrid/pilem/releases/latest';

/// Hasil cek pembaruan (dari GitHub Releases).
class UpdateCheckResult {
  const UpdateCheckResult({
    required this.latestVersion,
    required this.currentVersion,
    this.releaseNotes,
  });

  final String latestVersion;
  final String currentVersion;
  final String? releaseNotes;

  bool get hasUpdate => compareVersions(latestVersion, currentVersion) > 0;
}

/// Bandingkan dua nomor versi semver ("1.2.3"): >0 bila [a] lebih baru,
/// 0 bila sama, <0 bila [a] lebih lama. Awalan 'v' diabaikan.
int compareVersions(String a, String b) {
  List<int> parse(String v) {
    return v
        .replaceFirst(RegExp(r'^v'), '')
        .split('.')
        .map((part) => int.tryParse(part) ?? 0)
        .toList();
  }

  final left = parse(a);
  final right = parse(b);
  final length = left.length > right.length ? left.length : right.length;
  for (var i = 0; i < length; i++) {
    final l = i < left.length ? left[i] : 0;
    final r = i < right.length ? right[i] : 0;
    if (l != r) return l.compareTo(r);
  }
  return 0;
}

Future<UpdateCheckResult> _defaultCheckForUpdates() async {
  final client = HttpClient();
  try {
    final request = await client
        .getUrl(Uri.parse(_releasesApiUrl))
        .timeout(const Duration(seconds: 10));
    request.headers.set('Accept', 'application/vnd.github+json');
    request.headers.set('User-Agent', 'Pilem');
    final response = await request
        .close()
        .timeout(const Duration(seconds: 10));
    final body = await response.transform(utf8.decoder).join();
    if (response.statusCode != 200) {
      throw HttpException(
        'GitHub merespons ${response.statusCode}',
        uri: Uri.parse(_releasesApiUrl),
      );
    }
    final json = jsonDecode(body) as Map<String, dynamic>;
    final tag = (json['tag_name'] as String? ?? 'v$pilemCurrentVersion')
        .replaceFirst(RegExp(r'^v'), '');
    return UpdateCheckResult(
      latestVersion: tag,
      currentVersion: pilemCurrentVersion,
      releaseNotes: json['body'] as String?,
    );
  } finally {
    client.close();
  }
}

/// Layar Pengaturan bersih (`design.md`):
/// - Unduhan (folder, hanya Wi-Fi, batas penyimpanan).
/// - Tampilan & Lainnya (tema gelap, ukuran poster, notifikasi episode baru, bahasa).
/// - Tentang Pilem (ketuk menampilkan `Pilem by cndr.id`; ketuk 7× membuka
///   Pengaturan Lanjutan tersembunyi tanpa petunjuk di layar).
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key, this.checkForUpdates, this.onOpenBrowse});

  final Future<UpdateCheckResult> Function()? checkForUpdates;
  final VoidCallback? onOpenBrowse;

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  Future<_SettingsData>? _future;
  bool _advancedUnlocked = false;
  bool _checkingUpdate = false;
  int _versionTapCount = 0;
  Timer? _versionTapResetTimer;

  final _scrollController = ScrollController();
  final _downloadDirController = TextEditingController();
  final _pusatFilmUrlController = TextEditingController();
  final _samehadakuUrlController = TextEditingController();
  final _subSourceKeyController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  @override
  void dispose() {
    _versionTapResetTimer?.cancel();
    _scrollController.dispose();
    _downloadDirController.dispose();
    _pusatFilmUrlController.dispose();
    _samehadakuUrlController.dispose();
    _subSourceKeyController.dispose();
    super.dispose();
  }

  void _reload() {
    setState(() {
      _future = _load();
    });
  }

  Future<_SettingsData> _load() async {
    final settings = ref.read(settingsRepositoryProvider);
    final db = ref.read(appDatabaseProvider);
    final providers = await (db.select(
      db.providers,
    )..orderBy([(t) => OrderingTerm.asc(t.sortOrder)])).get();

    final pfUrl =
        await settings.getString(pusatFilmBaseUrlSettingKey) ??
        defaultPusatFilmBaseUrl;
    final shUrl =
        await settings.getString(samehadakuBaseUrlSettingKey) ??
        defaultSamehadakuBaseUrl;
    final subKey = await settings.getString(subSourceApiKeySettingKey) ?? '';

    _pusatFilmUrlController.text = pfUrl;
    _samehadakuUrlController.text = shUrl;
    _subSourceKeyController.text = subKey;

    final posterSize = await settings.getString('poster_size') ?? 'Sedang';
    ref.read(posterSizeProvider.notifier).set(posterSize);

    return _SettingsData(
      downloadDir: await settings.downloadDir,
      wifiOnly: await settings.getBool('download_wifi_only', defaultValue: true),
      storageLimit: await settings.getString('download_storage_limit') ?? '5 GB',
      posterSize: posterSize,
      notifyNewEpisode: await settings.getBool(
        'notify_new_episode',
        defaultValue: true,
      ),
      sourceMode: await settings.getString('source_mode') ?? 'Otomatis',
      pusatFilmBaseUrl: pfUrl,
      samehadakuBaseUrl: shUrl,
      subSourceApiKey: subKey,
      providers: providers,
    );
  }

  // -- Aksi Pengaturan Utama --------------------------------------------------

  Future<void> _setWifiOnly(bool value) async {
    await ref
        .read(settingsRepositoryProvider)
        .setBool('download_wifi_only', value);
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showInfo(
          'Unduhan',
          value
              ? 'Unduhan hanya lewat Wi-Fi.'
              : 'Unduhan diperbolehkan lewat data seluler.',
        );
    _reload();
  }

  Future<void> _setStorageLimit(String value) async {
    await ref
        .read(settingsRepositoryProvider)
        .setString('download_storage_limit', value);
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showInfo('Batas penyimpanan unduhan', value);
    _reload();
  }

  Future<void> _setPosterSize(String value) async {
    await ref.read(settingsRepositoryProvider).setString('poster_size', value);
    ref.read(posterSizeProvider.notifier).set(value);
    if (!mounted) return;
    ref.read(toastProvider.notifier).showInfo('Ukuran poster', value);
    _reload();
  }

  Future<void> _setNotifyNewEpisode(bool value) async {
    await ref
        .read(settingsRepositoryProvider)
        .setBool('notify_new_episode', value);
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showInfo(
          'Notifikasi episode baru',
          value ? 'Diaktifkan.' : 'Dimatikan.',
        );
    _reload();
  }

  Future<void> _changeDownloadDir(String currentDir) async {
    final controller = _downloadDirController..text = currentDir;
    String? errorText;
    final saved = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('Folder Unduhan'),
              content: SizedBox(
                width: 460,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Masukkan lokasi folder unduhan. Folder harus sudah ada.',
                      style: TextStyle(
                        fontSize: 13.5,
                        color: PilemColors.textMuted,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      key: const ValueKey('download-dir-field'),
                      controller: controller,
                      autofocus: true,
                      style: const TextStyle(color: PilemColors.text),
                      decoration: InputDecoration(
                        hintText: defaultDownloadDir(),
                        errorText: errorText,
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Batal'),
                ),
                ElevatedButton(
                  onPressed: () {
                    final path = controller.text.trim();
                    if (path.isEmpty) {
                      setDialogState(
                        () => errorText = 'Lokasi folder tidak boleh kosong.',
                      );
                      return;
                    }
                    if (!Directory(path).existsSync()) {
                      setDialogState(
                        () => errorText = 'Folder tidak ditemukan di disk.',
                      );
                      return;
                    }
                    Navigator.of(dialogContext).pop(path);
                  },
                  child: const Text('Simpan'),
                ),
              ],
            );
          },
        );
      },
    );
    if (saved == null || !mounted) return;
    await ref.read(settingsRepositoryProvider).setString('download_dir', saved);
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showSuccess('Folder unduhan diperbarui', saved);
    _reload();
  }

  // -- Tentang Pilem & 7-Ketuk Tersembunyi ------------------------------------

  void _onVersionTap() {
    if (_advancedUnlocked) {
      ref
          .read(toastProvider.notifier)
          .showInfo('Tentang Pilem', 'Pilem by cndr.id');
      return;
    }
    _versionTapCount++;
    _versionTapResetTimer?.cancel();
    _versionTapResetTimer = Timer(const Duration(seconds: 3), () {
      _versionTapCount = 0;
    });

    if (_versionTapCount >= 7) {
      _versionTapCount = 0;
      _versionTapResetTimer?.cancel();
      setState(() => _advancedUnlocked = true);
      ref
          .read(toastProvider.notifier)
          .showSuccess('Pengaturan Lanjutan', 'Pengaturan Lanjutan terbuka.');
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scrollController.hasClients) {
          unawaited(
            _scrollController.animateTo(
              _scrollController.position.maxScrollExtent,
              duration: const Duration(milliseconds: 350),
              curve: Curves.easeOut,
            ),
          );
        }
      });
    } else if (_versionTapCount >= 4) {
      final remaining = 7 - _versionTapCount;
      ref
          .read(toastProvider.notifier)
          .showInfo(
            'Pilem by cndr.id',
            '$remaining ketukan lagi untuk membuka Pengaturan Lanjutan.',
          );
    } else {
      ref
          .read(toastProvider.notifier)
          .showInfo('Tentang Pilem', 'Pilem by cndr.id');
    }
  }

  // -- Aksi Pengaturan Lanjutan -----------------------------------------------

  Future<void> _setSourceMode(String mode) async {
    await ref.read(settingsRepositoryProvider).setString('source_mode', mode);
    if (!mounted) return;
    ref.read(toastProvider.notifier).showInfo('Mode sumber', mode);
    _reload();
  }

  Future<void> _toggleProvider(ProviderRow row, bool enabled) async {
    final db = ref.read(appDatabaseProvider);
    await (db.update(
      db.providers,
    )..where((t) => t.providerKey.equals(row.providerKey))).write(
      ProvidersCompanion(
        enabled: Value(enabled),
        updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
    await ref.read(cacheRepositoryProvider).purgeNamespace('homepage');
    await ref.read(cacheRepositoryProvider).purgeNamespace('search');
    if (!mounted) return;
    _reload();
  }

  Future<void> _savePusatFilmUrl() async {
    final raw = _pusatFilmUrlController.text.trim();
    final normalized = normalizePusatFilmBaseUrl(raw);
    if (normalized == null) {
      ref
          .read(toastProvider.notifier)
          .showWarning('Alamat tidak valid', 'Masukkan alamat URL yang benar.');
      return;
    }
    await ref
        .read(settingsRepositoryProvider)
        .setString(pusatFilmBaseUrlSettingKey, normalized);
    await ref.read(cacheRepositoryProvider).purgeNamespace('homepage');
    await ref.read(cacheRepositoryProvider).purgeNamespace('search');
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showSuccess('Alamat server disimpan', normalized);
    _reload();
  }

  Future<void> _saveSamehadakuUrl() async {
    final raw = _samehadakuUrlController.text.trim();
    final normalized = normalizeSamehadakuBaseUrl(raw);
    if (normalized == null) {
      ref
          .read(toastProvider.notifier)
          .showWarning('Alamat tidak valid', 'Masukkan alamat URL yang benar.');
      return;
    }
    await ref
        .read(settingsRepositoryProvider)
        .setString(samehadakuBaseUrlSettingKey, normalized);
    await ref.read(cacheRepositoryProvider).purgeNamespace('homepage');
    await ref.read(cacheRepositoryProvider).purgeNamespace('search');
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showSuccess('Alamat server anime disimpan', normalized);
    _reload();
  }

  Future<void> _saveSubSourceKey() async {
    final key = _subSourceKeyController.text.trim();
    await ref
        .read(settingsRepositoryProvider)
        .setString(subSourceApiKeySettingKey, key);
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showSuccess(
          'API Key SubSource',
          key.isEmpty ? 'API key dihapus.' : 'API key tersimpan.',
        );
    _reload();
  }

  Future<void> _checkUpdates() async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);
    try {
      final checker = widget.checkForUpdates ?? _defaultCheckForUpdates;
      final result = await checker();
      if (!mounted) return;
      if (!result.hasUpdate) {
        ref
            .read(toastProvider.notifier)
            .showSuccess(
              'Sudah versi terbaru',
              'Pilem v${result.currentVersion} adalah versi terbaru.',
            );
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('Pembaruan tersedia: v${result.latestVersion}'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (result.releaseNotes != null &&
                    result.releaseNotes!.trim().isNotEmpty) ...[
                  Text(
                    result.releaseNotes!.trim(),
                    style: const TextStyle(color: PilemColors.text),
                  ),
                  const SizedBox(height: 12),
                ],
                const Text(
                  'Unduh rilis terbaru secara manual dari GitHub (tanpa self-update).',
                  style: TextStyle(fontSize: 13, color: PilemColors.textMuted),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Tutup'),
            ),
          ],
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .showWarning(
            'Gagal memeriksa pembaruan',
            'Periksa koneksi internet lalu coba lagi.',
          );
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  Future<void> _clearCache() async {
    await ref.read(cacheRepositoryProvider).purgeAll();
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showSuccess('Cache dibersihkan', 'Semua cache katalog dihapus.');
  }

  Future<void> _clearHistory() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Bersihkan Riwayat'),
        content: const Text(
          'Hapus seluruh riwayat tontonan dan daftar Lanjut Nonton?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: PilemColors.danger,
              foregroundColor: PilemColors.text,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Hapus'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    await ref.read(watchHistoryRepositoryProvider).clearHistory();
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showSuccess('Riwayat dibersihkan', 'Riwayat tontonan telah kosong.');
  }

  // -- Build ------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final compact = isCompactLayout(context);
    final padX = compact ? 18.0 : 36.0;

    return FutureBuilder<_SettingsData>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final data = snapshot.data;
        if (data == null) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Pengaturan belum bisa dimuat.',
                  style: TextStyle(color: PilemColors.textMuted),
                ),
                const SizedBox(height: 12),
                ElevatedButton(
                  onPressed: _reload,
                  child: const Text('Coba Lagi'),
                ),
              ],
            ),
          );
        }

        return Material(
          color: PilemColors.bg,
          child: SafeArea(
            bottom: false,
            child: SingleChildScrollView(
            controller: _scrollController,
            padding: EdgeInsets.fromLTRB(
              padX,
              compact ? 16 : 28,
              padX,
              compact ? 116 : 48,
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Pengaturan',
                      style: TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.4,
                        color: PilemColors.text,
                      ),
                    ),
                    const SizedBox(height: 18),

                    // ===== TENTANG PILEM DI ATAS (design (1).md §6) =====
                    // Ketuk 1-3x: toast "Pilem by cndr.id"; ketuk 7x: buka Pengaturan Lanjutan.
                    PilemGlassCard(
                      borderRadius: 22,
                      blur: true,
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          key: const ValueKey('about-pilem-tile'),
                          onTap: _onVersionTap,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 24,
                            ),
                            child: Column(
                              children: [
                                Container(
                                  width: 68,
                                  height: 68,
                                  decoration: BoxDecoration(
                                    color: PilemColors.bg.withValues(
                                      alpha: 0.5,
                                    ),
                                    borderRadius: BorderRadius.circular(20),
                                    border: Border.all(
                                      color: Colors.white.withValues(
                                        alpha: 0.12,
                                      ),
                                    ),
                                  ),
                                  alignment: Alignment.center,
                                  child: const PilemBrandLogo(size: 42),
                                ),
                                const SizedBox(height: 14),
                                const Text(
                                  'Pilem',
                                  style: TextStyle(
                                    fontSize: 20,
                                    fontWeight: FontWeight.w800,
                                    color: PilemColors.text,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                const Text(
                                  'Versi $pilemCurrentVersion · Nonton film & serial favoritmu',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: PilemColors.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 22),

                    // ===== UNDUHAN =====
                    const _SectionHeader('UNDUHAN'),
                    _MenuCard(
                      children: [
                        _MenuTapRow(
                          icon: Icons.folder_outlined,
                          title: 'Folder unduhan',
                          subtitle: data.downloadDir,
                          onTap: () => unawaited(
                            _changeDownloadDir(data.downloadDir),
                          ),
                        ),
                        _MenuSwitchRow(
                          icon: Icons.wifi_rounded,
                          title: 'Unduh hanya lewat Wi-Fi',
                          subtitle: 'Hemat kuota data seluler',
                          value: data.wifiOnly,
                          onChanged: (v) => unawaited(_setWifiOnly(v)),
                        ),
                        _MenuSegmentedRow(
                          icon: Icons.download_rounded,
                          title: 'Batas penyimpanan unduhan',
                          subtitle: 'Unduhan terlama terhapus bila penuh',
                          options: const [
                            '2 GB',
                            '5 GB',
                            '10 GB',
                            'Tanpa batas',
                          ],
                          selected: data.storageLimit,
                          onSelected: (v) => unawaited(_setStorageLimit(v)),
                        ),
                      ],
                    ),

                    const SizedBox(height: 22),

                    // ===== TAMPILAN & LAINNYA =====
                    const _SectionHeader('TAMPILAN & LAINNYA'),
                    _MenuCard(
                      children: [
                        _MenuSwitchRow(
                          icon: Icons.dark_mode_outlined,
                          title: 'Tema gelap',
                          subtitle: 'Nyaman untuk nonton malam hari',
                          value: true,
                          onChanged: (_) {
                            ref
                                .read(toastProvider.notifier)
                                .showInfo(
                                  'Tema gelap',
                                  'Pilem menggunakan tema gelap tunggal.',
                                );
                          },
                        ),
                        _MenuSegmentedRow(
                          icon: Icons.grid_view_rounded,
                          title: 'Ukuran poster',
                          options: const ['Kecil', 'Sedang', 'Besar'],
                          selected: data.posterSize,
                          onSelected: (v) => unawaited(_setPosterSize(v)),
                        ),
                        _MenuSwitchRow(
                          icon: Icons.notifications_none_rounded,
                          title: 'Notifikasi episode baru',
                          subtitle: 'Untuk serial di Watchlist',
                          value: data.notifyNewEpisode,
                          onChanged: (v) => unawaited(_setNotifyNewEpisode(v)),
                        ),
                        _MenuTapRow(
                          icon: Icons.language_rounded,
                          title: 'Bahasa antarmuka',
                          trailingValue: 'Indonesia',
                          onTap: () {
                            ref
                                .read(toastProvider.notifier)
                                .showInfo(
                                  'Bahasa antarmuka',
                                  'Bahasa Indonesia aktif.',
                                );
                          },
                        ),
                        _MenuTapRow(
                          icon: Icons.delete_outline_rounded,
                          title: 'Hapus riwayat tontonan',
                          subtitle: 'Lanjut Nonton dikosongkan',
                          onTap: () => unawaited(_clearHistory()),
                        ),
                      ],
                    ),

                    // ===== PENGATURAN LANJUTAN (TERSEMBUNYI) =====
                    if (_advancedUnlocked) ...[
                      const SizedBox(height: 24),
                      const _SectionHeader(
                        'PENGATURAN LANJUTAN',
                        color: PilemColors.danger,
                      ),
                      _MenuCard(
                        borderColor: PilemColors.danger.withValues(alpha: 0.35),
                        children: [
                          _MenuSegmentedRow(
                            icon: Icons.tune_rounded,
                            title: 'Mode sumber',
                            subtitle:
                                'Otomatis memilih sumber terbaik sesuai kategori judul.',
                            options: const ['Otomatis', 'Manual'],
                            selected: data.sourceMode,
                            onSelected: (v) => unawaited(_setSourceMode(v)),
                          ),
                          if (data.sourceMode == 'Manual')
                            for (final row in data.providers.where(
                              (p) => const [
                                'pusatfilm21',
                                'hdplay4u',
                                'samehadaku',
                                'moviebox',
                              ].contains(p.providerKey),
                            ))
                                _MenuSwitchRow(
                                  switchKey: ValueKey(
                                    'provider-switch-${row.providerKey}',
                                  ),
                                  icon: Icons.dns_outlined,
                                  title: row.displayName,
                                  subtitle: row.lastError ?? 'Aktif di katalog',
                                  value: row.enabled,
                                  onChanged: (v) =>
                                      unawaited(_toggleProvider(row, v)),
                                ),
                          _MenuInputRow(
                            fieldKey: const ValueKey('pusatfilm-domain-field'),
                            saveKey: const ValueKey('pusatfilm-domain-save-btn'),
                            icon: Icons.dns_rounded,
                            title: 'Alamat server film Indonesia',
                            subtitle: 'Ubah bila domain pindah',
                            controller: _pusatFilmUrlController,
                            hint: defaultPusatFilmBaseUrl,
                            onSave: () => unawaited(_savePusatFilmUrl()),
                          ),
                          _MenuInputRow(
                            fieldKey: const ValueKey('samehadaku-domain-field'),
                            saveKey: const ValueKey(
                              'samehadaku-domain-save-btn',
                            ),
                            icon: Icons.dns_rounded,
                            title: 'Alamat server anime',
                            subtitle: 'Ubah bila domain pindah',
                            controller: _samehadakuUrlController,
                            hint: defaultSamehadakuBaseUrl,
                            onSave: () => unawaited(_saveSamehadakuUrl()),
                          ),
                          _MenuInputRow(
                            fieldKey: const ValueKey('subsource-key-field'),
                            saveKey: const ValueKey('subsource-key-save-btn'),
                            icon: Icons.subtitles_outlined,
                            title: 'SubSource API Key',
                            subtitle: 'Untuk pencarian & unduh subtitle online',
                            controller: _subSourceKeyController,
                            hint: 'Masukkan API key SubSource…',
                            obscureText: true,
                            onSave: () => unawaited(_saveSubSourceKey()),
                          ),
                          Padding(
                            padding: const EdgeInsets.all(14),
                            child: Wrap(
                              spacing: 10,
                              runSpacing: 10,
                              children: [
                                OutlinedButton.icon(
                                  onPressed: _checkingUpdate
                                      ? null
                                      : () => unawaited(_checkUpdates()),
                                  icon: const Icon(
                                    Icons.system_update_alt_rounded,
                                    size: 17,
                                  ),
                                  label: Text(
                                    _checkingUpdate
                                        ? 'Memeriksa…'
                                        : 'Periksa Pembaruan',
                                  ),
                                ),
                                OutlinedButton.icon(
                                  onPressed: () => unawaited(_clearCache()),
                                  icon: const Icon(
                                    Icons.cleaning_services_outlined,
                                    size: 17,
                                  ),
                                  label: const Text('Bersihkan Cache'),
                                ),
                                OutlinedButton.icon(
                                  onPressed: () => unawaited(_clearHistory()),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: PilemColors.danger,
                                    side: BorderSide(
                                      color: PilemColors.danger.withValues(
                                        alpha: 0.45,
                                      ),
                                    ),
                                  ),
                                  icon: const Icon(
                                    Icons.delete_outline_rounded,
                                    size: 17,
                                  ),
                                  label: const Text('Bersihkan Riwayat'),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
        );
      },
    );
  }
}

class _SettingsData {
  const _SettingsData({
    required this.downloadDir,
    required this.wifiOnly,
    required this.storageLimit,
    required this.posterSize,
    required this.notifyNewEpisode,
    required this.sourceMode,
    required this.pusatFilmBaseUrl,
    required this.samehadakuBaseUrl,
    required this.subSourceApiKey,
    required this.providers,
  });

  final String downloadDir;
  final bool wifiOnly;
  final String storageLimit;
  final String posterSize;
  final bool notifyNewEpisode;
  final String sourceMode;
  final String pusatFilmBaseUrl;
  final String samehadakuBaseUrl;
  final String subSourceApiKey;
  final List<ProviderRow> providers;
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.text, {this.color = PilemColors.textMuted2});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.9,
          color: color,
        ),
      ),
    );
  }
}

class _MenuCard extends StatelessWidget {
  const _MenuCard({required this.children, this.borderColor});

  final List<Widget> children;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: PilemColors.surface.withValues(alpha: 0.56),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: borderColor ?? Colors.white.withValues(alpha: 0.10),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        child: Column(
          children: [
            for (var i = 0; i < children.length; i++) ...[
              children[i],
              if (i < children.length - 1)
                const Divider(
                  height: 1,
                  thickness: 1,
                  color: PilemColors.border,
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _LeadingIconBadge extends StatelessWidget {
  const _LeadingIconBadge(this.icon);

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        color: PilemColors.accentSoft,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(icon, size: 18, color: PilemColors.accent),
    );
  }
}

class _MenuTapRow extends StatelessWidget {
  const _MenuTapRow({
    required this.icon,
    required this.title,
    required this.onTap,
    this.subtitle,
    this.trailingValue,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final String? trailingValue;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            _LeadingIconBadge(icon),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: PilemColors.text,
                    ),
                  ),
                  if (subtitle != null && subtitle!.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: PilemColors.textMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (trailingValue != null) ...[
              const SizedBox(width: 8),
              Text(
                trailingValue!,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: PilemColors.textMuted,
                ),
              ),
            ],
            const SizedBox(width: 6),
            const Icon(
              Icons.chevron_right_rounded,
              size: 19,
              color: PilemColors.textMuted2,
            ),
          ],
        ),
      ),
    );
  }
}

class _MenuSwitchRow extends StatelessWidget {
  const _MenuSwitchRow({
    required this.icon,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.switchKey,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;
  final Key? switchKey;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
      child: Row(
        children: [
          _LeadingIconBadge(icon),
          const SizedBox(width: 13),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: PilemColors.text,
                  ),
                ),
                if (subtitle != null && subtitle!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      color: PilemColors.textMuted,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          Switch(key: switchKey, value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}

class _MenuSegmentedRow extends StatelessWidget {
  const _MenuSegmentedRow({
    required this.icon,
    required this.title,
    required this.options,
    required this.selected,
    required this.onSelected,
    this.subtitle,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final List<String> options;
  final String selected;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _LeadingIconBadge(icon),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: PilemColors.text,
                      ),
                    ),
                    if (subtitle != null && subtitle!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        style: const TextStyle(
                          fontSize: 12,
                          color: PilemColors.textMuted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              for (var i = 0; i < options.length; i++) ...[
                Expanded(
                  child: Material(
                    color: selected == options[i]
                        ? PilemColors.accent
                        : Colors.white.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(11),
                    child: InkWell(
                      onTap: () => onSelected(options[i]),
                      borderRadius: BorderRadius.circular(11),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          vertical: 9,
                          horizontal: 6,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(11),
                          border: Border.all(
                            color: selected == options[i]
                                ? PilemColors.accent
                                : PilemColors.border,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          options[i],
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: selected == options[i]
                                ? PilemColors.onAccent
                                : PilemColors.text,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (i < options.length - 1) const SizedBox(width: 7),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _MenuInputRow extends StatelessWidget {
  const _MenuInputRow({
    required this.icon,
    required this.title,
    required this.controller,
    required this.hint,
    required this.onSave,
    this.subtitle,
    this.obscureText = false,
    this.fieldKey,
    this.saveKey,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final TextEditingController controller;
  final String hint;
  final VoidCallback onSave;
  final bool obscureText;
  final Key? fieldKey;
  final Key? saveKey;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _LeadingIconBadge(icon),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: PilemColors.text,
                      ),
                    ),
                    if (subtitle != null && subtitle!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        style: const TextStyle(
                          fontSize: 12,
                          color: PilemColors.textMuted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 11),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: fieldKey,
                  controller: controller,
                  obscureText: obscureText,
                  style: const TextStyle(
                    fontSize: 13,
                    color: PilemColors.text,
                  ),
                  decoration: InputDecoration(
                    hintText: hint,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 11,
                    ),
                    filled: true,
                    fillColor: PilemColors.bg.withValues(alpha: 0.65),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ElevatedButton(
                key: saveKey,
                onPressed: onSave,
                style: ElevatedButton.styleFrom(
                  backgroundColor: PilemColors.accent,
                  foregroundColor: PilemColors.onAccent,
                  minimumSize: const Size(0, 42),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(11),
                  ),
                  textStyle: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                child: const Text('Simpan'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
