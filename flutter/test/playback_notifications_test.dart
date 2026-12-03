import 'dart:async';
import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart'
    show Player, PlayerState, PlayerStream, Playable;
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/playback.dart';

class _Streams implements PlayerStream {
  final playingEvents = StreamController<bool>.broadcast();
  @override
  Stream<bool> get playing => playingEvents.stream;
  @override
  Stream<Duration> get position => const Stream.empty();
  @override
  Stream<bool> get buffering => const Stream.empty();
  @override
  Stream<bool> get completed => const Stream.empty();
  @override
  Stream<Duration> get duration => const Stream.empty();
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Player implements Player {
  final events = _Streams();
  @override
  PlayerStream get stream => events;
  bool active = false;
  int stops = 0;
  @override
  PlayerState get state => PlayerState(playing: active);
  @override
  Future<void> open(Playable media, {bool play = true}) async {
    active = play;
    events.playingEvents.add(active);
  }

  @override
  Future<void> stop() async {
    active = false;
    stops++;
    events.playingEvents.add(false);
  }

  @override
  Future<void> pause() async {
    active = false;
    events.playingEvents.add(false);
  }

  @override
  Future<void> dispose() => events.playingEvents.close();
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const track = Track(
    id: 'test',
    title: 'Track',
    artist: 'Artist',
    source: 'test.mp3',
  );
  test(
    'platform publication errors are reported separately without skipping music',
    () async {
      final errors = StreamController<Object>.broadcast();
      final player = _Player();
      final handler = Playback(
        player: player,
        systemMediaErrors: errors.stream,
      );
      final reported = <Object>[];
      var playbackErrors = 0;
      handler.onSystemMediaError = reported.add;
      handler.onError = (_) => playbackErrors++;
      await handler.open(track, 'test.mp3');
      final failure = StateError('missing notification icon');
      errors.add(failure);
      errors.addError(failure);
      await Future<void>.delayed(Duration.zero);
      expect(reported, [failure, failure]);
      expect(playbackErrors, 0);
      expect(player.active, isTrue);
      expect(handler.mediaItem.value?.id, track.id);
      await handler.close();
      expect(errors.hasListener, isFalse);
      errors.add(StateError('after close'));
      await Future<void>.delayed(Duration.zero);
      expect(reported, hasLength(2));
      await errors.close();
    },
  );
  test(
    'lockscreen transport and notification key clicks survive stop and reopen',
    () async {
      final player = _Player();
      final handler = Playback(player: player);
      var next = 0;
      var previous = 0;
      handler.onNext = () async {
        next++;
      };
      handler.onPrevious = () async {
        previous++;
      };
      for (var cycle = 0; cycle < 3; cycle++) {
        await handler.open(track, 'test.mp3');
        await handler.skipToNext();
        await handler.skipToPrevious();
        await handler.click(MediaButton.next);
        await handler.click(MediaButton.previous);
        await handler.stop();
      }
      expect(next, 6);
      expect(previous, 6);
      await handler.close();
    },
  );
  test(
    'notification deletion clears metadata and marks service idle',
    () async {
      final player = _Player();
      final handler = Playback(player: player);
      await handler.open(track, 'test.mp3');
      await handler.onNotificationDeleted();
      expect(handler.mediaItem.value, isNull);
      expect(
        handler.playbackState.value.processingState,
        AudioProcessingState.idle,
      );
      expect(handler.playbackState.value.playing, isFalse);
      expect(player.stops, greaterThan(0));
      await handler.close();
    },
  );
  test(
    'task removal preserves active playback but stops paused session',
    () async {
      final player = _Player();
      final handler = Playback(player: player);
      await handler.open(track, 'test.mp3');
      await handler.onTaskRemoved();
      expect(handler.mediaItem.value?.id, 'test');
      await handler.pause();
      await handler.onTaskRemoved();
      expect(handler.mediaItem.value, isNull);
      await handler.close();
    },
  );
  test('paused notification expires without stopping active music', () async {
    final player = _Player();
    final handler = Playback(
      player: player,
      idleTimeout: const Duration(milliseconds: 20),
    );
    await handler.open(track, 'test.mp3');
    await handler.pause();
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(handler.mediaItem.value, isNull);
    await handler.close();
  });
  test(
    'system clients see playable queue, active index and transport actions',
    () async {
      final player = _Player();
      final handler = Playback(player: player);
      const second = Track(
        id: 'second',
        title: 'Second',
        artist: 'Artist',
        source: 'second.mp3',
      );
      await handler.open(track, 'test.mp3');
      handler.publishQueue([second, track]);
      expect(handler.queue.value.map((item) => item.id), ['second', 'test']);
      expect(handler.playbackState.value.queueIndex, 1);
      expect(
        handler.playbackState.value.systemActions,
        containsAll([
          MediaAction.play,
          MediaAction.pause,
          MediaAction.playPause,
          MediaAction.skipToPrevious,
          MediaAction.skipToNext,
          MediaAction.seek,
        ]),
      );
      expect(
        (await handler.getChildren(
          AudioService.browsableRootId,
        )).map((item) => item.id),
        ['second', 'test'],
      );
      expect(
        (await handler.getChildren(
          AudioService.recentRootId,
        )).every((item) => item.playable == true),
        isTrue,
      );
      expect((await handler.getMediaItem('test'))?.title, 'Track');
      expect(await handler.getMediaItem('foreign'), isNull);
      String? chosen;
      handler.onPlayTrack = (id) async {
        chosen = id;
      };
      await handler.skipToQueueItem(0);
      expect(chosen, 'second');
      await handler.stop();
      expect(handler.queue.value, isEmpty);
      expect(handler.playbackState.value.queueIndex, isNull);
      await handler.close();
    },
  );
}
