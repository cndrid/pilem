import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide Column;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_shell.dart';
import '../data/app_database.dart';
import '../data/repositories.dart';
import '../design/pilem_theme.dart';
import '../models/audio_preferences.dart';
import '../models/subtitle_style.dart';
import '../services/pusatfilm_client.dart';
import '../services/samehadaku_client.dart';
import '../services/subsource_client.dart';
import '../widgets/subtitle_settings_panel.dart';

/// Versi aplikasi saat ini (sama dengan `version` di pubspec.yaml).
const String pilemCurrentVersion = '0.1.0';

/// Repo rilis GitHub Pilem (cek pembaruan manual, M0 tanpa self-update).
const String _releasesApiUrl =
    'https://api.github.com/repos/cndrid/pilem/releases/latest';

/// Hasil cek pembaruan (dari GitHub Releases).
class UpdateCheckResult {
  const UpdateCheckResult({
    required this.latestVersion,
    required this.currentVersion,
    this.releaseNotes,
  });

  /// Versi terbaru di GitHub (tag tanpa awalan 'v').
  final String latestVersion;

  /// Versi aplikasi yang sedang jalan.
  final String currentVersion;

  /// Catatan rilis, bila ada.
  final String? releaseNotes;

  /// true bila ada versi yang lebih baru dari [currentVersion].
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

/// Cek pembaruan default: GET rilis terbaru GitHub `cndrid/pilem`.
///
/// Melempar bila jaringan gagal / respons bukan 200 — pemanggil
/// menampilkan toast, bukan crash. M0 TANPA self-update: bila ada versi
/// baru, pengguna hanya diberi tahu (unduh manual dari GitHub).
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

/// Layar Pengaturan (S11/S18/S24, alur F08, PRD §5.6).
///
/// 4 tab: Umum, Sumber Konten, Tampilan, Perawatan. Semua perubahan
/// tersimpan otomatis (tanpa tombol Simpan).
///
/// Wiring integrasi (app_shell/main):
/// - Tidak ada callback wajib. Layar ini membaca/menulis langsung lewat
///   [SettingsRepository], [CacheRepository], [WatchHistoryRepository],
///   dan tabel `providers` (via [appDatabaseProvider] — belum ada
///   ProvidersRepository di lib/data; bila nanti dibuat, pindahkan
///   baca/tulis provider ke sana).
/// - [checkForUpdates]: pemeriksa pembaruan yang bisa di-inject (dipakai
///   tes supaya tidak memanggil jaringan nyata). Bila null, dipakai
///   [_defaultCheckForUpdates] (GET api.github.com).
/// - Provider yang dimatikan di tab Sumber Konten hilang dari pencarian:
///   integrasi pencarian (worker provider) HANYA memakai provider dengan
///   `enabled = 1` di tabel `providers`.
/// - [onOpenBrowse]: dipanggil dari tombol "Jelajahi Katalog" bila ada.
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key, this.checkForUpdates, this.onOpenBrowse});

  /// Pemeriksa pembaruan (injectable untuk tes).
  final Future<UpdateCheckResult> Function()? checkForUpdates;

  /// Dipanggil dari tombol "Jelajahi Katalog" (opsional).
  final VoidCallback? onOpenBrowse;

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  Future<_SettingsData>? _future;
  bool _checkingUpdate = false;

  /// Controller kolom path folder unduhan (dibuat sekali, dipakai tiap
  /// dialog dibuka). JANGAN dibuat lokal di [_changeDownloadDir] lalu
  /// di-dispose setelah showDialog kembali: Future showDialog selesai
  /// saat pop dipanggil, sementara subtree dialog masih terpasang selama
  /// animasi keluar — dispose di titik itu membuat TextField memakai
  /// controller yang sudah di-dispose (crash "used after being disposed").
  final _downloadDirController = TextEditingController();
  final _subSourceKeyController = TextEditingController();
  final _pusatFilmBaseUrlController = TextEditingController();
  final _samehadakuBaseUrlController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 5, vsync: this);
    _future = _load();
  }

  @override
  void dispose() {
    _tabController.dispose();
    _downloadDirController.dispose();
    _subSourceKeyController.dispose();
    _pusatFilmBaseUrlController.dispose();
    _samehadakuBaseUrlController.dispose();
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
    await ref.read(subtitleStyleProvider.notifier).loadFrom(settings);
    await ref
        .read(preferredAudioLanguageProvider.notifier)
        .loadFrom(settings);
    final providers = await (db.select(
      db.providers,
    )..orderBy([(t) => OrderingTerm.asc(t.sortOrder)])).get();
    return _SettingsData(
      downloadDir: await settings.downloadDir,
      autoUpdate: await settings.getBool('auto_update', defaultValue: true),
      activeTheme: await settings.activeTheme,
      subSourceApiKey: await settings.getString(subSourceApiKeySettingKey) ?? '',
      pusatFilmBaseUrl:
          await settings.getString(pusatFilmBaseUrlSettingKey) ?? '',
      samehadakuBaseUrl:
          await settings.getString(samehadakuBaseUrlSettingKey) ?? '',
      preferredAudioLanguage: ref.read(preferredAudioLanguageProvider),
      providers: providers,
    );
  }

  Future<void> _setPreferredAudioLanguage(String code) async {
    await ref
        .read(preferredAudioLanguageProvider.notifier)
        .setLanguage(code, repo: ref.read(settingsRepositoryProvider));
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showSuccess(
          'Bahasa audio default diubah',
          'Prioritas audio: ${audioLanguageOptionLabel(code)}.',
        );
    _reload();
  }

  Future<void> _setAutoUpdate(bool value) async {
    await ref.read(settingsRepositoryProvider).setBool('auto_update', value);
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showSuccess(
          'Pembaruan otomatis ${value ? 'diaktifkan' : 'dimatikan'}',
          value
              ? 'Pilem memeriksa versi baru saat dibuka.'
              : 'Pilem tidak lagi memeriksa versi baru otomatis.',
        );
    _reload();
  }

  Future<void> _changeDownloadDir(String currentDir) async {
    final controller = _downloadDirController..text = currentDir;
    // Dideklarasi di luar builder dialog supaya pesan error tidak hilang
    // saat StatefulBuilder membangun ulang isinya.
    String? errorText;
    final saved = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('Folder Unduhan'),
              content: SizedBox(
                width: 480,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Masukkan path folder unduhan. Folder harus sudah ada.',
                      style: TextStyle(
                        fontSize: 14,
                        color: PilemColors.textMuted,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: controller,
                      autofocus: true,
                      style: const TextStyle(color: PilemColors.text),
                      decoration: InputDecoration(
                        hintText: r'C:\Users\Nama\Documents\Unduhan Pilem',
                        errorText: errorText,
                      ),
                      onSubmitted: (_) => _submitDownloadDir(
                        dialogContext,
                        controller.text,
                        setDialogState,
                        (error) => errorText = error,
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
                  onPressed: () => _submitDownloadDir(
                    dialogContext,
                    controller.text,
                    setDialogState,
                    (error) => errorText = error,
                  ),
                  child: const Text('Simpan'),
                ),
              ],
            );
          },
        );
      },
    );
    // Controller TIDAK di-dispose di sini (milik state, hidup selama
    // layar hidup — lihat _downloadDirController).
    if (saved == null || !mounted) return;
    await ref.read(settingsRepositoryProvider).setString('download_dir', saved);
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showSuccess('Folder unduhan diubah', 'Unduhan disimpan di $saved.');
    _reload();
  }

  /// Validasi + simpan path folder dari dialog. Bila tidak valid, dialog
  /// tetap terbuka dengan pesan error; bila valid, dialog ditutup dengan
  /// path sebagai hasil.
  void _submitDownloadDir(
    BuildContext dialogContext,
    String rawPath,
    StateSetter setDialogState,
    void Function(String? error) setError,
  ) {
    final path = rawPath.trim();
    if (path.isEmpty) {
      setDialogState(() => setError('Path folder tidak boleh kosong.'));
      return;
    }
    if (!Directory(path).existsSync()) {
      setDialogState(
        () => setError('Folder tidak ditemukan. Periksa kembali path-nya.'),
      );
      return;
    }
    Navigator.of(dialogContext).pop(path);
  }

  Future<void> _editSubSourceApiKey(String currentKey) async {
    final controller = _subSourceKeyController..text = currentKey;
    final saved = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('SubSource API Key'),
          content: SizedBox(
            width: 480,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Dipakai pada menu Unduh Subtitle di dalam pemutar '
                  '(subsource.net) agar pengguna dapat mencari dan memilih '
                  'subtitle secara manual. Kosongkan untuk menonaktifkan.',
                  style: TextStyle(fontSize: 13, color: PilemColors.textMuted),
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('subsource-key-field'),
                  controller: controller,
                  autofocus: true,
                  style: const TextStyle(color: PilemColors.text),
                  decoration: const InputDecoration(
                    hintText: 'Masukkan X-API-Key SubSource',
                  ),
                  onSubmitted: (_) =>
                      Navigator.of(dialogContext).pop(controller.text.trim()),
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
              key: const ValueKey('subsource-key-save-btn'),
              onPressed: () =>
                  Navigator.of(dialogContext).pop(controller.text.trim()),
              child: const Text('Simpan'),
            ),
          ],
        );
      },
    );
    if (saved == null || !mounted) return;
    await ref
        .read(settingsRepositoryProvider)
        .setString(subSourceApiKeySettingKey, saved);
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showSuccess(
          saved.isEmpty
              ? 'SubSource API Key dihapus'
              : 'SubSource API Key disimpan',
          saved.isEmpty
              ? 'Pencarian SubSource dinonaktifkan.'
              : 'Siap dipakai lewat menu Unduh Subtitle di pemutar.',
        );
    _reload();
  }

  /// Provider M1 (Dramachi, BDIX, Addons): belum tersedia di M0.
  static bool _isM1Provider(String providerKey) {
    return providerKey != 'pusatfilm21' &&
        providerKey != 'samehadaku' &&
        providerKey != 'moviebox' &&
        providerKey != '4khdhub';
  }

  Future<void> _editProviderBaseUrl({
    required String providerName,
    required String settingKey,
    required String currentUrl,
    required String defaultUrl,
    required TextEditingController controller,
    required String fieldKey,
    required String saveKey,
  }) async {
    controller.text = normalizePusatFilmBaseUrl(currentUrl) ?? defaultUrl;
    String? errorText;

    void submit(BuildContext dialogContext, StateSetter setDialogState) {
      final raw = controller.text.trim();
      if (raw.isEmpty) {
        Navigator.of(dialogContext).pop('');
        return;
      }
      final normalized = normalizePusatFilmBaseUrl(raw);
      if (normalized == null) {
        setDialogState(
          () => errorText =
              'Alamat tidak valid. Gunakan format https://domain-anda.com',
        );
        return;
      }
      Navigator.of(dialogContext).pop(normalized);
    }

    final saved = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: Text('Domain $providerName'),
              content: SizedBox(
                width: 480,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Ganti alamat dasar bila domain $providerName berubah. '
                      'Kosongkan untuk kembali ke default ($defaultUrl).',
                      style: const TextStyle(
                        fontSize: 13,
                        color: PilemColors.textMuted,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      key: ValueKey(fieldKey),
                      controller: controller,
                      autofocus: true,
                      style: const TextStyle(color: PilemColors.text),
                      decoration: InputDecoration(
                        hintText: defaultUrl,
                        errorText: errorText,
                      ),
                      onSubmitted: (_) => submit(dialogContext, setDialogState),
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
                  key: ValueKey(saveKey),
                  onPressed: () => submit(dialogContext, setDialogState),
                  child: const Text('Simpan'),
                ),
              ],
            );
          },
        );
      },
    );
    if (saved == null || !mounted) return;
    await ref.read(settingsRepositoryProvider).setString(settingKey, saved);
    final cache = ref.read(cacheRepositoryProvider);
    await cache.purgeNamespace('search');
    await cache.purgeNamespace('homepage');
    await cache.purgeNamespace('details');
    if (!mounted) return;
    final activeDomain = saved.isEmpty ? defaultUrl : saved;
    ref
        .read(toastProvider.notifier)
        .showSuccess(
          saved.isEmpty
              ? 'Domain $providerName direset ke default'
              : 'Domain $providerName disimpan',
          'Alamat aktif: $activeDomain',
        );
    _reload();
  }

  Future<void> _editPusatFilmBaseUrl(String currentUrl) {
    return _editProviderBaseUrl(
      providerName: 'PusatFilm21',
      settingKey: pusatFilmBaseUrlSettingKey,
      currentUrl: effectivePusatFilmBaseUrl(currentUrl),
      defaultUrl: defaultPusatFilmBaseUrl,
      controller: _pusatFilmBaseUrlController,
      fieldKey: 'pusatfilm-domain-field',
      saveKey: 'pusatfilm-domain-save-btn',
    );
  }

  Future<void> _editSamehadakuBaseUrl(String currentUrl) {
    return _editProviderBaseUrl(
      providerName: 'Samehadaku',
      settingKey: samehadakuBaseUrlSettingKey,
      currentUrl: effectiveSamehadakuBaseUrl(currentUrl),
      defaultUrl: defaultSamehadakuBaseUrl,
      controller: _samehadakuBaseUrlController,
      fieldKey: 'samehadaku-domain-field',
      saveKey: 'samehadaku-domain-save-btn',
    );
  }

  Future<void> _setProviderEnabled(ProviderRow row, bool enabled) async {
    final db = ref.read(appDatabaseProvider);
    final now = DateTime.now().millisecondsSinceEpoch;
    await (db.update(
      db.providers,
    )..where((t) => t.providerKey.equals(row.providerKey))).write(
      ProvidersCompanion(
        enabled: Value(enabled),
        updatedAt: Value(now),
      ),
    );
    // Bila provider aktif dimatikan, pindah ke provider aktif pertama
    // yang masih aktif (supaya pencarian tetap punya sumber).
    final settings = ref.read(settingsRepositoryProvider);
    final activeKey = await settings.activeProvider;
    if (!enabled && row.providerKey == activeKey) {
      final enabledRows = await (db.select(
        db.providers,
      )..orderBy([(t) => OrderingTerm.asc(t.sortOrder)])).get();
      final fallback = enabledRows
          .where((r) => r.enabled)
          .map((r) => r.providerKey)
          .firstOrNull ?? 'moviebox';
      await settings.setString('active_provider', fallback);
      ref.read(activeProviderProvider.notifier).set(fallback);
    }
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showSuccess(
          'Provider ${row.displayName} ${enabled ? 'diaktifkan' : 'dimatikan'}',
          enabled
              ? '${row.displayName} kembali muncul di pencarian.'
              : '${row.displayName} tidak lagi muncul di pencarian.',
        );
    _reload();
  }

  Future<void> _checkForUpdates() async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);
    try {
      final check = widget.checkForUpdates ?? _defaultCheckForUpdates;
      final result = await check();
      await ref
          .read(settingsRepositoryProvider)
          .setInt(
            'last_update_check',
            DateTime.now().millisecondsSinceEpoch,
          );
      if (!mounted) return;
      if (result.hasUpdate) {
        await showDialog<void>(
          context: context,
          builder: (dialogContext) {
            return AlertDialog(
              title: Text('Pembaruan tersedia: v${result.latestVersion}'),
              content: SizedBox(
                width: 480,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Versi saat ini: v${result.currentVersion}.',
                      style: const TextStyle(
                        fontSize: 14,
                        color: PilemColors.textMuted,
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (result.releaseNotes != null &&
                        result.releaseNotes!.trim().isNotEmpty)
                      Text(
                        result.releaseNotes!,
                        style: const TextStyle(
                          fontSize: 14,
                          color: PilemColors.text,
                        ),
                      ),
                    const SizedBox(height: 12),
                    const Text(
                      'M0 belum mendukung self-update: unduh versi baru '
                      'secara manual dari halaman rilis GitHub Pilem.',
                      style: TextStyle(
                        fontSize: 14,
                        color: PilemColors.textMuted,
                      ),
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
            );
          },
        );
      } else {
        ref
            .read(toastProvider.notifier)
            .showSuccess(
              'Pilem sudah versi terbaru',
              'Versi v${result.currentVersion} adalah yang terbaru.',
            );
      }
    } catch (_) {
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .showError(
            'Tidak bisa memeriksa pembaruan',
            'Periksa koneksi internet lalu coba lagi.',
          );
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  Future<void> _clearCache() async {
    final removed = await ref.read(cacheRepositoryProvider).purgeAll();
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showSuccess('Cache dibersihkan', '$removed entri cache dihapus.');
  }

  Future<void> _clearHistory() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Bersihkan Riwayat?'),
          content: const Text(
            'Seluruh riwayat tontonan akan dihapus. Tindakan ini tidak '
            'bisa dibatalkan.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Batal'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              style: ElevatedButton.styleFrom(
                backgroundColor: PilemColors.danger,
                foregroundColor: PilemColors.onAccent,
              ),
              child: const Text('Hapus Semua'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;
    await ref.read(watchHistoryRepositoryProvider).clearHistory();
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .showSuccess('Riwayat dibersihkan', 'Seluruh riwayat tontonan dihapus.');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: PilemColors.bg,
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: pilemMaxContentWidth),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Pengaturan',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: PilemColors.text,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Perubahan tersimpan otomatis.',
                  style: TextStyle(fontSize: 14, color: PilemColors.textMuted),
                ),
            const SizedBox(height: 16),
            TabBar(
              controller: _tabController,
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              tabs: const [
                Tab(text: 'Umum'),
                Tab(text: 'Sumber Konten'),
                Tab(text: 'Subtitle'),
                Tab(text: 'Tampilan'),
                Tab(text: 'Perawatan'),
              ],
            ),
            const SizedBox(height: 16),
            Expanded(
              child: FutureBuilder<_SettingsData>(
                future: _future,
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (snapshot.hasError || !snapshot.hasData) {
                    return Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            'Pengaturan tidak bisa dimuat.',
                            style: TextStyle(
                              fontSize: 14,
                              color: PilemColors.text,
                            ),
                          ),
                          if (snapshot.error != null) ...[
                            const SizedBox(height: 8),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 520),
                              child: Text(
                                '${snapshot.error}',
                                textAlign: TextAlign.center,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: PilemColors.textMuted,
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(height: 16),
                          ElevatedButton(
                            onPressed: _reload,
                            child: const Text('Coba Lagi'),
                          ),
                        ],
                      ),
                    );
                  }
                  final data = snapshot.data!;
                  return TabBarView(
                    controller: _tabController,
                    children: [
                      _GeneralTab(
                        downloadDir: data.downloadDir,
                        autoUpdate: data.autoUpdate,
                        preferredAudioLanguage: data.preferredAudioLanguage,
                        onChangeDownloadDir: () =>
                            _changeDownloadDir(data.downloadDir),
                        onChangePreferredAudioLanguage:
                            _setPreferredAudioLanguage,
                        onToggleAutoUpdate: _setAutoUpdate,
                      ),
                      _ProvidersTab(
                        providers: data.providers,
                        pusatFilmBaseUrl: data.pusatFilmBaseUrl,
                        samehadakuBaseUrl: data.samehadakuBaseUrl,
                        onToggleProvider: _setProviderEnabled,
                        onEditPusatFilmBaseUrl: () =>
                            _editPusatFilmBaseUrl(data.pusatFilmBaseUrl),
                        onEditSamehadakuBaseUrl: () =>
                            _editSamehadakuBaseUrl(data.samehadakuBaseUrl),
                      ),
                      Column(
                        children: [
                          _SubSourceApiKeyBanner(
                            hasKey: data.subSourceApiKey.trim().isNotEmpty,
                            onEdit: () =>
                                _editSubSourceApiKey(data.subSourceApiKey),
                          ),
                          const SizedBox(height: 12),
                          Expanded(
                            child: SubtitleSettingsPanel(
                              repository: ref.read(settingsRepositoryProvider),
                            ),
                          ),
                        ],
                      ),
                      _AppearanceTab(activeTheme: data.activeTheme),
                      _MaintenanceTab(
                        checkingUpdate: _checkingUpdate,
                        onCheckForUpdates: _checkForUpdates,
                        onClearCache: _clearCache,
                        onClearHistory: _clearHistory,
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Data yang dimuat sekali untuk semua tab pengaturan.
class _SettingsData {
  const _SettingsData({
    required this.downloadDir,
    required this.autoUpdate,
    required this.activeTheme,
    required this.subSourceApiKey,
    required this.pusatFilmBaseUrl,
    required this.samehadakuBaseUrl,
    required this.preferredAudioLanguage,
    required this.providers,
  });

  final String downloadDir;
  final bool autoUpdate;
  final String activeTheme;
  final String subSourceApiKey;
  final String pusatFilmBaseUrl;
  final String samehadakuBaseUrl;
  final String preferredAudioLanguage;
  final List<ProviderRow> providers;
}

class _SubSourceApiKeyBanner extends StatelessWidget {
  const _SubSourceApiKeyBanner({
    required this.hasKey,
    required this.onEdit,
  });

  final bool hasKey;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: PilemColors.surfaceRaised,
        borderRadius: BorderRadius.circular(PilemColors.radiusMd),
        border: Border.all(color: PilemColors.border),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.subtitles_outlined,
            size: 20,
            color: PilemColors.accent,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'SubSource API Key (Opsional)',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: PilemColors.text,
                  ),
                ),
                Text(
                  hasKey
                      ? 'Tersimpan — siap dipakai lewat menu Unduh Subtitle di pemutar.'
                      : 'Belum diatur — opsional untuk menu Unduh Subtitle (subsource.net) di pemutar.',
                  style: const TextStyle(
                    fontSize: 12,
                    color: PilemColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          OutlinedButton(
            key: const ValueKey('subsource-key-btn'),
            onPressed: onEdit,
            child: Text(hasKey ? 'Ubah' : 'Atur'),
          ),
        ],
      ),
    );
  }
}

/// Tab Umum: folder unduhan, bahasa audio default, + update otomatis.
class _GeneralTab extends StatelessWidget {
  const _GeneralTab({
    required this.downloadDir,
    required this.autoUpdate,
    required this.preferredAudioLanguage,
    required this.onChangeDownloadDir,
    required this.onChangePreferredAudioLanguage,
    required this.onToggleAutoUpdate,
  });

  final String downloadDir;
  final bool autoUpdate;
  final String preferredAudioLanguage;
  final VoidCallback onChangeDownloadDir;
  final ValueChanged<String> onChangePreferredAudioLanguage;
  final ValueChanged<bool> onToggleAutoUpdate;

  @override
  Widget build(BuildContext context) {
    return ListView(
      children: [
        _SettingsRow(
          label: 'Folder Unduhan',
          description: 'Lokasi file unduhan disimpan.',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.sizeOf(context).width < 600 ? 220 : 360,
                ),
                child: Text(
                  downloadDir,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    color: PilemColors.textMuted,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              OutlinedButton(
                onPressed: onChangeDownloadDir,
                child: const Text('Ubah'),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        _SettingsRow(
          label: 'Bahasa Audio Default',
          description:
              'Bahasa audio yang diprioritaskan otomatis pada video multi-audio (seperti 4KHDHub).',
          trailing: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: PilemColors.surfaceRaised,
              borderRadius: BorderRadius.circular(PilemColors.radiusSm),
              border: Border.all(color: PilemColors.border),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                key: const ValueKey('preferred-audio-dropdown'),
                value: isValidAudioLanguagePreference(preferredAudioLanguage)
                    ? preferredAudioLanguage
                    : defaultPreferredAudioLanguage,
                dropdownColor: PilemColors.surface,
                style: const TextStyle(fontSize: 13, color: PilemColors.text),
                iconEnabledColor: PilemColors.textMuted,
                items: audioLanguageOptions
                    .map(
                      (opt) => DropdownMenuItem<String>(
                        value: opt.code,
                        child: Text(opt.label),
                      ),
                    )
                    .toList(),
                onChanged: (value) {
                  if (value != null && value != preferredAudioLanguage) {
                    onChangePreferredAudioLanguage(value);
                  }
                },
              ),
            ),
          ),
        ),
        const Divider(height: 1),
        _SettingsRow(
          label: 'Pembaruan Otomatis',
          description: 'Periksa versi baru saat aplikasi dibuka.',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                autoUpdate ? 'Aktif' : 'Nonaktif',
                style: const TextStyle(
                  fontSize: 13,
                  color: PilemColors.textMuted,
                ),
              ),
              const SizedBox(width: 8),
              Switch(value: autoUpdate, onChanged: onToggleAutoUpdate),
            ],
          ),
        ),
        const Divider(height: 1),
        const _SettingsRow(
          label: 'Versi Aplikasi',
          description: 'Versi Pilem yang sedang dipakai.',
          trailing: Text(
            'v$pilemCurrentVersion',
            style: TextStyle(fontSize: 13, color: PilemColors.textMuted),
          ),
        ),
      ],
    );
  }
}

