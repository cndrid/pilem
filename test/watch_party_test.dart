import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Title;
import 'package:pilem/models/catalog.dart';
import 'package:pilem/services/remote_config.dart';
import 'package:pilem/services/watch_party.dart';
import 'package:pilem/services/watch_party_resolver.dart';
import 'package:pilem/widgets/watch_party_widgets.dart';

class _FakeTransport implements WatchPartyTransport {
  final StreamController<String> _incoming = StreamController<String>();
  final List<Map<String, Object?>> sent = [];
  bool closed = false;

  @override
  int? closeCode;
  @override
  String? closeReason;

  @override
  Stream<String> get messages => _incoming.stream;

  @override
  void send(String data) {
    sent.add(Map<String, Object?>.from(jsonDecode(data) as Map));
  }

  @override
  Future<void> close() async {
    closed = true;
    closeCode ??= 1000;
    if (!_incoming.isClosed) await _incoming.close();
  }

  void inject(Map<String, Object?> message) {
    _incoming.add(jsonEncode(message));
  }

  Future<void> dropConnection([int code = 1006]) async {
    closeCode = code;
    await _incoming.close();
  }

  Map<String, Object?> lastSent(String type) =>
      sent.lastWhere((m) => m['type'] == type);
}

const _media = WatchPartyMedia(
  title: 'Fallout',
  year: 2025,
  kind: 'series',
  season: 1,
  episode: 1,
  providerHint: 'hdplay4u',
  subjectId: 'abc',
  durationSec: 4440,
);

Map<String, Object?> _participantJson(
  String id,
  String nickname, {
  bool isHost = false,
  bool connected = true,
  bool buffering = false,
  String mediaStatus = 'ready',
}) => {
  'id': id,
  'nickname': nickname,
  'isHost': isHost,
  'connected': connected,
  'buffering': buffering,
  'micOn': false,
  'mediaStatus': mediaStatus,
  'durationMismatch': false,
  'joinedAtServerMs': 999000,
};

Map<String, Object?> _playbackJson({
  bool started = false,
  String phase = 'idle',
  double positionSec = 0,
  int serverMs = 1000000,
  int? countdownEndsAtServerMs,
}) => {
  // playing efektif server: false selama countdown belum habis.
  'playing': phase == 'playing',
  'started': started,
  'phase': phase,
  'positionSec': positionSec,
  'currentPositionSec': positionSec,
  'updatedAtServerMs': serverMs,
  'rate': 1,
  'countdownEndsAtServerMs': countdownEndsAtServerMs,
};

const _syncJson = {
  'heartbeatIntervalSec': 5,
  'driftIgnoreBelowSec': 0.5,
  'driftRateAdjustUpToSec': 2,
  'driftSeekAboveSec': 2,
  'driftRateBehind': 1.05,
  'driftRateAhead': 0.95,
  'durationWarnAboveSec': 15,
  'countdownDefaultSec': 3,
  'bufferingPolicy': 'continue_others_resync_on_recovery',
  'controlPolicy': 'host_only',
  'maxParticipants': 4,
};

/// State persis bentuk server Worker (PROTOCOL.md Bab 2).
Map<String, Object?> _stateMessage({
  bool isHost = true,
  bool started = false,
  String phase = 'idle',
  double positionSec = 0,
  int serverMs = 1000000,
  bool withMedia = true,
  int seq = 0,
}) {
  return {
    'type': 'state',
    'protocolVersion': 1,
    'serverMs': serverMs,
    'seq': seq,
    'room': {
      'code': '483920',
      'createdAtServerMs': serverMs - 1000,
      'maxParticipants': 4,
    },
    'you': {
      'id': 'p_me',
      'nickname': 'Mirza',
      'isHost': isHost,
      'sessionToken': 'st_token',
    },
    'hostId': isHost ? 'p_me' : 'p_host',
    'participants': [
      _participantJson(
        isHost ? 'p_me' : 'p_host',
        isHost ? 'Mirza' : 'Wiwik',
        isHost: true,
      ),
      if (!isHost) _participantJson('p_me', 'Mirza'),
    ],
    'media': withMedia ? _media.toJson() : null,
    'playback': _playbackJson(
      started: started,
      phase: phase,
      positionSec: positionSec,
      serverMs: serverMs,
    ),
    'sync': _syncJson,
  };
}

class _FakeRoomCreator {
  Uri? uri;
  Map<String, Object?>? body;
  int statusCode = 201;
  Map<String, Object?> json = {
    'code': '483920',
    'hostToken': 'ht_rahasia',
    'websocketPath': '/rooms/483920/ws',
    'maxParticipants': 4,
    'protocolVersion': 1,
    'serverMs': 1000000,
  };
  Object? error;

  Future<({int statusCode, Map<String, Object?> json})> call(
    Uri uri,
    Map<String, Object?> body,
  ) async {
    this.uri = uri;
    this.body = body;
    if (error != null) throw error!;
    return (statusCode: statusCode, json: json);
  }
}

