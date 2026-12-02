import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/music_metadata.dart';

const cover = 'https://is1-ssl.mzstatic.com/image/100x100bb.jpg';
const track = Track(
  id: 'hitmox:42',
  title: 'Ничего святого',
  artist: 'KDRR',
  source: 'https://hitmox.net/42',
  artistId: '123',
  kind: 'hitmox',
  scope: 'account:listener',
  remoteId: '42',
  localPath: '/offline/song.mp3',
  liked: true,
  status: 'downloaded',
);
const album = Album(
  id: 'itunes:10',
  title: 'Всемынемного',
  artist: 'KDRR',
  artistId: 'itunes:20',
  artwork: cover,
);

Map<String, dynamic> song([Map<String, dynamic> overrides = const {}]) => {
  'wrapperType': 'track',
  'kind': 'song',
  'trackId': 30,
  'collectionId': 10,
  'artistId': 20,
  'trackName': track.title,
  'artistName': track.artist,
  'collectionName': album.title,
  'artworkUrl100': cover,
  'trackTimeMillis': 176352,
  'discNumber': 1,
  'trackNumber': 1,
  'previewUrl': 'https://audio-ssl.itunes.apple.com/preview.m4a',
  'trackViewUrl': 'https://music.apple.com/track/30',
  ...overrides,
};

Map<String, dynamic> collection([Map<String, dynamic> overrides = const {}]) =>
    {
      'wrapperType': 'collection',
      'collectionType': 'Album',
      'collectionId': 10,
      'artistId': 20,
      'collectionName': album.title,
      'artistName': album.artist,
      'artworkUrl100': cover,
      ...overrides,
    };

