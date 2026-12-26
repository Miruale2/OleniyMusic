import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oleniy_music/services/music_metadata.dart';
import 'package:path/path.dart' as p;
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/artwork_cache.dart';

const _url = 'https://avatars.yandex.net/cover.png';
const _apple = 'https://is1-ssl.mzstatic.com/image/cover.jpg';
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4//8/AAX+Av4N70a4AAAAAElFTkSuQmCC',
);

Track _track({
  String id = 'test',
  String? artwork = _url,
  String kind = 'hitmox',
  String title = 'Song',
  String artist = 'Artist',
  String album = '',
}) => Track(
  id: id,
  title: title,
  artist: artist,
  album: album,
  source: 'https://backend.invalid/private',
  artwork: artwork,
  kind: kind,
);

http.StreamedResponse _response({
  List<int>? bytes,
  int status = 200,
  Map<String, String> headers = const {},
  int? contentLength,
}) => http.StreamedResponse(
  Stream.value(bytes ?? _png),
  status,
  headers: headers,
  contentLength: contentLength,
);

class _Client extends http.BaseClient {
  final Future<http.StreamedResponse> Function(http.BaseRequest) handler;
  final requests = <http.BaseRequest>[];
  bool closed = false;

  _Client(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    requests.add(request);
    return handler(request);
  }

  @override
  void close() => closed = true;
}

// Keep the public constructor fixed. Scale only the service's deadlines in
// these tests; real filesystem IO and stream cancellation still execute.
Future<void> _withFastTimers(
  Future<void> Function() body, {
  bool expireNegative = false,
  Duration metadataTimeout = const Duration(milliseconds: 600),
}) => runZoned(
  body,
  zoneSpecification: ZoneSpecification(
    createTimer: (self, parent, zone, duration, callback) {
      final deadline =
          duration <= const Duration(seconds: 20) &&
          duration > const Duration(seconds: 1);
      final negative = expireNegative && duration == const Duration(minutes: 5);
      return parent.createTimer(
        zone,
        duration == const Duration(seconds: 90)
            ? metadataTimeout
            : deadline || negative
            ? const Duration(milliseconds: 60)
            : duration,
        callback,
      );
    },
  ),
);

