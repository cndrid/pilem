/// Nonton Bareng tahap 1: klien ruangan + sinkronisasi pemutar.
///
/// Kontrak persis server Worker + Durable Object:
/// `pilem-nonton-bareng/worker/PROTOCOL.md` (server sumber kebenaran).
/// Keputusan pemilik tahap 1: **host saja** yang mengendalikan
/// play/pause/seek/countdown/ganti film/akhiri room, **maksimal 4
/// peserta**, chat teks + reaksi emoji, peserta buffering tertinggal
/// lalu melompat (`resync`) saat pulih. Suara (WebRTC) tahap 3; relay
/// signaling-nya sudah diteruskan klien ini apa adanya.
///
/// Tiap perangkat tetap streaming sendiri dari provider Pilem; server
/// hanya meneruskan perintah kecil. Alamat stream tidak pernah dikirim,
/// dan `media.subjectId` lokal host juga tidak dikirim (server membuang
/// field asing) — peserta mencocokkan film dari judul/tahun/episode +
/// `providerHint` internal (tidak ditampilkan ke pengguna).
///
/// ## Alur protokol
///
/// 1. Buat room: `POST /rooms {"nickname":…}` → `201 {code, hostToken,
///    websocketPath:"/rooms/{code}/ws", …}`, lalu WebSocket ke
///    `websocketPath` dan pesan pertama
///    `{"type":"join","code":…,"nickname":…,"hostToken":…}`.
///    Setelah `state` diterima host mengirim `change_media` untuk
///    menetapkan film awal (room baru `media`-nya null,
///    `playback.started` tetap false selama di lobby).
/// 2. Gabung: WebSocket `/rooms/{code}/ws`, pesan pertama
///    `{"type":"join","code":…,"nickname":…}`; reconnect memakai
///    `sessionToken` dari `state.you` (peserta yang sama, bukan
///    duplikat; socket lama ditutup server kode 4001).
/// 3. Host: `play`/`pause`/`seek`/`start_countdown`/`change_media`/
///    `end_room`. Server menyiarkan ke semua termasuk host dengan
///    `seq` menaik + `playback` lengkap; klien hanya menerapkan
///    `seq` yang lebih besar dari terakhir diterapkan (anti-loop).
///    `start_countdown` membawa `startAtServerMs` dari server.
/// 4. `heartbeat` tiap `state.sync.heartbeatIntervalSec` (5 dtk)
///    berisi posisi/playing/buffering; server membalas
///    `heartbeat_ack` (drift + keputusan none/rate/seek). Buffering
///    juga bisa dilaporkan lewat `{"type":"buffering",…}`; saat pulih
///    server mengirim `resync` untuk melompat ke posisi room.
/// 5. `media_status`, `chat`/`reaction` (dengan `clientId` optimistis
///    yang digemakan server), `mic_state`, relay `rtc_*`, `leave`.
///    Error berbentuk `{type:"error",code,message,forType,retryAfterMs?}`;
///    kegagalan join menutup socket (4400/4403/4404/4408/4409/4429).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// Alamat server ruangan bawaan (bisa diganti lewat remote-config).
const String defaultWatchPartyUrl =
    'https://pilem-nonton.cancilripay.workers.dev';

/// Batas peserta tahap 1 (keputusan pemilik; suara mesh tahap 3 juga 4).
const int watchPartyMaxParticipants = 4;

/// Reaksi emoji yang ditawarkan di panel chat (sesuai preview).
const List<String> watchPartyReactions = ['😂', '😱', '❤️', '👏', '🔥'];

String _trimmedBase(String baseUrl) =>
    baseUrl.trim().replaceAll(RegExp(r'/+$'), '');

/// URI HTTP server ruangan untuk [path] (mis. `/rooms`).
Uri watchPartyHttpUri(String baseUrl, String path) {
  final uri = Uri.parse(_trimmedBase(baseUrl));
  final scheme = switch (uri.scheme) {
    'wss' => 'https',
    'ws' => 'http',
    'https' || 'http' => uri.scheme,
    _ => 'https',
  };
  final prefix = uri.path == '/' ? '' : uri.path;
  return uri.replace(scheme: scheme, path: '$prefix$path');
}

/// URI WebSocket room: `<base>/rooms/{code}/ws` (https → wss).
Uri watchPartyWebSocketUri(String baseUrl, String code) =>
    watchPartyWebSocketUriForPath(baseUrl, '/rooms/${code.trim()}/ws');

/// URI WebSocket dari `websocketPath` respons `POST /rooms`.
Uri watchPartyWebSocketUriForPath(String baseUrl, String websocketPath) {
  final uri = Uri.parse(_trimmedBase(baseUrl));
  final scheme = switch (uri.scheme) {
    'https' => 'wss',
    'http' => 'ws',
    'wss' || 'ws' => uri.scheme,
    _ => 'wss',
  };
  final prefix = uri.path == '/' ? '' : uri.path;
  final path = websocketPath.startsWith('/')
      ? websocketPath
      : '/$websocketPath';
  return uri.replace(scheme: scheme, path: '$prefix$path');
}

/// Kode ruangan valid: tepat 6 digit.
bool isValidRoomCode(String code) => RegExp(r'^\d{6}$').hasMatch(code.trim());

/// Tampilan kode berkelompok: `483920` → `483 920`.
String formatRoomCode(String code) {
  final digits = code.replaceAll(RegExp(r'\D'), '');
  if (digits.length != 6) return code;
  return '${digits.substring(0, 3)} ${digits.substring(3)}';
}

