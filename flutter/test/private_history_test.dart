import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oleniy_music/controller.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/private_history.dart';
import 'package:oleniy_music/services/api_client.dart';
import 'package:oleniy_music/services/library_store.dart';
import 'package:oleniy_music/services/playback.dart';

class _Silent extends Fake implements Playback {
  @override
  Future<void> close() async {}
}

const session = Session(
  base: 'https://music.example',
  email: 'a@example.org',
  displayName: 'A',
  userId: 'one',
  token: 'test',
);
void main() {
  final scope = session.scope;
  final online = Track(
    id: 'yandex:123',
    remoteId: '123',
    scope: scope,
    kind: 'discovery',
    title: 'Title',
    artist: 'Artist',
    source: 'secret',
    localPath: '/private/music',
  );
  test('Private history excludes paths, signed links and other accounts', () {
    final phone = PrivateHistory();
    final body = phone.request(scope, [
      online,
      online.copyWith(scope: 'other'),
    ]);
    expect(body['items'], hasLength(1));
    expect(jsonEncode(body), isNot(contains('secret')));
    expect(jsonEncode(body), isNot(contains('/private')));
    final response = {...body, 'revision': 1};
    expect(phone.accept(scope, [online], response).single, same(online));
    expect(phone.request(scope, [online])['items'], isEmpty);
    phone.played(online);
    final saved = phone.snapshot();
    phone.clear(scope);
    final restored = PrivateHistory()..restore(jsonDecode(jsonEncode(saved)));
    expect(restored.request(scope, [online])['items'], hasLength(1));
    expect(phone.request(scope, [])['cleared'], greaterThan(0));
  });
  test(
    'Desktop reads private history without creating a social profile',
    () async {
      final dir = await Directory.systemTemp.createTemp('ws-history');
      addTearDown(() => dir.delete(recursive: true));
      final phone = PrivateHistory();
      final body = phone.request(scope, [online]);
      final api = ApiClient(
        client: MockClient((req) async {
          expect(req.url.path, '/api/catalog/history/sync');
          expect(req.headers['Authorization'], 'Bearer test');
          return http.Response(jsonEncode({...body, 'revision': 1}), 200);
        }),
      )..session = session;
      final pc = MusicController(
        LibraryStore(dir),
        _Silent(),
        api: api,
        requireAccount: false,
      );
      await pc.syncHistory();
      final t = pc.listeningHistory.single;
      expect(t.providerLink.toString(), 'https://music.yandex.ru/track/123');
      expect(t.localPath, isNull);
      expect(t.scope, scope);
      expect(pc.sharing.policy, isNull);
      await pc.syncHistory();
      expect(pc.listeningHistory, hasLength(1));
      await pc.close(persist: false);
    },
  );
}
