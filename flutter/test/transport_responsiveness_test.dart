import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oleniy_music/controller.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/library_store.dart';
import 'package:oleniy_music/services/public_catalog.dart';

import 'continuous_wave_test.dart' show StubPlayback;

const first = Track(
  id: 'first',
  title: 'First',
  artist: 'Artist',
  source: 'fixture:first',
);
const second = Track(
  id: 'hitmox:2',
  title: 'Second',
  artist: 'Artist',
  kind: 'hitmox',
  source: '${PublicCatalog.virtualOrigin}/track/2',
);
const third = Track(
  id: 'third',
  title: 'Third',
  artist: 'Artist',
  source: 'fixture:third',
);

class SlowCatalog extends PublicCatalog {
  final nextSource = Completer<Uri>();
  @override
  Future<Uri> resolve(Track track) => nextSource.future;
}

class BlockedStore extends LibraryStore {
  BlockedStore(super.directory);
  final releaseWrite = Completer<void>();
  int writes = 0;
  @override
  Future<void> write(Map<String, dynamic> value) async {
    writes++;
    await releaseWrite.future;
  }
}

class FailingController extends MusicController {
  FailingController(super.store, super.playback);
  int attempts = 0;
  @override
  Future<bool> play(
    Track track,
    List<Track> items, {
    bool keepWave = false,
  }) async {
    attempts++;
    return false;
  }
}

void main() {
  test(
    'one manual skip cannot scan an entire unavailable 600-track library',
    () async {
      final controller = FailingController(
        LibraryStore(Directory('/unused')),
        StubPlayback(),
      );
      controller.current = first;
      controller.queue.addAll([
        first,
        for (var i = 0; i < 600; i++)
          Track(id: 'failed-$i', title: 'Unavailable', artist: '', source: ''),
      ]);
      await controller.next();
      expect(controller.attempts, 3);
      await controller.close(persist: false);
    },
  );
  test(
    'next skips a pending slow source and stale resolution never reopens it',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'oleniy-fast-next-',
      );
      final playback = StubPlayback();
      final catalog = SlowCatalog();
      final controller = MusicController(
        LibraryStore(directory),
        playback,
        catalog: catalog,
      );
      try {
        await controller.play(first, [first, second, third]);
        final slow = controller.next();
        expect(controller.pendingTrack?.id, second.id);
        await controller.next().timeout(const Duration(seconds: 1));
        expect(controller.current?.id, third.id);
        expect(controller.pendingTrack, isNull);
        catalog.nextSource.complete(
          Uri.parse('https://ru.hitmox.net/audio.mp3'),
        );
        await slow;
        expect(playback.opened, [first.id, third.id]);
        expect(controller.current?.id, third.id);
      } finally {
        if (!catalog.nextSource.isCompleted) {
          catalog.nextSource.completeError(StateError('closed'));
        }
        await controller.close(persist: false);
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'previous cancels a pending next instead of waiting for its network lookup',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'oleniy-fast-previous-',
      );
      final playback = StubPlayback();
      final catalog = SlowCatalog();
      final controller = MusicController(
        LibraryStore(directory),
        playback,
        catalog: catalog,
      );
      try {
        await controller.play(first, [first, second, third]);
        final slow = controller.next();
        expect(controller.pendingTrack?.id, second.id);
        await controller.previous().timeout(const Duration(seconds: 1));
        expect(controller.current?.id, first.id);
        catalog.nextSource.complete(
          Uri.parse('https://ru.hitmox.net/audio.mp3'),
        );
        await slow;
        expect(playback.opened, [first.id, first.id]);
      } finally {
        if (!catalog.nextSource.isCompleted) {
          catalog.nextSource.completeError(StateError('closed'));
        }
        await controller.close(persist: false);
        await directory.delete(recursive: true);
      }
    },
  );

  test('play and next complete while library storage is blocked', () async {
    final directory = await Directory.systemTemp.createTemp(
      'oleniy-fast-save-',
    );
    final store = BlockedStore(directory);
    final playback = StubPlayback();
    final controller = MusicController(store, playback);
    try {
      await controller
          .play(first, [first, third])
          .timeout(const Duration(seconds: 1));
      await Future<void>.delayed(const Duration(milliseconds: 450));
      expect(store.writes, 1);
      await controller.next().timeout(const Duration(seconds: 1));
      expect(controller.current?.id, third.id);
    } finally {
      store.releaseWrite.complete();
      await controller.close(persist: false);
      await directory.delete(recursive: true);
    }
  });
}