/// Nickname seperti dibersihkan server: spasi diringkas, maks 24 karakter.
String sanitizeWatchPartyNickname(String raw) {
  final cleaned = raw
      .replaceAll(RegExp(r'[\u0000-\u001F\u007F]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final runes = cleaned.runes.toList();
  return runes.length <= 24
      ? cleaned
      : String.fromCharCodes(runes.take(24)).trim();
}

String _truncateRunes(String text, int max) {
  final runes = text.runes.toList();
  return runes.length <= max ? text : String.fromCharCodes(runes.take(max));
}

/// Identitas film yang dibagikan host (bukan alamat stream).
class WatchPartyMedia {
  const WatchPartyMedia({
    required this.title,
    this.year,
    this.kind = 'movie',
    this.season,
    this.episode,
    this.posterUrl,
    this.providerHint,
    this.subjectId,
    this.durationSec,
  });

  final String title;
  final int? year;

  /// `movie` | `series` | `anime` | `other` (daftar server).
  final String kind;
  final int? season;
  final int? episode;
  final String? posterUrl;

  /// Petunjuk internal provider host (tidak ditampilkan ke pengguna).
  final String? providerHint;

  /// Id subjek lokal host. TIDAK dikirim ke server (field asing dibuang
  /// server); hanya membantu perangkat host sendiri.
  final String? subjectId;
  final int? durationSec;

  bool get isSeries => kind == 'series' || kind == 'anime';

  /// Label ringkas, mis. `Fallout · S1 E1` atau `Dune`.
  String get label {
    if (isSeries && season != null && episode != null) {
      return '$title · S$season E$episode';
    }
    return title;
  }

  WatchPartyMedia copyWith({String? subjectId, int? durationSec}) =>
      WatchPartyMedia(
        title: title,
        year: year,
        kind: kind,
        season: season,
        episode: episode,
        posterUrl: posterUrl,
        providerHint: providerHint,
        subjectId: subjectId ?? this.subjectId,
        durationSec: durationSec ?? this.durationSec,
      );

  /// Bentuk yang diterima server (`sanitizeMedia`): field asing seperti
  /// subjectId tidak disertakan, poster hanya https, providerHint
  /// huruf kecil `[a-z0-9_-]`, nilai di luar rentang dibuang supaya
  /// `change_media` tidak ditolak `invalid_media`.
  Map<String, Object?> toJson() {
    final hint = providerHint?.trim().toLowerCase();
    return {
      'title': _truncateRunes(title.trim(), 200),
      if (year != null && year! >= 1900 && year! <= 2100) 'year': year,
      'kind': const {'movie', 'series', 'anime', 'other'}.contains(kind)
          ? kind
          : 'movie',
      if (season != null && season! >= 1 && season! <= 100) 'season': season,
      if (episode != null && episode! >= 1 && episode! <= 10000)
        'episode': episode,
      if (posterUrl != null &&
          posterUrl!.startsWith('https://') &&
          posterUrl!.length <= 2048)
        'posterUrl': posterUrl,
      if (hint != null &&
          hint.isNotEmpty &&
          hint.length <= 64 &&
          RegExp(r'^[a-z0-9][a-z0-9_-]*$').hasMatch(hint))
        'providerHint': hint,
      if (durationSec != null && durationSec! > 0 && durationSec! <= 86400)
        'durationSec': durationSec,
    };
  }

  static WatchPartyMedia? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final title = raw['title'];
    if (title is! String || title.trim().isEmpty) return null;
    int? asInt(Object? v) => v is num ? v.round() : null;
    String? asString(Object? v) =>
        v is String && v.trim().isNotEmpty ? v.trim() : null;
    final kind = raw['kind'];
    return WatchPartyMedia(
      title: title.trim(),
      year: asInt(raw['year']),
      kind: const {'movie', 'series', 'anime', 'other'}.contains(kind)
          ? kind as String
          : 'movie',
      season: asInt(raw['season']),
      episode: asInt(raw['episode']),
      posterUrl: asString(raw['posterUrl']),
      providerHint: asString(raw['providerHint']),
      // Server tidak pernah mengirim subjectId.
      durationSec: asInt(raw['durationSec']),
    );
  }
}

/// Satu peserta ruangan (bentuk publik server).
class WatchPartyParticipant {
  const WatchPartyParticipant({
    required this.id,
    required this.nickname,
    this.isHost = false,
    this.connected = true,
    this.buffering = false,
    this.micOn = false,
    this.mediaStatus = 'unknown',
    this.durationMismatch = false,
    this.joinedAtServerMs,
    this.playing = false,
    this.positionSec,
  });

  final String id;
  final String nickname;
  final bool isHost;
  final bool connected;
  final bool buffering;
  final bool micOn;

  /// `unknown` | `loading` | `ready` | `failed`.
  final String mediaStatus;
  final bool durationMismatch;
  final int? joinedAtServerMs;

  /// Keadaan lokal saja (server tidak menyiarkan posisi peserta).
  final bool playing;
  final double? positionSec;

  WatchPartyParticipant copyWith({
    String? nickname,
    bool? isHost,
    bool? connected,
    bool? buffering,
    bool? micOn,
    String? mediaStatus,
    bool? durationMismatch,
    bool? playing,
    double? positionSec,
  }) => WatchPartyParticipant(
    id: id,
    nickname: nickname ?? this.nickname,
    isHost: isHost ?? this.isHost,
    connected: connected ?? this.connected,
    buffering: buffering ?? this.buffering,
    micOn: micOn ?? this.micOn,
    mediaStatus: mediaStatus ?? this.mediaStatus,
    durationMismatch: durationMismatch ?? this.durationMismatch,
    joinedAtServerMs: joinedAtServerMs,
    playing: playing ?? this.playing,
    positionSec: positionSec ?? this.positionSec,
  );

  static WatchPartyParticipant? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final nickname = raw['nickname'];
    if (id is! String || id.isEmpty) return null;
    final status = raw['mediaStatus'];
    return WatchPartyParticipant(
      id: id,
      nickname: nickname is String && nickname.trim().isNotEmpty
          ? nickname.trim()
          : 'Peserta',
      isHost: raw['isHost'] == true,
      connected: raw['connected'] != false,
      buffering: raw['buffering'] == true,
      micOn: raw['micOn'] == true,
      mediaStatus:
          const {'unknown', 'loading', 'ready', 'failed'}.contains(status)
          ? status as String
          : 'unknown',
      durationMismatch: raw['durationMismatch'] == true,
      joinedAtServerMs: raw['joinedAtServerMs'] is num
          ? (raw['joinedAtServerMs'] as num).toInt()
          : null,
    );
  }
}

/// Satu pesan chat ruangan (tidak disimpan server).
class WatchPartyChatMessage {
  const WatchPartyChatMessage({
    required this.id,
    required this.fromId,
    required this.nickname,
    required this.text,
    required this.mine,
    this.clientId,
    this.serverMs,
  });

  /// Id resmi server `m_…`; sebelum gema tiba berisi [clientId] lokal.
  final String id;
  final String? clientId;
  final String fromId;
  final String nickname;
  final String text;
  final bool mine;
  final int? serverMs;

  WatchPartyChatMessage copyWith({String? id, int? serverMs}) =>
      WatchPartyChatMessage(
        id: id ?? this.id,
        clientId: clientId,
        fromId: fromId,
        nickname: nickname,
        text: text,
        mine: mine,
        serverMs: serverMs ?? this.serverMs,
      );
}

/// Satu reaksi emoji melayang.
class WatchPartyReaction {
  const WatchPartyReaction({
    required this.id,
    required this.fromId,
    required this.nickname,
    required this.emoji,
    required this.mine,
    this.clientId,
    this.serverMs,
  });

  final String id;
  final String? clientId;
  final String fromId;
  final String nickname;
  final String emoji;
  final bool mine;
  final int? serverMs;

  WatchPartyReaction copyWith({String? id, int? serverMs}) =>
      WatchPartyReaction(
        id: id ?? this.id,
        clientId: clientId,
        fromId: fromId,
        nickname: nickname,
        emoji: emoji,
        mine: mine,
        serverMs: serverMs ?? this.serverMs,
      );
}

/// Aturan sinkronisasi dari `state.sync` server.
class WatchPartySyncConfig {
  const WatchPartySyncConfig({
    this.heartbeatIntervalSec = 5,
    this.driftIgnoreBelowSec = 0.5,
    this.driftRateAdjustUpToSec = 2,
    this.driftSeekAboveSec = 2,
    this.driftRateBehind = 1.05,
    this.driftRateAhead = 0.95,
    this.durationWarnAboveSec = 15,
    this.countdownDefaultSec = 3,
    this.bufferingPolicy = 'continue_others_resync_on_recovery',
    this.controlPolicy = 'host_only',
    this.maxParticipants = watchPartyMaxParticipants,
  });

  final int heartbeatIntervalSec;
  final double driftIgnoreBelowSec;
  final double driftRateAdjustUpToSec;
  final double driftSeekAboveSec;
  final double driftRateBehind;
  final double driftRateAhead;
  final double durationWarnAboveSec;
  final int countdownDefaultSec;
  final String bufferingPolicy;
  final String controlPolicy;
  final int maxParticipants;

  static WatchPartySyncConfig fromJson(Object? raw) {
    if (raw is! Map) return const WatchPartySyncConfig();
    double d(Object? v, double f) => v is num ? v.toDouble() : f;
    int i(Object? v, int f) => v is num ? v.toInt() : f;
    const base = WatchPartySyncConfig();
    return WatchPartySyncConfig(
      heartbeatIntervalSec: i(
        raw['heartbeatIntervalSec'],
        base.heartbeatIntervalSec,
      ),
      driftIgnoreBelowSec: d(
        raw['driftIgnoreBelowSec'],
        base.driftIgnoreBelowSec,
      ),
      driftRateAdjustUpToSec: d(
        raw['driftRateAdjustUpToSec'],
        base.driftRateAdjustUpToSec,
      ),
      driftSeekAboveSec: d(raw['driftSeekAboveSec'], base.driftSeekAboveSec),
      driftRateBehind: d(raw['driftRateBehind'], base.driftRateBehind),
      driftRateAhead: d(raw['driftRateAhead'], base.driftRateAhead),
      durationWarnAboveSec: d(
        raw['durationWarnAboveSec'],
        base.durationWarnAboveSec,
      ),
      countdownDefaultSec: i(
        raw['countdownDefaultSec'],
        base.countdownDefaultSec,
      ),
      bufferingPolicy: raw['bufferingPolicy'] is String
          ? raw['bufferingPolicy'] as String
          : base.bufferingPolicy,
      controlPolicy: raw['controlPolicy'] is String
          ? raw['controlPolicy'] as String
          : base.controlPolicy,
      maxParticipants: i(raw['maxParticipants'], base.maxParticipants),
    );
  }
}

/// Peringatan beda durasi sumber peserta vs host (`duration_warning`).
class WatchPartyDurationWarning {
  const WatchPartyDurationWarning({
    required this.hostDurationSec,
    required this.yourDurationSec,
    required this.diffSec,
    required this.thresholdSec,
  });

  final double hostDurationSec;
  final double yourDurationSec;
  final double diffSec;
  final double thresholdSec;
}

/// Jangkar posisi ruangan dari server (`playback`).
///
/// [playing] di sini adalah niat putar: true juga selama countdown
/// (server mengirim `playing` efektif false sampai countdown habis,
/// tetapi `phase: "countdown"` + `countdownEndsAtServerMs`).
/// [started] false selama lobby walau fase `paused` sesudah
/// `change_media` awal.
class WatchPartyPlaybackAnchor {
  const WatchPartyPlaybackAnchor({
    this.playing = false,
    this.started = false,
    this.phase = 'idle',
    this.positionSec = 0,
    this.currentPositionSec = 0,
    this.updatedAtServerMs = 0,
    this.rate = 1.0,
    this.countdownEndsAtServerMs,
  });

