import 'dart:convert';

import 'package:dio/dio.dart';

/// Konfigurasi jarak jauh Pilem.
///
/// Alamat provider yang sering berganti domain ditaruh di file
/// `remote-config.json` di repo GitHub, bukan tertanam di aplikasi.
/// Aplikasi membaca file itu saat dibutuhkan; bila gagal (offline,
/// GitHub tidak terjangkau), salinan terakhir yang tersimpan lokal
/// dipakai, dan bila belum pernah ada salinan, nilai bawaan aplikasi
/// yang dipakai. Mengganti domain provider cukup dengan mengubah
/// file JSON itu — pengguna tidak perlu memasang ulang aplikasi.
///
/// File ini publik, jadi isinya hanya alamat dan pengumuman umum.
/// JANGAN pernah menaruh kunci rahasia di dalamnya.
const String remoteConfigUrl =
    'https://raw.githubusercontent.com/cndrid/pilem/main/remote-config.json';

const String _cacheKey = 'remote_config_cache';

/// Isi konfigurasi jarak jauh. Semua field opsional; yang kosong atau
/// tidak valid diabaikan dan pemanggil memakai nilai bawaannya.
class RemoteConfig {
  const RemoteConfig({
    this.pusatFilmBaseUrl,
    this.samehadakuBaseUrl,
    this.hdPlay4uBaseUrl,
    this.hdPlay4uSecret,
    this.hdPlay4uSealKey,
    this.watchPartyUrl,
    this.announcement,
  });

  final String? pusatFilmBaseUrl;
  final String? samehadakuBaseUrl;
  final String? hdPlay4uBaseUrl;

  /// Konstanta publik pembuka segel stream HDPlay4u; diganti dari sini
  /// bila situs merotasinya, tanpa rilis aplikasi baru.
  final String? hdPlay4uSecret;
  final String? hdPlay4uSealKey;

  /// Alamat server Nonton Bareng (Worker ruangan); kosong berarti
  /// aplikasi memakai alamat bawaan. Boleh https/wss.
  final String? watchPartyUrl;

  /// Pengumuman singkat untuk pengguna; kosong berarti tidak ada.
  final String? announcement;

  static const RemoteConfig empty = RemoteConfig();

  /// Parse JSON konfigurasi. Mengembalikan [RemoteConfig.empty] bila
  /// bentuknya tidak dikenal, supaya konfigurasi rusak tidak pernah
  /// merusak aplikasi.
  factory RemoteConfig.fromJson(Object? decoded) {
    if (decoded is! Map) return RemoteConfig.empty;
    final providers = decoded['providers'];
    String? providerUrl(String key) {
      if (providers is! Map) return null;
      return _validHttpsUrl(providers[key]);
    }

    final rawAnnouncement = decoded['announcement'];
    final announcement =
        rawAnnouncement is String && rawAnnouncement.trim().isNotEmpty
        ? rawAnnouncement.trim()
        : null;

    return RemoteConfig(
      pusatFilmBaseUrl: providerUrl('pusatfilm21'),
      samehadakuBaseUrl: providerUrl('samehadaku'),
      hdPlay4uBaseUrl: providerUrl('hdplay4u'),
      hdPlay4uSecret: _validToken(
        providers is Map ? providers['hdplay4u_secret'] : null,
      ),
      hdPlay4uSealKey: _validToken(
        providers is Map ? providers['hdplay4u_seal'] : null,
      ),
      watchPartyUrl: _validWatchPartyUrl(decoded['watchPartyUrl']),
      announcement: announcement,
    );
  }

  static String? _validToken(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    if (trimmed.isEmpty || trimmed.length > 256) return null;
    return trimmed;
  }

  static String? _validWatchPartyUrl(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'wss') ||
        uri.host.isEmpty) {
      return null;
    }
    return trimmed.replaceAll(RegExp(r'/+$'), '');
  }

  static String? _validHttpsUrl(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      return null;
    }
    return trimmed.replaceAll(RegExp(r'/+$'), '');
  }
}

/// Mengambil dan menyimpan salinan lokal [RemoteConfig].
class RemoteConfigService {
  RemoteConfigService({
    Dio? dio,
    required Future<String?> Function(String key) readSetting,
    required Future<void> Function(String key, String value) writeSetting,
    String url = remoteConfigUrl,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 3),
               receiveTimeout: const Duration(seconds: 5),
             ),
           ),
       _readSetting = readSetting, // ignore: prefer_initializing_formals
       _writeSetting = writeSetting, // ignore: prefer_initializing_formals
       _url = url; // ignore: prefer_initializing_formals

  final Dio _dio;
  final Future<String?> Function(String key) _readSetting;
  final Future<void> Function(String key, String value) _writeSetting;
  final String _url;

  Future<RemoteConfig>? _pending;

  /// Konfigurasi terkini. Pengambilan jaringan hanya dilakukan sekali
  /// per sesi aplikasi; pemanggilan berikutnya memakai hasil yang sama.
  Future<RemoteConfig> load() => _pending ??= _load();

  Future<RemoteConfig> _load() async {
    try {
      final response = await _dio.get<String>(
        _url,
        options: Options(responseType: ResponseType.plain),
      );
      final body = response.data;
      if (body != null && body.isNotEmpty) {
        final config = RemoteConfig.fromJson(jsonDecode(body));
        // Simpan salinan mentah untuk dipakai saat offline berikutnya.
        await _writeSetting(_cacheKey, body);
        return config;
      }
    } catch (_) {
      // Offline / GitHub tidak terjangkau: jatuh ke salinan lokal.
    }
    try {
      final cached = await _readSetting(_cacheKey);
      if (cached != null && cached.isNotEmpty) {
        return RemoteConfig.fromJson(jsonDecode(cached));
      }
    } catch (_) {
      // Salinan rusak: abaikan, pemanggil memakai nilai bawaan.
    }
    return RemoteConfig.empty;
  }
}
