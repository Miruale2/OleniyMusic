import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart'
    show Player, PlayerState, PlayerStream;
import 'package:oleniy_music/main.dart' show PlayerBar;
import 'package:oleniy_music/controller.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/artist_top.dart';
import 'package:oleniy_music/services/library_store.dart';
import 'package:oleniy_music/services/music_metadata.dart';
import 'package:oleniy_music/services/playback.dart';
import 'package:oleniy_music/services/public_catalog.dart';
import 'package:oleniy_music/widgets/discovery_page.dart';

class NoPlayback implements Playback {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class IdleStream implements PlayerStream {
  @override
  Stream<bool> get playing => const Stream.empty();
  @override
  Stream<Duration> get duration => const Stream.empty();
  @override
  Stream<Duration> get position => const Stream.empty();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class IdlePlayer implements Player {
  @override
  final PlayerState state = const PlayerState(duration: Duration(minutes: 3));
  @override
  final PlayerStream stream = IdleStream();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class IdlePlayback implements Playback {
  @override
  final Player player = IdlePlayer();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FixtureTop extends ArtistTop {
  FixtureTop({this.available = true});
  final bool available;
  @override
  Future<List<Track>> songs(String artist) async {
    if (!available) throw const ArtistTopException('Unavailable');
    return const [
      Track(
        id: 'rank-1',
        title: 'First popular song',
        artist: 'Fixture Artist',
        source: '',
        kind: 'discovery',
      ),
      Track(
        id: 'rank-2',
        title: 'Second popular song',
        artist: 'Fixture Artist',
        source: '',
        kind: 'discovery',
      ),
    ];
  }
}

class FixtureMetadata extends MusicMetadata {
  @override
  Future<List<Album>> albums(String artist) async => const [
    Album(id: 'itunes:123', title: 'Fixture Album', artist: 'Fixture Artist'),
  ];
  @override
  Future<List<Track>> albumTracks(Album album) async => const [
    Track(
      id: 'album-song',
      title: 'Album first song',
      artist: 'Fixture Artist',
      source: '',
      kind: 'discovery',
    ),
  ];
}

class FixtureCatalog extends PublicCatalog {
  String? suppliedId;
  @override
  Future<CatalogPage> artistPage(
    String name, {
    String id = '',
    int offset = 0,
  }) async {
    suppliedId = id;
    return CatalogPage(
      tracks: const [
        Track(
          id: 'native',
          title: 'Native catalog song',
          artist: 'Fixture Artist',
          source: '',
          kind: 'hitmox',
        ),
      ],
    );
  }
}

void main() {
  testWidgets('player bar on the artist page stays a bar', (tester) async {
    final top = FixtureTop();
    final metadata = FixtureMetadata();
    final catalog = FixtureCatalog();
    final controller =
        MusicController(
            LibraryStore(Directory('/unused')),
            IdlePlayback(),
            artistTop: top,
            metadata: metadata,
            catalog: catalog,
            requireAccount: false,
          )
          ..current = const Track(
            id: 'now',
            title: 'Now',
            artist: 'Fixture Artist',
            source: '',
          );
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: DiscoveryPage(controller: controller, artist: 'Fixture Artist'),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(PlayerBar)).height, lessThan(120));
      expect(find.text('Популярные песни'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      top.dispose();
      metadata.dispose();
      catalog.dispose();
    }
  });

  testWidgets('artist page retains top order and opens the album track list', (
    tester,
  ) async {
    final top = FixtureTop();
    final metadata = FixtureMetadata();
    final catalog = FixtureCatalog();
    final controller = MusicController(
      LibraryStore(Directory('/unused')),
      NoPlayback(),
      artistTop: top,
      metadata: metadata,
      catalog: catalog,
      requireAccount: false,
    );
    try {
      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(
        MaterialApp(
          home: DiscoveryPage(controller: controller, artist: 'Fixture Artist'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Популярные песни'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('First popular song')).dy,
        lessThan(tester.getTopLeft(find.text('Second popular song')).dy),
      );
      expect(catalog.suppliedId, isNull);
      await tester.scrollUntilVisible(
        find.text('Fixture Album'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Fixture Album'));
      await tester.pumpAndSettle();
      expect(find.text('Треки альбома'), findsOneWidget);
      expect(find.text('Album first song'), findsOneWidget);
      expect(
        find.text('Полные версии ищутся в каталоге при воспроизведении'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      top.dispose();
      metadata.dispose();
      catalog.dispose();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    }
  });

  testWidgets(
    'unavailable top uses a labelled fallback without passing Apple IDs to Hitmox',
    (tester) async {
      final top = FixtureTop(available: false);
      final metadata = FixtureMetadata();
      final catalog = FixtureCatalog();
      final controller = MusicController(
        LibraryStore(Directory('/unused')),
        NoPlayback(),
        artistTop: top,
        metadata: metadata,
        catalog: catalog,
        requireAccount: false,
      );
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: DiscoveryPage(
              controller: controller,
              artist: 'Fixture Artist',
              artistId: 'itunes:123',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Песни исполнителя'), findsOneWidget);
        expect(find.text('Популярные песни'), findsNothing);
        expect(catalog.suppliedId, '');
        expect(find.text('Native catalog song'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        top.dispose();
        metadata.dispose();
        catalog.dispose();
      }
    },
  );
}
