import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/api_client.dart';

const _session = Session(
  base: 'https://music.example',
  email: 'listener@example.com',
  displayName: 'Слушатель',
  userId: 'user-1',
  token: 'secret-token',
);
const _otherSession = Session(
  base: 'https://other.example',
  email: 'other@example.com',
  displayName: 'Other',
  userId: 'user-2',
  token: 'other-token',
);

http.Response _json(Object body, {int status = 200}) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Matcher _apiError({int status = 0, String? message}) => isA<ApiException>()
    .having((error) => error.statusCode, 'statusCode', status)
    .having(
      (error) => error.message,
      'message',
      message == null ? isNotEmpty : contains(message),
    );

// Match common.track_json and catalog's paginated response, including the
// relative stream_url. The client must build a full URL from its own server.
Map<String, dynamic> _trackJson(int index) => {
  'id': 'track-$index',
  'title': 'Трек $index',
  'artist': 'Артист',
  'album': 'Альбом',
  'status': 'ready',
  'duration_ms': 123000,
  if (index == 0) 'yandex_id': '123',
  if (index == 0) 'source_provider': 'yandex',
  'liked': index == 0,
  'stream_url': '/api/stream/track-$index',
};

Track _serverTrack({
  String? id,
  String? scope,
  String kind = 'server',
  String remoteId = 'track-0',
}) => Track(
  id: id ?? 'server:${_session.scope}:track-0',
  title: 'Трек',
  artist: 'Артист',
  source: '${_session.base}/api/stream/track-0',
  kind: kind,
  scope: scope ?? _session.scope,
  remoteId: remoteId,
);

class _StreamingClient extends http.BaseClient {
  final Future<http.StreamedResponse> Function(http.BaseRequest) handler;

  _StreamingClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      handler(request);
}

