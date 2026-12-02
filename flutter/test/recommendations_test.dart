import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/artist_top.dart';
import 'package:oleniy_music/services/recommendations.dart';

Track local(
  String id,
  String artist, {
  String? title,
  bool liked = false,
  String kind = 'local',
}) => Track(
  id: id,
  title: title ?? 'Saved $id',
  artist: artist,
  liked: liked,
  source: 'file:///$id.mp3',
  kind: kind,
);
Map<String, dynamic> artist(Object? id, String name) => {
  'id': id,
  'name': name,
  'type': 'artist',
  'tracklist': 'https://evil.test/private',
};
Map<String, dynamic> song(
  Object? id,
  Object? artistId,
  String name, {
  String? title,
  int rank = 0,
}) => {
  'id': id,
  'title': title ?? 'Song $id',
  'type': 'track',
  'artist': {'id': artistId, 'name': name},
  'duration': 180,
  'rank': rank,
  'preview': 'https://evil.test/preview.mp3',
  'album': {
    'id': '../bad',
    'title': 'Album',
    'cover_xl': 'https://evil.test/art.jpg',
  },
};
http.Response jsonRows(List<Object?> rows) => http.Response(
  jsonEncode({'data': rows, 'next': 'https://evil.test/next'}),
  200,
  headers: {'content-type': 'application/json'},
);

class StreamClient extends http.BaseClient {
  final Future<http.StreamedResponse> Function(http.BaseRequest) handler;
  bool closed = false;
  StreamClient(this.handler);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      handler(request);
  @override
  void close() {
    closed = true;
  }
}

class InjectedTop extends ArtistTop {
  final bool fail;
  final List<Track>? tracks;
  final calls = <String>[];
  bool disposed = false;
  InjectedTop({this.fail = false, this.tracks});
  @override
  Future<List<Track>> songs(String artist) async {
    calls.add(artist);
    if (fail) throw const ArtistTopException('offline');
    return tracks ??
        [
          Track(
            id: 'deezer:77',
            title: 'Injected',
            artist: artist,
            source: 'https://evil.test/preview.mp3',
          ),
          Track(id: 'deezer:../bad', title: 'Bad', artist: artist, source: ''),
        ];
  }

  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }
}