  final bool playing;
  final bool started;

  /// `idle` | `paused` | `playing` | `countdown`.
  final String phase;
  final double positionSec;

  /// Posisi room saat pesan server dibuat (cuplikan server).
  final double currentPositionSec;
  final int updatedAtServerMs;
  final double rate;
  final int? countdownEndsAtServerMs;

  bool get inCountdown => phase == 'countdown';

  /// Posisi ruangan seharusnya pada [serverMs] (jam server).
  double expectedAt(int serverMs) {
    if (phase == 'countdown') {
      final ends = countdownEndsAtServerMs;
      if (ends == null || serverMs < ends) return positionSec;
      return positionSec + (serverMs - ends) / 1000.0 * rate;
    }
    if (!playing) return positionSec;
    final elapsedMs = serverMs - updatedAtServerMs;
    if (elapsedMs <= 0) return positionSec;
    return positionSec + elapsedMs / 1000.0 * rate;
  }

  static WatchPartyPlaybackAnchor fromJson(Object? raw) {
    if (raw is! Map) return const WatchPartyPlaybackAnchor();
    double asDouble(Object? v, double fallback) =>
        v is num ? v.toDouble() : fallback;
    final phase = raw['phase'] is String
        ? raw['phase'] as String
        : (raw['playing'] == true ? 'playing' : 'idle');
    final position = asDouble(raw['positionSec'], 0);
    return WatchPartyPlaybackAnchor(
      playing: phase == 'countdown' || phase == 'playing',
      started: raw['started'] is bool
          ? raw['started'] as bool
          : phase != 'idle',
      phase: phase,
      positionSec: position,
      currentPositionSec: asDouble(raw['currentPositionSec'], position),
      updatedAtServerMs: raw['updatedAtServerMs'] is num
          ? (raw['updatedAtServerMs'] as num).toInt()
          : 0,
      rate: asDouble(raw['rate'], 1.0),
      countdownEndsAtServerMs: raw['countdownEndsAtServerMs'] is num
          ? (raw['countdownEndsAtServerMs'] as num).toInt()
          : null,
    );
  }
}

enum DriftAction { none, rateAdjust, seek }

/// Keputusan koreksi drift peserta terhadap posisi ruangan.
///
/// Ambang sama dengan server: selisih < 0,5 dtk diabaikan; 0,5–2 dtk
/// dikoreksi lewat kecepatan (1,05x tertinggal, 0,95x terlalu maju);
/// > 2 dtk seek. Saat pause selisih ≤ 2 dtk diabaikan.
class DriftDecision {
  const DriftDecision({
    required this.action,
    required this.driftSec,
    required this.suggestedRate,
  });

  final DriftAction action;

  /// Posisi ruangan dikurangi posisi peserta: positif = peserta
  /// tertinggal, negatif = peserta terlalu maju. (Server mengirim
  /// `driftSec` dengan tanda sebaliknya di `heartbeat_ack`.)
  final double driftSec;
  final double suggestedRate;
}

DriftDecision decideDrift({
  required double expectedSec,
  required double actualSec,
  double hostRate = 1.0,
  bool playing = true,
  WatchPartySyncConfig sync = const WatchPartySyncConfig(),
}) {
  final drift = expectedSec - actualSec;
  final abs = drift.abs();
  if (!playing) {
    return DriftDecision(
      action: abs > sync.driftSeekAboveSec
          ? DriftAction.seek
          : DriftAction.none,
      driftSec: drift,
      suggestedRate: hostRate,
    );
  }
  if (abs < sync.driftIgnoreBelowSec) {
    return DriftDecision(
      action: DriftAction.none,
      driftSec: drift,
      suggestedRate: hostRate,
    );
  }
  if (abs > sync.driftSeekAboveSec) {
    return DriftDecision(
      action: DriftAction.seek,
      driftSec: drift,
      suggestedRate: hostRate,
    );
  }
  final factor = drift > 0 ? sync.driftRateBehind : sync.driftRateAhead;
  return DriftDecision(
    action: DriftAction.rateAdjust,
    driftSec: drift,
    suggestedRate: (hostRate * factor).clamp(0.5, 2.0),
  );
}

enum WatchPartyCommandType { play, pause, seek, countdown, changeMedia }

/// Perintah pemutaran dari server yang harus diterapkan pemutar.
/// [positionSec] sudah dikompensasi latensi untuk play/seek.
class WatchPartyCommand {
  const WatchPartyCommand({
    required this.type,
    this.positionSec = 0,
    this.rate = 1.0,
    this.playing = false,
    this.startAtServerMs,
    this.countdownSec,
    this.media,
    this.seq,
    this.fromId,
  });

  final WatchPartyCommandType type;
  final double positionSec;
  final double rate;
  final bool playing;
  final int? startAtServerMs;
  final int? countdownSec;
  final WatchPartyMedia? media;
  final int? seq;
  final String? fromId;
}

enum WatchPartyPhase { idle, connecting, inRoom, error }

enum WatchPartyErrorKind {
  roomNotFound,
  roomFull,
  invalidHostToken,
  invalidNickname,
  rateLimited,
  connection,
  server,
}

/// Transport WebSocket yang bisa diganti fake di tes.
abstract class WatchPartyTransport {
  Stream<String> get messages;

  /// Kode tutup WebSocket server (4404, 4001, 1000, …) setelah stream
  /// selesai; null bila belum tertutup / tidak diketahui.
  int? get closeCode;
  String? get closeReason;
  void send(String data);
  Future<void> close();
}

typedef WatchPartyTransportFactory = Future<WatchPartyTransport> Function(
  Uri uri,
);

/// Pembuat room HTTP (`POST /rooms`) yang bisa diganti fake di tes.
typedef WatchPartyRoomCreator =
    Future<({int statusCode, Map<String, Object?> json})> Function(
      Uri uri,
      Map<String, Object?> body,
    );

class _IoWatchPartyTransport implements WatchPartyTransport {
  _IoWatchPartyTransport(this._socket);

  final WebSocket _socket;

  @override
  Stream<String> get messages => _socket.map((event) {
    if (event is String) return event;
    if (event is List<int>) return utf8.decode(event);
    return '';
  });

  @override
  int? get closeCode => _socket.closeCode;

  @override
  String? get closeReason => _socket.closeReason;

  @override
  void send(String data) => _socket.add(data);

  @override
  Future<void> close() => _socket.close();
}

Future<WatchPartyTransport> _defaultTransportFactory(Uri uri) async {
  final socket = await WebSocket.connect(uri.toString())
      .timeout(const Duration(seconds: 15));
  socket.pingInterval = const Duration(seconds: 20);
  return _IoWatchPartyTransport(socket);
}

Future<({int statusCode, Map<String, Object?> json})> _defaultRoomCreator(
  Uri uri,
  Map<String, Object?> body,
) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final request = await client
        .postUrl(uri)
        .timeout(const Duration(seconds: 15));
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(body));
    final response = await request.close().timeout(const Duration(seconds: 15));
    final text = await response.transform(utf8.decoder).join();
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      decoded = null;
    }
    return (
      statusCode: response.statusCode,
      json: decoded is Map
          ? Map<String, Object?>.from(decoded)
          : <String, Object?>{},
    );
  } finally {
    client.close(force: true);
  }
}

/// Keadaan pemutaran lokal untuk heartbeat ruangan.
typedef WatchPartyHeartbeatProvider =
    ({double positionSec, bool playing, bool buffering}) Function();

/// Pengendali satu sesi nonton bareng (satu ruangan).
///
/// UI membaca state lewat [ChangeNotifier]; pemutar berlangganan
/// [commands] untuk menerapkan play/pause/seek/countdown/ganti media.
/// [createRoom]/[joinRoom] selesai setelah `state` diterima atau
/// gagal, jadi pemanggil bisa langsung membaca [inRoom]/[errorKind].
class WatchPartyController extends ChangeNotifier {
  WatchPartyController({
    WatchPartyTransportFactory? transportFactory,
    WatchPartyRoomCreator? roomCreator,
    int Function()? nowMs,
  }) : _transportFactory = transportFactory ?? _defaultTransportFactory,
       _roomCreator = roomCreator ?? _defaultRoomCreator,
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final WatchPartyTransportFactory _transportFactory;
  final WatchPartyRoomCreator _roomCreator;
  final int Function() _nowMs;

  WatchPartyPhase phase = WatchPartyPhase.idle;
  WatchPartyErrorKind? errorKind;
  String? errorMessage;

  /// Kode error server terakhir (mis. `forbidden_host_only`).
  String? lastErrorCode;
  int? retryAfterMs;