Future<void> _until(bool Function() predicate) async {
  for (var i = 0; i < 1000 && !predicate(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  expect(predicate(), isTrue, reason: 'asynchronous operation did not start');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  final caches = <ArtworkCache>[];

  ArtworkCache cache(
    _Client client, {
    Future<Track?> Function(Track)? enrich,
    MusicMetadata? metadata,
  }) {
    final cache = ArtworkCache(
      directory,
      client: client,
      enrich: enrich,
      metadata: metadata,
    );
    caches.add(cache);
    return cache;
  }

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('artwork-test-');
  });
  tearDown(() async {
    for (final cache in caches) {
      cache.dispose();
    }
    caches.clear();
    // dispose() settles consumers immediately; allow cancelled work to unwind.
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await directory.delete(recursive: true);
  });

  test(
    'exact Yandex artwork replaces a failed lookup and survives offline restart',
    () async {
      const track = Track(
        id: 'server:1',
        kind: 'server',
        source: '',
        artist: 'Artist',
        title: 'Song',
        yandexId: '123',
      );
      final client = _Client((req) async {
        if (req.url.host == 'api.music.yandex.net') {
          return _response(
            bytes: utf8.encode(
              jsonEncode({
                'result': [
                  {'id': 123, 'coverUri': 'avatars.yandex.net/cover/%%'},
                ],
              }),
            ),
          );
        }
        return _response();
      });
      final first = cache(client);
      final paths = await Future.wait([
        first.resolve(track),
        first.resolve(track, highQuality: true),
      ]);
      expect(paths.first, isNotNull);
      expect(paths.last, paths.first);
      expect(client.requests.map((r) => r.url.toString()), [
        'https://api.music.yandex.net/tracks/123',
        'https://avatars.yandex.net/cover/600x600',
      ]);
      final offline = ArtworkCache(
        directory,
        client: client,
        allowNetwork: () => false,
      );
      caches.add(offline);
      expect(await offline.resolve(track), paths.first);
      expect(client.requests.length, 2);
    },
  );

  test('lazy download, absolute SHA256 filename and restart reuse', () async {
    final client = _Client((_) async => _response());
    final first = cache(client);
    expect(client.requests, isEmpty);
    const url = 'https://avatars.yandex.net/../../cover.png?name=../../evil';
    final path = await first.resolve(_track(artwork: url));
    final digest = sha256.convert(utf8.encode(Uri.parse(url).toString()));
    expect(path, p.join(directory.path, 'artwork-cache', '$digest.img'));
    expect(p.isAbsolute(path!), isTrue);
    expect(await File(path).readAsBytes(), _png);
    first.dispose();
    final restarted = cache(client);
    expect(await restarted.resolve(_track(artwork: url)), path);
    expect(client.requests.length, 1);
    expect(
      (await Directory(
        p.join(directory.path, 'artwork-cache'),
      ).list().toList()).every((entity) => entity is File),
      isTrue,
      reason: 'atomic write temporary directories must be removed',
    );
  });

  test('missing, empty or corrupt cached files are downloaded again', () async {
    final client = _Client((_) async => _response());
    final service = cache(client);
    final path = (await service.resolve(_track()))!;
    await File(path).delete();
    expect(await service.resolve(_track()), path);
    await File(path).writeAsBytes([]);
    expect(await service.resolve(_track()), path);
    await File(path).writeAsString('<html>not an image</html>');
    expect(await service.resolve(_track()), path);
    expect(client.requests.length, 4);
    expect(await File(path).readAsBytes(), _png);
  });

  test(
    'Hitmox headers isolated from Apple and all backend credentials',
    () async {
      final client = _Client(
        (_) async => _response(
          headers: {'set-cookie': 'session=must-not-be-replayed; Path=/'},
        ),
      );
      final service = cache(client);
      for (final url in [
        _url,
        'https://i.ytimg.com/cover.png',
        _apple,
        'https://is2-ssl.mzstatic.com/other.png',
      ]) {
        expect(await service.resolve(_track(artwork: url)), isNotNull);
      }
      for (final request in client.requests) {
        expect(request.followRedirects, isFalse);
        expect(request.maxRedirects, 0);
        expect(
          request.headers.keys.map((key) => key.toLowerCase()),
          isNot(contains(anyOf('authorization', 'cookie'))),
        );
        expect(request.headers['Referer'], isNull);
        expect(request.headers['User-Agent'], isNull);
      }
    },
  );

  test('rejects unsafe URLs and arbitrary source images', () async {
    final client = _Client((_) async => _response());
    final service = cache(client);
    for (final url in [
      'http://avatars.yandex.net/a',
      'https://yandex.net.evil.test/a',
      'https://evilmzstatic.com/a',
      'https://mzstatic.com.evil.test/a',
      'https://dzcdn.net/a',
      'https://other.dzcdn.net/a',
      'https://sub.cdn-images.dzcdn.net/a',
      'https://cdn-images.dzcdn.net.evil.test/a',
      'http://cdn-images.dzcdn.net/a',
      'https://arbitrary.example/cover.png',
      'https://user:pass@i.ytimg.com/a',
      'https://@i.ytimg.com/a',
      'https://i.ytimg.com:444/a',
      'https://127.0.0.1/a',
      'https://i.ytimg.com/a#fragment',
      'https://i.ytimg.com\\@evil.test/a',
      'https://i.ytimg.com/a\n',
      '//i.ytimg.com/a',
      'file:///tmp/art.png',
      'data:image/png;base64,anything',
      '',
    ]) {
      expect(await service.resolve(_track(artwork: url)), isNull, reason: url);
    }
    expect(client.requests, isEmpty);
  });

  test('exact approved dzcdn host downloads without Hitmox headers', () async {
    final client = _Client((_) async => _response());
    final service = cache(client);
    const url = 'https://cdn-images.dzcdn.net/images/cover/album.jpg';
    final path = await service.resolve(_track(artwork: url));
    expect(path, isNotNull);
    expect(await File(path!).readAsBytes(), _png);
    final request = client.requests.single;
    expect(request.url.toString(), url);
    expect(request.followRedirects, isFalse);
    expect(request.headers['User-Agent'], isNull);
    expect(request.headers['Referer'], isNull);
    expect(request.headers['Authorization'], isNull);
    expect(request.headers['Cookie'], isNull);
    expect(await service.resolve(_track(artwork: url)), path);
    expect(client.requests.length, 1);
  });

  test('demo without artwork skips metadata and network', () async {
    var enrichments = 0;
    final client = _Client((_) async => _response());
    final service = cache(
      client,
      enrich: (track) async {
        enrichments++;
        return _track(artwork: _apple);
      },
    );
    expect(await service.resolve(_track(artwork: null, kind: 'demo')), isNull);
    expect(await service.resolve(_track(artwork: ' ', kind: 'demo')), isNull);
    expect(enrichments, 0);
    expect(client.requests, isEmpty);
    expect(await service.resolve(_track(kind: 'demo')), isNotNull);
  });

  test('album artwork never falls back to song metadata', () async {
    final client = _Client((_) async => _response(status: 404));
    final service = cache(
      client,
      enrich: (_) async {
        fail('album tracks must never be enriched as songs');
      },
    );
    expect(await service.resolve(_track(kind: 'album', artwork: null)), isNull);
    expect(await service.resolve(_track(kind: 'album')), isNull);
    expect(client.requests.length, 1);
  });

  test(
    'data artwork persists with validated MIME and signature, no network',
    () async {
      final client = _Client((_) async => _response());
      final service = cache(client);
      final inline = 'data:image/png;base64,${base64Encode(_png)}';
      final path = await service.resolve(_track(artwork: inline));
      expect(path, isNotNull);
      expect(p.isAbsolute(path!), isTrue);
      expect(await File(path).readAsBytes(), _png);
      final restarted = cache(client);
      expect(await restarted.resolve(_track(artwork: inline)), path);
      for (final invalid in [
        'data:text/html;base64,${base64Encode(_png)}',
        'data:image/jpeg;base64,${base64Encode(_png)}',
        'data:image/svg+xml;base64,${base64Encode(utf8.encode('<svg/>'))}',
        'data:image/png;base64,${base64Encode(utf8.encode('not an image'))}',
        'data:image/png;base64,%%%invalid',
        'data:image/png,not-base64',
        'data:image/png;base64,${base64Encode(List.filled(8 * 1024 * 1024 + 1, 0))}',
      ]) {
        expect(await service.resolve(_track(artwork: invalid)), isNull);
      }
      expect(client.requests, isEmpty);
    },
  );

  test('checks explicit MIME while allowing absent and binary MIME', () async {
    for (final mime in [
      'image/png',
      'image/jpeg; charset=binary',
      'image/webp',
      'image/gif',
      'application/octet-stream',
      'text/html',
      'application/json',
    ]) {
      final service = cache(
        _Client((_) async => _response(headers: {'content-type': mime})),
      );
      expect(
        await service.resolve(
          _track(artwork: '$_url?mime=$mime'.replaceAll(' ', '%20')),
        ),
        mime.startsWith('text/') || mime == 'application/json'
            ? isNull
            : isNotNull,
      );
    }
  });

  test('fallback exact metadata cover and persistent fallback alias', () async {
    var enrichments = 0;
    final client = _Client(
      (request) async => request.url.host.endsWith('yandex.net')
          ? _response(status: 404)
          : _response(),
    );
    final service = cache(
      client,
      enrich: (track) async {
        expect(track.title, 'Song');
        enrichments++;
        return _track(artwork: _apple);
      },
    );
    final path = await service.resolve(_track());
    expect(path, isNotNull);
    expect(client.requests.map((request) => request.url.toString()), [
      _url,
      _apple,
    ]);
    service.dispose();
    final restarted = cache(
      client,
      enrich: (_) async {
        fail('persisted cover should not need enrichment');
      },
    );
    expect(await restarted.resolve(_track()), path);
    expect(enrichments, 1);
    expect(client.requests.length, 2);
  });

  test('missing art uses metadata, valid original never enriches', () async {
    var enrichments = 0;
    final service = cache(
      _Client((_) async => _response()),
      enrich: (_) async {
        enrichments++;
        return _track(artwork: _apple);
      },
    );
    expect(await service.resolve(_track()), isNotNull);
    expect(enrichments, 0);
    expect(await service.resolve(_track(artwork: null)), isNotNull);
    expect(enrichments, 1);
  });

  test(
    'metadata mismatch, unsafe fallback and exceptions return null',
    () async {
      for (final enriched in [
        _track(artwork: _apple, title: 'Different song'),
        _track(artwork: _apple, artist: 'Different artist'),
        _track(artwork: 'https://evil.example/cover.png'),
        _track(artwork: _url),
        null,
      ]) {
        final client = _Client((_) async => _response(status: 404));
        final service = cache(client, enrich: (_) async => enriched);
        expect(await service.resolve(_track()), isNull);
        expect(client.requests.length, 1);
      }
      final service = cache(
        _Client((_) async => throw const SocketException('offline')),
        enrich: (_) async => throw StateError('metadata offline'),
      );
      expect(await service.resolve(_track()), isNull);
    },
  );

  test(
    'accepts decodable PNG and rejects HTML and signature-only fakes',
    () async {
      final signatures = <List<int>>[_png];
      for (var i = 0; i < signatures.length; i++) {
        final service = cache(
          _Client((_) async => _response(bytes: signatures[i])),
        );
        expect(
          await service.resolve(_track(artwork: '$_url?valid=$i')),
          isNotNull,
        );
      }
      for (final bytes in [
        [0xff, 0xd8, 0xff, 0xe0],
        ascii.encode('GIF87a'),
        ascii.encode('GIF89a'),
        [...ascii.encode('RIFF'), 12, 0, 0, 0, ...ascii.encode('WEBP')],
        <int>[],
        utf8.encode('<html>not an image</html>'),
        ascii.encode('RIFF........WAVE'),
        [0xff, 0xd8],
        [0x89, 0x50, 0x4e, 0x47],
      ]) {
        final service = cache(
          _Client(
            (_) async =>
                _response(bytes: bytes, headers: {'content-type': 'image/png'}),
          ),
        );
        expect(await service.resolve(_track()), isNull);
      }
    },
  );

  test(
    'redirect rejected without consuming body or following location',
    () async {
      var cancelled = false;
      final stream = StreamController<List<int>>(
        onCancel: () => cancelled = true,
      );
      final client = _Client(
        (_) async => http.StreamedResponse(
          stream.stream,
          302,
          headers: {'location': 'https://evil.test/image'},
        ),
      );
      expect(await cache(client).resolve(_track()), isNull);
      expect(client.requests.length, 1);
      expect(cancelled, isTrue);
      await stream.close();
    },
  );

  test(
    'oversize header and streamed overflow cancel without persisting',
    () async {
      for (final declared in [true, false]) {
        var cancelled = false;
        final stream = StreamController<List<int>>(
          onCancel: () => cancelled = true,
        );
        final client = _Client(
          (_) async => http.StreamedResponse(
            stream.stream,
            200,
            contentLength: declared ? 8 * 1024 * 1024 + 1 : null,
          ),
        );
        final result = cache(client).resolve(_track());
        if (!declared) {
          stream.add(_png);
          stream.add(List.filled(8 * 1024 * 1024, 0));
        }
        expect(await result, isNull);
        expect(cancelled, isTrue);
        expect(
          await Directory(p.join(directory.path, 'artwork-cache')).exists(),
          isFalse,
        );
        await stream.close();
      }
    },
  );

  test('exactly 8MB allowed, truncated content-length rejected', () async {
    final bytes = List<int>.filled(8 * 1024 * 1024, 0)..setAll(0, _png);
    expect(
      await cache(
        _Client((_) async => _response(bytes: bytes)),
      ).resolve(_track()),
      isNotNull,
    );
    final truncated = cache(
      _Client((_) async => _response(contentLength: _png.length + 1)),
    );
    expect(await truncated.resolve(_track(artwork: '$_url?truncated')), isNull);
  });

  test('stream timeout cancels a stalled body and releases queue', () async {
    await _withFastTimers(() async {
      var cancelled = false;
      final stream = StreamController<List<int>>(
        onCancel: () => cancelled = true,
      );
      final client = _Client(
        (_) async => http.StreamedResponse(stream.stream, 200),
      );
      final service = cache(client);
      final results = List.generate(
        5,
        (i) => service.resolve(_track(id: '$i')),
      );
      expect(await Future.wait(results), everyElement(isNull));
      expect(cancelled, isTrue);
      await stream.close();
    });
  });

  test('connect timeout aborts and discards a late response', () async {
    await _withFastTimers(() async {
      final response = Completer<http.StreamedResponse>();
      final client = _Client((_) => response.future);
      final service = cache(client);
      expect(await service.resolve(_track()), isNull);
      var aborted = false;
      unawaited(
        (client.requests.single as http.AbortableRequest).abortTrigger!.then(
          (_) => aborted = true,
        ),
      );
      await _until(() => aborted);
      var cancelled = false;
      final body = StreamController<List<int>>(
        onCancel: () => cancelled = true,
      );
      response.complete(http.StreamedResponse(body.stream, 200));
      await _until(() => cancelled);
      await body.close();
    });
  });

  test(
    'slow trickle obeys total body deadline, not just idle timeout',
    () async {
      await _withFastTimers(() async {
        var cancelled = false;
        final body = StreamController<List<int>>(
          onCancel: () => cancelled = true,
        );
        final pulse = Timer.periodic(
          const Duration(milliseconds: 5),
          (_) => body.add([0]),
        );
        final service = cache(
          _Client((_) async => http.StreamedResponse(body.stream, 200)),
        );
        final clock = Stopwatch()..start();
        expect(await service.resolve(_track()), isNull);
        expect(cancelled, isTrue);
        expect(clock.elapsed, lessThan(const Duration(milliseconds: 500)));
        pulse.cancel();
        await body.close();
      });
    },
  );

  test(
    'deduplicates same track and same URL across different tracks',
    () async {
      final response = Completer<http.StreamedResponse>();
      final client = _Client((_) => response.future);
      final service = cache(client);
      final a = service.resolve(_track());
      final b = service.resolve(_track());
      expect(identical(a, b), isTrue);
      final c = service.resolve(_track(id: 'other'));
      await _until(() => client.requests.isNotEmpty);
      response.complete(_response());
      final paths = await Future.wait([a, b, c]);
      expect(paths, everyElement(paths.first));
      expect(paths.first, isNotNull);
      expect(client.requests.length, 1);
    },
  );

  test(
    'max four downloads at once; bounded queue settles on dispose',
    () async {
      var active = 0;
      var peak = 0;
      final releases = <Completer<http.StreamedResponse>>[];
      final client = _Client((_) {
        active++;
        if (active > peak) peak = active;
        final response = Completer<http.StreamedResponse>();
        releases.add(response);
        return response.future.whenComplete(() => active--);
      });
      final service = cache(client);
      final futures = List.generate(
        12,
        (i) => service.resolve(_track(artwork: '$_url?i=$i')),
      );
      await _until(() => releases.length == 4);
      expect(client.requests.length, 4);
      for (var i = 0; i < 12; i++) {
        await _until(() => releases.length > i);
        releases[i].complete(_response());
      }
      expect(await Future.wait(futures), everyElement(isNotNull));
      expect(peak, 4);

      final blocked = cache(
        _Client((_) => Completer<http.StreamedResponse>().future),
      );
      final pending = List.generate(
        300,
        (i) => blocked.resolve(_track(artwork: '$_url?blocked=$i')),
      );
      expect(
        await pending.last,
        isNull,
        reason: 'excess queue entries rejected',
      );
      blocked.dispose();
      expect(await Future.wait(pending), everyElement(isNull));
    },
  );

  test(
    'negative cache suppresses retries; refresh bypasses both caches',
    () async {
      var fail = true;
      final client = _Client((_) async => _response(status: fail ? 503 : 200));
      final service = cache(client);
      expect(await service.resolve(_track()), isNull);
      expect(await service.resolve(_track()), isNull);
      expect(client.requests.length, 1);
      fail = false;
      final path = await service.resolve(_track(), refresh: true);
      expect(path, isNotNull);
      expect(await service.resolve(_track()), path);
      expect(client.requests.length, 2);
      expect(await service.resolve(_track(), refresh: true), path);
      expect(client.requests.length, 3);
    },
  );

  test('negative entry expires at five minutes and retry succeeds', () async {
    await _withFastTimers(() async {
      var fail = true;
      final client = _Client((_) async => _response(status: fail ? 404 : 200));
      final service = cache(client);
      expect(await service.resolve(_track()), isNull);
      fail = false;
      expect(await service.resolve(_track()), isNull);
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(await service.resolve(_track()), isNotNull);
      expect(client.requests.length, 2);
    }, expireNegative: true);
  });

  test('negative memory is bounded and oldest entry can retry', () async {
    final client = _Client((_) async => _response(status: 404));
    final service = cache(client);
    for (var i = 0; i < 257; i++) {
      expect(await service.resolve(_track(id: '$i')), isNull);
    }
    expect(client.requests.length, 257);
    await service.resolve(_track(id: '256'));
    expect(client.requests.length, 257);
    await service.resolve(_track(id: '0'));
    expect(client.requests.length, 258);
  });

  test(
    'dispose cancels stream, settles callers and preserves injected client',
    () async {
      var cancelled = false;
      final body = StreamController<List<int>>(
        onCancel: () => cancelled = true,
      );
      final client = _Client(
        (_) async => http.StreamedResponse(body.stream, 200),
      );
      final service = cache(client);
      final result = service.resolve(_track());
      await _until(() => body.hasListener);
      service.dispose();
      service.dispose();
      expect(await result, isNull);
      await _until(() => cancelled);
      expect(client.closed, isFalse);
      expect(await service.resolve(_track(), refresh: true), isNull);
      expect(client.requests.length, 1);
      await body.close();
    },
  );

  test('dispose settles a stalled metadata lookup', () async {
    var started = false;
    final service = cache(
      _Client((_) async => _response()),
      enrich: (_) {
        started = true;
        return Completer<Track?>().future;
      },
    );
    final result = service.resolve(_track(artwork: null));
    await _until(() => started);
    service.dispose();
    expect(await result, isNull);
  });

  test(
    'four queued metadata covers use the separate 90 second deadline',
    () async {
      await _withFastTimers(() async {
        var enrichments = 0;
        var tail = Future<void>.value();
        final client = _Client((_) async => _response());
        final service = cache(
          client,
          enrich: (track) {
            enrichments++;
            final ready = tail.then(
              (_) => Future<void>.delayed(const Duration(milliseconds: 40)),
            );
            tail = ready;
            return ready.then(
              (_) => _track(
                id: track.id,
                artwork:
                    'https://cdn-images.dzcdn.net/images/cover/${track.id}.jpg',
              ),
            );
          },
        );
        final futures = List.generate(
          4,
          (i) => service.resolve(_track(id: 'queued-$i', artwork: null)),
        );
        expect(await Future.wait(futures), everyElement(isNotNull));
        expect(enrichments, 4);
        expect(client.requests.length, 4);
      });
    },
  );

  test('metadata deadline still bounds a stalled enrichment', () async {
    await _withFastTimers(() async {
      final client = _Client((_) async => _response());
      final service = cache(client, enrich: (_) => Completer<Track?>().future);
      expect(await service.resolve(_track(artwork: null)), isNull);
      expect(client.requests, isEmpty);
    }, metadataTimeout: const Duration(milliseconds: 60));
  });

  group('matched iTunes high quality', () {
    const appleOriginal =
        'https://is1-ssl.mzstatic.com/image/100x100bb.jpg?token=100x100bb.jpg';
    final searches = <Uri>[];
    MusicMetadata metadata({List<Map<String, Object?>>? rows}) {
      final service = MusicMetadata(
        requestInterval: Duration.zero,
        client: MockClient((request) async {
          searches.add(request.url);
          return http.Response(
            jsonEncode({
              'results':
                  rows ??
                  [
                    {
                      'wrapperType': 'track',
                      'kind': 'song',
                      'trackId': 12,
                      'artistId': 34,
                      'collectionId': 56,
                      'trackName': 'Song',
                      'artistName': 'Artist',
                      'collectionName': 'Album',
                      'artworkUrl100': appleOriginal,
                      'trackTimeMillis': 180000,
                    },
                  ],
            }),
            200,
          );
        }),
      );
      addTearDown(service.dispose);
      return service;
    }

    setUp(searches.clear);

    test(
      'HQ opts in; thumbnail source returns without enrichment or search',
      () async {
        final client = _Client((_) async => _response());
        final service = cache(
          client,
          metadata: metadata(),
          enrich: (_) async {
            fail(
              'working thumbnails and HQ must not invoke mutating enrichment',
            );
          },
        );
        final thumbnail = await service.resolveThumbnail(_track());
        expect(thumbnail, isNotNull);
        expect(searches, isEmpty);
        expect(client.requests.single.url.toString(), _url);
        final hq = await service.resolve(_track(), highQuality: true);
        expect(hq, isNot(thumbnail));
        expect(searches.length, 1);
        expect(searches.single.queryParameters, {
          'term': 'Artist Song',
          'entity': 'song',
          'limit': '10',
        });
        expect(client.requests.last.url.path, '/image/3000x3000bb.jpg');
        expect(
          client.requests.last.url.queryParameters['token'],
          '100x100bb.jpg',
        );
        expect(await service.resolveThumbnail(_track()), thumbnail);
        expect(client.requests.length, 2);
      },
    );

    for (final bad3000 in ['404', 'html', 'truncated']) {
      test('3000 $bad3000 falls through to decoded 1000', () async {
        final client = _Client((request) async {
          if (request.url.path.endsWith('3000x3000bb.jpg')) {
            return switch (bad3000) {
              '404' => _response(status: 404),
              'html' => _response(
                bytes: utf8.encode('<html>no image</html>'),
                headers: {'content-type': 'image/jpeg'},
              ),
              _ => _response(bytes: [0xff, 0xd8, 0xff, 0xe0]),
            };
          }
          return _response();
        });
        final service = cache(client, metadata: metadata());
        final path = await service.resolve(_track(), highQuality: true);
        expect(path, isNotNull);
        expect(await File(path!).readAsBytes(), _png);
        expect(client.requests.map((r) => r.url.path), [
          '/image/3000x3000bb.jpg',
          '/image/1000x1000bb.jpg',
        ]);
        // Remember the successful size rather than probing 3000 every render.
        expect(await service.resolve(_track(), highQuality: true), path);
        expect(client.requests.length, 2);
        expect(searches.length, 1);
      });
    }

    test(
      'both enlarged sizes fail; exact original remains available',
      () async {
        final client = _Client(
          (request) async => request.url.path.endsWith('/100x100bb.jpg')
              ? _response()
              : _response(status: 404),
        );
        final service = cache(client, metadata: metadata());
        expect(await service.resolve(_track(), highQuality: true), isNotNull);
        expect(client.requests.map((r) => r.url.toString()), [
          appleOriginal.replaceFirst('/100x100bb.jpg', '/3000x3000bb.jpg'),
          appleOriginal.replaceFirst('/100x100bb.jpg', '/1000x1000bb.jpg'),
          appleOriginal,
        ]);
      },
    );

    test(
      'all sizes fail; source retained and failed probes cached across restart',
      () async {
        final client = _Client(
          (request) async => request.url.host.endsWith('mzstatic.com')
              ? _response(status: 404)
              : _response(),
        );
        final service = cache(client, metadata: metadata());
        final source = await service.resolveThumbnail(_track());
        expect(await service.resolve(_track(), highQuality: true), source);
        expect(client.requests.length, 4);
        service.dispose();
        final restarted = cache(client, metadata: metadata());
        expect(
          await restarted.resolve(
            _track(id: 'another-provider'),
            highQuality: true,
          ),
          source,
        );
        expect(client.requests.length, 4);
        expect(searches.length, 1);
      },
    );

    test(
      'match miss keeps source and persists negative lookup with TTL',
      () async {
        final client = _Client((_) async => _response());
        final service = cache(client, metadata: metadata(rows: []));
        final source = await service.resolveThumbnail(_track());
        expect(await service.resolve(_track(), highQuality: true), source);
        expect(searches.length, 1);
        service.dispose();
        final restarted = cache(client, metadata: metadata(rows: []));
        expect(
          await restarted.resolve(_track(id: 'other'), highQuality: true),
          source,
        );
        expect(searches.length, 1);
        final files = await Directory(
          p.join(directory.path, 'artwork-cache'),
        ).list().toList();
        final lookup = files.whereType<File>().singleWhere(
          (f) => f.path.endsWith('.itunes.json'),
        );
        final data =
            jsonDecode(await lookup.readAsString()) as Map<String, dynamic>;
        data['expires'] = 0;
        await lookup.writeAsString(jsonEncode(data));
        restarted.dispose();
        final expired = cache(client, metadata: metadata(rows: []));
        expect(await expired.resolve(_track(), highQuality: true), source);
        expect(searches.length, 2);
        expect(client.requests.length, 1);
      },
    );

    test(
      'HQ positive disk cache shared across provider IDs and duration changes',
      () async {
        final client = _Client((_) async => _response());
        final service = cache(client, metadata: metadata());
        final path = await service.resolve(_track(), highQuality: true);
        expect(path, isNotNull);
        service.dispose();
        final restarted = cache(client, metadata: metadata());
        expect(
          await restarted.resolve(
            _track(id: 'dz:99').copyWith(durationMs: 180000),
            highQuality: true,
          ),
          path,
        );
        expect(searches.length, 1);
        expect(client.requests.length, 1);
        // A late incompatible duration rejects the cached match, keeping source.
        final fallback = await restarted.resolve(
          _track(id: 'bad-duration').copyWith(durationMs: 240000),
          highQuality: true,
        );
        expect(fallback, isNotNull);
        expect(fallback, isNot(path));
        expect(searches.length, 1);
        expect(client.requests.length, 2);
      },
    );

    test('coalesces lookup and HQ download across provider IDs', () async {
      final gate = Completer<http.StreamedResponse>();
      final client = _Client((_) => gate.future);
      final service = cache(client, metadata: metadata());
      final a = service.resolve(_track(id: 'one'), highQuality: true);
      final b = service.resolve(_track(id: 'two'), highQuality: true);
      await _until(() => client.requests.isNotEmpty);
      gate.complete(_response());
      final paths = await Future.wait([a, b]);
      expect(paths.first, isNotNull);
      expect(paths, everyElement(paths.first));
      expect(searches.length, 1);
      expect(client.requests.length, 1);
    });

    test(
      'shared pure metadata fixes a failed thumbnail without any HQ probes',
      () async {
        final client = _Client(
          (request) async => request.url.host.endsWith('yandex.net')
              ? _response(status: 404)
              : _response(),
        );
        final service = cache(
          client,
          metadata: metadata(),
          enrich: (_) async {
            fail('shared metadata must not invoke a mutating callback');
          },
        );
        expect(await service.resolveThumbnail(_track()), isNotNull);
        expect(client.requests.map((r) => r.url.toString()), [
          _url,
          appleOriginal,
        ]);
        expect(searches.length, 1);
      },
    );

    test(
      'refresh bypasses HQ lookup and winner; corrupt lookup is recoverable',
      () async {
        final client = _Client((_) async => _response());
        final service = cache(client, metadata: metadata());
        final path = await service.resolve(_track(), highQuality: true);
        expect(path, isNotNull);
        expect(
          await service.resolve(_track(), highQuality: true, refresh: true),
          path,
        );
        expect(searches.length, 2);
        expect(client.requests.length, 2);
        service.dispose();
        final files = await Directory(
          p.join(directory.path, 'artwork-cache'),
        ).list().toList();
        final lookup = files.whereType<File>().singleWhere(
          (f) => f.path.endsWith('.itunes.json'),
        );
        await lookup.writeAsString('{corrupt');
        final restarted = cache(client, metadata: metadata());
        expect(await restarted.resolve(_track(), highQuality: true), path);
        expect(searches.length, 3);
        expect(client.requests.length, 2);
      },
    );

    test('stalled HQ metadata never holds thumbnail transfer slots', () async {
      final never = MusicMetadata(
        requestInterval: Duration.zero,
        client: MockClient((_) => Completer<http.Response>().future),
      );
      addTearDown(never.dispose);
      final client = _Client((_) async => _response());
      final service = cache(client, metadata: never);
      final waiting = List.generate(
        4,
        (i) => service.resolve(
          _track(id: 'hq-$i', title: 'Song $i'),
          highQuality: true,
        ),
      );
      expect(
        await service
            .resolveThumbnail(_track(id: 'visible'))
            .timeout(const Duration(seconds: 2)),
        isNotNull,
      );
      service.dispose();
      expect(await Future.wait(waiting), everyElement(isNull));
    });

    test('HQ queued images run ahead of waiting thumbnails', () async {
      final releases = <Completer<http.StreamedResponse>>[];
      final client = _Client((_) {
        final release = Completer<http.StreamedResponse>();
        releases.add(release);
        return release.future;
      });
      final service = cache(client, metadata: metadata());
      final thumbs = List.generate(
        6,
        (i) =>
            service.resolveThumbnail(_track(id: '$i', artwork: '$_url?i=$i')),
      );
      await _until(() => releases.length == 4);
      final hq = service.resolve(_track(id: 'current'), highQuality: true);
      // Wait until metadata is persisted and the HQ transfer has been queued.
      await _until(() => searches.length == 1);
      await Future<void>.delayed(const Duration(milliseconds: 25));
      releases.first.complete(_response());
      await _until(() => releases.length == 5);
      expect(client.requests[4].url.path, '/image/3000x3000bb.jpg');
      service.dispose();
      expect(await hq, isNull);
      expect(await Future.wait(thumbs), hasLength(6));
      for (final release in releases.skip(1)) {
        release.complete(_response());
      }
    });
  });

  test(
    'local embedded cover inside store returns absolute without network',
    () async {
      final art = File(p.join(directory.path, 'artwork', 'embedded.png'));
      await art.parent.create(recursive: true);
      await art.writeAsBytes(_png);
      final client = _Client((_) async => _response());
      final service = cache(client);
      expect(
        await service.resolve(_track(artwork: art.path, kind: 'local')),
        art.absolute.path,
      );
      expect(client.requests, isEmpty);
      expect(
        await Directory(p.join(directory.path, 'artwork-cache')).exists(),
        isFalse,
      );
    },
  );

  test(
    'local paths reject external, sibling, traversal, URI and symlink escape',
    () async {
      final external = await Directory.systemTemp.createTemp('external-art-');
      try {
        final art = File(p.join(external.path, 'cover.png'));
        await art.writeAsBytes(_png);
        final sibling = Directory('${directory.path}-sibling');
        await sibling.create();
        addTearDown(() => sibling.delete(recursive: true));
        final siblingArt = File(p.join(sibling.path, 'cover.png'));
        await siblingArt.writeAsBytes(_png);
        final link = Link(p.join(directory.path, 'escape.png'));
        await link.create(art.path);
        final client = _Client((_) async => _response());
        final service = cache(client);
        for (final path in [
          art.path,
          siblingArt.path,
          '${directory.path}/../${p.basename(external.path)}/cover.png',
          link.path,
          art.uri.toString(),
          'artwork/relative.png',
        ]) {
          expect(
            await service.resolve(_track(artwork: path, kind: 'local')),
            isNull,
          );
        }
        expect(client.requests, isEmpty);
      } finally {
        await external.delete(recursive: true);
      }
    },
  );

  test('local artwork requires existing, nonempty bounded image', () async {
    final client = _Client((_) async => _response());
    final service = cache(client);
    final art = File(p.join(directory.path, 'embedded.png'));
    expect(await service.resolve(_track(artwork: art.path)), isNull);
    await art.writeAsBytes([]);
    expect(
      await service.resolve(_track(artwork: art.path), refresh: true),
      isNull,
    );
    await art.writeAsString('<html>fake</html>');
    expect(
      await service.resolve(_track(artwork: art.path), refresh: true),
      isNull,
    );
    final writer = await art.open(mode: FileMode.write);
    await writer.writeFrom(_png);
    await writer.truncate(8 * 1024 * 1024 + 1);
    await writer.close();
    expect(
      await service.resolve(_track(artwork: art.path), refresh: true),
      isNull,
    );
    await art.writeAsBytes(_png);
    expect(
      await service.resolve(_track(artwork: art.path), refresh: true),
      art.path,
    );
    expect(client.requests, isEmpty);
  });
}
