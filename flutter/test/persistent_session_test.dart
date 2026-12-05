import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/api_client.dart';
import 'package:oleniy_music/services/session_vault.dart';

const account = Session(
  base: 'https://music.example',
  email: 'user@example.com',
  displayName: 'User',
  userId: 'one',
  token: 'old-access',
  refreshToken: 'long-lived-refresh-secret',
  expiresAt: 1,
);
Map<String, dynamic> user() => {
  'id': 'one',
  'email': 'user@example.com',
  'display_name': 'User',
  'role': 'user',
  'settings': {'recommendations_consent': false},
};
http.Response json(Object value, [int code = 200]) => http.Response(
  jsonEncode(value),
  code,
  headers: {'content-type': 'application/json'},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  test(
    'secure vault survives a fresh instance; never stores a password',
    () async {
      final first = SessionVault(const FlutterSecureStorage());
      await first.write(account);
      final afterRestart = await SessionVault(
        const FlutterSecureStorage(),
      ).read();
      expect(afterRestart!.refreshToken, account.refreshToken);
      expect(afterRestart.token, account.token);
      final raw = (await const FlutterSecureStorage().read(
        key: 'oleniy.session',
      ))!;
      expect(raw, contains('refreshToken'));
      expect(raw, isNot(contains('password')));
    },
  );
  test('ordered writes cannot resurrect a session after logout', () async {
    final vault = SessionVault(const FlutterSecureStorage());
    final a = vault.write(account);
    final b = vault.write(null);
    await Future.wait([a, b]);
    expect(await vault.read(), isNull);
  });
  test(
    'corrupt vault returns to the account gate rather than crashing',
    () async {
      FlutterSecureStorage.setMockInitialValues({'oleniy.session': '{broken'});
      final vault = SessionVault(const FlutterSecureStorage());
      expect(await vault.read(), isNull);
      expect(
        await const FlutterSecureStorage().read(key: 'oleniy.session'),
        isNull,
      );
    },
  );
  test(
    'expired access renews once; concurrent requests share renewal',
    () async {
      var refreshes = 0, persists = 0;
      final release = Completer<void>();
      final transport = MockClient((r) async {
        if (r.url.path == '/api/auth/refresh') {
          refreshes++;
          await release.future;
          expect(jsonDecode(r.body), {'refresh_token': account.refreshToken});
          return json({
            'token': 'new-access',
            'expires_in': 86400,
            'user': user(),
          });
        }
        expect(r.headers['authorization'], 'Bearer new-access');
        return json({'ok': true});
      });
      addTearDown(transport.close);
      final api = ApiClient(client: transport, session: account)
        ..persistSession = (_) async {
          persists++;
        };
      final a = api.request('/api/catalog/tracks'),
          b = api.request('/api/catalog/playlists');
      await Future<void>.delayed(Duration.zero);
      release.complete();
      await Future.wait([a, b]);
      expect(refreshes, 1);
      expect(persists, 1);
      expect(api.session!.token, 'new-access');
    },
  );
  test('transport failure preserves saved identity and refresh key', () async {
    final transport = MockClient(
      (_) async => throw http.ClientException('offline'),
    );
    addTearDown(transport.close);
    final api = ApiClient(client: transport, session: account);
    await expectLater(api.refreshSession(), throwsA(isA<ApiException>()));
    expect(api.session, same(account));
  });
  test('server revocation clears the invalid session', () async {
    final transport = MockClient((_) async => json({'detail': 'revoked'}, 401));
    addTearDown(transport.close);
    final api = ApiClient(client: transport, session: account);
    await expectLater(api.refreshSession(), throwsA(isA<ApiException>()));
    expect(api.session, isNull);
  });
  test('logout during refresh cannot restore the old account', () async {
    final release = Completer<void>();
    final transport = MockClient((r) async {
      if (r.url.path == '/api/auth/revoke') return json({'ok': true});
      await release.future;
      return json({'token': 'new-access', 'expires_in': 86400, 'user': user()});
    });
    addTearDown(transport.close);
    final api = ApiClient(client: transport, session: account);
    final pending = expectLater(
      api.refreshSession(),
      throwsA(isA<ApiException>()),
    );
    await Future<void>.delayed(Duration.zero);
    await api.logout();
    release.complete();
    await pending;
    expect(api.session, isNull);
  });
  test('remote plaintext HTTP cannot receive passwords or tokens', () {
    for (final base in [
      'http://music.example',
      'http://46.17.100.21',
      'http://127.0.0.1.evil.example',
    ]) {
      expect(() => ApiClient.normalizeBase(base), throwsA(isA<ApiException>()));
    }
    expect(
      ApiClient.normalizeBase('http://127.0.0.1:8080'),
      'http://127.0.0.1:8080',
    );
    expect(ApiClient.normalizeBase('http://192.168.1.2'), 'http://192.168.1.2');
  });
  test(
    'offline logout queue is never a restored login and retries revocation',
    () async {
      final vault = SessionVault(const FlutterSecureStorage());
      await vault.write(account);
      await vault.deferRevocation(account);
      await vault.write(null);
      expect(await vault.read(), isNull);
      await vault.flushRevocations(
        revoke: (_) async => throw const ApiException('offline'),
      );
      expect(
        await const FlutterSecureStorage().read(
          key: 'oleniy.pending-revocations',
        ),
        isNotNull,
      );
      var revoked = 0;
      await vault.flushRevocations(
        revoke: (value) async {
          expect(value.refreshToken, account.refreshToken);
          revoked++;
        },
      );
      expect(revoked, 1);
      expect(
        await const FlutterSecureStorage().read(
          key: 'oleniy.pending-revocations',
        ),
        isNull,
      );
      expect(await vault.read(), isNull);
    },
  );
}