  String? code;
  String? myId;
  String? myNickname;
  String? hostId;
  bool isHost = false;
  int? protocolVersion;
  int? roomCreatedAtServerMs;
  int maxParticipants = watchPartyMaxParticipants;
  WatchPartySyncConfig syncConfig = const WatchPartySyncConfig();
  List<WatchPartyParticipant> participants = const [];
  WatchPartyMedia? media;
  WatchPartyPlaybackAnchor anchor = const WatchPartyPlaybackAnchor();

  final List<WatchPartyChatMessage> messages = [];
  int unreadCount = 0;
  bool chatPanelOpen = false;
  WatchPartyChatMessage? lastIncomingMessage;
  WatchPartyReaction? lastReaction;

  /// Pemberitahuan kecil di layar ("Host menjeda film", dst).
  String? notice;
  int noticeSeq = 0;

  bool reconnecting = false;
  bool hostDisconnected = false;

  /// Alasan room berakhir (`host_ended`, kedaluwarsa, …), bila ada.
  String? roomEndedReason;

  /// Status media perangkat ini terakhir dilaporkan ke server.
  String myMediaStatus = 'unknown';
  bool myBuffering = false;
  WatchPartyDurationWarning? durationWarning;

  /// Hasil `heartbeat_ack` terakhir: posisi seharusnya menurut server,
  /// drift bertanda server (posisi klien − posisi seharusnya), dan
  /// keputusan koreksinya.
  double? serverExpectedPositionSec;
  double? heartbeatDriftSec;
  DriftDecision? serverDriftDecision;

  /// Selisih jam server terhadap jam perangkat (server − lokal).
  int clockOffsetMs = 0;
  bool _clockMeasured = false;

  final StreamController<WatchPartyCommand> _commands =
      StreamController<WatchPartyCommand>.broadcast();
  Stream<WatchPartyCommand> get commands => _commands.stream;

  final StreamController<Map<String, Object?>> _rtcMessages =
      StreamController<Map<String, Object?>>.broadcast();

  /// Relay signaling suara tahap 3 (`rtc_offer`/`rtc_answer`/`rtc_ice`).
  Stream<Map<String, Object?>> get rtcMessages => _rtcMessages.stream;

  WatchPartyTransport? _transport;
  StreamSubscription<String>? _subscription;
  Timer? _heartbeatTimer;
  Timer? _reconnectTimer;
  Timer? _connectTimeout;
  Completer<void>? _joinCompleter;
  String? _baseUrl;
  String? _nickname;
  String? _sessionToken;
  WatchPartyMedia? _pendingInitialMedia;
  bool _joining = false;
  bool _leaving = false;
  bool _disposed = false;
  int _lastSeq = -1;
  int _reconnectAttempt = 0;
  int _localIdCounter = 0;
  int? _lastHeartbeatSentMs;
  final Set<String> _pendingChatClientIds = {};
  final Set<String> _pendingReactionClientIds = {};
  WatchPartyHeartbeatProvider? _heartbeatProvider;

  bool get inRoom => phase == WatchPartyPhase.inRoom;

  /// Film sudah dimulai host (peserta tidak lagi menunggu di lobby).
  bool get started => anchor.started;

  WatchPartyParticipant? get hostParticipant {
    for (final p in participants) {
      if (p.id == hostId || p.isHost) return p;
    }
    return null;
  }

  String get hostNickname => hostParticipant?.nickname ?? 'Host';

  int serverNowMs() => _nowMs() + clockOffsetMs;

  /// Posisi ruangan seharusnya saat ini (detik).
  double expectedPositionSec() => anchor.expectedAt(serverNowMs());

  /// Sisa countdown mulai dalam milidetik jam server (null bila tidak
  /// sedang countdown).
  int? countdownRemainingMs() {
    final ends = anchor.countdownEndsAtServerMs;
    if (!anchor.inCountdown || ends == null) return null;
    final remaining = ends - serverNowMs();
    return remaining > 0 ? remaining : null;
  }

  void setHeartbeatProvider(WatchPartyHeartbeatProvider? provider) {
    _heartbeatProvider = provider;
  }

  String _nextLocalId(String prefix) =>
      '${prefix}_${_nowMs()}_${_localIdCounter++}';

  // -- Masuk ruangan ---------------------------------------------------------

  /// `POST /rooms`, lalu WebSocket join sebagai host memakai
  /// hostToken sekali pakai. Film awal ditetapkan lewat
  /// `change_media` begitu `state` diterima.
  Future<void> createRoom({
    required String baseUrl,
    required String nickname,
    required WatchPartyMedia media,
  }) async {
    final cleanNickname = sanitizeWatchPartyNickname(nickname);
    _beginAttempt(baseUrl, cleanNickname);
    if (cleanNickname.isEmpty) {
      _failJoin(
        WatchPartyErrorKind.invalidNickname,
        'Nama panggilan wajib diisi.',
      );
      return;
    }
    this.media = media;
    _pendingInitialMedia = media;
    final ({int statusCode, Map<String, Object?> json}) created;
    try {
      created = await _roomCreator(watchPartyHttpUri(baseUrl, '/rooms'), {
        'nickname': cleanNickname,
      });
    } catch (_) {
      _pendingInitialMedia = null;
      _failConnection();
      return;
    }
    if (_leaving || _disposed) return;
    final json = created.json;
    final roomCode = json['code'];
    final hostToken = json['hostToken'];
    if (created.statusCode != 201 ||
        roomCode is! String ||
        !isValidRoomCode(roomCode) ||
        hostToken is! String ||
        hostToken.isEmpty) {
      _pendingInitialMedia = null;
      final error = json['error'];
      final errorCode = error is Map ? error['code'] as String? : null;
      final errorMessage = error is Map ? error['message'] as String? : null;
      lastErrorCode = errorCode;
      _failJoin(
        errorCode == 'invalid_nickname'
            ? WatchPartyErrorKind.invalidNickname
            : WatchPartyErrorKind.server,
        errorMessage ?? 'Server ruangan gagal membuat ruangan. Coba lagi ya.',
      );
      return;
    }
    code = roomCode;
    if (json['serverMs'] is num && !_clockMeasured) {
      clockOffsetMs = (json['serverMs'] as num).toInt() - _nowMs();
    }
    if (json['maxParticipants'] is num) {
      maxParticipants = (json['maxParticipants'] as num).toInt();
    }
    if (json['protocolVersion'] is num) {
      protocolVersion = (json['protocolVersion'] as num).toInt();
    }
    final websocketPath = json['websocketPath'];
    final uri =
        websocketPath is String && websocketPath == '/rooms/$roomCode/ws'
        ? watchPartyWebSocketUriForPath(baseUrl, websocketPath)
        : watchPartyWebSocketUri(baseUrl, roomCode);
    await _connectAndJoin(uri, {
      'type': 'join',
      'code': roomCode,
      'nickname': cleanNickname,
      'hostToken': hostToken,
    });
  }

  Future<void> joinRoom({
    required String baseUrl,
    required String code,
    required String nickname,
  }) async {
    final cleanNickname = sanitizeWatchPartyNickname(nickname);
    final cleanCode = code.trim();
    _beginAttempt(baseUrl, cleanNickname);
    this.code = cleanCode;
    if (cleanNickname.isEmpty) {
      _failJoin(
        WatchPartyErrorKind.invalidNickname,
        'Nama panggilan wajib diisi.',
      );
      return;
    }
    if (!isValidRoomCode(cleanCode)) {
      _failJoin(
        WatchPartyErrorKind.roomNotFound,
        'Ruangan tidak ditemukan. Cek lagi kodenya ya.',
      );
      return;
    }
    await _connectAndJoin(watchPartyWebSocketUri(baseUrl, cleanCode), {
      'type': 'join',
      'code': cleanCode,
      'nickname': cleanNickname,
    });
  }

  void _beginAttempt(String baseUrl, String nickname) {
    _leaving = false;
    roomEndedReason = null;
    _baseUrl = baseUrl;
    _nickname = nickname;
    myNickname = nickname;
    _sessionToken = null;
    _lastSeq = -1;
    phase = WatchPartyPhase.connecting;
    errorKind = null;
    errorMessage = null;
    lastErrorCode = null;
    retryAfterMs = null;
    notifyListeners();
  }

  Future<void> _connectAndJoin(
    Uri uri,
    Map<String, Object?> joinMessage,
  ) async {
    _joining = true;
    final completer = Completer<void>();
    _joinCompleter = completer;
    _armConnectTimeout();
    try {
      final transport = await _transportFactory(uri);
      if (_leaving || _disposed) {
        await transport.close();
        _completeJoin();
        return;
      }
      _attach(transport);
      _send(joinMessage);
      _sendPing();
    } catch (_) {
      _joining = false;
      _connectTimeout?.cancel();
      _failConnection();
      _completeJoin();
      return;
    }
    await completer.future;
  }

