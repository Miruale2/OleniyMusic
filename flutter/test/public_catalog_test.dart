import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/public_catalog.dart';

// Reuse the tracked Kotlin fixtures. Flutter tests run from flutter/; no
// developer-specific paths or temporary files are required.
const fixtures = '../android/app/src/test/resources/hitmox';
String fixture(String name) => File('$fixtures/$name.html').readAsStringSync();
Track track({
  String source = '${PublicCatalog.virtualOrigin}/track/81423717',
  String kind = 'hitmox',
}) => Track(
  id: 'hitmox:81423717',
  title: 't',
  artist: 'a',
  source: source,
  kind: kind,
);
String item(
  String url, {
  String id = '123',
  String title = 'title',
  String duration = '03:39',
  String? image,
  String artist = '',
  String content = '',
  Map<String, Object?> metadata = const {},
}) =>
    '<div data-musmeta=\'${jsonEncode({'id': id, 'title': title, 'url': url, 'img': image, 'artist': artist, ...metadata})}\'><span class="track__fulltime">$duration</span>$content</div>';
PublicCatalog catalog(String html, {Duration? readTimeout}) => PublicCatalog(
  client: MockClient(
    (r) async => utfResponse(r.url.path == '/' ? '<html/>' : html, 200),
  ),
  readTimeout: readTimeout ?? const Duration(seconds: 25),
);

http.Response utfResponse(
  String text,
  int status, {
  Map<String, String> headers = const {},
}) => http.Response.bytes(utf8.encode(text), status, headers: headers);

