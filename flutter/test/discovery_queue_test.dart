import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' show Player, PlayerState;
import 'package:oleniy_music/controller.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/artist_top.dart';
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
  int requests = 0;
  @override
  Future<CatalogPage> search({String query = '', int offset = 0}) async {
    requests++;
    return CatalogPage(
      tracks: const [
        Track(
          id: 'hitmox:1',
          title: 'Song',
          artist: 'Artist',
          source: 'https://hitmox.oleniy.invalid/track/1',
          kind: 'hitmox',
        ),
      ],
    );
  }
}

class FailingCatalog extends PublicCatalog {
  @override
  Future<CatalogPage> search({String query = '', int offset = 0}) async =>
      throw StateError('hitmox down');
}

class FixtureTop extends ArtistTop {
  FixtureTop({this.fail = false});
  final bool fail;
  @override
  Future<DiscoverySearch> search(String query) async {
    if (fail) throw const ArtistTopException('deezer down');
    return const DiscoverySearch(
      albums: [Album(id: 'deezer:7', title: 'Disc', artist: 'Artist')],
    );
  }
}

class SourcesController extends MusicController {
  SourcesController(
    super.store,
    super.playback, {
    super.catalog,
    super.artistTop,
  }) : super(requireAccount: false);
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
      controller.artistTop.dispose();
      controller.catalog.dispose();
      controller.torrents.dispose();
    },
  );
  test(
    'failed processing import never hides an available catalog match',
    () async {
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
      final resolved = await controller.resolveDiscovery(metadata);
      expect(resolved.id, 'hitmox:1');
      expect(resolved.album, 'Album');
      expect(catalog.requests, 1);
      controller.api.close();
      controller.metadata.dispose();
      controller.artistTop.dispose();
      controller.catalog.dispose();
      controller.torrents.dispose();
    },
  );
  test('one failed search source keeps the other results and reason', () async {
    for (final deezerFails in [true, false]) {
      final controller = SourcesController(
        LibraryStore(Directory('/unused')),
        FixturePlayback(),
        catalog: deezerFails ? MatchCatalog() : FailingCatalog(),
        artistTop: FixtureTop(fail: deezerFails),
      );
      await controller.searchCatalog('song');
      expect(controller.catalogBusy, isFalse);
      expect(controller.catalogTracks, hasLength(deezerFails ? 1 : 0));
      expect(controller.discovery.albums, hasLength(deezerFails ? 0 : 1));
      expect(controller.discoveryError, deezerFails ? 'deezer down' : isNull);
      expect(
        controller.catalogError,
        deezerFails ? isNull : contains('hitmox down'),
      );
      controller.api.close();
      controller.metadata.dispose();
      controller.artistTop.dispose();
      controller.catalog.dispose();
      controller.torrents.dispose();
    }
  });
}