  void _completeJoin() {
    final completer = _joinCompleter;
    _joinCompleter = null;
    if (completer != null && !completer.isCompleted) completer.complete();
  }

  void _attach(WatchPartyTransport transport) {
    _transport = transport;
    _subscription?.cancel();
    _subscription = transport.messages.listen(
      _onMessage,
      onError: (_) => _onTransportClosed(transport),
      onDone: () => _onTransportClosed(transport),
    );
    _restartHeartbeatTimer();
  }

  void _restartHeartbeatTimer() {
    _heartbeatTimer?.cancel();
    final seconds = syncConfig.heartbeatIntervalSec.clamp(1, 60);
    _heartbeatTimer = Timer.periodic(
      Duration(seconds: seconds),
      (_) => _sendHeartbeat(),
    );
  }

  void _armConnectTimeout() {
    _connectTimeout?.cancel();
    // Server menutup socket yang tidak join dalam 15 detik (4408);
    // batas klien sedikit di atasnya untuk state yang lambat.
    _connectTimeout = Timer(const Duration(seconds: 20), () {
      if (_joining) {
        _joining = false;
        _failConnection();
        unawaited(_transport?.close());
        _completeJoin();
      }
    });
  }

  void _failConnection() {
    if (_disposed) return;
    phase = WatchPartyPhase.error;
    errorKind = WatchPartyErrorKind.connection;
    errorMessage =
        'Tidak bisa menyambung ke server ruangan. '
        'Cek koneksi internet lalu coba lagi.';
    reconnecting = false;
    notifyListeners();
  }

  void _failJoin(WatchPartyErrorKind kind, String message) {
    if (_disposed) return;
    _joining = false;
    _connectTimeout?.cancel();
    phase = WatchPartyPhase.error;
    errorKind = kind;
    errorMessage = message;
    reconnecting = false;
    notifyListeners();
    _completeJoin();
  }

  /// Kode tutup yang berarti join ditolak permanen: jangan reconnect.
  static const _fatalCloseCodes = {4400, 4403, 4404, 4408, 4409, 4429};

