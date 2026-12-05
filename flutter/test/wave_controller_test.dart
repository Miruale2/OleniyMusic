import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' show Player;
import 'package:oleniy_music/controller.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/library_store.dart';
import 'package:oleniy_music/services/playback.dart';
import 'package:oleniy_music/services/recommendations.dart';

class FakePlayer implements Player {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FakePlayback implements Playback {
  int pauses = 0;
  @override
  Future<void> pause() async {
    pauses++;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class DeferredRecommendations extends Recommendations {
  final completer = Completer<List<Track>>();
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
  }) => completer.future;
}

class FixtureController extends MusicController {
  FixtureController(
    super.store,
    super.playback, {
    super.recommendations,
    super.requireAccount = false,
  });
  int attempts = 0;
  @override
  Future<bool> play(
    Track track,
    List<Track> items, {
    bool keepWave = false,
  }) async {
    attempts++;
    if (!keepWave) stopWave();
    current = track;
    queue
      ..clear()
      ..addAll(items);
    return true;
  }
}

void disposePublic(MusicController c) {
  c.api.close();
  c.catalog.dispose();
  c.metadata.dispose();
  c.artistTop.dispose();
  c.torrents.dispose();
  c.recommendations.dispose();
}

void main() {
  const a = Track(id: 'a', title: 'A', artist: 'Artist', source: 'a');
  const b = Track(id: 'b', title: 'B', artist: 'Artist', source: 'b');
  test(
    'manual selection cancels pending wave before its recommendations arrive',
    () async {
      final service = DeferredRecommendations();
      final c = FixtureController(
        LibraryStore(Directory('/unused')),
        FakePlayback(),
        recommendations: service,
      );
      final pending = c.startWave();
      expect(c.waveLoading, isTrue);
      await c.play(b, [b]);
      service.completer.complete([a]);
      await pending;
      expect(c.current?.id, 'b');
      expect(c.queue.map((t) => t.id), ['b']);
      expect(c.attempts, 1);
      expect(c.waveActive, isFalse);
      disposePublic(c);
    },
  );
  test(
    'repeated refill requests share one result and discard it after stopping wave',
    () async {
      final service = DeferredRecommendations();
      final c = FixtureController(
        LibraryStore(Directory('/unused')),
        FakePlayback(),
        recommendations: service,
      );
      c.waveActive = true;
      c.current = a;
      c.queue.add(a);
      final one = c.refillWave();
      final two = c.refillWave();
      expect(identical(one, two), isTrue);
      c.stopWave();
      service.completer.complete([b]);
      await one;
      expect(c.queue.map((t) => t.id), ['a']);
      disposePublic(c);
    },
  );
  test(
    'scope changes invalidate cached visible lists without exposing other accounts',
    () {
      final c = FixtureController(
        LibraryStore(Directory('/unused')),
        FakePlayback(),
      );
      final view = c.tracks;
      expect(identical(view, c.tracks), isTrue);
      expect(() => view.add(a), throwsUnsupportedError);
      expect(c.displayTrack(a), same(a));
      disposePublic(c);
    },
  );
  test(
    'retained offline server track cannot play outside its account',
    () async {
      final c = MusicController(
        LibraryStore(Directory('/unused')),
        FakePlayback(),
        requireAccount: false,
      );
      const retained = Track(
        id: 'server:account-a:song',
        title: 'Song',
        artist: 'Artist',
        source: '',
        kind: 'server',
        scope: 'account-a',
        localPath: '/unused/audio.opv',
      );
      expect(await c.play(retained, [retained]), isFalse);
      expect(c.current, isNull);
      expect(c.playbackError, contains('владельца'));
      disposePublic(c);
    },
  );
}
