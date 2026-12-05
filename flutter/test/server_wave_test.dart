import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/api_client.dart';

const _account = Session(
  base: 'https://music.example',
  email: 'listener@example.com',
  displayName: 'Слушатель',
  userId: 'one',
  token: 'private-token',
  recommendationsConsent: true,
);
const _tracks = [
  Track(
    id: 'a',
    title: 'A',
    artist: 'Artist A',
    source: 'https://example.com/a',
  ),
  Track(
    id: 'b',
    title: 'B',
    artist: 'Artist B',
    source: 'https://example.com/b',
  ),
];
http.Response _json(Object data, [int status = 200]) => http.Response(
  jsonEncode(data),
  status,
  headers: {'content-type': 'application/json'},
);

void main() {
  test(
    'refresh reads current role and consent without replacing credentials',
    () async {
      final transport = MockClient((request) async {
        expect(request.url.path, '/api/auth/me');
        expect(request.headers['authorization'], 'Bearer private-token');
        return _json({
          'id': _account.userId,
          'email': 'renamed@example.com',
          'display_name': 'Администратор',
          'role': 'admin',
          'settings': {'recommendations_consent': false},
        });
      });
      addTearDown(transport.close);
      final api = ApiClient(client: transport, session: _account);
      final refreshed = await api.refreshSession();
      expect(refreshed.role, 'admin');
      expect(refreshed.email, 'renamed@example.com');
      expect(refreshed.recommendationsConsent, isFalse);
      expect(refreshed.token, _account.token);
      expect(refreshed.base, _account.base);
    },
  );
  test('revoked credentials clear the cached session on refresh', () async {
    final transport = MockClient(
      (_) async => _json({'detail': 'Expired'}, 401),
    );
    addTearDown(transport.close);
    final api = ApiClient(client: transport, session: _account);
    await expectLater(api.refreshSession(), throwsA(isA<ApiException>()));
    expect(api.session, isNull);
  });
  test('refresh cannot attach metadata from another account', () async {
    final transport = MockClient(
      (_) async => _json({
        'id': 'another-user',
        'email': 'other@example.com',
        'display_name': 'Другой',
        'role': 'admin',
      }),
    );
    addTearDown(transport.close);
    final api = ApiClient(client: transport, session: _account);
    await expectLater(api.refreshSession(), throwsA(isA<ApiException>()));
    expect(api.session, same(_account));
  });
  test(
    'role and consent survive sessions; legacy sessions default to user',
    () {
      expect(
        Session.fromJson(_account.toJson()).recommendationsConsent,
        isTrue,
      );
      final old = _account.toJson()
        ..remove('role')
        ..remove('recommendationsConsent');
      final restored = Session.fromJson(old);
      expect(restored.role, 'user');
      expect(restored.recommendationsConsent, isFalse);
    },
  );
  test('wave has no network requests without explicit consent', () async {
    final transport = MockClient(
      (_) async => throw StateError('must not send'),
    );
    addTearDown(transport.close);
    final api = ApiClient(
      client: transport,
      session: Session.fromJson(
        _account.toJson()..['recommendationsConsent'] = false,
      ),
    );
    expect(await api.rankWave(_tracks), same(_tracks));
    await api.recordWaveEvent(_tracks.first, 'like');
  });
  test(
    'server can reorder but cannot add tracks or change media URLs',
    () async {
      final transport = MockClient((request) async {
        expect(request.url.path, '/api/recommendations/rank');
        expect(request.headers['authorization'], 'Bearer private-token');
        final body = jsonDecode(request.body) as Map;
        expect(body.containsKey('token'), isFalse);
        return _json({
          'items': [
            {'id': 'b'},
            {'id': 'a'},
          ],
        });
      });
      addTearDown(transport.close);
      final api = ApiClient(client: transport, session: _account);
      final ranked = await api.rankWave(_tracks);
      expect(ranked.map((track) => track.id), ['b', 'a']);
      expect(ranked.first, same(_tracks.last));
    },
  );
  for (final items in [
    [
      {'id': 'unknown'},
      {'id': 'a'},
    ],
    [
      {'id': 'a'},
      {'id': 'a'},
    ],
    [
      {'id': 'a'},
    ],
  ]) {
    test('reject injected, duplicated or incomplete ranks: $items', () async {
      final transport = MockClient((_) async => _json({'items': items}));
      addTearDown(transport.close);
      final api = ApiClient(client: transport, session: _account);
      expect(await api.rankWave(_tracks), same(_tracks));
    });
  }
  test(
    'old server and unavailable server preserve local recommendations',
    () async {
      final transport = MockClient(
        (_) async => _json({'detail': 'Not Found'}, 404),
      );
      addTearDown(transport.close);
      final api = ApiClient(client: transport, session: _account);
      expect(await api.rankWave(_tracks), same(_tracks));
    },
  );
  test('consent changes are reflected in the saved session', () async {
    final transport = MockClient((request) async {
      expect(request.url.path, '/api/auth/settings');
      expect(jsonDecode(request.body), {'recommendations_consent': false});
      return _json({
        'email': _account.email,
        'display_name': _account.displayName,
        'role': 'junior_admin',
        'settings': {'recommendations_consent': false},
      });
    });
    addTearDown(transport.close);
    final api = ApiClient(client: transport, session: _account);
    await api.setRecommendationsConsent(false);
    expect(api.session!.token, _account.token);
    expect(api.session!.role, 'junior_admin');
    expect(api.session!.recommendationsConsent, isFalse);
  });
}
