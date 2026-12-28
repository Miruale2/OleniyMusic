import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' show Player, PlayerState;
import 'package:oleniy_music/controller.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/library_store.dart';
import 'package:oleniy_music/services/playback.dart';
import 'package:oleniy_music/services/recommendations.dart';

class StubPlayer implements Player {
  @override
  PlayerState get state => const PlayerState();
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class StubPlayback implements Playback {
  final opened = <String>[];
  int pauses = 0;
  int replays = 0;
  String? failOpenId;
  @override
  Player get player => StubPlayer();
  @override
  Future<void> open(
    Track track,
    String source, {
    Map<String, String> headers = const {},
  }) async {
    if (track.id == failOpenId) throw StateError('Cannot open fixture');
    opened.add(track.id);
  }

  @override
  Future<void> pause() async {
    pauses++;
  }

  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> play() async {
    replays++;
  }

  @override
  Future<void> close() async {}
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class EmptyRecommendations extends Recommendations {
  final exclusions = <Set<String>>[];
  final explorations = <int>[];
  @override
  Future<List<Track>> wave({
    required List<Track> library,
    required Map<String, int> listened,
    List<String> history = const [],
    Track? seed,
    Set<String> exclude = const {},
    Set<String> excludedArtists = const {},
    int exploration = 0,
    int limit = 30,
    Duration discoveryBudget = const Duration(seconds: 24),
  }) async {
    if (seed != null) return [song('similar', seed.artist)];
    exclusions.add(Set.of(excludedArtists));
    explorations.add(exploration);
    return const [];
  }
}

Track song(String id, String artist) =>
    Track(id: id, title: id, artist: artist, source: 'fixture:$id');
void main() {
  late Directory directory;
  late StubPlayback playback;
  late EmptyRecommendations recommendations;
  late MusicController controller;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'oleniy-continuous-test-',
    );
    playback = StubPlayback();
    recommendations = EmptyRecommendations();
    controller = MusicController(
      LibraryStore(directory),
      playback,
      recommendations: recommendations,
      requireAccount: false,
    );
  });
  tearDown(() async {
    controller.stopWave();
    await controller.close(persist: false);
    await directory.delete(recursive: true);
  });
  test('search completion seeds wave after a manual skip', () async {
    final results = [song('one', 'A'), song('two', 'B'), song('three', 'C')];
    await controller.playSearchResult(results.first, results);
    await controller.next();
    expect(controller.waveActive, isFalse);
    await controller.completed();
    expect(controller.current?.artist, 'B');
    expect(controller.waveActive, isTrue);
    expect(playback.opened, ['one', 'two', 'similar']);
  });

  test(
    'four manual skips replace artist and remove their pending songs',
    () async {
      final queue = [
        for (var i = 0; i < 7; i++) song('a$i', 'Artist A'),
        song('b0', 'Artist B'),
        song('b1', 'Artist B'),
        song('c0', 'Artist C'),
      ];
      await controller.play(queue.first, queue);
      controller.waveActive = true;
      for (var i = 0; i < 4; i++) {
        await controller.next();
      }
      expect(controller.current?.artist, 'Artist B');
      expect(controller.waveFeedback.skips['artist a'], 4);
      expect(controller.waveFeedback.excludedArtists, contains('artist a'));
      final current = controller.queue.indexWhere(
        (t) => t.id == controller.current?.id,
      );
      expect(
        controller.queue.skip(current + 1).where((t) => t.artist == 'Artist A'),
        isEmpty,
      );
      expect(controller.waveStatus, contains('Artist A'));
      await controller.refillWave();
      expect(
        recommendations.exclusions.any((items) => items.contains('artist a')),
        isTrue,
      );
    },
  );
  test(
    'natural ends do not count as skips even after several songs by author',
    () async {
      final queue = [
        for (var i = 0; i < 7; i++) song('a$i', 'Artist A'),
        song('b0', 'Artist B'),
      ];
      await controller.play(queue.first, queue);
      controller.waveActive = true;
      for (var i = 0; i < 4; i++) {
        await controller.completed();
      }
      expect(controller.current?.id, 'a4');
      expect(controller.waveFeedback.skips, isEmpty);
      expect(controller.waveFeedback.excludedArtists, isEmpty);
    },
  );
  test(
    'exhausted online recommendations recycle eligible songs continuously',
    () async {
      final a = song('a', 'Artist A');
      final b = song('b', 'Artist B');
      await controller.play(a, [a, b]);
      controller.waveActive = true;
      for (var i = 0; i < 8; i++) {
        await controller.completed();
        expect(controller.waveActive, isTrue);
      }
      expect(playback.opened.length, greaterThanOrEqualTo(9));
      expect(playback.pauses, 0);
      expect(recommendations.explorations.toSet().length, greaterThan(1));
    },
  );
  test('one remaining eligible song repeats instead of stopping', () async {
    final a = song('a', 'Artist A');
    await controller.play(a, [a]);
    controller.waveActive = true;
    await controller.completed();
    expect(playback.replays, 1);
    expect(playback.pauses, 0);
    expect(controller.waveActive, isTrue);
  });
  test(
    'all authors rejected waits without spinning and stop cancels retry',
    () async {
      final a = song('a', 'Artist A');
      await controller.play(a, [a]);
      controller.waveActive = true;
      for (var i = 0; i < 4; i++) {
        controller.waveFeedback.recordSkip(a);
      }
      await controller.completed();
      expect(controller.waveActive, isTrue);
      expect(playback.pauses, 1);
      expect(controller.waveStatus, contains('Ищем'));
      expect(playback.replays, 0);
      controller.stopWave();
      expect(controller.waveActive, isFalse);
    },
  );
  test(
    'ordinary queues keep finite behavior and do not learn skip feedback',
    () async {
      final a = song('a', 'Artist A');
      await controller.play(a, [a]);
      await controller.next();
      expect(playback.pauses, 1);
      expect(controller.waveFeedback.skips, isEmpty);
    },
  );
  test(
    'single-song replays count four distinct manual skips and then replace author',
    () async {
      final a = song('a', 'Artist A');
      await controller.play(a, [a]);
      controller.waveActive = true;
      for (var i = 0; i < 4; i++) {
        await controller.next();
      }
      expect(controller.waveFeedback.skips['artist a'], 4);
      expect(controller.waveFeedback.excludedArtists, contains('artist a'));
      expect(playback.replays, 3);
      expect(playback.pauses, 1);
    },
  );
  test(
    'background one-song refill never adds a duplicate current occurrence',
    () async {
      final a = song('a', 'Artist A');
      await controller.play(a, [a]);
      controller.waveActive = true;
      await controller.refillWave();
      expect(controller.queue.map((t) => t.id), ['a']);
      controller.queue.add(song('b', 'Artist B'));
      await controller.completed();
      expect(controller.current?.id, 'b');
      expect(playback.replays, 0);
    },
  );
  test(
    'quick skips persist, likes forgive them and short queues wrap without duplicate IDs',
    () async {
      final a = song('a', 'Artist A');
      final b = song('b', 'Artist B');
      await controller.play(a, [a, b]);
      controller.waveActive = true;
      await controller.next();
      await controller.refillWave();
      expect(controller.queue.map((t) => t.id), ['b', 'a']);
      await controller.save();
      final store = LibraryStore(directory);
      expect((await store.read())?['quickSkips'], {'a': 1});
      await controller.favorite(a);
      expect((await store.read())?['quickSkips'], isEmpty);
      await controller.next();
      await controller.clearStatistics();
      expect((await store.read())?['quickSkips'], isEmpty);
    },
  );
  test('failed native open never falls back to silent replay', () async {
    final a = song('a', 'Artist A');
    final b = song('bad', 'Artist B');
    await controller.play(a, [a, b]);
    controller.waveActive = true;
    playback.failOpenId = 'bad';
    await controller.completed();
    expect(playback.replays, 0);
    expect(controller.current?.id, 'a');
    expect(playback.opened.last, 'a');
  });
}
