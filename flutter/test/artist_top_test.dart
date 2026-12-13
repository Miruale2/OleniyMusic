import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/artist_top.dart';

Map<String, dynamic> artistRow({Object? id = 42, String name = 'Name'}) => {
  'type': 'artist',
  'id': id,
  'name': name,
  'tracklist': 'https://evil.test/must-not-follow',
};
Map<String, dynamic> songRow({
  Object? id = 123,
  Object? artistId = 42,
  String artist = 'Name',
  String title = 'Song',
  int rank = 100,
  String art = 'https://cdn-images.dzcdn.net/images/cover/a/1000.jpg',
  List<Map<String, dynamic>> contributors = const [],
}) => {
  'type': 'track',
  'id': id,
  'title': title,
  'rank': rank,
  'duration': 156,
  'artist': {'id': artistId, 'name': artist},
  'contributors': contributors,
  'album': {'id': 333, 'title': 'Album', 'cover_xl': art},
  'preview': 'https://evil.test/preview.mp3',
};
http.Response jsonResponse(Object value) => http.Response.bytes(
  utf8.encode(jsonEncode(value)),
  200,
  headers: {'content-type': 'application/json'},
);
ArtistTop topWithRows(List<Object?> rows, {String name = 'Name'}) => ArtistTop(
  requestInterval: Duration.zero,
  client: MockClient(
    (r) async => jsonResponse({
      'data': r.url.path == '/search/artist' ? [artistRow(name: name)] : rows,
    }),
  ),
);