void main() {
  group('server address', () {
    test('normalizes case, whitespace, trailing slash and default port', () {
      expect(
        ApiClient.normalizeBase(' HTTPS://MUSIC.EXAMPLE:443/ '),
        'https://music.example',
      );
      expect(
        ApiClient.normalizeBase('http://192.168.1.20/'),
        'http://192.168.1.20',
      );
      expect(
        ApiClient.normalizeBase('http://127.0.0.1:8080/'),
        'http://127.0.0.1:8080',
      );
      expect(
        ApiClient.normalizeBase('http://[::1]:8080/'),
        'http://[::1]:8080',
      );
    });

    for (final base in [
      '',
      'music.example',
      'ftp://music.example',
      'https://user:password@music.example',
      'https://@music.example',
      'https://music.example?token=secret',
      'https://music.example?',
      'https://music.example#fragment',
      'https://music.example/api',
      'https://music.example:0',
      'https://music.example:65536',
      'https://music.example:bad',
    ]) {
      test('rejects invalid base ${jsonEncode(base)}', () {
        expect(() => ApiClient.normalizeBase(base), throwsA(_apiError()));
      });
    }
  });

  group('authentication', () {
    for (final register in [false, true]) {
      test(
        '${register ? 'register' : 'login'} uses real auth contract without old token',
        () async {
          final client = MockClient((request) async {
            expect(
              request.url.toString(),
              'https://other.example/api/auth/${register ? 'register' : 'login'}',
            );
            expect(request.method, 'POST');
            expect(request.headers['authorization'], isNull);
            expect(request.followRedirects, isFalse);
            expect(
              request.headers['content-type'],
              contains('application/json'),
            );
            expect(jsonDecode(request.body), {
              'email': 'new@example.com',
              'password': ' password ',
              'persistent': true,
              if (register) 'display_name': 'Новый',
            });
            return _json({
              'token': 'new-token',
              'expires_in': 604800,
              'user': {
                'id': 'new-user',
                'email': 'new@example.com',
                'display_name': 'Новый',
              },
            }, status: register ? 201 : 200);
          });
          addTearDown(client.close);
          final api = ApiClient(client: client, session: _session);

          final session = await api.authenticate(
            ' HTTPS://OTHER.EXAMPLE/ ',
            ' new@example.com ',
            ' password ',
            name: register ? ' Новый ' : null,
          );

          expect(api.session, same(session));
          expect(session.base, 'https://other.example');
          expect(session.email, 'new@example.com');
          expect(session.displayName, 'Новый');
          expect(session.userId, 'new-user');
          expect(session.token, 'new-token');
        },
      );
    }

    test('failed anonymous login preserves the current session', () async {
      final client = MockClient(
        (_) async =>
            _json({'detail': 'Неверный email или пароль'}, status: 401),
      );
      addTearDown(client.close);
      final api = ApiClient(client: client, session: _session);

      await expectLater(
        api.authenticate('https://other.example', 'a@example.com', 'wrong'),
        throwsA(_apiError(status: 401, message: 'Неверный email или пароль')),
      );
      expect(api.session, same(_session));
    });
  });

  group('catalog', () {
    test(
      'fetches all pages and maps server tracks to scoped identities',
      () async {
        final offsets = <int>[];
        final client = MockClient((request) async {
          expect(request.url.path, '/api/catalog/tracks');
          expect(request.headers['authorization'], 'Bearer secret-token');
          expect(request.url.queryParameters['limit'], '200');
          final offset = int.parse(request.url.queryParameters['offset']!);
          offsets.add(offset);
          return _json({
            'items': List.generate(
              offset == 0 ? 200 : 5,
              (i) => _trackJson(offset + i),
            ),
            'total': 205,
            'offset': offset,
            'limit': 200,
          });
        });
        addTearDown(client.close);
        final api = ApiClient(client: client, session: _session);

        final tracks = await api.tracks();

        expect(offsets, [0, 200]);
        expect(tracks, hasLength(205));
        expect(tracks.map((track) => track.id).toSet(), hasLength(205));
        expect(tracks.last.remoteId, 'track-204');
        final track = tracks.first;
        expect(track.id, 'server:${_session.scope}:track-0');
        expect(track.scope, _session.scope);
        expect(track.kind, 'server');
        expect(track.sourceLabel, 'Источник: Яндекс Музыка');
        final cached = Track.fromJson(
          track.copyWith(localPath: '/private').toJson(),
        );
        expect(cached.yandexId, '123');
        expect(cached.sourceLabel, 'Скачан: Яндекс Музыка');
        expect(tracks.last.sourceLabel, isEmpty);
        expect(track.title, 'Трек 0');
        expect(track.artist, 'Артист');
        expect(track.album, 'Альбом');
        expect(track.durationMs, 123000);
        expect(track.liked, isTrue);
        expect(track.source, 'https://music.example/api/stream/track-0');
        expect(tracks.last.liked, isFalse);
      },
    );

    test(
      'empty page terminates pagination even when total became stale',
      () async {
        var calls = 0;
        final client = MockClient((_) async {
          calls++;
          return _json({'items': [], 'total': 500});
        });
        addTearDown(client.close);
        final api = ApiClient(client: client, session: _session);

        expect(await api.tracks(), isEmpty);
        expect(calls, 1);
      },
    );

    test(
      'populates playlist membership from paginated tracks, including empty lists',
      () async {
        final paths = <String>[];
        final client = MockClient((request) async {
          paths.add(request.url.path);
          if (request.url.path == '/api/catalog/playlists') {
            return _json({
              'items': [
                {
                  'id': 'full',
                  'title': 'Список',
                  'count': 205,
                  'source': 'upload',
                },
                {
                  'id': 'empty',
                  'title': 'Пустой',
                  'count': 0,
                  'source': 'upload',
                },
              ],
            });
          }
          if (request.url.path == '/api/catalog/playlists/empty/tracks') {
            return _json({'items': [], 'total': 0});
          }
          expect(request.url.path, '/api/catalog/playlists/full/tracks');
          expect(request.url.queryParameters['limit'], '200');
          final offset = int.parse(request.url.queryParameters['offset']!);
          return _json({
            'items': List.generate(
              offset == 0 ? 200 : 5,
              (i) => _trackJson(offset + i),
            ),
            'total': 205,
          });
        });
        addTearDown(client.close);
        final api = ApiClient(client: client, session: _session);

        final playlists = await api.playlists();

        expect(playlists, hasLength(2));
        expect(playlists.first.id, 'server:${_session.scope}:full');
        expect(playlists.first.title, 'Список');
        expect(playlists.first.scope, _session.scope);
        expect(
          playlists.first.trackIds,
          List.generate(205, (i) => 'server:${_session.scope}:track-$i'),
        );
        expect(playlists.last.trackIds, isEmpty);
        expect(paths, [
          '/api/catalog/playlists',
          '/api/catalog/playlists/full/tracks',
          '/api/catalog/playlists/full/tracks',
          '/api/catalog/playlists/empty/tracks',
        ]);
      },
    );

    test('playlistTracks accepts raw and current scoped IDs', () async {
      final paths = <String>[];
      final client = MockClient((request) async {
        paths.add(request.url.path);
        return _json({
          'items': [_trackJson(0)],
          'total': 1,
        });
      });
      addTearDown(client.close);
      final api = ApiClient(client: client, session: _session);

      expect(await api.playlistTracks('list-1'), hasLength(1));
      expect(
        await api.playlistTracks('server:${_session.scope}:list-1'),
        hasLength(1),
      );
      expect(paths, List.filled(2, '/api/catalog/playlists/list-1/tracks'));
    });

    test('favorite uses PUT and DELETE on the raw remote ID', () async {
      final methods = <String>[];
      final client = MockClient((request) async {
        expect(request.url.path, '/api/catalog/tracks/track-0/favorite');
        methods.add(request.method);
        return _json({'liked': request.method == 'PUT'});
      });
      addTearDown(client.close);
      final api = ApiClient(client: client, session: _session);

      await api.favorite(_serverTrack(), true);
      await api.favorite(_serverTrack(), false);

      expect(methods, ['PUT', 'DELETE']);
    });

    test(
      'rejects foreign, local and inconsistent favorite IDs before sending',
      () async {
        var calls = 0;
        final client = MockClient((_) async {
          calls++;
          return _json({});
        });
        addTearDown(client.close);
        final api = ApiClient(client: client, session: _session);

        for (final track in [
          _serverTrack(scope: _otherSession.scope),
          _serverTrack(kind: 'local'),
          _serverTrack(id: 'server:${_otherSession.scope}:track-0'),
          _serverTrack(remoteId: 'different-track'),
        ]) {
          await expectLater(api.favorite(track, true), throwsA(_apiError()));
        }
        expect(calls, 0);
      },
    );

    test(
      'import jobs use the backend items envelope; URL import is unsupported',
      () async {
        var calls = 0;
        final job = {
          'id': 'job-1',
          'kind': 'zip',
          'status': 'queued',
          'report': [],
        };
        final client = MockClient((request) async {
          calls++;
          expect(request.url.path, '/api/upload/imports');
          return _json({
            'items': [job],
          });
        });
        addTearDown(client.close);
        final api = ApiClient(client: client, session: _session);

        expect(await api.importJobs(), [job]);
        await expectLater(
          api.importUrl('https://example.com/song'),
          throwsA(_apiError(message: 'не поддерживает импорт по ссылке')),
        );
        expect(calls, 1);
      },
    );
  });

  group('token boundaries', () {
    test(
      'accepts exact origin with implicit or explicit default port',
      () async {
        final client = MockClient((request) async {
          expect(request.headers['authorization'], 'Bearer secret-token');
          expect(request.headers['accept'], 'application/json');
          expect(request.followRedirects, isFalse);
          return _json({'ok': true});
        });
        addTearDown(client.close);
        final api = ApiClient(client: client, session: _session);

        expect(await api.request('https://MUSIC.EXAMPLE:443/api/auth/me'), {
          'ok': true,
        });
        expect(await api.request('/api/auth/me'), {'ok': true});
      },
    );

    for (final path in [
      'https://other.example/api',
      '//other.example/api',
      'https://music.example.evil/api',
      'http://music.example/api',
      'https://music.example:8443/api',
      'https://user@music.example/api',
      'https://@music.example/api',
      '/api/auth/me#fragment',
    ]) {
      test('rejects $path without sending token or request', () async {
        var calls = 0;
        final client = MockClient((_) async {
          calls++;
          return _json({});
        });
        addTearDown(client.close);
        final api = ApiClient(client: client, session: _session);

        await expectLater(api.request(path), throwsA(_apiError()));
        expect(calls, 0);
      });
    }

    test('real HTTP client never follows an authenticated redirect', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final paths = <String>[];
      server.listen((request) async {
        paths.add(request.uri.path);
        expect(request.headers.value('authorization'), 'Bearer secret-token');
        request.response.statusCode = 302;
        request.response.headers.set('location', '/redirect-target');
        await request.response.close();
      });
      final api = ApiClient(
        session: Session.fromJson({
          ..._session.toJson(),
          'base': 'http://127.0.0.1:${server.port}',
        }),
      );
      addTearDown(api.close);

      await expectLater(
        api.request('/redirect'),
        throwsA(_apiError(status: 302)),
      );
      expect(paths, ['/redirect']);
    });

    test(
      'stream URI supports scoped IDs; rejects another account and exposes immutable headers',
      () {
        final api = ApiClient(session: _session);
        addTearDown(api.close);

        expect(
          api.streamUri('track-0').toString(),
          'https://music.example/api/stream/track-0',
        );
        expect(
          api.streamUri('server:${_session.scope}:track-0'),
          api.streamUri('track-0'),
        );
        expect(
          () => api.streamUri('server:${_otherSession.scope}:track-0'),
          throwsA(_apiError()),
        );
        expect(
          () => api.playlistTracks('server:${_otherSession.scope}:list'),
          throwsA(_apiError()),
        );
        expect(api.mediaHeaders, {'Authorization': 'Bearer secret-token'});
        expect(
          () => api.mediaHeaders['Authorization'] = 'changed',
          throwsUnsupportedError,
        );
        api.session = null;
        expect(api.mediaHeaders, isEmpty);
        expect(() => api.tracks(), throwsA(_apiError()));
        expect(() => api.streamUri('track-0'), throwsA(_apiError()));
      },
    );
  });

  group('errors and session lifecycle', () {
    test('preserves FastAPI validation details and HTTP status', () async {
      final client = MockClient(
        (_) async => _json({
          'detail': [
            {
              'loc': ['body', 'email'],
              'msg': 'Invalid email',
            },
            {
              'loc': ['body', 'password'],
              'msg': 'Too short',
            },
          ],
        }, status: 422),
      );
      addTearDown(client.close);
      final api = ApiClient(client: client, session: _session);

      await expectLater(
        api.request('/api/test'),
        throwsA(
          _apiError(
            status: 422,
            message: 'email: Invalid email; password: Too short',
          ),
        ),
      );
    });

    test(
      'large sync responses preserve Unicode and malformed JSON errors',
      () async {
        final title = 'Песня' * 15000;
        final client = MockClient(
          (request) async => request.url.path == '/invalid'
              ? http.Response('x' * 70000, 502)
              : _json({'title': title}),
        );
        addTearDown(client.close);
        final api = ApiClient(client: client, session: _session);
        expect((await api.request('/library'))['title'], title);
        await expectLater(
          api.request('/invalid'),
          throwsA(_apiError(status: 502, message: 'HTTP 502')),
        );
      },
    );

    test(
      'reports non-JSON failures with status and rejects malformed success',
      () async {
        final client = MockClient(
          (request) async => request.url.path == '/bad-gateway'
              ? http.Response('<html>Bad gateway</html>', 502)
              : _json(['unexpected array']),
        );
        addTearDown(client.close);
        final api = ApiClient(client: client, session: _session);

        await expectLater(
          api.request('/bad-gateway'),
          throwsA(_apiError(status: 502, message: 'HTTP 502')),
        );
        await expectLater(
          api.request('/bad-success'),
          throwsA(_apiError(status: 200, message: 'формат')),
        );
      },
    );

    test('transport failures become readable ApiException', () async {
      final client = MockClient(
        (_) async => throw http.ClientException('internal transport data'),
      );
      addTearDown(client.close);
      final api = ApiClient(client: client, session: _session);

      await expectLater(
        api.request('/api/test'),
        throwsA(_apiError(message: 'Не удалось подключиться')),
      );
    });

    for (final waitingForBody in [false, true]) {
      test(
        'deadline covers ${waitingForBody ? 'response body' : 'response headers'}',
        () async {
          final response = Completer<http.StreamedResponse>();
          final body = Completer<List<int>>();
          final started = Completer<void>();
          final client = _StreamingClient((_) {
            started.complete();
            return response.future;
          });
          addTearDown(client.close);
          final api = ApiClient(
            client: client,
            session: _session,
            timeout: const Duration(milliseconds: 20),
          );

          final request = api.request('/api/test');
          final assertion = expectLater(
            request,
            throwsA(_apiError(message: 'не ответил вовремя')),
          );
          await started.future;
          final streamed = http.StreamedResponse(
            Stream<List<int>>.fromFuture(body.future),
            200,
          );
          if (waitingForBody) response.complete(streamed);

          try {
            await assertion;
            // The API deadline must fire while headers/body are still pending.
            expect(body.isCompleted, isFalse);
            expect(response.isCompleted, waitingForBody);
          } finally {
            // Finish the transport without waiting on StreamController.close():
            // close can hang forever if its stream has not been listened to.
            body.complete(utf8.encode('{}'));
            if (!response.isCompleted) response.complete(streamed);
          }
        },
      );
    }

    test('401 invalidates the failed session', () async {
      final client = MockClient(
        (_) async => _json({'detail': 'Сеанс истёк'}, status: 401),
      );
      addTearDown(client.close);
      final api = ApiClient(client: client, session: _session);

      await expectLater(api.tracks(), throwsA(_apiError(status: 401)));
      expect(api.session, isNull);
      expect(api.mediaHeaders, isEmpty);
    });

    for (final status in [200, 401]) {
      test(
        'late HTTP $status from old account cannot overwrite a new session',
        () async {
          final response = Completer<http.Response>();
          final started = Completer<void>();
          var calls = 0;
          final client = MockClient((_) {
            calls++;
            started.complete();
            return response.future;
          });
          addTearDown(client.close);
          final api = ApiClient(client: client, session: _session);
          final request = api.tracks();
          final assertion = expectLater(
            request,
            throwsA(_apiError(status: status == 401 ? 401 : 0)),
          );
          await started.future;
          api.session = _otherSession;
          response.complete(
            status == 200
                ? _json({
                    'items': [_trackJson(0)],
                    'total': 205,
                  })
                : _json({'detail': 'Expired'}, status: 401),
          );

          await assertion;
          expect(api.session, same(_otherSession));
          expect(
            calls,
            1,
            reason: 'Must not continue pagination in another account',
          );
        },
      );
    }

    for (final offline in [false, true]) {
      test(
        'logout clears session ${offline ? 'even offline' : 'after server revocation'}',
        () async {
          final client = MockClient((request) async {
            expect(request.url.path, '/api/auth/logout');
            expect(request.method, 'POST');
            expect(request.headers['authorization'], 'Bearer secret-token');
            if (offline) throw http.ClientException('offline');
            return _json({'ok': true});
          });
          addTearDown(client.close);
          final api = ApiClient(client: client, session: _session);

          if (offline) {
            await expectLater(api.logout(), throwsA(_apiError()));
          } else {
            await api.logout();
          }
          expect(api.session, isNull);
          expect(api.mediaHeaders, isEmpty);
          await api.logout();
        },
      );
    }
  });
}
