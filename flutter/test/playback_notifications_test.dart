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
}
