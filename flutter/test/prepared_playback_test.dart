import 'dart:async';
import 'package:audio_service/audio_service.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/playback.dart';

class Streams implements mk.PlayerStream {
  final playlists = StreamController<mk.Playlist>.broadcast(sync: true);
  final completions = StreamController<bool>.broadcast(sync: true);
  @override
  Stream<mk.Playlist> get playlist => playlists.stream;
  @override
  Stream<bool> get completed => completions.stream;
  @override
  Stream<bool> get playing => const Stream.empty();
  final positions = StreamController<Duration>.broadcast(sync: true);
  @override
  Stream<Duration> get position => positions.stream;
  @override
  Stream<bool> get buffering => const Stream.empty();
  @override
  Stream<Duration> get duration => const Stream.empty();
  @override
  Stream<String> get error => const Stream.empty();
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class Engine implements mk.Player {
  @override
  final Streams stream = Streams();
  @override
  mk.PlayerState state = const mk.PlayerState();
  int opens = 0, jumps = 0;
  @override
  Future<void> open(mk.Playable item, {bool play = true}) async {
    opens++;
    state = state.copyWith(
      playlist: mk.Playlist([item as mk.Media]),
      playing: play,
    );
    stream.playlists.add(state.playlist);
  }

  @override
  Future<void> add(mk.Media item) async {
    state = state.copyWith(
      playlist: mk.Playlist([
        ...state.playlist.medias,
        item,
      ], index: state.playlist.index),
    );
    stream.playlists.add(state.playlist);
  }

  @override
  Future<void> remove(int index) async {
    final items = [...state.playlist.medias]..removeAt(index);
    state = state.copyWith(
      playlist: mk.Playlist(
        items,
        index: state.playlist.index > index
            ? state.playlist.index - 1
            : state.playlist.index,
      ),
    );
    stream.playlists.add(state.playlist);
  }

  @override
  Future<void> seek(Duration position) async {
    state = state.copyWith(position: position);
  }

  @override
  Future<void> jump(int index) async {
    jumps++;
    state = state.copyWith(
      playlist: mk.Playlist(state.playlist.medias, index: index),
    );
    stream.playlists.add(state.playlist);
  }

  @override
  Future<void> play() async {
    state = state.copyWith(playing: true);
  }

  @override
  Future<void> pause() async {
    state = state.copyWith(playing: false);
  }

  @override
  Future<void> stop() async {
    state = state.copyWith(playing: false, playlist: const mk.Playlist([]));
  }

  @override
  Future<void> dispose() async {
    await stream.positions.close();
    await stream.playlists.close();
    await stream.completions.close();
  }

  @override
  dynamic noSuchMethod(Invocation i) => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const a = Track(
    id: 'a',
    title: 'A',
    artist: 'Artist',
    source: 'https://audio.test/a.mp3',
  );
  const b = Track(
    id: 'b',
    title: 'B',
    artist: 'Artist',
    source: 'https://audio.test/b.mp3',
  );
  const c = Track(
    id: 'c',
    title: 'C',
    artist: 'Artist',
    source: 'https://audio.test/c.mp3',
  );

  test(
    'system session ignores steady ticks but tracks jumps and short seeks',
    () async {
      final engine = Engine();
      final handler = Playback(engine: engine);
      addTearDown(handler.close);
      await handler.open(a, a.source);
      final initial = handler.playbackState.value;
      for (var i = 1; i < 50; i++) {
        final time = Duration(milliseconds: i * 5);
        engine.state = engine.state.copyWith(position: time);
        engine.stream.positions.add(time);
      }
      expect(handler.playbackState.value, same(initial));
      const jump = Duration(seconds: 12);
      engine.state = engine.state.copyWith(position: jump);
      engine.stream.positions.add(jump);
      expect(handler.playbackState.value.updatePosition, jump);
      const seek = Duration(milliseconds: 12100);
      await handler.seek(seek);
      expect(handler.playbackState.value.updatePosition, seek);
      await handler.pause();
      expect(handler.playbackState.value.playing, isFalse);
    },
  );

  test(
    'headset pause, next, previous, resume and explicit session release',
    () async {
      final engine = Engine();
      final handler = Playback(engine: engine, retainOnStop: true);
      addTearDown(handler.close);
      handler.onNext = () => handler.open(b, b.source);
      handler.onPrevious = () => handler.open(a, a.source);
      await handler.open(a, a.source);
      await handler.prepareNext(b, b.source);
      await handler.click();
      expect(handler.playbackState.value.playing, isFalse);
      expect(handler.mediaItem.value?.id, 'a');
      await handler.click(MediaButton.next);
      expect(handler.playbackState.value.playing, isTrue);
      expect(handler.mediaItem.value?.id, 'b');
      await handler.pause();
      await handler.click(MediaButton.previous);
      expect(handler.mediaItem.value?.id, 'a');
      await handler.pause();
      await handler.click();
      expect(handler.playbackState.value.playing, isTrue);
      await handler.stop();
      expect(handler.playbackState.value.playing, isFalse);
      expect(handler.mediaItem.value?.id, 'a');
      await handler.play();
      expect(handler.playbackState.value.playing, isTrue);
      await handler.releaseSession();
      expect(handler.mediaItem.value, isNull);
    },
  );

  test(
    'Bluetooth sees cached cover on first metadata event and no stale cover on a miss',
    () async {
      final handler = Playback(engine: Engine());
      addTearDown(handler.close);
      handler.resolveArtwork = (track) async =>
          track.id == a.id ? '/cache/a.jpg' : null;
      final first = handler.mediaItem.firstWhere((item) => item?.id == a.id);
      await handler.open(a, a.source);
      expect((await first)?.artUri, Uri.file('/cache/a.jpg'));
      await handler.prepareNext(b, b.source);
      final second = handler.mediaItem.firstWhere((item) => item?.id == b.id);
      await handler.open(b, b.source);
      expect((await second)?.artUri, isNull);
    },
  );

  test('media session clears stale artwork when skipping', () async {
    final handler = Playback(engine: Engine());
    addTearDown(handler.close);
    await handler.open(a, a.source);
    handler.updateMetadata(a, artworkPath: '/cache/a.jpg');
    await handler.pause();
    expect(handler.mediaItem.value?.artUri, Uri.file('/cache/a.jpg'));
    await handler.open(b, b.source);
    handler.updateMetadata(a, artworkPath: '/cache/late.jpg');
    expect(handler.mediaItem.value?.artUri, isNull);
    handler.updateMetadata(b, artworkPath: '/cache/b.jpg');
    expect(handler.mediaItem.value?.artUri, Uri.file('/cache/b.jpg'));
  });

  test(
    'manual next reuses queued native media instead of reopening decoder',
    () async {
      final engine = Engine();
      final playback = Playback(engine: engine);
      await playback.open(a, a.source);
      await playback.prepareNext(b, b.source);
      expect(engine.state.playlist.medias.length, 2);
      await playback.open(b, b.source);
      expect(engine.opens, 1);
      expect(engine.jumps, 1);
      expect(playback.mediaItem.value!.id, 'b');
      await playback.prepareNext(c, c.source);
      expect(engine.state.playlist.medias.length, 2);
      expect(engine.state.playlist.medias.first.uri, b.source);
      await playback.close();
    },
  );

  test(
    'current EOF does not call controller advance while native successor is queued',
    () async {
      final engine = Engine();
      final playback = Playback(engine: engine);
      var completions = 0;
      playback.onCompleted = () async {
        completions++;
      };
      await playback.open(a, a.source);
      await playback.prepareNext(b, b.source);
      engine.stream.completions.add(true);
      await Future<void>.delayed(Duration.zero);
      expect(completions, 0);
      await playback.clearPrepared();
      engine.stream.completions.add(true);
      await Future<void>.delayed(Duration.zero);
      expect(completions, 1);
      await playback.close();
    },
  );

  test(
    'native automatic transition adopts metadata once, no second open/jump',
    () async {
      final engine = Engine();
      final playback = Playback(engine: engine);
      var transitions = 0;
      final adopted = Completer<void>();
      playback.onPreparedTransition = (track) async {
        transitions++;
        await playback.open(track, b.source);
        adopted.complete();
      };
      await playback.open(a, a.source);
      await playback.prepareNext(b, b.source);
      engine.state = engine.state.copyWith(
        playlist: mk.Playlist(engine.state.playlist.medias, index: 1),
      );
      engine.stream.playlists.add(engine.state.playlist);
      engine.stream.playlists.add(engine.state.playlist);
      await adopted.future.timeout(const Duration(seconds: 2));
      expect(transitions, 1);
      expect(engine.opens, 1);
      expect(engine.jumps, 0);
      expect(playback.mediaItem.value!.id, 'b');
      await playback.close();
    },
  );

  test(
    'clear/replacement leaves only current and at most one lookahead',
    () async {
      final engine = Engine();
      final playback = Playback(engine: engine);
      await playback.open(a, a.source);
      await playback.prepareNext(b, b.source);
      await playback.prepareNext(c, c.source);
      expect(engine.state.playlist.medias.map((x) => x.uri), [
        a.source,
        c.source,
      ]);
      await playback.clearPrepared();
      expect(engine.state.playlist.medias.length, 1);
      await playback.open(b, b.source);
      expect(engine.opens, 2);
      await playback.close();
    },
  );
}
