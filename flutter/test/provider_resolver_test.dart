import 'dart:convert';

import 'package:crypto/crypto.dart' show md5;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/provider_resolver.dart';
import 'package:oleniy_music/services/public_catalog.dart';

const _youtubeId = 'dQw4w9WgXcQ';

Map<String, dynamic> _youtubeDetails({
  String title = 'Artist - Song',
  String author = 'Artist',
  String seconds = '123',
}) => {
  'playabilityStatus': {'status': 'OK'},
  'videoDetails': {
    'videoId': _youtubeId,
    'title': title,
    'author': author,
    'lengthSeconds': seconds,
    'thumbnail': {
      'thumbnails': [
        {'url': 'https://i.ytimg.com/vi/$_youtubeId/hqdefault.jpg'},
      ],
    },
  },
};

http.Response _json(Object body, {int status = 200}) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

String? _header(http.BaseRequest request, String name) {
  for (final entry in request.headers.entries) {
    if (entry.key.toLowerCase() == name.toLowerCase()) return entry.value;
  }
  return null;
}

class _CatalogStub extends PublicCatalog {
  _CatalogStub(this.rows) : super(client: MockClient((_) async => _json({})));
  final List<Track> rows;
  int youtubeCalls = 0;

  @override
  Future<List<Track>> youtube(String query) async {
    youtubeCalls++;
    return rows;
  }
}

class _LookupResolver extends ProviderResolver {
  _LookupResolver(this.result)
    : super(client: MockClient((_) async => _json({})));
  final Future<Track> Function(String input) result;

  @override
  Future<Track> lookup(String input) => result(input);
}

Future<void> _expectProviderError(
  Future<Object?> Function() action,
  String fragment,
) async {
  await expectLater(
    action,
    throwsA(
      isA<ProviderException>().having(
        (error) => error.toString(),
        'message',
        contains(fragment),
      ),
    ),
  );
}