  void _onTransportClosed(WatchPartyTransport transport) {
    if (transport != _transport) return; // socket lama yang digantikan
    _transport = null;
    if (_leaving || _disposed) return;
    final closeCode = transport.closeCode;
    if (closeCode == 4001) {
      // Socket ini digantikan reconnect peserta yang sama di tempat
      // lain; reconnect lagi hanya akan saling menggantikan.
      _joining = false;
      _heartbeatTimer?.cancel();
      phase = WatchPartyPhase.idle;
      reconnecting = false;
      _showNotice('Sesi ruangan diambil alih koneksi lain.');
      notifyListeners();
      _completeJoin();
      return;
    }
    if (_joining || phase == WatchPartyPhase.connecting) {
      _joining = false;
      _connectTimeout?.cancel();
      if (phase != WatchPartyPhase.error) {
        // Error JSON biasanya tiba sebelum tutup; bila tidak, petakan
        // dari kode tutup server.
        final (kind, message) = switch (closeCode) {
          4404 => (
            WatchPartyErrorKind.roomNotFound,
            'Ruangan tidak ditemukan. Cek lagi kodenya ya.',
          ),
          4409 => (
            WatchPartyErrorKind.roomFull,
            'Ruangan sudah penuh (maksimal $watchPartyMaxParticipants orang).',
          ),
          4403 => (
            WatchPartyErrorKind.invalidHostToken,
            'Token host tidak sah atau sudah dipakai.',
          ),
          4400 => (
            WatchPartyErrorKind.invalidNickname,
            'Nama panggilan wajib diisi (maks 24 karakter).',
          ),
          4429 => (
            WatchPartyErrorKind.rateLimited,
            'Terlalu banyak percobaan gabung yang gagal. Coba lagi nanti.',
          ),
          _ => (
            WatchPartyErrorKind.connection,
            'Tidak bisa menyambung ke server ruangan. '
                'Cek koneksi internet lalu coba lagi.',
          ),
        };
        phase = WatchPartyPhase.error;
        errorKind = kind;
        errorMessage = message;
        reconnecting = false;
        notifyListeners();
      }
      _completeJoin();
      return;
    }
    if (phase == WatchPartyPhase.inRoom && _sessionToken != null) {
      if (closeCode != null && _fatalCloseCodes.contains(closeCode)) {
        _heartbeatTimer?.cancel();
        phase = WatchPartyPhase.error;
        errorKind = closeCode == 4404
            ? WatchPartyErrorKind.roomNotFound
            : WatchPartyErrorKind.server;
        errorMessage = 'Ruangan sudah tidak tersedia.';
        reconnecting = false;
        notifyListeners();
        return;
      }
      if (closeCode == 1000) {
        // Tutup normal dari server (room berakhir/kosong) tanpa pesan
        // room_ended yang sempat terbaca.
        _heartbeatTimer?.cancel();
        phase = WatchPartyPhase.idle;
        reconnecting = false;
        _sessionToken = null;
        notifyListeners();
        return;
      }
      if (closeCode == 4401) {
        // Sesi tidak dikenal lagi (mis. dikeluarkan server): coba
        // gabung ulang sebagai peserta baru satu kali.
        _sessionToken = null;
      }
      reconnecting = true;
      notifyListeners();
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    final delaySec = math.min(15, 1 << math.min(_reconnectAttempt, 4));
    _reconnectAttempt++;
    _reconnectTimer = Timer(Duration(seconds: delaySec), () async {
      if (_leaving || _disposed || code == null) return;
      _joining = true;
      _armConnectTimeout();
      try {
        final transport = await _transportFactory(
          watchPartyWebSocketUri(_baseUrl ?? defaultWatchPartyUrl, code!),
        );
        if (_leaving || _disposed) {
          await transport.close();
          return;
        }
        _attach(transport);
        _send({
          'type': 'join',
          'code': code,
          'nickname': _nickname,
          if (_sessionToken != null) 'sessionToken': _sessionToken,
        });
        _sendPing();
      } catch (_) {
        _joining = false;
        _connectTimeout?.cancel();
        _scheduleReconnect();
      }
    });
  }

  /// Keluar ruangan dengan sengaja (tidak reconnect).
  Future<void> leave() async {
    _leaving = true;
    _joining = false;
    _reconnectTimer?.cancel();
    _heartbeatTimer?.cancel();
    _connectTimeout?.cancel();
    try {
      _send({'type': 'leave'});
    } catch (_) {}
    await _subscription?.cancel();
    _subscription = null;
    try {
      await _transport?.close();
    } catch (_) {}
    _transport = null;
    _sessionToken = null;
    _pendingInitialMedia = null;
    phase = WatchPartyPhase.idle;
    reconnecting = false;
    _completeJoin();
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (!_leaving && phase == WatchPartyPhase.inRoom) {
      // Layar ditutup tombol kembali sistem: beri tahu server supaya
      // host langsung pindah, bukan menunggu masa tenggang.
      try {
        _send({'type': 'leave'});
      } catch (_) {}
    }
    _disposed = true;
    _leaving = true;
    _reconnectTimer?.cancel();
    _heartbeatTimer?.cancel();
    _connectTimeout?.cancel();
    unawaited(_subscription?.cancel());
    unawaited(_transport?.close());
    unawaited(_commands.close());
    unawaited(_rtcMessages.close());
    super.dispose();
  }

  // -- Kirim -----------------------------------------------------------------

  void _send(Map<String, Object?> message) {
    _transport?.send(jsonEncode(message));
  }

  void _sendPing() => _send({'type': 'ping', 'clientMs': _nowMs()});

  void _sendHeartbeat() {
    // Heartbeat hanya sesudah join; sebelumnya server menolak
    // not_joined. Ping JSON boleh sebelum join untuk ukur jam.
    if (!inRoom || _joining) return;
    final local = _heartbeatProvider?.call();
    myBuffering = local?.buffering ?? myBuffering;
    _lastHeartbeatSentMs = _nowMs();
    _send({
      'type': 'heartbeat',
      'positionSec': local?.positionSec ?? expectedPositionSec(),
      'playing': local?.playing ?? anchor.playing,
      'buffering': local?.buffering ?? false,
    });
  }

  /// Perintah pemutaran hanya boleh dari host (tahap 1 host saja).
  /// Mengembalikan false bila bukan host — pemanggil mengunci UI-nya.
  /// [rate] diterima demi kompatibilitas pemanggil lama tetapi tidak
  /// dikirim: server selalu memakai rate 1.
  bool sendPlay({double? positionSec, double rate = 1.0}) {
    if (!isHost) return false;
    _send({'type': 'play', 'positionSec': ?positionSec});
    return true;
  }

  bool sendPause({double? positionSec, double rate = 1.0}) {
    if (!isHost) return false;
    _send({'type': 'pause', 'positionSec': ?positionSec});
    return true;
  }

  bool sendSeek({required double positionSec, bool? playing}) {
    if (!isHost) return false;
    _send({'type': 'seek', 'positionSec': positionSec, 'playing': ?playing});
    return true;
  }

  bool sendStartCountdown({double positionSec = 0, int? countdownSec}) {
    if (!isHost) return false;
    _send({
      'type': 'start_countdown',
      'positionSec': positionSec,
      'countdownSec': ?countdownSec,
    });
    return true;
  }

  bool sendChangeMedia(WatchPartyMedia next) {
    if (!isHost) return false;
    media = next;
    _send({'type': 'change_media', 'media': next.toJson()});
    notifyListeners();
    return true;
  }

  bool sendEndRoom() {
    if (!isHost) return false;
    _send({'type': 'end_room'});
    return true;
  }

  /// Laporkan buffering segera (selain lewat heartbeat berkala).
  void sendBuffering(bool buffering) {
    myBuffering = buffering;
    _send({'type': 'buffering', 'buffering': buffering});
  }

  /// Laporkan keadaan sumber lokal: unknown|loading|ready|failed.
  /// Host yang melaporkan [durationSec] memperbarui durasi acuan room.
  void sendMediaStatus(String status, {double? durationSec}) {
    if (!const {'unknown', 'loading', 'ready', 'failed'}.contains(status)) {
      return;
    }
    myMediaStatus = status;
    _send({
      'type': 'media_status',
      'status': status,
      if (durationSec != null && durationSec > 0) 'durationSec': durationSec,
    });
  }

  void sendMicState(bool micOn) {
    _send({'type': 'mic_state', 'micOn': micOn});
  }

  void sendRtcOffer(String toParticipantId, String sdp) {
    _send({'type': 'rtc_offer', 'to': toParticipantId, 'sdp': sdp});
  }

  void sendRtcAnswer(String toParticipantId, String sdp) {
    _send({'type': 'rtc_answer', 'to': toParticipantId, 'sdp': sdp});
  }

  void sendRtcIce(String toParticipantId, Map<String, Object?> candidate) {
    _send({'type': 'rtc_ice', 'to': toParticipantId, 'candidate': candidate});
  }

  void sendChat(String text) {
    // Sama seperti sanitasi server supaya gema cocok dengan optimistis.
    final cleaned = _truncateRunes(
      text
          .replaceAll(RegExp(r'[\u0000-\u001F\u007F]'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim(),
      500,
    );
    if (cleaned.isEmpty) return;
    final clientId = _nextLocalId('c');
    _pendingChatClientIds.add(clientId);
    messages.add(
      WatchPartyChatMessage(
        id: clientId,
        clientId: clientId,
        fromId: myId ?? '',
        nickname: _nickname ?? 'Kamu',
        text: cleaned,
        mine: true,
      ),
    );
    _send({'type': 'chat', 'clientId': clientId, 'text': cleaned});
    notifyListeners();
  }

  void sendReaction(String emoji) {
    final clientId = _nextLocalId('r');
    _pendingReactionClientIds.add(clientId);
    lastReaction = WatchPartyReaction(
      id: clientId,
      clientId: clientId,
      fromId: myId ?? '',
      nickname: _nickname ?? 'Kamu',
      emoji: emoji,
      mine: true,
    );
    _send({'type': 'reaction', 'clientId': clientId, 'emoji': emoji});
    notifyListeners();
  }

  /// Buka/tutup panel chat. Membuka panel mengosongkan lencana belum
  /// dibaca; pesan masuk saat panel tertutup menambah lencana.
  void setChatPanelOpen(bool open) {
    if (chatPanelOpen == open && (!open || unreadCount == 0)) return;
    chatPanelOpen = open;
    if (open) unreadCount = 0;
    notifyListeners();
  }

  void _showNotice(String text) {
    notice = text;
    noticeSeq++;
  }

  // -- Terima ----------------------------------------------------------------

  void _onMessage(String raw) {
    if (raw.isEmpty || _disposed) return;
    if (raw == 'pong') return; // auto-response runtime untuk ping literal
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return;
    }
    if (decoded is! Map) return;
    final msg = Map<String, Object?>.from(decoded);
    final type = msg['type'];
    if (type is! String) return;

    final serverMs = msg['serverMs'] is num
        ? (msg['serverMs'] as num).toInt()
        : null;
    final seq = msg['seq'] is num ? (msg['seq'] as num).toInt() : null;

    switch (type) {
      case 'pong':
        final clientMs = msg['clientMs'];
        if (clientMs is num && serverMs != null) {
          // Perkiraan selisih jam: serverMs dikurangi titik tengah
          // perjalanan ping (kirim → terima).
          final midpoint = (clientMs.toInt() + _nowMs()) ~/ 2;
          clockOffsetMs = serverMs - midpoint;
          _clockMeasured = true;
        }
      case 'state':
        _onState(msg, serverMs);
      case 'presence':
        _onPresence(msg);
      case 'host_changed':
        if (seq != null && seq < _lastSeq) return;
        if (seq != null) _lastSeq = seq;
        final nextHost = msg['hostId'];
        hostId = nextHost is String ? nextHost : null;
        isHost = nextHost != null && nextHost == myId;
        hostDisconnected = false;
        participants = [
          for (final p in participants) p.copyWith(isHost: p.id == nextHost),
        ];
        _showNotice(
          isHost
              ? 'Host keluar. Kamu sekarang jadi host.'
              : 'Host keluar ruangan. $hostNickname sekarang jadi host.',
        );
        notifyListeners();
      case 'play' || 'pause' || 'seek' || 'start_countdown':
        _onPlaybackCommand(type, msg, serverMs, seq);
      case 'change_media':
        if (seq != null && seq <= _lastSeq) return;
        if (seq != null) _lastSeq = seq;
        final next = WatchPartyMedia.fromJson(msg['media']);
        if (next != null) {
          media = _mergeLocalSubjectId(next);
          anchor = WatchPartyPlaybackAnchor.fromJson(msg['playback']);
          // Server mengembalikan status media semua peserta ke loading.
          participants = [
            for (final p in participants)
              p.copyWith(mediaStatus: 'loading', durationMismatch: false),
          ];
          if (!isHost) _showNotice('Host mengganti ke ${next.label}');
          _commands.add(
            WatchPartyCommand(
              type: WatchPartyCommandType.changeMedia,
              media: media,
              seq: seq,
              fromId: msg['from'] as String?,
            ),
          );
          notifyListeners();
        }
      case 'media_updated':
        // Durasi acuan host berubah; seq tidak naik untuk pesan ini.
        final next = WatchPartyMedia.fromJson(msg['media']);
        if (next != null) {
          media = _mergeLocalSubjectId(next);
          notifyListeners();
        }
      case 'room_ended':
        _onRoomFinished(
          msg['reason'] as String? ?? 'host_ended',
          'Host mengakhiri ruangan.',
        );
      case 'room_expired':
        _onRoomFinished(
          msg['reason'] as String? ?? 'expired',
          'Ruangan sudah kedaluwarsa.',
        );
      case 'heartbeat_ack':
        _onHeartbeatAck(msg, serverMs, seq);
      case 'buffering':
        final pid = msg['participantId'];
        if (pid is String) {
          participants = [
            for (final p in participants)
              if (p.id == pid)
                p.copyWith(buffering: msg['buffering'] == true)
              else
                p,
          ];
          notifyListeners();
        }
      case 'buffering_ack':
        myBuffering = msg['buffering'] == true;
      case 'resync':
        _onResync(msg, serverMs, seq);
      case 'media_status_ack':
        final status = msg['mediaStatus'];
        if (status is String) myMediaStatus = status;
        _updateParticipant(
          myId,
          (p) => p.copyWith(
            mediaStatus: myMediaStatus,
            durationMismatch: msg['durationMismatch'] == true,
          ),
        );
        notifyListeners();
      case 'participant_updated':
        final participant = WatchPartyParticipant.fromJson(msg['participant']);
        if (participant != null) {
          _upsertParticipant(participant);
          notifyListeners();
        }
      case 'duration_warning':
        double d(Object? v) => v is num ? v.toDouble() : 0;
        durationWarning = WatchPartyDurationWarning(
          hostDurationSec: d(msg['hostDurationSec']),
          yourDurationSec: d(msg['yourDurationSec']),
          diffSec: d(msg['diffSec']),
          thresholdSec: d(msg['thresholdSec']),
        );
        _showNotice(
          'Durasi sumbermu beda dari host, sinkronisasi mungkin kurang pas',
        );
        notifyListeners();
      case 'chat':
        _onChat(msg, serverMs);
      case 'reaction':
        _onReaction(msg, serverMs);
      case 'mic_state':
        final pid = msg['participantId'];
        if (pid is String) {
          _updateParticipant(
            pid,
            (p) => p.copyWith(micOn: msg['micOn'] == true),
          );
          notifyListeners();
        }
      case 'rtc_offer' || 'rtc_answer' || 'rtc_ice':
        _rtcMessages.add(msg);
      case 'left':
        break; // konfirmasi keluar; leave() yang menutup sisi klien
      case 'error':
        _onError(msg);
      default:
        // Pesan tak dikenal diabaikan (kompatibilitas server baru).
        break;
    }
  }

  WatchPartyMedia _mergeLocalSubjectId(WatchPartyMedia next) {
    final local = media;
    if (local?.subjectId != null &&
        local!.title == next.title &&
        local.season == next.season &&
        local.episode == next.episode) {
      return next.copyWith(subjectId: local.subjectId);
    }
    return next;
  }

  void _updateParticipant(
    String? participantId,
    WatchPartyParticipant Function(WatchPartyParticipant) update,
  ) {
    if (participantId == null) return;
    participants = [
      for (final p in participants)
        if (p.id == participantId) update(p) else p,
    ];
  }

  void _upsertParticipant(WatchPartyParticipant participant) {
    final index = participants.indexWhere((p) => p.id == participant.id);
    if (index < 0) {
      participants = [...participants, participant];
    } else {
      final old = participants[index];
      participants = [...participants]
        ..[index] = participant.copyWith(
          playing: old.playing,
          positionSec: old.positionSec,
        );
    }
  }

  void _onRoomFinished(String reason, String message) {
    roomEndedReason = reason;
    _leaving = true;
    _joining = false;
    _heartbeatTimer?.cancel();
    _reconnectTimer?.cancel();
    _connectTimeout?.cancel();
    _sessionToken = null;
    _pendingInitialMedia = null;
    phase = WatchPartyPhase.idle;
    reconnecting = false;
    _showNotice(message);
    final transport = _transport;
    _transport = null;
    unawaited(_subscription?.cancel());
    _subscription = null;
    unawaited(transport?.close());
    notifyListeners();
    _completeJoin();
  }

  void _onState(Map<String, Object?> msg, int? serverMs) {
    _connectTimeout?.cancel();
    _joining = false;
    if (msg['protocolVersion'] is num) {
      protocolVersion = (msg['protocolVersion'] as num).toInt();
    }
    final room = msg['room'];
    if (room is Map) {
      if (room['code'] is String) code = room['code'] as String;
      if (room['createdAtServerMs'] is num) {
        roomCreatedAtServerMs = (room['createdAtServerMs'] as num).toInt();
      }
      if (room['maxParticipants'] is num) {
        maxParticipants = (room['maxParticipants'] as num).toInt();
      }
    }
    final you = msg['you'];
    if (you is Map) {
      myId = you['id'] as String? ?? myId;
      if (you['nickname'] is String) myNickname = you['nickname'] as String;
      isHost = you['isHost'] == true;
      final token = you['sessionToken'];
      if (token is String && token.isNotEmpty) _sessionToken = token;
    }
    hostId = msg['hostId'] as String?;
    final rawParticipants = msg['participants'];
    if (rawParticipants is List) {
      participants = [
        for (final raw in rawParticipants) ?WatchPartyParticipant.fromJson(raw),
      ];
    }
    syncConfig = WatchPartySyncConfig.fromJson(msg['sync']);
    maxParticipants = syncConfig.maxParticipants;
    final serverMedia = WatchPartyMedia.fromJson(msg['media']);
    if (serverMedia != null) {
      media = _mergeLocalSubjectId(serverMedia);
    } else if (_pendingInitialMedia == null) {
      media = null; // host belum memilih film
    }
    anchor = WatchPartyPlaybackAnchor.fromJson(msg['playback']);
    final seq = msg['seq'];
    if (seq is num) _lastSeq = seq.toInt();
    if (serverMs != null && !_clockMeasured) {
      clockOffsetMs = serverMs - _nowMs();
    }
    hostDisconnected = hostParticipant != null && !hostParticipant!.connected;
    phase = WatchPartyPhase.inRoom;
    errorKind = null;
    errorMessage = null;
    reconnecting = false;
    _reconnectAttempt = 0;
    _restartHeartbeatTimer();
    // Host baru: tetapkan film awal room (started tetap false di lobby).
    final initial = _pendingInitialMedia;
    if (initial != null && isHost) {
      _pendingInitialMedia = null;
      _send({'type': 'change_media', 'media': initial.toJson()});
    }
    notifyListeners();
    _completeJoin();
  }

  void _onPresence(Map<String, Object?> msg) {
    final event = msg['event'];
    if (event == 'joined' || event == 'reconnected') {
      final participant = WatchPartyParticipant.fromJson(msg['participant']);
      if (participant != null) {
        final known = participants.any((p) => p.id == participant.id);
        _upsertParticipant(participant);
        if (participant.id == hostId) hostDisconnected = false;
        if (participant.id != myId) {
          _showNotice(
            event == 'reconnected'
                ? '${participant.nickname} tersambung lagi'
                : '${participant.nickname} masuk ruangan',
          );
        }
        if (known && event == 'joined') {
          // Duplikat joined untuk peserta dikenal: state sudah segar.
        }
      }
    } else if (event == 'disconnected') {
      final pid = msg['participantId'];
      if (pid is String) {
        _updateParticipant(
          pid,
          (p) => p.copyWith(connected: false, buffering: false, micOn: false),
        );
        if (pid == hostId) {
          hostDisconnected = true;
          _showNotice('Host terputus, film tetap jalan…');
        } else if (pid != myId) {
          _showNotice('${msg['nickname'] ?? 'Peserta'} terputus…');
        }
      }
    } else if (event == 'left') {
      final pid = msg['participantId'];
      final leaving = participants.where((p) => p.id == pid).firstOrNull;
      participants = participants.where((p) => p.id != pid).toList();
      if (leaving != null && leaving.id != myId) {
        _showNotice('${leaving.nickname} keluar ruangan');
      }
    }
    notifyListeners();
  }

  void _onPlaybackCommand(
    String type,
    Map<String, Object?> msg,
    int? serverMs,
    int? seq,
  ) {
    if (seq != null && seq <= _lastSeq) return; // perintah lama
    if (seq != null) _lastSeq = seq;
    // Siaran server selalu membawa playback lengkap; pakai itu sebagai
    // jangkar persis, bukan menebak dari field perintah saja.
    anchor = WatchPartyPlaybackAnchor.fromJson(msg['playback']);
    final fromId = msg['from'] as String?;
    final mine = fromId != null && fromId == myId;

    final WatchPartyCommand command;
    switch (type) {
      case 'play':
        command = WatchPartyCommand(
          type: WatchPartyCommandType.play,
          // Kompensasi latensi: posisi room sekarang, bukan posisi
          // saat server menyiarkan.
          positionSec: expectedPositionSec(),
          rate: anchor.rate,
          playing: true,
          seq: seq,
          fromId: fromId,
        );
        if (!mine && !isHost) _showNotice('Host melanjutkan film');
      case 'pause':
        command = WatchPartyCommand(
          type: WatchPartyCommandType.pause,
          positionSec: anchor.positionSec,
          rate: anchor.rate,
          seq: seq,
          fromId: fromId,
        );
        if (!mine && !isHost) _showNotice('Host menjeda film');
      case 'seek':
        command = WatchPartyCommand(
          type: WatchPartyCommandType.seek,
          positionSec: expectedPositionSec(),
          rate: anchor.rate,
          playing: anchor.playing && !anchor.inCountdown,
          seq: seq,
          fromId: fromId,
        );
        if (!mine && !isHost) {
          _showNotice(
            'Host melompat ke ${_formatClock(anchor.positionSec.round())}',
          );
        }
      default: // start_countdown
        final startAt = msg['startAtServerMs'] is num
            ? (msg['startAtServerMs'] as num).toInt()
            : anchor.countdownEndsAtServerMs;
        command = WatchPartyCommand(
          type: WatchPartyCommandType.countdown,
          positionSec: anchor.positionSec,
          rate: anchor.rate,
          playing: true,
          startAtServerMs: startAt,
          countdownSec: msg['countdownSec'] is num
              ? (msg['countdownSec'] as num).toInt()
              : null,
          seq: seq,
          fromId: fromId,
        );
    }
    _commands.add(command);
    notifyListeners();
  }

  void _onHeartbeatAck(Map<String, Object?> msg, int? serverMs, int? seq) {
    if (serverMs != null && _lastHeartbeatSentMs != null) {
      final midpoint = (_lastHeartbeatSentMs! + _nowMs()) ~/ 2;
      clockOffsetMs = serverMs - midpoint;
      _clockMeasured = true;
    }
    // playback di ack adalah state room terbaru; seq-nya menandai
    // perintah terakhir yang sudah tercermin di jangkar ini.
    anchor = WatchPartyPlaybackAnchor.fromJson(msg['playback']);
    if (seq != null && seq > _lastSeq) _lastSeq = seq;
    serverExpectedPositionSec = msg['expectedPositionSec'] is num
        ? (msg['expectedPositionSec'] as num).toDouble()
        : null;
    heartbeatDriftSec = msg['driftSec'] is num
        ? (msg['driftSec'] as num).toDouble()
        : null;
    final decision = msg['decision'];
    if (decision is Map) {
      final action = switch (decision['action']) {
        'rate' => DriftAction.rateAdjust,
        'seek' => DriftAction.seek,
        _ => DriftAction.none,
      };
      serverDriftDecision = DriftDecision(
        action: action,
        // Tanda dibalik ke konvensi klien (positif = tertinggal).
        driftSec: -(heartbeatDriftSec ?? 0),
        suggestedRate: decision['rate'] is num
            ? (decision['rate'] as num).toDouble()
            : anchor.rate,
      );
      // Keputusan seek server diterapkan peserta (bukan host, bukan
      // saat countdown/buffering — server sendiri memberi none saat
      // buffering). Koreksi rate dibaca pemutar dari
      // serverDriftDecision / decideDrift lokal.
      if (action == DriftAction.seek &&
          !isHost &&
          started &&
          !anchor.inCountdown) {
        _commands.add(
          WatchPartyCommand(
            type: WatchPartyCommandType.seek,
            positionSec: expectedPositionSec(),
            rate: anchor.rate,
            playing: anchor.playing,
            seq: seq,
          ),
        );
      }
    }
    notifyListeners();
  }

  void _onResync(Map<String, Object?> msg, int? serverMs, int? seq) {
    if (seq != null && seq > _lastSeq) _lastSeq = seq;
    final position = msg['positionSec'] is num
        ? (msg['positionSec'] as num).toDouble()
        : anchor.positionSec;
    final phase = msg['phase'] as String? ?? anchor.phase;
    final playing = msg['playing'] == true;
    anchor = WatchPartyPlaybackAnchor(
      playing: phase == 'countdown' || playing,
      started: true,
      phase: phase,
      positionSec: position,
      currentPositionSec: position,
      updatedAtServerMs: serverMs ?? serverNowMs(),
      rate: anchor.rate,
      countdownEndsAtServerMs: msg['countdownEndsAtServerMs'] is num
          ? (msg['countdownEndsAtServerMs'] as num).toInt()
          : null,
    );
    if (phase == 'countdown') {
      _commands.add(
        WatchPartyCommand(
          type: WatchPartyCommandType.countdown,
          positionSec: position,
          rate: anchor.rate,
          playing: true,
          startAtServerMs: anchor.countdownEndsAtServerMs,
          seq: seq,
        ),
      );
    } else {
      _commands.add(
        WatchPartyCommand(
          type: WatchPartyCommandType.seek,
          // Kompensasi latensi perjalanan pesan resync.
          positionSec: expectedPositionSec(),
          rate: anchor.rate,
          playing: playing,
          seq: seq,
        ),
      );
    }
    _showNotice('Mengejar posisi ruangan');
    notifyListeners();
  }

  void _onChat(Map<String, Object?> msg, int? serverMs) {
    final serverId = msg['id'] as String?;
    final clientId = msg['clientId'] as String?;
    // Gema pesan sendiri: cocokkan clientId, ganti id lokal dengan id
    // resmi server, jangan tampilkan dua kali / hitung belum dibaca.
    if (clientId != null && _pendingChatClientIds.remove(clientId)) {
      final index = messages.indexWhere((m) => m.clientId == clientId);
      if (index >= 0 && serverId != null) {
        messages[index] = messages[index].copyWith(
          id: serverId,
          serverMs: serverMs,
        );
      }
      notifyListeners();
      return;
    }
    if (serverId != null && messages.any((m) => m.id == serverId)) return;
    final text = msg['text'];
    if (text is! String || text.trim().isEmpty) return;
    // Server lama tanpa gema clientId: pesan dari diri sendiri yang
    // teksnya sama dengan optimistis terakhir dianggap gema.
    if (msg['from'] == myId &&
        messages.any((m) => m.mine && m.text == text.trim())) {
      return;
    }
    final message = WatchPartyChatMessage(
      id: serverId ?? _nextLocalId('c'),
      clientId: clientId,
      fromId: msg['from'] as String? ?? '',
      nickname: msg['nickname'] as String? ?? 'Peserta',
      text: text.trim(),
      mine: msg['from'] == myId,
      serverMs: serverMs,
    );
    messages.add(message);
    if (!message.mine) {
      lastIncomingMessage = message;
      if (!chatPanelOpen) unreadCount++;
    }
    notifyListeners();
  }

  void _onReaction(Map<String, Object?> msg, int? serverMs) {
    final serverId = msg['id'] as String?;
    final clientId = msg['clientId'] as String?;
    if (clientId != null && _pendingReactionClientIds.remove(clientId)) {
      if (lastReaction?.clientId == clientId && serverId != null) {
        lastReaction = lastReaction!.copyWith(id: serverId, serverMs: serverMs);
      }
      notifyListeners();
      return;
    }
    if (serverId != null && lastReaction?.id == serverId) return;
    if (msg['from'] == myId &&
        lastReaction?.mine == true &&
        lastReaction?.emoji == msg['emoji']) {
      return; // gema server lama tanpa clientId
    }
    lastReaction = WatchPartyReaction(
      id: serverId ?? _nextLocalId('r'),
      clientId: clientId,
      fromId: msg['from'] as String? ?? '',
      nickname: msg['nickname'] as String? ?? 'Peserta',
      emoji: msg['emoji'] as String? ?? '😂',
      mine: msg['from'] == myId,
      serverMs: serverMs,
    );
    notifyListeners();
  }

  void _onError(Map<String, Object?> msg) {
    final code = msg['code'] as String?;
    final message = msg['message'] as String?;
    final forType = msg['forType'] as String?;
    lastErrorCode = code;
    retryAfterMs = msg['retryAfterMs'] is num
        ? (msg['retryAfterMs'] as num).toInt()
        : null;

    // Chat/reaksi yang ditolak (rate limit / tidak sah): tarik kembali
    // tampilan optimistisnya.
    if (forType == 'chat' && _pendingChatClientIds.isNotEmpty) {
      final clientId = _pendingChatClientIds.last;
      _pendingChatClientIds.remove(clientId);
      messages.removeWhere((m) => m.clientId == clientId);
    }
    if (forType == 'reaction' && _pendingReactionClientIds.isNotEmpty) {
      final clientId = _pendingReactionClientIds.last;
      _pendingReactionClientIds.remove(clientId);
      if (lastReaction?.clientId == clientId) lastReaction = null;
    }

    const fatalJoinCodes = {
      'room_not_found',
      'room_full',
      'invalid_host_token',
      'invalid_nickname',
      'join_timeout',
    };
    final joinRateLimited = code == 'rate_limited' && forType == 'join';
    if (_joining && (fatalJoinCodes.contains(code) || joinRateLimited)) {
      _pendingInitialMedia = null;
      _failJoin(
        switch (code) {
          'room_not_found' => WatchPartyErrorKind.roomNotFound,
          'room_full' => WatchPartyErrorKind.roomFull,
          'invalid_host_token' => WatchPartyErrorKind.invalidHostToken,
          'invalid_nickname' => WatchPartyErrorKind.invalidNickname,
          'rate_limited' => WatchPartyErrorKind.rateLimited,
          _ => WatchPartyErrorKind.server,
        },
        message ??
            switch (code) {
              'room_not_found' =>
                'Ruangan tidak ditemukan. Cek lagi kodenya ya.',
              'room_full' =>
                'Ruangan sudah penuh (maksimal $watchPartyMaxParticipants orang).',
              _ => 'Server ruangan menolak permintaan.',
            },
      );
      return;
    }
    if (code == 'already_joined') return;
    _showNotice(message ?? 'Permintaan ditolak server ruangan.');
    notifyListeners();
  }

  static String _formatClock(int totalSeconds) {
    final s = totalSeconds < 0 ? 0 : totalSeconds;
    final h = s ~/ 3600;
    final m = (s % 3600) ~/ 60;
    final sec = s % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = sec.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$m:$ss';
  }
}
