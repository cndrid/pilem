import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pilem/services/remote_config.dart';

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.body, {this.fail = false});

  final String body;
  final bool fail;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (fail) {
      throw DioException(requestOptions: options, message: 'offline');
    }
    return ResponseBody.fromString(
      body,
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group('RemoteConfig.fromJson', () {
    test('membaca alamat provider dan pengumuman', () {
      final config = RemoteConfig.fromJson(
        jsonDecode('''
        {
          "providers": {
            "pusatfilm21": "https://new4.pusatfilm21info.com/",
            "samehadaku": "https://samehadaku.li",
            "hdplay4u": "https://hdplay4u.net"
          },
          "announcement": "Sedang gangguan"
        }
        '''),
      );
      expect(config.pusatFilmBaseUrl, 'https://new4.pusatfilm21info.com');
      expect(config.samehadakuBaseUrl, 'https://samehadaku.li');
      expect(config.hdPlay4uBaseUrl, 'https://hdplay4u.net');
      expect(config.announcement, 'Sedang gangguan');
    });

    test('menolak alamat non-https dan bentuk rusak', () {
      final config = RemoteConfig.fromJson(
        jsonDecode('''
        {"providers": {"pusatfilm21": "http://contoh.com", "samehadaku": 42}}
        '''),
      );
      expect(config.pusatFilmBaseUrl, isNull);
      expect(config.samehadakuBaseUrl, isNull);
      expect(RemoteConfig.fromJson('bukan map').pusatFilmBaseUrl, isNull);
      expect(RemoteConfig.fromJson(null).announcement, isNull);
    });
  });

  group('RemoteConfigService', () {
    test('mengambil dari jaringan lalu menyimpan salinan lokal', () async {
      final store = <String, String>{};
      final service = RemoteConfigService(
        dio: Dio()..httpClientAdapter = _FakeAdapter(
          '{"providers":{"pusatfilm21":"https://new9.example.com"}}',
        ),
        readSetting: (key) async => store[key],
        writeSetting: (key, value) async => store[key] = value,
      );
      final config = await service.load();
      expect(config.pusatFilmBaseUrl, 'https://new9.example.com');
      expect(store.values.single, contains('new9.example.com'));
    });

    test('offline memakai salinan lokal terakhir', () async {
      final store = <String, String>{
        'remote_config_cache':
            '{"providers":{"samehadaku":"https://samehadaku.example"}}',
      };
      final service = RemoteConfigService(
        dio: Dio()..httpClientAdapter = _FakeAdapter('', fail: true),
        readSetting: (key) async => store[key],
        writeSetting: (key, value) async => store[key] = value,
      );
      final config = await service.load();
      expect(config.samehadakuBaseUrl, 'https://samehadaku.example');
    });

    test('offline tanpa salinan menghasilkan konfigurasi kosong', () async {
      final service = RemoteConfigService(
        dio: Dio()..httpClientAdapter = _FakeAdapter('', fail: true),
        readSetting: (key) async => null,
        writeSetting: (key, value) async {},
      );
      final config = await service.load();
      expect(config.pusatFilmBaseUrl, isNull);
    });
  });
}
