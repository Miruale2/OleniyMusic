import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide RepeatMode;
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart'
    show Player, PlayerState, PlayerStream;
import 'package:oleniy_music/controller.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/playback.dart';
import 'package:oleniy_music/widgets/artwork.dart';
import 'package:oleniy_music/widgets/mobile_player.dart';
import 'package:oleniy_music/widgets/player_bar.dart';

const _track = Track(
  id: 'current',
  title: 'Очень длинное название любимого трека',
  artist: 'Исполнитель с длинным именем',
  album: 'Альбом с длинным названием',
  source: '',
);

// None of these fakes constructs Playback or media_kit's native Player.
class _Streams implements PlayerStream {
  final positions = StreamController<Duration>.broadcast();
  final durations = StreamController<Duration>.broadcast();
  final buffers = StreamController<Duration>.broadcast();
  final bufferingEvents = StreamController<bool>.broadcast();
  final playingEvents = StreamController<bool>.broadcast();

  @override
  Stream<Duration> get position => positions.stream;
  @override
  Stream<Duration> get duration => durations.stream;
  @override
  Stream<Duration> get buffer => buffers.stream;
  @override
  Stream<bool> get buffering => bufferingEvents.stream;
  @override
  Stream<bool> get playing => playingEvents.stream;
  @override
  Stream<double> get volume => const Stream.empty();