/// Tab Sumber Konten (S24): daftar provider dengan switch aktif/nonaktif.
///
/// Provider M0 (MovieBox, 4KHDHub) bisa diaktifkan/dimatikan. Provider M1
/// (Dramachi, BDIX, Addons) tampil nonaktif dengan label "M1" dan switch
/// yang tidak bisa diubah.
class _ProvidersTab extends StatelessWidget {
  const _ProvidersTab({
    required this.providers,
    required this.pusatFilmBaseUrl,
    required this.samehadakuBaseUrl,
    required this.onToggleProvider,
    required this.onEditPusatFilmBaseUrl,
    required this.onEditSamehadakuBaseUrl,
  });

  final List<ProviderRow> providers;
  final String pusatFilmBaseUrl;
  final String samehadakuBaseUrl;
  final void Function(ProviderRow row, bool enabled) onToggleProvider;
  final VoidCallback onEditPusatFilmBaseUrl;
  final VoidCallback onEditSamehadakuBaseUrl;

  @override
  Widget build(BuildContext context) {
    final activeCount = providers.where((row) => row.enabled).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '$activeCount dari ${providers.length} sumber aktif. '
          'Film Indonesia otomatis memakai PusatFilm21 (cadangan MovieBox), '
          'anime memakai Samehadaku, film luar memakai 4KHDHub.',
          style: const TextStyle(fontSize: 14, color: PilemColors.textMuted),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: ListView.separated(
            itemCount: providers.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final row = providers[index];
              final isM1 = _SettingsScreenState._isM1Provider(
                row.providerKey,
              );
              return _SettingsRow(
                label: row.displayName,
                description: isM1
                    ? 'Tersedia di M1 — belum bisa dipakai.'
                    : _providerDescription(
                        row.providerKey,
                        pusatFilmBaseUrl: pusatFilmBaseUrl,
                        samehadakuBaseUrl: samehadakuBaseUrl,
                      ),
                trailing: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (row.providerKey == 'pusatfilm21')
                      OutlinedButton(
                        key: const ValueKey('pusatfilm-domain-btn'),
                        onPressed: onEditPusatFilmBaseUrl,
                        child: const Text('Domain'),
                      ),
                    if (row.providerKey == 'samehadaku')
                      OutlinedButton(
                        key: const ValueKey('samehadaku-domain-btn'),
                        onPressed: onEditSamehadakuBaseUrl,
                        child: const Text('Domain'),
                      ),
                    if (isM1)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: PilemColors.surfaceRaised,
                          border: Border.all(color: PilemColors.border),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: const Text(
                          'M1',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: PilemColors.textMuted,
                          ),
                        ),
                      ),
                    Text(
                      row.enabled ? 'Aktif' : 'Nonaktif',
                      style: const TextStyle(
                        fontSize: 13,
                        color: PilemColors.textMuted,
                      ),
                    ),
                    Switch(
                      key: ValueKey('provider-switch-${row.providerKey}'),
                      value: row.enabled,
                      // M1: switch tidak bisa diubah.
                      onChanged: isM1
                          ? null
                          : (value) => onToggleProvider(row, value),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  static String _providerDescription(
    String providerKey, {
    String? pusatFilmBaseUrl,
    String? samehadakuBaseUrl,
  }) {
    return switch (providerKey) {
      'pusatfilm21' =>
        'Film Indonesia (Hydrax / Streamtape). Domain: '
            '${effectivePusatFilmBaseUrl(pusatFilmBaseUrl)}',
      'samehadaku' =>
        'Film & serial anime saja (PixelDrain / Blogger, sub Indo). Domain: '
            '${effectiveSamehadakuBaseUrl(samehadakuBaseUrl)}',
      'moviebox' =>
        'Cadangan film/serial Indonesia (default 480p penuh) + subtitle Indonesia.',
      '4khdhub' => 'Film & serial luar negeri (kualitas 1080p/4K penuh).',
      'dramachi' => 'Drama Asia.',
      'bdix_circleftp' => 'Mirror lokal BDIX.',
      'bdix_dhakaflix' => 'Mirror lokal BDIX.',
      'addons' => 'Katalog komunitas Stremio.',
      _ => 'Sumber streaming.',
    };
  }
}

/// Tab Tampilan (S18): tema aktif `pilem` — satu-satunya tema M0.
///
/// Tema Mocha/TokyoNight dari target tidak berlaku di Pilem (keputusan
/// desain 5 Des 2026): tema tunggal `pilem`, jadi tidak ada pemilih tema.
class _AppearanceTab extends StatelessWidget {
  const _AppearanceTab({required this.activeTheme});

  final String activeTheme;

  @override
  Widget build(BuildContext context) {
    return ListView(
      children: [
        _SettingsRow(
          label: 'Tema Aktif',
          description:
              'Tema tunggal M0. Pilihan tema lain tidak tersedia di M0.',
          trailing: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: PilemColors.accent,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              activeTheme,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: PilemColors.onAccent,
              ),
            ),
          ),
        ),
        const Divider(height: 1),
        const SizedBox(height: 16),
        const Text(
          'Pratinjau warna tema',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: PilemColors.text,
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: const [
            _Swatch(label: 'Latar', color: PilemColors.bg),
            _Swatch(label: 'Panel', color: PilemColors.surface),
            _Swatch(label: 'Panel naik', color: PilemColors.surfaceRaised),
            _Swatch(label: 'Aksen', color: PilemColors.accent),
            _Swatch(label: 'Teks', color: PilemColors.text),
            _Swatch(label: 'Bahaya', color: PilemColors.danger),
          ],
        ),
      ],
    );
  }
}

