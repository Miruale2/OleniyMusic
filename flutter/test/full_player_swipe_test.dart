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
import 'package:oleniy_music/widgets/player_bar.dart';
import 'package:oleniy_music/widgets/track_swipe.dart';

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
  Future<void> close() async {}
  @override
  Future<void> toggle() async {}
  @override
  Future<void> seek(Duration position) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// Deterministic Android UI workload, independent of codecs, network and USB.
class _SwipeLibrary extends MusicController {
  _SwipeLibrary(_Playback engine)
    : super(LibraryStore(Directory.systemTemp), engine, requireAccount: false) {
    queue.addAll(tracks);
    current = tracks.first;
    for (var i = 0; i < tracks.length; i++) {
      listened[tracks[i].id] = i + 1;
    }
  }

  @override
  final List<Track> tracks = List.generate(
    5000,
    (i) => Track(
      id: 'item$i',
      title: 'Песня $i',
      artist: 'Артист $i',
      source: 'fixture:$i',
    ),
  );
  int index = 0;
  @override
  Future<void> next({bool fromSwipe = false}) async {
    current = tracks[++index];
    notifyListeners();
  }

  @override
  Future<void> previous() async {
    current = tracks[--index];
    notifyListeners();
  }

  @override
  Future<void> save() async {}
}

void main() {
  for (final enabled in [true, false]) {
    testWidgets('Android mini workload 5000 tracks animation=$enabled', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(412, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final engine = _Playback();
      final c = _SwipeLibrary(engine);
      await c.setAnimationsEnabled(enabled);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.android),
          home: MusicShell(controller: c),
        ),
      );
      await tester.pumpAndSettle();
      final target = find.descendant(
        of: find.byType(PlayerBar),
        matching: find.byType(TrackSwipe),
      );
      final center = tester.getCenter(target);
      final slide = find.descendant(
        of: target,
        matching: find.byType(SwipeMotion),
      );
      final title = find
          .descendant(of: slide, matching: find.byType(Text))
          .first;
      final startX = tester.getTopLeft(title).dx;
      final samples = <int>[];
      for (var i = 0; i < 22; i++) {
        final sign = i.isEven ? -1.0 : 1.0;
        final gesture = await tester.startGesture(center);
        for (var frame = 0; frame < 32; frame++) {
          final watch = Stopwatch()..start();
          if (frame < 12) await gesture.moveBy(Offset(sign * 8, 0));
          if (frame == 12) await gesture.up();
          await tester.pump(const Duration(microseconds: 8333));
          if (i >= 2) {
            samples.add(watch.elapsedMicroseconds);
          }
        }
        expect(c.index, i.isEven ? 1 : 0);
        expect(
          find.descendant(
            of: find.byType(PlayerBar),
            matching: find.text(c.current!.title),
          ),
          findsOneWidget,
        );
        expect(tester.getTopLeft(title).dx, closeTo(startX, .1));
      }
      // The independent cover colour tween may outlive the 125 ms slide.
      await tester.pumpAndSettle(
        const Duration(milliseconds: 50),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 2),
      );
      if (tester.binding.hasScheduledFrame) {
        fail('Animation remained active while paused');
      }
      samples.sort();
      debugPrint(
        'Android UI pump (host, us) animation=$enabled n=${samples.length} median=${samples[samples.length ~/ 2]} p95=${samples[(samples.length * .95).floor()]} max=${samples.last}',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await engine.player.stream.close();
      await c.close(persist: false);
    });
  }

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
    final background = find.byType(Scaffold).first;
    expect(TickerMode.valuesOf(tester.element(background)).enabled, isFalse);
    await tester.drag(
      find.byKey(const ValueKey('mobile-player-scroll')),
      const Offset(0, 700),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(MobilePlayer), findsNothing);
    expect(TickerMode.valuesOf(tester.element(background)).enabled, isTrue);
    expect(tester.takeException(), isNull);
  });
}