Future<
  ({
    WatchPartyController controller,
    _FakeTransport transport,
    _FakeRoomCreator creator,
  })
>
_hostInRoom({int nowMs = 1000000}) async {
  final transport = _FakeTransport();
  final creator = _FakeRoomCreator();
  Uri? wsUri;
  final controller = WatchPartyController(
    transportFactory: (uri) async {
      wsUri = uri;
      return transport;
    },
    roomCreator: creator.call,
    nowMs: () => nowMs,
  );
  final future = controller.createRoom(
    baseUrl: defaultWatchPartyUrl,
    nickname: 'Mirza',
    media: _media,
  );
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
  expect(
    wsUri.toString(),
    'wss://pilem-nonton.cancilripay.workers.dev/rooms/483920/ws',
  );
  // Room baru: media masih null, playback idle/belum mulai.
  transport.inject(_stateMessage(serverMs: nowMs, withMedia: false));
  await future;
  // Gema change_media awal dari server: fase paused, started tetap false.
  transport.inject({
    'type': 'change_media',
    'media': _media.toJson(),
    'playback': _playbackJson(phase: 'paused', serverMs: nowMs),
    'seq': 1,
    'from': 'p_me',
    'serverMs': nowMs,
  });
  await Future<void>.delayed(Duration.zero);
  return (controller: controller, transport: transport, creator: creator);
}

Future<({WatchPartyController controller, _FakeTransport transport})>
_participantInRoom({int nowMs = 1000000, bool started = true}) async {
  final transport = _FakeTransport();
  final controller = WatchPartyController(
    transportFactory: (_) async => transport,
    nowMs: () => nowMs,
  );
  final future = controller.joinRoom(
    baseUrl: defaultWatchPartyUrl,
    code: '483920',
    nickname: 'Mirza',
  );
  await Future<void>.delayed(Duration.zero);
  transport.inject(
    _stateMessage(
      isHost: false,
      started: started,
      phase: started ? 'playing' : 'paused',
      positionSec: started ? 100 : 0,
      serverMs: nowMs,
      seq: 1,
    ),
  );
  await future;
  return (controller: controller, transport: transport);
}