  Future<void> close() async {
    await Future.wait([
      positions.close(),
      durations.close(),
      buffers.close(),
      bufferingEvents.close(),
      playingEvents.close(),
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
    buffer: Duration(minutes: 1),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Playback implements Playback {
  @override
  final _Player player = _Player();
  int toggles = 0;
  Duration? sought;
  Object? failure;

  @override
  Future<void> toggle() async {
    if (failure case final Object error) throw error;
    toggles++;
  }

  @override
  Future<void> seek(Duration position) async => sought = position;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Controller extends ChangeNotifier implements MusicController {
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
  final errors = <Object>[];
  int nextCalls = 0;
  int previousCalls = 0;
  Track? played;
  List<Track>? playedQueue;
  bool? playedKeepWave;
  int queueDisplayCalls = 0;

  @override
  Track displayTrack(Track track) {
    if (track.id.startsWith('queued:')) queueDisplayCalls++;
    return track;
  }

  @override
  void report(Object error) => errors.add(error);
  @override
  Future<void> next({bool fromSwipe = false}) async => nextCalls++;
  @override
  Future<void> previous() async => previousCalls++;
  @override
  Future<void> favorite(Track track) async {
    current = track.copyWith(liked: !track.liked);
    notifyListeners();
  }

  @override
  void toggleShuffle() {
    shuffle = !shuffle;
    notifyListeners();
  }

  @override
  void toggleRepeat() {
    repeat = RepeatMode.values[(repeat.index + 1) % RepeatMode.values.length];
    notifyListeners();
  }

  @override
  Future<bool> play(
    Track track,
    List<Track> items, {
    bool keepWave = false,
  }) async {
    played = track;
    playedQueue = items;
    playedKeepWave = keepWave;
    // Emulate the real controller replacing its queue during play().
    queue.clear();
    queue.addAll(items);
    current = track;
    notifyListeners();
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _pumpPlayer(
  WidgetTester tester,
  _Controller controller, {
  Size size = const Size(400, 900),
  double textScale = 1,
  VoidCallback? onArtist,
  VoidCallback? onAlbum,
  Future<void> Function(Track)? onSimilar,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: TargetPlatform.android),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: MobilePlayer(
          controller: controller,
          onArtist: onArtist ?? () {},
          onAlbum: onAlbum ?? () {},
          onSimilar: onSimilar,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _reveal(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
}

void main() {
  late _Controller controller;
  setUp(() => controller = _Controller());
  tearDown(() async {
    await controller.playback.player.stream.close();
    controller.dispose();
  });

  testWidgets('only a denied YouTube track offers the official link', (
    tester,
  ) async {
    controller.current = const Track(
      id: 'youtube:aaaaaaaaaaa',
      remoteId: 'aaaaaaaaaaa',
      kind: 'discovery',
      title: 'Test',
      artist: 'Artist',
      source: '',
    );
    controller.playbackError = 'HTTP 403';
    await _pumpPlayer(tester, controller);
    expect(find.text('Открыть в YouTube Music'), findsOneWidget);
    controller.playbackError = null;
    controller.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('Открыть в YouTube Music'), findsNothing);
  });

  testWidgets('diagonal drag does not skip in full or mini player', (
    tester,
  ) async {
    await _pumpPlayer(tester, controller);
    for (final mini in [false, true]) {
      if (mini)
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: PlayerBar(controller: controller)),
          ),
        );
      final art = find.byType(Artwork);
      await tester.drag(art, const Offset(-140, 110));
      await tester.pumpAndSettle();
      expect(controller.nextCalls, 0);
      final start = tester.getCenter(art);
      final title = find.text(controller.current!.title).first;
      final titleStart = tester.getCenter(title);
      final drag = await tester.startGesture(start);
      await drag.moveBy(const Offset(-80, 2));
      await tester.pump();
      expect(tester.getCenter(art).dx, lessThan(start.dx));
      if (!mini) expect(tester.getCenter(title), titleStart);
      await drag.up();
      await tester.pumpAndSettle();
      expect(tester.getCenter(art).dx, closeTo(start.dx, 1));
      expect(controller.nextCalls, 1);
      controller.nextCalls = 0;
    }
  });

  testWidgets(
    'timeline cancels a diagonal drag and commits a horizontal seek',
    (tester) async {
      await _pumpPlayer(tester, controller);
      final slider = find.byType(Slider);
      await _reveal(tester, slider);
      await tester.drag(slider, const Offset(85, 65));
      await tester.pumpAndSettle();
      expect(controller.playback.sought, isNull);
      await tester.drag(slider, const Offset(70, 0));
      await tester.pumpAndSettle();
      expect(controller.playback.sought, isNotNull);
      expect(controller.nextCalls, 0);
    },
  );

  testWidgets('Android mini swipes stay responsive with motion disabled', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final motion = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.android),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(412, 900),
            disableAnimations: true,
          ),
          child: Scaffold(
            body: PlayerBar(controller: controller, onSwipe: motion.add),
          ),
        ),
      ),
    );
    final art = find.byType(Artwork);
    final origin = tester.getCenter(art);
    for (var i = 0; i < 20; i++) {
      final gesture = await tester.startGesture(origin);
      await gesture.moveBy(Offset(i.isEven ? -100 : 100, 0));
      await tester.pump();
      expect(tester.getCenter(art), origin);
      await gesture.up();
      await tester.pump();
      expect(motion.last, false);
    }
    expect(controller.nextCalls, 10);
    expect(controller.previousCalls, 10);
  });

  testWidgets('mini swipe isolates the page until the last return frame', (
    tester,
  ) async {
    final moving = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlayerBar(controller: controller, onSwipe: moving.add),
        ),
      ),
    );
    final origin = tester.getCenter(find.byType(Artwork));
    await tester.dragFrom(origin, const Offset(-105, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 45));
    expect(moving, [true]);
    await tester.dragFrom(origin, const Offset(95, 0));
    await tester.pumpAndSettle();
    expect(moving, [true, false]);
    expect(controller.nextCalls, 1);
    expect(controller.previousCalls, 1);
    expect(tester.getCenter(find.byType(Artwork)), origin);
  });

  testWidgets('horizontal swipes change tracks in full and mini players', (
    tester,
  ) async {
    await _pumpPlayer(tester, controller);
    await tester.drag(find.byType(Artwork), const Offset(-140, 3));
    expect(controller.nextCalls, 1);
    await tester.drag(find.byType(Artwork), const Offset(140, 3));
    expect(controller.previousCalls, 1);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PlayerBar(controller: controller)),
      ),
    );
    await tester.drag(find.byType(Artwork), const Offset(-140, 2));
    await tester.drag(find.byType(Artwork), const Offset(140, 2));
    expect(controller.nextCalls, 2);
    expect(controller.previousCalls, 2);
  });

  for (final layout in [
    (name: '320px portrait', size: const Size(320, 640), scale: 1.0),
    (name: '320px large font', size: const Size(320, 640), scale: 2.5),
    (name: 'short landscape', size: const Size(640, 240), scale: 2.0),
  ]) {
    testWidgets('${layout.name} scrolls without overflow', (tester) async {
      await _pumpPlayer(
        tester,
        controller,
        size: layout.size,
        textScale: layout.scale,
      );
      expect(find.text(_track.title), findsOneWidget);
      expect(find.byType(ListTile), findsNothing);
      expect(find.byType(Slider), findsOneWidget); // Android system volume.
      await _reveal(tester, find.text('В духе трека'));
      expect(find.text('В духе трека').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('wide displays constrain cover and content', (tester) async {
    await _pumpPlayer(tester, controller, size: const Size(1200, 900));
    final cover = tester.widget<Artwork>(find.byType(Artwork));
    expect(cover.size, 360);
    expect(cover.highQuality, isTrue);
    expect(
      tester.getSize(find.byKey(const ValueKey('mobile-player-scroll'))).width,
      560,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('queue is separate, lazy, selected and plays a copied list', (
    tester,
  ) async {
    controller.queue.addAll(
      List.generate(
        500,
        (index) => Track(
          id: 'queued:$index',
          title: 'Queue track $index',
          artist: 'Queue artist',
          source: '',
        ),
      ),
    );
    await _pumpPlayer(tester, controller);
    expect(find.byType(ListView), findsNothing);
    expect(controller.queueDisplayCalls, 0);
    expect(find.text('Queue track 0'), findsNothing);
    await _reveal(tester, find.text('Очередь'));
    await tester.tap(find.text('Очередь'));
    await tester.pumpAndSettle();
    expect(find.byType(ListView), findsOneWidget);
    expect(find.text('Queue track 0'), findsOneWidget);
    expect(find.text('Queue track 499'), findsNothing);
    expect(controller.queueDisplayCalls, lessThan(30));
    final tiles = tester.widgetList<ListTile>(find.byType(ListTile));
    expect(tiles.first.selected, isTrue);
    expect(find.byIcon(Icons.graphic_eq), findsOneWidget);
    final height = tester.getSize(find.byType(BottomSheet)).height;
    expect(height, lessThan(900 * .85));
    await tester.tap(find.text('Queue track 0'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(controller.played?.id, 'queued:0');
    expect(controller.playedQueue, hasLength(501));
    expect(identical(controller.playedQueue, controller.queue), isFalse);
    expect(controller.current?.id, 'queued:0');
    expect(controller.playedKeepWave, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('queue selection preserves an active wave', (tester) async {
    controller.waveActive = true;
    await _pumpPlayer(tester, controller);
    await _reveal(tester, find.text('Очередь'));
    await tester.tap(find.text('Очередь'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, _track.title));
    await tester.pumpAndSettle();
    expect(controller.playedKeepWave, isTrue);
    expect(controller.playedQueue, [_track]);
  });

  testWidgets('wave loading disables repeated recommendation requests', (
    tester,
  ) async {
    controller.waveLoading = true;
    await _pumpPlayer(tester, controller, onSimilar: (_) async {});
    await _reveal(tester, find.text('В духе трека'));
    expect(find.text('Подбираем треки…'), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    controller.waveLoading = false;
    controller.waveActive = true;
    controller.waveTitle = 'В духе любимого трека';
    controller.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text(controller.waveTitle), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNotNull,
    );
  });

  testWidgets('queue remains usable with large text in short landscape', (
    tester,
  ) async {
    await _pumpPlayer(
      tester,
      controller,
      size: const Size(640, 240),
      textScale: 2,
    );
    await _reveal(tester, find.text('Очередь'));
    await tester.tap(find.text('Очередь'));
    await tester.pumpAndSettle();
    expect(find.byType(ListTile), findsOneWidget);
    await tester.tap(find.byTooltip('Закрыть очередь'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('streams update timeline, buffer, loading and play state', (
    tester,
  ) async {
    await _pumpPlayer(tester, controller);
    final streams = controller.playback.player.stream;
    streams.durations.add(const Duration(minutes: 5));
    streams.positions.add(const Duration(seconds: 65));
    streams.buffers.add(const Duration(minutes: 2));
    streams.bufferingEvents.add(true);
    streams.playingEvents.add(true);
    await tester.pumpAndSettle();
    var slider = tester.widget<Slider>(find.byType(Slider));
    expect(slider.max, 300000);
    expect(slider.value, 65000);
    expect(slider.secondaryTrackValue, 120000);
    expect(find.text('1:05'), findsOneWidget);
    expect(find.text('5:00'), findsOneWidget);
    expect(find.text('Загрузка…'), findsOneWidget);
    expect(find.byTooltip('Пауза'), findsOneWidget);
    slider.onChanged!(90000);
    await tester.pump();
    expect(controller.playback.sought, const Duration(seconds: 90));
    streams.bufferingEvents.add(false);
    streams.durations.add(Duration.zero);
    streams.positions.add(const Duration(seconds: -1));
    await tester.pumpAndSettle();
    slider = tester.widget<Slider>(find.byType(Slider));
    expect(slider.value, 0);
    expect(slider.onChanged, isNull);
    expect(find.text('В буфере 0:00'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('controls use controller and navigation callbacks', (
    tester,
  ) async {
    var artistCalls = 0;
    var albumCalls = 0;
    Track? similarSeed;
    await _pumpPlayer(
      tester,
      controller,
      onArtist: () => artistCalls++,
      onAlbum: () => albumCalls++,
      onSimilar: (track) async => similarSeed = track,
    );
    await _reveal(tester, find.text(_track.artist));
    await tester.tap(find.text(_track.artist));
    await tester.tap(find.text(_track.album));
    expect(artistCalls, 1);
    expect(albumCalls, 1);
    await _reveal(tester, find.byTooltip('Воспроизвести'));
    await tester.tap(find.byTooltip('Воспроизвести'));
    await tester.tap(find.byTooltip('Предыдущий трек'));
    await tester.tap(find.byTooltip('Следующий трек'));
    await tester.pump();
    expect(controller.playback.toggles, 1);
    expect(controller.previousCalls, 1);
    expect(controller.nextCalls, 1);
    await _reveal(tester, find.byTooltip('В избранное'));
    await tester.tap(find.byTooltip('В избранное'));
    await tester.tap(find.byTooltip('Перемешать'));
    await tester.tap(find.byTooltip('Повтор выключен'));
    await tester.pumpAndSettle();
    expect(controller.current!.liked, isTrue);
    expect(controller.shuffle, isTrue);
    expect(controller.repeat, RepeatMode.all);
    await _reveal(tester, find.text('В духе трека'));
    await tester.tap(find.text('В духе трека'));
    await tester.pump();
    expect(similarSeed?.id, _track.id);
    expect(controller.errors, isEmpty);
  });

  testWidgets('async playback and recommendation errors go to report', (
    tester,
  ) async {
    final playbackError = StateError('playback failed');
    final similarError = StateError('similar failed');
    controller.playback.failure = playbackError;
    await _pumpPlayer(
      tester,
      controller,
      onSimilar: (_) async => throw similarError,
    );
    await _reveal(tester, find.byTooltip('Воспроизвести'));
    await tester.tap(find.byTooltip('Воспроизвести'));
    await tester.pump();
    await _reveal(tester, find.text('В духе трека'));
    await tester.tap(find.text('В духе трека'));
    await tester.pump();
    expect(controller.errors, [playbackError, similarError]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('null current and empty queue have useful empty states', (
    tester,
  ) async {
    await _pumpPlayer(tester, controller);
    controller.queue.clear();
    await _reveal(tester, find.text('Очередь'));
    await tester.tap(find.text('Очередь'));
    await tester.pumpAndSettle();
    expect(find.text('Очередь пуста'), findsOneWidget);
    await tester.tap(find.byTooltip('Закрыть очередь'));
    await tester.pumpAndSettle();
    controller.current = null;
    controller.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('Выберите трек для воспроизведения'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