http.Response response(List<Object?> rows) => http.Response(
  jsonEncode({'resultCount': rows.length, 'results': rows}),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

MusicMetadata service(FutureOr<http.Response> Function(http.Request) handler) {
  final metadata = MusicMetadata(
    client: MockClient((request) async => handler(request)),
    requestInterval: Duration.zero,
  );
  addTearDown(metadata.dispose);
  return metadata;
}

void main() {
  group('sameRecording', () {
    test('normalizes punctuation, accents, Cyrillic and artist credits', () {
      expect(
        MusicMetadata.sameRecording(
          track.copyWith(title: '  Ёлка! ', artist: 'Beyoncé & KDRR'),
          track.copyWith(title: 'елка', artist: 'kdrr feat. BEYONCE'),
        ),
        isTrue,
      );
      expect(
        MusicMetadata.sameRecording(
          track.copyWith(artist: 'ＢＥＹＯＮＣＥ', title: 'Cafe\u0301'),
          track.copyWith(artist: 'Beyoncé', title: 'Café'),
        ),
        isTrue,
      );
    });

    test('rejects wrong artists, title overlap and missing identities', () {
      for (final other in [
        track.copyWith(artist: 'Famous artist'),
        track.copyWith(artist: 'KDRR & Guest'),
        track.copyWith(title: 'Ничего святого extra'),
        track.copyWith(title: ''),
        track.copyWith(artist: ''),
      ]) {
        expect(MusicMetadata.sameRecording(track, other), isFalse);
      }
    });

    test('accepts at most twelve seconds difference when both are known', () {
      final a = track.copyWith(durationMs: 176000);
      expect(
        MusicMetadata.sameRecording(a, track.copyWith(durationMs: 188000)),
        isTrue,
      );
      expect(
        MusicMetadata.sameRecording(a, track.copyWith(durationMs: 188001)),
        isFalse,
      );
      expect(MusicMetadata.sameRecording(a, track), isTrue);
      expect(MusicMetadata.sameRecording(track, a), isTrue);
    });

    test('versions in either title or album must agree', () {
      expect(
        MusicMetadata.sameRecording(
          track,
          track.copyWith(album: 'Album (Remastered 2026)'),
        ),
        isTrue,
      );
      for (final version in [
        'Remix',
        'Cover',
        'Live',
        'Acoustic',
        'Karaoke',
        'Slowed',
        'Instrumental',
        'Концерт',
        'Ремикс',
        'Кавер',
        'Акустика',
      ]) {
        expect(
          MusicMetadata.sameRecording(track, track.copyWith(album: version)),
          isFalse,
        );
        expect(
          MusicMetadata.sameRecording(
            track,
            track.copyWith(title: '${track.title} ($version)'),
          ),
          isFalse,
        );
        final explicit = track.copyWith(title: '${track.title} ($version)');
        expect(MusicMetadata.sameRecording(explicit, explicit), isTrue);
      }
      expect(
        MusicMetadata.sameRecording(
          track.copyWith(title: 'Song (Alice Remix)'),
          track.copyWith(title: 'Song (Bob Remix)'),
        ),
        isFalse,
      );
    });
  });

  group('enrichment', () {
    test(
      'uses exact result, preserves provider identity, status and local state',
      () async {
        final metadata = service((request) {
          expect(request.url.scheme, 'https');
          expect(request.url.host, 'itunes.apple.com');
          expect(request.url.path, '/search');
          expect(request.url.queryParameters['term'], 'KDRR Ничего святого');
          expect(request.method, 'GET');
          expect(request.url.queryParameters['entity'], 'song');
          expect(request.url.queryParameters['limit'], '10');
          expect(request.followRedirects, isFalse);
          expect(
            request.headers.keys.map((k) => k.toLowerCase()),
            isNot(contains('authorization')),
          );
          return response([
            song({'artistName': 'Famous artist'}),
            song({'trackName': '${track.title} (Remix)'}),
            song(),
          ]);
        });
        final enriched = (await metadata.enrich(track))!;
        expect(enriched.toJson(), {
          ...track.toJson(),
          'album': album.title,
          'albumId': 'itunes:10',
          'artwork': cover,
          'durationMs': 176352,
        });
        expect(enriched.artistId, '123');
        final apple = (await metadata.metadata(track))!;
        expect(apple.id, 'itunes:30');
        expect(apple.artistId, 'itunes:20');
        expect(apple.albumId, 'itunes:10');
      },
    );

    test(
      'preserves existing artwork until a cover download is validated',
      () async {
        final metadata = service(
          (_) => response([
            song({'collectionId': 99, 'collectionName': 'Compilation'}),
            song(),
          ]),
        );
        final input = track.copyWith(
          album: album.title,
          artwork: 'https://broken-catalog.example/cover.jpg',
          durationMs: 176000,
          albumId: 'provider:10',
        );
        final enriched = (await metadata.enrich(input))!;
        expect(enriched.toJson(), {...input.toJson()});
        expect((await metadata.metadata(input))!.albumId, 'itunes:10');
      },
    );

    test(
      'mismatch is negative cached and never picks first famous cover',
      () async {
        var calls = 0;
        final metadata = service((_) {
          calls++;
          return response([
            song({'artistName': 'Famous artist'}),
            song({'trackName': 'Other song'}),
            song({'collectionName': 'Live'}),
            song({'kind': 'music-video'}),
            song({'wrapperType': 'collection'}),
            {},
            null,
          ]);
        });
        expect(await metadata.enrich(track), isNull);
        expect(await metadata.enrich(track), isNull);
        expect(calls, 1);
      },
    );

    test(
      'duration revalidates cached candidates without another search',
      () async {
        var calls = 0;
        final metadata = service((_) {
          calls++;
          return response([song()]);
        });
        expect(await metadata.enrich(track), isNotNull);
        expect(
          await metadata.enrich(track.copyWith(durationMs: 200000)),
          isNull,
        );
        expect(calls, 1);
      },
    );

    test(
      'explicit remixes are allowed but other remix names are rejected',
      () async {
        final metadata = service(
          (_) => response([
            song({'trackName': '${track.title} (Wrong Remix)'}),
            song({
              'trackName': '${track.title} (Right Remix)',
              'collectionName': 'Remixes',
            }),
          ]),
        );
        expect(
          await metadata.enrich(
            track.copyWith(title: '${track.title} (Right Remix)'),
          ),
          isNotNull,
        );
      },
    );

    test('query parameters encode Unicode and reserved characters', () async {
      final input = track.copyWith(artist: 'Ю & KDRR', title: 'Сон + мир? #1');
      final metadata = service((request) {
        expect(
          request.url.queryParameters['term'],
          '${input.artist} ${input.title}',
        );
        expect(request.url.queryParameters['entity'], 'song');
        expect(request.url.queryParameters['limit'], '10');
        expect(request.url.queryParameters.length, 3);
        expect(request.url.query, contains('%2B'));
        expect(request.url.query, contains('%26'));
        expect(request.url.query, contains('%23'));
        expect(request.url.hasFragment, isFalse);
        return response([
          song({'artistName': input.artist, 'trackName': input.title}),
        ]);
      });
      expect(await metadata.enrich(input), isNotNull);
    });

    test('unsafe artwork URLs never provide a cover', () async {
      for (final url in [
        'http://is1.mzstatic.com/100x100bb.jpg',
        'https://mzstatic.com.evil.example/100x100bb.jpg',
        'https://evil.example@is1.mzstatic.com/100x100bb.jpg',
        'https://is1.mzstatic.com:444/100x100bb.jpg',
        'https://is1.mzstatic.com/100x100bb.jpg#fragment',
        'file:///100x100bb.jpg',
        'https://music.apple.com/100x100bb.jpg',
        '',
      ]) {
        final metadata = service(
          (_) => response([
            song({'artworkUrl100': url}),
          ]),
        );
        expect(await metadata.enrich(track), isNull, reason: url);
      }
    });

    test('retains the original artworkUrl100 including query', () async {
      final metadata = service(
        (_) => response([
          song({
            'artworkUrl100':
                'https://is1.mzstatic.com/image/100x100bb.jpg/100x100bb.jpg?x=100x100bb.jpg',
          }),
        ]),
      );
      expect(
        (await metadata.enrich(track))!.artwork,
        'https://is1.mzstatic.com/image/100x100bb.jpg/100x100bb.jpg?x=100x100bb.jpg',
      );
      final original = service(
        (_) => response([
          song({'artworkUrl100': 'https://is1.mzstatic.com/original.png'}),
        ]),
      );
      expect(
        (await original.enrich(track))!.artwork,
        'https://is1.mzstatic.com/original.png',
      );
    });
  });

  group('album browsing', () {
    test(
      'falls back to album search when artist lookup has no match',
      () async {
        var calls = 0;
        final metadata = service((request) {
          calls++;
          if (request.url.queryParameters['entity'] == 'musicArtist') {
            return response([
              {
                'wrapperType': 'artist',
                'artistId': 99,
                'artistName': 'Someone else',
              },
            ]);
          }
          expect(request.url.path, '/search');
          expect(request.url.queryParameters['entity'], 'album');
          return response([collection()]);
        });
        expect((await metadata.albums('KDRR')).single.id, 'itunes:10');
        expect(calls, 2);
      },
    );

    test(
      'filters exact artist and collections, deduplicates and prefixes ids',
      () async {
        final metadata = service((request) {
          if (request.url.path == '/search') {
            expect(request.url.queryParameters['entity'], 'musicArtist');
            expect(request.url.queryParameters['attribute'], 'artistTerm');
            return response([
              {'wrapperType': 'artist', 'artistId': 20, 'artistName': 'KDRR'},
              {
                'wrapperType': 'artist',
                'artistId': 99,
                'artistName': 'KDRR Tribute',
              },
            ]);
          }
          expect(request.url.path, '/lookup');
          expect(request.url.queryParameters['id'], '20');
          expect(request.url.queryParameters['entity'], 'album');
          return response([
            collection(),
            collection(),
            collection({'artistName': 'KDRR tribute'}),
            collection({'collectionId': 0}),
            collection({'collectionId': '20x'}),
            collection({'collectionName': ''}),
            collection({
              'collectionId': 11,
              'artworkUrl100': 'https://evil.example/image.jpg',
            }),
            song(),
          ]);
        });
        final found = await metadata.albums(' kdrr ');
        expect(found.map((a) => a.id), ['itunes:10', 'itunes:11']);
        expect(found.first.artistId, 'itunes:20');
        expect(found.first.title, album.title);
        expect(found.last.artwork, isNull);
        expect(() => found.clear(), throwsUnsupportedError);
      },
    );

    test(
      'lookup returns ordered discovery tracks and never preview sources',
      () async {
        final metadata = service((request) {
          expect(request.url.path, '/lookup');
          expect(request.url.queryParameters['id'], '10');
          expect(request.url.queryParameters['entity'], 'song');
          return response([
            collection(),
            song({'trackId': 33, 'discNumber': 2, 'trackNumber': 1}),
            song({'trackId': 32, 'discNumber': 1, 'trackNumber': 2}),
            song({'trackId': 31, 'discNumber': 1, 'trackNumber': 1}),
            song({'trackId': 31}),
            song({'trackId': 99, 'collectionId': 99}),
            song({'trackId': 34, 'kind': 'music-video'}),
            song({'trackId': 'NaN'}),
            song({'trackId': 35, 'trackName': ''}),
          ]);
        });
        final found = await metadata.albumTracks(album);
        expect(found.map((t) => t.id), ['itunes:31', 'itunes:32', 'itunes:33']);
        for (final item in found) {
          expect(item.kind, 'discovery');
          expect(item.source, isEmpty);
          expect(item.remoteId, isEmpty);
          expect(item.albumId, 'itunes:10');
          expect(item.artistId, 'itunes:20');
          expect(item.durationMs, 176352);
        }
        expect(() => found.clear(), throwsUnsupportedError);
      },
    );

    test(
      'lookup allows guest artists and falls back to safe album cover',
      () async {
        final metadata = service(
          (_) => response([
            song({
              'artistName': 'Guest Artist',
              'artworkUrl100': null,
              'trackTimeMillis': 'NaN',
            }),
          ]),
        );
        final item = (await metadata.albumTracks(album)).single;
        expect(item.artist, 'Guest Artist');
        expect(item.artwork, cover);
        expect(item.durationMs, 0);
      },
    );

    test(
      'unprefixed, malformed ids and empty artist never request network',
      () async {
        final metadata = service((_) => throw StateError('must not request'));
        for (final id in [
          '10',
          'hitmox:10',
          'itunes:0',
          'itunes:10&entity=song',
          'itunes:10/',
        ]) {
          expect(
            await metadata.albumTracks(Album(id: id, title: '', artist: '')),
            isEmpty,
          );
        }
        expect(await metadata.albums(' '), isEmpty);
        expect(await metadata.enrich(track.copyWith(title: '')), isNull);
        expect(await metadata.enrich(track.copyWith(artist: '')), isNull);
      },
    );
  });

  group('transport and caching', () {
    test(
      'coalesces concurrent requests but applies results to each original',
      () async {
        var calls = 0;
        final gate = Completer<http.Response>();
        final metadata = service((_) {
          calls++;
          return gate.future;
        });
        final a = metadata.enrich(track);
        final b = metadata.enrich(
          track.copyWith(liked: false, localPath: '/other'),
        );
        gate.complete(response([song()]));
        final found = await Future.wait([a, b]);
        expect(calls, 1);
        expect(found[0]!.liked, isTrue);
        expect(found[1]!.liked, isFalse);
        expect(found[1]!.localPath, '/other');
      },
    );

    test(
      'provider identities and late duration share normalized candidate cache',
      () async {
        var calls = 0;
        final metadata = service((_) {
          calls++;
          return response([song()]);
        });
        expect(await metadata.metadata(track), isNotNull);
        expect(
          await metadata.metadata(
            Track.fromJson({
              ...track.toJson(),
              'id': 'other:99',
              'durationMs': 176352,
            }),
          ),
          isNotNull,
        );
        expect(
          await metadata.metadata(track.copyWith(durationMs: 240000)),
          isNull,
        );
        expect(
          await metadata.metadata(track.copyWith(durationMs: 176352)),
          isNotNull,
        );
        expect(calls, 1);
        await metadata.metadata(track.copyWith(album: 'Another album'));
        expect(calls, 2);
      },
    );

    test(
      'wrong recording candidates use negative TTL, not positive TTL',
      () async {
        var calls = 0;
        final metadata = MusicMetadata(
          requestInterval: Duration.zero,
          negativeTtl: Duration.zero,
          client: MockClient((_) async {
            calls++;
            return response([
              song({'artistName': 'Wrong artist'}),
            ]);
          }),
        );
        addTearDown(metadata.dispose);
        expect(await metadata.metadata(track), isNull);
        expect(await metadata.metadata(track), isNull);
        expect(calls, 2);
      },
    );

    test(
      'current HQ metadata jumps ahead of queued background searches',
      () async {
        final requests = <String>[];
        final firstResponse = Completer<http.Response>();
        final metadata = MusicMetadata(
          requestInterval: const Duration(milliseconds: 20),
          client: MockClient((request) {
            requests.add(request.url.queryParameters['term']!);
            return requests.length == 1
                ? firstResponse.future
                : Future.value(response([]));
          }),
        );
        addTearDown(metadata.dispose);
        final active = metadata.metadata(track);
        final background = metadata.metadata(
          track.copyWith(title: 'Background'),
        );
        final current = metadata.metadata(
          track.copyWith(title: 'Current'),
          highPriority: true,
        );
        firstResponse.complete(response([]));
        await Future.wait([active, background, current]);
        expect(requests, [
          'KDRR Ничего святого',
          'KDRR Current',
          'KDRR Background',
        ]);
      },
    );

    test('negative TTL expires and bounded cache evicts oldest', () async {
      var calls = 0;
      final metadata = MusicMetadata(
        client: MockClient((_) async {
          calls++;
          return response([]);
        }),
        requestInterval: Duration.zero,
        negativeTtl: Duration.zero,
      );
      addTearDown(metadata.dispose);
      await metadata.enrich(track);
      await metadata.enrich(track);
      expect(calls, 2);
      calls = 0;
      final bounded = MusicMetadata(
        client: MockClient((_) async {
          calls++;
          return response([song()]);
        }),
        requestInterval: Duration.zero,
        cacheCapacity: 1,
      );
      addTearDown(bounded.dispose);
      await bounded.enrich(track);
      await bounded.enrich(track);
      expect(calls, 1);
      await bounded.albums('KDRR');
      await bounded.enrich(track);
      expect(calls, 4);
    });

    test('rate limits distinct requests and positive TTL can expire', () async {
      final starts = <DateTime>[];
      final metadata = MusicMetadata(
        client: MockClient((_) async {
          starts.add(DateTime.now());
          return response([song()]);
        }),
        requestInterval: const Duration(milliseconds: 20),
        positiveTtl: Duration.zero,
      );
      addTearDown(metadata.dispose);
      await metadata.enrich(track);
      await metadata.enrich(track);
      expect(starts.length, 2);
      expect(
        starts[1].difference(starts[0]).inMilliseconds,
        greaterThanOrEqualTo(15),
      );
    });

    test(
      'HTTP errors, redirects, malformed bodies and failures degrade safely',
      () async {
        for (final bad in [
          http.Response('', 429),
          http.Response('', 500),
          http.Response('', 302, headers: {'location': 'https://evil.example'}),
          http.Response('<html>error</html>', 200),
          http.Response('{"results":{}}', 200),
          http.Response('[]', 200),
        ]) {
          final metadata = service((_) => bad);
          expect(await metadata.enrich(track), isNull);
          expect(await metadata.albums('KDRR'), isEmpty);
          expect(await metadata.albumTracks(album), isEmpty);
        }
        final failing = service((_) => throw http.ClientException('offline'));
        expect(await failing.enrich(track), isNull);
      },
    );

    test('bounded timeout and response size', () async {
      final metadata = MusicMetadata(
        client: MockClient((_) => Completer<http.Response>().future),
        requestTimeout: const Duration(milliseconds: 10),
        requestInterval: Duration.zero,
      );
      addTearDown(metadata.dispose);
      expect(await metadata.enrich(track), isNull);
      final huge = service(
        (_) => http.Response(' ' * (2 * 1024 * 1024 + 1), 200),
      );
      expect(await huge.enrich(track), isNull);
    });

    test(
      'dispose prevents future requests and does not close injected client',
      () async {
        var calls = 0;
        final client = MockClient((_) async {
          calls++;
          return response([song()]);
        });
        final metadata = MusicMetadata(
          client: client,
          requestInterval: Duration.zero,
        );
        metadata.dispose();
        metadata.dispose();
        expect(await metadata.enrich(track), isNull);
        expect(await metadata.albums('KDRR'), isEmpty);
        expect(await metadata.albumTracks(album), isEmpty);
        expect(calls, 0);
        expect((await client.get(Uri.https('example.com'))).statusCode, 200);
        client.close();
      },
    );
  });
}