void main() {
  test(
    'search audio is probed once, concurrent resolves and replays reuse it',
    () async {
      final requests = <String>[];
      final p = PublicCatalog(
        client: MockClient((request) async {
          requests.add(request.url.path);
          if (request.url.path == '/') return utfResponse('', 200);
          if (request.url.path == '/search') {
            return utfResponse(item('/fast.mp3', id: '123'), 200);
          }
          if (request.url.path == '/fast.mp3') {
            return http.Response.bytes(
              [0x49, 0x44, 0x33],
              206,
              headers: {'content-type': 'audio/mpeg'},
            );
          }
          throw StateError('Unexpected request: ${request.url}');
        }),
      );
      final result = await p.search(query: 'song');
      final sources = await Future.wait([
        p.resolve(result.tracks.single),
        p.resolve(result.tracks.single),
      ]);
      expect(sources.first.path, '/fast.mp3');
      expect(sources.last, sources.first);
      expect(await p.resolve(result.tracks.single), sources.first);
      expect(requests, ['/', '/search', '/fast.mp3']);
      await p.search(query: 'song');
      expect(requests, ['/', '/search', '/fast.mp3']);
      p.refreshSearch();
      await p.search(query: 'song');
      expect(requests, ['/', '/search', '/fast.mp3', '/search']);
      p.dispose();
    },
  );

  test('homepage outage does not prevent a healthy search endpoint', () async {
    final p = PublicCatalog(
      client: MockClient((request) async {
        if (request.url.path == '/') return utfResponse('', 503);
        return utfResponse(fixture('search'), 200);
      }),
    );
    expect((await p.search(query: 'ENZRO')).tracks, isNotEmpty);
    p.dispose();
  });

  test(
    'pagination keeps the successful normalized query instead of the empty exact query',
    () async {
      final requests = <Uri>[];
      final p = PublicCatalog(
        client: MockClient((request) async {
          requests.add(request.url);
          if (request.url.path == '/') return utfResponse('', 200);
          return utfResponse(
            request.url.queryParameters['q'] == 'enzro'
                ? fixture('search').replaceAll('q=ENZRO', 'q=enzro')
                : '<html/>',
            200,
          );
        }),
      );
      final first = await p.search(query: 'ENZRO!');
      expect(first.nextOffset, 48);
      await p.search(query: 'ENZRO!', offset: first.nextOffset!);
      expect(requests.last.path, '/search/start/48');
      expect(requests.last.queryParameters['q'], 'enzro');
      p.dispose();
    },
  );

  test(
    'punctuation and ё fallback is used only when the exact search is empty',
    () async {
      final queries = <String>[];
      final p = PublicCatalog(
        client: MockClient((request) async {
          if (request.url.path == '/') return utfResponse('', 200);
          final q = request.url.queryParameters['q']!;
          queries.add(q);
          return utfResponse(
            q == 'елка трек' ? fixture('search') : '<html/>',
            200,
          );
        }),
      );
      expect((await p.search(query: 'Ёлка — трек!')).tracks, isNotEmpty);
      expect(queries, ['Ёлка — трек!', 'елка трек']);
      p.dispose();
    },
  );

  test(
    'empty search is not cached and a retry can find newly available music',
    () async {
      var attempts = 0;
      final p = PublicCatalog(
        client: MockClient((request) async {
          if (request.url.path == '/') return utfResponse('', 200);
          return utfResponse(
            ++attempts == 1 ? '<html/>' : fixture('search'),
            200,
          );
        }),
      );
      expect((await p.search(query: 'artist')).tracks, isEmpty);
      expect((await p.search(query: 'artist')).tracks, isNotEmpty);
      expect(attempts, 2);
      p.dispose();
    },
  );

  test(
    'expired listing audio is refreshed from detail after a forbidden response',
    () async {
      final requests = <String>[];
      final p = PublicCatalog(
        client: MockClient((request) async {
          requests.add(request.url.path);
          if (request.url.path == '/') return utfResponse('', 200);
          if (request.url.path == '/search') {
            return utfResponse(item('/old.mp3'), 200);
          }
          if (request.url.path == '/old.mp3') return utfResponse('', 403);
          if (request.url.path == '/song/123') {
            return utfResponse(item('/fresh.mp3'), 200);
          }
          return http.Response.bytes(
            [0x49, 0x44, 0x33],
            206,
            headers: {'content-type': 'audio/mpeg'},
          );
        }),
      );
      final page = await p.search(query: 'artist');
      expect((await p.resolve(page.tracks.single)).path, '/fresh.mp3');
      expect(requests, ['/', '/search', '/old.mp3', '/song/123', '/fresh.mp3']);
      p.dispose();
    },
  );
  test('a temporary search HTTP 503 gets one bounded retry', () async {
    var requests = 0;
    final p = PublicCatalog(
      retryDelay: Duration.zero,
      client: MockClient((request) async {
        if (request.url.path == '/') return utfResponse('', 200);
        return utfResponse(
          ++requests == 1 ? '' : fixture('search'),
          requests == 1 ? 503 : 200,
        );
      }),
    );
    expect((await p.search(query: 'artist')).tracks, isNotEmpty);
    expect(requests, 2);
    p.dispose();
  });

  test(
    'artist cards from recorded live layout preserve order and artwork',
    () async {
      final p = catalog(
        '${fixture('small-search')}<aside><a href="/artist/999">sidebar</a></aside>',
      );
      final page = await p.search(query: 'ксюшенька');
      expect(page.artists.map((a) => a.id), ['763269', '754687', '783210']);
      expect(page.artists.map((a) => a.name), [
        'ксюшенька.',
        'ксюшенька.',
        'ксюшенька',
      ]);
      expect(
        page.artists.first.artwork,
        startsWith('https://avatars.yandex.net/'),
      );
      expect(
        page.artists[1].artwork,
        startsWith('https://cdn-images.dzcdn.net/'),
      );
      expect(() => page.artists.clear(), throwsUnsupportedError);
      expect(CatalogPage(tracks: []).artists, isEmpty);
    },
  );
  test(
    'artist lookup prefers exact name to substring and collaboration',
    () async {
      final requests = <Uri>[];
      final p = PublicCatalog(
        client: MockClient((r) async {
          requests.add(r.url);
          if (r.url.path == '/search') {
            return utfResponse('''
<a class="album-link" href="/artist/11"><span class="album-title">ENZROY</span></a>
<a class="album-link" href="/artist/12">ENZRO feat. Friend</a>
<a class="album-link" href="/artist/941398"><span class="album-title">ENZRO</span>
<img data-src="//avatars.yandex.net/a.jpg"></a>''', 200);
          }
          return utfResponse(fixture('top'), 200);
        }),
      );
      final page = await p.artistPage('  enzro\u00a0');
      expect(requests.map((r) => r.path), ['/', '/search', '/artist/941398']);
      expect(page.artists.single.name, 'ENZRO');
      expect(page.artists.single.artwork, 'https://avatars.yandex.net/a.jpg');
      expect(page.tracks.first.artistId, '941398');
      expect(page.tracks[2].artistId, isEmpty);
    },
  );
  test(
    'multiartist lookup accepts individual credits without substring matches',
    () async {
      for (final name in ['Друг, Ёлка', 'Друг FEAT. Ёлка', 'Друг & Ёлка']) {
        final p = PublicCatalog(
          client: MockClient(
            (r) async => utfResponse(
              r.url.path == '/search'
                  ? '<a class="album-link" href="/artist/42">$name</a>'
                  : item('/audio.mp3', artist: name),
              200,
            ),
          ),
        );
        final page = await p.artistPage('елка');
        expect(page.artists.single.id, '42', reason: name);
        expect(page.tracks.single.artistId, '42');
      }
      final missing = await catalog(
        '<a class="album-link" href="/artist/42">Ёлка Band</a>${item('/a', artist: 'Ёлка')}',
      ).artistPage('Ёлка');
      expect(missing.tracks, isEmpty);
      expect(missing.artists, isEmpty);
      expect(missing.nextOffset, isNull);
    },
  );
  test(
    'artist page preserves native order, collaborations and pagination',
    () async {
      final requests = <Uri>[];
      final p = PublicCatalog(
        client: MockClient((r) async {
          requests.add(r.url);
          return utfResponse('''${fixture('small-artist')}
<section class="pagination">
<a href="/artist/763269/start/96">3</a>
<a href="/artist/763269/start/48">2</a>
<a href="/artist/763269/start/0">1</a>
<a href="/artist/111/start/49">other</a>
<a href="//evil.test/artist/763269/start/50">evil</a>
<a href="https://user@ru.hitmox.net/artist/763269/start/51">user</a>
<a href="/artist/763269/start/52?sort=new">sort</a>
<a href="/artist/763269/start/53#frag">fragment</a>
<a href="/artist/763269/start/1000001">large</a>
</section>''', 200);
        }),
      );
      final first = await p.artistPage('ксюшенька.', id: '763269');
      expect(first.tracks.take(4).map((t) => t.remoteId), [
        '79921230',
        '80841108',
        '82223465',
        '81486539',
      ]);
      expect(first.tracks.first.artist, 'YOUNG LARI, ксюшенька.');
      expect(first.tracks.first.artistId, '763269');
      expect(first.nextOffset, 48);
      final next = await p.artistPage('ксюшенька.', id: '763269', offset: 48);
      expect(next.nextOffset, 96);
      expect(requests.last.path, '/artist/763269/start/48');
      expect(requests.any((r) => r.path == '/search'), false);
    },
  );
  test(
    'artist input rejects untrusted ids and invalid pages before network',
    () async {
      final p = PublicCatalog(
        client: MockClient((r) async => throw StateError('network')),
      );
      for (final id in [
        '../42',
        '/artist/42',
        'https://evil.test/42',
        '42?q=1',
        '42#x',
        '42/../43',
        ' 42',
        '42\n',
        '1' * 21,
        '-1',
      ]) {
        await expectLater(
          p.artistPage('name', id: id),
          throwsA(isA<CatalogException>()),
        );
      }
      for (final offset in [-1, 1000001]) {
        await expectLater(
          p.artistPage('name', id: '42', offset: offset),
          throwsA(isA<CatalogException>()),
        );
      }
      await expectLater(
        p.artistPage(' \u00a0'),
        throwsA(isA<CatalogException>()),
      );
      p.dispose();
      await expectLater(p.artistPage('name', id: '42'), throwsStateError);
    },
  );
  test(
    'artist card links reject unsafe origin, credentials and extra components',
    () async {
      final bad = [
        'https://evil.test/artist/42',
        'http://ru.hitmox.net/artist/42',
        'https://ru.hitmox.net.evil.test/artist/42',
        'https://user@ru.hitmox.net/artist/42',
        'https://@ru.hitmox.net/artist/42',
        'https://ru.hitmox.net:444/artist/42',
        '/artist/42?x=1',
        '/artist/42#x',
        '/artist/42/',
        '/artist/not-id',
      ];
      final page = await catalog(
        '${bad.map((url) => '<a class="album-link" href="$url">Name</a>').join()}'
        '<a class="album-link" href="//hitmox.net/artist/7">Name</a>'
        '<a class="album-link" href="/artist/7">duplicate</a>',
      ).search(query: 'name');
      expect(page.artists.map((a) => a.id), ['7']);
      expect(page.artists.single.name, 'Name');
    },
  );
  test(
    'nearest track credits and album metadata do not leak across tracks',
    () async {
      final page = await catalog('''
<aside><a href="/artist/999">Name</a><a href="/album/999">Wrong</a></aside>
${item('/a', id: '1', artist: 'Name, Friend', content: '<a href="/artist/7">Name</a><a href="/album/8">Album</a>')}
${item('/b', id: '2', artist: 'Name', metadata: {'album': 'Meta album', 'albumId': '9'})}
${item('/c', id: '3', artist: 'Name', content: '<a href="https://evil.test/artist/7">Name</a>', metadata: {'album_id': '../9'})}
''').search(query: 'name');
      expect(page.tracks.map((t) => t.artistId), ['7', '', '']);
      expect(page.tracks.map((t) => t.albumId), ['8', '9', '']);
      expect(page.tracks.map((t) => t.album), ['Album', 'Meta album', '']);
    },
  );
  test('song live layout credits apply only to primary track', () async {
    final page = await catalog('''
<div class="content-inner"><ul class="breadcrumb"><a href="/artist/941398">ENZRO</a></ul>
<div class="p-track">${item('/a', id: '1', artist: 'ENZRO')}
<a href="/artist/941398">ENZRO</a></div>
${item('/b', id: '2', artist: 'ENZRO')}</div>''').search(query: 'ENZRO');
    // Search must not treat a song-page credit as a global artist mapping.
    expect(page.tracks.map((t) => t.artistId), ['', '']);
    expect(page.artists.single.id, '941398');
  });
  test(
    'image references resolve against HTTPS base and lazy img fallback',
    () async {
      final cases = {
        '/cover/a.jpg': 'https://ru.hitmox.net/cover/a.jpg',
        '//statcore.hitmcdn.com/a.jpg': 'https://statcore.hitmcdn.com/a.jpg',
        'cover/a.jpg': 'https://ru.hitmox.net/cover/a.jpg',
        '//avatars.yandex.net/a.jpg': 'https://avatars.yandex.net/a.jpg',
        'https://cdn-images.dzcdn.net/a.jpg':
            'https://cdn-images.dzcdn.net/a.jpg',
      };
      for (final entry in cases.entries) {
        final page = await catalog(
          item('/a', image: entry.key),
        ).search(query: 'q');
        expect(page.tracks.single.artwork, entry.value);
      }
      for (final content in [
        '<img src="data:image/gif;base64,abc" data-src="//statcore.hitmcdn.com/lazy.jpg">',
        '<img data-original="//statcore.hitmcdn.com/lazy.jpg">',
        '<div class="track__img" style="background-image: url(//statcore.hitmcdn.com/lazy.jpg)"></div>',
      ]) {
        final page = await catalog(
          item('/a', image: '', content: content),
        ).search(query: 'q');
        expect(
          page.tracks.single.artwork,
          'https://statcore.hitmcdn.com/lazy.jpg',
        );
      }
    },
  );
  test(
    'art URL allowlist rejects unsafe references including lazy images',
    () async {
      for (final url in [
        'http://statcore.hitmcdn.com/a',
        '//evil.test/a',
        '//avatars.yandex.net.evil.test/a',
        'https://user@avatars.yandex.net/a',
        'https://@ru.hitmox.net/a',
        'https://ru.hitmox.net:444/a',
        'javascript:alert(1)',
        'data:image/png;base64,abc',
        'https://s4.deliciouspeaches.com/a',
        'https://mc.yandex.ru/a',
        '//ru.hitmox.net\\@evil.test/a',
      ]) {
        final page = await catalog(
          item('/a', image: url, content: '<img data-src="$url">'),
        ).search(query: 'q');
        expect(page.tracks.single.artwork, isNull, reason: url);
      }
    },
  );
  test(
    'top fixture metadata, deduplication, virtual source and pagination',
    () async {
      final p = catalog(fixture('top') + fixture('top'));
      final page = await p.search();
      expect(page.tracks.length, 3);
      final t = page.tracks.first;
      expect(t.id, 'hitmox:81423717');
      expect(t.title, 'Ты не бойся ночи');
      expect(t.artist, 'ENZRO');
      expect(t.durationMs, 219000);
      expect(t.kind, 'hitmox');
      expect(t.scope, 'device');
      expect(t.remoteId, '81423717');
      expect(t.source, '${PublicCatalog.virtualOrigin}/track/81423717');
      expect(t.artwork, startsWith('https://statcore.hitmcdn.com/'));
      expect(page.nextOffset, 48);
      expect(t.liked, false);
      expect(t.localPath, null);
      expect(() => page.tracks.clear(), throwsUnsupportedError);
    },
  );
  test('search URL query encoding and /start offset', () async {
    final requests = <Uri>[];
    final p = PublicCatalog(
      client: MockClient((r) async {
        requests.add(r.url);
        return utfResponse(fixture('search'), 200);
      }),
    );
    expect((await p.search(query: 'ENZRO')).nextOffset, 48);
    await p.search(query: '  ENZRO\u00a0 &   музыка ', offset: 48);
    expect(requests.last.path, '/search/start/48');
    expect(requests.last.queryParameters['q'], 'ENZRO & музыка');
    expect(requests.last.query, contains('%26'));
    await expectLater(p.search(offset: -1), throwsA(isA<CatalogException>()));
    await expectLater(
      p.search(offset: 1000001),
      throwsA(isA<CatalogException>()),
    );
  });
  test(
    'pagination excludes advertisements, different queries and other listings',
    () async {
      final text =
          '${fixture('search').replaceAll('/search/start/48?q=ENZRO', 'https://evil.example/search/start/48?q=ENZRO').replaceAll('/search/start/96?q=ENZRO', '/search/start/96?q=OTHER')}<section class="pagination"><a href="/songs/top-today/start/1?q=ENZRO">x</a><a href="https://user@ru.hitmox.net/search/start/2?q=ENZRO">x</a></section>';
      expect((await catalog(text).search(query: 'ENZRO')).nextOffset, 144);
    },
  );
  test(
    'malformed JSON, scripts, unsafe streams are skipped and entities decoded',
    () async {
      final text =
          '${fixture('top')}<script>window.location="https://evil.test"</script><div data-musmeta="not JSON"></div><div data-musmeta="[]"></div>${item('javascript:alert(1)')}<div data-musmeta="{&quot;id&quot;:&quot;999&quot;,&quot;title&quot;:&quot;A &amp; B&quot;,&quot;url&quot;:&quot;/audio.mp3&quot;}"></div>';
      final page = await catalog(text).search();
      expect(page.tracks.length, 4);
      expect(page.tracks.last.title, 'A & B');
    },
  );
  test('media HTTPS/domain/userinfo/port and artwork allowlists', () async {
    final bad = [
      'https://ru.hitmox.net.evil.test/a.mp3',
      'http://ru.hitmox.net/a',
      'https://127.0.0.1/a',
      'https://user@ru.hitmox.net/a',
      'https://@ru.hitmox.net/a',
      'https://ru.hitmox.net:444/a',
      'https://s4.deliciouspeaches.com.evil.test/a',
      'file:///a',
    ];
    for (final url in bad) {
      expect(
        (await catalog(item(url)).search(query: 'q')).tracks,
        isEmpty,
        reason: url,
      );
    }
    final good = [
      'https://cdn13.deliciousoranges.com/s1/a.mp3',
      'https://s4.deliciouspeaches.com/a.mp3',
      'https://statcore.hitmcdn.com/a',
      '/get/music/a.mp3',
      '//ru.hitmox.net/a.mp3',
    ];
    for (final url in good) {
      final page = await catalog(
        item(url, image: 'https://evil.test/art.jpg'),
      ).search(query: 'q');
      expect(page.tracks.length, 1, reason: url);
      expect(page.tracks.single.artwork, isNull);
    }
  });
  test('duration validation and cap', () async {
    for (final entry in {
      '1:02:03': 3723000,
      '99:99': 0,
      'broken': 0,
      '-1:00': 0,
      '999999999999:00': 604800000,
    }.entries) {
      final page = await catalog(
        item('/a', duration: entry.key),
      ).search(query: 'q');
      expect(page.tracks.single.durationMs, entry.value);
    }
  });
  test('empty top is an error; empty search is valid', () async {
    final p = catalog('<html/>');
    await expectLater(p.search(), throwsA(isA<CatalogException>()));
    expect((await p.search(query: 'missing')).tracks, isEmpty);
  });
  test(
    'resolve fresh detail -> approved CDN, no auth/cookies leaked',
    () async {
      final requests = <http.Request>[];
      final p = PublicCatalog(
        client: MockClient((r) async {
          requests.add(r);
          expect(r.followRedirects, false);
          expect(r.headers.containsKey('Authorization'), false);
          expect(r.headers['User-Agent'], PublicCatalog.userAgent);
          if (r.url.path == '/') {
            return utfResponse(
              '<html/>',
              200,
              headers: {'set-cookie': 'sid=public; Path=/; Secure; HttpOnly'},
            );
          }
          if (r.url.path.startsWith('/song/')) {
            expect(r.headers['Cookie'], 'sid=public');
            return utfResponse(fixture('detail'), 200);
          }
          expect(r.headers['Range'], 'bytes=0-511');
          expect(r.headers['Referer'], '${PublicCatalog.origin}/song/81423717');
          if (r.url.host == 'ru.hitmox.net') {
            return utfResponse(
              '',
              302,
              headers: {
                'location': 'https://cdn13.deliciousoranges.com/s1/test.mp3',
              },
            );
          }
          expect(r.headers.containsKey('Cookie'), false);
          return http.Response.bytes(
            [0x49, 0x44, 0x33],
            206,
            headers: {'content-type': 'audio/mpeg'},
          );
        }),
      );
      expect(
        (await p.resolve(track())).toString(),
        'https://cdn13.deliciousoranges.com/s1/test.mp3',
      );
      expect(requests.length, 4);
      expect(p.mediaHeaders.containsKey('Range'), false);
    },
  );
  test('resolver blocks malicious redirect before request', () async {
    final hosts = <String>[];
    final p = PublicCatalog(
      client: MockClient((r) async {
        hosts.add(r.url.host);
        if (r.url.path == '/') return utfResponse('', 200);
        if (r.url.path.startsWith('/song/')) {
          return utfResponse(fixture('detail'), 200);
        }
        return utfResponse(
          '',
          302,
          headers: {'location': 'https://evil.test/a.mp3'},
        );
      }),
    );
    await expectLater(p.resolve(track()), throwsA(isA<CatalogException>()));
    expect(hosts, everyElement('ru.hitmox.net'));
  });
  test('resolver rejects HTML, 403, invalid and truncated audio', () async {
    for (final sample in [
      utfResponse('blocked', 403),
      utfResponse('<html/>', 200, headers: {'content-type': 'text/html'}),
      utfResponse('bogus', 200, headers: {'content-type': 'audio/mpeg'}),
      http.Response.bytes([0xff], 200, headers: {'content-type': 'audio/mpeg'}),
    ]) {
      final p = PublicCatalog(
        client: MockClient(
          (r) async => r.url.path == '/'
              ? utfResponse('', 200)
              : r.url.path.startsWith('/song/')
              ? utfResponse(fixture('detail'), 200)
              : sample,
        ),
      );
      await expectLater(p.resolve(track()), throwsA(isA<CatalogException>()));
    }
  });
  test('virtual source validation uses source not remoteId', () async {
    final p = PublicCatalog(
      client: MockClient((r) async => throw StateError('must not request')),
    );
    for (final source in [
      'https://catalog.oleniy.invalid/track/81423717',
      'https://hitmox.oleniy.invalid/track/../secret',
      'https://hitmox.oleniy.invalid/track/123?q=1',
      'http://hitmox.oleniy.invalid/track/123',
      'https://hitmox.oleniy.invalid:443/track/123',
      'https://@hitmox.oleniy.invalid/track/123',
    ]) {
      await expectLater(
        p.resolve(track(source: source)),
        throwsA(isA<CatalogException>()),
      );
    }
  });
  test('HTML redirect allowlist and bounded redirects', () async {
    var requests = 0;
    final p = PublicCatalog(
      client: MockClient((r) async {
        requests++;
        return utfResponse(
          '',
          302,
          headers: {'location': 'https://evil.test/'},
        );
      }),
    );
    await expectLater(p.search(), throwsA(isA<CatalogException>()));
    expect(requests, 1);
    requests = 0;
    final loop = PublicCatalog(
      client: MockClient((r) async {
        requests++;
        return utfResponse('', 302, headers: {'location': '/'});
      }),
    );
    await expectLater(loop.search(), throwsA(isA<CatalogException>()));
    expect(requests, 4);
  });
  test('HTML size bounded', () async {
    await expectLater(
      catalog('x' * (4 * 1024 * 1024 + 1)).search(),
      throwsA(isA<CatalogException>()),
    );
  });
  test(
    'initialization is shared concurrently and retries after failure',
    () async {
      var home = 0;
      final p = PublicCatalog(
        client: MockClient((r) async {
          if (r.url.path == '/') {
            home++;
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          return utfResponse(fixture('top'), 200);
        }),
      );
      await Future.wait([p.search(), p.search(), p.search()]);
      expect(home, 1);
      var fail = true;
      final retry = PublicCatalog(
        client: MockClient(
          (r) async => utfResponse(fixture('top'), fail ? 403 : 200),
        ),
      );
      await expectLater(retry.search(), throwsA(isA<CatalogException>()));
      fail = false;
      expect((await retry.search()).tracks.length, 3);
    },
  );
  test('timeout and disposed errors', () async {
    final p = PublicCatalog(
      client: MockClient((r) => Completer<http.Response>().future),
      connectTimeout: const Duration(milliseconds: 5),
    );
    await expectLater(p.search(), throwsA(isA<CatalogException>()));
    p.dispose();
    p.dispose();
    await expectLater(p.search(), throwsStateError);
  });
  test(
    'MP3 frame header accepted and prefix read cancels large audio',
    () async {
      final p = PublicCatalog(
        client: MockClient(
          (r) async => r.url.path == '/'
              ? utfResponse('', 200)
              : r.url.path.startsWith('/song/')
              ? utfResponse(fixture('detail'), 200)
              : http.Response.bytes(
                  [0xff, 0xfb, 0x90, ...List.filled(100000, 0)],
                  200,
                  headers: {'content-type': 'audio/mpeg'},
                ),
        ),
      );
      expect((await p.resolve(track())).host, 'ru.hitmox.net');
    },
  );
  test('stream read timeout cancels body subscription', () async {
    var cancelled = false;
    final body = StreamController<List<int>>(
      onCancel: () {
        cancelled = true;
      },
    );
    final p = PublicCatalog(
      client: _StreamingClient(body.stream),
      readTimeout: const Duration(milliseconds: 5),
    );
    await expectLater(p.search(), throwsA(isA<CatalogException>()));
    expect(cancelled, true);
    await body.close();
  });
  test('slow progressing VPN body outlives the idle deadline', () async {
    Stream<List<int>> slow() async* {
      for (final chunk in ['<html>', '<body>', '</body>', '</html>']) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        yield utf8.encode(chunk);
      }
    }

    final p = PublicCatalog(
      client: _ProgressingClient(slow),
      readTimeout: const Duration(milliseconds: 40),
    );
    // Initialization must finish (80ms total > 40ms idle), followed by search.
    final page = await p.search(query: 'empty');
    expect(page.tracks, isEmpty);
    p.dispose();
  });
  test('domain cookies, merged Expires header and path isolation', () async {
    final p = PublicCatalog(
      client: MockClient((r) async {
        if (r.url.path == '/') {
          return utfResponse(
            '',
            200,
            headers: {
              'set-cookie':
                  'sid=public; Domain=.hitmox.net; Path=/; Expires=Wed, 09 Jun 2038 10:18:14 GMT, other=private; Path=/secret, bad=evil; Domain=evil.test; Path=/',
            },
          );
        }
        expect(r.headers['Cookie'], 'sid=public');
        return utfResponse(fixture('top'), 200);
      }),
    );
    expect((await p.search()).tracks.length, 3);
  });
}

class _StreamingClient extends http.BaseClient {
  final Stream<List<int>> body;
  _StreamingClient(this.body);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(body, 200);
}

class _ProgressingClient extends http.BaseClient {
  _ProgressingClient(this.body);
  final Stream<List<int>> Function() body;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(body(), 200);
}