void main() {
  group('link parsing', () {
    test('recognizes provider links with and without scheme', () {
      for (final link in [
        'https://music.youtube.com/watch?v=$_youtubeId',
        'https://www.youtube.com/watch?v=$_youtubeId&list=PL1',
        'https://youtu.be/$_youtubeId',
        'music.youtube.com/watch?v=$_youtubeId',
        'youtu.be/$_youtubeId',
        'https://music.yandex.ru/album/1/track/2',
        'https://music.yandex.com/track/2',
        'music.yandex.ru/track/2',
        'https://soundcloud.com/user/track',
        'soundcloud.com/user/track',
        'https://soundcloud.com/user/track/s-abc',
        'https://on.soundcloud.com/abc',
      ]) {
        expect(ProviderResolver.looksLikeUrl(link), isTrue, reason: link);
      }
    });

    test('does not treat ordinary queries or non-http text as links', () {
      for (final query in [
        '',
        'Daft Punk',
        'song https://youtu.be/$_youtubeId',
        'ftp://youtu.be/$_youtubeId',
        'javascript:alert(1)',
      ]) {
        expect(ProviderResolver.looksLikeUrl(query), isFalse, reason: query);
      }
    });

    test('rejects unsupported and look-alike hosts without requests', () async {
      var requests = 0;
      final resolver = ProviderResolver(
        client: MockClient((_) async {
          requests++;
          return _json({});
        }),
      );
      addTearDown(resolver.dispose);
      await _expectProviderError(
        () => resolver.lookup('https://example.com/track'),
        'Поддерживаются ссылки',
      );
      await _expectProviderError(
        () => resolver.lookup(
          'https://music.youtube.com.evil.example/watch?v=$_youtubeId',
        ),
        'Поддерживаются ссылки',
      );
      await _expectProviderError(
        () => resolver.lookup('https://music.youtube.com/playlist?list=1'),
        'Ссылка должна вести на трек YouTube Music',
      );
      await _expectProviderError(
        () => resolver.lookup('https://music.yandex.ru/album/1'),
        'Ссылка должна вести на трек Яндекс Музыки',
      );
      await _expectProviderError(
        () => resolver.lookup('https://soundcloud.com/user/sets/album'),
        'Ссылка должна вести на трек SoundCloud',
      );
      expect(requests, 0);
    });
  });

  group('YouTube Music', () {
    test(
      'HTTP 403 on metadata stops without retrying or leaking data',
      () async {
        var calls = 0;
        final resolver = ProviderResolver(
          client: MockClient((_) async {
            calls++;
            return http.Response('private response', 403);
          }),
        );
        addTearDown(resolver.dispose);
        await _expectProviderError(
          () => resolver.lookup('youtu.be/$_youtubeId'),
          'отклонил запрос данных трека (HTTP 403)',
        );
        expect(calls, 1);
      },
    );

    test('HTTP 403 on audio is distinct from metadata denial', () async {
      final resolver = ProviderResolver(
        client: MockClient((request) async {
          if (request.method == 'GET') return http.Response('denied', 403);
          return _json({
            ..._youtubeDetails(),
            'streamingData': {
              'adaptiveFormats': [
                {
                  'itag': 140,
                  'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                  'bitrate': 128000,
                  'url': 'https://test.googlevideo.com/audio',
                },
              ],
            },
          });
        }),
      );
      addTearDown(resolver.dispose);
      final track = await resolver.lookup('youtu.be/$_youtubeId');
      final stream = await resolver.resolve(track);
      await _expectProviderError(
        () => stream.open().toList(),
        'YouTube Music отказал в доступе к аудио (HTTP 403)',
      );
    });

    test(
      'lookup reads player metadata and cleans duplicate artist prefix',
      () async {
        final resolver = ProviderResolver(
          client: MockClient((request) async {
            expect(request.method, 'POST');
            expect(request.url.host, 'music.youtube.com');
            expect(request.url.path, '/youtubei/v1/player');
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            expect(body['videoId'], _youtubeId);
            final client = (body['context'] as Map)['client'] as Map;
            expect(client['clientName'], 'IOS_PRODUCER');
            expect(_header(request, 'x-youtube-client-name'), '92');
            expect(body['playbackContext'], isNotNull);
            return _json(_youtubeDetails());
          }),
        );
        addTearDown(resolver.dispose);

        final track = await resolver.lookup('youtu.be/$_youtubeId?si=shared');

        expect(track.id, 'youtube:$_youtubeId');
        expect(track.remoteId, _youtubeId);
        expect(track.kind, 'discovery');
        expect(track.title, 'Song');
        expect(track.artist, 'Artist');
        expect(track.durationMs, 123000);
        expect(
          track.artwork,
          'https://i.ytimg.com/vi/$_youtubeId/hqdefault.jpg',
        );
        expect(track.providerName, 'YouTube Music');
        expect(
          track.providerLink.toString(),
          'https://music.youtube.com/watch?v=$_youtubeId',
        );
      },
    );

    test('falls back to VISIONOS with visitor data and prefers m4a audio', () async {
      final calls = <String>[];
      final visitors = <String>[];
      final resolver = ProviderResolver(
        client: MockClient((request) async {
          if (request.url.host == 'music.youtube.com') {
            final name = _header(request, 'x-youtube-client-name') ?? '';
            calls.add(name);
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            final client = (body['context'] as Map)['client'] as Map;
            final visitor = client['visitorData'];
            visitors.add('${visitor ?? ''}');
            if (name == '92') {
              return _json({
                'playabilityStatus': {
                  'status': 'ERROR',
                  'reason': 'Unavailable for this client',
                },
              });
            }
            if (visitor == null) {
              return _json({
                'playabilityStatus': {
                  'status': 'LOGIN_REQUIRED',
                  'reason': 'Sign in to confirm you’re not a bot',
                },
                'responseContext': {'visitorData': 'vision-visitor'},
              });
            }
            expect(_header(request, 'x-goog-visitor-id'), 'vision-visitor');
            return _json({
              ..._youtubeDetails(title: 'Artist - Song'),
              'streamingData': {
                'adaptiveFormats': [
                  {
                    'itag': 313,
                    'mimeType': 'video/webm; codecs="vp9"',
                    'bitrate': 100,
                    'url': 'https://rr1.googlevideo.com/videoplayback?v=1',
                  },
                  {
                    'itag': 251,
                    'mimeType': 'audio/webm; codecs="opus"',
                    'bitrate': 130000,
                    'contentLength': '2',
                    'url':
                        'https://rr1---sn-a.googlevideo.com/videoplayback?itag=251',
                  },
                  {
                    'itag': 140,
                    'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                    'bitrate': 128000,
                    'contentLength': '4',
                    'url':
                        'https://rr1---sn-b.googlevideo.com/videoplayback?itag=140',
                  },
                  {
                    'itag': 139,
                    'mimeType': 'audio/mp4; codecs="mp4a.40.5"',
                    'bitrate': 48000,
                    'contentLength': '500',
                    'url':
                        'https://rr1---sn-c.googlevideo.com/videoplayback?itag=139',
                  },
                  {
                    'itag': 141,
                    'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                    'bitrate': 256000,
                    'signatureCipher': 's=secret',
                  },
                ],
              },
            });
          }
          if (request.url.host == 'rr1---sn-b.googlevideo.com') {
            expect(_header(request, 'user-agent'), contains('Safari'));
            expect(_header(request, 'range'), 'bytes=0-3');
            return http.Response.bytes(
              [1, 2, 3, 4],
              206,
              headers: {'content-range': 'bytes 0-3/4', 'content-length': '4'},
            );
          }
          return _json({}, status: 404);
        }),
      );
      addTearDown(resolver.dispose);
      const track = Track(
        id: 'youtube:$_youtubeId',
        title: 'Song',
        artist: 'Artist',
        source: 'https://music.youtube.com/watch?v=$_youtubeId',
        sourceProvider: 'youtube',
        kind: 'discovery',
        remoteId: _youtubeId,
      );

      final stream = await resolver.resolve(track);

      expect(calls, ['92', '101', '101']);
      expect(visitors, ['', '', 'vision-visitor']);
      expect(stream.extension, '.m4a');
      expect(stream.contentLength, 4);
      expect(stream.url.host, 'rr1---sn-b.googlevideo.com');
      expect(stream.track.title, 'Song');
      expect(stream.track.artist, 'Artist');
      expect((await stream.open().toList()).expand((c) => c), [1, 2, 3, 4]);
    });

    test('downloads YouTube audio in bounded Range chunks', () async {
      final ranges = <String>[];
      Stream<List<int>>? captured;
      final resolver = ProviderResolver(
        youtubeChunkSize: 4,
        client: MockClient((request) async {
          if (request.url.host == 'music.youtube.com') {
            return _json({
              ..._youtubeDetails(),
              'streamingData': {
                'adaptiveFormats': [
                  {
                    'itag': 140,
                    'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                    'bitrate': 128000,
                    'contentLength': '10',
                    'lastModified': '1234',
                    'url': 'https://rr1---sn-range.googlevideo.com/audio',
                  },
                ],
              },
            });
          }
          if (request.url.host == 'rr1---sn-range.googlevideo.com') {
            final range = _header(request, 'range') ?? '';
            ranges.add(range);
            final match = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range);
            expect(match, isNotNull);
            final start = int.parse(match!.group(1)!);
            final end = int.parse(match.group(2)!);
            expect(end - start + 1, lessThanOrEqualTo(4));
            return http.Response.bytes(
              [for (var i = start; i <= end; i++) i],
              206,
              headers: {
                'content-range': 'bytes $start-$end/10',
                'content-length': '${end - start + 1}',
              },
            );
          }
          return _json({}, status: 404);
        }),
      );
      addTearDown(resolver.dispose);
      const track = Track(
        id: 'youtube:$_youtubeId',
        title: 'Song',
        artist: 'Artist',
        source: 'https://music.youtube.com/watch?v=$_youtubeId',
        sourceProvider: 'youtube',
        kind: 'discovery',
        remoteId: _youtubeId,
      );
      final stream = await resolver.resolve(track);
      captured = stream.open();
      final chunks = await captured.toList();

      expect(ranges, ['bytes=0-3', 'bytes=4-7', 'bytes=8-9']);
      expect(chunks.expand((c) => c).toList(), [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]);
    });

    test('shrinks the Range when the edge rejects large chunks', () async {
      final ranges = <String>[];
      var playerCalls = 0;
      final resolver = ProviderResolver(
        youtubeChunkSize: 4,
        client: MockClient((request) async {
          if (request.url.host == 'music.youtube.com') {
            playerCalls++;
            return _json({
              ..._youtubeDetails(),
              'streamingData': {
                'adaptiveFormats': [
                  {
                    'itag': 140,
                    'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                    'bitrate': 128000,
                    'contentLength': '8',
                    'url': 'https://rr1---sn-shrink.googlevideo.com/audio',
                  },
                ],
              },
            });
          }
          final range = _header(request, 'range') ?? '';
          ranges.add(range);
          final match = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range);
          expect(match, isNotNull);
          final start = int.parse(match!.group(1)!);
          final end = int.parse(match.group(2)!);
          if (end - start + 1 > 2) return http.Response('denied', 403);
          return http.Response.bytes(
            [for (var i = start; i <= end; i++) i],
            206,
            headers: {
              'content-range': 'bytes $start-$end/8',
              'content-length': '${end - start + 1}',
            },
          );
        }),
      );
      addTearDown(resolver.dispose);
      const track = Track(
        id: 'youtube:$_youtubeId',
        title: 'Song',
        artist: 'Artist',
        source: 'https://music.youtube.com/watch?v=$_youtubeId',
        sourceProvider: 'youtube',
        kind: 'discovery',
        remoteId: _youtubeId,
      );
      final stream = await resolver.resolve(track);
      final bytes = await stream.open().expand((c) => c).toList();

      expect(playerCalls, greaterThanOrEqualTo(2));
      expect(ranges, contains('bytes=0-3'));
      expect(ranges, contains('bytes=0-1'));
      expect(bytes, [0, 1, 2, 3, 4, 5, 6, 7]);
    });

    test(
      'renews a rejected YouTube range URL and continues the same file',
      () async {
        var playerCalls = 0;
        final hosts = <String>[];
        final resolver = ProviderResolver(
          youtubeChunkSize: 4,
          client: MockClient((request) async {
            if (request.url.host == 'music.youtube.com') {
              playerCalls++;
              final host = playerCalls == 1
                  ? 'first.googlevideo.com'
                  : 'second.googlevideo.com';
              return _json({
                ..._youtubeDetails(),
                'streamingData': {
                  'adaptiveFormats': [
                    {
                      'itag': 140,
                      'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                      'bitrate': 128000,
                      'contentLength': '8',
                      'lastModified': '7777',
                      'url': 'https://$host/audio',
                    },
                  ],
                },
              });
            }
            hosts.add(request.url.host);
            if (request.url.host == 'first.googlevideo.com') {
              return http.Response('denied', 403);
            }
            final match = RegExp(
              r'^bytes=(\d+)-(\d+)$',
            ).firstMatch(_header(request, 'range') ?? '');
            expect(match, isNotNull);
            final start = int.parse(match!.group(1)!);
            final end = int.parse(match.group(2)!);
            return http.Response.bytes(
              [for (var i = 0; i < end - start + 1; i++) 10 + start + i],
              206,
              headers: {
                'content-range': 'bytes $start-$end/8',
                'content-length': '${end - start + 1}',
              },
            );
          }),
        );
        addTearDown(resolver.dispose);
        const track = Track(
          id: 'youtube:$_youtubeId',
          title: 'Song',
          artist: 'Artist',
          source: 'https://music.youtube.com/watch?v=$_youtubeId',
          sourceProvider: 'youtube',
          kind: 'discovery',
          remoteId: _youtubeId,
        );
        final stream = await resolver.resolve(track);
        final bytes = await stream.open().expand((c) => c).toList();

        expect(playerCalls, greaterThanOrEqualTo(2));
        expect(hosts, contains('first.googlevideo.com'));
        expect(hosts, contains('second.googlevideo.com'));
        expect(bytes, [10, 11, 12, 13, 14, 15, 16, 17]);
      },
    );

    test('does not mix a refreshed URL for a different file', () async {
      var playerCalls = 0;
      final resolver = ProviderResolver(
        youtubeChunkSize: 4,
        client: MockClient((request) async {
          if (request.url.host == 'music.youtube.com') {
            playerCalls++;
            return _json({
              ..._youtubeDetails(),
              'streamingData': {
                'adaptiveFormats': [
                  {
                    'itag': 140,
                    'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                    'bitrate': 128000,
                    'contentLength': playerCalls == 1 ? '8' : '9',
                    'lastModified': '7777',
                    'url': 'https://rr1---sn-mismatch.googlevideo.com/audio',
                  },
                ],
              },
            });
          }
          return http.Response('denied', 403);
        }),
      );
      addTearDown(resolver.dispose);
      const track = Track(
        id: 'youtube:$_youtubeId',
        title: 'Song',
        artist: 'Artist',
        source: 'https://music.youtube.com/watch?v=$_youtubeId',
        sourceProvider: 'youtube',
        kind: 'discovery',
        remoteId: _youtubeId,
      );
      final stream = await resolver.resolve(track);
      await _expectProviderError(
        () => stream.open().toList(),
        'YouTube Music отказал в доступе к аудио (HTTP 403)',
      );
    });

    test('rejects unavailable video', () async {
      final resolver = ProviderResolver(
        client: MockClient(
          (_) async => _json({
            'playabilityStatus': {
              'status': 'ERROR',
              'reason': 'Video unavailable',
            },
          }),
        ),
      );
      addTearDown(resolver.dispose);
      await _expectProviderError(
        () => resolver.lookup('https://youtu.be/$_youtubeId'),
        'YouTube Music',
      );
    });
  });

  group('Yandex Music', () {
    test('lookup reads public track metadata', () async {
      final resolver = ProviderResolver(
        client: MockClient((request) async {
          expect(request.url.host, 'api.music.yandex.net');
          expect(request.url.path, '/tracks/270950');
          return _json({
            'result': [
              {
                'id': 270950,
                'title': 'Around The World',
                'durationMs': 240240,
                'artists': [
                  {'name': 'Daft Punk'},
                ],
                'albums': [
                  {'title': 'Homework', 'coverUri': 'avatars.yandex.net/x/%%'},
                ],
              },
            ],
          });
        }),
      );
      addTearDown(resolver.dispose);

      final track = await resolver.lookup(
        'https://music.yandex.ru/album/123/track/270950',
      );

      expect(track.id, 'yandex:270950');
      expect(track.title, 'Around The World');
      expect(track.artist, 'Daft Punk');
      expect(track.album, 'Homework');
      expect(track.durationMs, 240240);
      expect(track.artwork, 'https://avatars.yandex.net/x/600x600');
      expect(track.providerName, 'Яндекс Музыка');
      expect(
        track.providerLink.toString(),
        'https://music.yandex.ru/track/270950',
      );
    });

    test('resolves a full public download and builds the signed URL', () async {
      const path = '/U2FsdGVkX19abc';
      const signature = 'sig';
      final key = md5
          .convert(
            utf8.encode('XGRlBW9FXlekgbPrRHuSiA${path.substring(1)}$signature'),
          )
          .toString();
      final resolver = ProviderResolver(
        client: MockClient((request) async {
          if (request.url.path == '/tracks/1/download-info') {
            return _json({
              'result': [
                {
                  'preview': true,
                  'downloadInfoUrl':
                      'https://api.music.yandex.net/get-mp3/preview',
                },
                {
                  'preview': false,
                  'downloadInfoUrl':
                      'https://api.music.yandex.net/get-mp3/full?sign=abc',
                },
              ],
            });
          }
          if (request.url.path == '/get-mp3/full') {
            expect(request.url.queryParameters['format'], 'json');
            expect(request.url.queryParameters['sign'], 'abc');
            return _json({
              'host': 'cdn.music.yandex.net',
              'path': path,
              'ts': '12345',
              's': signature,
            });
          }
          if (request.url.path == '/get-mp3/$key/12345$path') {
            return http.Response.bytes([7, 8, 9], 200);
          }
          return _json({}, status: 404);
        }),
      );
      addTearDown(resolver.dispose);
      const track = Track(
        id: 'yandex:1',
        title: 'Song',
        artist: 'Artist',
        source: 'https://music.yandex.ru/track/1',
        sourceProvider: 'yandex',
        kind: 'discovery',
        remoteId: '1',
      );

      final stream = await resolver.resolve(track);

      expect(stream.extension, '.mp3');
      expect(
        stream.url.toString(),
        'https://cdn.music.yandex.net/get-mp3/$key/12345$path',
      );
      expect((await stream.open().toList()).expand((c) => c), [7, 8, 9]);
    });

    test(
      'preview-only track falls back to an exact YouTube Music match',
      () async {
        final catalog = _CatalogStub(const [
          Track(
            id: 'youtube:abcdefghijk',
            title: 'Song',
            artist: 'Artist',
            source: 'https://music.youtube.com/watch?v=abcdefghijk',
            sourceProvider: 'youtube',
            kind: 'discovery',
            remoteId: 'abcdefghijk',
            durationMs: 200000,
          ),
        ]);
        addTearDown(catalog.dispose);
        final resolver = ProviderResolver(
          catalog: catalog,
          client: MockClient((request) async {
            if (request.url.path == '/tracks/2/download-info') {
              return _json({
                'result': [
                  {
                    'preview': true,
                    'downloadInfoUrl':
                        'https://api.music.yandex.net/get-mp3/preview',
                  },
                ],
              });
            }
            if (request.url.host == 'music.youtube.com') {
              return _json({
                ..._youtubeDetails(seconds: '200'),
                'streamingData': {
                  'adaptiveFormats': [
                    {
                      'itag': 140,
                      'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                      'bitrate': 128000,
                      'contentLength': '10',
                      'url':
                          'https://rr1---sn-d.googlevideo.com/videoplayback?itag=140',
                    },
                  ],
                },
              });
            }
            return _json({}, status: 404);
          }),
        );
        addTearDown(resolver.dispose);
        const track = Track(
          id: 'yandex:2',
          title: 'Song',
          artist: 'Artist',
          source: 'https://music.yandex.ru/track/2',
          sourceProvider: 'yandex',
          kind: 'discovery',
          remoteId: '2',
          durationMs: 200000,
        );

        final stream = await resolver.resolve(track);

        expect(catalog.youtubeCalls, 1);
        expect(stream.track.id, 'yandex:2');
        expect(stream.track.providerName, 'Яндекс Музыка');
        expect(stream.extension, '.m4a');
        expect(stream.url.host, 'rr1---sn-d.googlevideo.com');
      },
    );

    test('download-info failure still falls back to YouTube Music', () async {
      final catalog = _CatalogStub(const [
        Track(
          id: 'youtube:abcdefghijk',
          title: 'Song',
          artist: 'Artist',
          source: 'https://music.youtube.com/watch?v=abcdefghijk',
          sourceProvider: 'youtube',
          kind: 'discovery',
          remoteId: 'abcdefghijk',
          durationMs: 200000,
        ),
      ]);
      addTearDown(catalog.dispose);
      final resolver = ProviderResolver(
        catalog: catalog,
        client: MockClient((request) async {
          if (request.url.path == '/tracks/3/download-info') {
            return _json({'error': 'unavailable'}, status: 503);
          }
          if (request.url.host == 'music.youtube.com') {
            return _json({
              ..._youtubeDetails(seconds: '200'),
              'streamingData': {
                'adaptiveFormats': [
                  {
                    'itag': 140,
                    'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                    'bitrate': 128000,
                    'contentLength': '10',
                    'url':
                        'https://rr1---sn-e.googlevideo.com/videoplayback?itag=140',
                  },
                ],
              },
            });
          }
          return _json({}, status: 404);
        }),
      );
      addTearDown(resolver.dispose);
      const track = Track(
        id: 'yandex:3',
        title: 'Song',
        artist: 'Artist',
        source: 'https://music.yandex.ru/track/3',
        sourceProvider: 'yandex',
        kind: 'discovery',
        remoteId: '3',
        durationMs: 200000,
      );

      final stream = await resolver.resolve(track);

      expect(stream.track.id, 'yandex:3');
      expect(stream.url.host, 'rr1---sn-e.googlevideo.com');
    });
  });

  group('SoundCloud', () {
    const clientId = '0123456789abcdef0123456789abcdef';
    const playlist =
        'https://playback.media-streaming.soundcloud.cloud/x/aac_160k/playlist.m3u8?token=1';
    const init = 'https://playback.media-streaming.soundcloud.cloud/x/init.mp4';
    const first =
        'https://playback.media-streaming.soundcloud.cloud/x/data000.m4s';
    const second =
        'https://playback.media-streaming.soundcloud.cloud/x/data001.m4s';

    Map<String, dynamic> trackJson() => {
      'kind': 'track',
      'id': 293,
      'title': 'Flickermood',
      'duration': 213886,
      'artwork_url':
          'https://i1.sndcdn.com/artworks-000067273316-smsiqx-large.jpg',
      'permalink_url': 'https://soundcloud.com/forss/flickermood',
      'user': {
        'username': 'Forss',
        'avatar_url': 'https://i1.sndcdn.com/avatars-1-large.jpg',
      },
      'track_authorization': 'auth-token',
      'media': {
        'transcodings': [
          {
            'url':
                'https://api-v2.soundcloud.com/media/soundcloud:tracks:293/x/stream/hls',
            'preset': 'aac_160k',
            'snipped': false,
            'format': {
              'protocol': 'hls',
              'mime_type': 'audio/mp4; codecs="mp4a.40.2"',
            },
          },
        ],
      },
    };

    MockClient soundCloudClient({
      bool withStream = false,
      bool rejectClientOnce = false,
      bool encryptedPlaylist = false,
    }) {
      var rejects = rejectClientOnce ? 1 : 0;
      return MockClient((request) async {
        if (request.url.host == 'soundcloud.com' && request.url.path == '/') {
          return http.Response(
            '<html><script src="https://a-v2.sndcdn.com/assets/55-test.js"></script></html>',
            200,
          );
        }
        if (request.url.host == 'on.soundcloud.com') {
          return http.Response(
            '',
            302,
            headers: {'location': 'https://soundcloud.com/forss/flickermood'},
          );
        }
        if (request.url.host == 'a-v2.sndcdn.com') {
          return http.Response('client_id:"$clientId",other:"x"', 200);
        }
        if (request.url.host == 'api-v2.soundcloud.com' &&
            request.url.path == '/resolve') {
          if (rejects > 0) {
            rejects--;
            return _json({'error': 'unauthorized'}, status: 401);
          }
          expect(
            request.url.queryParameters['url'],
            'https://soundcloud.com/forss/flickermood',
          );
          expect(request.url.queryParameters['client_id'], clientId);
          return _json(trackJson());
        }
        if (request.url.host == 'api-v2.soundcloud.com' &&
            request.url.path.contains('/stream/hls')) {
          expect(request.url.queryParameters['client_id'], clientId);
          expect(
            request.url.queryParameters['track_authorization'],
            'auth-token',
          );
          return _json({'url': playlist});
        }
        if (request.url.toString() == playlist) {
          return http.Response(
            [
              '#EXTM3U',
              '#EXT-X-VERSION:7',
              '#EXT-X-KEY:METHOD=${encryptedPlaylist ? 'AES-128' : 'NONE'}',
              '#EXT-X-MAP:URI="$init"',
              '#EXTINF:10.0,',
              first,
              '#EXTINF:10.0,',
              second,
              '#EXT-X-ENDLIST',
            ].join('\n'),
            200,
          );
        }
        if (request.url.toString() == init) {
          return http.Response.bytes([1, 2], 200);
        }
        if (request.url.toString() == first) {
          return http.Response.bytes([3, 4], 200);
        }
        if (request.url.toString() == second) {
          return http.Response.bytes([5, 6], 200);
        }
        return _json({}, status: 404);
      });
    }

    test('lookup follows on.soundcloud.com short links', () async {
      final resolver = ProviderResolver(client: soundCloudClient());
      addTearDown(resolver.dispose);

      final track = await resolver.lookup('https://on.soundcloud.com/abc');

      expect(track.id, 'soundcloud:293');
      expect(track.title, 'Flickermood');
      expect(
        track.providerLink.toString(),
        'https://soundcloud.com/forss/flickermood',
      );
    });

    test('lookup resolves metadata and retries an expired client id', () async {
      final resolver = ProviderResolver(
        client: soundCloudClient(rejectClientOnce: true),
      );
      addTearDown(resolver.dispose);

      final track = await resolver.lookup(
        'https://soundcloud.com/forss/flickermood',
      );

      expect(track.id, 'soundcloud:293');
      expect(track.title, 'Flickermood');
      expect(track.artist, 'Forss');
      expect(track.durationMs, 213886);
      expect(
        track.artwork,
        'https://i1.sndcdn.com/artworks-000067273316-smsiqx-t500x500.jpg',
      );
      expect(track.providerName, 'SoundCloud');
      expect(
        track.providerLink.toString(),
        'https://soundcloud.com/forss/flickermood',
      );
      expect(track.sourceLabel, 'Источник: SoundCloud');
    });

    test('resolve concatenates HLS init and media segments', () async {
      final resolver = ProviderResolver(client: soundCloudClient());
      addTearDown(resolver.dispose);
      const track = Track(
        id: 'soundcloud:293',
        title: 'Flickermood',
        artist: 'Forss',
        source: 'https://soundcloud.com/forss/flickermood',
        sourceProvider: 'soundcloud',
        kind: 'discovery',
        remoteId: '293',
        durationMs: 213886,
      );

      final stream = await resolver.resolve(track);

      expect(stream.extension, '.m4a');
      expect(stream.url.toString(), playlist);
      expect(stream.track.title, 'Flickermood');
      expect((await stream.open().toList()).expand((c) => c), [
        1,
        2,
        3,
        4,
        5,
        6,
      ]);
    });

    test('rejects encrypted SoundCloud HLS playlist', () async {
      final resolver = ProviderResolver(
        client: soundCloudClient(encryptedPlaylist: true),
      );
      addTearDown(resolver.dispose);
      const track = Track(
        id: 'soundcloud:293',
        title: 'Flickermood',
        artist: 'Forss',
        source: 'https://soundcloud.com/forss/flickermood',
        sourceProvider: 'soundcloud',
        kind: 'discovery',
        remoteId: '293',
      );

      await _expectProviderError(
        () => resolver.resolve(track),
        'зашифрованный поток',
      );
    });
  });

  group('controller integration', () {
    // Covered in provider_playback_test.dart with real encrypted storage.
    test('lookup resolver stub is injectable', () async {
      final resolver = _LookupResolver(
        (input) async => const Track(
          id: 'youtube:abcdefghijk',
          title: 'Song',
          artist: 'Artist',
          source: 'https://music.youtube.com/watch?v=abcdefghijk',
          sourceProvider: 'youtube',
          kind: 'discovery',
          remoteId: 'abcdefghijk',
        ),
      );
      addTearDown(resolver.dispose);
      final track = await resolver.lookup('https://youtu.be/abcdefghijk');
      expect(track.id, 'youtube:abcdefghijk');
    });
  });
}
