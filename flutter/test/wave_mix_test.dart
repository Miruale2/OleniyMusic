import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/wave_mix.dart';
import 'package:oleniy_music/services/wave_discovery.dart';
import 'package:oleniy_music/services/public_catalog.dart';

Track song(String id, String artist, {bool liked = false, String? title}) =>
    Track(
      id: id,
      artist: artist,
      title: title ?? id,
      source: 'fixture',
      liked: liked,
    );
Track card(String id, String title) => Track(
  id: 'yandex:$id',
  artist: 'A',
  kind: 'discovery',
  title: title,
  source: '',
  remoteId: id,
);

class Catalog extends PublicCatalog {
  @override
  Future<CatalogPage> search({String query = '', int offset = 0}) async =>
      CatalogPage(
        tracks: [
          card('1', 'old'),
          card('2', 'new'),
          card('3', 'New (Remastered)'),
          song('bad', 'A'),
        ],
      );
  @override
  Future<List<Track>> youtube(String query) async =>
      throw const CatalogException('offline');
}

void main() {
  test('modes shape ten slots even after server ranking', () {
    final library = [
      for (var i = 0; i < 20; i++) ...[
        song('like$i', 'A$i', liked: true),
        song('related$i', 'A$i'),
        song('unheard$i', 'B$i'),
        song('rare$i', 'C$i'),
      ],
    ];
    for (final mode in WaveMode.values) {
      final mix = WaveMix(
        library,
        {
          for (var i = 0; i < 20; i++) 'rare$i': 12,
          for (var i = 0; i < 20; i++) 'like$i': 90,
        },
        [],
        {},
        mode,
        random: Random(4),
      );
      final result = mix.sequence(
        mix.shortlist(library, {}, {}, null).reversed.toList(),
        10,
      );
      expect(
        result.map(
          (t) => [
            'like',
            'related',
            'unheard',
            'rare',
          ].indexWhere((prefix) => t.id.startsWith(prefix)),
        ),
        mode.pattern,
      );
    }
  });
  test('avoid recent songs, quick skips and consecutive artists', () {
    final songs = [
      song('a', 'X', liked: true),
      song('b', 'Y'),
      song('c', 'Z'),
      song('d', 'W'),
    ];
    final mix = WaveMix(
      songs,
      {},
      ['a'],
      {'b': 1},
      WaveMode.familiar,
      random: Random(1),
    );
    expect(
      mix.sequence(songs, 4, previous: [song('e', 'Z')]).map((t) => t.id),
      ['d', 'c', 'b', 'a'],
    );
  });
  test('preserve exclusions across alternate IDs, seeds and bans', () {
    final songs = [
      song('a', 'X'),
      song('b', 'X', title: 'A (Remastered)'),
      song('c', 'Y'),
      song('d', 'X'),
    ];
    final mix = WaveMix(songs, {}, [], {}, WaveMode.balanced);
    expect(mix.shortlist(songs, {'a'}, {'y'}, null), [songs.last]);
    expect(mix.shortlist(songs, {}, {}, songs.first), [songs.last]);
  });
  test('large library keeps unheard songs in the candidate pool', () {
    final songs = [
      for (var i = 0; i < 1000; i++) song('a$i', 'X', liked: true),
      song('new', 'Y'),
    ];
    final mix = WaveMix(songs, {}, [], {}, WaveMode.fresh);
    final pool = mix.shortlist(songs, {}, {}, null);
    expect(pool.length, 100);
    expect(mix.sequence(pool, 10).first, songs.last);
  });
  test(
    'catalog cards exclude existing, duplicate and invalid entries when one service fails',
    () async {
      final api = Catalog();
      addTearDown(api.dispose);
      final results = await WaveDiscovery(
        api,
      ).find([song('old', 'A')], {}, [], {});
      expect(results.map((t) => t.id), ['yandex:2']);
      expect(results.single.providerLink, isNotNull);
    },
  );
}