void main() {
  group('alamat + kode ruangan', () {
    test('https menjadi wss /rooms/{code}/ws, http untuk POST /rooms', () {
      expect(
        watchPartyWebSocketUri(
          'https://pilem-nonton.cancilripay.workers.dev',
          '483920',
        ).toString(),
        'wss://pilem-nonton.cancilripay.workers.dev/rooms/483920/ws',
      );
      expect(
        watchPartyWebSocketUri('http://localhost:8787/', '000042').toString(),
        'ws://localhost:8787/rooms/000042/ws',
      );
      expect(
        watchPartyHttpUri(
          'https://pilem-nonton.cancilripay.workers.dev/',
          '/rooms',
        ).toString(),
        'https://pilem-nonton.cancilripay.workers.dev/rooms',
      );
    });

    test('kode 6 digit + tampilan berkelompok', () {
      expect(isValidRoomCode('483920'), isTrue);
      expect(isValidRoomCode('48392'), isFalse);
      expect(isValidRoomCode('48392a'), isFalse);
      expect(formatRoomCode('483920'), '483 920');
    });

    test('remote-config watchPartyUrl dibaca, yang tidak valid ditolak', () {
      final config = RemoteConfig.fromJson(
        jsonDecode(
          '{"watchPartyUrl":"https://pilem-nonton.cancilripay.workers.dev/"}',
        ),
      );
      expect(
        config.watchPartyUrl,
        'https://pilem-nonton.cancilripay.workers.dev',
      );
      final invalid = RemoteConfig.fromJson(
        jsonDecode('{"watchPartyUrl":"javascript:alert(1)"}'),
      );
      expect(invalid.watchPartyUrl, isNull);
    });

    test('media toJson sesuai sanitasi server, subjectId tidak dikirim', () {
      final json = const WatchPartyMedia(
        title: 'Fallout',
        kind: 'series',
        season: 1,
        episode: 1,
        posterUrl: 'http://tidak-aman.example/p.jpg',
        providerHint: 'HDPlay4u',
        subjectId: 'abc',
        durationSec: 4440,
      ).toJson();
      expect(json.containsKey('subjectId'), isFalse);
      expect(json.containsKey('posterUrl'), isFalse); // hanya https
      expect(json['providerHint'], 'hdplay4u');
      final parsed = WatchPartyMedia.fromJson({
        'title': 'Frieren',
        'kind': 'anime',
        'season': 1,
        'episode': 3,
        'durationSec': 1440.5,
        'providerHint': 'samehadaku',
        'subjectId': 'tidak-dari-server',
      });
      expect(parsed?.kind, 'anime');
      expect(parsed?.isSeries, isTrue);
      expect(parsed?.durationSec, 1441);
      expect(parsed?.subjectId, isNull);
    });
  });

  group('jangkar posisi + drift', () {
    test('posisi berjalan sejak updatedAt, diam saat jeda/countdown', () {
      const playing = WatchPartyPlaybackAnchor(
        playing: true,
        started: true,
        phase: 'playing',
        positionSec: 100,
        updatedAtServerMs: 10000,
        rate: 1.0,
      );
      expect(playing.expectedAt(12500), 102.5);
      const paused = WatchPartyPlaybackAnchor(
        started: true,
        phase: 'paused',
        positionSec: 100,
        updatedAtServerMs: 10000,
      );
      expect(paused.expectedAt(99999), 100);
      // Countdown: posisi diam sampai countdownEndsAtServerMs.
      const countdown = WatchPartyPlaybackAnchor(
        playing: true,
        started: true,
        phase: 'countdown',
        positionSec: 0,
        updatedAtServerMs: 10000,
        countdownEndsAtServerMs: 13000,
      );
      expect(countdown.expectedAt(10000), 0);
      expect(countdown.expectedAt(14500), 1.5);
      // Lobby: change_media awal fase paused tetapi belum started.
      final lobby = WatchPartyPlaybackAnchor.fromJson(
        _playbackJson(phase: 'paused'),
      );
      expect(lobby.started, isFalse);
      expect(lobby.playing, isFalse);
    });

    test('ambang drift: abaikan / kecepatan / seek, pause longgar', () {
      expect(
        decideDrift(expectedSec: 100, actualSec: 100.4).action,
        DriftAction.none,
      );
      final behind = decideDrift(expectedSec: 101, actualSec: 100);
      expect(behind.action, DriftAction.rateAdjust);
      expect(behind.suggestedRate, closeTo(1.05, 0.001));
      final ahead = decideDrift(expectedSec: 99, actualSec: 100);
      expect(ahead.action, DriftAction.rateAdjust);
      expect(ahead.suggestedRate, closeTo(0.95, 0.001));
      expect(
        decideDrift(expectedSec: 102, actualSec: 100).action,
        DriftAction.rateAdjust,
      );
      expect(
        decideDrift(expectedSec: 112, actualSec: 100).action,
        DriftAction.seek,
      );
      // Saat pause selisih sampai 2 detik diabaikan server.
      expect(
        decideDrift(expectedSec: 101.5, actualSec: 100, playing: false).action,
        DriftAction.none,
      );
      expect(
        decideDrift(expectedSec: 103, actualSec: 100, playing: false).action,
        DriftAction.seek,
      );
    });
  });

  group('buat + gabung ruangan', () {
    test('create = POST /rooms + join hostToken + change_media awal', () async {
      final (:controller, :transport, :creator) = await _hostInRoom();
      addTearDown(controller.dispose);
      expect(creator.uri.toString(), '$defaultWatchPartyUrl/rooms');
      expect(creator.body, {'nickname': 'Mirza'});
      expect(transport.sent.any((m) => m['type'] == 'create'), isFalse);
      final join = transport.sent.firstWhere((m) => m['type'] == 'join');
      expect(join['code'], '483920');
      expect(join['hostToken'], 'ht_rahasia');
      expect(join.containsKey('sessionToken'), isFalse);
      final change = transport.lastSent('change_media');
      expect((change['media'] as Map)['title'], 'Fallout');
      expect((change['media'] as Map).containsKey('subjectId'), isFalse);
      expect(controller.inRoom, isTrue);
      expect(controller.isHost, isTrue);
      expect(controller.code, '483920');
      expect(controller.participants, hasLength(1));
      expect(controller.started, isFalse); // masih lobby
      expect(controller.media?.subjectId, 'abc'); // lokal host dipertahankan
      expect(controller.syncConfig.heartbeatIntervalSec, 5);
      expect(controller.maxParticipants, 4);
    });

    test(
      'POST /rooms gagal -> error server, tidak membuka WebSocket',
      () async {
        final creator = _FakeRoomCreator()
          ..statusCode = 400
          ..json = {
            'error': {'code': 'invalid_nickname', 'message': 'Nama tidak sah'},
          };
        var wsOpened = false;
        final controller = WatchPartyController(
          transportFactory: (_) async {
            wsOpened = true;
            return _FakeTransport();
          },
          roomCreator: creator.call,
          nowMs: () => 1000000,
        );
        addTearDown(controller.dispose);
        await controller.createRoom(
          baseUrl: defaultWatchPartyUrl,
          nickname: 'Mirza',
          media: _media,
        );
        expect(wsOpened, isFalse);
        expect(controller.errorKind, WatchPartyErrorKind.invalidNickname);
        expect(controller.errorMessage, 'Nama tidak sah');
      },
    );

    test('kode salah -> roomNotFound dengan pesan jelas', () async {
      final transport = _FakeTransport();
      final controller = WatchPartyController(
        transportFactory: (_) async => transport,
        nowMs: () => 1000000,
      );
      addTearDown(controller.dispose);
      final future = controller.joinRoom(
        baseUrl: defaultWatchPartyUrl,
        code: '000000',
        nickname: 'Mirza',
      );
      await Future<void>.delayed(Duration.zero);
      expect(transport.lastSent('join')['code'], '000000');
      transport.inject({
        'type': 'error',
        'code': 'room_not_found',
        'message': 'Room tidak ditemukan. Cek lagi kodenya ya.',
        'forType': 'join',
        'serverMs': 1000000,
      });
      await future;
      expect(controller.phase, WatchPartyPhase.error);
      expect(controller.errorKind, WatchPartyErrorKind.roomNotFound);
      expect(controller.errorMessage, contains('tidak ditemukan'));
    });

    test(
      'ruangan penuh -> roomFull; hostToken salah -> invalidHostToken',
      () async {
        for (final (code, kind, closeCode) in [
          ('room_full', WatchPartyErrorKind.roomFull, 4409),
          ('invalid_host_token', WatchPartyErrorKind.invalidHostToken, 4403),
          ('rate_limited', WatchPartyErrorKind.rateLimited, 4429),
        ]) {
          final transport = _FakeTransport();
          final controller = WatchPartyController(
            transportFactory: (_) async => transport,
            nowMs: () => 1000000,
          );
          addTearDown(controller.dispose);
          final future = controller.joinRoom(
            baseUrl: defaultWatchPartyUrl,
            code: '483920',
            nickname: 'Mirza',
          );
          await Future<void>.delayed(Duration.zero);
          transport.inject({
            'type': 'error',
            'code': code,
            'forType': 'join',
            if (code == 'rate_limited') 'retryAfterMs': 60000,
          });
          await future;
          expect(controller.errorKind, kind, reason: code);
          await transport.dropConnection(closeCode);
          await Future<void>.delayed(Duration.zero);
          expect(controller.phase, WatchPartyPhase.error, reason: code);
          expect(controller.reconnecting, isFalse, reason: code);
          if (code == 'rate_limited') {
            expect(controller.retryAfterMs, 60000);
          }
        }
      },
    );

    test('server tidak terjangkau -> error koneksi', () async {
      final controller = WatchPartyController(
        transportFactory: (_) async => throw Exception('offline'),
        nowMs: () => 1000000,
      );
      addTearDown(controller.dispose);
      await controller.joinRoom(
        baseUrl: defaultWatchPartyUrl,
        code: '483920',
        nickname: 'Mirza',
      );
      expect(controller.errorKind, WatchPartyErrorKind.connection);
    });

    test('state media null: peserta menunggu host memilih film', () async {
      final transport = _FakeTransport();
      final controller = WatchPartyController(
        transportFactory: (_) async => transport,
        nowMs: () => 1000000,
      );
      addTearDown(controller.dispose);
      final future = controller.joinRoom(
        baseUrl: defaultWatchPartyUrl,
        code: '483920',
        nickname: 'Mirza',
      );
      await Future<void>.delayed(Duration.zero);
      transport.inject(_stateMessage(isHost: false, withMedia: false));
      await future;
      expect(controller.inRoom, isTrue);
      expect(controller.media, isNull);
      expect(controller.started, isFalse);
      expect(controller.participants.first.mediaStatus, 'ready');
    });
  });

  group('kontrol host saja', () {
    test('peserta tidak bisa mengirim play/pause/seek/countdown', () async {
      final (:controller, :transport) = await _participantInRoom();
      addTearDown(controller.dispose);
      final before = transport.sent.length;
      expect(controller.sendPlay(positionSec: 10), isFalse);
      expect(controller.sendPause(positionSec: 10), isFalse);
      expect(controller.sendSeek(positionSec: 10, playing: true), isFalse);
      expect(controller.sendStartCountdown(), isFalse);
      expect(controller.sendChangeMedia(_media), isFalse);
      expect(controller.sendEndRoom(), isFalse);
      expect(transport.sent.length, before);
    });

    test('host mengirim perintah persis bentuk server (tanpa rate)', () async {
      final (:controller, :transport, creator: _) = await _hostInRoom();
      addTearDown(controller.dispose);
      expect(controller.sendStartCountdown(countdownSec: 3), isTrue);
      expect(controller.sendPause(positionSec: 42, rate: 1.5), isTrue);
      expect(controller.sendSeek(positionSec: 100, playing: false), isTrue);
      expect(controller.sendPlay(positionSec: 100), isTrue);
      expect(transport.lastSent('start_countdown'), {
        'type': 'start_countdown',
        'positionSec': 0.0,
        'countdownSec': 3,
      });
      expect(transport.lastSent('pause').containsKey('rate'), isFalse);
      expect(transport.lastSent('play').containsKey('rate'), isFalse);
      expect(transport.lastSent('seek')['playing'], isFalse);
    });

    test('perintah host diterapkan peserta, seq lama dibuang', () async {
      final (:controller, :transport) = await _participantInRoom();
      addTearDown(controller.dispose);
      final commands = <WatchPartyCommand>[];
      final sub = controller.commands.listen(commands.add);
      addTearDown(sub.cancel);

      transport.inject({
        'type': 'pause',
        'positionSec': 120.0,
        'seq': 5,
        'from': 'p_host',
        'serverMs': 1000000,
        'playback': _playbackJson(
          started: true,
          phase: 'paused',
          positionSec: 120,
        ),
      });
      await Future<void>.delayed(Duration.zero);
      expect(commands, hasLength(1));
      expect(commands.single.type, WatchPartyCommandType.pause);
      expect(controller.anchor.playing, isFalse);
      expect(controller.expectedPositionSec(), 120);
      expect(controller.notice, contains('menjeda'));

      transport.inject({
        'type': 'play',
        'positionSec': 120.0,
        'seq': 5,
        'from': 'p_host',
        'serverMs': 1000000,
        'playback': _playbackJson(
          started: true,
          phase: 'playing',
          positionSec: 120,
        ),
      });
      await Future<void>.delayed(Duration.zero);
      expect(commands, hasLength(1));
      expect(controller.anchor.playing, isFalse);
    });

    test('countdown memakai startAtServerMs server', () async {
      final (:controller, :transport) = await _participantInRoom(
        started: false,
      );
      addTearDown(controller.dispose);
      transport.inject({
        'type': 'start_countdown',
        'positionSec': 0,
        'countdownSec': 3,
        'startAtServerMs': 1003000,
        'seq': 2,
        'from': 'p_host',
        'serverMs': 1000000,
        'playback': _playbackJson(
          started: true,
          phase: 'countdown',
          countdownEndsAtServerMs: 1003000,
        ),
      });
      await Future<void>.delayed(Duration.zero);
      expect(controller.started, isTrue);
      expect(controller.anchor.playing, isTrue); // niat putar
      expect(controller.countdownRemainingMs(), 3000);
      expect(controller.expectedPositionSec(), 0);
    });

    test('forbidden_host_only hanya pemberitahuan, tetap di room', () async {
      final (:controller, :transport) = await _participantInRoom();
      addTearDown(controller.dispose);
      transport.inject({
        'type': 'error',
        'code': 'forbidden_host_only',
        'message': 'Hanya host yang bisa mengontrol pemutaran.',
        'forType': 'pause',
        'serverMs': 1000000,
      });
      await Future<void>.delayed(Duration.zero);
      expect(controller.inRoom, isTrue);
      expect(controller.notice, contains('Hanya host'));
      expect(controller.lastErrorCode, 'forbidden_host_only');
    });
  });

  group('heartbeat, buffering, resync, status media', () {
    test('heartbeat_ack: keputusan rate disimpan, seek diterapkan', () async {
      final (:controller, :transport) = await _participantInRoom();
      addTearDown(controller.dispose);
      final commands = <WatchPartyCommand>[];
      final sub = controller.commands.listen(commands.add);
      addTearDown(sub.cancel);

      // Tertinggal 1 detik: server driftSec -1 -> rate 1.05.
      transport.inject({
        'type': 'heartbeat_ack',
        'serverMs': 1000000,
        'seq': 1,
        'playback': _playbackJson(
          started: true,
          phase: 'playing',
          positionSec: 101,
        ),
        'expectedPositionSec': 101.0,
        'driftSec': -1.0,
        'decision': {'action': 'rate', 'rate': 1.05, 'reason': 'tertinggal'},
      });
      await Future<void>.delayed(Duration.zero);
      expect(controller.serverDriftDecision?.action, DriftAction.rateAdjust);
      expect(controller.serverDriftDecision?.suggestedRate, 1.05);
      expect(controller.serverDriftDecision?.driftSec, 1.0);
      expect(commands, isEmpty);

      // Tertinggal jauh: seek ke posisi room.
      transport.inject({
        'type': 'heartbeat_ack',
        'serverMs': 1000000,
        'seq': 1,
        'playback': _playbackJson(
          started: true,
          phase: 'playing',
          positionSec: 130,
        ),
        'expectedPositionSec': 130.0,
        'driftSec': -30.0,
        'decision': {'action': 'seek', 'reason': 'drift_besar'},
      });
      await Future<void>.delayed(Duration.zero);
      expect(commands.single.type, WatchPartyCommandType.seek);
      expect(commands.single.positionSec, 130);
      expect(commands.single.playing, isTrue);
    });

    test('buffering disiarkan, resync melompat ke posisi room', () async {
      final (:controller, :transport) = await _participantInRoom();
      addTearDown(controller.dispose);
      final commands = <WatchPartyCommand>[];
      final sub = controller.commands.listen(commands.add);
      addTearDown(sub.cancel);

      controller.sendBuffering(true);
      expect(transport.lastSent('buffering'), {
        'type': 'buffering',
        'buffering': true,
      });
      transport.inject({
        'type': 'buffering',
        'participantId': 'p_host',
        'nickname': 'Wiwik',
        'buffering': true,
        'serverMs': 1000000,
      });
      await Future<void>.delayed(Duration.zero);
      expect(
        controller.participants.firstWhere((p) => p.id == 'p_host').buffering,
        isTrue,
      );

      transport.inject({
        'type': 'resync',
        'reason': 'buffering_recovered',
        'positionSec': 900.0,
        'playing': true,
        'phase': 'playing',
        'countdownEndsAtServerMs': null,
        'seq': 1,
        'serverMs': 1000000,
      });
      await Future<void>.delayed(Duration.zero);
      expect(commands.single.type, WatchPartyCommandType.seek);
      expect(commands.single.positionSec, 900);
      expect(controller.expectedPositionSec(), 900);
    });

    test('media_status, participant_updated, duration_warning', () async {
      final (:controller, :transport) = await _participantInRoom();
      addTearDown(controller.dispose);
      controller.sendMediaStatus('ready', durationSec: 4500);
      expect(transport.lastSent('media_status'), {
        'type': 'media_status',
        'status': 'ready',
        'durationSec': 4500.0,
      });
      transport.inject({
        'type': 'duration_warning',
        'hostDurationSec': 4440,
        'yourDurationSec': 4500,
        'diffSec': 60,
        'thresholdSec': 15,
        'serverMs': 1000000,
      });
      transport.inject({
        'type': 'participant_updated',
        'participant': {
          ..._participantJson('p_host', 'Wiwik', isHost: true),
          'mediaStatus': 'failed',
          'durationMismatch': true,
        },
        'serverMs': 1000000,
      });
      await Future<void>.delayed(Duration.zero);
      expect(controller.durationWarning?.diffSec, 60);
      expect(controller.notice, contains('Durasi sumbermu beda'));
      final host = controller.participants.firstWhere((p) => p.id == 'p_host');
      expect(host.mediaStatus, 'failed');
      expect(host.durationMismatch, isTrue);
    });

    test('media_updated memperbarui durasi tanpa perintah pemutar', () async {
      final (:controller, :transport) = await _participantInRoom();
      addTearDown(controller.dispose);
      transport.inject({
        'type': 'media_updated',
        'media': {..._media.toJson(), 'durationSec': 4500},
        'seq': 1,
        'serverMs': 1000000,
      });
      await Future<void>.delayed(Duration.zero);
      expect(controller.media?.durationSec, 4500);
    });
  });

  group('chat + lencana belum dibaca', () {
    test('panel tertutup menambah lencana, membuka mengosongkan', () async {
      final (:controller, :transport) = await _participantInRoom();
      addTearDown(controller.dispose);

      void incomingChat(String id, String text) {
        transport.inject({
          'type': 'chat',
          'id': id,
          'from': 'p_host',
          'nickname': 'Wiwik',
          'text': text,
          'serverMs': 1000000,
        });
      }

      incomingChat('m_1', 'halo');
      incomingChat('m_2', 'siap?');
      await Future<void>.delayed(Duration.zero);
      expect(controller.unreadCount, 2);
      expect(controller.messages, hasLength(2));

      controller.setChatPanelOpen(true);
      expect(controller.unreadCount, 0);

      incomingChat('m_3', 'gas');
      await Future<void>.delayed(Duration.zero);
      expect(controller.unreadCount, 0);

      controller.setChatPanelOpen(false);
      incomingChat('m_4', 'jangan spoiler');
      await Future<void>.delayed(Duration.zero);
      expect(controller.unreadCount, 1);
    });

    test('gema sendiri cocok lewat clientId, id jadi id server', () async {
      final (:controller, :transport) = await _participantInRoom();
      addTearDown(controller.dispose);
      controller.sendChat('halo semua');
      expect(controller.messages, hasLength(1));
      expect(controller.unreadCount, 0);
      final sentChat = transport.lastSent('chat');
      expect(sentChat.containsKey('id'), isFalse);
      expect(sentChat['clientId'], isNotNull);
      transport.inject({
        'type': 'chat',
        'id': 'm_resmi',
        'clientId': sentChat['clientId'],
        'from': 'p_me',
        'nickname': 'Mirza',
        'text': 'halo semua',
        'serverMs': 1000000,
      });
      await Future<void>.delayed(Duration.zero);
      expect(controller.messages, hasLength(1));
      expect(controller.messages.single.id, 'm_resmi');
      expect(controller.messages.single.mine, isTrue);
    });

    test('chat ditolak rate limit: optimistis ditarik kembali', () async {
      final (:controller, :transport) = await _participantInRoom();
      addTearDown(controller.dispose);
      controller.sendChat('spam');
      expect(controller.messages, hasLength(1));
      transport.inject({
        'type': 'error',
        'code': 'rate_limited',
        'message': 'Chat terlalu cepat, tunggu sebentar ya.',
        'forType': 'chat',
        'retryAfterMs': 5000,
        'serverMs': 1000000,
      });
      await Future<void>.delayed(Duration.zero);
      expect(controller.messages, isEmpty);
      expect(controller.retryAfterMs, 5000);
      expect(controller.inRoom, isTrue);
    });

    test('reaksi masuk + gema sendiri lewat clientId', () async {
      final (:controller, :transport) = await _participantInRoom();
      addTearDown(controller.dispose);
      controller.sendReaction('😂');
      final sent = transport.lastSent('reaction');
      expect(sent.containsKey('id'), isFalse);
      transport.inject({
        'type': 'reaction',
        'id': 'm_reaksi',
        'clientId': sent['clientId'],
        'from': 'p_me',
        'nickname': 'Mirza',
        'emoji': '😂',
        'serverMs': 1000000,
      });
      await Future<void>.delayed(Duration.zero);
      expect(controller.lastReaction?.id, 'm_reaksi');
      expect(controller.lastReaction?.mine, isTrue);
      transport.inject({
        'type': 'reaction',
        'id': 'm_lain',
        'from': 'p_host',
        'nickname': 'Wiwik',
        'emoji': '🔥',
        'serverMs': 1000000,
      });
      await Future<void>.delayed(Duration.zero);
      expect(controller.lastReaction?.emoji, '🔥');
      expect(controller.lastReaction?.mine, isFalse);
    });
  });

  group('presence + host keluar + room berakhir', () {
    test('peserta masuk/terputus/kembali dan host pindah', () async {
      final (:controller, :transport) = await _participantInRoom();
      addTearDown(controller.dispose);
      transport.inject({
        'type': 'presence',
        'event': 'joined',
        'participant': _participantJson('p_dimas', 'Dimas'),
        'serverMs': 1000000,
      });
      await Future<void>.delayed(Duration.zero);
      expect(controller.participants, hasLength(3));
      expect(controller.notice, contains('Dimas masuk'));

      transport.inject({
        'type': 'presence',
        'event': 'disconnected',
        'participantId': 'p_dimas',
        'nickname': 'Dimas',
        'serverMs': 1000000,
      });
      await Future<void>.delayed(Duration.zero);
      expect(
        controller.participants.firstWhere((p) => p.id == 'p_dimas').connected,
        isFalse,
      );

      transport.inject({
        'type': 'presence',
        'event': 'reconnected',
        'participant': _participantJson('p_dimas', 'Dimas'),
        'serverMs': 1000000,
      });
      await Future<void>.delayed(Duration.zero);
      expect(controller.participants, hasLength(3));
      expect(
        controller.participants.firstWhere((p) => p.id == 'p_dimas').connected,
        isTrue,
      );

      transport.inject({
        'type': 'host_changed',
        'hostId': 'p_me',
        'previousHostId': 'p_host',
        'reason': 'host_left',
        'seq': 7,
        'serverMs': 1000000,
      });
      await Future<void>.delayed(Duration.zero);
      expect(controller.isHost, isTrue);
      expect(controller.notice, contains('Kamu sekarang jadi host'));
      expect(controller.sendPause(positionSec: 100), isTrue);
    });

    test('host terputus ditandai, film tetap jalan', () async {
      final (:controller, :transport) = await _participantInRoom();
      addTearDown(controller.dispose);
      transport.inject({
        'type': 'presence',
        'event': 'disconnected',
        'participantId': 'p_host',
        'nickname': 'Wiwik',
        'serverMs': 1000000,
      });
      await Future<void>.delayed(Duration.zero);
      expect(controller.hostDisconnected, isTrue);
      expect(controller.anchor.playing, isTrue);
      expect(
        controller.participants.firstWhere((p) => p.id == 'p_host').connected,
        isFalse,
      );
    });

    test('room_ended: keluar ruangan, tidak reconnect', () async {
      final (:controller, :transport) = await _participantInRoom();
      addTearDown(controller.dispose);
      transport.inject({
        'type': 'room_ended',
        'reason': 'host_ended',
        'seq': 9,
        'serverMs': 1000000,
      });
      await Future<void>.delayed(Duration.zero);
      expect(controller.phase, WatchPartyPhase.idle);
      expect(controller.roomEndedReason, 'host_ended');
      expect(controller.reconnecting, isFalse);
      expect(transport.closed, isTrue);
    });

    test('mic_state + relay rtc diteruskan', () async {
      final (:controller, :transport) = await _participantInRoom();
      addTearDown(controller.dispose);
      controller.sendMicState(true);
      expect(transport.lastSent('mic_state')['micOn'], isTrue);
      controller.sendRtcOffer('p_host', 'sdp-offer');
      expect(transport.lastSent('rtc_offer')['to'], 'p_host');
      final rtc = <Map<String, Object?>>[];
      final sub = controller.rtcMessages.listen(rtc.add);
      addTearDown(sub.cancel);
      transport.inject({
        'type': 'mic_state',
        'participantId': 'p_host',
        'micOn': true,
        'serverMs': 1000000,
      });
      transport.inject({
        'type': 'rtc_answer',
        'from': 'p_host',
        'sdp': 'sdp-answer',
        'serverMs': 1000000,
      });
      await Future<void>.delayed(Duration.zero);
      expect(
        controller.participants.firstWhere((p) => p.id == 'p_host').micOn,
        isTrue,
      );
      expect(rtc.single['sdp'], 'sdp-answer');
    });
  });

  group('reconnect', () {
    test(
      'putus di tengah ruangan menyambung lagi dengan sessionToken',
      () async {
        final first = _FakeTransport();
        final second = _FakeTransport();
        var calls = 0;
        final controller = WatchPartyController(
          transportFactory: (_) async => calls++ == 0 ? first : second,
          nowMs: () => 1000000,
        );
        addTearDown(controller.dispose);
        final future = controller.joinRoom(
          baseUrl: defaultWatchPartyUrl,
          code: '483920',
          nickname: 'Mirza',
        );
        await Future<void>.delayed(Duration.zero);
        first.inject(
          _stateMessage(isHost: false, started: true, phase: 'playing'),
        );
        await future;
        expect(controller.inRoom, isTrue);

        await first.dropConnection();
        await Future<void>.delayed(Duration.zero);
        expect(controller.reconnecting, isTrue);

        // Backoff pertama 1 detik.
        await Future<void>.delayed(const Duration(milliseconds: 1200));
        final rejoin = second.lastSent('join');
        expect(rejoin['sessionToken'], 'st_token');
        expect(rejoin['code'], '483920');
        expect(rejoin.containsKey('hostToken'), isFalse);

        second.inject(
          _stateMessage(isHost: false, started: true, phase: 'playing'),
        );
        await Future<void>.delayed(Duration.zero);
        expect(controller.reconnecting, isFalse);
        expect(controller.inRoom, isTrue);
      },
    );

    test('socket digantikan reconnect lain (4001): tidak melawan', () async {
      final (:controller, :transport) = await _participantInRoom();
      addTearDown(controller.dispose);
      await transport.dropConnection(4001);
      await Future<void>.delayed(Duration.zero);
      expect(controller.reconnecting, isFalse);
      expect(controller.phase, WatchPartyPhase.idle);
    });
  });

  group('pencocokan film peserta', () {
    test('judul+tahun+tipe+provider host paling atas', () {
      Title title(String provider, String name, int? year, MediaType type) =>
          Title(
            provider: provider,
            subjectId: '$provider-$name',
            mediaType: type,
            title: name,
            releaseYear: year,
          );
      final ranked = rankWatchPartyTitles([
        title('moviebox', 'Fallout', 2024, MediaType.movie),
        title('moviebox', 'Fallout', 2025, MediaType.series),
        title('hdplay4u', 'Fallout', 2025, MediaType.series),
        title('hdplay4u', 'Fallout Shelter', 2025, MediaType.series),
      ], _media);
      expect(ranked.first.provider, 'hdplay4u');
      expect(ranked.first.title, 'Fallout');
    });
  });

  group('widget chat', () {
    testWidgets('lencana belum dibaca tampil lalu hilang saat panel dibuka', (
      tester,
    ) async {
      final transport = _FakeTransport();
      final controller = WatchPartyController(
        transportFactory: (_) async => transport,
        nowMs: () => 1000000,
      );
      addTearDown(controller.dispose);
      unawaited(
        controller.joinRoom(
          baseUrl: defaultWatchPartyUrl,
          code: '483920',
          nickname: 'Mirza',
        ),
      );
      await tester.pump();
      transport.inject(
        _stateMessage(
          isHost: false,
          started: true,
          phase: 'playing',
          positionSec: 100,
          seq: 1,
        ),
      );
      await tester.pump();
      transport.inject({
        'type': 'chat',
        'id': 'm_1',
        'from': 'p_host',
        'nickname': 'Wiwik',
        'text': 'halo',
      });
      transport.inject({
        'type': 'chat',
        'id': 'm_2',
        'from': 'p_host',
        'nickname': 'Wiwik',
        'text': 'siap nonton?',
      });
      await tester.pump();
      expect(controller.unreadCount, 2);

      var panelOpen = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => Column(
                children: [
                  WatchPartyChatButton(
                    controller: controller,
                    onTap: () => setState(() {
                      panelOpen = !panelOpen;
                      controller.setChatPanelOpen(panelOpen);
                    }),
                  ),
                  if (panelOpen)
                    Expanded(
                      child: WatchPartyChatPanel(
                        controller: controller,
                        onClose: () => setState(() {
                          panelOpen = false;
                          controller.setChatPanelOpen(false);
                        }),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('watch-party-unread-badge')),
        findsOneWidget,
      );
      expect(find.text('2'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('watch-party-chat-btn')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('watch-party-unread-badge')),
        findsNothing,
      );
      expect(controller.unreadCount, 0);
      expect(find.text('Chat Ruangan'), findsOneWidget);
      expect(find.text('siap nonton?'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('watch-party-chat-input')),
        'gas mulai',
      );
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pump();
      expect(controller.messages.last.text, 'gas mulai');
      await tester.tap(find.text('🔥'));
      await tester.pump();
      expect(controller.lastReaction?.emoji, '🔥');
    });
  });
}
