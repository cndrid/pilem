import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pilem/widgets/pilem_splash_video.dart';

class _FakeSplashPlayer implements SplashVideoPlayer {
  final _completed = StreamController<bool>.broadcast();
  final _errors = StreamController<String>.broadcast();
  bool started = false;
  bool disposed = false;
  Object? startError;

  @override
  Widget buildVideo() => const ColoredBox(color: pilemSplashBackground);

  @override
  Stream<bool> get completed => _completed.stream;

  @override
  Stream<String> get errors => _errors.stream;

  @override
  Future<void> start() async {
    started = true;
    final error = startError;
    if (error != null) throw error;
  }

  @override
  Future<void> dispose() async => disposed = true;

  void complete() => _completed.add(true);
  void fail() => _errors.add('gagal');
}

Widget _host(_FakeSplashPlayer player, VoidCallback onFinished) {
  return MaterialApp(
    home: PilemSplashVideoOverlay(
      onFinished: onFinished,
      playerFactory: () => player,
    ),
  );
}

void main() {
  testWidgets('splash selesai saat video tamat', (tester) async {
    final player = _FakeSplashPlayer();
    var finished = 0;
    await tester.pumpWidget(_host(player, () => finished++));
    expect(player.started, isTrue);
    player.complete();
    await tester.pump();
    expect(finished, 1);
  });

  testWidgets('ketuk melewati splash', (tester) async {
    final player = _FakeSplashPlayer();
    var finished = 0;
    await tester.pumpWidget(_host(player, () => finished++));
    await tester.tap(find.byType(PilemSplashVideoOverlay));
    await tester.pump();
    expect(finished, 1);
  });

  testWidgets('galat pemutar langsung selesai', (tester) async {
    final player = _FakeSplashPlayer();
    var finished = 0;
    await tester.pumpWidget(_host(player, () => finished++));
    player.fail();
    await tester.pump();
    expect(finished, 1);
  });

  testWidgets('start gagal langsung selesai', (tester) async {
    final player = _FakeSplashPlayer()..startError = StateError('x');
    var finished = 0;
    await tester.pumpWidget(_host(player, () => finished++));
    await tester.pump();
    expect(finished, 1);
  });

  testWidgets('timeout pengaman 5 detik', (tester) async {
    final player = _FakeSplashPlayer();
    var finished = 0;
    await tester.pumpWidget(_host(player, () => finished++));
    await tester.pump(const Duration(seconds: 4));
    expect(finished, 0);
    await tester.pump(const Duration(seconds: 2));
    expect(finished, 1);
  });
}
