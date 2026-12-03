import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide RepeatMode;
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart'
    show Player, PlayerState, PlayerStream;
import 'package:oleniy_music/controller.dart';
import 'package:oleniy_music/main.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/playback.dart';
import 'package:oleniy_music/widgets/mobile_player.dart';
import 'package:oleniy_music/widgets/player_navigation.dart';

const _track = Track(
  id: 'mac-current',
  title: 'Трек для macOS',
  artist: 'Исполнитель',
  source: '',
);

class _Streams implements PlayerStream {
  final playingEvents = StreamController<bool>.broadcast();
  final positions = StreamController<Duration>.broadcast();
  final durations = StreamController<Duration>.broadcast();
  final buffers = StreamController<Duration>.broadcast();

  @override
  Stream<bool> get playing => playingEvents.stream;
  @override
  Stream<Duration> get position => positions.stream;
  @override
  Stream<Duration> get duration => durations.stream;
  @override
  Stream<Duration> get buffer => buffers.stream;
  @override
  Stream<bool> get buffering => const Stream.empty();
  @override
  Stream<double> get volume => const Stream.empty();

  Future<void> close() async {
    await Future.wait([
      playingEvents.close(),
      positions.close(),
      durations.close(),
      buffers.close(),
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
    duration: Duration(minutes: 4),
    position: Duration(seconds: 30),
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

class _Controller extends ChangeNotifier implements MusicController {
  @override
  Track? get pendingTrack => null;
  int nextCalls = 0;
  int previousCalls = 0;
  @override
  final _Playback playback = _Playback();
  @override
  Track? current = _track;
  @override
  final List<Track> queue = [_track];
  @override
  bool shuffle = false;
  @override
  RepeatMode repeat = RepeatMode.off;
  @override
  String? playbackError;
  @override
  bool waveActive = false;
  @override
  bool waveLoading = false;
  @override
  String waveTitle = 'Моя волна';
  @override
  String? waveStatus;
  @override
  String? error;
  @override
  Session? get session => null;
  @override
  bool busy = false;
  @override
  String profileName = 'Меломан';
  @override
  List<Track> get recent => const [];
  @override
  List<Track> get tracks => const [];
  @override
  List<Track> get favorites => const [];
  @override
  List<Track> get offline => const [];

  @override
  Track displayTrack(Track track) => track;
  @override
  void report(Object error) {}
  @override
  Future<void> next() async {
    nextCalls++;
  }

  @override
  Future<void> previous() async {
    previousCalls++;
  }

  @override
  Future<void> favorite(Track track) async {}
  @override
  void toggleShuffle() {}
  @override
  void toggleRepeat() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('macOS uses the full mobile player and opens queue explicitly', (
    tester,
  ) async {
    final controller = _Controller();
    final navigator = GlobalKey<NavigatorState>();
    final observer = PlayerNavigationObserver();
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() async {
      debugDefaultTargetPlatformOverride = null;
      await controller.playback.player.stream.close();
      controller.dispose();
    });

    tester.view.physicalSize = const Size(480, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        navigatorObservers: [observer],
        builder: (_, child) => PersistentPlayerHost(
          controller: controller,
          navigator: navigator,
          observer: observer,
          child: child!,
        ),
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: MusicShell(controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(
      tester
          .getBottomLeft(find.byKey(const ValueKey('persistent-mini-player')))
          .dy,
      lessThanOrEqualTo(tester.getTopLeft(find.byType(NavigationBar)).dy),
    );
    expect(find.byType(MobilePlayer), findsNothing);
    await tester.tap(find.byKey(const ValueKey('mini-next')));
    await tester.tap(find.byKey(const ValueKey('mini-previous')));
    expect(controller.nextCalls, 1);
    expect(controller.previousCalls, 1);
    // The mini-player must survive a pushed artist/album/settings route.
    navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Artist route')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Artist route'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('persistent-mini-player')),
      findsOneWidget,
    );
    await tester.tap(find.text(_track.title));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final opening = tester.widget<SlideTransition>(
      find.byKey(const ValueKey('player-vertical-transition')),
    );
    expect(opening.position.value.dx, 0);
    expect(opening.position.value.dy, greaterThan(0));
    expect(opening.position.value.dy, lessThan(1));
    await tester.pumpAndSettle();

    expect(find.byType(MobilePlayer), findsOneWidget);
    expect(find.byKey(const ValueKey('persistent-mini-player')), findsNothing);
    expect(
      Theme.of(tester.element(find.byType(MobilePlayer))).platform,
      TargetPlatform.macOS,
    );
    expect(
      find.descendant(
        of: find.byType(MobilePlayer),
        matching: find.text(_track.title),
      ),
      findsOneWidget,
    );
    expect(find.text('Очередь · 1'), findsNothing);
    expect(find.byKey(const ValueKey('mobile-player-queue')), findsNothing);
    expect(find.byType(Slider), findsNWidgets(2)); // timeline + macOS volume.

    await tester.ensureVisible(find.text('Очередь'));
    await tester.tap(find.text('Очередь'));
    await tester.pumpAndSettle();

    expect(find.text('Очередь · 1'), findsOneWidget);
    expect(find.byKey(const ValueKey('mobile-player-queue')), findsOneWidget);
    await tester.tap(find.byTooltip('Закрыть очередь'));
    await tester.pumpAndSettle();
    expect(find.byType(MobilePlayer), findsOneWidget);
    expect(find.byKey(const ValueKey('mobile-player-queue')), findsNothing);

    await tester.tap(find.byTooltip('Закрыть плеер'));
    await tester.pumpAndSettle();
    expect(find.byType(MobilePlayer), findsNothing);
    expect(find.text('Artist route'), findsOneWidget);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(NavigationBar), findsOneWidget);

    // The minimum native window keeps the same scrollable player usable.
    tester.view.physicalSize = const Size(360, 560);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text(_track.title));
    await tester.pumpAndSettle();
    expect(find.byType(MobilePlayer), findsOneWidget);
    await tester.ensureVisible(find.text('Очередь'));
    await tester.tap(find.text('Очередь'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mobile-player-queue')), findsOneWidget);
    await tester.tap(find.byTooltip('Закрыть очередь'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Закрыть плеер'));
    await tester.pumpAndSettle();

    // Users can still resize into the optional desktop navigation layout.
    tester.view.physicalSize = const Size(1100, 820);
    await tester.pumpAndSettle();
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.text('Олений'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
