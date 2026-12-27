import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide RepeatMode;
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart'
    show Player, PlayerState, PlayerStream;
import 'package:oleniy_music/controller.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/screens/music_shell.dart';
import 'package:oleniy_music/services/library_store.dart';
import 'package:oleniy_music/services/playback.dart';
import 'package:oleniy_music/widgets/mobile_player.dart';

const _track = Track(
  id: 'sheet-track',
  title: 'Трек для свайпа',
  artist: 'Исполнитель',
  source: '',
);

class _Streams implements PlayerStream {
  final positions = StreamController<Duration>.broadcast();
  final durations = StreamController<Duration>.broadcast();
  final buffers = StreamController<Duration>.broadcast();
  final playingEvents = StreamController<bool>.broadcast();
  final bufferingEvents = StreamController<bool>.broadcast();

  @override
  Stream<Duration> get position => positions.stream;
  @override
  Stream<Duration> get duration => durations.stream;
  @override
  Stream<Duration> get buffer => buffers.stream;
  @override
  Stream<bool> get playing => playingEvents.stream;
  @override
  Stream<bool> get buffering => bufferingEvents.stream;
  @override
  Stream<double> get volume => const Stream.empty();

  Future<void> close() async {
    await Future.wait([
      positions.close(),
      durations.close(),
      buffers.close(),
      playingEvents.close(),
      bufferingEvents.close(),
    ]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Player implements Player {
  @override
  final _Streams stream = _Streams();
  @override
  PlayerState get state => const PlayerState(
    duration: Duration(minutes: 3),
    position: Duration(seconds: 10),
    volume: 100,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Playback implements Playback {
  @override
  final _Player player = _Player();
  @override
  Future<void> toggle() async {}
  @override
  Future<void> seek(Duration position) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('Android full player sheet can be dismissed with a swipe down', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.physicalSize = const Size(412, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final playback = _Playback();
    final controller = MusicController(
      LibraryStore(Directory.systemTemp),
      playback,
      requireAccount: false,
    )..current = _track;
    controller.queue.add(_track);
    addTearDown(() async {
      await playback.player.stream.close();
      controller.api.close();
      controller.catalog.dispose();
      controller.metadata.dispose();
      controller.deezer.dispose();
      controller.recommendations.dispose();
      controller.torrents.dispose();
      controller.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.android),
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: MusicShell(controller: controller),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));

    await tester.tap(find.text(_track.title));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(MobilePlayer), findsOneWidget);
    await tester.drag(
      find.byKey(const ValueKey('mobile-player-scroll')),
      const Offset(0, 700),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(MobilePlayer), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
