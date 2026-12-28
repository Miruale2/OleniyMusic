import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' show Player, PlayerState;
import 'package:oleniy_music/controller.dart';
import 'package:oleniy_music/models.dart';

import 'package:oleniy_music/services/library_store.dart';
import 'package:oleniy_music/services/playback.dart';
import 'package:oleniy_music/services/public_catalog.dart';

class FixturePlayer implements Player {
  @override
  PlayerState get state => const PlayerState();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FixturePlayback implements Playback {
  final Player _player = FixturePlayer();
  bool paused = false;
  @override
  Player get player => _player;
  @override
  Future<void> pause() async {
    paused = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class QueueController extends MusicController {
  QueueController(super.store, super.playback) : super(requireAccount: false);
  final attempted = <String>[];
  @override
  Future<bool> play(
    Track track,
    List<Track> items, {
    bool keepWave = false,
  }) async {
    attempted.add(track.id);
    if (track.id == 'missing') return false;
    current = track;
    return true;
  }
}

class MatchCatalog extends PublicCatalog {
  @override
  Future<List<Track>> youtube(String query) async =>
      throw StateError('unavailable');
  int requests = 0;
  @override
  Future<CatalogPage> search({String query = '', int offset = 0}) async {
    requests++;
    return CatalogPage(
      tracks: const [
        Track(
          id: 'yandex:1',
          title: 'Song',
          artist: 'Artist',
          source: 'https://music.yandex.ru/track/1',
          kind: 'discovery',
        ),
      ],
    );
  }
}

class FailingCatalog extends PublicCatalog {
  @override
  Future<List<Track>> youtube(String query) async => const [
    Track(
      id: 'youtube:12345678901',
      title: 'Song',
      artist: 'Artist',
      source: '',
      kind: 'discovery',
    ),
  ];
  @override
  Future<CatalogPage> search({String query = '', int offset = 0}) async =>
      throw StateError('hitmox down');
}

class SourcesController extends MusicController {
  SourcesController(super.store, super.playback, {super.catalog, super.deezer})
    : super(requireAccount: false);
  @override
  List<Track> get tracks => const [
    Track(
      id: 'server:old',
      title: 'Song',
      artist: 'Artist',
      source: '',
      kind: 'server',
      status: 'processing',
    ),
  ];
}

void main() {
  const first = Track(
    id: 'first',
    title: 'First',
    artist: 'Artist',
    source: '',
    kind: 'discovery',
  );
  const missing = Track(
    id: 'missing',
    title: 'Missing',
    artist: 'Artist',
    source: '',
    kind: 'discovery',
  );
  const last = Track(
    id: 'last',
    title: 'Last',
    artist: 'Artist',
    source: '',
    kind: 'discovery',
  );
  test(
    'next skips missing full recordings and keeps remaining ranked order',
    () async {
      final playback = FixturePlayback();
      final controller = QueueController(
        LibraryStore(Directory('/unused')),
        playback,
      );
      controller.current = first;
      controller.queue.addAll([first, missing, last]);
      await controller.next();
      expect(controller.attempted, ['missing', 'last']);
      expect(controller.current?.id, 'last');
      expect(playback.paused, isFalse);
      controller.api.close();
      controller.metadata.dispose();
      controller.deezer.dispose();
      controller.catalog.dispose();
      controller.torrents.dispose();
    },
  );
  test('metadata cannot stream a processing import', () async {
    final catalog = MatchCatalog();
    final controller = SourcesController(
      LibraryStore(Directory('/unused')),
      FixturePlayback(),
      catalog: catalog,
    );
    const metadata = Track(
      id: 'deezer:1',
      title: 'Song',
      artist: 'Artist',
      album: 'Album',
      source: '',
      kind: 'discovery',
    );
    await expectLater(controller.resolveDiscovery(metadata), throwsStateError);
    expect(catalog.requests, 0);
    controller.api.close();
    controller.metadata.dispose();
    controller.deezer.dispose();
    controller.catalog.dispose();
    controller.torrents.dispose();
  });
  test('one failed search source keeps the other results and reason', () async {
    for (final youtubeFails in [true, false]) {
      final controller = SourcesController(
        LibraryStore(Directory('/unused')),
        FixturePlayback(),
        catalog: youtubeFails ? MatchCatalog() : FailingCatalog(),
      );
      await controller.searchCatalog('song');
      expect(controller.catalogBusy, isFalse);
      expect(controller.catalogTracks, hasLength(youtubeFails ? 1 : 0));
      expect(controller.discovery.tracks, hasLength(youtubeFails ? 0 : 1));
      expect(
        controller.discoveryError,
        youtubeFails ? contains('YouTube Music') : isNull,
      );
      expect(
        controller.catalogError,
        youtubeFails ? isNull : contains('Яндекс Музыка'),
      );
      controller.api.close();
      controller.metadata.dispose();
      controller.deezer.dispose();
      controller.catalog.dispose();
      controller.torrents.dispose();
    }
  });
}