/// Tab Perawatan: cek pembaruan, bersihkan cache, bersihkan riwayat.
class _MaintenanceTab extends StatelessWidget {
  const _MaintenanceTab({
    required this.checkingUpdate,
    required this.onCheckForUpdates,
    required this.onClearCache,
    required this.onClearHistory,
  });

  final bool checkingUpdate;
  final VoidCallback onCheckForUpdates;
  final VoidCallback onClearCache;
  final VoidCallback onClearHistory;

  @override
  Widget build(BuildContext context) {
    return ListView(
      children: [
        _SettingsRow(
          label: 'Periksa Pembaruan',
          description:
              'Cek rilis terbaru di GitHub. M0 tanpa self-update — bila ada '
              'versi baru, unduh manual dari halaman rilis.',
          trailing: OutlinedButton(
            onPressed: checkingUpdate ? null : onCheckForUpdates,
            child: Text(checkingUpdate ? 'Memeriksa…' : 'Periksa Pembaruan'),
          ),
        ),
        const Divider(height: 1),
        _SettingsRow(
          label: 'Bersihkan Cache',
          description:
              'Hapus seluruh cache pencarian, detail, stream, dan poster.',
          trailing: OutlinedButton(
            onPressed: onClearCache,
            child: const Text('Bersihkan Cache'),
          ),
        ),
        const Divider(height: 1),
        _SettingsRow(
          label: 'Bersihkan Riwayat',
          description:
              'Hapus seluruh riwayat tontonan. Tindakan ini tidak bisa '
              'dibatalkan.',
          trailing: OutlinedButton(
            onPressed: onClearHistory,
            style: OutlinedButton.styleFrom(
              foregroundColor: PilemColors.danger,
              side: const BorderSide(color: PilemColors.danger),
            ),
            child: const Text('Bersihkan Riwayat'),
          ),
        ),
      ],
    );
  }
}

/// Satu baris pengaturan (komponen 16: SettingsRow).
class _SettingsRow extends StatelessWidget {
  const _SettingsRow({
    required this.label,
    required this.description,
    required this.trailing,
  });

  final String label;
  final String description;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 600;
    final labelBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: PilemColors.text,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          description,
          style: const TextStyle(
            fontSize: 12,
            color: PilemColors.textMuted,
          ),
        ),
      ],
    );
    return Container(
      constraints: const BoxConstraints(minHeight: 56),
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: compact
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                labelBlock,
                const SizedBox(height: 10),
                trailing,
              ],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(child: labelBlock),
                const SizedBox(width: 16),
                trailing,
              ],
            ),
    );
  }
}

/// Contoh warna (swatch) pratinjau tema.
class _Swatch extends StatelessWidget {
  const _Swatch({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            color: color,
            border: Border.all(color: PilemColors.border),
            borderRadius: BorderRadius.circular(PilemColors.radiusMd),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          label,
          style: const TextStyle(fontSize: 12, color: PilemColors.textMuted),
        ),
      ],
    );
  }
}
