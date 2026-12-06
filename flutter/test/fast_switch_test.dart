import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' show Player, PlayerState;
import 'package:oleniy_music/controller.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/library_store.dart';
import 'package:oleniy_music/services/playback.dart';
import 'package:oleniy_music/services/public_catalog.dart';

class SlowStore extends LibraryStore {
  SlowStore(super.directory);
  final writeGate = Completer<void>();
  @override
  Future<void> write(Map<String, dynamic> value) => writeGate.future;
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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
        id: 'hitmox:42',
        title: 'B',
        artist: 'Artist',
        source: 'fixture:b',
        kind: 'hitmox',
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
      expect(store.writeGate.isCompleted, isFalse);
      store.writeGate.complete();
      await controller.close(persist: false);
      await root.delete(recursive: true);
    },
  );
}