void main() {
  test('search builds cards and album tracks inherit the album', () async {
    const art = 'https://cdn-images.dzcdn.net/images/a/1000.jpg';
    final top = ArtistTop(
      requestInterval: Duration.zero,
      client: MockClient((r) async {
        final row = songRow();
        return jsonResponse({
          'data': switch (r.url.path) {
            '/search' => [row, row, songRow(id: 'x')],
            '/search/artist' => [
              {...artistRow(), 'picture_xl': 'https://evil.test/a.jpg'},
            ],
            '/search/album' => [
              {
                'type': 'album',
                'id': 7,
                'title': 'Disc',
                'cover_xl': art,
                'artist': {'name': 'Name'},
              },
            ],
            '/album/7/tracks' => [row..remove('album')],
            _ => [],
          },
        });
      }),
    );
    final found = await top.search('  name ');
    expect(found.tracks.map((t) => t.id), ['deezer:123']);
    expect(found.artists.single.name, 'Name');
    expect(found.artists.single.artwork, isNull);
    final album = found.albums.single;
    expect(album.id, 'deezer:7');
    final track = (await top.albumTracks(album)).single;
    expect(
      (track.album, track.albumId, track.artwork),
      ('Disc', 'deezer:7', art),
    );
    expect(
      await top.albumTracks(const Album(id: '7', title: '', artist: '')),
      isEmpty,
    );
  });
  test('search surfaces an HTTP failure', () async {
    final top = ArtistTop(
      requestInterval: Duration.zero,
      client: MockClient((r) async => http.Response('', 503)),
    );
    await expectLater(top.search('a'), throwsA(isA<ArtistTopException>()));
  });
  test(
    'exact normalized lookup uses fixed HTTPS top and preserves endpoint ranking',
    () async {
      final requests = <http.Request>[];
      final top = ArtistTop(
        requestInterval: Duration.zero,
        client: MockClient((r) async {
          requests.add(r);
          return jsonResponse({
            'data': r.url.path == '/search/artist'
                ? [
                    artistRow(id: 1, name: 'Ёлка Band'),
                    artistRow(id: 2, name: 'Other'),
                    artistRow(id: 42, name: 'Ёлка.'),
                  ]
                : [
                    songRow(id: 3, rank: 10),
                    songRow(id: 1, rank: 900),
                    songRow(id: 2, rank: 50),
                  ],
          });
        }),
      );
      final tracks = await top.songs(' \u00a0ЕЛКА ');
      expect(requests.map((r) => r.url.host), everyElement('api.deezer.com'));
      expect(requests.map((r) => r.url.scheme), everyElement('https'));
      expect(requests.first.url.path, '/search/artist');
      expect(requests.first.url.queryParameters, {'q': 'ЕЛКА', 'limit': '25'});
      expect(requests.last.url.path, '/artist/42/top');
      expect(requests.last.url.queryParameters, {'limit': '100'});
      expect(requests.every((r) => !r.followRedirects), true);
      expect(tracks.map((t) => t.id), ['deezer:3', 'deezer:1', 'deezer:2']);
      final track = tracks.first;
      expect(track.title, 'Song');
      expect(track.album, 'Album');
      expect(track.artist, 'Name');
      expect(track.durationMs, 156000);
      expect(
        track.artwork,
        'https://cdn-images.dzcdn.net/images/cover/a/1000.jpg',
      );
      expect(track.kind, 'discovery');
      expect(track.source, isEmpty);
      expect(track.artistId, isEmpty);
      expect(track.albumId, isEmpty);
      expect(track.remoteId, isEmpty);
      expect(() => tracks.clear(), throwsUnsupportedError);
    },
  );
  test('no exact match makes no top request and caches empty result', () async {
    var calls = 0;
    final top = ArtistTop(
      requestInterval: Duration.zero,
      client: MockClient((r) async {
        calls++;
        expect(r.url.path, '/search/artist');
        return jsonResponse({
          'data': [
            artistRow(name: 'Name Band'),
            artistRow(name: 'Other, Name'),
          ],
        });
      }),
    );
    expect(await top.songs('Name'), isEmpty);
    expect(await top.songs('NAME'), isEmpty);
    expect(calls, 1);
    expect(await top.songs(' \u00a0'), isEmpty);
    expect(calls, 1);
  });
  test(
    'collaborations retained by contributor id, foreign artist skipped',
    () async {
      final top = topWithRows([
        songRow(
          id: 1,
          artistId: 99,
          artist: 'Other',
          contributors: [
            {'id': 42, 'name': 'Name'},
          ],
        ),
        songRow(id: 2),
        songRow(id: 3, artistId: 99, artist: 'Other'),
        songRow(
          id: 4,
          artistId: 99,
          contributors: [
            {'id': 98, 'name': 'Name'},
          ],
        ),
      ]);
      final tracks = await top.songs('Name');
      expect(tracks.map((t) => t.id), ['deezer:1', 'deezer:2']);
      expect(tracks.first.artist, 'Other');
    },
  );
  test(
    'malformed rows skipped, duplicates keep native first occurrence',
    () async {
      final top = topWithRows([
        null,
        [],
        'invalid',
        {},
        songRow(id: '../1'),
        songRow(id: '1?q=2'),
        songRow(id: 1.5),
        songRow(id: 0),
        songRow(id: 1, title: ''),
        {...songRow(id: 1), 'artist': []},
        {...songRow(id: 1), 'type': 'album'},
        songRow(id: 2, title: 'First'),
        songRow(id: 2, title: 'Duplicate'),
        {...songRow(id: 3), 'duration': -1, 'album': null},
        {...songRow(id: 4), 'duration': 99999999999},
        {...songRow(id: 5), 'duration': '156'},
      ]);
      final tracks = await top.songs('Name');
      expect(tracks.map((t) => t.id), [
        'deezer:2',
        'deezer:3',
        'deezer:4',
        'deezer:5',
      ]);
      expect(tracks.first.title, 'First');
      expect(tracks[1].album, isEmpty);
      expect(tracks[1].artwork, isNull);
      expect(tracks.skip(1).map((t) => t.durationMs), everyElement(0));
    },
  );
  test(
    'untrusted search ids never become paths or tracklist redirects',
    () async {
      var calls = 0;
      final top = ArtistTop(
        requestInterval: Duration.zero,
        client: MockClient((r) async {
          calls++;
          return jsonResponse({
            'data': [
              for (final id in [
                '../42',
                'https://evil.test',
                '42?x=1',
                '1' * 21,
                0,
                1.2,
              ])
                artistRow(id: id),
            ],
          });
        }),
      );
      expect(await top.songs('Name'), isEmpty);
      expect(calls, 1);
    },
  );
  test(
    'art accepts only absolute HTTPS exact cdn host and never previews',
    () async {
      final bad = [
        'http://cdn-images.dzcdn.net/a',
        '//cdn-images.dzcdn.net/a',
        '/a',
        'https://cdn-images.dzcdn.net.evil.test/a',
        'https://evil.cdn-images.dzcdn.net/a',
        'https://user@cdn-images.dzcdn.net/a',
        'https://@cdn-images.dzcdn.net/a',
        'https://cdn-images.dzcdn.net:444/a',
        'https://cdn-images.dzcdn.net/a#fragment',
        'https://cdn-images.dzcdn.net/a\n',
        'https://cdn-images.dzcdn.net\\@evil.test/a',
        'data:image/png;base64,abc',
      ];
      final top = topWithRows([
        for (var i = 0; i < bad.length; i++) songRow(id: i + 1, art: bad[i]),
        songRow(id: 999, art: 'https://cdn-images.dzcdn.net/a?v=1'),
      ]);
      final tracks = await top.songs('Name');
      expect(
        tracks.take(bad.length).map((t) => t.artwork),
        everyElement(isNull),
      );
      expect(tracks.last.artwork, 'https://cdn-images.dzcdn.net/a?v=1');
      expect(tracks.map((t) => t.source), everyElement(isEmpty));
    },
  );
  test('response processing bounded to 100 top rows', () async {
    final top = topWithRows([for (var i = 1; i <= 105; i++) songRow(id: i)]);
    expect((await top.songs('Name')).length, 100);
  });
  test(
    'bad JSON, API errors and invalid envelopes throw readable outage',
    () async {
      for (final body in [
        'not json',
        '[]',
        '{}',
        '{"data":{}}',
        '{"error":{"code":4}}',
        '{"data":[],"error":{"code":4}}',
      ]) {
        final top = ArtistTop(
          requestInterval: Duration.zero,
          client: MockClient((r) async => http.Response(body, 200)),
        );
        await expectLater(
          top.songs('Name'),
          throwsA(
            isA<ArtistTopException>().having(
              (e) => e.message,
              'message',
              contains('Deezer'),
            ),
          ),
        );
      }
    },
  );
  test('HTTP failures and redirect are not followed or cached', () async {
    for (final status in [302, 403, 429, 500]) {
      var calls = 0;
      final top = ArtistTop(
        requestInterval: Duration.zero,
        client: MockClient((r) async {
          calls++;
          return http.Response(
            '',
            status,
            headers: {'location': 'https://evil.test/'},
          );
        }),
      );
      await expectLater(top.songs('Name'), throwsA(isA<ArtistTopException>()));
      await expectLater(top.songs('Name'), throwsA(isA<ArtistTopException>()));
      expect(calls, 2);
    }
  });
  test(
    '2 MiB response limit cancels body, both declared and streamed',
    () async {
      for (final declared in [true, false]) {
        var cancelled = false;
        final controller = StreamController<List<int>>(
          onCancel: () {
            cancelled = true;
          },
        );
        final top = ArtistTop(
          requestInterval: Duration.zero,
          client: _StreamClient(
            (r) async => http.StreamedResponse(
              controller.stream,
              200,
              contentLength: declared ? 2 * 1024 * 1024 + 1 : null,
            ),
          ),
        );
        final result = expectLater(
          top.songs('Name'),
          throwsA(isA<ArtistTopException>()),
        );
        controller.add(List.filled(2 * 1024 * 1024 + 1, 32));
        await result;
        expect(cancelled, true);
        await controller.close();
      }
    },
  );
  test('connection timeout and client failure are readable', () async {
    final top = ArtistTop(
      requestTimeout: const Duration(milliseconds: 5),
      client: MockClient((r) => Completer<http.Response>().future),
    );
    await expectLater(
      top.songs('Name'),
      throwsA(
        isA<ArtistTopException>().having(
          (e) => e.message,
          'timeout',
          contains('вовремя'),
        ),
      ),
    );
    final failed = ArtistTop(
      client: MockClient((r) async => throw http.ClientException('offline')),
    );
    await expectLater(failed.songs('Name'), throwsA(isA<ArtistTopException>()));
  });
  test('body timeout cancels subscription', () async {
    var cancelled = false;
    final controller = StreamController<List<int>>(
      onCancel: () {
        cancelled = true;
      },
    );
    final top = ArtistTop(
      requestTimeout: const Duration(milliseconds: 10),
      client: _StreamClient(
        (r) async => http.StreamedResponse(controller.stream, 200),
      ),
    );
    await expectLater(top.songs('Name'), throwsA(isA<ArtistTopException>()));
    expect(cancelled, true);
    await controller.close();
  });
  test('normalized inflight sharing and bounded LRU cache', () async {
    var calls = 0;
    final top = ArtistTop(
      cacheCapacity: 1,
      requestInterval: Duration.zero,
      client: MockClient((r) async {
        calls++;
        await Future<void>.delayed(const Duration(milliseconds: 1));
        return jsonResponse({
          'data': r.url.path == '/search/artist'
              ? [artistRow(name: r.url.queryParameters['q']!)]
              : [songRow()],
        });
      }),
    );
    final results = await Future.wait([
      top.songs('Name'),
      top.songs('NAME'),
      top.songs('Name.'),
    ]);
    expect(calls, 2);
    expect(identical(results[0], results[1]), true);
    await top.songs('Name');
    expect(calls, 2);
    await top.songs('Other');
    await top.songs('Name');
    expect(calls, 6);
  });
  test('negative TTL expires and concurrent queue is bounded', () async {
    var calls = 0;
    final expired = ArtistTop(
      negativeTtl: Duration.zero,
      requestInterval: Duration.zero,
      client: MockClient((r) async {
        calls++;
        return jsonResponse({'data': []});
      }),
    );
    await expired.songs('Missing');
    await expired.songs('Missing');
    expect(calls, 2);
    final blocked = Completer<http.Response>();
    final top = ArtistTop(
      requestInterval: Duration.zero,
      client: MockClient((r) => blocked.future),
    );
    final pending = [for (var i = 0; i < 16; i++) top.songs('Artist $i')];
    await expectLater(
      top.songs('Overflow'),
      throwsA(isA<ArtistTopException>()),
    );
    blocked.complete(jsonResponse({'data': []}));
    await Future.wait(pending);
  });
  test('request spacing, disposal and injected client ownership', () async {
    final times = <DateTime>[];
    final client = _StreamClient((r) async {
      times.add(DateTime.now());
      return http.StreamedResponse(
        Stream.value(utf8.encode('{"data":[]}')),
        200,
      );
    });
    final top = ArtistTop(
      client: client,
      requestInterval: const Duration(milliseconds: 20),
    );
    await Future.wait([top.songs('One'), top.songs('Two'), top.songs('Three')]);
    expect(times.length, 3);
    for (var i = 1; i < times.length; i++) {
      expect(
        times[i].difference(times[i - 1]).inMilliseconds,
        greaterThanOrEqualTo(18),
      );
    }
    top.dispose();
    top.dispose();
    expect(client.closed, false);
    await expectLater(top.songs('Name'), throwsStateError);
  });
}

class _StreamClient extends http.BaseClient {
  final Future<http.StreamedResponse> Function(http.BaseRequest) respond;
  bool closed = false;
  _StreamClient(this.respond);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      respond(request);
  @override
  void close() {
    closed = true;
  }
}
