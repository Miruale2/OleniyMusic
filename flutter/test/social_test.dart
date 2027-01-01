import 'dart:convert';
import 'dart:io';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oleniy_music/controller.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/screens/social_page.dart';
import 'package:oleniy_music/services/social.dart';
import 'package:oleniy_music/services/api_client.dart';
import 'package:oleniy_music/services/library_store.dart';
import 'package:oleniy_music/services/playback.dart';

const session = Session(
  base: 'https://music.example',
  email: 'a@example.org',
  displayName: 'A',
  userId: 'one',
  token: 'test',
);

class Silent extends Fake implements Playback {
  @override
  Future<void> close() async {}
}

void main() {
  test(
    'Upload sends authenticated multipart audio without publishing',
    () async {
      final dir = await Directory.systemTemp.createTemp('ws-social');
      addTearDown(() => dir.delete(recursive: true));
      final file = await File('${dir.path}/test.mp3').writeAsString('fixture');
      final paths = <String>[];
      final client = ApiClient(
        client: MockClient((request) async {
          paths.add(request.url.path);
          expect(request.headers['Authorization'], 'Bearer test');
          if (request.url.path == '/api/auth/me')
            return http.Response('{}', 200);
          expect(request.followRedirects, isFalse);
          expect(request.method, 'POST');
          expect(
            request.headers['content-type'],
            startsWith('multipart/form-data'),
          );
          final body = utf8.decode(request.bodyBytes);
          expect(body, contains('filename="test.mp3"'));
          expect(body, contains('Мой трек'));
          expect(body, contains('fixture'));
          expect(body, isNot(contains('published')));
          return http.Response('{}', 202);
        }),
      )..session = session;
      await client.uploadSong(file.path, 'Мой трек', 'Автор');
      expect(paths, ['/api/auth/me', '/api/upload/tracks']);
    },
  );

  test('Only visible sections and account metadata reach profiles', () {
    final scope = session.scope;
    final songs = [
      Track(
        id: 'private-id',
        title: 'Title',
        artist: 'Artist',
        scope: scope,
        source: 'secret-link',
        localPath: 'private-path',
      ),
      const Track(
        id: 'b',
        scope: 'other',
        title: 'hidden',
        artist: '',
        source: '',
      ),
    ];
    final list = Playlist(id: 'secret-id', title: 'List', scope: scope);
    final result = socialSnapshot(
      {'history_access': 'private', 'playlists_access': 'friends'},
      scope,
      songs,
      [list, Playlist(id: 'b', title: 'hidden')],
      (_) => songs,
    );
    expect(result, isNot(contains('history')));
    expect(result['playlists'], [
      {
        'title': 'List',
        'songs': [
          {'title': 'Title', 'artist': 'Artist'},
        ],
      },
    ]);
  });
  testWidgets(
    'Background snapshots cannot cross accounts or retry a stale grant',
    (tester) async {
      var count = 0;
      final api = ApiClient(
        client: MockClient((req) async {
          count++;
          expectSync(req.method, 'PATCH');
          return http.Response('{"detail":"changed"}', 409);
        }),
      )..session = session;
      final service = SocialSharing();
      service.configure(session.scope, {
        'nick': 'alice',
        'history_access': 'all',
        'playlists_access': 'private',
      }, 1);
      service.schedule(api, (p) => {'revision': 1});
      api.session = null;
      await tester.pump(const Duration(seconds: 11));
      expect(count, 0);
      api.session = session;
      service.schedule(api, (p) => {'revision': 1});
      await tester.pump(const Duration(seconds: 11));
      await tester.pumpAndSettle();
      expect(count, 1);
      expect(service.policy, isNull);
      service.dispose();
    },
  );
  testWidgets('Look up a nickname and send a friend request', (tester) async {
    var sent = false;
    final api = ApiClient(
      client: MockClient((req) async {
        final path = req.url.path;
        if (path == '$socialPath/friends/two') {
          expect(req.method, 'POST');
          sent = true;
          return http.Response('{}', 200);
        }
        if (path == '$socialPath/people/bob') {
          return http.Response(
            jsonEncode({
              'id': 'two',
              'nick': 'bob',
              'state': sent ? 'outgoing' : 'none',
            }),
            200,
          );
        }
        expect(path, socialPath);
        return http.Response('{"revision":1,"nick":"alice"}', 200);
      }),
    )..session = session;
    final c = MusicController(
      LibraryStore(Directory.systemTemp),
      Silent(),
      api: api,
      requireAccount: false,
    );
    await tester.pumpWidget(MaterialApp(home: SocialPage(c)));
    await tester.pumpAndSettle();
    expect(find.text('Никто'), findsNWidgets(2));
    await tester.enterText(find.byType(TextField).last, '@bob');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    final button = find.text('Добавить в друзья');
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(sent, isTrue);
    expect(find.text('Отменить заявку'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await c.close(persist: false);
  });
}