void main() {
  test('artistKey normalizes names without splitting composite credits', () {
    expect(Recommendations.artistKey('  ЁЛКА.!  '), 'елка');
    expect(Recommendations.artistKey('A & B feat. C'), 'a b feat c');
    expect(Recommendations.artistKey('A & B'), isNot('a'));
    expect(Recommendations.artistKey('  '), isEmpty);
  });

  test('excluded likes do not supply roots or local fallback', () async {
    final searches = <String>[];
    final service = Recommendations(
      client: MockClient((r) async {
        expect(r.url.path, '/search/artist');
        searches.add(r.url.queryParameters['q']!);
        return jsonRows([]);
      }),
    );
    addTearDown(service.dispose);
    final allowed = local('allowed', 'Allowed');
    final library = [
      local('liked', 'Ёлка', liked: true),
      local('alternate-provider', 'ЕЛКА.'),
      allowed,
    ];
    expect(
      await service.wave(
        library: library,
        listened: {'liked': 3600},
        history: ['liked'],
        excludedArtists: {Recommendations.artistKey('ёлка')},
      ),
      [allowed],
    );
    expect(searches, ['Allowed']);
    searches.clear();
    expect(
      await service.wave(
        library: library.take(2).toList(),
        listened: {},
        excludedArtists: {' Ёлка! '},
      ),
      isEmpty,
    );
    expect(searches, isEmpty);
    // Bans belong to the caller's current wave, never the service cache.
    expect(
      (await service.wave(library: library, listened: {})).map((t) => t.id),
      contains('liked'),
    );
  });

  test('banned seed with no eligible roots still discovers related', () async {
    final paths = <String>[];
    final top = InjectedTop();
    addTearDown(top.dispose);
    final service = Recommendations(
      artistTop: top,
      client: MockClient((r) async {
        paths.add(r.url.path);
        switch (r.url.path) {
          case '/search/artist':
            return jsonRows([artist(42, 'Ёлка')]);
          case '/artist/42/related':
            return jsonRows([artist(43, 'Neighbor'), artist(44, 'Banned')]);
          case '/artist/43/top':
            return jsonRows([
              song(1, 43, 'Neighbor'),
              song(2, 42, 'ЕЛКА.')..['contributors'] = [artist(43, 'Neighbor')],
            ]);
          default:
            fail('Unexpected URL ${r.url}');
        }
      }),
    );
    addTearDown(service.dispose);
    final tracks = await service.wave(
      library: [local('liked', 'ёлка', liked: true)],
      listened: {},
      seed: local('seed', 'Ёлка'),
      excludedArtists: {'елка', 'banned'},
    );
    expect(tracks.map((t) => t.id), ['deezer:1']);
    expect(paths.toSet(), {
      '/search/artist',
      '/artist/42/related',
      '/artist/43/top',
    });
    expect(top.calls, isEmpty);
    expect(
      await service.wave(
        library: [local('unrelated', 'Other', liked: true)],
        listened: {},
        seed: local('seed', 'Ёлка'),
        excludedArtists: {'елка', 'banned', 'neighbor'},
        exploration: 5,
      ),
      isEmpty,
    );
    expect(paths.where((path) => path.endsWith('/top')), ['/artist/43/top']);
    expect(top.calls, isEmpty);
  });

  test(
    'offline bans survive recycling and never broaden seeded fallback',
    () async {
      final service = Recommendations(
        client: MockClient((r) async => throw http.ClientException('offline')),
      );
      addTearDown(service.dispose);
      final allowed = local('allowed', 'Allowed');
      final library = [local('liked', 'Banned', liked: true), allowed];
      for (final excludedTracks in <Set<String>>[
        {'allowed'},
        {},
      ]) {
        final wave = await service.wave(
          library: library,
          listened: {},
          exclude: excludedTracks,
          excludedArtists: {'BANNED!'},
        );
        expect(wave, excludedTracks.isEmpty ? [allowed] : isEmpty);
        expect(
          await service.wave(
            library: library,
            listened: {},
            seed: local('seed', 'Banned'),
            exclude: excludedTracks,
            excludedArtists: {'banned'},
          ),
          isEmpty,
        );
      }
    },
  );

  test(
    'exact artist bans preserve composite names and similar artists',
    () async {
      final service = Recommendations(
        client: MockClient((r) async => jsonRows([])),
      );
      addTearDown(service.dispose);
      final composite = local('composite', 'A & B');
      final similar = local('similar', 'AB');
      expect(
        (await service.wave(
          library: [local('a', 'A'), composite, similar],
          listened: {},
          excludedArtists: {'a'},
        )).toSet(),
        {composite, similar},
      );
      expect(
        await service.wave(
          library: [composite, similar],
          listened: {},
          excludedArtists: {'a & b'},
        ),
        [similar],
      );
    },
  );

  test(
    'online bans cover primary credits and known contributors across providers',
    () async {
      final paths = <String>[];
      final service = Recommendations(
        client: MockClient((r) async {
          paths.add(r.url.path);
          switch (r.url.path) {
            case '/search/artist':
              return jsonRows([artist(42, 'Name')]);
            case '/artist/42/related':
              return jsonRows([artist(43, 'Neighbor'), artist(44, 'Ёлка')]);
            case '/artist/42/top':
              return jsonRows([
                song(1, 42, 'Name'),
                song(2, 99, 'ЕЛКА!')..['contributors'] = [artist(42, 'Name')],
                song(3, 42, 'Name')..['contributors'] = [artist(99, 'ёлка')],
              ]);
            case '/artist/43/top':
              return jsonRows([
                song(4, 43, 'Neighbor'),
                song(5, 43, 'Neighbor')
                  ..['contributors'] = [artist(99, 'ЕЛКА.')],
                // Unknown membership is not inferred by splitting this credit.
                song(6, 100, 'Ёлка & Guest')
                  ..['contributors'] = [artist(43, 'Neighbor')],
              ]);
            default:
              fail('Unexpected URL ${r.url}');
          }
        }),
      );
      addTearDown(service.dispose);
      final relatedLocal = local('related', 'Neighbor');
      final tracks = await service.wave(
        library: [
          local('hitmox:7', 'Ёлка', liked: true),
          local('itunes:9', 'ЕЛКА!'),
          relatedLocal,
          local('unrelated', 'Other', liked: true),
        ],
        listened: {},
        seed: local('seed', 'Name'),
        excludedArtists: {'елка'},
      );
      expect(tracks.map((t) => t.id).toSet(), {
        'related',
        'deezer:1',
        'deezer:4',
        'deezer:6',
      });
      expect(paths, isNot(contains('/artist/44/top')));
    },
  );

  test('injected top also filters banned track artists', () async {
    final top = InjectedTop(
      tracks: [local('deezer:1', 'BANNED!'), local('deezer:2', 'Name')],
    );
    addTearDown(top.dispose);
    final service = Recommendations(
      artistTop: top,
      client: MockClient((r) async => jsonRows([])),
    );
    addTearDown(service.dispose);
    expect(
      (await service.wave(
        library: [],
        listened: {},
        seed: local('seed', 'Name'),
        excludedArtists: {'banned'},
      )).map((t) => t.id),
      ['deezer:2'],
    );
  });

  test('artist bans are snapshotted before awaiting discovery', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    final service = Recommendations(
      client: MockClient((r) async {
        if (!started.isCompleted) started.complete();
        await release.future;
        if (r.url.path == '/search/artist') {
          return jsonRows([artist(42, 'Name')]);
        }
        if (r.url.path.endsWith('/related')) return jsonRows([]);
        return jsonRows([
          song(1, 42, 'Name'),
          song(2, 43, 'Banned')..['contributors'] = [artist(42, 'Name')],
        ]);
      }),
    );
    addTearDown(service.dispose);
    final bans = {'banned'};
    final wave = service.wave(
      library: [],
      listened: {},
      seed: local('seed', 'Name'),
      excludedArtists: bans,
    );
    await started.future;
    bans
      ..clear()
      ..add('name');
    release.complete();
    expect((await wave).map((t) => t.id), ['deezer:1']);
  });

  test(
    'exploration rotates bounded windows through cached related artists',
    () async {
      final requests = <Uri>[];
      final service = Recommendations(
        client: MockClient((r) async {
          requests.add(r.url);
          if (r.url.path == '/search/artist') {
            return jsonRows([artist(42, 'Name')]);
          }
          if (r.url.path.endsWith('/related')) {
            expect(r.url.queryParameters, {'limit': '10'});
            return jsonRows(
              List.generate(10, (i) => artist(100 + i, 'Related $i')),
            );
          }
          expect(r.url.queryParameters, {'limit': '25'});
          final id = int.parse(r.url.pathSegments[1]);
          return jsonRows([
            song(id, id, id == 42 ? 'Name' : 'Related ${id - 100}'),
          ]);
        }),
      );
      addTearDown(service.dispose);
      final excludedTracks = <String>{};
      final all = <String>{};
      for (var exploration = 0; exploration < 4; exploration++) {
        final wave = await service.wave(
          library: [],
          listened: {},
          seed: local('seed', 'Name'),
          exclude: excludedTracks,
          exploration: exploration,
        );
        final expected = {
          if (exploration == 0) 'deezer:42',
          for (var i = exploration * 3; i < exploration * 3 + 3 && i < 10; i++)
            'deezer:${100 + i}',
        };
        expect(wave.map((t) => t.id).toSet(), expected);
        excludedTracks.addAll(expected);
        all.addAll(expected);
      }
      expect(all.length, 11);
      expect(requests.where((r) => r.path == '/search/artist').length, 1);
      expect(requests.where((r) => r.path.endsWith('/related')).length, 1);
      expect(requests.where((r) => r.path.endsWith('/top')).length, 11);
      expect(
        await service.wave(
          library: [],
          listened: {},
          seed: local('seed', 'Name'),
          exclude: excludedTracks,
          exploration: 4,
        ),
        isEmpty,
      );
      // An explicit initial exploration value returns the same initial window.
      expect(
        (await service.wave(
          library: [],
          listened: {},
          seed: local('seed', 'Name'),
          exploration: 0,
        )).map((t) => t.id).toSet(),
        {'deezer:42', 'deezer:100', 'deezer:101', 'deezer:102'},
      );
    },
  );

  test('exploration skips banned neighbors before selecting three', () async {
    final topIds = <int>[];
    final service = Recommendations(
      client: MockClient((r) async {
        if (r.url.path == '/search/artist') {
          return jsonRows([artist(42, 'Name')]);
        }
        if (r.url.path.endsWith('/related')) {
          return jsonRows(
            List.generate(10, (i) => artist(100 + i, 'Related $i')),
          );
        }
        final id = int.parse(r.url.pathSegments[1]);
        topIds.add(id);
        return jsonRows([song(id, id, 'Related ${id - 100}')]);
      }),
    );
    addTearDown(service.dispose);
    final banned = {'name', 'related 0', 'related 4'};
    for (final exploration in [0, 1, 2]) {
      topIds.clear();
      final tracks = await service.wave(
        library: [],
        listened: {},
        seed: local('seed', 'Name'),
        excludedArtists: banned,
        exploration: exploration,
      );
      expect(tracks, hasLength(3));
      expect(
        tracks.any((t) => banned.contains(Recommendations.artistKey(t.artist))),
        false,
      );
      expect(topIds.length, lessThanOrEqualTo(3));
      if (exploration == 0) expect(topIds.toSet(), {101, 102, 103});
      if (exploration == 1) expect(topIds.toSet(), {105, 106, 107});
      if (exploration == 2) {
        expect(topIds.toSet(), {108, 109}); // 101 is cached.
      }
    }
  });

  test('negative exploration is rejected without requests', () async {
    var calls = 0;
    final service = Recommendations(
      client: MockClient((r) async {
        calls++;
        return jsonRows([]);
      }),
    );
    addTearDown(service.dispose);
    await expectLater(
      service.wave(
        library: [local('a', 'Name')],
        listened: {},
        exploration: -1,
      ),
      throwsArgumentError,
    );
    expect(calls, 0);
  });

  test(
    'empty, demo and unknown artists return control to parent without requests',
    () async {
      var calls = 0;
      final service = Recommendations(
        client: MockClient((r) async {
          calls++;
          return jsonRows([]);
        }),
      );
      addTearDown(service.dispose);
      for (final library in <List<Track>>[
        [],
        [local('demo', 'Demo', kind: 'demo')],
        [local('unknown', 'Unknown Artist')],
        [local('blank', '  ')],
      ]) {
        expect(
          await service.wave(
            library: library,
            listened: {'foreign': 999999},
            history: ['foreign'],
          ),
          isEmpty,
        );
      }
      expect(
        await service.wave(
          library: [local('a', 'Name')],
          listened: {},
          limit: 0,
        ),
        isEmpty,
      );
      expect(calls, 0);
    },
  );

  test(
    'seed uses exact artist, related then top, strips previews and provider identities',
    () async {
      final requests = <http.Request>[];
      final service = Recommendations(
        client: MockClient((r) async {
          requests.add(r);
          switch (r.url.path) {
            case '/search/artist':
              expect(r.url.queryParameters['q'], 'Ёлка');
              return jsonRows([artist(1, 'Ёлка Band'), artist(42, 'ЕЛКА.')]);
            case '/artist/42/related':
              return jsonRows([artist(43, 'Neighbor')]);
            case '/artist/42/top':
              return jsonRows([
                song(1, 42, 'Елка', title: 'Seed'),
                song(2, 42, 'ЕЛКА'),
                song(3, 42, 'ЕЛКА'),
              ]);
            case '/artist/43/top':
              return jsonRows([
                song(4, 43, 'Neighbor'),
                song(5, 43, 'Neighbor'),
              ]);
            default:
              fail('Unexpected URL ${r.url}');
          }
        }),
      );
      addTearDown(service.dispose);
      final seed = local('seed', 'Ёлка', title: 'Seed');
      final tracks = await service.wave(
        library: [local('unrelated', 'Other')],
        listened: {},
        seed: seed,
      );
      expect(tracks.map((t) => t.id), [
        'deezer:2',
        'deezer:3',
        'deezer:4',
        'deezer:5',
      ]);
      for (final track in tracks) {
        expect(track.source, isEmpty);
        expect(track.kind, 'discovery');
        expect(track.artistId, isEmpty);
        expect(track.albumId, isEmpty);
        expect(track.remoteId, isEmpty);
        expect(track.artwork, isNull);
        expect(track.durationMs, 180000);
      }
      for (final request in requests) {
        expect(request.url.host, 'api.deezer.com');
        expect(request.url.scheme, 'https');
        expect(request.followRedirects, false);
        expect(
          request.headers.keys.map((s) => s.toLowerCase()),
          isNot(contains('authorization')),
        );
        expect(
          request.headers.keys.map((s) => s.toLowerCase()),
          isNot(contains('cookie')),
        );
        expect(request.url.queryParameters['q'] ?? 'nonempty', isNotEmpty);
      }
      expect(() => tracks.clear(), throwsUnsupportedError);
    },
  );

  test(
    'related rows and ids are validated; no JSON URL or pagination is followed',
    () async {
      final paths = <String>[];
      final service = Recommendations(
        client: MockClient((r) async {
          paths.add(r.url.path);
          if (r.url.path == '/search/artist') {
            return jsonRows([artist(42, 'Name')]);
          }
          if (r.url.path == '/artist/42/related') {
            return jsonRows([
              null,
              [],
              {},
              artist('../99', 'Bad'),
              artist('1?token=x', 'Bad'),
              artist(0, 'Zero'),
              artist(1.5, 'Float'),
              artist('01', 'Leading'),
              artist('999999999999999999999', 'Too long'),
              artist(43, 'Related'),
              artist(44, 'Should be truncated'),
            ]);
          }
          if (r.url.path == '/artist/42/top') {
            return jsonRows([
              song(1, 42, 'Name'),
              song('../2', 42, 'Name'),
              song(0, 42, 'Name'),
              song(1.5, 42, 'Name'),
              song(2, 99, 'Foreign'),
              song(3, 42, 'Forged name'),
              song(4, '../42', 'Name'),
              song(5, 42, 'Name', title: ''),
              {'type': 'album', 'id': 6},
            ]);
          }
          if (r.url.path == '/artist/43/top') {
            return jsonRows([song(7, 43, 'Related')]);
          }
          fail('Unexpected path ${r.url.path}');
        }),
      );
      addTearDown(service.dispose);
      final tracks = await service.wave(
        library: [],
        listened: {},
        seed: local('seed', 'Name'),
      );
      expect(tracks.map((t) => t.id), ['deezer:1', 'deezer:7']);
      expect(paths.toSet(), {
        '/search/artist',
        '/artist/42/related',
        '/artist/42/top',
        '/artist/43/top',
      });
    },
  );

  test(
    'no exact search match means no related/top substitution or global chart',
    () async {
      var calls = 0;
      final saved = local('s', 'Name');
      final service = Recommendations(
        client: MockClient((r) async {
          calls++;
          expect(r.url.path, '/search/artist');
          return jsonRows([artist(42, 'Name Band'), artist('../42', 'Name')]);
        }),
      );
      addTearDown(service.dispose);
      expect(await service.wave(library: [saved], listened: {}), [saved]);
      expect(await service.wave(library: [saved], listened: {}), [saved]);
      expect(calls, 1); // Negative cache, no repeated miss.
    },
  );

  test(
    'library ranking combines likes, seconds and newest-last recency, ignoring foreign ids',
    () async {
      final service = Recommendations(
        client: MockClient((r) async => throw http.ClientException('offline')),
      );
      addTearDown(service.dispose);
      final library = [
        local('plain', 'Plain'),
        local('old', 'Old'),
        local('recent', 'Recent'),
        local('seconds', 'Seconds'),
        local('liked', 'Liked', liked: true),
        local('both', 'Both', liked: true),
      ];
      final tracks = await service.wave(
        library: library,
        listened: {
          'seconds': 3600,
          'both': 999999999,
          'plain': -20,
          'foreign': 9999999,
        },
        history: ['old', ...List.filled(30, 'foreign'), 'recent'],
      );
      expect(tracks.map((t) => t.id), [
        'both',
        'liked',
        'seconds',
        'recent',
        'old',
        'plain',
      ]);
      expect(tracks, containsAll(library));
    },
  );

  test(
    'artist affinity selects strongest three roots, not arbitrary library order',
    () async {
      final searched = <String>[];
      final service = Recommendations(
        client: MockClient((r) async {
          searched.add(r.url.queryParameters['q']!);
          return jsonRows([]);
        }),
      );
      addTearDown(service.dispose);
      await service.wave(
        library: [
          local('plain', 'Plain'),
          local('recent', 'Recent'),
          local('heard', 'Heard'),
          local('fav', 'Fav', liked: true),
        ],
        listened: {'heard': 1800},
        history: ['recent'],
      );
      expect(searched, ['Fav', 'Recent', 'Heard']);
    },
  );

  test(
    'dedup normalized recordings across providers, exclude aliases, preserve live/remix',
    () async {
      final saved = local('local-song', 'NAME', title: 'Song');
      final seed = local('seed', 'Name', title: 'Current');
      final service = Recommendations(
        client: MockClient((r) async {
          if (r.url.path == '/search/artist') {
            return jsonRows([artist(42, 'Name')]);
          }
          if (r.url.path.endsWith('/related')) return jsonRows([]);
          return jsonRows([
            song(1, 42, 'Name', title: 'Song (2011 Remastered)'),
            song(2, 42, 'Name', title: 'SONG'),
            song(3, 42, 'Name', title: 'Current - 2009 Remaster'),
            song(4, 42, 'Name', title: 'Blocked!'),
            song(5, 42, 'Name', title: 'blocked'),
            song(6, 42, 'Name', title: 'Song (Live)'),
            song(7, 42, 'Name', title: 'Song (Remix)'),
          ]);
        }),
      );
      addTearDown(service.dispose);
      final tracks = await service.wave(
        library: [saved],
        listened: {},
        seed: seed,
        exclude: {'deezer:4'},
      );
      expect(tracks.map((t) => t.id), ['local-song', 'deezer:6', 'deezer:7']);
      expect(tracks.first, same(saved));
      final withoutSaved = await service.wave(
        library: [saved],
        listened: {},
        seed: seed,
        exclude: {'local-song', 'deezer:4'},
      );
      expect(withoutSaved.map((t) => t.id), ['deezer:6', 'deezer:7']);
      // Excluded discovery ids are absent from the library and can occur
      // after their alternates: exclusion must be independent of row order.
      final excludedAfterAlternate = await service.wave(
        library: [],
        listened: {},
        seed: seed,
        exclude: {'deezer:2', 'deezer:4'},
      );
      expect(excludedAfterAlternate.map((t) => t.id), ['deezer:6', 'deezer:7']);
    },
  );

  test(
    'top endpoint order wins over numeric rank and artist runs are bounded',
    () async {
      final service = Recommendations(
        client: MockClient((r) async {
          if (r.url.path == '/search/artist') {
            return jsonRows([artist(42, 'Name')]);
          }
          if (r.url.path.endsWith('/related')) {
            return jsonRows([artist(43, 'Other')]);
          }
          final id = r.url.path.contains('/42/') ? 42 : 43;
          return jsonRows(
            List.generate(
              9,
              (i) => song(
                id * 100 + i,
                id,
                id == 42 ? 'Name' : 'Other',
                rank: i * 10000,
              ),
            ),
          );
        }),
      );
      addTearDown(service.dispose);
      final tracks = await service.wave(
        library: [],
        listened: {},
        seed: local('seed', 'Name'),
        limit: 12,
      );
      expect(tracks.length, 12);
      expect(tracks.take(3).map((t) => t.id), [
        'deezer:4200',
        'deezer:4201',
        'deezer:4300',
      ]);
      expect(
        tracks.where((t) => t.artist == 'Name').map((t) => t.id),
        orderedEquals([
          'deezer:4200',
          'deezer:4201',
          'deezer:4202',
          'deezer:4203',
          'deezer:4204',
          'deezer:4205',
          'deezer:4206',
          'deezer:4207',
        ]),
      );
      for (var i = 3; i < tracks.length; i++) {
        expect(
          tracks.sublist(i - 3, i + 1).map((t) => t.artist).toSet().length,
          greaterThan(1),
        );
      }
    },
  );

  test(
    'positive cache and simultaneous waves coalesce fixed URL requests',
    () async {
      final counts = <Uri, int>{};
      final service = Recommendations(
        client: MockClient((r) async {
          counts.update(r.url, (n) => n + 1, ifAbsent: () => 1);
          await Future<void>.delayed(const Duration(milliseconds: 3));
          if (r.url.path == '/search/artist') {
            return jsonRows([artist(42, 'Name')]);
          }
          if (r.url.path.endsWith('/related')) {
            return jsonRows([artist(43, 'Other')]);
          }
          return jsonRows([song(1, 42, 'Name')]);
        }),
      );
      addTearDown(service.dispose);
      final library = [local('saved', 'Name')];
      final waves = await Future.wait(
        List.generate(6, (_) => service.wave(library: library, listened: {})),
      );
      expect(
        waves.map((w) => w.map((t) => t.id).toList()),
        everyElement(waves.first.map((t) => t.id).toList()),
      );
      await service.wave(library: library, listened: {});
      expect(counts.values, everyElement(1));
      expect(counts.length, 4);
    },
  );

  test(
    'at most three simultaneous requests, including body consumption',
    () async {
      var active = 0;
      var maximum = 0;
      final client = StreamClient((r) async {
        active++;
        if (active > maximum) maximum = active;
        final q = r.url.queryParameters['q'];
        final id = q == 'A'
            ? 1
            : q == 'B'
            ? 2
            : 3;
        final response = jsonRows(
          r.url.path == '/search/artist'
              ? [artist(id, q!)]
              : r.url.path.endsWith('/related')
              ? [
                  artist(10, 'Related'),
                  artist(11, 'Another'),
                  artist(12, 'Third'),
                ]
              : [],
        );
        Stream<List<int>> body() async* {
          try {
            await Future<void>.delayed(const Duration(milliseconds: 5));
            yield response.bodyBytes;
          } finally {
            active--;
          }
        }

        return http.StreamedResponse(body(), 200);
      });
      final service = Recommendations(client: client);
      addTearDown(service.dispose);
      await Future.wait(
        List.generate(
          3,
          (_) => service.wave(
            library: [local('a', 'A'), local('b', 'B'), local('c', 'C')],
            listened: {},
            exploration: 1,
          ),
        ),
      );
      expect(maximum, 3);
      expect(active, 0);
    },
  );

  test(
    'offline/HTTP/malformed responses retain personal library minus current/duplicates',
    () async {
      final saved = local('saved', 'Artist', title: 'Song');
      final current = local('current', 'Artist', title: 'Current');
      for (final mode in [
        'offline',
        'redirect',
        '429',
        '500',
        'invalid',
        'error',
        'truncated',
      ]) {
        final service = Recommendations(
          client: MockClient((r) async {
            if (mode == 'offline') throw http.ClientException('offline');
            if (mode == 'redirect') {
              return http.Response(
                '',
                302,
                headers: {'location': 'https://evil.test'},
              );
            }
            if (mode == '429' || mode == '500') {
              return http.Response('', int.parse(mode));
            }
            if (mode == 'error') {
              return http.Response('{"data":[],"error":{"code":4}}', 200);
            }
            return http.Response(mode == 'invalid' ? '[]' : '{"data":[', 200);
          }),
        );
        final tracks = await service.wave(
          library: [
            saved,
            local('alias', 'ARTIST', title: 'Song - Remastered'),
            current,
            local('exclude', 'X'),
            local('unrelated', 'Unrelated', liked: true),
          ],
          listened: {},
          seed: current,
          exclude: {'exclude'},
        );
        expect(tracks, [saved], reason: mode);
        service.dispose();
      }
    },
  );

  test(
    'offline seed fallback omits unrelated library and may be empty',
    () async {
      final service = Recommendations(
        client: MockClient((r) async => throw http.ClientException('offline')),
      );
      addTearDown(service.dispose);
      final seed = local('seed', 'Ёлка', title: 'Current');
      final relatedByNameOnly = local('unrelated', 'Other', liked: true);
      final sameArtist = local('same', 'ЕЛКА.');
      final tracks = await service.wave(
        library: [relatedByNameOnly, sameArtist, seed],
        listened: {'unrelated': 3600},
        history: ['unrelated'],
        seed: seed,
      );
      expect(tracks, [sameArtist]);
      expect(
        await service.wave(
          library: [relatedByNameOnly, seed],
          listened: {},
          seed: seed,
        ),
        isEmpty,
      );
    },
  );

  test(
    'confirmed related artist remains eligible when top endpoints fail',
    () async {
      final service = Recommendations(
        client: MockClient((r) async {
          if (r.url.path == '/search/artist') {
            return jsonRows([artist(42, 'Name')]);
          }
          if (r.url.path == '/artist/42/related') {
            return jsonRows([artist(43, 'Neighbor')]);
          }
          if (r.url.path.endsWith('/top')) {
            throw http.ClientException('top unavailable');
          }
          fail('Unexpected URL ${r.url}');
        }),
      );
      addTearDown(service.dispose);
      final same = local('same', 'Name');
      final related = local('related', 'Neighbor');
      expect(
        await service.wave(
          library: [same, related, local('unrelated', 'Other', liked: true)],
          listened: {},
          seed: local('seed', 'Name'),
        ),
        [same, related],
      );
    },
  );

  test(
    '2 MiB limit rejects declared and streamed oversize and cancels bodies',
    () async {
      for (final declared in [true, false]) {
        var cancelled = false;
        final controller = StreamController<List<int>>(
          onCancel: () {
            cancelled = true;
          },
        );
        final service = Recommendations(
          client: StreamClient((r) async {
            if (!declared) {
              controller.add(List.filled(2 * 1024 * 1024, 32));
              controller.add([32]);
            }
            return http.StreamedResponse(
              controller.stream,
              200,
              contentLength: declared ? 2 * 1024 * 1024 + 1 : null,
            );
          }),
        );
        final saved = local('saved', 'Name');
        expect(await service.wave(library: [saved], listened: {}), [saved]);
        expect(cancelled, true);
        service.dispose();
        unawaited(controller.close());
      }
    },
  );

  test(
    'top truncation bounds metadata processing even if server ignores limit',
    () async {
      final service = Recommendations(
        client: MockClient((r) async {
          if (r.url.path == '/search/artist') {
            return jsonRows([artist(42, 'Name')]);
          }
          if (r.url.path.endsWith('/related')) return jsonRows([]);
          return jsonRows([...List.filled(25, null), song(26, 42, 'Name')]);
        }),
      );
      addTearDown(service.dispose);
      expect(
        await service.wave(library: [], listened: {}, seed: local('s', 'Name')),
        isEmpty,
      );
    },
  );

  test(
    'injected artist top is metadata only and remains caller owned',
    () async {
      for (final fail in [false, true]) {
        final top = InjectedTop(fail: fail);
        final client = StreamClient(
          (r) async => http.StreamedResponse(
            Stream.value(utf8.encode('{"data":[]}')),
            200,
          ),
        );
        final service = Recommendations(artistTop: top, client: client);
        final tracks = await service.wave(
          library: [],
          listened: {},
          seed: local('s', 'Name'),
        );
        if (fail) {
          expect(tracks, isEmpty);
        } else {
          expect(tracks.single.id, 'deezer:77');
          expect(tracks.single.source, isEmpty);
          expect(tracks.single.kind, 'discovery');
        }
        service.dispose();
        service.dispose();
        expect(client.closed, false);
        expect(top.disposed, false);
        top.dispose();
      }
    },
  );

  test(
    'dispose cancels stalled body and rejects pending and subsequent waves',
    () async {
      final started = Completer<void>();
      var cancelled = false;
      final body = StreamController<List<int>>(
        onCancel: () {
          cancelled = true;
        },
      );
      final client = StreamClient((r) async {
        if (!started.isCompleted) started.complete();
        return http.StreamedResponse(body.stream, 200);
      });
      final service = Recommendations(client: client);
      final wave = service.wave(library: [local('a', 'Name')], listened: {});
      final expectation = expectLater(wave, throwsStateError);
      await started.future;
      await Future<void>.delayed(Duration.zero);
      service.dispose();
      await expectation;
      await Future<void>.delayed(Duration.zero);
      expect(cancelled, true);
      expect(client.closed, false);
      await expectLater(
        service.wave(library: [], listened: {}),
        throwsStateError,
      );
      unawaited(body.close());
    },
  );

  test(
    'dispose aborts header waits and drains queued requests without new sends',
    () async {
      var calls = 0;
      final started = Completer<void>();
      final client = StreamClient((r) async {
        calls++;
        if (calls == 3) started.complete();
        return Completer<http.StreamedResponse>().future;
      });
      final service = Recommendations(client: client);
      final waves = List.generate(
        7,
        (i) => service.wave(library: [local('$i', 'Artist $i')], listened: {}),
      );
      final expectations = waves
          .map((wave) => expectLater(wave, throwsStateError))
          .toList();
      await started.future;
      service.dispose();
      await Future.wait(expectations);
      await Future<void>.delayed(Duration.zero);
      expect(calls, 3);
    },
  );

  testWidgets('header timeout returns local fallback in bounded time', (
    tester,
  ) async {
    final client = StreamClient(
      (r) => Completer<http.StreamedResponse>().future,
    );
    final service = Recommendations(client: client);
    addTearDown(service.dispose);
    final saved = local('saved', 'Name');
    List<Track>? result;
    unawaited(
      service.wave(library: [saved], listened: {}).then((value) {
        result = value;
      }),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 9));
    expect(result, [saved]);
  });

  test(
    'tiny discovery budget returns ready library without awaiting held HTTP',
    () async {
      final held = Completer<http.StreamedResponse>();
      final requests = <String>[];
      final service = Recommendations(
        client: StreamClient((r) async {
          requests.add(r.url.path);
          if (r.url.path == '/search/artist') return held.future;
          final response = jsonRows(
            r.url.path.endsWith('/related') ? [] : [song(77, 42, 'Name')],
          );
          return http.StreamedResponse(Stream.value(response.bodyBytes), 200);
        }),
      );
      addTearDown(service.dispose);
      final saved = local('saved', 'Name');
      final result = await service
          .wave(
            library: [saved],
            listened: {},
            discoveryBudget: const Duration(milliseconds: 5),
          )
          .timeout(const Duration(milliseconds: 500));
      expect(result, [saved]);
      expect(requests, ['/search/artist']);

      // Background completion warms the cache without changing an old result.
      final response = jsonRows([artist(42, 'Name')]);
      held.complete(
        http.StreamedResponse(Stream.value(response.bodyBytes), 200),
      );
      expect(result, [saved]);
      final refill = await service.wave(library: [saved], listened: {});
      expect(refill.map((t) => t.id), ['saved', 'deezer:77']);
      expect(requests.where((path) => path == '/search/artist').length, 1);
    },
  );

  test('disposing after early return drops late discovery safely', () async {
    final held = Completer<http.StreamedResponse>();
    var calls = 0;
    var cancelled = false;
    final body = StreamController<List<int>>(
      onCancel: () {
        cancelled = true;
      },
    );
    final service = Recommendations(
      client: StreamClient((r) {
        calls++;
        return held.future;
      }),
    );
    final saved = local('saved', 'Name');
    final result = await service.wave(
      library: [saved],
      listened: {},
      discoveryBudget: Duration.zero,
    );
    expect(result, [saved]);
    service.dispose();
    held.complete(http.StreamedResponse(body.stream, 200));
    await Future<void>.delayed(Duration.zero);
    expect(cancelled, true);
    expect(calls, 1);
    expect(result, [saved]);
    unawaited(body.close());
  });

  test(
    'negative discovery budget is rejected before making requests',
    () async {
      var calls = 0;
      final service = Recommendations(
        client: MockClient((r) async {
          calls++;
          return jsonRows([]);
        }),
      );
      addTearDown(service.dispose);
      await expectLater(
        service.wave(
          library: [local('saved', 'Name')],
          listened: {},
          discoveryBudget: const Duration(milliseconds: -1),
        ),
        throwsArgumentError,
      );
      expect(calls, 0);
    },
  );
}
