import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' show Player, PlayerState;
import 'package:oleniy_music/controller.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/library_store.dart';
import 'package:oleniy_music/services/playback.dart';
import 'package:oleniy_music/services/public_catalog.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'prepared_playback_test.dart' as native;

class SlowStore extends LibraryStore {
  SlowStore(super.directory);
  final writeGate = Completer<void>();
  final firstSnapshot = Completer<Map<String, dynamic>>();
  int writes = 0;
  @override
  Future<void> write(Map<String, dynamic> value) {
    writes++;
    if (!firstSnapshot.isCompleted) firstSnapshot.complete(value);
    return writeGate.future;
  }
}

class Engine implements Player {
  @override
  PlayerState get state => const PlayerState();
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class Audio implements Playback {
  final opened = <String>[];
  @override
  Player get player => Engine();
  @override
  Future<void> open(
    Track track,
    String source, {
    Map<String, String> headers = const {},
  }) async {
    opened.add(track.id);
  }

  @override
  Future<void> close() async {}
  @override
  Future<void> pause() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class SlowCatalog extends PublicCatalog {
  final resolver = Completer<Uri>();
  int calls = 0;
  @override
  Future<Uri> resolve(Track track) {
    calls++;
    return resolver.future;
  }
}

class SequencedCatalog extends PublicCatalog {
  final resolver = Completer<Uri>();
  final calls = <String>[];
  @override
  Future<Uri> resolve(Track track) {
    calls.add(track.id);
    return track.id == 'b'
        ? resolver.future
        : Future.value(Uri.parse(track.source));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'lookahead cannot queue C on A while selected B is still opening',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final root = await Directory.systemTemp.createTemp('opening-lookahead-');
      final engine = native.Engine();
      final playback = Playback(engine: engine);
      final catalog = SequencedCatalog();
      final controller = MusicController(
        LibraryStore(root),
        playback,
        catalog: catalog,
        requireAccount: false,
      );
      try {
        await controller.load();
        const a = Track(
          id: 'a',
          title: 'A',
          artist: 'Artist',
          source: 'fixture:a',
        );
        const b = Track(
          id: 'b',
          title: 'B',
          artist: 'Artist',
          source: 'https://audio.test/b.mp3',
          kind: 'remote',
        );
        const c = Track(
          id: 'c',
          title: 'C',
          artist: 'Artist',
          source: 'https://audio.test/c.mp3',
          kind: 'remote',
        );
        expect(await controller.play(a, [a, b, c]), isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final moving = controller.next();
        expect(controller.current!.id, 'b');
        // Cross the actual one-second background preparation tick.
        await Future<void>.delayed(const Duration(milliseconds: 1100));
        expect(catalog.calls, ['b']);
        expect(engine.state.playlist.medias.length, 1);
        catalog.resolver.complete(Uri.parse(b.source));
        await moving.timeout(const Duration(seconds: 2));
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(engine.state.playlist.medias.first.uri, b.source);
        expect(engine.state.playlist.medias.length, 2);
        expect(engine.state.playlist.medias.last.uri, c.source);
        expect(catalog.calls, ['b', 'c']);
      } finally {
        if (!catalog.resolver.isCompleted)
          catalog.resolver.complete(Uri.parse('https://audio.test/b.mp3'));
        await controller.close(persist: false);
        await root.delete(recursive: true);
      }
    },
  );
  test(
    'large queue preserves additions during a pending swipe and previous',
    () async {
      final root = await Directory.systemTemp.createTemp('live-queue-');
      final audio = Audio();
      final catalog = SlowCatalog();
      final c = MusicController(
        LibraryStore(root),
        audio,
        catalog: catalog,
        requireAccount: false,
      );
      try {
        c.queue.addAll(
          List.generate(
            5000,
            (i) => Track(
              id: '$i',
              title: 'Track $i',
              artist: 'A',
              kind: 'remote',
              source: i == 1 ? 'https://audio.test/1' : 'fixture:$i',
            ),
          ),
        );
        c.current = c.queue.first;
        final pending = c.next(fromSwipe: true);
        expect(c.current!.id, '1');
        c.queue.add(
          const Track(
            id: 'new',
            title: 'New',
            artist: 'A',
            source: 'fixture:new',
          ),
        );
        catalog.resolver.complete(Uri.parse('https://audio.test/1'));
        await pending;
        await c.previous();
        expect(c.current!.id, '0');
        expect(c.queue.length, 5001);
        expect(c.queue.last.id, 'new');
        expect(audio.opened, ['1', '0']);
      } finally {
        await c.close(persist: false);
        await root.delete(recursive: true);
      }
    },
  );

  test('two swipes skip a pending track and ignore its late result', () async {
    final root = await Directory.systemTemp.createTemp('swipe-delay-');
    final audio = Audio();
    final catalog = SequencedCatalog();
    final c = MusicController(
      LibraryStore(root),
      audio,
      catalog: catalog,
      requireAccount: false,
    );
    try {
      for (final id in ['a', 'b', 'c']) {
        c.queue.add(
          Track(
            id: id,
            title: id,
            artist: 'Artist',
            source: 'https://audio.test/$id.mp3',
            kind: 'remote',
          ),
        );
      }
      c.current = c.queue.first;
      final pending = c.next(fromSwipe: true);
      expect(c.current!.id, 'b');
      await c.next(fromSwipe: true).timeout(const Duration(seconds: 1));
      expect(c.current!.id, 'c');
      catalog.resolver.complete(Uri.parse('https://audio.test/b.mp3'));
      await pending;
      expect(audio.opened, ['c']);
      expect(c.current!.id, 'c');
    } finally {
      await c.close(persist: false);
      await root.delete(recursive: true);
    }
  });

  test(
    'next tap updates selection immediately and duplicate taps share resolver',
    () async {
      final root = await Directory.systemTemp.createTemp('fast-switch-');
      final audio = Audio();
      final catalog = SlowCatalog();
      final controller = MusicController(
        LibraryStore(root),
        audio,
        catalog: catalog,
        requireAccount: false,
      );
      const a = Track(
        id: 'a',
        title: 'A',
        artist: 'Artist',
        source: 'fixture:a',
      );
      const b = Track(
        id: 'remote:42',
        title: 'B',
        artist: 'Artist',
        source: 'https://audio.test/b.mp3',
        kind: 'remote',
      );
      controller.current = a;
      controller.queue.addAll([a, b]);
      final first = controller.next();
      final second = controller.next();
      expect(controller.current!.id, b.id);
      expect(catalog.calls, 1);
      expect(identical(first, second), isTrue);
      catalog.resolver.complete(Uri.parse('https://audio.test/b.mp3'));
      await Future.wait([first, second]).timeout(const Duration(seconds: 2));
      expect(audio.opened, [b.id]);
      await controller.close(persist: false);
      await root.delete(recursive: true);
    },
  );

  test(
    'slow library persistence never holds playback and next controls',
    () async {
      final root = await Directory.systemTemp.createTemp('fast-save-');
      final store = SlowStore(root);
      final audio = Audio();
      final controller = MusicController(store, audio, requireAccount: false);
      const a = Track(
        id: 'a',
        title: 'A',
        artist: 'Artist',
        source: 'fixture:a',
      );
      const b = Track(
        id: 'b',
        title: 'B',
        artist: 'Artist',
        source: 'fixture:b',
      );
      expect(
        await controller.play(a, [a, b]).timeout(const Duration(seconds: 1)),
        isTrue,
      );
      await controller.next().timeout(const Duration(seconds: 1));
      expect(audio.opened, [a.id, b.id]);
      expect(store.writes, 0);
      final snapshot = await store.firstSnapshot.future.timeout(
        const Duration(seconds: 2),
      );
      expect(snapshot['history'], [a.id, b.id]);
      expect(store.writes, 1);
      await controller.play(a, [a, b]).timeout(const Duration(seconds: 1));
      expect(audio.opened, [a.id, b.id, a.id]);
      expect(store.writeGate.isCompleted, isFalse);
      store.writeGate.complete();
      await controller.close(persist: false);
      await root.delete(recursive: true);
    },
  );
}
